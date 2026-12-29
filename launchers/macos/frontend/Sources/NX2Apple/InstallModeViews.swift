// S2Arm（不是上游文件）：一键装到 iPhone 的签名身份（v0.3.0；11-15 维护者：导出不再是装法，游戏库「导出自签包」按钮常驻，设置里没有切换）。
//   InstallModeCard：设置里的一张卡——一键装到 iPhone 用谁签名（Apple ID / 我的证书 / 自签，SigningMethods）。0.6.0 Mac 的 Apple ID 是 S2Arm 自己登录的（登录面板），不看 Xcode。
//   AppleTVXcodeTeam：Apple TV 用的 Xcode 团队（引导项目 + 手填团队号），放在出包页 Apple TV 那一行下面。
//   InstallModeLine：出包页一行只读签名身份 + 「更改」（打开设置）。
//   PhoneUpdateButton：游戏库右上角「更新 iPhone 上的 S2Arm」（壳比本版旧才出现），有要重新出包的款先三选一。
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

private func ix(_ loc: Localizer, _ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }

struct InstallModeCard: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer

    @ViewBuilder var body: some View {
        let state = defaultState
        CardGroup(loc.t("sign.default")) {
            CardRow(state.title, detail: state.detail, status: state.status) {
                Button(loc.t(state.buttonKey), icon: "pencil") { model.openDefaultSigning() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("settings.sign.default")
            }
            CardDivider()
            // 免费签名到期提醒（11-20，缺省开）：游戏库顶部横幅点「×」即关，在这里重新打开
            CardRow(ix(loc, "settings.freeSignReminder"), detail: loc.t("s2arm.env.expiry.detail"), toggles: true) {
                Toggle("", isOn: $model.freeSignReminder)
                    .toggleStyle(LauncherSwitchStyle()).labelsHidden()
                    .accessibilityLabel(ix(loc, "settings.freeSignReminder"))
                    .controllerID("settings.freeSignReminder")
            }
        }
        .onAppear { model.refreshInstallMode(silent: true); model.refreshDevCert(); model.refreshAppleAccount(); model.loadAppleTVs() }
        .background(Color.clear.signingSheet(model, host: "signDefault"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("env.installMode")
        if !phones.isEmpty || !model.appleTVs.isEmpty { devices.background(Color.clear.signingSheet(model, host: "settings")) }
    }

    private var way: PhoneOverview.SignMode { switch model.installMode.signChoice { case "devCert": return .devCert; case "external": return .external; default: return .appleId } }
    private var defaultState: (title: String, detail: String, status: CardRowStatus?, buttonKey: String) {
        func warn(_ key: String) -> CardRowStatus { CardRowStatus(loc.t(key), ok: false, id: "settings.sign.status") }
        let change = "s2arm.env.library.change"
        switch way {
        case .appleId:
            if let a = model.appleAccount, a.signedIn {
                if model.appleSessionExpired { return (loc.t("sign.mode.appleId"), a.account, warn("login.expired"), change) }
                let detail = [a.account, a.teamName.isEmpty ? a.team : a.teamName].filter { !$0.isEmpty }.joined(separator: " · ")
                return (loc.t("sign.mode.appleId"), detail, nil, change)
            }
            if model.devCert?.imported != true {
                return (loc.t("sign.default.unset"), loc.t("sign.default.choices"), warn("sign.default.unchosen"), "sign.default.setup")
            }
            return (loc.t("sign.mode.appleId"), "", warn("s2arm.sign.noAccount"), change)
        case .devCert:
            guard let c = model.devCert?.cert else { return (loc.t("s2arm.sign.cert"), "", warn("sign.cert.none"), change) }
            let team = c.teamName.isEmpty ? c.teamId : c.teamName
            if !c.blocking.isEmpty { return (loc.t("s2arm.sign.cert"), team, warn("sign.cert.expired"), change) }
            let detail = [team, c.profileExpires.isEmpty ? "" : loc.t("s2arm.cert.expires").replacingOccurrences(of: "{0}", with: c.profileExpires)].filter { !$0.isEmpty }.joined(separator: " · ")
            return (loc.t("s2arm.sign.cert"), detail, nil, change)
        case .external:
            return (loc.t("exportsheet.sign.none.title"), loc.t("s2arm.sign.externalNote"), nil, change)
        }
    }

    private var phones: [PhoneOverview.Phone] { model.phoneOverview?.phones ?? [] }

    /// 每台一行，各自打开「签署管理」
    private var devices: some View {
        CardGroup(loc.t("sign.devices")) {
            ForEach(phones, id: \.device) { p in
                let left = p.expiresAtEstimate.map { LauncherView.daysLeft($0, loc) } ?? ""
                row(TaskDevice(id: p.device, name: p.name.isEmpty ? p.device : p.name, kind: p.kind ?? ""), p.signing.map { signingSummary($0, loc, days: left) } ?? "", pending: p.signing?.pending == true, due: S2ArmLauncherModel.signingDue(p.expiresAtEstimate))
                CardDivider()
            }
            ForEach(Array(model.appleTVs.enumerated()), id: \.offset) { k, tv in
                if k > 0 { CardDivider() }
                row(S2ArmLauncherModel.tvDevice(tv), [loc.t("sign.mode.xcode"), tv["teamName"] as? String ?? tv["team"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), pending: tv["pending"] as? Bool == true)
            }
        }
        .accessibilityIdentifier("env.signDevices")
    }

    private func row(_ d: TaskDevice, _ detail: String, pending: Bool, due: Bool = false) -> some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            PlatformMark(symbol: d.tv ? "appletv" : d.kind == "iPad" ? "ipad" : "iphone", size: LauncherTheme.IconSize.button).frame(width: LauncherTheme.IconSize.status)
            SigningLine(title: d.name, note: pending ? loc.t("sign.pending") : detail, color: pending || due ? LauncherPalette.warning : nil) {
                Button(loc.t("sign.manage"), icon: "signature") { model.openSigning(d, host: "settings") }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("settings.sign." + d.id)
            }
        }
        .launcherRow()
    }
}

/// 出法（0.6.3 维护者定，两种并存、玩家自选；0.6.2 起做成两张并排卡片）：独立 App（每款一个 App，点开直接进这款）/ 通用 S2Arm（一个 App 装整个游戏库）。
///   gameId 为空 = 设置里的缺省；给了 gameId = 出包页 / 装机页单款覆盖（单独选过时右上给「跟随设置（当前：…）」撤掉）。
///   推荐按签名带不带调试权限（作业层 install.layout_recommend，#1760）：推荐那张底部「✓ 根据你的…推荐」；选了不推荐那张，卡片下方一行橙字说后果，不弹窗、不拦
struct InstallLayoutRow: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    var gameId: String? = nil
    /// 出现时读一次装机方式（按款选过的、证书换过）；离屏截图测试关掉它（测试环境没有作业入口，读失败会弹真的报错框）
    var refreshOnAppear = true
    /// 导出确认页 ② 出法（0.6.4）：点卡片只改这里，「开始」时才 layoutSet 记下（取消就不改）；nil = 照旧点了就记
    var selection: Binding<String>? = nil
    /// 导出确认页 ① 当前选的签名方式（appleId / devCert / none）：给了就按它取独立 App 那句提示（InstallModeInfo.standaloneHints），
    ///   不再用设置里签名方式那句（两句会打架）；设置页不给，照旧按设置
    var exportSign: String? = nil
    /// 外层页面的小节标题；给了就用它，不再另起一行「这款装成」
    var title: String? = nil

    /// 卡片下方那一行（只出一行，按顺序取第一个）：(文字, 颜色)
    static func note(now: String, why: String, hint: String?) -> (String, String)? {
        if now == "shell" && why == "distribution" { return ("layout.card.warn.distShell", "orange") }
        if now == "standalone" && why == "appleId" { return ("layout.card.warn.freeStandalone", "orange") }
        if now == "standalone" && why == "external" { return ("install.layout.hint.external", "orange") }
        if now == "standalone" && hint == "wildcard" { return ("install.layout.hint.wildcard", "yellow") }
        if why == "unknown" { return ("layout.card.unknown", "gray") }
        return nil
    }

    /// 导出确认页那一行：选独立 App → 按这次的签名方式取作业层给的码（显式 / 通配描述文件黄字，自签、免费 Apple ID 橙字）；
    ///   选通用 S2Arm → 只留「分发证书选了通用 S2Arm」那句（和签名方式无关的那条照旧）
    static func exportNote(now: String, sign: String, hints: [String: String], why: String) -> (String, String)? {
        guard now == "standalone" else { return now == "shell" && why == "distribution" ? ("layout.card.warn.distShell", "orange") : nil }
        guard let code = hints[sign] else { return nil }
        return ("install.layout.hint." + code, ["explicit", "wildcard"].contains(code) ? "yellow" : "orange")
    }

    var body: some View {
        let m = model.installMode
        let name = { (v: String) in ix(loc, v == "standalone" ? "install.layout.standalone" : "install.layout.shell") }
        let own = gameId.flatMap { m.layoutGames[$0.uppercased()] }
        let now = selection?.wrappedValue ?? gameId.map { m.layout(for: $0) } ?? m.layout
        Group {
            if let title {   // 导出确认页：这是第 ② 步
                LauncherFormStep(title) { whyButton } content: { choices(m, now: now, name: name) }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Text(ix(loc, gameId == nil ? "install.layout.title" : "install.layout.game")).font(gameId == nil ? LauncherTheme.TypeStyle.section : LauncherTheme.TypeStyle.card).accessibilityAddTraits(.isHeader)
                        whyButton.padding(.leading, LauncherTheme.Space.info - 12)
                        Spacer(minLength: 12)
                        if let gameId, own != nil, selection == nil {
                            Button(ix(loc, "install.layout.follow"), icon: "arrow.uturn.backward") { model.setLayout(nil, gameId: gameId) }
                                .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact))
                                .controllerID("install.layout.follow")
                                .launcherTooltip(ix(loc, "install.layout.follow.tip").replacingOccurrences(of: "{0}", with: name(m.layout)))
                        }
                    }
                    .launcherGroupLine()
                    choices(m, now: now, name: name)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(gameId == nil ? "env.installLayout" : "install.layout")
        .onAppear { if gameId != nil && refreshOnAppear { model.refreshInstallMode() } }   // 设置卡自己已刷新；装机页 / 出包页打开时读一次（按款选过的、证书换过）
    }

    private var whyButton: some View {
        LauncherInfoTip(text: Self.whyTip(loc).text, id: "install.layout.why.info", content: Self.whyTip(loc))
    }

    /// 为什么分两种：两张卡各一段（适合谁、为什么这样装），顺序和卡片一样
    static func whyTip(_ loc: Localizer) -> LauncherTipContent {
        LauncherTipContent(foot: loc.t("layout.why.foot"), rows: ["standalone", "shell"].map {
            (ix(loc, "install.layout." + $0), loc.t("layout.why." + $0 + ".fit") + "\n" + loc.t("layout.why." + $0 + ".how"))
        }, topics: true)
    }

    private func choices(_ m: InstallModeInfo, now: String, name: (String) -> String) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            HStack(alignment: .top, spacing: 12) {
                card("standalone", name("standalone"), "layout.card.standalone.body", "layout.card.standalone.badge", now: now, m: m)
                card("shell", name("shell"), "layout.card.shell.body", "layout.card.shell.badge", now: now, m: m)
            }
            .fixedSize(horizontal: false, vertical: true)
            // 导出确认页只按这次的签名方式给（没有就不出），不退回设置那句
            if let (key, tone) = exportSign.map({ Self.exportNote(now: now, sign: $0, hints: m.standaloneHints, why: m.recommendWhy) }) ?? (exportSign == nil ? Self.note(now: now, why: m.recommendWhy, hint: m.standaloneHint) : nil) {
                let code = key == "layout.card.warn.freeStandalone" ? "appleId" : String(key.split(separator: ".").last ?? "")
                Group {
                    if tone == "gray" { LauncherWarning(loc.t("layout.note.unknown.title"), loc.t("layout.note.unknown")) }
                    else { LauncherWarning(loc.t("layout.warn." + code + ".title"), loc.t("layout.warn." + code)) }
                }
                .accessibilityIdentifier("install.layout.note")
            }
        }
    }

    @ViewBuilder private func cardTitle(_ title: String, _ value: String, _ recommended: Bool, _ m: InstallModeInfo) -> some View {
        Text(title).font(LauncherTheme.TypeStyle.section)
        if recommended { LauncherBadge.recommended(loc.t("s2arm.recommended")).accessibilityLabel(reason(m)).accessibilityIdentifier("install.layout.recommended." + value) }
    }

    private func card(_ value: String, _ title: String, _ body: String, _ badge: String, now: String, m: InstallModeInfo) -> some View {
        let on = (m.loaded || selection != nil || gameId.flatMap { m.layoutGames[$0.uppercased()] } != nil) && now == value   // 没读回不画选中（InstallModeInfo.loaded）
        let recommended = m.recommend == value && !(m.recommendWhy == "appleId" && model.appleAccount?.signedIn == false)   // 还没登录就谈不上按它推荐
        return Button { if let selection { selection.wrappedValue = value } else if !on { model.setLayout(value, gameId: gameId) } } label: {
            // 由上到下：选哪种 → 是什么 → 适合谁 → 推荐理由；只有名字是大字
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.small) {   // 名字折成两行时，圆点和标签都对着第一行
                    Image(systemName: on ? "largecircle.fill.circle" : "circle").font(.system(size: LauncherTheme.IconSize.button, weight: .semibold)).frame(width: 16, height: 16).foregroundStyle(on ? LauncherPalette.cream : .secondary)
                    ViewThatFits(in: .horizontal) {   // 名字长的语言：推荐标签换到名字下面，不把名字挤成两行
                        HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.small) { cardTitle(title, value, recommended, m) }
                        VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) { cardTitle(title, value, recommended, m) }
                    }
                }
                .padding(.trailing, recommended ? LauncherTheme.Space.xLarge : 0)   // 右上角留给 ⓘ
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Text(ix(loc, body)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.text).launcherWrap()
                    Text(ix(loc, badge)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                }
                .padding(.leading, 16 + LauncherTheme.Space.small)   // 下面的字和标题的字对齐，圆点单独挂在左边
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .launcherTile(selected: on)
        }
        .controllerButtonStyle(.launcherTile)
        .controllerID((gameId == nil ? "install.layout." : "install.layout.game.") + value)
        .accessibilityIdentifier("install.layout.card." + value)
        .overlay(alignment: .topTrailing) {
            if recommended { LauncherInfoTip(text: reason(m), id: (gameId == nil ? "install.layout." : "install.layout.game.") + "why." + value, titled: true).padding(LauncherTheme.Space.medium) }
        }
    }

    /// 为什么推荐这一种：标题一行、理由两行、「只是建议」一行
    private func reason(_ m: InstallModeInfo) -> String {
        let key = "s2arm.layout.recommend." + m.recommendWhy, text = loc.t(key)
        return text == key ? ix(loc, "layout.card.recommendSign") : text
    }
}

/// Apple TV 用的 Xcode 团队（出包页 Apple TV 那一行下面）：Apple TV 装机（tvos.install_tv）仍用 Xcode 账号的团队（install.pick_team(xcode_teams, teamId)），
///   推到 iPhone 用不到，所以不放在「一键装到 iPhone」卡里。引导项目（Personal Team 运行一次）+ 手填团队号，平时收起；手填过团队号的展开着
struct AppleTVXcodeTeam: View {
    @ObservedObject var model: S2ArmLauncherModel
    let opensWithoutTV: Bool   // 装到 Apple TV 的弹窗里：一台配对过的电视都没有时，步骤直接展开
    @EnvironmentObject var loc: Localizer
    @AppStorage(S2ArmLauncherModel.teamCodeKey) private var enteredTeamCode = ""
    @State private var showTeam: Bool
    @State private var openingGuide = false
    @State private var guideFailure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            Button { withAnimation(.easeInOut(duration: 0.18)) { showTeam.toggle() } } label: {
                HStack(spacing: LauncherTheme.Space.medium) {
                    HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.medium) {   // 图标对着标题那一行，和上面的勾选框一致
                        LauncherRowIcon("hammer").frame(width: iconWidth)
                        VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                            Text(loc.t("s2arm.team.title")).font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherTheme.Colors.text)
                            Text(loc.t("s2arm.team.note")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
                        }
                    }
                    Spacer(minLength: LauncherTheme.Space.small)
                    LauncherDisclosureArrow(open: showTeam)
                }
                .launcherExpandRow()
            }
            .controllerButtonStyle(.launcherRow).controllerID("env.teamManual").launcherList()
            if showTeam {
                Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1)
                VStack(alignment: .leading, spacing: 0) {
                    step(1) {
                    Button {
                        openingGuide = true; guideFailure = nil
                        model.openSigningProject { error in
                            openingGuide = false
                            guideFailure = error.map { loc.backend($0.localizedDescription) }
                        }
                    } label: {
                        HStack(spacing: LauncherTheme.Space.small) {
                            if openingGuide { LauncherSpinner().frame(width: LauncherTheme.Metrics.icon) } else { Image(systemName: "arrow.up.right.square") }
                            Text(loc.t("s2arm.env.action.openXcode"))
                        }
                    }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("env.teamGuideOpen").disabled(openingGuide)
                    }
                    step(2) { EmptyView() }
                    step(3) { EmptyView() }
                }
                .padding(.leading, iconWidth + LauncherTheme.Space.medium)   // 步骤缩在标题文字下面
                if let guideFailure {
                    Text(loc.t("s2arm.install.teamGuide.failed").replacingOccurrences(of: "{0}", with: guideFailure))
                        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.danger)
                        .launcherWrap().accessibilityIdentifier("env.teamGuide.failure")
                }
                Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1)
                CardRow("Team ID", detail: loc.t("s2arm.team.id.detail"), accessory: AnyView(LauncherInfoTip(text: loc.t("s2arm.team.id.info"), id: "env.teamId.info"))) {
                    LauncherPasteField(loc.t("action.paste"), text: $enteredTeamCode, id: "env.teamId.paste") {
                        TextField(loc.t("s2arm.team.id.field"), text: $enteredTeamCode,
                                  prompt: Text(loc.t("s2arm.team.id.field")).foregroundColor(LauncherTheme.Colors.placeholder))
                            .accessibilityLabel("Team ID").controllerID("env.teamId")
                    }
                    .frame(width: 200)
                }
                .launcherList().padding(.leading, iconWidth + LauncherTheme.Space.medium)
            }
        }
        .onChange(of: needsPairing) { needed in if needed { showTeam = true } }
    }

    init(model: S2ArmLauncherModel, opensWithoutTV: Bool = false) {   // 一开始就定好开合，弹窗打开时高度就对
        self.model = model
        self.opensWithoutTV = opensWithoutTV
        let entered = UserDefaults.standard.string(forKey: S2ArmLauncherModel.teamCodeKey) ?? ""
        _showTeam = State(initialValue: !entered.isEmpty || Self.needsPairing(model, opensWithoutTV))
    }

    private var iconWidth: CGFloat { opensWithoutTV ? LauncherTheme.Space.large : LauncherRowIcon.width }   // 弹窗里和上面两行的勾选框同宽
    private var needsPairing: Bool { Self.needsPairing(model, opensWithoutTV) }
    private static func needsPairing(_ model: S2ArmLauncherModel, _ asks: Bool) -> Bool { asks && model.appleTVsLoaded && model.appleTVs.isEmpty }

    private func step(_ n: Int, @ViewBuilder _ action: () -> some View) -> some View {
        LauncherStep(n, last: n == 3) {
            HStack(spacing: LauncherTheme.Space.section) {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Text(loc.t("s2arm.team.step\(n)")).font(LauncherTheme.TypeStyle.section)
                    Text(loc.t("s2arm.team.step\(n).detail")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary)
                        .launcherWrap()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                action()
            }
        }
    }
}

/// 出包页：一键装用谁签名 + 「更改」（打开设置那张卡）
struct InstallModeLine: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer

    var body: some View {
        HStack(spacing: 12) {
            LauncherRowIcon("signature")
            Text(ix(loc, "install.mode.summary").replacingOccurrences(of: "{0}", with: summary)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Button(ix(loc, "install.mode.change"), icon: "pencil") { model.showEnvironment = true }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact))
                .controllerID("export.installMode.change")
                .accessibilityIdentifier("export.installMode.change")
        }
        .launcherRow().launcherList()
        .onAppear { model.refreshInstallMode(); model.refreshDevCert() }
    }

    private var summary: String {
        model.signIdentity == "devcert" ? ix(loc, "export.sign.devcert") : ix(loc, "export.sign.appleId")
    }
}

/// 游戏库右上角：壳比本版旧才出现，「更新 iPhone 上的 S2Arm」（自签的玩家点游戏的「导出自签包」导出新版）。
///   放在标题栏那一排（同 batchPill）：那里拿不到 Localizer 环境对象（真机起局实测取它即崩），文字按调用方给的界面语言从共用规格取
struct PhoneUpdateButton: View {
    @ObservedObject var model: S2ArmLauncherModel
    let language: String
    /// 胶囊上的短句；完整的一句在悬停提示里
    let title: String
    /// 收成圆图标（同 TopPillButton）
    let collapsed: Bool
    private func t(_ id: String) -> String { BackendText.launcherText(id, language: language) }
    static func shows(_ model: S2ArmLauncherModel) -> Bool { model.phoneUpdate != nil || model.updateConfirm != nil }

    var body: some View {
        if Self.shows(model) {
            Group {
                let icon = Image(systemName: "iphone").modifier(StatusDot(on: true))   // 手机 + 黄点 = 有更新可装；在更新时是 TopPill 那颗带百分比的
                let start = model.openConsoleForUpdate   // 先到总控台看是哪台、什么版本，在那里点更新
                if collapsed {
                    Button(action: start) { icon }.controllerButtonStyle(ConsoleIconButtonStyle(size: 36))
                } else {
                    Button(action: start) { HStack(spacing: 6) { icon; Text(title) } }.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact, shape: .capsule))
                }
            }
            .launcherTooltip(t("update.button.device"), placement: .below).accessibilityLabel(t("update.button.device"))
            .disabled(model.phoneUpdate == nil)
            .controllerID("top.phoneUpdate").controllerShortcut(.rightTrigger, focused: true)
            .alert(t("update.confirm.title"), isPresented: Binding(get: { model.updateConfirm != nil }, set: { if !$0 { model.updateConfirm = nil } }),
                   presenting: model.updateConfirm) { u in
                Button(t("update.confirm.repack")) { model.updatePhone(acceptStale: true, repack: u.stale.map(\.id), language: language, device: u.device) }.keyboardShortcut(.defaultAction)   // 建议的那颗要是主色；不标，系统提示框三颗一个样
                Button(t("update.confirm.later")) { model.updatePhone(acceptStale: true, repack: [], language: language, device: u.device) }
                Button(t("update.confirm.cancel"), role: .cancel) {}
            } message: { u in
                Text(t("update.confirm.body").replacingOccurrences(of: "{0}", with: u.stale.map(\.name).joined(separator: language.hasPrefix("zh") || language == "ja" ? "、" : ", "))
                        .replacingOccurrences(of: "{1}", with: "\(u.games.count - u.stale.count)"))
            }
            // 更新会让手机上别的电脑装的游戏暂时不能玩：在更新页里问（PhoneJobPanel.dropAsk），不在这里弹框
        }
    }
}
