import XCTest
import LauncherPadBridge
import TestPixels
import NXCore
import NXLauncher
import NXModel
@testable import SaveSync
@testable import NX2AppleUI
@testable import S2ArmAppleAdapter

/// 批量出包/安装的勾选规则（N30）。期望照规格手写：绿勾点一下 = 重新安装，建议重做的勾了就重做，开着全部重新出包就都重做
final class BatchPickerTests: XCTestCase {
    private typealias Cells = [ExportPlatform: BatchCell]
    private func row(_ cells: Cells, wanted: Set<ExportPlatform> = []) -> BatchRow {
        var r = BatchRow(id: "a", name: "示例"); r.wanted = wanted; r.seed(cells); return r
    }
    private let latest = BatchCell(packed: true, current: true, device: true)
    private let outdated = BatchCell(packed: true, old: true, device: true)
    private let staleOnDevice = BatchCell(packed: true, stale: true, current: true, device: true)
    private let macReady = BatchCell(packed: true, current: true, mac: true)

    func testNeverPackedIsPackedThenInstalled() {
        let cells: Cells = [.ios: BatchCell(device: true), .mac: BatchCell(mac: true)]
        var r = row(cells)
        XCTAssertTrue(r.picked.isEmpty); XCTAssertTrue(r.work(cells).isEmpty)
        r.set(.ios, true, cells); r.set(.mac, true, cells)
        XCTAssertEqual(r.work(cells), BatchWork(pack: [.ios, .mac], install: [.ios], kind: .pack))
        XCTAssertEqual(row(cells, wanted: [.ios]).picked, [.ios], "刚加入的先勾好上次的平台")
    }

    func testPackedOnlyInstalls() {
        let ready: Cells = [.ios: BatchCell(packed: true, device: true)]
        var r = row(ready); r.set(.ios, true, ready)
        XCTAssertEqual(r.work(ready), BatchWork(pack: [], install: [.ios], kind: .install))
        let nowhere: Cells = [.ios: BatchCell(packed: true)]
        XCTAssertTrue(r.work(nowhere).isEmpty, "没选设备、又不重出：没事可做，不算进款数")
        XCTAssertEqual(r.work(nowhere, all: true), BatchWork(pack: [.ios], install: [], kind: .rebuild))
    }

    func testLatestTurnsIntoReinstall() {
        let cells: Cells = [.ios: latest]
        var r = row(cells)
        XCTAssertEqual(latest.look, .installed); XCTAssertTrue(r.picked.isEmpty)
        r.set(.ios, true, cells)
        XCTAssertEqual(r.work(cells), BatchWork(pack: [], install: [.ios], kind: .install))
        XCTAssertEqual(r.work(cells, all: true), BatchWork(pack: [.ios], install: [.ios], kind: .rebuild), "开着全部重新出包：绿勾也重做")
        r.set(.ios, false, cells); XCTAssertTrue(r.work(cells).isEmpty)
    }

    func testMacReadyMeansExportAgain() {
        let cells: Cells = [.mac: macReady, .ios: BatchCell(packed: true, device: true)]
        var r = row(cells)
        r.set(.mac, true, cells); r.set(.ios, true, cells)
        XCTAssertEqual(r.work(cells), BatchWork(pack: [.mac], install: [.ios], kind: .rebuild), "Mac 没有安装：点绿勾就是重出，不牵连别的平台")
        r.set(.mac, false, cells); XCTAssertEqual(r.work(cells), BatchWork(pack: [], install: [.ios], kind: .install))
    }

    func testOutdatedOnDeviceIsAnUpdate() {
        let cells: Cells = [.ios: outdated]
        var r = row(cells)
        XCTAssertEqual(r.picked, [.ios])
        XCTAssertEqual(r.work(cells), BatchWork(pack: [], install: [.ios], kind: .update))
        r.set(.ios, false, cells)
        XCTAssertEqual(cells[.ios]?.look, .update, "取消了，更新图标还在"); XCTAssertTrue(r.work(cells).isEmpty)
    }

    func testSwitchOffOnlyRedoesTheSuggested() {
        let cells: Cells = [.ios: staleOnDevice, .android: BatchCell(packed: true, old: true, device: true)]
        var r = row(cells)
        XCTAssertEqual(r.picked, [.ios, .android])
        XCTAssertEqual(r.work(cells), BatchWork(pack: [.ios], install: [.ios, .android], kind: .rebuild), "只重做建议重做的")
        XCTAssertEqual(r.work(cells, all: true), BatchWork(pack: [.ios, .android], install: [.ios, .android], kind: .rebuild))
        r.set(.ios, false, cells)
        XCTAssertEqual(r.work(cells), BatchWork(pack: [], install: [.android], kind: .update))
    }

    /// 没勾的不动：建议重做的、出过的，开着全部重新出包也一样
    func testUntickedIsLeftAlone() {
        let cells: Cells = [.ios: BatchCell(packed: true, stale: true, device: true), .android: latest, .mac: macReady]
        var r = row(cells)
        XCTAssertTrue(r.picked.isEmpty); XCTAssertTrue(r.work(cells).isEmpty); XCTAssertTrue(r.work(cells, all: true).isEmpty)
        r.set(.ios, true, cells); XCTAssertEqual(r.work(cells), BatchWork(pack: [.ios], install: [.ios], kind: .rebuild), "勾了才重做")
    }

    /// 一款只算一种：出包、重新出包、安装、更新，排前面的优先
    func testEachGameCountsOnce() {
        let cells: Cells = [.ios: outdated, .tvos: BatchCell(packed: true, device: true), .android: staleOnDevice, .mac: BatchCell(mac: true)]
        var r = row(cells); XCTAssertEqual(r.work(cells).kind, .rebuild)
        r.set(.android, false, cells); XCTAssertEqual(r.work(cells).kind, .update)
        r.set(.tvos, true, cells); XCTAssertEqual(r.work(cells).kind, .install)
        r.set(.mac, true, cells); XCTAssertEqual(r.work(cells).kind, .pack)
        XCTAssertEqual(r.work(cells, all: true).kind, .pack)
    }

    /// 批次记录里哪些是重做；旧记录没有这一项、有第一次出的平台，都写「出包」
    @MainActor func testRebuildsAreNamed() {
        let loc = Localizer(Lang.all.first { $0.code == "zh-Hant" }!)
        func noun(_ item: [String: Any], _ left: [String]) -> String {
            TaskText(loc: loc).status(LauncherTask(id: "a", kind: .export, gameID: "a", name: "示例", device: nil, state: .queued, place: .batch, rebuild: S2ArmLauncherModel.batchRepacks(item, left)))
        }
        XCTAssertEqual(noun(["rebuild": ["iphone", "mac"]], ["iphone", "mac"]), "等待重新出包")
        XCTAssertEqual(noun(["rebuild": ["iphone"]], ["iphone", "mac"]), "等待出包")
        XCTAssertEqual(noun(["rebuild": ["iphone"], "androidPackage": "keep"], ["iphone", "android"]), "等待重新出包", "只装现有 Android 包的不算")
        XCTAssertEqual(noun([:], ["iphone"]), "等待出包")
    }

    func testBusyPlatformsStayOut() {
        let cells: Cells = [.ios: BatchCell(packed: true, old: true, device: true, busy: true), .android: BatchCell(device: true)]
        var r = row(cells)
        XCTAssertTrue(r.picked.isEmpty)
        r.set(.ios, true, cells); XCTAssertTrue(r.picked.isEmpty)
        r.set(.android, true, cells); XCTAssertEqual(r.work(cells).pack, [.android])
    }

    func testTouchedRowsKeepTheirTicks() {
        var r = row([.ios: BatchCell(device: true)])
        r.set(.ios, true, [.ios: BatchCell(device: true)])
        r.seed([.ios: latest]); XCTAssertEqual(r.picked, [.ios])
    }
}
