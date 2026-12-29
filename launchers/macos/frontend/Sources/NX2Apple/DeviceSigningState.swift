// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import Foundation
import S2ArmAppleAdapter

/// 「签署管理」说的是哪一台（`fresh`：还没设过的新设备用的默认）；host = 从哪一层弹出来（main 主窗口 / settings 设置）
struct SigningTarget: Identifiable, Equatable {
    let device: TaskDevice, host: String
    var id: String { device.id }
    var tv: Bool { device.kind == "Apple TV" }
    var fresh: Bool { device.id.isEmpty }
    static func newDevices(host: String) -> SigningTarget { SigningTarget(device: TaskDevice(id: "", name: "", kind: ""), host: host) }
}

/// 一台设备的「签署管理」窗口：改的都先放在 draft，按了套用才存；删除、移除、传送身份当场就做。
@MainActor
final class DeviceSigningState: ObservableObject {
    enum Step: String, Identifiable { case team, cert, teamID, confirm, remove; var id: String { rawValue } }
    /// 要删的东西：手机上的一个 S2Arm，或整台从清单移除
    enum Removal: Equatable { case app(DeviceSigning.App), device }
    struct Failure: Equatable {
        /// 哪一款的存档没备份成；空 = 别的原因
        var game = "", locked = false
        var message = ""
        /// 已经开始删了：不能写「都还没删」
        var began = false
    }

    let target: SigningTarget
    private let model: S2ArmLauncherModel
    @Published private(set) var info: DeviceSigning?
    @Published var draft: DeviceSigning?
    /// 传游戏用哪个 S2Arm
    @Published var app = ""
    @Published private(set) var loading = false
    /// 刚登录好、正在查它有哪些团队的那个账号
    @Published private(set) var checking = ""
    @Published private(set) var saving = false
    @Published var problem: String?
    @Published var step: Step?

    @Published var removal: Removal = .device
    @Published var uninstall = false
    @Published private(set) var removing = false
    @Published private(set) var stopping = false
    @Published private(set) var locked = false
    @Published private(set) var progress = JobProgress()
    @Published private(set) var current = ""
    @Published private(set) var failure: Failure?
    private var skip: [String] = []
    private var work: Task<Void, Never>?
    private var loadID = 0

    init(model: S2ArmLauncherModel, target: SigningTarget) { self.model = model; self.target = target }

    // ---- 读 ----

    /// 先给本机记着的，再向苹果、向手机现查；`account`：登录好的那个，把它放进草稿
    func load(account: String? = nil) {
        loadID += 1
        let id = loadID, typed = target.tv ? S2ArmLauncherModel.enteredTeam : nil
        loading = true; checking = account ?? ""
        Task {
            if info == nil, let first = try? await model.provider.signingInfo(device: target.device.id, tv: target.tv, teamId: typed, online: false), id == loadID { take(first, account: nil) }
            do {
                let now = try await model.provider.signingInfo(device: target.device.id, tv: target.tv, account: account, teamId: typed, online: true)
                guard id == loadID else { return }
                if !target.tv, target.fresh || now.account == model.appleAccount?.account {
                    model.appleSessionExpired = now.problem == "apple_session_expired"
                }
                take(now, account: account)
                if account != nil, now.teams.count > 1 { step = .team }
            } catch { if id == loadID, info == nil { problem = error.localizedDescription } }
            if id == loadID { loading = false; checking = "" }
        }
    }

    /// 玩家已经改过的留着，只更新能选的东西
    private func take(_ now: DeviceSigning, account: String?) {
        let using = now.apps.first(where: \.using)?.bundleId ?? ""
        guard let old = info, var mine = draft, account != nil || mine != old else {
            if app.isEmpty || app == info?.apps.first(where: \.using)?.bundleId { app = using }
            info = now; draft = now; return
        }
        mine.teams = now.teams; mine.apps = now.apps; mine.certs = now.certs; mine.needsPaid = now.needsPaid; mine.problem = now.problem
        if account != nil { mine.mode = .appleId; mine.account = now.account; mine.team = now.team; mine.teamName = now.teamName } else { info = now }
        if !now.apps.contains(where: { $0.bundleId == app }) { app = using }
        draft = mine
    }

    // ---- 套用 ----

    private func choice(_ s: DeviceSigning) -> [String] {
        target.tv || s.mode == .appleId ? [s.mode.rawValue, s.account, s.team] : [s.mode.rawValue, s.mode == .devCert ? s.cert : ""]
    }
    private var appChanged: Bool { !app.isEmpty && app != info?.apps.first(where: \.using)?.bundleId }
    var changed: Bool { appChanged || signChanged }
    /// 选好的这种签法现在用得了：账号登录着，或证书选好了；自签不用准备
    private var ready: Bool {
        guard let draft else { return false }
        if target.tv || draft.mode == .appleId { return !draft.account.isEmpty && draft.problem != "apple_session_expired" }
        return draft.mode != .devCert || draft.certs.contains { $0.entry == draft.cert }
    }
    /// 没有改动也能按（按了就关），只有还没准备好、又没改过什么时才停用（12-29）
    var canApply: Bool { !saving && (changed || ready) }
    private var signChanged: Bool { info.map { a in draft.map { choice($0) != choice(a) } ?? false } ?? false }

    /// 选好的这种签法是哪个团队；自签不知道
    private func team(_ s: DeviceSigning) -> String { s.mode == .devCert && !target.tv ? s.certs.first { $0.entry == s.cert }?.teamId ?? "" : s.mode == .external ? "" : s.team }
    /// 换了团队，设备上会多出一个 S2Arm。`team`：设备上现在那个是哪个团队装的
    var moves: Bool {
        guard signChanged, let info, let draft else { return false }
        let new = team(draft), installed = info.apps.filter(\.mine).map(\.team).filter { !$0.isEmpty }
        guard !new.isEmpty else { return false }
        if !installed.isEmpty { return !installed.contains { $0.uppercased() == new.uppercased() } }
        return (target.tv ? info.installed : info.apps.contains(where: \.mine)) && team(info).uppercased() != new.uppercased()
    }
    var newTeam: String { draft.map { d in d.mode == .devCert && !target.tv ? d.certs.first { $0.entry == d.cert }.map { $0.teamName.isEmpty ? $0.teamId : $0.teamName } ?? "" : d.chosen?.name ?? "" } ?? "" }

    func apply() { if moves { step = .confirm } else { save() } }

    func save() {
        guard let draft, !saving else { return }
        saving = true; problem = nil
        let sign = signChanged, pick = appChanged ? app : nil
        Task {
            do {
                if sign { _ = try await model.provider.signingSet(device: target.device.id, tv: target.tv, draft) }
                if let pick { try await model.provider.phoneChooseApp(device: target.device.id, bundleId: pick) }
                saving = false
                model.closeSigning()
            } catch { saving = false; problem = error.localizedDescription }
        }
    }

    // ---- 删除、移除 ----

    func ask(_ what: Removal) { removal = what; uninstall = false; skip = []; failure = nil; progress = JobProgress(); current = ""; step = .remove }

    /// 只从清单拿掉马上就好，不换成进度那一页
    var showsProgress: Bool { removing && (uninstall || removal != .device) }

    func remove(evenWithoutBackup: Bool = false) {
        guard !removing else { return }
        if evenWithoutBackup, let game = failure?.game, !game.isEmpty { skip.append(game) }
        removing = true; stopping = false; locked = false; failure = nil; progress = JobProgress(); current = ""
        let sink = EventSink { [weak self] e in DispatchQueue.main.async { MainActor.assumeIsolated { self?.ingest(e) } } }
        work = Task {
            do {
                switch removal {
                case .app(let a): try await model.provider.phoneRemoveApp(device: target.device.id, bundleId: a.bundleId, skip: skip, events: sink)
                case .device: try await model.provider.deviceForget(device: target.device.id, tv: target.tv, uninstall: uninstall, skip: skip, events: sink)
                }
                removing = false; step = nil
                if removal == .device { model.forgotDevice(target) } else { app = ""; info = nil; draft = nil; load(); model.refreshSigning() }
            } catch {
                removing = false
                guard !stopping else { step = nil; load(); return }
                let f = error as? JobFailure, facts = f?.outcome.failureDiagnostic?["facts"] as? [String: Any]
                failure = Failure(game: f?.code == "save_backup_failed" ? facts?["gameId"] as? String ?? "" : "", locked: facts?["locked"] as? Bool == true,
                                  message: error.localizedDescription, began: locked)
                if locked { model.refreshSigning() }
            }
        }
    }

    private func ingest(_ e: EngineEvent) {
        guard removing, e.ev != "heartbeat" else { return }
        progress.ingest(e)
        if let id = e.fields["current"] as? String { current = id }
        if let on = e.fields["installing"] as? Bool { locked = on || locked }
    }

    /// 开始删了就停不了：`locked`
    func stop() { guard removing, !locked else { return }; stopping = true; work?.cancel() }
}

extension S2ArmLauncherModel {
    /// 新设备默认用什么签
    func openDefaultSigning() { signingFor = .newDevices(host: "signDefault") }

    func openSigning(_ device: TaskDevice, host: String) { signingFor = SigningTarget(device: device, host: host) }

    func closeSigning() {
        if signingFor?.fresh == true { refreshInstallMode(silent: true); refreshDevCert(); refreshAppleAccount() }
        signingFor = nil; refreshSigning()
    }

    /// 签署设置、设备上的 S2Arm 变了：总控台和设置重读一次
    func refreshSigning() { refreshPhoneOverview(probe: true); loadAppleTVs() }

    /// 这台正在更新、传游戏或排着：先不给删它
    func deviceInUse(_ id: String) -> Bool { tasks.contains { $0.state.live && $0.device?.id == id } }

    /// 从清单移除了：清单上当场拿掉，总控台换到下一台
    func forgotDevice(_ target: SigningTarget) {
        if target.tv { appleTVs.removeAll { $0["id"] as? String == target.id } } else { phoneOverview?.phones.removeAll { $0.device == target.id } }
        if consoleDevice == target.id { consoleDevice = nil; consoleSelection = []; consoleSeeded = []; seedConsoleSelection() }
        if consoleTVChoice == target.id { consoleTVChoice = nil }
        if consolePlatform == .appleTV, appleTVs.isEmpty { consolePlatform = nil }
        closeSigning()
    }
}
