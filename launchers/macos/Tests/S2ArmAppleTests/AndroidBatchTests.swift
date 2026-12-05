// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import XCTest
@testable import NX2AppleUI
@testable import S2ArmAppleAdapter

/// 批量出包加「安卓（Beta）」（0.7.0 开放安卓，同 Windows BatchPage）：期望手写——
///   出包页上次勾了安卓 → 清单每款默认勾安卓；「全选 安卓」切换的是安卓（不是 Mac）；批次条目带 android；
///   选了手机 → 编排计划顶层带 androidSerial（export_plan 对这批每一款都生效），没选不带；结果行平台名写「安卓（Beta）」、不写成 Mac。
/// 负对照：BatchRow.platforms 不拼 android → 「批次条目带 android」红；batchPlan 不带 androidSerial → 「计划带手机」红。
@MainActor final class AndroidBatchTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.appendingPathComponent("s2arm-android-batch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Engine/pack/jobs"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("Engine/pack/jobs/main.py"))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testBatchAndroidColumnPlanAndNames() async throws {
        let runner = AndroidShotRunner()
        runner.games = [AndroidEntryShotTests.game("0100AAAA00000000", "Alpha"), AndroidEntryShotTests.game("0100BBBB00000000", "Beta")]
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-batch"), runner: runner))
        model.refresh()
        for _ in 0..<300 where model.games.count != 2 { try? await Task.sleep(for: .milliseconds(10)) }
        if !model.exportTargets.contains(.android) { model.toggleExport(.android) }
        if model.exportTargets.contains(.ios) { model.toggleExport(.ios) }
        model.openBatch(["0100AAAA00000000", "0100BBBB00000000"])
        XCTAssertEqual(model.batchDraft.map(\.android), [true, true], "出包页勾了安卓：清单默认跟着勾")
        XCTAssertEqual(model.batchDraft.map(\.platforms), [["android"], ["android"]], "批次条目带 android")
        model.batchToggleAll("android")
        XCTAssertEqual(model.batchDraft.map(\.android), [false, false], "「全选 安卓」已全勾时全取消")
        XCTAssertEqual(model.batchDraft.map(\.mac), [false, false], "「全选 安卓」不动 Mac")
        model.batchToggleAll("android")
        XCTAssertEqual(model.batchDraft.map(\.android), [true, true])

        model.batchAndroidSerial = nil
        XCTAssertEqual(model.batchPlan() as NSDictionary, ["source": "batch"] as NSDictionary, "没选手机：只出两个文件，计划不带手机")
        model.batchAndroidSerial = "R5CT00PROBE"
        XCTAssertEqual(model.batchPlan() as NSDictionary, ["source": "batch", "androidSerial": "R5CT00PROBE"] as NSDictionary, "计划带手机")

        XCTAssertEqual(S2ArmLauncherModel.batchPlatformName("android", language: "zh-Hans"), "安卓（Beta）")
        XCTAssertEqual(S2ArmLauncherModel.batchPlatformName("iphone", language: "zh-Hans"), "iPhone")
        XCTAssertEqual(S2ArmLauncherModel.batchPlatformName("mac", language: "zh-Hans"), "Mac")
        // 批量清单里缺文件的原因（作业层原词「本体」）、认不出的来源原因：英 / 法 / 西界面不混中文
        for lang in ["en", "fr", "es"] {
            for text in [S2ArmLauncherModel.requirementsText(GameSummary(catalog: ["id": "0100AAAA00000000", "name": "Alpha", "missing": ["本体"]])!),
                         "请选择 NSP、XCI 文件、解包好的游戏文件夹或包含它们的文件夹。"] {
                XCTAssertNil(BackendText.translate(text, language: lang).range(of: #"\p{Han}"#, options: .regularExpression), "\(lang)：\(BackendText.translate(text, language: lang))")
            }
        }
        XCTAssertEqual(BackendText.launcherText("batch.android.serial", language: "zh-Hans").hasPrefix("选了手机，这批每一款的安卓包出好后都会推到这台手机"), true)
    }

    /// 导出确认页「出安卓包」/ 总控台「推所选到这台安卓手机」（exportAndroidOnly）：每款一单只出安卓、计划带那台手机，一款接一款。
    ///   负对照：exportAndroidOnly 不限定平台（按出包页勾的）→ 计划平台不是只有 android，红
    func testExportAndroidOnlyPlans() async throws {
        let runner = AndroidShotRunner()
        runner.games = [AndroidEntryShotTests.game("0100AAAA00000000", "Alpha"), AndroidEntryShotTests.game("0100BBBB00000000", "Beta")]
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-only"), runner: runner))
        model.refresh()
        for _ in 0..<300 where model.games.count != 2 { try? await Task.sleep(for: .milliseconds(10)) }
        if !model.exportTargets.contains(.ios) { model.toggleExport(.ios) }   // 出包页勾着 iPhone：只出安卓不受它影响
        XCTAssertTrue(model.exportAndroidOnly(["0100AAAA00000000", "0100BBBB00000000"], serial: "R5CT00PROBE").isEmpty)
        for _ in 0..<500 where runner.plans.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(runner.plans.count, 2, "两款各一单")
        for (plan, gid) in zip(runner.plans, ["0100AAAA00000000", "0100BBBB00000000"]) {
            let items = plan["items"] as? [[String: Any]] ?? []
            XCTAssertEqual(items.first?["gameId"] as? String, gid)
            XCTAssertEqual(items.first?["platforms"] as? [String], ["android"], "只出安卓")
            XCTAssertEqual(plan["androidSerial"] as? String, "R5CT00PROBE", "出好推到选的那台")
        }
    }

    /// 新页面的对照图（离屏）：导出确认页安卓一组、总控台安卓一区、批量汇总单列「没推到手机」。S2A_ANDROID_SHOT=<目录> 时存 PNG
    func testAndroidPagesShots() async throws {
        let runner = AndroidShotRunner()
        runner.games = [AndroidEntryShotTests.game("0100AAAA00000000", "Alpha Probe Game").merging(["iphoneReady": true, "iphoneExportable": true]) { $1 },
                        AndroidEntryShotTests.game("0100BBBB00000000", "Beta Probe Game")]
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-pages"), runner: runner))
        model.runAlert = { _ in .alertFirstButtonReturn }
        model.refresh()
        for _ in 0..<300 where model.games.count != 2 { try? await Task.sleep(for: .milliseconds(10)) }
        model.loadAndroidPhones()
        for _ in 0..<300 where model.androidPhones.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.androidPhones.isEmpty)
        model.exportPhones = []
        try shot(AnyView(ExportSheetView(model: model, request: ExportSheetRequest(gameID: "0100AAAA00000000", preselect: nil, results: false), refreshOnAppear: false,
                                         sign: "appleId", layout: "shell", picked: [])), "mac_exportsheet_android", width: 820, height: 1000)
        let phone = PhoneOverview.Phone(device: "U1", name: "Probe iPhone", installed: true, shellCurrent: true, bundleId: "com.s2arm.app", signedAt: Date(), free: false,
                                        expiresAtEstimate: nil, online: .some("usb"), lastSeen: nil, signMode: .appleId, games: [])
        model.phoneOverview = PhoneOverview(phones: [phone]); model.consoleDevice = "U1"; model.selectedID = S2ArmLauncherModel.consoleID
        model.consoleSelection = ["0100AAAA00000000", "0100BBBB00000000"]
        try shot(AnyView(S2ArmAppleRootView(model: model, brand: "S2Arm")), "mac_console_android", width: 1280, height: 1100)
    }

    private func shot(_ view: AnyView, _ name: String, width: CGFloat, height: CGFloat) throws {
        let host = NSHostingView(rootView: AnyView(view.s2aLocalized().frame(width: width, height: height)
            .background(Color(red: 0.11, green: 0.11, blue: 0.12)).environment(\.colorScheme, .dark)))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4)); host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: rep)
        if let dir = ProcessInfo.processInfo.environment["S2A_ANDROID_SHOT"] {
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    /// Mac 欢迎页第 1 步：只差 Xcode / Metal（出 iPhone / Mac 包才用，安卓不用）不挡；别的「准备」项真缺照旧挡。
    /// 负对照：welcomeEnvironmentReady 退回只看 environmentState（ready / readyMac）→ 第一例红
    func testWelcomeNotGatedByAppleBuildTools() async throws {
        func model(_ checks: [[String: Any]]) async -> S2ArmLauncherModel {
            let runner = AndroidShotRunner(); runner.checks = checks
            let m = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
                privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-welcome"), runner: runner))
            m.checkEnvironment()
            for _ in 0..<300 where m.checks.isEmpty || m.checking { try? await Task.sleep(for: .milliseconds(10)) }
            return m
        }
        let only = await model(AndroidEntryShotTests.appleToolsMissing)
        XCTAssertEqual(only.environmentState, .missing, "夹具：Xcode / Metal 是「准备」项，旧判据算没准备好")
        XCTAssertTrue(only.welcomeEnvironmentReady, "只差 Xcode / Metal：欢迎页第 1 步往下走")
        let more = await model(AndroidEntryShotTests.appleToolsMissing + [["id": "engine", "name": "S2Arm 内置引擎", "ok": false, "requiredFor": ["prepare", "launch"]]])
        XCTAssertFalse(more.welcomeEnvironmentReady, "别的准备项真缺：照旧挡")
        let none = await model([])
        XCTAssertFalse(none.welcomeEnvironmentReady, "还没查到任何项：不算准备好")
        XCTAssertEqual(BackendText.launcherText("welcome.tool.appleBuildOnly", language: "zh-Hans").hasPrefix("出 iPhone / iPad / Mac 包时需要"), true)
    }
}
