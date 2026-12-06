// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import XCTest
@testable import NX2AppleUI
@testable import S2ArmAppleAdapter
@testable import S2ArmApple

/// 0.7.3 游戏页安卓入口 + 置灰原因：
///   ① 还没出过安卓包（catalog android = null / 旧作业层没这字段）、安卓出包开着 → 「出安卓包」；出过 → 不出这颗，换安卓「更新这款」三态；安卓出包关着 → 都不出
///   ② 游戏页这款的按钮为什么灰（entry.blocked.*）、右键「出包」为什么灰（存放位置），原因码 → 中文原句
/// 期望值都手写，不跑被测实现推导。出图全部离屏（NSHostingView 不进窗口），S2A_ANDROID_SHOT=<目录> 时存 PNG。
/// 负对照：androidFirstPack 恒 false → testFirstPackThenThreeStates 红；entryBlockKey 去掉 playHolds 那行 → testBlockReasons 红
@MainActor final class AndroidFirstPackEntryTests: XCTestCase {
    private var root: URL!
    private var savedLanguage: String?

    override func setUp() async throws {
        _ = NSApplication.shared
        savedLanguage = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["appLanguage"] as? String
        setLanguage("zh")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("s2arm-android-firstpack-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Engine/pack/jobs"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("Engine/pack/jobs/main.py"))
    }

    override func tearDown() async throws {
        setLanguage(savedLanguage)
        try? FileManager.default.removeItem(at: root)
    }

    private func setLanguage(_ lang: String?) {
        let d = UserDefaults.standard; var a = d.volatileDomain(forName: UserDefaults.argumentDomain); a["appLanguage"] = lang; d.setVolatileDomain(a, forName: UserDefaults.argumentDomain)
    }

    static let a = "0100AAAA00000000", b = "0100BBBB00000000", c = "0100CCCC00000000", d = "0100DDDD00000000"

    func testFirstPackThenThreeStates() async throws {
        let model = try await launch([AndroidLibraryStatusTests.neverPacked(Self.a, "Alpha"),
                                      AndroidLibraryStatusTests.packed(Self.b, "Beta", update: ["game"]),
                                      AndroidLibraryStatusTests.packed(Self.c, "Gamma", update: []),
                                      AndroidEntryShotTests.game(Self.d, "Delta")])
        let g = { (id: String) in model.games.first { $0.id == id }! }
        // 没出过：出「出安卓包」，安卓「更新这款」不出
        XCTAssertTrue(model.androidFirstPack(g(Self.a)), "没出过安卓包：游戏页出「出安卓包」")
        XCTAssertEqual(model.androidUpdateButton(g(Self.a)), .hidden)
        XCTAssertTrue(model.androidFirstPack(g(Self.d)), "旧作业层没 android 字段：当没出过，也出「出安卓包」")
        XCTAssertEqual(model.androidUpdateButton(g(Self.d)), .hidden)
        // 出过：不出「出安卓包」，换三态
        XCTAssertFalse(model.androidFirstPack(g(Self.b)), "出过：不再出「出安卓包」")
        XCTAssertEqual(model.androidUpdateButton(g(Self.b)), .update(["game"]))
        XCTAssertFalse(model.androidFirstPack(g(Self.c)))
        XCTAssertEqual(model.androidUpdateButton(g(Self.c)), .upToDate)
        // 安卓出包关着：都不出
        model.androidEnabled = false
        for id in [Self.a, Self.b, Self.c, Self.d] {
            XCTAssertFalse(model.androidFirstPack(g(id)), "安卓出包关着：不出「出安卓包」")
            XCTAssertEqual(model.androidUpdateButton(g(id)), .hidden)
        }
        XCTAssertEqual(BackendText.launcherText("exportgame.android.start", language: "zh-Hans"), "出安卓包")
    }

    func testBlockReasons() async throws {
        let model = try await launch([AndroidLibraryStatusTests.neverPacked(Self.a, "Alpha"), AndroidLibraryStatusTests.neverPacked(Self.b, "Beta")])
        let ga = try XCTUnwrap(model.games.first { $0.id == Self.a })
        let gb = try XCTUnwrap(model.games.first { $0.id == Self.b })
        /// 原因键非空 ⇔ 原置灰判据（mainHolds || phoneHolds）：换成按原因置灰不改变什么时候灰
        func same(_ why: String) { XCTAssertEqual(model.entryBlockKey(ga) != nil, model.mainHolds(ga.id) || model.phoneHolds(ga.id), why) }

        XCTAssertNil(model.entryBlockKey(ga, queue: true, androidCheck: true), "没事：不灰")
        same("空闲")
        model.playSession = JobSession(kind: .play, gameID: Self.a, name: "Alpha")
        XCTAssertEqual(model.entryBlockKey(ga), "entry.blocked.playing"); same("在玩")
        model.playSession = nil
        model.session = JobSession(kind: .export, gameID: Self.a, name: "Alpha")
        XCTAssertEqual(model.entryBlockKey(ga), "entry.blocked.packing"); same("在出这款")
        XCTAssertNil(model.entryBlockKey(gb), "出的是别的款：这款不灰")
        model.session = JobSession(kind: .prepare, gameID: Self.a, name: "Alpha")
        XCTAssertEqual(model.entryBlockKey(ga), "entry.blocked.packing")
        model.session = JobSession(kind: .clearCache, gameID: Self.a, name: "Alpha")
        XCTAssertEqual(model.entryBlockKey(ga), "entry.blocked.busy"); same("清缓存")
        model.session = nil
        model.phoneSession = JobSession(kind: .install, gameID: Self.a, name: "Alpha")
        XCTAssertEqual(model.entryBlockKey(ga), "entry.blocked.phone"); same("在推这款")
        model.phoneSession = nil
        // 排进出包队列（主槽在出别的款时再出这款）：只有带 queue 的入口（安卓两颗）因此灰
        var other = JobSession(kind: .export, gameID: Self.b, name: "Beta"); other.export = ExportRun(platforms: [.ios])   // 出包会话带平台队列（同真出包）
        model.session = other
        XCTAssertNil(model.export(ga, platforms: [.android]))
        XCTAssertTrue(model.exportQueue.contains { $0.game.id == Self.a })
        XCTAssertEqual(model.entryBlockKey(ga, queue: true), "entry.blocked.queued")
        XCTAssertNil(model.entryBlockKey(ga), "iPhone「更新这款」原判据不看出包队列")
        model.session = nil
        model.androidUpdating.insert(Self.a)
        XCTAssertEqual(model.entryBlockKey(ga, androidCheck: true), "entry.blocked.androidCheck")
        model.androidUpdating.remove(Self.a)

        // 右键「出包」：存放位置
        func at(_ state: String) -> GameSummary { GameSummary(id: Self.a, name: "Alpha", location: GameLocation(catalog: ["state": state])) }
        XCTAssertEqual(S2ArmLauncherModel.locationBlockKey(at("offline")), "entry.blocked.offline")
        XCTAssertEqual(S2ArmLauncherModel.locationBlockKey(at("missing")), "entry.blocked.missing")
        XCTAssertNil(S2ArmLauncherModel.locationBlockKey(at("ok")))
        XCTAssertNil(S2ArmLauncherModel.locationBlockKey(at("none")), "none 原判据不灰出包")

        // 原因码 → 中文原句（手写）；其余五种语言都有译文
        let zh: [String: String] = [
            "entry.blocked.offline": "存放位置没连上，连上后可用",
            "entry.blocked.missing": "找不到这款的游戏文件，暂时用不了",
            "entry.blocked.playing": "正在玩这款，退出游戏后可用",
            "entry.blocked.packing": "正在出这款的包，完成后可用",
            "entry.blocked.updating": "正在更新这款，完成后可用",
            "entry.blocked.phone": "这款的手机任务还没做完，完成后可用",
            "entry.blocked.queued": "这款已排进出包队列，出完后可用",
            "entry.blocked.androidCheck": "正在查看连着的安卓手机，马上就好",
            "entry.blocked.sgrade": "这款正在升级 S 级优化，完成后可用",
            "entry.blocked.import": "正在导入游戏，完成后可用",
            "entry.blocked.space": "正在释放空间，完成后可用",
            "entry.blocked.busy": "正在处理别的任务，完成后可用",
        ]
        for (key, text) in zh {
            XCTAssertEqual(BackendText.launcherText(key, language: "zh-Hans"), text)
            for lang in ["en", "zh-Hant", "ja", "es", "fr"] {
                let t = BackendText.launcherText(key, language: lang)
                XCTAssertFalse(t.isEmpty || t.hasPrefix("entry.blocked.") || (lang != "zh-Hant" && t == text), "\(lang) \(key)：缺译文")
            }
        }
    }

    /// 六语各一张游戏页详情区：最挤的一排 = 开始游戏 + iPhone「更新这款」+「出安卓包」+「导出…」+ … + ♡（没出过安卓包、做过 iPhone 版、建议更新）。
    ///   1280 宽（测试缺省窗口）与 800 宽（窗口最小宽，LauncherView minWidth）各一张
    func testShots() async throws {
        for lang in ["zh", "zh-Hant", "en", "ja", "es", "fr"] {
            setLanguage(lang)
            let model = try await launch([AndroidLibraryStatusTests.neverPacked(Self.a, "Alpha Probe Game").merging(["ready": true, "iphoneReady": true]) { $1 }])
            model.updateHints = [Self.a: ["shader"]]
            model.selectedID = Self.a
            XCTAssertTrue(model.androidFirstPack(try XCTUnwrap(model.games.first)))
            try shot(model, "mac_hero_android_firstpack_\(lang)", width: 1280)
            try shot(model, "mac_hero_android_firstpack_\(lang)_w800", width: 800)
            model.androidEnabled = false   // 对照：同一款不出「出安卓包」时 800 宽这一排本来什么样
            try shot(model, "mac_hero_no_android_\(lang)_w800", width: 800)
        }
    }

    private func launch(_ games: [[String: Any]]) async throws -> S2ArmLauncherModel {
        let runner = AndroidShotRunner(); runner.games = games
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-firstpack-" + UUID().uuidString), runner: runner))
        model.runAlert = { _ in .alertFirstButtonReturn }
        model.refresh()
        for _ in 0..<300 where !model.libraryLoaded || model.games.count != games.count { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.games.count, games.count)
        return model
    }

    private func shot(_ model: S2ArmLauncherModel, _ name: String, width: CGFloat) throws {
        let view = S2ArmAppleRootView(model: model, brand: Brand.name).s2aLocalized().frame(width: width, height: 800)
            .background(Color(red: 0.11, green: 0.11, blue: 0.12)).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: AnyView(view))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 800)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4)); host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: rep)
        if let dir = ProcessInfo.processInfo.environment["S2A_ANDROID_SHOT"] {
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
