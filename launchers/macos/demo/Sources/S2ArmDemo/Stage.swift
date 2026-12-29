// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import LauncherPadBridge
@testable import NXCore
@testable import NXLauncher
@testable import NXModel
@testable import NX2AppleUI
@testable import S2ArmAppleAdapter

/// 主窗口：换场景＝整个重来（新的假数据、新的模型、新的窗口），再直接开到那一页
@MainActor final class Stage: ObservableObject {
    static let shared = Stage()
    @Published var current: Scenario?
    @Published var opening = false
    @Published var problem = ""
    @Published var speed = Speed.normal { didSet { runner?.tick = speed.rawValue } }
    @Published var holding = false
    @Published var language = ProcessInfo.processInfo.environment["S2A_DEMO_LANG"] ?? UserDefaults.standard.string(forKey: "demo.lang") ?? "zh" { didSet { UserDefaults.standard.set(language, forKey: "demo.lang"); reopen() } }
    @Published var size = WindowSize.normal { didSet { applySize() } }
    enum Speed: Int, CaseIterable { case fast = 15, normal = 120, slow = 500; var title: String { ["快", "正常", "慢"][Self.allCases.firstIndex(of: self)!] } }
    enum WindowSize: String, CaseIterable {
        case normal = "一般", narrow = "窄", small = "最小"
        var size: CGSize { switch self { case .normal: CGSize(width: 1200, height: 720); case .narrow: CGSize(width: 800, height: 680); case .small: CGSize(width: 800, height: 450) } }
    }

    /// run.sh --size 给的窗口大小
    static let tourSize: CGSize? = { let n = (ProcessInfo.processInfo.environment["S2A_DEMO_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }; return n.count == 2 ? CGSize(width: n[0], height: n[1]) : nil }()
    private(set) var window: NSWindow?
    private(set) var model: S2ArmLauncherModel!
    private(set) var runner: DemoRunner!
    var picks = Picks()
    private var filled: [NSTextField] = []   // 留着引用：只记地址的话，下一个弹窗的栏位可能刚好用到同一个地址
    private var round = 0

    /// 选文件时自动带入哪几个
    struct Picks { var games = DemoFiles.locked + DemoFiles.plain + DemoFiles.broken, keys = DemoFiles.keys, p12 = DemoFiles.certs[0], profile = DemoFiles.profiles[0], folder = "示例游戏库"; var save = "示例冒险 20261224-2105.s2asave" }

    func reopen() { if let current { open(current) } }

    func open(_ s: Scenario) {
        round += 1; let mine = round
        current = s; opening = true; problem = ""; filled = []; picks = Picks()
        Task {
            do { try await build(s, mine) } catch is Superseded {} catch { problem = "\(error)" }
            if mine == round { opening = false; runner.tick = speed.rawValue }
        }
    }
    private var lang: Lang { Lang.find(language) ?? Lang.find("zh")! }
    struct Superseded: Error {}
    struct Stuck: Error, CustomStringConvertible { let description: String }

    private func build(_ s: Scenario, _ mine: Int) async throws {
        let frame = window?.frame
        if let old = window {
            model.closeAppleLogin(); model.stop(); model.stopPhone()
            for sheet in old.sheets { old.endSheet(sheet) }
            old.contentView = nil; old.close(); window = nil
        }
        // 上一个场景选过的东西不带到下一个（Demo 自己的设置，跟正式版分开）
        let d = UserDefaults.standard, keep = (d.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]).filter { $0.key.hasPrefix("demo.") }
        d.setPersistentDomain(keep.merging(["S2AControllerSimulate": true]) { $1 }, forName: Bundle.main.bundleIdentifier!)
        var args = d.volatileDomain(forName: UserDefaults.argumentDomain); args["AppleLanguages"] = [language == "zh" ? "zh-Hans" : language]; args["appLanguage"] = language
        d.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
        try DemoPaths.reset()

        var data = DemoScene(); s.data(&data)
        let r = DemoRunner(data); runner = r; r.tick = 2
        let signed = !(data.account["account"] as? String ?? "").isEmpty
        r.checks = [("xcode", "Xcode", "appStoreXcode", ["prepare", "ipa"], true), ("metal", "Metal 工具链", "downloadMetal", ["prepare", "ipa"], data.environmentReady || data.iosMissing),
                             ("ios_platform", "iOS 平台组件", "downloadIosPlatform", ["ipa"], data.environmentReady), ("apple_team", "签名账号", "appleLogin", [], signed)]
            .map { ["id": $0.0, "name": $0.1, "action": $0.2, "requiredFor": $0.3, "ok": $0.4] }
        let lib = DemoPaths.run.appendingPathComponent("library").path
        let m = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(privateRoot: DemoPaths.run, resources: DemoPaths.resources, library: lib, libraryId: "demo"), runner: r))
        model = m
        m.updateDriver = DemoUpdateDriver(m)
        if let cloud = data.cloud { try await setCloud(cloud, m, r) }
        m.setUILanguage(lang.sharedCode)
        let w = NSWindow(contentRect: CGRect(origin: .zero, size: size.size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "S2Arm Demo"; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = NSHostingView(rootView: LauncherView(model: m, brand: "S2Arm Demo").environmentObject(Localizer(lang)).environment(\.colorScheme, .dark))
        window = w
        if let frame { w.setFrame(frame, display: false) } else { w.setContentSize(Self.tourSize ?? size.size); placeFirst(w) }
        w.makeKeyAndOrderFront(nil)
        func check() throws { if mine != round { throw Superseded() } }
        try await until("读游戏库") { m.libraryLoaded && !m.loading }; try check()
        await m.loadPhoneOverview(probe: true, android: true); m.refreshUpdateHints(); try check()
        try await until("检查环境") { !m.checking && !m.checks.isEmpty }; try check()
        m.selectedID = data.games.first?["id"] as? String
        try await pause(250); try check()
        try await s.go(self); try check()
    }

    /// iCloud 同步换成临时文件夹里的一个假 iCloud，同步是真的在跑，只是两边都是假的
    private func setCloud(_ state: String, _ m: S2ArmLauncherModel, _ r: DemoRunner) async throws {
        let folder = DemoPaths.run.appendingPathComponent("iCloud/S2Arm Saves"), d = UserDefaults.standard, game = "fixture"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try m.setCloudFolder(folder)
        var record = S2ArmLauncherModel.CloudRecord()
        if state == "conflict" {   // 先当成另一台 Mac 传一份上去，再换回这台、存档也变了
            d.set("demo-other", forKey: S2ArmLauncherModel.cloudDeviceKey)
            r.scene.saves.now?.content = "other"; _ = await m.cloudSync(game)
            for case let f as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! {
                guard let raw = try? Data(contentsOf: f), var o = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any], o["deviceName"] != nil else { continue }
                o["deviceName"] = "示例 MacBook"; try JSONSerialization.data(withJSONObject: o).write(to: f)
            }
            d.set("demo-this", forKey: S2ArmLauncherModel.cloudDeviceKey)
            for key in d.dictionaryRepresentation().keys where key.hasPrefix("S2ASaveSync.base.") { d.removeObject(forKey: key) }
            r.scene.saves.now?.content = "m0"; record.result = .conflict
        } else if state == "failed" { record.result = .failed; record.why = Localizer(lang).t("save.cloud.notDownloaded")
        } else if state == "fine" { record.result = .fine; record.at = Date().addingTimeInterval(-420) }
        m.setCloudRecord(record, game)
    }

    // MARK: 场景用的动作

    func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    func until(_ what: String, seconds: Double = 12, _ ok: () -> Bool) async throws {
        let mine = round, end = Date().addingTimeInterval(seconds)
        while !ok() {
            if mine != round { throw Superseded() }
            if Date() > end { throw Stuck(description: "停在：\(what)") }
            try await Task.sleep(for: .milliseconds(30))
        }
    }
    /// 按下画面上的控件（标识）；最上层的弹窗优先
    func press(_ id: String) async throws {
        var found: Any?, done = false
        try await until("找不到按钮 \(id)", seconds: 5) {
            if model.gamepad.pointerActivate(id) { done = true; return true }   // 和手柄按确认同一条路
            guard let w = window else { return false }
            var stack = [w]; while let next = stack.last?.attachedSheet { stack.append(next) }
            stack += stack.flatMap { $0.childWindows ?? [] }   // 浮出的菜单
            for v in stack.reversed() {
                if let e = LauncherPadNavigation.elements(v).first(where: { S2ALauncherAX.identifier($0) == id && S2ALauncherAX.enabled($0) }) { found = e; return true }
            }
            return false
        }
        if !done, !S2ALauncherAX.press(found!) { throw Stuck(description: "按不下 \(id)") }
        try await pause(200)
    }
    func game(_ id: String = "fixture") -> GameSummary { model.games.first { $0.id == id }! }
    func platforms(_ want: Set<ExportPlatform>) { for p in ExportPlatform.allCases where model.exportTargets.contains(p) != want.contains(p) { model.toggleExport(p) } }
    func finished(_ s: @autoclosure () -> JobSession?) -> Bool { if case .finished = s()?.phase { return true }; return false }
    /// 假装接上这种手柄：只换画面上的键，没有真的手柄
    func pad(_ family: ControllerFaceFamily, sideways: Int? = nil) {
        let nav = model.gamepad; nav.source.updatePresentation = { _, _ in }
        nav.presentation.symbols = ControllerFaceMapping.identity.symbols(for: family, sideways: sideways); nav.presentation.connected = true
    }
    /// 照正常速度跑到一半停住
    func hold(_ at: Double, _ state: String? = nil) { runner.holdAt = at; runner.holdState = state; runner.tick = 20 }
    func resume() { runner.holdAt = nil }
    func files(_ names: [String]) -> [URL] { names.map(DemoFiles.url) }
    func login(fail: String? = nil, reason: String? = nil) async throws {
        runner.scene.fail["appleLogin"] = fail
        model.openAppleLogin(host: "main", reason: reason)
        try await until("登录弹窗") { window?.attachedSheet != nil }; try await pause(400)
    }

    // MARK: 要输入的地方自动带入假数据

    /// 每 0.3 秒看一次：空的密码、账号、验证码框各带入一次。带入之后可以自己改
    func tick() {
        let h = runner?.holding ?? false; if h != holding { holding = h }
        guard let w = window, let top = w.attachedSheet.map({ s in var t = s; t.preventsApplicationTerminationWhenModal = false; while let n = t.attachedSheet { t = n; t.preventsApplicationTerminationWhenModal = false }; return t }), let root = top.contentView else { return }
        func fields(_ v: NSView) -> [NSTextField] { ((v as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + v.subviews.flatMap(fields) }
        let all = fields(root)
        if let secure = all.first(where: { $0 is NSSecureTextField }) {
            guard secure.isEnabled else { return }
            if model.appleLoginHost != nil, let mail = all.first(where: { !($0 is NSSecureTextField) }) { fill(mail, "demo@example.com", in: top) }
            fill(secure, "demo-1234", in: top)
        } else if case .needCode = model.appleLoginPhase, let code = all.first { fill(code, "123456", in: top) }
    }
    /// 在主窗口第几个输入框打字
    func type(_ text: String, into n: Int) {
        func fields(_ v: NSView) -> [NSTextField] { ((v as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + v.subviews.flatMap(fields) }
        guard let w = window, let root = w.contentView else { return }
        let all = fields(root); guard all.indices.contains(n) else { note("找不到输入框"); return }
        w.makeFirstResponder(all[n]); all[n].currentEditor()?.insertText(text)
    }
    private func fill(_ f: NSTextField, _ text: String, in w: NSWindow) {
        guard !filled.contains(where: { $0 === f }) else { return }
        filled.append(f); guard f.stringValue.isEmpty else { return }
        w.makeFirstResponder(f); f.currentEditor()?.insertText(text)
    }

    /// 选文件：不开真的文件面板，直接当成选了示例文件
    func pick(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
        var names: [String]
        let types = Set(panel.allowedContentTypes.compactMap(\.preferredFilenameExtension))
        if let open = panel as? NSOpenPanel {
            if open.canChooseDirectories, !open.canChooseFiles { names = [picks.folder] }
            else if types.contains("p12") || types.contains("pfx") { names = [picks.p12] }
            else if types.contains("mobileprovision") { names = [picks.profile] }
            else if types.contains("keys") || model.showKeys || (model.showAddGames && model.importPage == .results) { names = [picks.keys] }
            else if types.contains("zip"), open.canChooseDirectories { names = [picks.save] }
            else if model.showAddGames || types.isEmpty { names = picks.games }
            else { note("这里还没有准备示例文件"); return .cancel }
        } else { names = [panel.nameFieldStringValue.isEmpty ? "Demo 导出" : panel.nameFieldStringValue] }
        let urls = files(names), type: AnyClass = object_getClass(panel)!
        let many: @convention(block) (AnyObject) -> NSArray = { _ in urls as NSArray }, one: @convention(block) (AnyObject) -> NSURL? = { _ in urls.first as NSURL? }
        class_replaceMethod(type, NSSelectorFromString("URLs"), imp_implementationWithBlock(many), "@@:")
        class_replaceMethod(type, NSSelectorFromString("URL"), imp_implementationWithBlock(one), "@@:")
        return .OK
    }
    func note(_ s: String) { problem = s }

    // MARK: 环境开关：改假数据再让画面重读

    func change(_ edit: (inout DemoScene) -> Void) {
        guard let runner, let model else { return }
        edit(&runner.scene)
        Task { model.refresh(); model.refreshAppleAccount(); model.refreshInstallMode(silent: true); await model.loadPhoneOverview(probe: true, android: true); if model.exportSheet != nil { model.loadExportPhones() } }
        objectWillChange.send()
    }

    private func applySize() { guard let w = window else { return }; let top = w.frame.maxY; w.setContentSize(size.size); w.setFrameTopLeftPoint(NSPoint(x: w.frame.minX, y: top)) }
    private func placeFirst(_ w: NSWindow) {
        guard let v = NSScreen.main?.visibleFrame else { return }
        w.setFrameOrigin(NSPoint(x: min(v.minX + Console.width + 24, max(v.minX, v.maxX - w.frame.width)), y: v.maxY - w.frame.height - 12))
    }
}
