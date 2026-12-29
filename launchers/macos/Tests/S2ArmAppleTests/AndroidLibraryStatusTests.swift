// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import XCTest
import TestPixels
@testable import NX2AppleUI
@testable import S2ArmAppleAdapter
@testable import S2ArmApple

/// 0.7.2 游戏库的安卓状态：卡片左下角「安卓（Beta）」角标（catalog androidReady）、详情区安卓「更新这款」（catalog android.update）。
///   catalog 形状照作业层 pack/jobs/android_export.py catalog_status：没出过 → android = null、androidReady = false；
///   出过 → android = {s2arm, img, folder, packedBy, at, update: [game | launcher | engine]}；旧作业层两个字段都没有。期望值都手写，不跑被测实现推导。
///   出图全部离屏（NSHostingView 不进窗口），S2A_ANDROID_SHOT=<目录> 时存 PNG
@MainActor final class AndroidLibraryStatusTests: XCTestCase {
    private var root: URL!
    private var savedLanguage: String?

    override func setUp() async throws {
        _ = NSApplication.shared
        savedLanguage = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["appLanguage"] as? String
        setLanguage("zh")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("s2arm-android-library-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Engine/pack/jobs"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("Engine/pack/jobs/main.py"))
    }

    override func tearDown() async throws {
        setLanguage(savedLanguage)
        try? FileManager.default.removeItem(at: root)
    }

    /// 界面语言只放进本进程参数域（不写盘），同 AndroidEntryShotTests
    private func setLanguage(_ lang: String?) {
        let d = UserDefaults.standard; var a = d.volatileDomain(forName: UserDefaults.argumentDomain); a["appLanguage"] = lang; d.setVolatileDomain(a, forName: UserDefaults.argumentDomain)
    }

    static let a = "0100AAAA00000000", b = "0100BBBB00000000", c = "0100CCCC00000000"

    /// 出过安卓包的一款（作业层 catalog_status 的样子）
    static func packed(_ id: String, _ name: String, update: [String]) -> [String: Any] {
        AndroidEntryShotTests.game(id, name).merging(["androidReady": true, "android": [
            "s2arm": "/lib/Android/\(id)/\(id).s2arm", "img": "/lib/Android/\(id)/\(id).img", "folder": "/lib/Android/\(id)",
            "packedBy": ["version": "0.7.2", "commit": "abc"], "at": 1_764_900_000, "update": update]]) { $1 }
    }
    /// 新作业层、没出过安卓包
    static func neverPacked(_ id: String, _ name: String) -> [String: Any] {
        AndroidEntryShotTests.game(id, name).merging(["androidReady": false, "android": NSNull()]) { $1 }
    }

    func testCatalogFields() throws {
        let packed = try XCTUnwrap(GameSummary(catalog: Self.packed(Self.a, "Alpha", update: ["game", "engine"])))
        XCTAssertTrue(packed.androidReady)
        XCTAssertEqual(packed.androidUpdate, ["game", "engine"])
        let fresh = try XCTUnwrap(GameSummary(catalog: Self.packed(Self.a, "Alpha", update: [])))
        XCTAssertTrue(fresh.androidReady)
        XCTAssertEqual(fresh.androidUpdate, [])
        let never = try XCTUnwrap(GameSummary(catalog: Self.neverPacked(Self.b, "Beta")))
        XCTAssertFalse(never.androidReady, "android = null：没出过")
        XCTAssertEqual(never.androidUpdate, [])
        let old = try XCTUnwrap(GameSummary(catalog: AndroidEntryShotTests.game(Self.c, "Gamma")))
        XCTAssertFalse(old.androidReady, "旧作业层没这两个字段：当没出过，不报错")
        XCTAssertEqual(old.androidUpdate, [])
    }

    func testUpdateButtonStatesAndReasons() async throws {
        let model = try await launch([Self.packed(Self.a, "Alpha", update: ["game", "launcher", "engine"]), Self.packed(Self.b, "Beta", update: []),
                                      Self.neverPacked(Self.c, "Gamma")])
        let g = { (id: String) in model.games.first { $0.id == id }! }
        XCTAssertEqual(model.androidUpdateButton(g(Self.a)), .update(["game", "launcher", "engine"]))
        XCTAssertEqual(model.androidUpdateButton(g(Self.b)), .upToDate, "出过、全不需要：已是最新")
        XCTAssertEqual(model.androidUpdateButton(g(Self.c)), .hidden, "没出过安卓包：不出")
        model.androidEnabled = false
        XCTAssertEqual(model.androidUpdateButton(g(Self.a)), .hidden, "安卓出包关着（作业层 enabled = false）：不出")
        // 原因码：只写第一项认识的；不认识的码不写句子
        XCTAssertEqual(S2ArmLauncherModel.androidStaleCode(["launcher", "engine"]), "launcher")
        XCTAssertEqual(S2ArmLauncherModel.androidStaleCode(["banner", "engine"]), "engine")
        XCTAssertNil(S2ArmLauncherModel.androidStaleCode(["banner"]))
        XCTAssertEqual(BackendText.launcherText("android.update.reason.game", language: "zh-Hans"), "这款的游戏文件变了（比如加了新的更新版本），安卓包还是用之前的文件出的")
        XCTAssertEqual(BackendText.launcherText("android.update.reason.launcher", language: "zh-Hans"), "S2Arm 有了新版本，这款的安卓包是旧版出的")
        XCTAssertEqual(BackendText.launcherText("android.update.reason.engine", language: "zh-Hans"), "S2Arm 的安卓引擎有更新，这款的安卓包还是旧引擎出的")
        for lang in ["en", "zh-Hant", "ja", "es", "fr"] {
            for code in ["game", "launcher", "engine"] {
                let text = BackendText.launcherText("android.update.reason." + code, language: lang)
                XCTAssertFalse(text.isEmpty || text.hasPrefix("android.update."), "\(lang) \(code)：缺译文")
            }
        }
    }

    /// 导出前说明会不会重新出包：游戏、S2Arm 变了按第一项写；都没变、S 级优化开关或横图和上次出包时不同 → settings；没变、没出过、旧作业层 → 不写
    func testStaleReasonBeforeExport() async throws {
        func packed(_ id: String, _ update: [String], _ extra: [String: Any]) -> [String: Any] {
            var g = Self.packed(id, id, update: update); g["android"] = (g["android"] as! [String: Any]).merging(extra) { $1 }; return g
        }
        let d = "0100DDDD00000000", e = "0100EEEE00000000"
        let model = try await launch([packed(Self.a, ["engine", "launcher"], ["sgrade": false]), packed(Self.b, [], ["sgrade": false]),
                                      packed(Self.c, [], ["sgrade": true, "bannerChanged": true]), packed(d, [], ["sgrade": true, "bannerChanged": false]), packed(e, [], [:])])
        let stale = { (id: String) in model.androidStale(model.games.first { $0.id == id }!) }
        XCTAssertEqual(stale(Self.a), "engine")
        XCTAssertEqual(stale(Self.b), "settings", "上次关着 S 级优化出的，现在开着")
        XCTAssertEqual(stale(Self.c), "settings", "横图换了")
        XCTAssertNil(stale(d), "全没变：沿用现成的包")
        XCTAssertNil(stale(e), "旧作业层没给这两项：不猜")
        XCTAssertNil(model.androidStale(try XCTUnwrap(GameSummary(catalog: Self.neverPacked(Self.b, "Beta")))), "没出过")
    }

    /// 手机上的和游戏库里留着的是同一份：那份还是最新 → same，已经过时 → old；不是同一份、没装、读不到不受影响
    func testPhoneStateKnowsOldPackage() async throws {
        let model = try await launch([Self.packed(Self.a, "Alpha", update: []), Self.packed(Self.b, "Beta", update: ["game"])])
        let state = { (id: String, same: Bool?) in
            model.androidState(model.games.first { $0.id == id }!, installed: [.init(gameId: id, name: "", packedBy: "", matchesLibrary: same)])
        }
        XCTAssertEqual(state(Self.a, true), .same)
        XCTAssertEqual(state(Self.b, true), .old)
        XCTAssertEqual(state(Self.b, false), .changed)
        let beta = try XCTUnwrap(model.games.first { $0.id == Self.b })
        XCTAssertEqual(model.androidState(beta, installed: []), .notSent)
        XCTAssertNil(model.androidState(beta, installed: nil))
    }

    /// 导出弹窗选的沿用现有 / 重新出包写进计划；没选不带，作业层自己判
    func testPackageChoiceReachesPlan() async throws {
        for (keep, want) in [(true, "keep"), (false, "rebuild"), (nil, nil)] as [(Bool?, String?)] {
            let runner = AndroidShotRunner()
            runner.games = [Self.packed(Self.a, "Alpha", update: ["game"])]
            let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
                privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-choice"), runner: runner))
            model.refresh()
            for _ in 0..<300 where model.games.count != 1 { try? await Task.sleep(for: .milliseconds(10)) }
            await model.exportAndroid(try XCTUnwrap(model.games.first).id, keep: keep)
            for _ in 0..<500 where runner.plans.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(try XCTUnwrap(runner.plans.first)["androidPackage"] as? String, want)
        }
    }

    /// 导出弹窗读手机：先只列手机，再带 games: true 补每台装了什么
    func testSheetReadsPhonesThenGames() async throws {
        let runner = AndroidShotRunner()
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-sheet"), runner: runner))
        model.loadAndroidPhonesThenGames()
        for _ in 0..<300 where runner.androidRequests.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(runner.androidRequests.map { $0["games"] as? Bool ?? false }, [false, true])
    }

    /// 点安卓「更新这款」：一单只出安卓，连着唯一一台安卓手机就带上它（出好推过去）
    func testUpdateAndroidExportsAndroidOnly() async throws {
        let runner = AndroidShotRunner()
        runner.games = [Self.packed(Self.a, "Alpha", update: ["launcher"])]
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-update"), runner: runner))
        model.refresh()
        for _ in 0..<300 where model.games.count != 1 { try? await Task.sleep(for: .milliseconds(10)) }
        model.loadAndroidPhones()
        for _ in 0..<300 where model.androidPhones.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        await model.exportAndroid(try XCTUnwrap(model.games.first).id)
        for _ in 0..<500 where runner.plans.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        let plan = try XCTUnwrap(runner.plans.first)
        let items = plan["items"] as? [[String: Any]] ?? []
        XCTAssertEqual(items.first?["gameId"] as? String, Self.a)
        XCTAssertEqual(items.first?["platforms"] as? [String], ["android"], "只出安卓")
        XCTAssertEqual(plan["androidSerial"] as? String, "R5CT00PROBE", "连着唯一一台：出好推过去")
    }

    /// 刚打开启动器、手机列表还没读出来（开机那次带已装游戏的读取没回来）就点：点下时现读，连着的手机照样推（12-05 一台 Mac 实测曾只出不推）
    func testUpdateAndroidReadsPhonesBeforeDeciding() async throws {
        let runner = AndroidShotRunner()
        runner.games = [Self.packed(Self.a, "Alpha", update: ["launcher"])]
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-update-fresh"), runner: runner))
        model.refresh()
        for _ in 0..<300 where model.games.count != 1 { try? await Task.sleep(for: .milliseconds(10)) }
        model.androidPhones = []   // 手机列表还没读出来（开机那次读取没回来 / 本机没有 adb 开机没问）
        let serial = await model.exportAndroid(try XCTUnwrap(model.games.first).id)
        XCTAssertEqual(serial, "R5CT00PROBE", "点下时现读到连着的那台")
        for _ in 0..<500 where runner.plans.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(try XCTUnwrap(runner.plans.first)["androidSerial"] as? String, "R5CT00PROBE", "出好推过去，不是只出不推")
    }

    /// 只出安卓的一单只有一条路：导出确认页「出安卓包」和游戏页「更新这款」都走 exportAndroid（点下时现读手机列表再定推不推），不各写一份。
    ///   前端源码里拿 model.androidPhone 直接起 exportAndroidOnly 的只剩总控台（那一区本身就是读出来的那台手机）。
    ///   负对照：弹窗退回直接 exportAndroidOnly([id], serial: model.androidPhone) → 红
    func testAndroidExportHasOnePath() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("frontend/Sources/NX2Apple")
        let sheet = try String(contentsOf: dir.appendingPathComponent("DeviceExportSheets.swift"), encoding: .utf8)
        XCTAssertTrue(sheet.contains("await model.exportAndroid(id, send: send, folder: folder, keep: keep)"), "安卓导出弹窗没走 exportAndroid")
        var direct: [String] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where name.hasSuffix(".swift") {
            let text = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
            for line in text.split(separator: "\n") where line.contains("exportAndroidOnly(") && (line.contains("androidPhone") || line.contains("consoleAndroidSerial")) { direct.append(name) }
        }
        XCTAssertEqual(direct, ["LauncherView+PhoneConsole.swift"], "拿 androidPhone 直接起只出安卓的单：只该剩总控台")
    }

    /// 控制口 POST /android-update：同游戏页安卓「更新这款」——没这款 400；没出过 / 无需更新 409（按钮不出 / 置灰时也不做）；
    ///   该更新的款走同一个 updateAndroid（一单只出安卓、带上唯一一台手机）。GET /state 每款带 androidReady / androidUpdate
    func testControlAndroidUpdate() async throws {
        let runner = AndroidShotRunner()
        runner.games = [Self.packed(Self.a, "Alpha", update: ["launcher"]), Self.packed(Self.b, "Beta", update: []), Self.neverPacked(Self.c, "Gamma")]
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-control"), runner: runner))
        model.refresh()
        for _ in 0..<300 where model.games.count != 3 { try? await Task.sleep(for: .milliseconds(10)) }
        model.loadAndroidPhones()
        for _ in 0..<300 where model.androidPhones.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        let control = try S2ArmControl(model: model) { XCTFail($0) }
        defer { control.stop() }
        func post(_ id: String) async -> Int { await control.handle(ControlRequest(method: "POST", path: "/android-update", headers: [:], body: ["gameId": id])).code }
        let missing = await post("0100FFFF00000000"); XCTAssertEqual(missing, 400, "没有这款")
        let upToDate = await post(Self.b); XCTAssertEqual(upToDate, 409, "无需更新：没有要更新的")
        let never = await post(Self.c); XCTAssertEqual(never, 409, "没出过安卓包：按钮不出，不做")
        XCTAssertTrue(runner.plans.isEmpty, "上面三次一单都没起")
        let games = control.state()["games"] as? [[String: Any]] ?? []
        let alpha = try XCTUnwrap(games.first { $0["id"] as? String == Self.a })
        XCTAssertEqual(alpha["androidReady"] as? Bool, true)
        XCTAssertEqual(alpha["androidUpdate"] as? [String], ["launcher"])
        let gamma = try XCTUnwrap(games.first { $0["id"] as? String == Self.c })
        XCTAssertEqual(gamma["androidReady"] as? Bool, false)
        let ok = await post(Self.a); XCTAssertEqual(ok, 200)
        for _ in 0..<500 where runner.plans.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        let plan = try XCTUnwrap(runner.plans.first)
        XCTAssertEqual((plan["items"] as? [[String: Any]])?.first?["platforms"] as? [String], ["android"], "只出安卓")
        XCTAssertEqual(plan["androidSerial"] as? String, "R5CT00PROBE", "同按钮：连着唯一一台就推过去")
    }

    /// 卡片角标：出过安卓包的款左下角有就绪绿的「安卓（Beta）」胶囊；没出过 / 旧作业层没有。按像素数就绪绿（首页其余地方这组夹具下没有这个绿）
    func testCardBadge() async throws {
        let with = try await launch([Self.packed(Self.a, "Alpha", update: []), AndroidEntryShotTests.game(Self.c, "Gamma")])
        with.selectedID = Self.c
        let on = try greenPixels(render(with))
        let without = try await launch([Self.neverPacked(Self.a, "Alpha"), AndroidEntryShotTests.game(Self.c, "Gamma")])
        without.selectedID = Self.c
        let off = try greenPixels(render(without))
        XCTAssertGreaterThan(on, 40, "androidReady：卡片上有角标")
        XCTAssertLessThan(off, 5, "没出过 / 旧作业层：没有角标")
    }

    /// 改后图：库卡片带角标 + 详情区安卓「更新这款」三项原因齐 / 各一项 / 无需更新；中英各一份
    func testShots() async throws {
        for (lang, suffix) in [("zh", "zh"), ("en", "en")] {
            setLanguage(lang)
            let model = try await launch([Self.packed(Self.a, "Alpha Probe Game", update: ["game", "launcher", "engine"]),
                                          Self.packed(Self.b, "Beta Probe Game", update: []),
                                          AndroidEntryShotTests.game(Self.c, "Gamma Probe Game")])
            model.selectedID = Self.a
            try shot(model, "mac_library_android_update_all_\(suffix)")
            model.selectedID = Self.b
            try shot(model, "mac_library_android_upToDate_\(suffix)")
        }
        // 最挤的一排：能玩 + iPhone 建议更新 + 安卓建议更新（iOS、安卓两颗「更新这款」并排），法语最长
        for lang in ["fr", "zh"] {
            setLanguage(lang)
            let model = try await launch([Self.packed(Self.a, "Alpha Probe Game", update: ["launcher"]).merging(["ready": true, "iphoneReady": true]) { $1 }])
            model.updateHints = [Self.a: ["shader"]]
            model.selectedID = Self.a
            try shot(model, "mac_library_android_and_iphone_update_\(lang)")
        }
        setLanguage("zh")
        for code in ["game", "launcher", "engine"] {
            let model = try await launch([Self.packed(Self.a, "Alpha Probe Game", update: [code]), AndroidEntryShotTests.game(Self.c, "Gamma Probe Game")])
            model.selectedID = Self.a
            try shot(model, "mac_library_android_update_\(code)_zh")
        }
    }

    private func launch(_ games: [[String: Any]]) async throws -> S2ArmLauncherModel {
        let runner = AndroidShotRunner(); runner.games = games
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-library-" + UUID().uuidString), runner: runner))
        model.runAlert = { _ in .alertFirstButtonReturn }
        model.refresh()
        for _ in 0..<300 where !model.libraryLoaded || model.games.count != games.count { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.games.count, games.count)
        return model
    }

    private func render(_ model: S2ArmLauncherModel) throws -> NSBitmapImageRep {
        let view = S2ArmAppleRootView(model: model, brand: Brand.name).s2aLocalized().frame(width: 1280, height: 800)
            .background(Color(red: 0.11, green: 0.11, blue: 0.12)).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: AnyView(view))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4)); host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(TestPixels.render(host))
        return rep
    }

    /// 就绪绿（LauncherPalette.ready ≈ 0.25 / 0.84 / 0.47）的像素数
    private func greenPixels(_ rep: NSBitmapImageRep) throws -> Int {
        var n = 0; let px = try XCTUnwrap(TestPixels(rep))
        for y in 0..<px.height { for x in 0..<px.width {
            if let c = px[x, y], abs(c.red - 0.25) < 0.08, abs(c.green - 0.84) < 0.08, abs(c.blue - 0.47) < 0.08 { n += 1 } } }
        return n
    }

    private func shot(_ model: S2ArmLauncherModel, _ name: String) throws {
        let rep = try render(model)
        if let dir = ProcessInfo.processInfo.environment["S2A_ANDROID_SHOT"] {
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
