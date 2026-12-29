// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import XCTest
@testable import NX2AppleUI
import NXCore
import NXLauncher
import NXModel
import S2ArmAppleAdapter

/// 开着 iCloud 存档时的一局：同步是启动页的第一步、可以取消；结束后上传写在结束页；首页主按钮从头到尾不换字
@MainActor final class CloudPlayTests: XCTestCase {
    private var fixture: SettingsFixture!
    private var folder: URL!
    private var m: S2ArmLauncherModel { fixture.model }
    private var game: GameSummary { m.games.first { $0.id == "fixture" }! }
    private var launches: Int { fixture.runner.requests.filter { $0["operation"] as? String == "launch" }.count }
    private var keep: String?

    override func setUp() async throws {
        keep = UserDefaults.standard.string(forKey: S2ArmLauncherModel.lastCloudFolderKey)
        fixture = try SettingsFixture()
        folder = fixture.root.appendingPathComponent("cloud-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fixture.runner.overrides["catalog"] = ["keys": ["ready": true], "games": [LauncherGalleryTests.game(), LauncherGalleryTests.game("other", "示例远航"), LauncherGalleryTests.game("phone", "示例手机版", ["ready": false, "needsPreparation": true])]]
        fixture.runner.overrides["launch"] = ["stays": true, "events": [["type": "stage", "stage": "游戏运行中", "stageKey": "game_running"]]]
        fixture.runner.overrides["saveStatus"] = ["hasSave": false, "fileCount": 0, "totalBytes": 0]   // 两边都没有存档：同步一下就好
        m.refresh()
        try await waitForUI { !self.m.loading && self.m.games.count == 3 }
        try m.setCloudFolder(folder)
    }
    override func tearDown() async throws {
        UserDefaults.standard.set(keep, forKey: S2ArmLauncherModel.lastCloudFolderKey)
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.contains(folder.lastPathComponent) { UserDefaults.standard.removeObject(forKey: key) }
        m.playSession = nil
        fixture.remove()
    }
    private func hold() { fixture.runner.overrides["saveStatus"] = ["stays": true] }

    func testPlayOpensThePageAtOnceAndKeepsItThroughTheSync() async throws {
        m.play(game, uiLanguage: "en")
        let opened = try XCTUnwrap(m.playSession)
        XCTAssertEqual(opened.cloud, .checking, "按下就进启动页，不在首页等同步")
        XCTAssertTrue(m.playVisible)
        XCTAssertFalse(LauncherActivity.shared.gameRunning, "游戏还没起：流光和转圈照常动")
        XCTAssertFalse(m.canPlay("fixture"), "同步时不能再开一局")
        try await waitForUI { self.m.playSession?.gameStarted != nil }
        XCTAssertEqual(launches, 1)
        XCTAssertEqual(m.playSession?.started, opened.started, "同步和游戏是同一局，页面不重开")
        XCTAssertEqual(m.playSession?.cloud, .done)
        XCTAssertTrue(LauncherActivity.shared.gameRunning)
        XCTAssertNil(m.actionError(for: "fixture"))
    }

    func testCancelBeforeOrDuringTheSyncNeverStartsTheGame() async throws {
        m.play(game, uiLanguage: "en"); m.stopPlay()
        XCTAssertNil(m.playSession, "取消就回到游戏库")
        try await waitForUI { !self.m.cloudSyncing }
        XCTAssertFalse(fixture.runner.requests.contains { $0["operation"] as? String == "saveStatus" }, "还没开始同步就取消：不再去同步")
        hold()
        m.play(game, uiLanguage: "en")
        try await waitForUI { self.fixture.runner.requests.contains { $0["operation"] as? String == "saveStatus" } }
        m.stopPlay()
        XCTAssertNil(m.playSession)
        XCTAssertTrue(m.cloudSyncing, "已经在同步的让它做完，不从中间切断")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(launches, 0)
    }

    func testAFailedSyncStillStartsTheGameAndSaysWhy() async throws {
        fixture.runner.overrides["saveStatus"] = ["failCode": "io_error", "message": "示例：读不到存档"]
        m.play(game, uiLanguage: "en")
        try await waitForUI { self.m.playSession?.gameStarted != nil }
        XCTAssertEqual(launches, 1, "同步失败不拦开局")
        guard case .failed(let why)? = m.playSession?.cloud else { return XCTFail("步骤上写失败原因：\(String(describing: m.playSession?.cloud))") }
        XCTAssertTrue(why.contains("示例：读不到存档"), why)
        XCTAssertNotNil(m.actionError(for: "fixture"), "首页那一行照旧留着原因")
    }

    /// 同步的时候别的作业占住了：不开局，页面收掉，原因写在首页
    func testAnotherJobTakingOverDuringTheSyncClosesThePage() async throws {
        m.play(game, uiLanguage: "en")
        m.session = JobSession(kind: .importGames, gameID: nil, name: "")
        try await waitForUI { !self.m.cloudSyncing }
        XCTAssertNil(m.playSession); XCTAssertEqual(launches, 0)
        XCTAssertNotNil(m.actionError(for: "fixture"))
        m.session = nil
    }

    func testUploadAfterTheGameBlocksReplayUntilItIsDone() async throws {
        m.play(game, uiLanguage: "en")
        try await waitForUI { self.m.playSession?.gameStarted != nil }
        m.finish(.completed, message: "", slot: .game)
        XCTAssertEqual(m.playSession?.cloud, .uploading)
        XCTAssertFalse(m.canPlay("fixture"))
        try await waitForUI { !self.m.cloudSyncing }
        XCTAssertEqual(m.playSession?.cloud, .done)
        XCTAssertTrue(m.canPlay("fixture"), "传完可以再玩")
        // 上传时回游戏库：不拦，传完也不把页面叫回来
        hold()
        m.playSession = JobSession(kind: .play, gameID: "fixture", name: "示例冒险")
        m.finish(.completed, message: "", slot: .game)
        m.goToLibrary()
        XCTAssertNil(m.playSession)
        XCTAssertTrue(m.cloudSyncing, "上传在背景继续")
    }

    /// 没开同步：两步照旧、马上起游戏，结束页没有上传那一行，马上能再玩
    func testWithoutCloudNothingChanges() async throws {
        try m.setCloudFolder(nil)
        m.play(game, uiLanguage: "en")
        XCTAssertNil(m.playSession, "没有同步这一步，照旧等作业起来才进页面")
        try await waitForUI { self.m.playSession?.gameStarted != nil }
        XCTAssertNil(m.playSession?.cloud)
        m.finish(.completed, message: "", slot: .game)
        XCTAssertNil(m.playSession?.cloud); XCTAssertFalse(m.cloudSyncing); XCTAssertTrue(m.canPlay("fixture"))
        XCTAssertFalse(fixture.runner.requests.contains { $0["operation"] as? String == "saveStatus" })
    }

    /// 玩着的时候在首页：正在玩的这款「回到游戏」，别的能玩的「查看游戏」；出包这类作业仍是「查看任务」，没有 Mac 版的照旧
    func testHomeButtonTellsTheRunningGameFromOtherJobs() {
        let view = LauncherView(model: m, brand: "S2ARM")
        func key(_ id: String, short: Bool = false) -> String? { view.homeReturnKey(m.games.first { $0.id == id }!, short: short) }
        XCTAssertNil(key("fixture"))
        m.playSession = JobSession(kind: .play, gameID: "fixture", name: "示例冒险"); m.playHidden = true
        for short in [false, true] {   // 按钮和手柄底栏同一句
            XCTAssertEqual(key("fixture", short: short), "home.returnToGame")
            XCTAssertEqual(key("other", short: short), "home.viewGame")
            XCTAssertNil(key("phone", short: short))
        }
        m.playSession = nil
        m.session = JobSession(kind: .export, gameID: "fixture", name: "示例冒险")
        XCTAssertEqual(key("fixture"), "home.currentTask")
        XCTAssertEqual(key("fixture", short: true), "console.game.open")
        m.session = nil
    }

    /// 两边不同、玩家按「稍后」：没有同步，不能写成已同步
    func testASkippedConflictIsNotReportedAsSynced() {
        m.setCloudRecord(.init(result: .conflict), "fixture")
        XCTAssertEqual(m.cloudResult(nil, "fixture"), .conflict)
        m.setCloudRecord(.init(result: .unkept, why: "x"), "fixture")
        XCTAssertEqual(m.cloudResult(nil, "fixture"), .failed("x"))
        m.setCloudRecord(.init(result: .fine), "fixture")
        XCTAssertEqual(m.cloudResult(nil, "fixture"), .done)
    }

    /// 首页：同步时主按钮的字、宽度和右边整排的位置都不变；按不了，停上去有说明；不用开局的那款照常能点
    func testHomeButtonKeepsItsWidthWhileSyncing() async throws {
        for language in Lang.all where ["zh-Hant", "en", "fr"].contains(language.code) {
            m.selectedID = "fixture"; m.cloudSyncing = false
            let host = NSHostingView(rootView: LauncherView(model: m, brand: "S2ARM").frame(width: 1440, height: 900).environmentObject(Localizer(language))
                .environment(\.padControls, fixture.navigation).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 1440, height: 900), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host; UIStage.show(window)
            defer { window.close() }
            m.gamepad.source.controllers = { [] }; m.gamepad.attach(window)
            defer { m.gamepad.detach() }
            func frames() -> [String: CGRect] {
                Dictionary(m.gamepad.controlTargets(in: window).filter { $0.id.hasPrefix("hero.") }.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
            }
            func anchors() -> [LauncherTooltipAnchor] {
                func walk(_ v: NSView) -> [LauncherTooltipAnchor] { (v as? LauncherTooltipAnchor).map { [$0] } ?? v.subviews.flatMap(walk) }
                return walk(host)
            }
            try await settledUI(window, fixture.navigation, m.gamepad)
            let before = frames(), text = Localizer(language).t("s2arm.cloud.syncing")
            let play = try XCTUnwrap(before["hero.play"])
            XCTAssertFalse(anchors().contains { $0.text == text })
            m.cloudSyncing = true; m.cloudGame = "fixture"
            try await settledUI(window, fixture.navigation, m.gamepad)
            let during = frames()
            XCTAssertNil(during["hero.play"], "同步时按不了")
            for (id, frame) in before where id != "hero.play" { XCTAssertEqual(during[id], frame, "\(language.code) \(id) 不能移位") }
            let anchor = try XCTUnwrap(anchors().first { $0.text == text }, "停用着也有说明")
            XCTAssertEqual(anchor.convert(anchor.bounds, to: nil).width, play.width, accuracy: 0.5, "\(language.code) 按钮宽度不变")
            LauncherTooltipPresenter.forWindow(window).show(for: anchor)
            XCTAssertTrue(UIStage.shared.children(of: window).contains { UIStage.shared.isShown($0) && $0.identifier?.rawValue == "launcher.tooltip" })
            LauncherTooltipPresenter.forWindow(window).dismiss()
            m.selectedID = "phone"
            try await settledUI(window, fixture.navigation, m.gamepad)
            XCTAssertTrue(frames().keys.contains { ["hero.exportSheet", "hero.export", "hero.renew"].contains($0) }, "没有 Mac 版的款：主按钮不受同步影响")
        }
        m.cloudSyncing = false; m.cloudGame = nil
    }
}
