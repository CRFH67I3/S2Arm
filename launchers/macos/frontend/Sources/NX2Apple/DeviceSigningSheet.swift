// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 一台设备的「签署管理」：手机写签署方式、手机上的 S2Arm、传送签署身份；电视只选 Xcode 团队。
/// 小窗（选团队、确认更换、移除）盖在它上面，它自己大小不变。
struct DeviceSigningSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    @StateObject private var state: DeviceSigningState
    @EnvironmentObject var loc: Localizer
    @State private var details = false
    /// 证书弹窗里点了「改用 Apple ID 登录」：等它收起再开登录面板
    @State private var loginAfter = false
    /// 打开时定下，读到什么都不变：手机上还没有 S2Arm 的，没有下半页
    private let height: CGFloat

    init(model: S2ArmLauncherModel, target: SigningTarget) {
        self.model = model
        let empty = model.phoneOverview?.phones.first { $0.device == target.id }?.installed == false
        height = target.tv ? 335 : target.fresh || empty ? 488 : LauncherTheme.Metrics.signingHeight
        _state = StateObject(wrappedValue: DeviceSigningState(model: model, target: target))
    }

    private var target: SigningTarget { state.target }
    private var text: SigningText { SigningText(loc: loc, kind: target.device.kind) }
    private var phone: PhoneOverview.Phone? { model.phoneOverview?.phones.first { $0.device == target.id } }

    var body: some View {
        let inUse = model.deviceInUse(target.id)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: LauncherTheme.Space.small) {
                LauncherSheetHeading(loc.t("sign.title"), game: target.fresh ? loc.t("sign.default") : target.device.name)
                if offline, !target.tv {
                    Text(loc.t("save.place.offline")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.warning).fixedSize()
                    ExportRefreshButton(title: BackendText.launcherText("export.android.refresh", language: loc.lang.sharedCode), id: "sign.refresh", busy: model.consoleRefreshing) { model.refreshConsoleDevices() }
                        .padding(.vertical, -LauncherTheme.Space.xSmall)   // 比标题高一点：不把页头撑高
                }
            }
            .launcherSheetHeader()
            LauncherSheetScroll {
                if let draft = state.draft {
                    if target.tv { tvTeams(draft) } else { phoneContent(draft) }
                } else if let why = state.problem {
                    Text(LauncherCopy.note(loc.backend(why))).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).launcherWrap()
                } else {
                    HStack(spacing: LauncherTheme.Space.small) { LauncherSpinner(); Text(loc.t("sign.loading")).font(LauncherTheme.TypeStyle.detail).launcherProcessing() }
                }
            }
            LauncherSheetFooter {
                if !target.fresh {
                    Button(loc.t("sign.remove"), icon: "minus.circle") { state.ask(.device) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger)).controllerID("sign.remove").disabled(inUse || state.saving)
                }
                if state.draft != nil, let why = state.problem {
                    Text(LauncherCopy.note(loc.backend(why))).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.danger).launcherWrap()
                } else if target.fresh { LauncherSheetNote(loc.t("sign.default.note")) }
                else if inUse { LauncherSheetNote(loc.t("sign.inUse")) }
                Spacer(minLength: 0)
                Button(state.changed ? loc.t("sign.cancel") : loc.t("action.close"), icon: "xmark") { model.closeSigning() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.back).controllerID("sign.cancel")
                Button(loc.t("sign.apply"), icon: "checkmark") { state.apply() }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                    .controllerID("sign.apply").disabled(!state.changed || state.saving)
            }
        }
        .sheet(item: $state.step) { step in
            Group {
                switch step {
                case .team: SigningPickSheet(state: state, certs: false)
                case .cert: SigningPickSheet(state: state, certs: true)
                case .teamID: SigningTeamIDSheet(state: state)
                case .confirm: SigningMoveSheet(state: state)
                case .remove: DeviceRemovalSheet(model: model, state: state)
                }
            }
            .environmentObject(loc)
        }
        .background(Color.clear.sheet(isPresented: $details, onDismiss: certsClosed) {
            Group {
                if model.devCert?.imported == true { DevCertDetailsSheet(model: model, onAppleLogin: { loginAfter = true }) }
                else { DevCertSheet(model: model, device: target.fresh ? nil : target.id, onAppleLogin: { loginAfter = true }) }
            }
            .environmentObject(loc)
        })
        .background(Color.clear.appleLoginSheet(model, host: "signing"))
        .onAppear { state.load(); model.refreshDevCert() }
        .onChange(of: offline) { if !$0 { state.load() } }   // 连上了：手机上装着哪几个现查一次，没套用的选择照旧
        .launcherSheet(.form, height: height)
    }

    // ---- 手机、iPad ----

    @ViewBuilder private func phoneContent(_ draft: DeviceSigning) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            heading(loc.t("s2arm.sign.title"))
            methods(draft)
            if !draft.apps.isEmpty {
                LauncherSheetRule()
                HStack(spacing: LauncherTheme.Space.info) {
                    heading(text("sign.apps"))
                    if draft.apps.count > 1 { LauncherInfoTip(text: loc.t("sign.apps.info"), id: "sign.apps.info", placement: .above) }
                }
                VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) { ForEach(draft.apps) { appRow($0, only: draft.apps.count == 1) } }
                LauncherSheetRule()
                if inLiveContainer(draft) { SigningLine(title: text("sign.import"), note: text("sign.import.lc")) {} }
                else if draft.mode == .external { selfSigned(draft) }
                else {
                    sendLine(text("sign.identity"), info: draft.identity.isEmpty ? "" : text("sign.identity.info").replacingOccurrences(of: "{2}", with: draft.identity), note: loc.t("sign.identity.note"))
                }
            }
        }
    }

    private func heading(_ words: String) -> some View { Text(words).font(LauncherTheme.TypeStyle.card).accessibilityAddTraits(.isHeader) }

    private func button(_ key: String, _ icon: String, accent: Color? = nil, id: String? = nil, _ action: @escaping () -> Void) -> some View {
        Button(loc.t(key), icon: icon, action: action).controllerButtonStyle(LauncherSecondaryButtonStyle(accent: accent)).controllerID(id ?? key).fixedSize()
    }

    private func methods(_ draft: DeviceSigning) -> some View {
        let expired = draft.problem == "apple_session_expired", new = state.checking, note = certNote(draft)
        return SigningMethods(mode: draft.mode, account: .init(name: new.isEmpty ? draft.account : new, team: draft.chosen, expired: expired && new.isEmpty, checking: !new.isEmpty || state.loading && draft.chosen == nil && !draft.account.isEmpty),
                              cert: .init(imported: !draft.certs.isEmpty, note: note.text, color: note.color, importTitle: loc.t("sign.cert.import")), id: "sign",
                              pick: { state.draft?.mode = $0 }, login: { login(expired ? draft.account : "", expired: expired) },
                              changeTeam: draft.teams.count > 1 ? { state.step = .team } : nil,
                              changeCert: draft.certs.count > 1 && !target.fresh ? { state.step = .cert } : nil, openCert: { details = true })
    }

    /// 登录好只放进草稿；这台原来的账号重新登录的，团队照旧
    private func login(_ account: String, expired: Bool) {
        model.openAppleLogin(host: "signing", reason: expired ? "expired" : nil, account: account) { [weak model, weak state] in
            guard let model, let state, case .done(let got) = model.appleLoginPhase else { return }
            state.load(account: got.account.lowercased() == account.lowercased() ? nil : got.account)
        }
    }

    private func certNote(_ draft: DeviceSigning) -> (text: String, color: Color?) {
        guard let c = draft.certs.first(where: { $0.entry == draft.cert }) ?? (draft.certs.count == 1 ? draft.certs.first : nil) else {
            return (loc.t(draft.certs.isEmpty ? "sign.cert.none" : "sign.cert.pick"), nil)
        }
        return text.cert(c)
    }

    private func certsClosed() {
        if loginAfter { loginAfter = false; state.draft?.mode = .appleId; login("", expired: false); return }
        state.load()
    }

    private func appRow(_ app: DeviceSigning.App, only: Bool) -> some View {
        let inside = app.source == .liveContainer
        let current = app.mine && phone?.bundleId == app.bundleId ? phone?.shellCurrent : nil
        let note = [current.map { loc.t($0 ? "console.game.new" : "sign.app.newer") } ?? S2ArmLauncherModel.versionLabel(app.version),
                    S2ArmLauncherModel.gamesText(app.games, loc),
                    app.using ? loc.t("sign.app.using") : "", inside ? loc.t("sign.app.noSaves") : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        let title = loc.t(S2ArmLauncherModel.installedKey(app.source, mode: S2ArmLauncherModel.signMode(phone)))
        let tip = app.name.isEmpty ? app.bundleId : app.name
        return Group {
            if only { SigningLine(title: title, note: note, tooltip: tip) { if !inside { deleteButton(app) } } }
            else { SigningOption(selected: state.app == app.bundleId, title: title, note: note, id: "sign.app." + app.bundleId, strong: true, tooltip: tip, action: { state.app = app.bundleId }) { if !inside { deleteButton(app) } } }
        }
    }

    private func deleteButton(_ app: DeviceSigning.App) -> some View {
        let id = "sign.app.delete." + app.bundleId
        let count = app.games ?? 0
        let hint = loc.t(count == 0 ? "sign.app.delete.tip" : count == 1 ? "sign.app.delete.one" : "sign.app.delete.games")
            .replacingOccurrences(of: "{0}", with: "\(count)")
        return Button(loc.t("sign.app.delete")) { state.ask(.app(app)) }
            .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger, size: .compact))
            .controllerID(id).fixedSize()
            .modifier(LauncherFocusTooltip(text: hint, id: id))
            .disabled(offline || model.deviceInUse(target.id))
    }

    private var offline: Bool { model.deviceOffline(target) }

    /// 用着的、或正选着的在 LiveContainer 里：电脑传不进去
    private func inLiveContainer(_ draft: DeviceSigning) -> Bool {
        draft.apps.contains { ($0.using || $0.bundleId == state.app || draft.apps.count == 1) && $0.source == .liveContainer }
    }

    /// 自签：证书在手机上导入；这台电脑登录着 Apple ID 的，也能从这里传它的证书
    @ViewBuilder private func selfSigned(_ draft: DeviceSigning) -> some View {
        let ready = !draft.account.isEmpty && draft.problem != "apple_session_expired"
        let steps = { (key: String) in [("SideStore", text(key + ".sidestore")), ("AltStore", text(key + ".altstore"))] }
        let tips = LauncherTipContent(rows: steps("sign.import.tip"))
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            SigningLine(title: text("sign.import"), note: text("sign.import.note"), tip: ready ? LauncherInfoTip(text: tips.text, id: "sign.import.info", content: tips, placement: .above) : nil) {}
            if ready {
                sendLine(loc.t("sign.mac"), info: loc.t("sign.mac.info"), note: loc.t("sign.mac.note").replacingOccurrences(of: "{0}", with: draft.account), account: draft.account)
            } else {
                ForEach(steps("sign.import.step"), id: \.0) { name, how in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(name).fontWeight(.semibold).foregroundStyle(LauncherTheme.Colors.text).frame(width: 84, alignment: .leading)
                        Text(how).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
                    }
                    .font(LauncherTheme.TypeStyle.caption)
                }
            }
        }
    }

    /// 传送证书：当场就传给上面选中的那个 S2Arm，结果写在这一行。`account`：点名用哪个 Apple ID 的
    private func sendLine(_ title: String, info: String, note: String, account: String? = nil) -> some View {
        let mine = { (s: JobSession?) in s.flatMap { $0.kind == .phoneIdentity && $0.device?.id == target.id && ($0.app ?? state.app) == state.app && $0.account == account ? $0 : nil } }
        let last = mine(model.lastPhoneSession), sending = model.phoneBusy && mine(model.phoneSession) != nil
        let failed = !sending && last?.phase == .finished(.failed) ? last.map { IdentityFailure($0.failureCode) } : nil
        let done = !sending && last?.phase == .finished(.completed) ? model.identityDelivered : nil
        let line: (String, Color?) = sending ? (loc.t("sign.identity.keep"), nil)
            : done.map { (text($0 ? "sign.identity.done" : "sign.identity.already"), LauncherPalette.ready) }
            ?? (offline ? (text("sign.identity.offline"), LauncherPalette.warning) : nil)
            ?? failed.map { ($0 == .other ? LauncherCopy.note(loc.backend(last?.message ?? "")) : text("sign.identity.fail." + $0.rawValue), LauncherPalette.danger) }
            ?? (note, nil)
        let none = failed == .missing && !offline, retry = failed == .retry && !offline, id = account == nil ? "sign.identity" : "sign.mac"
        return SigningLine(title: title, note: line.0, color: line.1, tip: none || info.isEmpty ? nil : LauncherInfoTip(text: info, id: id + ".info", placement: .above),
                           noteTip: none ? LauncherInfoTip(text: text("sign.identity.none.info"), id: id + ".none", placement: .above) : nil) {
            Button { model.phoneIdentity(device: target.id, bundleId: state.app, account: account) } label: {
                if sending { HStack(spacing: LauncherTheme.Space.small) { LauncherSpinner(); Text(loc.t("sign.identity.sending")).launcherProcessing() } }
                else { Label(loc.t(retry ? "sign.fail.retry" : "sign.identity.send"), systemImage: retry ? "arrow.clockwise" : "iphone.and.arrow.forward") }
            }
            .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID(id).disabled(offline || model.phoneBusy).fixedSize()
        }
    }

    // ---- Apple TV ----

    /// 免费团队签不了这台上的某几款：有付费团队可选时停用并写原因；只有免费团队时照样能选，改写哪几款要付费团队
    @ViewBuilder private func tvTeams(_ draft: DeviceSigning) -> some View {
        let listed = draft.teams.filter { $0.free != nil }, typed = !draft.team.isEmpty && !listed.contains { $0.id == draft.team }
        let blocks = !draft.needsPaid.isEmpty && listed.contains { $0.free == false }
        let names = draft.needsPaid.map { id in model.games.first { $0.id.uppercased() == id.uppercased() }?.name ?? id }.joined(separator: loc.t("s2arm.punct.list"))
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            ForEach(listed) { t in
                let off = t.free == true && blocks
                SigningOption(selected: draft.team == t.id, title: t.name,
                              note: t.free == false ? loc.t("sign.tv.paid") : off ? loc.t("sign.tv.freeBlocked") : draft.needsPaid.isEmpty ? loc.t("sign.tv.free") : loc.t("sign.tv.freeSome").replacingOccurrences(of: "{0}", with: names),
                              id: "sign.tv." + t.id) { state.draft?.team = t.id; state.draft?.teamName = t.name }
                    .disabled(off)
            }
            SigningOption(selected: typed, title: loc.t("sign.tv.other"), note: typed ? draft.team : loc.t("sign.tv.other.note"), id: "sign.tv.other", action: { state.step = .teamID }) {
                button("sign.tv.fill", "pencil") { state.step = .teamID }
            }
        }
    }
}

/// 这台叫什么、团队和证书那一行怎么写：几个窗口共用
@MainActor struct SigningText {
    let loc: Localizer, kind: String
    /// {0} = 手机 / iPad / Apple TV；中文里英文名字两边空一格。{1} = iPhone / iPad
    func callAsFunction(_ key: String) -> String {
        let phone = kind.isEmpty || kind == "iPhone", chinese = loc.lang.code.hasPrefix("zh")
        let name = phone ? loc.t("sign.noun.phone") : chinese ? " \(kind) " : kind
        return loc.t(key).replacingOccurrences(of: "{0}", with: name).replacingOccurrences(of: "{1}", with: phone ? "iPhone" : kind).trimmingCharacters(in: .whitespaces)
    }
    func team(_ t: DeviceSigning.Team?) -> String { t.map { t in [t.name, t.free.map { loc.t($0 ? "sign.free" : "sign.paid") } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") } ?? "" }
    func cert(_ c: DevCertEntry) -> (text: String, color: Color?) {
        if c.deviceListed == false, !c.allDevices { return (loc.t("s2arm.sign.notThisDevice"), LauncherPalette.warning) }
        return ([c.teamName.isEmpty ? c.teamId : c.teamName, c.profileExpires.isEmpty ? "" : loc.t("s2arm.cert.expires").replacingOccurrences(of: "{0}", with: c.profileExpires)].filter { !$0.isEmpty }.joined(separator: " · "), nil)
    }
}

/// 单选一项：名字在上，说明在下面、和名字对齐，按钮在右。`strong`：名字用半粗（签名方式、手机上的 S2Arm）
struct SigningOption<Trailing: View>: View {
    static var indent: CGFloat { LauncherRadioRow<Text>.indent }
    let selected: Bool, title: String, note: String
    let color: Color?, id: String, strong: Bool, tooltip: String
    let action: () -> Void
    let trailing: Trailing
    @Environment(\.padControls) private var padControls
    @State private var focused = false
    init(selected: Bool, title: String, note: String, color: Color? = nil, id: String, strong: Bool = false, tooltip: String = "", action: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing) {
        self.selected = selected; self.title = title; self.note = note; self.color = color; self.id = id; self.strong = strong; self.tooltip = tooltip; self.action = action; self.trailing = trailing()
    }
    var body: some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            LauncherRadioRow(selected: selected, note: note, noteColor: color, tooltip: tooltip, tooltipShown: focused, action: action) { Text(title).font(strong ? LauncherTheme.TypeStyle.section : LauncherTheme.TypeStyle.body) }
                .controllerID(id)
                .background { if !tooltip.isEmpty, let navigation = padControls as? LauncherPadNavigation { TooltipFocusWatch(navigation: navigation, id: id, focused: $focused) } }
            trailing
        }
    }
}
extension SigningOption where Trailing == EmptyView {
    init(selected: Bool, title: String, note: String, color: Color? = nil, id: String, strong: Bool = false, tooltip: String = "", action: @escaping () -> Void) {
        self.init(selected: selected, title: title, note: note, color: color, id: id, strong: strong, tooltip: tooltip, action: action) { EmptyView() }
    }
}

/// 一行事实：名称、内容，按钮在右
struct SigningLine<Trailing: View>: View {
    let title: String, note: String
    var color: Color?
    /// 标题后面、小字后面的 ⓘ
    var tip: LauncherInfoTip?, noteTip: LauncherInfoTip?
    var tooltip = ""
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                HStack(spacing: LauncherTheme.Space.info) { Text(title).font(LauncherTheme.TypeStyle.section).launcherGroupLine().launcherTooltip(tooltip); tip.frame(height: 20) }
                HStack(spacing: LauncherTheme.Space.info) {
                    Text(note).font(LauncherTheme.TypeStyle.caption).foregroundStyle(color ?? LauncherTheme.Colors.secondary).launcherWrap()
                    noteTip.frame(height: 16)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
    }
}

/// 传送证书没成，那一行写哪一句：能重试的、手机上那个 S2Arm 是别的团队签的、这台电脑没有能传的证书、登录过期；other = 后端那句
enum IdentityFailure: String {
    case retry, team, missing = "none", expired, other
    init(_ code: String?) {
        switch code {
        case "identity_team_mismatch": self = .team
        case "identity_unavailable", "devcert_missing", "apple_not_signed_in": self = .missing
        case "apple_session_expired": self = .expired
        case "shell_install_required", "phone_app_gone", "devcert_choose": self = .other
        default: self = .retry
        }
    }
}

/// 签署管理上面的小窗都一样高：换步骤、出错误时按钮不跳
private let signingStepHeight: CGFloat = 268

/// 选团队；几张证书时选用哪一张。选完只回到上一页，还没生效
struct SigningPickSheet: View {
    @ObservedObject var state: DeviceSigningState
    let certs: Bool
    @EnvironmentObject var loc: Localizer
    @State private var pick = ""

    var body: some View {
        let text = SigningText(loc: loc, kind: state.target.device.kind)
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(loc.t(certs ? "sign.cert.choose" : "sign.team.choose"), game: certs ? state.target.device.name : state.draft?.account ?? "").launcherSheetHeader()
            LauncherSheetScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
                    if certs {
                        ForEach(state.draft?.certs ?? []) { c in
                            SigningOption(selected: pick == c.entry, title: c.teamName.isEmpty ? c.teamId : c.teamName, note: text.cert(c).text, color: text.cert(c).color, id: "sign.pick." + c.entry) { pick = c.entry }
                        }
                    } else {
                        ForEach(state.draft?.teams ?? []) { t in
                            SigningOption(selected: pick == t.id, title: t.name,
                                          note: [t.free.map { loc.t($0 ? "sign.team.free" : "sign.team.paid") } ?? t.id,
                                                 state.info?.team == t.id && !state.target.fresh ? loc.t("sign.team.used").replacingOccurrences(of: "{0}", with: state.target.device.name) : ""].filter { !$0.isEmpty }.joined(separator: " · "),
                                          id: "sign.pick." + t.id) { pick = t.id }
                        }
                    }
                }
            }
            LauncherSheetFooter {
                Spacer()
                SigningCancel { state.step = nil }
                Button(loc.t("sign.choose"), icon: "checkmark") {
                    if certs { state.draft?.cert = pick; state.draft?.mode = .devCert }
                    else { state.draft?.team = pick; state.draft?.teamName = state.draft?.teams.first { $0.id == pick }?.name ?? "" }
                    state.step = nil
                }
                .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger).controllerID("sign.choose").disabled(pick.isEmpty)
            }
        }
        .onAppear { pick = (certs ? state.draft?.cert : state.draft?.team) ?? "" }
        .launcherSheet(.form, height: signingStepHeight)
    }
}

private struct SigningCancel: View {
    @EnvironmentObject var loc: Localizer
    let action: () -> Void
    var body: some View {
        Button(loc.t("sign.cancel"), icon: "xmark", action: action)
            .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.back).controllerID("sign.step.cancel")
    }
}

/// Xcode 查不到团队时自己填
struct SigningTeamIDSheet: View {
    @ObservedObject var state: DeviceSigningState
    @EnvironmentObject var loc: Localizer
    @State private var code = ""
    private var id: String { code.trimmingCharacters(in: .whitespaces).uppercased() }
    private var valid: Bool { id.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading("Team ID", game: state.target.device.name).launcherSheetHeader()
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                LauncherPasteField(loc.t("action.paste"), text: $code, id: "sign.teamID.paste") {
                    TextField(loc.t("s2arm.team.id.field"), text: $code, prompt: Text(loc.t("s2arm.team.id.field")).foregroundColor(LauncherTheme.Colors.placeholder))
                        .accessibilityLabel("Team ID").controllerID("sign.teamID").onSubmit { use() }
                }
                Text(loc.t("s2arm.team.id.info")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
            }
            .launcherSheetBody()
            Spacer(minLength: 0)
            LauncherSheetFooter {
                Spacer()
                SigningCancel { state.step = nil }
                Button(loc.t("sign.choose"), icon: "checkmark", action: use)
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger).controllerID("sign.choose").disabled(!valid)
            }
        }
        .onAppear { if let team = state.draft?.team, state.draft?.teams.contains(where: { $0.id == team && $0.free != nil }) == false { code = team } }
        .launcherSheet(.form, height: signingStepHeight)
    }

    private func use() {
        guard valid else { return }
        state.draft?.team = id; state.draft?.teamName = state.draft?.teams.first { $0.id == id }?.name ?? ""
        state.step = nil
    }
}

/// 团队真的不同才问：手机上会多出一个 S2Arm
struct SigningMoveSheet: View {
    @ObservedObject var state: DeviceSigningState
    @EnvironmentObject var loc: Localizer
    var body: some View {
        let text = SigningText(loc: loc, kind: state.target.device.kind)
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(loc.t("sign.move").replacingOccurrences(of: "{0}", with: state.newTeam), game: state.target.device.name).launcherSheetHeader()
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(text("sign.move.more")).font(LauncherTheme.TypeStyle.section).launcherWrap()
                Text(loc.t("sign.move.saves")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
                Text(loc.t("sign.move.when")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
                if let why = state.problem { Text(LauncherCopy.note(loc.backend(why))).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).launcherWrap() }
            }
            .launcherSheetBody()
            Spacer(minLength: 0)
            LauncherSheetFooter {
                Spacer()
                SigningCancel { state.step = nil }
                Button(loc.t("sign.move.do"), icon: "arrow.left.arrow.right") { state.save() }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger).controllerID("sign.move.do").disabled(state.saving)
            }
        }
        .launcherSheet(.form, height: signingStepHeight)
    }
}

/// 删一个 S2Arm、或把整台从清单移除：先问 → 进行中（备份、删除）→ 备份没成时再问；大小不变
struct DeviceRemovalSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    @ObservedObject var state: DeviceSigningState
    @EnvironmentObject var loc: Localizer
    private var text: SigningText { SigningText(loc: loc, kind: state.target.device.kind) }
    private var whole: Bool { state.removal == .device }
    private var game: (String) -> String { { id in model.games.first { $0.id.uppercased() == id.uppercased() }?.name ?? id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: LauncherTheme.Space.medium) {
                LauncherSheetHeading(whole ? loc.t("sign.remove") : text("sign.app.delete.title"), game: state.target.device.name)
                status
            }
            .launcherSheetHeader()
            Group { if state.showsProgress { steps } else if let f = state.failure { failure(f) } else { ask } }.launcherSheetBody()
            Spacer(minLength: 0)
            footer
        }
        .interactiveDismissDisabled(state.removing)
        .launcherSheet(.form, height: signingStepHeight)
    }

    @ViewBuilder private var status: some View {
        if state.showsProgress {
            let deleting = (state.progress.index ?? 1) >= 3, part = backedUp
            HStack(spacing: LauncherTheme.Space.small) {
                Text(loc.t(state.stopping ? "task.stopping" : deleting ? "sign.run.deleting" : "sign.run.backup") + (deleting || part == nil ? "" : " \(Int((part ?? 0) * 100))%")).monospacedDigit().launcherProcessing()
                LauncherProgressBar(value: deleting ? nil : part).frame(width: LauncherTheme.Metrics.compactChoiceWidth)
            }
            .font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).fixedSize()
        } else if let f = state.failure {
            Text(loc.t(f.game.isEmpty ? whole ? "sign.fail.remove" : "sign.fail.delete" : "sign.fail.backup")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).fixedSize()
        }
    }

    private var backedUp: Double? { (state.progress.index ?? 1) == 2 ? state.progress.fraction : nil }

    // ---- 先问 ----

    @ViewBuilder private var ask: some View {
        if whole {
            let offline = model.deviceOffline(state.target)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Text(loc.t("sign.remove.list")).font(LauncherTheme.TypeStyle.section).launcherWrap()
                    Text(text("sign.remove.kept")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
                }
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Toggle(text("sign.remove.also"), isOn: $state.uninstall).toggleStyle(PadToggleStyle(.checkbox)).controllerID("sign.remove.also").disabled(offline)
                    Text(offline ? text("sign.remove.offline") : loc.t("sign.remove.also.note")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(offline ? LauncherPalette.warning : LauncherTheme.Colors.secondary)
                        .launcherWrap().padding(.leading, SigningOption<EmptyView>.indent)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(text("sign.app.delete.what")).font(LauncherTheme.TypeStyle.section).launcherWrap()
                Text(loc.t("sign.app.delete.backup")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
            }
        }
    }

    // ---- 进行中 ----

    private var steps: some View {
        let at = max(state.progress.index ?? 1, 2) - 2, p = state.progress
        let count = p.total.map { loc.t("sign.run.count").replacingOccurrences(of: "{0}", with: "\(min(Int(p.done ?? 0) + 1, Int($0)))").replacingOccurrences(of: "{1}", with: "\(Int($0))") }
        let names = [loc.t("sign.run.step.backup"), text("sign.run.step.delete")] + (whole ? [loc.t("sign.run.step.list")] : [])
        return VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            ForEach(Array(names.enumerated()), id: \.offset) { k, name in
                HStack(spacing: LauncherTheme.Space.medium) {
                    Group {
                        if k == at { LauncherSpinner() } else { Image(systemName: k < at ? "checkmark" : "circle").foregroundStyle(k < at ? LauncherPalette.ready : LauncherTheme.Colors.tertiary) }
                    }
                    .font(.system(size: LauncherTheme.IconSize.button)).frame(width: LauncherTheme.IconSize.row)
                    Text(name).font(k == at ? LauncherTheme.TypeStyle.section : LauncherTheme.TypeStyle.body).launcherProcessing(k == at, idle: k > at ? LauncherTheme.Colors.secondary : LauncherTheme.Colors.text)
                    Spacer(minLength: LauncherTheme.Space.medium)
                    if k == 0, at == 0, !state.current.isEmpty {
                        Text([count ?? "", game(state.current)].filter { !$0.isEmpty }.joined(separator: " · ")).font(LauncherTheme.TypeStyle.detail).monospacedDigit().lineLimit(1).truncationMode(.tail).launcherProcessing()
                    }
                }
            }
        }
    }

    // ---- 没成 ----

    private func failure(_ f: DeviceSigningState.Failure) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            Text(f.game.isEmpty ? LauncherCopy.note(loc.backend(f.message)) : loc.t(f.locked ? "sign.fail.game.locked" : "sign.fail.game").replacingOccurrences(of: "{0}", with: game(f.game)))
                .font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherPalette.danger).launcherWrap()
            Group {
                if !f.began, whole ? state.uninstall : true { Text(text(f.locked ? "sign.fail.unlock" : "sign.fail.kept")).launcherWrap() }
                if !f.game.isEmpty { Text(loc.t("sign.fail.anyway")).launcherWrap() }
            }
            .font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("sign.failure")
    }

    private var footer: some View {
        LauncherSheetFooter {
            if state.showsProgress {
                LauncherSheetNote(loc.t(state.locked ? "sign.run.locked" : "sign.run.keep"))
                Spacer()
                Button(loc.t("task.stop"), icon: "stop.fill") { state.stop() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("sign.run.stop").disabled(state.locked || state.stopping)
            } else {
                Spacer()
                SigningCancel { state.step = nil }.disabled(state.removing)
                if let f = state.failure {
                    if !f.game.isEmpty {
                        Button(loc.t("sign.fail.deleteAnyway"), icon: "trash") { state.remove(evenWithoutBackup: true) }
                            .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger)).controllerID("sign.fail.deleteAnyway")
                    }
                    Button(loc.t("sign.fail.retry"), icon: "arrow.clockwise") { state.remove() }
                        .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger).controllerID("sign.fail.retry")
                } else {
                    Button(loc.t(whole ? "sign.remove.do" : "sign.app.delete.confirm"), icon: whole ? "minus.circle" : "trash") { state.remove() }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger)).controllerID("sign.remove.do").disabled(state.removing)
                }
            }
        }
    }
}

/// 总控台、设置里一台设备用什么签的那一行
@MainActor func signingSummary(_ s: SigningBrief, _ loc: Localizer, days: String = "", named: Bool = true) -> String {
    let until = s.mode == .devCert ? s.certExpires.isEmpty ? "" : loc.t("s2arm.cert.expires").replacingOccurrences(of: "{0}", with: s.certExpires) : days
    return [!named ? "" : loc.t(s.mode == .appleId ? "sign.mode.appleId" : s.mode == .devCert ? "s2arm.sign.cert" : "exportsheet.sign.none.title"),
            s.mode == .external ? "" : s.teamName.isEmpty ? s.team : s.teamName, until].filter { !$0.isEmpty }.joined(separator: " · ")
}

private struct SigningSheetHost: ViewModifier {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let host: String
    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { model.signingFor.flatMap { $0.host == host ? $0 : nil } }, set: { if $0 == nil, model.signingFor?.host == host { model.closeSigning() } })) {
            DeviceSigningSheet(model: model, target: $0).environmentObject(loc)
        }
    }
}

extension View {
    /// 「签署管理」从这一层弹出来（host 同 SigningTarget）
    func signingSheet(_ model: S2ArmLauncherModel, host: String) -> some View { modifier(SigningSheetHost(model: model, host: host)) }
}
