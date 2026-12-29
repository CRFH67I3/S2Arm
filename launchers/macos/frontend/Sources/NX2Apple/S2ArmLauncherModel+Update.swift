// S2Arm（不是上游文件）：覆盖更新。下载、验签、替换、回滚、重启交给 Sparkle 2（SparkleUpdate.swift），这里只管状态和按钮；
// 有没有新版、更新说明、公告仍由 pack/jobs/updater.py inbox 给。玩家的数据不在 App 里。
// SimulatedUpdateDriver 只在没有更新源的构建里接管，发行版一律走 Sparkle。
import AppKit
import Foundation
import S2ArmAppleAdapter

enum UpdateState: Equatable {
    case idle
    case working(String, Int?)
    case ready
    case failed(String)

    var popupActions: (secondary: String, primary: String, showsAutoRestart: Bool, primaryEnabled: Bool) {
        switch self {
        case .idle: return ("update.popup.later", "update.popup.updateNow", true, true)
        case .working: return ("update.popup.later", "update.popup.downloadingBtn", true, false)
        case .ready: return ("update.popup.later", "update.popup.restartNow", false, true)
        case .failed: return ("update.popup.later", "update.popup.retryNow", true, true)
        }
    }
}

@MainActor protocol LauncherUpdateDriver: AnyObject {
    var downloadBytes: (received: UInt64, expected: UInt64) { get }
    var readyToInstall: Bool { get }
    func check(current: String, fresh: Bool) async -> [String: Any]?
    func startDownload()
    func installNow()
}

extension S2ArmLauncherModel {
    static let downloadPage = URL(string: "https://jhaizhou-ops.github.io/S2Arm/")!

    /// 控制口用：{state, detail, percent}。
    var updateStatus: [String: Any] {
        switch updateState {
        case .idle: return ["state": "idle"]
        case .working(let id, let percent): return ["state": "working", "detail": id, "percent": percent ?? NSNull()]
        case .ready: return ["state": "ready", "detail": updateVersion, "via": updateSimulationEnabled ? "simulation" : "sparkle"]
        case .failed(let code): return ["state": "failed", "detail": code, "reason": updateFailure ?? ""]
        }
    }

    // 交给更新器的本机版本：S2AVersion（build_app.py 写，含预发布段，测试版 0.6.0-test.1 才收得到同号正式版）；老包没有它就退回短版本号
    private var currentVersion: String { (Bundle.main.object(forInfoDictionaryKey: "S2AVersion") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    var updateVersion: String { availableUpdate?["version"] as? String ?? "" }
    var updateDownloadBytes: (received: UInt64, expected: UInt64) { updateDriver.downloadBytes }
    var showRestartUpdateButton: Bool { updateState == .ready && !updateRestarting }
    var simulatedUpdate: SimulatedUpdateDriver? { updateSimulationEnabled ? updateDriver as? SimulatedUpdateDriver : nil }
    var updateBusy: Bool { busy || simulatedUpdate?.pretendBusy == true }

    func updateMenuTitle(language: String) -> String {
        func t(_ id: String, _ value: String = "") -> String {
            BackendText.launcherText(id, language: language).replacingOccurrences(of: "{0}", with: value)
        }
        if isCheckingForUpdates { return t("update.menu.checking") }
        switch updateState {
        case .working:
            // 菜单标题不带百分比：进度一变菜单就重建，展开着的子菜单会被关掉、选不到其他项；进度看顶栏的环
            return t("update.menu.downloadingPlain")
        case .ready: return t("update.menu.ready", updateVersion)
        case .idle, .failed:
            return availableUpdate == nil ? t("update.menu.check") : t("update.menu.available", updateVersion)
        }
    }

    func openUpdateMenuItem(activateWindow: @escaping () -> Void) {
        if availableUpdate != nil {
            activateWindow()
            showEnvironment = false
            showUpdatePopup()
        } else {
            checkForUpdatesManually(activateWindow: activateWindow)
        }
    }

    /// 启动 Sparkle 以完成上次换版的收尾；模拟模式只建立模拟驱动。再对一下上次交给 Sparkle 的换版到底换上没有。
    func finishPendingUpdate() {
        _ = updateDriver
        settleUpdateHandoff()
    }

    /// 上次「现在更新并重启」交出去的换版，这次启动对账（UpdateHandoff）：换上了记一行；还是旧版 = 没换上——记下来、
    /// 把那段时间 Sparkle 换版进程的系统日志抄进 update.log（诊断带走）。第一次没换上照旧自动重下重试（全库 18 份里 17 份第二轮装上了）；
    /// 同一目标连着 UpdateHandoff.maxAttempts 次没换上，更新停在「替换文件失败」，不再自动重下同一版
    func settleUpdateHandoff(current: String? = nil, systemLog: @escaping @Sendable ([String]) -> String? = UpdateHandoff.runLog) {
        let root = provider.client.environment.privateRoot
        guard let handoff = UpdateHandoff.pending(root) else { return }
        let current = current ?? currentVersion
        if handoff.landed(current: current) {
            UpdateHandoff.clear(root)
            logUpdate("[Sparkle] 已换上新版 \(current)（上次交给替换：\(handoff.from) → \(handoff.target)，第 \(handoff.attempt) 次）")
            return
        }
        logUpdate("[Sparkle] 换版没生效：重启后仍是 \(current)，目标 \(handoff.target)（第 \(handoff.attempt) 次）；App 位置 \(handoff.app)")
        if handoff.attempt >= UpdateHandoff.maxAttempts {
            UpdateHandoff.clear(root)
            updateFailure = nil
            updateState = .failed("update_swap_failed")
        } else {
            var settled = handoff
            settled.settled = true   // 留着只为数下一次是第几次
            settled.save(root)
        }
        Task.detached {
            let lines = UpdateHandoff.sparkleLines(systemLog(handoff.sparkleLogArguments()))
            await MainActor.run { [weak self] in
                guard let self else { return }
                if lines.isEmpty { self.logUpdate("[Sparkle 系统日志] 读不到（换版前后没有 Sparkle 记录，或本机不让读系统日志）") }
                for line in lines { self.logUpdate("[Sparkle 系统日志] " + line) }
            }
        }
    }

    func loadInbox() {
        let simulation = simulatedUpdate
        if let popup = simulation?.consumeAfterUpdate() { updatePopup = popup }
        Task {
            guard let result = await provider.client.inbox(current: currentVersion, noticesOnly: simulation != nil) else { return }
            notice = result["banner"] as? [String: Any]
            messages = result["messages"] as? [[String: Any]] ?? []
            unreadMessages = result["unread"] as? Int ?? 0
            guard updatePopup == nil, checkError == nil else { return }
            applyStartupUpdate(result, allowUpdateOffer: !didStartManualUpdateCheck)
        }
    }

    func applyStartupUpdate(_ result: [String: Any], allowUpdateOffer: Bool = true) {
        let popup = result["popup"] as? [String: Any]
        let update = result["update"] as? [String: Any]
        if let kind = popup?["kind"] as? String, kind != "update" { updatePopup = popup }
        if let update, update["available"] as? Bool == false, update["error"] == nil { upToDate = true }
        guard allowUpdateOffer, autoCheckUpdates, let update, update["available"] as? Bool == true,
              let version = update["version"] as? String else { return }
        availableUpdate = update
        guard popup?["kind"] as? String == "update" else { return }
        // 认得旧版「跳过此版本」留下的偏好；新弹窗统一记录 inboxSeen。
        guard simulatedUpdate != nil || updateDefaults.string(forKey: "S2ASkippedUpdateVersion") != version else { return }
        updatePopup = popup
        // 上次换版没换上（settleUpdateHandoff）：不再自动重下同一版，弹窗里是「替换文件失败」+「重试」，由玩家决定
        if autoDownloadUpdates, simulatedUpdate == nil, updateState != .failed("update_swap_failed") { downloadUpdate() }
    }

    func checkForUpdatesManually(activateWindow: (() -> Void)? = nil) {
        guard !isCheckingForUpdates else { return }
        didStartManualUpdateCheck = true
        checkError = nil
        upToDate = false
        isCheckingForUpdates = true
        updateCheckTask = Task {
            let result = await updateDriver.check(current: currentVersion, fresh: true)
            guard !Task.isCancelled else { return }
            updateCheckTask = nil
            isCheckingForUpdates = false
            if let result, result["error"] == nil, let available = result["available"] as? Bool {
                if !available {
                    upToDate = true
                    let version = result["version"] as? String ?? currentVersion
                    activateWindow?()
                    updatePopup = ["kind": "upToDate", "version": version]
                    return
                }
                if let version = result["version"] as? String, !version.isEmpty {
                    availableUpdate = result
                    activateWindow?()
                    if appleLoginHost == nil { showEnvironment = false }   // 正在设置里登录 Apple ID：不收，等玩家关了再弹
                    showUpdatePopup()
                    return
                }
            }
            let code = result?["error"] as? String ?? ""
            checkError = ["update_network", "update_rate_limited", "update_server"].contains(code) ? code : "update_failed"
            activateWindow?()
        }
    }

    /// 玩家点 ×：当场收起，再记下这条（比它旧的也都算看过）
    func dismissNotice() {
        guard let id = notice?["id"] as? String else { return }
        notice = nil
        if (messages.first?["id"] as? String) == id { unreadMessages = 0 }
        Task { await provider.client.inboxSeen(notice: id) }
    }

    /// 关掉弹窗（以后再说 / 知道了 / 新功能大窗的关闭、跳过、去出包）：这一版 / 这一期不再弹
    /// 「消息」里点「再看一遍」：把这一期新功能大窗再打开（关掉照常记看过，不影响别的弹窗）
    func reopenFeature(_ feature: [String: Any]) {
        guard feature["kind"] as? String == "feature" else { return }
        updatePopup = feature
    }

    func closeUpdatePopup() {
        updateGate = nil
        if updatePopup?["kind"] as? String == "feature", let id = updatePopup?["id"] as? String {
            updatePopup = nil
            Task { await provider.client.inboxSeen(feature: id) }
            return
        }
        guard let popup = updatePopup, let version = popup["version"] as? String else { updatePopup = nil; return }
        updatePopup = nil
        let kind = popup["kind"] as? String
        let after = kind == "afterUpdate"
        guard after || (kind == "update" && updateState == .idle) else { return }
        if let simulatedUpdate {
            if !after { simulatedUpdate.markPromptSeen() }
            return
        }
        Task { await provider.client.inboxSeen(update: after ? nil : version, after: after ? version : nil) }
    }

    /// 新功能大窗最后一页「去出包」：记看过、回游戏库；库里还没有游戏就直接打开「添加游戏」
    func closeFeatureAndExport() {
        closeUpdatePopup()
        showEnvironment = false; exportFor = nil
        if games.isEmpty { showAddGames = true }
    }

    /// 顶栏「有新版 vX」：回到弹窗①
    func showUpdatePopup() {
        guard let update = availableUpdate, let version = update["version"] as? String else { return }
        updatePopup = ["kind": "update", "version": version, "notes": update["notes"] ?? NSNull()]
    }

    /// 打开「消息」：看过最新那条公告，未读清零（更旧的本来就不算未读）
    func openMessages() {
        unreadMessages = 0
        if let id = messages.first(where: { $0["kind"] as? String == "notice" })?["id"] as? String {
            Task { await provider.client.inboxSeen(notice: id) }
        }
    }

    /// 下载新版：交给 Sparkle（SparkleUpdate）查 appcast、下载、验签；进度映射到 updateState
    func downloadUpdate() {
        switch updateState { case .idle, .failed: break; default: return }
        updateFailure = nil
        updateRestarting = false
        updateState = .working("update.downloading", nil)
        updateDriver.startDownload()
    }

    func updateDownloadFound(version: String) {
        if version == updateVersion {
            saveUpdateNotes()
        } else {
            availableUpdate = ["version": version]
            if updatePopup?["kind"] as? String == "update" { showUpdatePopup() }
        }
    }

    /// 换上新版后第一次打开要弹「这版更新了什么」（updater.py inbox 读 updates/notes/<版本>.json）：说明随查到的新版记在本机，换完不再联网
    private func saveUpdateNotes() {
        guard let update = availableUpdate, let version = update["version"] as? String, let notes = update["notes"], !(notes is NSNull),
              JSONSerialization.isValidJSONObject(notes), let data = try? JSONSerialization.data(withJSONObject: notes) else { return }
        let folder = provider.client.environment.privateRoot.appendingPathComponent("updates/notes")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appendingPathComponent("\(version).json"))
    }

    /// 重启以更新会打断什么：正在玩的那款、正在跑的任务（出包被打断可以接着做：已做完的阶段与缓存保留）
    struct UpdateRestartImpact: Equatable { var game: String?; var task: String?; var taskResumes = false }
    var updateRestartImpact: UpdateRestartImpact {
        var r = UpdateRestartImpact()
        if playBusy, let p = playSession { r.game = p.name }   // 一局在游戏槽，可以和出包同时在跑：两样都列
        if let s = mainJobs.first { r.task = s.name; r.taskResumes = s.kind == .export }   // 主槽优先，其次按款作业槽（删 / 搬别的款）
        if r.task == nil, phoneBusy, let p = phoneSession { r.task = p.name }
        return r
    }

    /// 确认框的说明：会关掉哪款、会中断哪个任务、重启后能不能接着做（t = 按界面语言取文案）
    func updateRestartImpactText(_ t: (String) -> String) -> String {
        let i = updateRestartImpact
        var lines: [String] = []
        if let g = i.game { lines.append(t("update.gate.confirm.game").replacingOccurrences(of: "{0}", with: g)) }
        if let k = i.task { lines.append(t(i.taskResumes ? "update.gate.confirm.taskResume" : "update.gate.confirm.taskRestart").replacingOccurrences(of: "{0}", with: k)) }
        if lines.isEmpty, simulatedUpdate?.pretendBusy == true {
            lines.append(t("update.gate.confirm.taskResume").replacingOccurrences(of: "{0}", with: t("update.gate.task.pack")))
        }
        return lines.joined(separator: "\n")
    }

    func updateDidBecomeReady() {
        updateState = .ready
        guard autoRestartWhenReady else { return }
        // 只有更新弹窗开着（玩家正看着）才自动重启；弹窗关了就不打断，顶栏留「重启以更新」让玩家自己点
        guard updatePopup?["kind"] as? String == "update" else {
            logUpdate("更新弹窗已关闭，略过自动重启")
            return
        }
        if updateBusy {
            logUpdate("有任务在跑，略过自动重启")
        } else {
            installReadyUpdate()
        }
    }

    func restartToUpdate(confirmed: Bool = false) {
        guard updateDriver.readyToInstall else { return }
        if updateBusy && !confirmed {
            updateGate = "update.gate.confirm"
            return
        }
        if busy {
            stop()
            stopPlay()
            stopPhone()
        }
        installReadyUpdate()
    }

    private func installReadyUpdate() {
        updateRestarting = true
        updateGate = nil
        updatePopup = nil
        if simulatedUpdate == nil, updateDriver.readyToInstall {
            let root = provider.client.environment.privateRoot
            let handoff = UpdateHandoff(from: currentVersion, target: updateVersion,
                                        app: (Bundle.main.bundlePath as NSString).abbreviatingWithTildeInPath, at: Date(),
                                        attempt: UpdateHandoff.nextAttempt(root, target: updateVersion))
            handoff.save(root)
            logUpdate("交给替换：\(handoff.from) → \(handoff.target)（第 \(handoff.attempt) 次）；App 位置 \(handoff.app)")
        }
        updateDriver.installNow()
    }

    func logUpdate(_ message: String) {
        let dir = provider.client.environment.privateRoot.appendingPathComponent("logs")
        let file = dir.appendingPathComponent("update.log")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = Data("\(stamp) \(message)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: file)
        }
    }
}

/// 交给 Sparkle 换版的记录（私有目录 updates/handoff.json）。Sparkle 在 App 退出后由另一个进程换版，换不上时旧版被重新拉起，
/// 启动器这边一个字都记不到：D-YJZH 同一版连下三次，每次「交给替换」后重启还是旧版，日志里只有又一次「发现新版」。
/// 交出去之前记下从哪版换哪版、App 在哪；下次启动对一下：还是交出去时那一版 = 没换上。
struct UpdateHandoff: Codable, Equatable {
    var from: String, target: String, app: String, at: Date
    /// 同一目标版本连着交了第几次（上一次没换上才累加）；settled = 已对过账、没换上，只留着数次数
    var attempt = 1, settled = false
    static let maxAttempts = 2

    static func url(_ privateRoot: URL) -> URL { privateRoot.appendingPathComponent("updates/handoff.json") }

    func save(_ privateRoot: URL) {
        let url = Self.url(privateRoot)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(self).write(to: url, options: .atomic)
    }

    static func load(_ privateRoot: URL) -> UpdateHandoff? {
        guard let data = try? Data(contentsOf: url(privateRoot)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(UpdateHandoff.self, from: data)
    }

    /// 还没对过账的那条（每次换版只对一次账）；已对过的、读不懂的都不算
    static func pending(_ privateRoot: URL) -> UpdateHandoff? {
        guard let handoff = load(privateRoot) else { clear(privateRoot); return nil }
        return handoff.settled ? nil : handoff
    }

    static func clear(_ privateRoot: URL) { try? FileManager.default.removeItem(at: url(privateRoot)) }

    /// 这次交给替换算第几次：上一次是同一目标、已对过账且没换上 → 接着数；否则从 1 起
    static func nextAttempt(_ privateRoot: URL, target: String) -> Int {
        guard let last = load(privateRoot), last.settled, last.target == target else { return 1 }
        return last.attempt + 1
    }

    /// 只认「还是旧版」为没换上：换成了别的版本（玩家自己从官网装了更新的）也算不再欠这次换版
    func landed(current: String) -> Bool { current != from }

    /// 换版前 1 分钟到后 15 分钟 Sparkle 的系统日志（含换版进程 Autoupdate；Sparkle 2.10.1 用 org.sparkle-project.Sparkle 子系统、正文标公开）
    func sparkleLogArguments() -> [String] {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"   // log show 按本机时区读
        return ["show", "--style", "compact", "--start", format.string(from: at.addingTimeInterval(-60)),
                "--end", format.string(from: at.addingTimeInterval(900)), "--predicate", "subsystem == \"org.sparkle-project.Sparkle\""]
    }

    /// log show 的输出 → 要抄进 update.log 的行：去掉表头和空行，最多留最后 200 行
    static func sparkleLines(_ output: String?) -> [String] {
        let lines = (output ?? "").split(separator: "\n").map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("Timestamp ") && !$0.hasPrefix("Filtering the log data") }
        return Array(lines.suffix(200))
    }

    /// 跑 /usr/bin/log，最多等 30 秒；起不来或超时返回 nil
    @Sendable static func runLog(_ arguments: [String]) -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = DispatchTime.now() + 30
        DispatchQueue.global().asyncAfter(deadline: deadline) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

/// 退出 App，先等窗口上的 sheet 摘掉。窗口挂着 sheet 时 `NSApp.terminate` 被 AppKit 忽略、不报错（macOS 27.0.1 实测）：
/// 更新弹窗里点「现在更新」，替换进程起来了、S2Arm 没退，等满 120 秒记 update_app_busy，界面上什么都没发生。
/// 每 `pollSeconds` 看一次：没有 sheet 了就退；到 `forcePolls` 次还挂着就主动摘；到 `maxPolls` 次照旧调一次退出、不再等。
@MainActor enum QuitAfterSheets {
    static let pollSeconds = 0.05, forcePolls = 20, maxPolls = 100

    static func run(windows: @escaping @MainActor () -> [NSWindow] = { NSApp.windows }, polls: Int = 0,
                    terminate: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        let attached = windows().filter { $0.attachedSheet != nil }
        if attached.isEmpty || polls >= maxPolls { terminate(); return }
        if polls >= forcePolls { for window in attached { if let sheet = window.attachedSheet { window.endSheet(sheet) } } }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(pollSeconds * 1_000_000_000))
            run(windows: windows, polls: polls + 1, terminate: terminate)
        }
    }
}
