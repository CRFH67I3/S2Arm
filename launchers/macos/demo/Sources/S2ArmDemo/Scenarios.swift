// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import Foundation
@testable import NX2AppleUI
@testable import S2ArmAppleAdapter

/// 一个场景：开场数据 ＋ 直接走到哪一页。figma＝设计稿里对应的画面编号，可以不写
struct Scenario: Identifiable {
    let id: String, title: String
    var figma = ""
    var data: (inout DemoScene) -> Void = { _ in }
    let go: @MainActor (Stage) async throws -> Void
}
struct ScenarioGroup: Identifiable { let id: String; let items: [Scenario] }

@MainActor enum Scenarios {
    static let groups = [games, keys, export, sheet, batch, login, console, signing, tv, saves, sgrade, pads, others]
    static var all: [Scenario] { groups.flatMap(\.items) }

    private static func signedOut(_ d: inout DemoScene) { d.account = ["account": "", "enabled": true] }
    private static func ready(_ d: inout DemoScene) { d.environmentReady = true }
    private static func editPhone(_ change: [String: Any], only: Bool = true) -> (inout DemoScene) -> Void {
        { d in d.phones = only ? [DemoLibrary.phone().merging(change) { $1 }] : [DemoLibrary.phone().merging(change) { $1 }, DemoLibrary.pad()] }
    }
    private static func importing(_ names: [String], pickKeys: String = DemoFiles.keys, done: Bool = true) -> @MainActor (Stage) async throws -> Void {
        { s in
            s.picks.games = names; s.picks.keys = pickKeys
            s.model.importGames(s.files(names), partialResults: true)
            if done { try await s.until("检查游戏") { !s.model.busy } }
        }
    }

    // MARK: 新增游戏

    static let games = ScenarioGroup(id: "新增游戏", items: [
        Scenario(id: "add", title: "选游戏文件", figma: "R07-01") { $0.model.openAddGames() },
        Scenario(id: "add-plain", title: "不需要密钥的游戏", figma: "R07-X08", data: { $0.keys = false }, go: importing(DemoFiles.plain)),
        Scenario(id: "add-locked", title: "全部需要密钥，还没放", figma: "R07-X13", data: { $0.keys = false }, go: importing(DemoFiles.locked)),
        Scenario(id: "add-mixed", title: "混合：免密钥、需要密钥、坏文件", figma: "R07-X12", data: { $0.keys = false }, go: importing(DemoFiles.plain + DemoFiles.locked + [DemoFiles.broken[0]])),
        Scenario(id: "add-broken", title: "有坏文件", figma: "R07-03", go: importing(DemoFiles.locked + DemoFiles.broken)),
        Scenario(id: "add-all-broken", title: "全部是坏文件", go: importing(DemoFiles.broken)),
        Scenario(id: "add-nobase", title: "只有更新，缺本体", go: importing([DemoFiles.partial, DemoFiles.locked[0]])),
        Scenario(id: "add-owned", title: "游戏库里已经有", go: importing([DemoFiles.owned])),
        Scenario(id: "add-checking", title: "正在检查很多款（停住）", figma: "R07-X09") { s in
            s.hold(0.4); try await importing(DemoFiles.many, done: false)(s); try await s.until("检查到一半") { s.runner.holding }
        },
        Scenario(id: "add-many-broken", title: "很多款里有坏文件", figma: "R07-X10", go: importing(DemoFiles.many + DemoFiles.broken + [DemoFiles.partial])),
    ])

    // MARK: 密钥

    private static func waiting(_ s: Stage, _ names: [String], _ key: String) async throws {   // 游戏先等着，再放密钥
        s.picks.keys = key; s.model.pendingImport = s.files(names); s.model.showKeys = true
        try await s.until("密钥弹窗") { s.window?.attachedSheet != nil }; try await s.pause(300)
    }
    static let keys = ScenarioGroup(id: "密钥", items: [
        Scenario(id: "key", title: "选密钥文件", figma: "R07-02", data: { $0.keys = false }) { s in try await waiting(s, [], DemoFiles.keys) },
        Scenario(id: "key-picked", title: "已选好文件", figma: "R07-X03", data: { $0.keys = false }) { s in
            try await waiting(s, DemoFiles.locked, DemoFiles.keys); try await s.press("import.keys.browse")
        },
        Scenario(id: "key-checking", title: "放好密钥，正在检查游戏（停住）", figma: "R07-X05", data: { $0.keys = false }) { s in
            try await waiting(s, DemoFiles.many, DemoFiles.keys); s.hold(0.3); s.model.importKeys(DemoFiles.url(DemoFiles.keys)); try await s.until("检查到一半") { s.runner.holding }
        },
        Scenario(id: "key-some", title: "密钥可以，有游戏是坏文件", figma: "R07-X02", data: { $0.keys = false }) { s in
            try await waiting(s, DemoFiles.locked + DemoFiles.broken, DemoFiles.keys); s.model.importKeys(DemoFiles.url(DemoFiles.keys))
            try await s.until("检查游戏") { !s.model.busy && s.model.importPage == .results }
        },
        Scenario(id: "key-old", title: "密钥太旧，全部读不了", figma: "R07-X11", data: { $0.keys = false }) { s in
            try await waiting(s, DemoFiles.locked, DemoFiles.oldKeys); s.model.importKeys(DemoFiles.url(DemoFiles.oldKeys))
            try await s.until("检查游戏") { !s.model.busy && s.model.importPage == .results }; s.picks.keys = DemoFiles.keys
        },
        Scenario(id: "key-bad", title: "密钥文件坏掉", data: { $0.keys = false }) { s in
            try await waiting(s, DemoFiles.locked, DemoFiles.badKeys); s.model.importKeys(DemoFiles.url(DemoFiles.badKeys))
            try await s.until("放密钥") { !s.model.busy && s.model.inlineFailure != nil }; s.picks.keys = DemoFiles.keys
        },
    ])

    // MARK: 出包

    /// 在出包页下载一个组件，等它没下成或装好
    private static func download(_ s: Stage, _ id: String, _ kind: JobSession.Kind, fails: Bool) async throws {
        s.platforms([.ios, .mac]); s.model.exportFor = "fixture-3"
        try await s.until("检查") { (kind == .downloadMetal ? s.model.missingMetal : s.model.missingIOS) != nil && !s.model.checking }
        try await s.press("export.download." + id)
        try await s.until(fails ? "没下成" : "装好", seconds: 30) { fails ? s.model.inlineFailure?.kind == kind : s.model.componentsReady.contains(kind) }
        try await s.pause(700)
    }
    private static func pack(_ s: Stage, _ p: [ExportPlatform], fail: String? = nil, done: Bool = true) async throws {
        s.runner.scene.fail["export"] = fail; s.platforms(Set(p))
        _ = s.model.export(s.game("fixture-3"), platforms: p)
        if done { try await s.until("出包") { s.finished(s.model.session) } }
    }
    private static func failed(_ id: String, _ title: String, _ code: String, _ figma: String = "") -> Scenario {
        Scenario(id: "pack-" + id, title: title, figma: figma, data: ready) { s in try await pack(s, [.ios], fail: code) }
    }
    static let export = ScenarioGroup(id: "出包", items: [
        Scenario(id: "pack", title: "出包页，可以开始", figma: "R03-01", data: ready) { s in s.platforms([.ios, .mac]); s.model.exportFor = "fixture-3" },
        Scenario(id: "pack-none", title: "还没选平台", figma: "R03-02", data: ready) { s in s.platforms([]); s.model.exportFor = "fixture-3" },
        Scenario(id: "pack-missing", title: "缺 Metal，还不能开始", figma: "R4") { s in s.platforms([.ios]); s.model.exportFor = "fixture-3"; try await s.until("检查") { s.model.missingMetal != nil } },
        Scenario(id: "pack-downloading", title: "正在下载 Metal（停住）", figma: "R4") { s in
            s.platforms([.ios, .mac]); s.model.exportFor = "fixture-3"; try await s.until("检查") { s.model.missingMetal != nil && !s.model.checking }
            s.hold(0.4); try await s.press("export.download.metal"); try await s.until("下载到一半") { s.runner.holding }
        },
        Scenario(id: "pack-download-quiet", title: "正在下载 Metal，苹果没报进度（停住）", figma: "N77-3") { s in
            s.runner.quietDownload = true
            s.platforms([.ios, .mac]); s.model.exportFor = "fixture-3"; try await s.until("检查") { s.model.missingMetal != nil && !s.model.checking }
            s.hold(0.4); try await s.press("export.download.metal"); try await s.until("下载到一半") { s.runner.holding }
        },
        Scenario(id: "pack-download-queue", title: "正在下载 Metal，iOS 平台组件排队（停住）", figma: "N77-1") { s in
            s.platforms([.ios, .mac]); s.model.exportFor = "fixture-3"; try await s.until("检查") { s.model.missingMetal != nil && s.model.missingIOS != nil && !s.model.checking }
            s.hold(0.4); try await s.press("export.download.metal"); try await s.press("export.download.ios_platform"); try await s.until("下载到一半") { s.runner.holding }
        },
        Scenario(id: "pack-download-ios", title: "正在下载 iOS 平台组件（停住）", figma: "N77-2", data: { $0.iosMissing = true }) { s in
            s.platforms([.ios, .mac]); s.model.exportFor = "fixture-3"; try await s.until("检查") { s.model.missingIOS != nil && !s.model.checking }
            s.hold(0.4); try await s.press("export.download.ios_platform"); try await s.until("下载到一半") { s.runner.holding }
        },
        Scenario(id: "pack-metal-failed", title: "Metal 没下成，重试", figma: "N79", data: { $0.fail["downloadMetal"] = "metal_download_unreachable" }) { try await download($0, "metal", .downloadMetal, fails: true) },
        Scenario(id: "pack-metal-failed-long", title: "Metal 没下成，原因很长", figma: "N79", data: { $0.fail["downloadMetal"] = "disk_full" }) { try await download($0, "metal", .downloadMetal, fails: true) },
        Scenario(id: "pack-ios-failed", title: "iOS 平台组件没下成，原因很长", figma: "N79", data: { $0.iosMissing = true; $0.fail["downloadIosPlatform"] = "disk_full" }) { try await download($0, "ios_platform", .downloadIosPlatform, fails: true) },
        Scenario(id: "pack-metal-ready", title: "Metal 装好了，提示留在原位", figma: "N79") { try await download($0, "metal", .downloadMetal, fails: false) },
        Scenario(id: "pack-ios-ready", title: "iOS 平台组件装好了", figma: "N79", data: { $0.iosMissing = true }) { try await download($0, "ios_platform", .downloadIosPlatform, fails: false) },
        Scenario(id: "pack-missing-ios", title: "只缺 iOS 平台组件", figma: "R4", data: { $0.iosMissing = true }) { s in
            s.platforms([.ios, .mac]); s.model.exportFor = "fixture-3"; try await s.until("检查") { s.model.missingIOS != nil }
        },
        Scenario(id: "pack-running", title: "出包中（停住）", figma: "R04-04", data: ready) { s in
            s.hold(0.6); try await pack(s, [.ios, .android], done: false); try await s.until("出包到一半") { s.runner.holding }
        },
        Scenario(id: "log-focus", title: "详细记录：手柄收合再展开，焦点留着", figma: "N43", data: ready) { s in
            s.hold(0.6); try await pack(s, [.ios, .android], done: false); try await s.until("出包到一半") { s.runner.holding }
            s.model.gamepad.handle(.down); try await s.until("焦点在详细记录") { s.model.gamepad.focus("job.log"); return s.model.gamepad.focusedID == "job.log" }
            s.model.gamepad.handle(.confirm); try await s.until("展开") { UserDefaults.standard.bool(forKey: "jobLogOpen") }; try await s.pause(500)
            guard s.model.gamepad.focusedID == "job.log" else { throw Wrong(description: "展开后焦点跑到 " + (s.model.gamepad.focusedID ?? "没有")) }
            s.model.gamepad.handle(.confirm); try await s.until("收合") { !UserDefaults.standard.bool(forKey: "jobLogOpen") }; try await s.pause(500)
            try await s.until("收合后焦点还在") { s.model.gamepad.focusedID == "job.log" }
            s.model.gamepad.handle(.confirm); try await s.until("再展开") { UserDefaults.standard.bool(forKey: "jobLogOpen") }
        },
        Scenario(id: "pack-stop-focus", title: "红色按钮停着焦点", figma: "N42", data: ready) { s in
            s.hold(0.6); try await pack(s, [.ios, .android], done: false); try await s.until("出包到一半") { s.runner.holding }
            s.model.gamepad.handle(.down); try await s.until("焦点在停止") { s.model.gamepad.focus("tasks.stop"); return s.model.gamepad.focusedID == "tasks.stop" }
        },
        Scenario(id: "pack-done", title: "出包完成", figma: "R04-06", data: ready) { s in try await pack(s, [.ios]) },
        Scenario(id: "pack-android", title: "Android 包完成", figma: "R04-09", data: ready) { s in try await pack(s, [.android]) },
        failed("disk", "失败：磁盘满了", "disk_full", "R04-07"),
        failed("memory", "失败：内存不够", "out_of_memory", "R04-07"),
        failed("shader", "失败：编译没过", "compilation_failed", "R04-07"),
        Scenario(id: "pack-delete", title: "还有任务时删除", figma: "R13-G", data: ready) { s in
            s.hold(0.3); try await pack(s, [.ios], done: false); try await s.until("出包到一半") { s.runner.holding }
            s.model.closeTasks(); s.model.selectedID = "fixture-3"; try await s.pause(300)
            try await s.press("hero.more"); try await s.pause(300); try await s.press("more.delete"); try await s.until("删除弹窗") { s.window?.attachedSheet != nil }
        },
        Scenario(id: "pack-stop", title: "停止出包前确认", figma: "R07-I", data: ready) { s in
            s.hold(0.3); try await pack(s, [.ios, .android], done: false); try await s.until("出包到一半") { s.runner.holding }
            try await s.press("tasks.stop"); try await s.until("确认") { s.window?.attachedSheet != nil }
        },
        Scenario(id: "pack-cancel", title: "自己取消", figma: "R04-08", data: ready) { s in
            s.hold(0.5); try await pack(s, [.ios], done: false); try await s.until("出包到一半") { s.runner.holding }
            s.model.stop(); try await s.until("取消") { s.finished(s.model.session) }; s.resume()
        },
    ])

    // MARK: 导出和安装

    private static func devices(_ s: Stage, fail: [String: String] = [:], hold: Bool = false) async throws {
        s.runner.scene.fail = fail
        if hold { s.hold(0.6) }
        s.model.runExportPlan(s.game(), ExportPlan(sign: "appleId", devices: [.init(key: "D1", kind: "iPhone", name: "示例 iPhone"), .init(key: "D2", kind: "iPad", name: "示例 iPad")], layout: "shell"))
        s.model.openTasks()
        if hold { try await s.until("安装到一半") { s.runner.holding } } else { try await s.until("安装") { s.model.exportFlows["fixture"]?.running == false } }
    }
    static let sheet = ScenarioGroup(id: "导出和安装", items: [
        Scenario(id: "sheet", title: "导出，用 Apple ID", figma: "R03-04", data: ready) { $0.model.openExportSheet("fixture") },
        Scenario(id: "sheet-cert", title: "导出，用我的证书", figma: "R03-05", data: { ready(&$0); $0.cert = "dev"; $0.signMode = "devCert" }) { s in s.model.openExportSheet("fixture"); try await s.until("读证书") { s.model.devCert?.imported == true }; try await s.pause(300); try await s.press("exportsheet.sign.devCert") },
        Scenario(id: "sheet-self", title: "导出 IPA，自己签", figma: "R03-06", data: { ready(&$0); $0.signMode = "external" }) { $0.model.openExportSheet("fixture") },
        Scenario(id: "sheet-empty", title: "没登录、没接设备", figma: "R03-07", data: { ready(&$0); signedOut(&$0); $0.phones = []; $0.android = false; $0.tvs = [] }) { $0.model.openExportSheet("fixture") },
        Scenario(id: "install", title: "安装中（停住）", figma: "R04-11", data: ready) { try await devices($0, hold: true) },
        Scenario(id: "install-done", title: "两台都装好", figma: "R04-12", data: ready) { try await devices($0) },
        Scenario(id: "install-locked", title: "iPhone 锁定，iPad 装好", figma: "R04-12", data: ready) { try await devices($0, fail: ["install@D1": "device_locked"]) },
        Scenario(id: "install-all", title: "两台都没装成", data: ready) { try await devices($0, fail: ["install@D1": "free_app_limit", "install@D2": "device_not_connected"]) },
        Scenario(id: "install-limit", title: "免费账号 App 数量满了", data: ready) { try await devices($0, fail: ["install": "free_app_limit"]) },
    ])

    // MARK: Apple 登录

    private static func submit(_ s: Stage) async throws {
        s.tick(); try await s.pause(150); try await s.press("appleLogin.signIn")
    }
    private static func code(_ s: Stage) async throws {
        try await submit(s); try await s.until("要验证码") { if case .needCode = s.model.appleLoginPhase { true } else { false } }
        try await s.pause(200); s.tick(); try await s.pause(150)
    }
    private static func ended(_ s: Stage) async throws {
        try await s.until("登录结果") { switch s.model.appleLoginPhase { case .failed, .done: true; default: false } }
    }
    static let login = ScenarioGroup(id: "Apple 登录", items: [
        Scenario(id: "login", title: "账号密码（已填好）", figma: "R03-08", data: signedOut) { try await $0.login(); $0.tick() },
        Scenario(id: "login-code", title: "验证码（已填好）", figma: "R03-09", data: signedOut) { try await $0.login(); try await code($0) },
        Scenario(id: "login-sms", title: "改用短信", data: signedOut) { s in
            try await s.login(); try await code(s); try await s.press("appleLogin.sms")
            try await s.until("短信验证码") { if case .needCode(let p) = s.model.appleLoginPhase { p.sms } else { false } }
        },
        Scenario(id: "login-done", title: "登录成功", data: { signedOut(&$0); $0.loginCode = false }) { try await $0.login(); try await submit($0); try await ended($0) },
        Scenario(id: "login-wrong", title: "账号或密码不对", figma: "R03-X01", data: signedOut) { try await $0.login(fail: "apple_id_wrong"); try await submit($0); try await ended($0) },
        Scenario(id: "login-badcode", title: "验证码不对", data: signedOut) { s in
            try await s.login(fail: "two_factor_wrong"); try await code(s); try await s.press("appleLogin.confirm"); try await ended(s)
        },
        Scenario(id: "login-refused", title: "苹果拒绝登录", data: signedOut) { try await $0.login(fail: "apple_login_refused"); try await submit($0); try await ended($0) },
        Scenario(id: "login-offline", title: "连不上苹果服务器", data: signedOut) { try await $0.login(fail: "apple_server_unreachable"); try await submit($0); try await ended($0) },
        Scenario(id: "login-wait", title: "要先等 60 秒", data: { signedOut(&$0); $0.loginWait = 60 }) { s in
            try await s.login(); try await submit(s); try await s.until("倒数") { s.model.appleLoginCool != nil }
        },
        Scenario(id: "login-expired", title: "登录已过期", figma: "R03-10") { try await $0.login(reason: "expired"); $0.tick() },
    ])

    // MARK: iPhone 总控台

    private static func openConsole(_ s: Stage) async throws { s.model.openConsoleFromTopBar(); try await s.pause(300) }
    private static func phone(_ id: String, _ title: String, _ figma: String, _ change: [String: Any]) -> Scenario {
        Scenario(id: "phone-" + id, title: title, figma: figma, data: editPhone(change), go: openConsole)
    }
    private static func days(_ n: Double) -> [String: Any] { ["expiresAtEstimate": Date().addingTimeInterval(n * 86400 - 60).timeIntervalSince1970] }
    private static var latest: [[String: Any]] { DemoLibrary.games.map { ["gameId": $0["id"]!, "state": "latest", "reasons": [String](), "dataOnComputer": true] } }
    private static func updateShell(_ s: Stage, fail: String? = nil) async throws {
        try await openConsole(s); s.runner.scene.fail["installUpdate"] = fail
        s.model.updatePhone(acceptStale: false, repack: [], language: s.model.dynamicLanguage, device: "D1"); s.model.openTasks()
    }
    static let console = ScenarioGroup(id: "iPhone 总控台", items: [
        Scenario(id: "phone-none", title: "还没连过 iPhone", figma: "R02-03", data: { $0.phones = []; $0.android = false }, go: openConsole),
        phone("latest", "全部最新", "R02-01", ["games": latest]),
        phone("suggested", "有游戏建议更新", "R02-01", [:]),
        phone("empty", "还没安装 S2Arm", "", ["installed": false, "installedBy": NSNull(), "version": "", "previousVersion": NSNull(), "games": [[String: Any]]()]),
        phone("old", "S2Arm 有新版", "", ["shellCurrent": false, "version": "0.8.4"]),
        phone("soon", "快到期（剩 2 天）", "", days(2)),
        phone("expired", "已过期", "", days(-1)),
        phone("offline", "没连接", "", ["online": NSNull(), "lastSeen": Date().addingTimeInterval(-7200).timeIntervalSince1970]),
        phone("external", "用别的工具装的", "", ["installedBy": "external", "actions": ["exportShellIpa", "pushS2arm", "exportS2arm", "handOverIdentity"]]),
        phone("same", "在另一台电脑装的", "", ["installedBy": "external", "sameAccount": true, "actions": ["updateShell", "pushS2arm", "exportS2arm", "handOverIdentity"]]),
        Scenario(id: "phone-choice", title: "装了两个 S2Arm", figma: "R02-02", data: { $0.phones = [DemoLibrary.phone(choice: true)] }, go: openConsole),
        Scenario(id: "choice-done", title: "选好另一台电脑装的那个", figma: "N45-4", data: { $0.phones = [DemoLibrary.phone(choice: true)] }) { s in
            try await openConsole(s); s.model.chooseApp(device: "D1", bundleId: "io.s2arm.games.teamfixc"); try await s.pause(1500)
        },
        Scenario(id: "choice-here-long", title: "用这台电脑装的，团队名很长", figma: "N45-4", data: {
            var p = DemoLibrary.phone(choice: true); p["needsChoice"] = nil
            p["signing"] = ["mode": "appleId", "team": "TEAMFIXA", "teamName": "Example Interactive Entertainment Studio Incorporated"]
            $0.phones = [p]
        }, go: openConsole),
        Scenario(id: "choice-tools-long", title: "用工具装的那个", figma: "N45-4", data: {
            var p = DemoLibrary.phone(choice: true); p["needsChoice"] = nil; p["installedBy"] = "external"; p["bundleId"] = "com.altstore.s2arm.TEAMFIXB"
            $0.phones = [p]
        }, go: openConsole),
        Scenario(id: "choice-focus", title: "选 S2Arm：导航停在第一列", figma: "N44", data: { $0.phones = [DemoLibrary.phone(choice: true)] }) { s in
            try await openConsole(s); s.model.gamepad.handle(.down); try await land(s, "console.chooseApp.io.s2arm.games.teamfixa")
        },
        Scenario(id: "choice-hover", title: "选 S2Arm：鼠标指着第一列", figma: "N44", data: { $0.phones = [DemoLibrary.phone(choice: true)] }) { s in
            try await openConsole(s); try await s.pause(500)
            guard let w = s.window, let t = s.model.gamepad.targets(in: w).first(where: { $0.id == "console.chooseApp.io.s2arm.games.teamfixa" }) else { return }
            let top = NSScreen.screens[0].frame.maxY
            for d in [0.0, 6, 0] {   // 鼠标真的移过去，再把移动事件直接交给窗口（不用辅助使用权限）
                CGWarpMouseCursorPosition(CGPoint(x: t.frame.midX + d, y: top - t.frame.midY))
                let at = w.convertPoint(fromScreen: NSPoint(x: t.frame.midX + d, y: t.frame.midY))
                if let e = NSEvent.mouseEvent(with: .mouseMoved, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { w.sendEvent(e); w.contentView?.mouseMoved(with: e) }
                try await s.pause(200)
            }
        },
        Scenario(id: "phone-failed", title: "连接失败", figma: "R02-X01", data: { $0.phones = []; $0.android = false; $0.fail = ["installUpdate": "device_not_connected"] }) { s in
            try await openConsole(s); try await s.press("console.intro.start"); try await s.until("连接失败") { s.finished(s.model.lastPhoneSession) }; try await openConsole(s)
        },
        Scenario(id: "phone-updating", title: "正在更新游戏（停住）", figma: "R02-04") { s in
            try await openConsole(s); s.runner.scene.fail["pushSelected@fixture-1"] = "device_locked"; s.runner.tick = 60
            s.model.updateSelected(ids: ["FIXTURE-1", "FIXTURE-2", "FIXTURE-3"], device: "D1"); s.model.updateSelected(ids: ["FIXTURE-2"], device: "D2")
            try await s.until("第一款没传成") { s.model.consolePushes().values.contains { $0.state == .failed } }
            s.hold(0.5); try await s.until("更新到一半") { s.runner.holding }
        },
        Scenario(id: "phone-updating-other", title: "看着另一台，这台排队中", figma: "R02-04") { s in
            try await openConsole(s); s.hold(0.5); s.model.updateSelected(ids: ["FIXTURE-1", "FIXTURE-2"], device: "D1"); s.model.updateSelected(ids: ["FIXTURE-2"], device: "D2")
            try await s.until("更新到一半") { s.runner.holding }; s.model.switchConsole(to: .iphone("D2")); try await s.pause(300)
        },
        Scenario(id: "phone-wait-unlock", title: "等待解锁", figma: "R13") { s in
            try await openConsole(s); s.hold(0.6, "unlock"); s.model.updateSelected(ids: ["FIXTURE-1", "FIXTURE-2"]); try await s.until("等待") { s.runner.holding }; s.model.openTasks()
        },
        Scenario(id: "phone-wait-line", title: "等待重新连接", figma: "R13") { s in
            try await openConsole(s); s.hold(0.6, "reconnect"); s.model.updateSelected(ids: ["FIXTURE-1", "FIXTURE-2"]); try await s.until("等待") { s.runner.holding }; s.model.openTasks()
        },
        Scenario(id: "phone-stop-cut", title: "停止已经传了一部分的更新", figma: "R28") { s in
            try await openConsole(s); s.hold(0.6, "wrote"); s.model.updateSelected(ids: ["FIXTURE-1", "FIXTURE-2"]); try await s.until("更新到一半") { s.runner.holding }
            s.model.openTasks(); try await s.press("tasks.stop")
        },
        Scenario(id: "phone-one-failed", title: "三款里一款没更新成功", figma: "R04-10") { s in
            try await openConsole(s); s.runner.scene.fail["pushSelected@fixture-1"] = "push_failed"
            s.model.updateSelected(ids: ["FIXTURE", "FIXTURE-1", "FIXTURE-2"]); try await s.until("更新游戏") { s.finished(s.model.lastPhoneSession) }
        },
        Scenario(id: "phone-push-failed", title: "更新游戏失败", figma: "R04-10") { s in
            try await openConsole(s); s.runner.scene.fail["pushSelected"] = "device_not_connected"
            s.model.updateSelected(ids: ["FIXTURE-1", "FIXTURE-2"]); try await s.until("更新游戏") { s.finished(s.model.phoneSession) }; s.model.openTasks()
        },
        Scenario(id: "phone-shell", title: "正在更新 S2Arm（停住）", figma: "R04-03", data: editPhone(["shellCurrent": false, "version": "0.8.4"])) { s in
            s.hold(0.5); try await updateShell(s); try await s.until("更新到一半") { s.runner.holding }
        },
        Scenario(id: "phone-shell-done", title: "S2Arm 更新完成", data: editPhone(["shellCurrent": false, "version": "0.8.4"])) { s in
            try await updateShell(s); try await s.until("更新") { s.finished(s.model.phoneSession) }
        },
        Scenario(id: "phone-shell-failed", title: "S2Arm 更新失败", figma: "R04-X05", data: editPhone(["shellCurrent": false, "version": "0.8.4"])) { s in
            try await updateShell(s, fail: "device_locked"); try await s.until("更新") { s.finished(s.model.phoneSession) }
        },
        Scenario(id: "phone-restore", title: "正在装回上一版（停住）", figma: "R02-X06") { s in
            try await openConsole(s); s.hold(0.5); s.model.restorePhone(device: "D1"); try await s.until("装到一半") { s.runner.holding }
        },
        Scenario(id: "phone-restoring", title: "装回上一版：正在安装，不能停", figma: "R29") { s in
            try await openConsole(s); s.hold(0.8, "installing"); s.model.restorePhone(device: "D1"); try await s.until("正在安装") { s.runner.holding }; s.model.openTasks()
        },
        Scenario(id: "phone-restore-cancel", title: "装回上一版：还没开始安装，问要不要取消", figma: "R28") { s in
            try await openConsole(s); s.hold(0.3); s.model.restorePhone(device: "D1"); try await s.until("准备") { s.runner.holding }; s.model.openTasks(); try await s.press("tasks.cancel")
        },
        Scenario(id: "phone-restored", title: "装回上一版完成", figma: "R02-X07") { s in
            try await openConsole(s); s.model.restorePhone(device: "D1"); try await s.until("装回上一版") { s.finished(s.model.lastPhoneSession) }
        },
        Scenario(id: "phone-android", title: "Android 手机", figma: "R02-X02", data: { $0.phones = [] }) { s in try await openConsole(s); s.model.consolePlatform = .android },
    ])

    // MARK: 签署管理

    private static func openSigning(_ s: Stage, _ device: String = "D1", _ then: String...) async throws {
        try await openConsole(s); if device == "T1" { try await s.until("读到电视") { !s.model.appleTVs.isEmpty } }
        let tv = s.model.appleTVs.first { $0["id"] as? String == device }
        s.model.openSigning(tv.map(S2ArmLauncherModel.tvDevice) ?? s.model.taskDevice(device)!, host: "main")
        try await s.until("签署管理") { s.window?.attachedSheet != nil }; try await s.pause(700)
        for id in then { try await s.press(id); try await s.pause(500) }
    }
    private static let mineApp = "sign.app.delete.io.s2arm.games.teamfixa"
    static let signing = ScenarioGroup(id: "签署管理", items: [
        Scenario(id: "sign", title: "签署管理：两个团队、两个 S2Arm", figma: "20:19987", data: { $0.cert = "dev" }) { try await openSigning($0) },
        Scenario(id: "sign-self", title: "自签：在手机上导入证书", figma: "34:49610", data: { $0.signing["D1"] = ["mode": "external"] }) { try await openSigning($0) },
        Scenario(id: "sign-lc", title: "LiveContainer 里的 S2Arm", figma: "34:50433", data: {
            $0.apps = [["bundleId": "io.s2arm.games.teamfixa", "version": "0.8.6", "team": "TEAMFIXA", "mine": true, "using": false, "games": 3],
                       ["bundleId": "lc:com.kdt.livecontainer:S2Arm", "version": "0.8.6", "team": "", "mine": false, "using": true, "games": 1, "name": "LiveContainer · S2Arm"]]
        }) { try await openSigning($0) },
        Scenario(id: "sign-one", title: "只有一个团队", figma: "21:23169", data: { $0.cert = "dev"; $0.teams.removeFirst() }) { try await openSigning($0) },
        Scenario(id: "sign-expired", title: "登录已过期", figma: "21:23269", data: { $0.cert = "dev"; $0.signProblem = "apple_session_expired" }) { try await openSigning($0) },
        Scenario(id: "sign-team", title: "换团队", figma: "20:21678", data: { $0.cert = "dev" }) { try await openSigning($0, "D1", "sign.team.change") },
        Scenario(id: "sign-move", title: "换到不同团队，先确认", figma: "20:22548", data: { $0.cert = "dev" }) { try await openSigning($0, "D1", "sign.team.change", "sign.pick.TEAMPAID", "sign.choose", "sign.apply") },
        Scenario(id: "sign-delete", title: "删除手机上的一个 S2Arm") { try await openSigning($0, "D1", mineApp) },
        Scenario(id: "sign-remove", title: "移除设备", figma: "21:23404") { try await openSigning($0, "D1", "sign.remove") },
        Scenario(id: "sign-remove-offline", title: "移除设备：没连接，不能删手机上的", data: editPhone(["online": NSNull()])) { try await openSigning($0, "D1", "sign.remove") },
        Scenario(id: "sign-removing", title: "移除并删除：备份到一半（停住）", figma: "22:23557") { s in
            try await openSigning(s, "D1", "sign.remove", "sign.remove.also"); s.hold(0.42); try await s.press("sign.remove.do"); try await s.until("备份到一半") { s.runner.holding }
        },
        Scenario(id: "sign-remove-failed", title: "移除并删除：备份失败", figma: "22:23599", data: { $0.fail["deviceForget"] = "save_backup_failed" }) { s in
            try await openSigning(s, "D1", "sign.remove", "sign.remove.also", "sign.remove.do"); try await s.pause(4500)
        },
        Scenario(id: "sign-settings", title: "设置：新设备默认、各设备", figma: "20:21758", data: { $0.cert = "dev" }) { s in s.model.showEnvironment = true; try await s.press("settings.tab.iphone") },
        Scenario(id: "sign-default", title: "设置：新设备默认", data: { $0.cert = "dev" }) { s in s.model.showEnvironment = true; try await s.press("settings.tab.iphone"); try await s.press("settings.sign.default") },
    ])

    // MARK: Apple TV

    private static func openTV(_ s: Stage) async throws {
        try await openConsole(s); try await s.until("读到电视") { !s.model.appleTVs.isEmpty }; s.model.switchConsole(to: .appleTV("T1")); try await s.pause(400)
    }
    static let tv = ScenarioGroup(id: "Apple TV 总控台", items: [
        Scenario(id: "tv", title: "Apple TV 总控台", figma: "20:21973") { s in try await openTV(s); s.model.consoleTVSelection = ["FIXTURE-2", "FIXTURE-3"] },
        Scenario(id: "tv-pick", title: "选择设备", figma: "23:27543") { s in try await openTV(s); try await s.press("console.phonePicker") },
        Scenario(id: "tv-updating", title: "正在更新，另一款排队（停住）") { s in
            try await openTV(s); s.hold(0.5); s.model.updateAppleTV(["FIXTURE", "FIXTURE-2"], device: S2ArmLauncherModel.tvDevice(s.model.appleTVs[0])); try await s.until("传到一半") { s.runner.holding }
        },
        Scenario(id: "tv-backup", title: "立即备份：连不上电视", data: { $0.tvBackup = "unreachable" }) { s in try await openTV(s); try await s.press("console.tv.backup"); try await s.pause(1500) },
        Scenario(id: "tv-offline", title: "电视没连接", data: { $0.tvs[0]["online"] = false }) { try await openTV($0) },
        Scenario(id: "tv-new", title: "还没装过 S2Arm", data: { $0.tvs = [["id": "T1", "name": "客厅的 Apple TV", "online": true, "installed": false]] }) { try await openTV($0) },
        Scenario(id: "tv-sign", title: "签署管理：Apple TV", figma: "20:21586") { try await openSigning($0, "T1") },
        Scenario(id: "tv-sign-free", title: "签署管理：只能用免费团队", figma: "21:23127", data: { $0.needsPaid = [] }) { try await openSigning($0, "T1") },
        Scenario(id: "tv-team-id", title: "自己填 Team ID", figma: "20:22510") { try await openSigning($0, "T1", "sign.tv.fill") },
    ])

    // MARK: 批量出包/安装

    /// 十二款：没出过的、设备上最新的、建议重新出包的、装着旧版的都有
    static func batchGames(_ d: inout DemoScene) {
        d.environmentReady = true
        func game(_ id: String, _ name: String, _ on: Set<String> = [], cover: String? = nil) -> [String: Any] {
            var g = DemoLibrary.make(id, name, ["ready": on.contains("mac"), "needsPreparation": !on.contains("mac"), "iphoneReady": on.contains("ios"), "androidReady": on.contains("android"), "appleTvReady": on.contains("tv"), "sgrade": false])
            if let cover { g["cover"] = DemoLibrary.art(cover); g["banner"] = DemoLibrary.art(cover) }
            return g
        }
        d.games = [game("b1", "示例冒险", cover: "adventure"), game("b2", "示例赛车", ["ios", "android"], cover: "race"), game("b3", "示例海洋", ["ios"], cover: "ocean"),
                   game("b4", "示例派对", ["ios", "android", "mac"], cover: "party"), game("b5", "示例农场", cover: "farm"), game("b6", "示例乐园", ["ios", "mac"]),
                   game("b7", "示例网球", ["android"]), game("b8", "示例拼图"), game("b9", "示例钓鱼", ["mac"]), game("b10", "示例滑雪", ["ios"]), game("b11", "示例射箭"), game("b12", "示例高尔夫", ["android", "tv"])]
        d.hints = ["b3": ["rewriter"], "b6": ["rewriter"]]
        let on = ["b2": "latest", "b3": "latest", "b4": "suggested", "b10": "latest"]
        d.phones = [DemoLibrary.phone().merging(["games": d.games.map { g in ["gameId": g["id"]!, "state": on[g["id"] as! String] ?? "notPushed", "reasons": [String](), "dataOnComputer": true] as [String: Any] }]) { $1 }, DemoLibrary.pad()]
        d.androids = [("A1", "Pixel 9 Pro", ["b4": false, "b7": false])]
        d.tvs[0]["games"] = [["gameId": "b12", "matchesLibrary": true]]
    }
    private static func openBatch(_ s: Stage, _ added: [String] = [], _ press: String...) async throws {
        s.model.openBatch(added); try await s.until("读设备") { !s.model.batchReading }; try await s.pause(500)
        for id in press { try await s.press(id) }
    }
    private static let mixed = ["batch.rebuild.b6", "batch.android.b7", "batch.tvos.b1", "batch.android.b1", "batch.android.b2"]
    static let batch = ScenarioGroup(id: "批量出包/安装", items: [
        Scenario(id: "batch", title: "批量出包/安装", figma: "23:29998", data: batchGames) { s in try await openBatch(s); for id in mixed { try await s.press(id) } },
        Scenario(id: "batch-fresh", title: "刚打开：可更新的先勾好", data: batchGames) { try await openBatch($0) },
        Scenario(id: "batch-updates", title: "建议更新", figma: "23:34932", data: batchGames) { s in try await openBatch(s); for id in mixed.prefix(2) + ["batch.tab.updates"] { try await s.press(id) } },
        Scenario(id: "batch-search", title: "搜索", figma: "23:30574", data: batchGames) { s in try await openBatch(s); s.type("示例海", into: 0) },
        Scenario(id: "batch-search-none", title: "找不到游戏", data: batchGames) { s in try await openBatch(s); s.type("赛跑", into: 0) },
        Scenario(id: "batch-added", title: "从新增游戏进来，有读不了的文件", data: batchGames) { s in
            s.model.openBatch(["b8", "b11"], unrecognized: ImportSource.rows(in: ["sources": [["id": "bad", "path": "/Demo/坏掉的文件.nsp", "name": "坏掉的文件", "fileName": "坏掉的文件.nsp", "needsKeys": false, "status": "failed", "code": "source_incomplete", "reason": "", "diagnostic": ""]]]))
            try await s.until("读设备") { !s.model.batchReading }
        },
        Scenario(id: "batch-nodevice", title: "没有连上的设备", data: { batchGames(&$0); $0.phones = []; $0.android = false; $0.tvs = [] }) { try await openBatch($0) },
        Scenario(id: "batch-busy", title: "一批正在出，又打开这页", figma: "23:30933", data: batchGames) { s in
            try await openBatch(s, ["b1", "b8"]); s.hold(0.4); try await s.press("batch.start"); try await s.until("出包中") { s.runner.holding }; s.model.openBatchSetup(); try await s.until("读设备") { !s.model.batchReading }
        },
        Scenario(id: "batch-relink", title: "选择新位置：正在找原件（停住）", data: { d in
            batchGames(&d)
            for i in d.games.indices.prefix(3) { d.games[i]["missingFiles"] = [["name": "示例原件\(i + 1).nsp", "folder": "/Demo/下载"]] }
        }) { s in
            try await openBatch(s); try await s.until("缺原件") { s.model.batchDraft.filter { !$0.originals.isEmpty }.count == 3 }
            s.hold(0.5); s.model.findOriginals(s.model.batchDraft.filter { !$0.originals.isEmpty }.map(\.id), in: [URL(fileURLWithPath: "/Demo/新位置")])
            try await s.until("找到一半") { s.runner.holding }
        },
        Scenario(id: "batch-started", title: "按开始之后：出包（停住）", figma: "R31", data: batchGames) { s in
            try await openBatch(s); for id in mixed { try await s.press(id) }; s.hold(0.4); try await s.press("batch.start"); try await s.until("出包中") { s.runner.holding }
        },
        Scenario(id: "batch-devices", title: "按开始之后：设备（停住）", figma: "R31", data: batchGames) { s in
            try await openBatch(s); for id in mixed { try await s.press(id) }; s.hold(0.4); try await s.press("batch.start"); try await s.until("出包中") { s.runner.holding }; try await s.press("tasks.tab.device")
        },
        Scenario(id: "batch-done", title: "全部跑完", figma: "R31", data: batchGames) { s in
            try await openBatch(s); for id in mixed { try await s.press(id) }; try await s.press("batch.start")
            try await s.until("全部做完", seconds: 40) { s.model.tasks.count > 3 && !s.model.tasks.contains { $0.state.live } }
        },
    ])

    // MARK: 存档

    /// 打开存储空间的存档页；给了按钮就接着按
    private static func openSaves(_ s: Stage, _ then: String...) async throws {
        try await s.press("hero.more"); try await s.press("more.saves")
        try await s.until("存档页") { s.window?.attachedSheet != nil && s.model.saveDesk("fixture").shelf != nil }; try await s.pause(700)
        for id in then { try await s.press(id); try await s.pause(400) }
    }
    private static let padAway: (inout DemoScene) -> Void = { d in d.phones[1]["online"] = NSNull() }
    private static func cloud(_ state: String) -> (inout DemoScene) -> Void { { d in padAway(&d); d.cloud = state } }
    /// 选好哪一份、放到哪一台，按恢复
    private static func restore(_ s: Stage, _ from: SaveSource, _ to: String) async throws {
        try await openSaves(s); let desk = s.model.saveDesk("fixture"); desk.pick(from); desk.aim(to); try await s.pause(200); try await s.press("saves.restore")
    }
    private static func settled(_ s: Stage) async throws { try await s.until("恢复结束") { s.model.saveDesk("fixture").restore?.live == false } }
    private static func backed(_ s: Stage, _ place: String) async throws { try await openSaves(s, "saves.backup." + place); try await s.until("备份结束") { s.model.saveDesk("fixture").backing[place]?.live == false } }
    /// 导航停在这一颗上
    private static func land(_ s: Stage, _ id: String) async throws {
        try await s.until("导航 " + id) { s.model.gamepad.focus(id); return s.model.gamepad.focusedID == id }
    }
    static let saves = ScenarioGroup(id: "存档", items: [
        Scenario(id: "save", title: "存档页", figma: "24:66666", data: cloud("fine")) { try await openSaves($0) },
        Scenario(id: "save-device", title: "展开 iPhone 的备份", figma: "24:66925", data: cloud("fine")) { try await openSaves($0, "saves.place.mac", "saves.place.D1") },
        Scenario(id: "save-many", title: "很多备份", figma: "24:67225", data: { d in
            cloud("fine")(&d); d.saves.mac += (3..<24).map { .init(id: "m\($0)", kind: "manual", at: Date().addingTimeInterval(-Double($0) * 190_000), bytes: 18_432, content: "m\($0)") }
        }) { try await openSaves($0) },
        Scenario(id: "save-select", title: "选一份恢复", figma: "34:44759", data: cloud("fine")) { try await openSaves($0, "saves.row.mac.m1") },
        Scenario(id: "save-delete", title: "删除前确认", figma: "24:67875", data: cloud("fine")) { try await openSaves($0, "saves.row.mac.m1.trash") },
        Scenario(id: "save-focus", title: "导航停在一台上", figma: "24:68194", data: cloud("fine")) { s in try await openSaves(s); try await land(s, "saves.place.D1") },
        Scenario(id: "save-focus-row", title: "导航停在一份备份上：大小换成垃圾桶", figma: "24:71404", data: cloud("fine")) { s in try await openSaves(s); try await land(s, "saves.row.mac.m1") },
        Scenario(id: "save-twin", title: "以前留下的重复备份", figma: "24:71404", data: { d in cloud("fine")(&d); d.saves.mac[2].content = "m1" }) { try await openSaves($0) },
        Scenario(id: "save-empty", title: "还没有备份", figma: "24:69625", data: { d in cloud("fine")(&d); d.saves.mac = []; d.saves.phone = [] }) { try await openSaves($0) },
        Scenario(id: "save-long", title: "设备名称很长", figma: "24:73157", data: { d in cloud("fine")(&d); d.phones[0]["name"] = "客厅沙发旁边那台示例家庭共用的 iPhone 17 Pro Max" }) { s in try await openSaves(s); s.model.saveDesk("fixture").pick(.phone("p0")); s.model.saveDesk("fixture").aim("D1") },
        Scenario(id: "save-back-run", title: "iPhone 正在备份（停住）", figma: "24:70523", data: cloud("fine")) { s in try await openSaves(s); s.hold(0.5); try await s.press("saves.backup.D1"); try await s.until("备份到一半") { s.runner.holding } },
        Scenario(id: "save-back-mac", title: "Mac 正在备份（停住）", figma: "24:70376", data: cloud("fine")) { s in try await openSaves(s); s.hold(0.5); try await s.press("saves.backup.mac"); try await s.until("备份到一半") { s.runner.holding } },
        Scenario(id: "save-back-done", title: "备份完成", figma: "24:70696", data: cloud("fine")) { try await backed($0, "D1") },
        Scenario(id: "save-back-same", title: "内容没变，已更新时间", figma: "24:70376", data: { d in cloud("fine")(&d); d.saves.device["D1"] = "p0" }) { try await backed($0, "D1") },
        Scenario(id: "save-back-wait", title: "备份：等待解锁", figma: "24:70376", data: cloud("fine")) { s in try await openSaves(s); s.hold(0.2, "unlock"); try await s.press("saves.backup.D1"); try await s.until("等待解锁") { s.runner.holding } },
        Scenario(id: "save-back-failed", title: "没有备份成功", figma: "24:70376", data: { d in cloud("fine")(&d); d.fail["phoneSaveBackup"] = "save_backup_failed" }) { try await backed($0, "D1") },
        Scenario(id: "save-back-lost", title: "备份：连接中断", figma: "24:70376", data: { d in cloud("fine")(&d); d.fail["phoneSaveBackup"] = "device_disconnected" }) { try await backed($0, "D1") },
        Scenario(id: "save-back-none", title: "iPhone 上还没有存档", figma: "24:70376", data: { d in cloud("fine")(&d); d.saves.device["D1"] = nil }) { try await backed($0, "D1") },
        Scenario(id: "save-source", title: "选择存档的菜单", figma: "24:68423", data: cloud("fine")) { try await openSaves($0, "saves.source") },
        Scenario(id: "save-target", title: "恢复到哪一台的菜单", figma: "24:68769", data: cloud("fine")) { try await openSaves($0, "saves.target") },
        Scenario(id: "save-file", title: "其他备份文件：版本不同", figma: "24:72970", data: cloud("fine")) { s in
            try await openSaves(s); s.model.saveDesk("fixture").take(DemoFiles.url("示例冒险 20261224-2105.s2asave")); try await s.until("检查备份") { s.model.saveDesk("fixture").file != nil }
        },
        Scenario(id: "save-file-bad", title: "备份文件不能用：另一款游戏", figma: "24:72789", data: cloud("fine")) { s in
            try await openSaves(s); s.model.saveDesk("fixture").take(DemoFiles.url("另一款 示例赛车 20261224-2105.s2asave")); try await s.until("检查备份") { s.model.saveDesk("fixture").fileProblem != nil }
        },
        Scenario(id: "save-read", title: "恢复：先读取 iPhone（停住）", figma: "24:72196", data: cloud("fine")) { s in s.hold(0.4); try await restore(s, .deviceNow("D1"), "mac"); try await s.until("读取到一半") { s.runner.holding } },
        Scenario(id: "save-run", title: "恢复到 iPhone：还没写入，可以停（停住）", figma: "24:69049", data: cloud("fine")) { s in s.hold(0.3); try await restore(s, .mac("m1"), "D1"); try await s.until("备份到一半") { s.runner.holding } },
        Scenario(id: "save-write", title: "恢复到 iPhone：正在写入，不能停（停住）", figma: "24:69049", data: cloud("fine")) { s in s.hold(0.75); try await restore(s, .mac("m1"), "D1"); try await s.until("写到一半") { s.runner.holding } },
        Scenario(id: "save-wait", title: "恢复：等待解锁", figma: "24:71998", data: cloud("fine")) { s in s.hold(0.2, "unlock"); try await restore(s, .mac("m1"), "D1"); try await s.until("等待解锁") { s.runner.holding } },
        Scenario(id: "save-done", title: "恢复到 iPhone 完成", figma: "24:69334", data: cloud("fine")) { s in try await restore(s, .mac("m1"), "D1"); try await settled(s) },
        Scenario(id: "save-after", title: "恢复之后的清单", figma: "24:71476", data: cloud("fine")) { s in try await restore(s, .mac("m1"), "mac"); try await settled(s); try await s.press("saves.restore.done"); try await s.pause(500) },
        Scenario(id: "save-failed", title: "恢复失败：正在执行 S2Arm", figma: "24:72390", data: { d in cloud("fine")(&d); d.fail["phoneSaveRestore"] = "phone_app_running" }) { s in try await restore(s, .mac("m1"), "D1"); try await settled(s) },
        Scenario(id: "save-lost", title: "恢复写到一半断线", figma: "24:72590", data: { d in cloud("fine")(&d); d.fail["phoneSaveRestore"] = "device_disconnected" }) { s in try await restore(s, .mac("m1"), "D1"); try await settled(s) },
        Scenario(id: "save-cloud-off", title: "iCloud 没有开启", figma: "24:70242", data: padAway) { try await openSaves($0) },
        Scenario(id: "save-cloud-never", title: "iCloud 还没同步过", figma: "24:70242", data: cloud("never")) { try await openSaves($0) },
        Scenario(id: "save-cloud-failed", title: "iCloud 还没下载完", figma: "24:70242", data: cloud("failed")) { try await openSaves($0) },
        Scenario(id: "save-cloud-both", title: "两边的存档不同", figma: "24:70242", data: cloud("conflict")) { try await openSaves($0) },
        Scenario(id: "save-conflict", title: "两边的存档不同：选一份", figma: "24:74390", data: cloud("conflict")) { s in try await openSaves(s, "saves.cloud.sync"); try await s.until("选一份") { s.model.cloudConflict != nil }; try await s.pause(500) },
        Scenario(id: "save-cloud-settings", title: "从存档去 iCloud 设置", data: cloud("fine")) { s in try await openSaves(s, "saves.cloud.settings"); try await s.pause(800) },
    ])

    // MARK: 手柄

    private static func pads(_ id: String, _ title: String, _ family: ControllerFaceFamily, sideways: Int? = nil, figma: String = "23:57461", data: @escaping (inout DemoScene) -> Void = { _ in }, _ then: @escaping @MainActor (Stage) async throws -> Void = { _ in }) -> Scenario {
        Scenario(id: "pad-" + id, title: title, figma: figma, data: data) { s in s.pad(family, sideways: sideways); try await land(s, "card.fixture"); try await then(s) }
    }
    static let pads = ScenarioGroup(id: "手柄", items: [
        pads("ns", "首页：A B X Y", .nintendo, figma: "23:57053"),
        pads("ps", "首页：PS5", .playstation),
        pads("xbox", "首页：Xbox", .xbox),
        pads("side", "首页：单只 Joy-Con 横拿", .nintendo, sideways: 1),
        pads("button", "停在别的按钮：写确认", .nintendo, figma: "24:74649") { try await land($0, "hero.more") },
        pads("build", "还没出包：写出包", .nintendo, figma: "24:74649", data: { d in d.games[0].merge(["ready": false, "needsPreparation": true, "iphoneReady": false, "androidReady": false, "appleTvReady": false]) { $1 } }),
        pads("sheet", "弹窗底栏的键", .playstation) { s in s.model.openExportSheet("fixture"); try await s.pause(500) },
        pads("saves", "存档页的键", .nintendo, data: cloud("fine")) { s in try await openSaves(s); try await land(s, "saves.place.D1") },
    ])

    // MARK: 其他页面

    /// 除了示例赛车，都还没有 S 级优化
    static func sgradeGames(_ d: inout DemoScene) { for i in d.games.indices where i != 1 { d.games[i]["sgrade"] = false } }
    static let sgrade = ScenarioGroup(id: "S 级优化升级", items: [
        Scenario(id: "sgrade", title: "选要升级的游戏", data: sgradeGames) { s in try await s.press("library.sgradeUpgrade"); try await s.pause(1200) },
        Scenario(id: "sgrade-run", title: "首页：主按钮写进度（一直走到完成）", data: sgradeGames) { s in
            s.model.upgradeSGrade(["fixture"]); try await s.until("开始升级") { s.model.sgradeProgress("fixture") != nil }
        },
        Scenario(id: "sgrade-hold", title: "首页：主按钮写进度（停住）", data: sgradeGames) { s in
            s.hold(0.4); s.model.upgradeSGrade(["fixture"]); try await s.until("升到一半") { s.runner.holding }
        },
        Scenario(id: "sgrade-queued", title: "首页：这款在排队，另一款在升（停住）", data: sgradeGames) { s in
            s.hold(0.4); s.model.upgradeSGrade(["fixture-2", "fixture"]); try await s.until("升到一半") { s.runner.holding }
        },
        Scenario(id: "sgrade-batch", title: "升级页：一款在升、一款排队（停住）", data: sgradeGames) { s in
            s.hold(0.4); s.model.upgradeSGrade(["fixture", "fixture-2"]); try await s.until("升到一半") { s.runner.holding }
            try await s.press("library.sgradeUpgrade"); try await s.pause(600)
        },
        Scenario(id: "sgrade-incomplete", title: "停止之后：升级没做完", data: sgradeGames) { s in
            s.hold(0.4); s.model.upgradeSGrade(["fixture", "fixture-2"]); try await s.until("升到一半") { s.runner.holding }
            s.model.stopSGrade(); try await s.until("停下来") { s.model.sgradeState("fixture") == "incomplete" }
            try await s.press("library.sgradeUpgrade"); try await s.pause(1200)
        },
    ])

    private static func sideMove(_ s: Stage, hold: Double = 0.3) async throws {
        s.hold(hold); try await pack(s, [.ios], done: false); try await s.until("出包到一半") { s.runner.holding }
        s.model.closeTasks(); s.model.moveGame(s.game("fixture-1"), to: URL(fileURLWithPath: "/Demo/Second"))
        try await s.until("开始搬") { s.model.sideJobs.first?.session.progress.fraction != nil }
        s.model.closeTasks(); try await s.pause(900)
    }
    /// 有一件正在出包，导航停在它那一列（prefix = task.）或右边的停止（task.end.）
    private static func runningTask(_ s: Stage, _ prefix: String) async throws {
        s.hold(0.3); try await pack(s, [.ios, .android], done: false); try await s.until("出包到一半") { s.runner.holding }
        guard let id = s.model.tasks.first(where: { $0.state == .running })?.id else { throw Wrong(description: "没有正在做的任务") }
        s.model.gamepad.handle(.down); try await land(s, prefix + id); try await s.pause(500)
    }
    /// 右上角的一条提示
    private static func notice(_ id: String, _ title: String, _ show: @escaping @MainActor (S2ArmLauncherModel) -> Void) -> Scenario {
        Scenario(id: "notice-" + id, title: "右上角提示：" + title, figma: "N81", data: ready) { s in show(s.model); try await s.pause(700) }
    }
    static let others = ScenarioGroup(id: "其他页面", items: [
        Scenario(id: "credits", title: "致谢名单", figma: "N35") { $0.model.showCredits = true },
        Scenario(id: "welcome", title: "首次使用", figma: "R10-01", data: { $0.games = []; $0.keys = false; signedOut(&$0); $0.phones = []; $0.android = false; $0.tvs = []; $0.hints = [:] }) { _ in },
        Scenario(id: "home", title: "首页", figma: "R01-01") { _ in },
        Scenario(id: "tasks-sections", title: "任务：五种状态都有（停住）", figma: "24:58051", data: ready) { s in
            s.runner.scene.fail["pushSelected@fixture-1"] = "push_failed"
            s.model.updateSelected(ids: ["FIXTURE", "FIXTURE-1"], device: "D1"); try await s.until("更新完成") { s.finished(s.model.lastPhoneSession) && !s.model.phoneBusy }
            s.hold(0.75, "wrote"); s.model.updateSelected(ids: ["FIXTURE-2"], device: "D1"); s.model.updateSelected(ids: ["FIXTURE-2"], device: "D2"); s.model.updateSelected(ids: ["FIXTURE-3"], device: "D2")
            try await s.until("更新到一半") { s.runner.holding }
            if let t = s.model.tasks.last(where: { $0.state == .queued }) { s.model.endTask(t.id) }; s.model.openTasks()
        },
        Scenario(id: "tasks-row-focus", title: "任务清单：导航停在一列（停住）", figma: "N78", data: ready) { try await runningTask($0, "task.") },
        Scenario(id: "tasks-stop-focus", title: "任务清单：导航停在停止（停住）", figma: "N78", data: ready) { try await runningTask($0, "task.end.") },
        Scenario(id: "side-move", title: "出包时搬另一款游戏：游戏库上方的提示（停住）", figma: "N80", data: ready) { try await sideMove($0) },
        Scenario(id: "side-move-focus", title: "同上，导航停在 ×（停住）", figma: "N80", data: ready) { s in
            try await sideMove(s); guard let id = s.model.sideJobs.first?.id else { throw Wrong(description: "没有正在搬的") }
            let close = "side.close." + id.uuidString
            s.model.gamepad.handle(.up); try await land(s, close)
            s.model.gamepad.handle(.left); try await s.pause(200)
            guard s.model.gamepad.focusedID != close else { throw Wrong(description: "按左没有离开 ×") }
            s.model.gamepad.handle(.right); try await s.until("按右回到 ×") { s.model.gamepad.focusedID == close }; try await s.pause(500)
        },
        Scenario(id: "side-move-long", title: "同上，游戏名很长", figma: "N80", data: { d in
            ready(&d); d.games[1]["name"] = "示例海洋：失落群岛的漫长旅程与最后的守护者 完全版＋追加内容合集"
        }) { try await sideMove($0) },
        Scenario(id: "side-move-failed", title: "同上，没搬成", figma: "N80", data: { ready(&$0); $0.fail["moveGame"] = "disk_full" }) { s in
            try await sideMove(s, hold: 0.7); try await s.until("没搬成") { s.model.sideJobs.first?.session.phase == .finished(.failed) }; try await s.pause(500)
        },
        Scenario(id: "side-move-done", title: "同上，搬好了", figma: "N80", data: ready) { s in
            try await sideMove(s); s.resume(); try await s.until("搬好", seconds: 20) { s.model.sideJobs.first?.session.phase == .finished(.completed) }; try await s.pause(500)
        },
        notice("announcement", "公告") { $0.notice = ["id": "demo", "url": "https://example.com", "text": Dictionary(uniqueKeysWithValues: ["zh-Hans", "zh-Hant", "zh", "en", "ja", "es", "fr"].map { ($0, "Demo: 0.8.6 fixes controller disconnects") })] },
        notice("check-failed", "检查更新失败") { $0.checkError = "update_network" },
        notice("update-failed", "下载更新失败") { $0.updateState = .failed("update_download_failed") },
        notice("update-failed-long", "更新失败，原因很长") { $0.updateState = .failed("update_rollback_failed") },
        notice("delete-wait", "等任务完成再删") { $0.libraryNotice = .init(kind: .queued, key: "s2arm.notice.delete", name: "示例赛车") },
        notice("delete-failed", "删除失败") { $0.libraryNotice = .init(kind: .failed, key: "s2arm.notice.delete", name: "示例赛车", detail: "磁盘空间不够") },
        Scenario(id: "notice-delete-part", title: "右上角提示：只删掉一部分", figma: "N81", data: ready) { s in
            let game = s.game("fixture-1"); var run = DeleteRun(game: game, options: .init(sources: true, saves: true)); run.running = false
            for item in run.items { run.steps[item] = item == run.items.first ? .done : .failed }
            s.model.deleteRuns[game.id] = run
            s.model.libraryNotice = .init(kind: .failed, key: "s2arm.notice.delete.part", name: game.name, detail: "\(run.failed.count)", gameID: game.id); try await s.pause(700)
        },
        notice("cache-failed", "清除缓存失败") { $0.libraryNotice = .init(kind: .failed, key: "s2arm.notice.clearCache", name: "示例赛车", detail: "磁盘空间不够") },
        Scenario(id: "notice-library", title: "右上角提示：读不到游戏库", figma: "N81", data: ready) { s in
            s.runner.scene.fail["catalog"] = "library_offline"; s.model.refresh()
            try await s.until("读不到游戏库") { s.model.staleLibraryError != nil }; try await s.pause(700)
        },
        Scenario(id: "tasks-empty", title: "目前没有任务", figma: "R31") { $0.model.openTasks() },
        Scenario(id: "settings", title: "设置", figma: "R05-01") { $0.model.showEnvironment = true },
        Scenario(id: "settings-iphone", title: "设置：iPhone 与同步") { s in s.model.showEnvironment = true; try await s.press("settings.tab.iphone") },
        Scenario(id: "settings-env", title: "设置：执行环境") { s in s.model.showEnvironment = true; try await s.press("settings.tab.environment") },
        Scenario(id: "settings-updates", title: "设置：更新与高级") { s in s.model.showEnvironment = true; try await s.press("settings.tab.updates") },
        Scenario(id: "settings-login-update", title: "设置：登录 Apple ID 时查到新版", data: signedOut) { s in
            s.model.showEnvironment = true; try await s.press("settings.tab.updates")
            s.model.openAppleLogin(host: "settings"); try await s.until("登录弹窗") { s.window?.attachedSheet?.attachedSheet != nil }
            s.model.checkForUpdatesManually(); try await s.until("查到新版") { s.model.updatePopup != nil }; s.tick()
        },
        Scenario(id: "launch", title: "启动设置", figma: "R06-02") { $0.model.displayRequest = "fixture" },
        Scenario(id: "panel-messages", title: "消息面板") { try await $0.press("top.messages"); try await $0.pause(500) },
        Scenario(id: "panel-players", title: "玩家面板") { try await $0.press("top.player"); try await $0.pause(500) },
        Scenario(id: "panel-home-more", title: "首页更多菜单") { try await $0.press("home.more"); try await $0.pause(500) },
        Scenario(id: "panel-game-more", title: "游戏更多菜单") { try await $0.press("hero.more"); try await $0.pause(500) },
        Scenario(id: "panel-players-two", title: "玩家面板 · 两位玩家") {
            let store = S2ArmLauncherModel.playerStore(firstDefault: "玩家 1")
            if store.all.count < 2 { _ = try? store.add("示例玩家") }
            try await $0.press("top.player"); try await $0.pause(500)
        },
        Scenario(id: "space", title: "存储空间", figma: "R05-08") { $0.model.spaceRequest = "fixture" },
        Scenario(id: "space-all", title: "存储总览") { s in s.model.spaceRequest = "fixture"; try await s.press("space.mode.overview") },
        Scenario(id: "update", title: "S2Arm 有新版", figma: "R08-01") { s in s.model.availableUpdate = DemoUpdateDriver.offer; s.model.updatePopup = DemoUpdateDriver.offer.merging(["kind": "update"]) { $1 } },
        Scenario(id: "diag", title: "故障报修", figma: "R07-06") { $0.model.diagUploadFor = "fixture" },
    ])
}
