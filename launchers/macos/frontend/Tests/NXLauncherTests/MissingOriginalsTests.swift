// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import XCTest
import NXCore
import NXModel
@testable import NX2AppleUI
@testable import S2ArmAppleAdapter

/// 原件不在原处（外接盘没接上、文件被挪走）：批量页与出包页。期望照规格手写
@MainActor final class MissingOriginalsTests: XCTestCase {
    private typealias Cells = [ExportPlatform: BatchCell]
    private let away = MissingFile(name: "示例.nsp", folder: "/Volumes/Example/示例", volume: "Games", mounted: false)
    private static func file(_ name: String, volume: String = "Games", mounted: Bool = false) -> [String: Any] {
        ["name": name, "folder": volume.isEmpty ? "/Users/example/示例" : "/Volumes/\(volume)/示例", "volume": volume, "mounted": mounted]
    }
    private static func lost(_ id: String, _ files: [[String: Any]], _ extra: [String: Any] = [:]) -> [String: Any] {
        LauncherGalleryTests.game(id, "示例 " + id, ["missing": files.map { "找不到游戏文件「\($0["name"]!)」" }, "missingFiles": files, "androidReady": false].merging(extra) { $1 })
    }
    private func load(_ fixture: SettingsFixture, _ games: [[String: Any]]) async throws {
        fixture.runner.overrides["catalog"] = ["keys": ["ready": true], "games": games]
        fixture.model.refresh()
        try await waitForUI { !fixture.model.loading && fixture.model.games.count == games.count }
    }

    /// 只收起要出包才做得到的勾，已出好的照样能装；原件回来还原勾选
    func testPicksThatNeedPackingAreHeldAndRestored() {
        let cells: Cells = [.ios: BatchCell(packed: true, device: true), .mac: BatchCell(mac: true)]
        var r = BatchRow(id: "a", name: "示例"); r.set(.ios, true, cells); r.set(.mac, true, cells)
        r.setOriginals([away], cells)
        XCTAssertEqual(r.picked, [.ios]); XCTAssertEqual(r.work(cells), BatchWork(pack: [], install: [.ios], kind: .install))
        XCTAssertTrue(r.stopped(cells[.mac]!)); XCTAssertFalse(r.stopped(cells[.ios]!), "已出好的照样能勾")
        r.set(.mac, true, cells)
        XCTAssertEqual(r.picked, [.ios], "停用的点不动")
        XCTAssertEqual(r.work(cells, all: true), BatchWork(pack: [], install: [.ios], kind: .install), "开着全部重新出包：不重做，照样装现有的包")
        r.set(.ios, false, cells); r.set(.ios, true, cells); XCTAssertEqual(r.work(cells).install, [.ios])
        r.checking = true   // 还在核对：不停用，交给作业核实
        XCTAssertFalse(r.stopped(cells[.mac]!)); r.set(.mac, true, cells); XCTAssertEqual(r.work(cells).pack, [.mac])
        r.setOriginals([away], cells)   // 重读一次还是不在：记下的勾不能丢
        r.setOriginals([], cells)
        XCTAssertEqual(r.picked, [.ios, .mac]); XCTAssertEqual(r.work(cells).pack, [.mac])
    }

    /// 「只能安装」列出的平台 = 没停用的格子，去掉已经是最新的和 Mac
    func testInstallListMatchesTheBoxes() {
        let every = [false, true].flatMap { p in [false, true].flatMap { s in [false, true].flatMap { c in [false, true].map { BatchCell(packed: p, stale: s, current: c, old: $0, device: true) } } } }
        for one in every {
            let cells: Cells = [.ios: one, .tvos: BatchCell(), .android: BatchCell(packed: true, device: true), .mac: BatchCell(packed: true, mac: true)]
            var r = BatchRow(id: "a", name: "示例"); r.setOriginals([away], cells)
            XCTAssertEqual(BatchRow.installs(cells).contains(.ios), !r.stopped(one) && one.look != .installed, "\(one)")
            XCTAssertTrue(BatchRow.installs(cells).contains(.android)); XCTAssertFalse(BatchRow.installs(cells).contains(.mac)); XCTAssertFalse(BatchRow.installs(cells).contains(.tvos))
        }
    }

    /// 建议重做的、Mac 上出好的：只装现有的包，不带上重出；重新出包和 Mac 再出一次停用
    func testStaleAndMacReady() {
        let cells: Cells = [.ios: BatchCell(packed: true, stale: true, device: true), .tvos: BatchCell(packed: true, stale: true, current: true, device: true), .mac: BatchCell(packed: true, current: true, mac: true)]
        var r = BatchRow(id: "a", name: "示例"); r.setOriginals([away], cells); r.seed(cells)
        XCTAssertTrue(r.picked.isEmpty)
        XCTAssertEqual(BatchRow.platforms.filter { cells[$0].map(r.stopped) ?? false }, [.tvos, .mac])
        r.set(.ios, true, cells)
        XCTAssertEqual(r.work(cells), BatchWork(pack: [], install: [.ios], kind: .install))
    }

    /// 每块盘一条、各写几款；接上后换成绿的那条，几秒后自己收；文件被挪走的不算进盘
    func testDrivesComeBackOnTheBatchPage() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, fine: [String: Any] = ["iphoneReady": false, "androidReady": false]
        try await load(fixture, ["a", "b", "c", "d"].map { LauncherGalleryTests.game($0, "示例 " + $0, fine) })
        m.openBatch()
        try await waitForUI { !m.batchReading && !m.loading }
        let cells = m.batchCells()
        for i in 0..<2 { m.batchDraft[i].set(.mac, true, cells[m.batchDraft[i].id] ?? [:]) }
        try await load(fixture, [Self.lost("a", [Self.file("1.nsp"), Self.file("2.nsp")], fine), Self.lost("b", [Self.file("3.nsp")], fine),
                                 Self.lost("c", [Self.file("4.nsp", volume: "Old")], fine), Self.lost("d", [Self.file("5.nsp", volume: "")], fine)])
        XCTAssertEqual(m.batchDrivesOff, [BatchDrive(name: "Games", count: 2), BatchDrive(name: "Old", count: 1)])
        XCTAssertTrue(m.batchDraft.allSatisfy(\.picked.isEmpty))
        try await load(fixture, [LauncherGalleryTests.game("a", "示例 a", fine), LauncherGalleryTests.game("b", "示例 b", fine),
                                 Self.lost("c", [Self.file("4.nsp", volume: "Old")], fine), LauncherGalleryTests.game("d", "示例 d", fine)])
        XCTAssertEqual(m.batchDrivesOff.map(\.name), ["Old"])
        XCTAssertEqual(m.batchDrivesBack, [BatchDrive(name: "Games", count: 2, back: true, restored: true)])
        XCTAssertEqual(m.batchDraft.map(\.picked), [[.mac], [.mac], [], []])
    }

    /// 出包页：刚核对过不在才停用；核对途中、核对不出来都不挡；只把现有安卓包推过去不需要原件
    func testExportStopsOnlyWhenSurelyMissing() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model
        try await load(fixture, [Self.lost("a", [Self.file("1.nsp")], ["androidReady": true])])
        let g = try XCTUnwrap(m.games.first)
        func stops(_ p: [ExportPlatform], keep: Bool? = nil) -> Bool { m.exportBlocker(g, platforms: p, androidKeep: keep)?.stopsStart ?? false }
        XCTAssertTrue(stops([.mac])); XCTAssertTrue(stops([.ios, .android]))
        XCTAssertNil(m.exportBlocker(g, platforms: [.android], androidKeep: true))
        XCTAssertFalse(stops([.android])); XCTAssertTrue(stops([.android], keep: false))
        m.checkOriginals()
        XCTAssertFalse(stops([.mac]), "还在核对")
        try await waitForUI { !m.loading }
        XCTAssertTrue(stops([.mac]))
        fixture.runner.overrides["catalog"] = ["failCode": "library_busy", "message": "忙"]
        m.checkOriginals(); try await waitForUI { !m.loading }
        XCTAssertFalse(stops([.mac]), "没核对出来：不凭旧读数挡")
        try await load(fixture, [LauncherGalleryTests.game("a")])
        XCTAssertNil(m.exportBlocker(try XCTUnwrap(m.games.first), platforms: [.mac]))
    }

    /// 接上、退出外接盘都会重读
    func testVolumeChangesReload() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, center = NotificationCenter()
        try await load(fixture, [LauncherGalleryTests.game("a")])
        m.watchVolumes(center)
        for name in [NSWorkspace.didUnmountNotification, NSWorkspace.didMountNotification] {
            let before = fixture.runner.requests.filter { $0["operation"] as? String == "catalog" }.count
            center.post(name: name, object: nil)
            try await waitForUI { !m.loading && fixture.runner.requests.filter { $0["operation"] as? String == "catalog" }.count == before + 1 }
        }
    }

    private func relinked(_ found: [String], older: [String: String] = [:]) -> [String: Any] { ["type": "log", "relink": ["found": found, "older": older] as [String: Any]] }

    /// 选择新位置：找到的当场恢复勾选、顺序不变，不说成盘接回来了；停止后已找到的保留
    func testChoosingANewPlaceKeepsTheListAndPicks() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, fine: [String: Any] = ["iphoneReady": false, "androidReady": false], ids = ["a", "b", "c"]
        let whole = ids.map { LauncherGalleryTests.game($0, "示例 " + $0, fine) }, lost = ids.map { Self.lost($0, [Self.file($0 + ".nsp")], fine) }
        try await load(fixture, whole); m.openBatch(); try await waitForUI { !m.batchReading && !m.loading }
        let cells = m.batchCells()
        for i in 0..<3 { m.batchDraft[i].set(.mac, true, cells[m.batchDraft[i].id] ?? [:]) }
        try await load(fixture, lost)
        fixture.runner.overrides["catalog"] = ["keys": ["ready": true], "games": [whole[0], lost[1], lost[2]]]
        fixture.runner.overrides["relink"] = ["events": [relinked(["A"])], "stays": true]
        m.findOriginals(ids, in: [URL(fileURLWithPath: "/tmp/new")])
        try await waitForUI { m.relink?.step.found == ["A"] && !m.loading && m.batchDraft[0].originals.isEmpty }
        let sent = try XCTUnwrap(fixture.runner.requests.last { $0["operation"] as? String == "relink" })
        XCTAssertEqual(sent["gameIds"] as? [String], ids); XCTAssertEqual(sent["paths"] as? [String], ["/tmp/new"])
        XCTAssertEqual(m.batchDraft.map(\.id), ids); XCTAssertEqual(m.batchDraft.map(\.picked), [[.mac], [], []], "找到的先还原，其余照旧停用")
        XCTAssertTrue(m.batchDrivesBack.isEmpty); XCTAssertEqual(m.relinkLeft, 2)
        m.stopRelink()
        XCTAssertEqual(m.relink?.running, false); XCTAssertEqual(m.relink?.stopped, true); XCTAssertEqual(m.relink?.step.found, ["A"])

        fixture.runner.overrides["catalog"] = ["keys": ["ready": true], "games": whole]
        fixture.runner.overrides["relink"] = ["found": ["B", "C"], "older": [String: String]()]
        m.findOriginals(["b", "c"], in: [URL(fileURLWithPath: "/tmp/new")])
        try await waitForUI { m.relink?.running == false && !m.loading && m.batchDraft.allSatisfy(\.originals.isEmpty) }
        XCTAssertEqual(m.batchDraft.map(\.picked), [[.mac], [.mac], [.mac]]); XCTAssertEqual(m.relinkLeft, 0)
        XCTAssertTrue(m.batchDrivesBack.isEmpty, "是换了位置，不是盘接回来")
    }

    /// 只找到旧版、一款都没有、出错：都留着结果，什么都不恢复；盘有变化就收掉
    func testChoosingTheWrongPlaceSaysSo() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, center = NotificationCenter(); m.watchVolumes(center)
        try await load(fixture, [Self.lost("a", [Self.file("1.nsp")])]); m.openBatch(); try await waitForUI { !m.batchReading && !m.loading }
        func find(_ answer: [String: Any]) async throws {
            fixture.runner.overrides["relink"] = answer; m.findOriginals(["a"], in: [URL(fileURLWithPath: "/tmp/new")])
            try await waitForUI { m.relink?.running == false }
        }
        try await find(["found": [String](), "older": ["A": "1.0.0"]])
        XCTAssertEqual(m.relink?.step.older, ["A": "1.0.0"]); XCTAssertEqual(m.relinkLeft, 1); XCTAssertFalse(m.batchDraft[0].originals.isEmpty)
        try await find(["failCode": "input_permission", "message": "读不了"])
        XCTAssertNotNil(m.relink?.failure)
        center.post(name: NSWorkspace.didMountNotification, object: nil)
        try await waitForUI { m.relink == nil && !m.loading }
    }

    /// 悬停提示：同一文件夹只写一次，最多列三个文件；盘没接上和被挪走两种说法
    func testTooltip() {
        let zh = Localizer(Lang("zh-Hant"))
        let four = (1...4).map { MissingFile(name: "\($0).nsp", folder: "/Volumes/Example/示例", volume: "Games", mounted: true) }
        let moved = four.tip(zh)
        XCTAssertEqual(moved.title, "找不到 4 個原檔")
        XCTAssertEqual(moved.rows.map(\.1), ["/Volumes/Example/示例", "1.nsp\n2.nsp\n3.nsp\n還有 1 個"])
        let off = [away].tip(zh)
        XCTAssertEqual(off.title, "找不到原檔"); XCTAssertEqual(off.rows.map(\.1), ["Games，沒有接上", "示例.nsp"])
        XCTAssertEqual([away].sentence(zh), "找不到原檔，磁碟 Games 沒有接上")
    }
}
