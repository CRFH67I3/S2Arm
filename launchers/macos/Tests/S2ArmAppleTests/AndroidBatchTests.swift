// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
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
        XCTAssertEqual(BackendText.launcherText("batch.android.serial", language: "zh-Hans").hasPrefix("选了手机，这批每一款的安卓包出好后都会推到这台手机"), true)
    }
}
