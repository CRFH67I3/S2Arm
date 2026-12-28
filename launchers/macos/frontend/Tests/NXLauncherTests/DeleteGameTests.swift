// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import XCTest
@testable import NX2AppleUI
@testable import NXLauncher
import NXModel
import S2ArmAppleAdapter

/// 删除游戏：勾选、进度、没移成的重试、任务清单、上次没移完的。作业全是假的，不碰任何文件
@MainActor final class DeleteGameTests: XCTestCase {
    static func gb(_ v: Double) -> Int64 { Int64(v * 1_000_000_000) }
    static func plan(shared: [String] = [], volume: String = "", missing: Int = 0, saves: Int64 = 12_000_000) -> [String: Any] {
        ["gameId": "fixture", "gameBytes": gb(22.7), "sources": ["bytes": gb(15.9), "paths": missing == 2 ? [] : ["/tmp/s2a-fixture/示例.nsp"], "total": 2, "missing": missing, "volume": volume, "sharedWith": shared], "saves": ["bytes": saves]]
    }
    static func step(_ item: String, _ state: String, _ i: Int, _ n: Int = 3, _ more: [String: Any] = [:]) -> [String: Any] {
        ["type": "removed", "item": item, "itemState": state, "itemIndex": i, "itemCount": n].merging(more) { $1 }
    }
    static let begin = [step("library", "deleting", 0), step("sources", "deleting", 0), step("sources", "done", 1), step("saves", "deleting", 1), step("saves", "done", 2)]
    static let end = step("library", "done", 3, 3, ["freedBytes": gb(22.7)])
    static let unplugged = [step("library", "deleting", 0, 2), step("sources", "deleting", 0, 2), step("sources", "failed", 1, 2, ["reason": "unmounted", "volume": "Games"]), step("library", "done", 2, 2, ["freedBytes": gb(22.7)])]
    static let unpluggedResult: [String: Any] = ["events": unplugged, "freedBytes": gb(22.7), "trashedBytes": 0, "failed": [["item": "sources", "reason": "unmounted", "volume": "Games"]]]

    private func fixture() async throws -> (SettingsFixture, S2ArmLauncherModel, GameSummary) {
        let f = try SettingsFixture()
        addTeardownBlock { @MainActor in f.remove() }
        f.model.refresh(); try await waitForUI { !f.model.loading && !f.model.games.isEmpty }
        f.runner.overrides["deletePlan"] = Self.plan()
        return (f, f.model, try XCTUnwrap(f.model.games.first))
    }
    private func sent(_ f: SettingsFixture) -> [[String: Any]] { f.runner.requests.filter { $0["operation"] as? String == "delete" } }

    func testEachStepShowsAndTheListDropsTheGameFirst() async throws {
        let (f, m, game) = try await fixture()
        f.runner.overrides["delete"] = ["events": Self.begin, "stays": true]
        m.openDelete(game)
        let reads = f.runner.requests.filter { $0["operation"] as? String == "catalog" }.count
        m.deleteGame(game, options: .init(sources: true, saves: true))
        try await waitForUI { m.deleteRuns[game.id]?.index == 2 }
        let run = try XCTUnwrap(m.deleteRuns[game.id])
        XCTAssertEqual(run.steps, [.library: .deleting, .sources: .done, .saves: .done]); XCTAssertTrue(run.running)
        XCTAssertGreaterThan(f.runner.requests.filter { $0["operation"] as? String == "catalog" }.count, reads, "一从清单拿掉就重读，不等文件删完")
        XCTAssertEqual(sent(f).last?["sources"] as? Bool, true); XCTAssertEqual(sent(f).last?["saves"] as? Bool, true)
        // 任务清单：同一份项数，不给停止
        let task = try XCTUnwrap(m.tasks.first { $0.kind == .delete })
        XCTAssertEqual(task.action, .none); XCTAssertEqual(task.items, .init(done: 2, count: 3)); XCTAssertEqual(try XCTUnwrap(task.fraction), 2.0 / 3, accuracy: 0.001)
        m.endTask(task.id); XCTAssertEqual(m.deleteRuns[game.id]?.running, true)
        // 关掉窗口照样删，再打开接着看
        m.deleteFor = nil; m.deleteSheetClosed(game.id); XCTAssertNotNil(m.deleteRuns[game.id]); XCTAssertEqual(m.libraryNotice?.kind, .running)
        m.openDelete(game); XCTAssertEqual(m.deleteRuns[game.id]?.steps.count, 3)
    }

    /// 交给后台删的还没真释放：窗口写后台释放多少，不写已释放；剩余空间也不先加上去
    func testBackgroundDeletionIsNotCountedAsFreed() async throws {
        let (f, m, game) = try await fixture()
        f.runner.overrides["delete"] = ["events": [Self.step("library", "deleting", 0, 1), Self.step("library", "done", 1, 1, ["freeingBytes": Self.gb(22.7)])], "freeingBytes": Self.gb(22.7), "trashedBytes": 0, "failed": []]
        m.openDelete(game); m.deleteGame(game)
        try await waitForUI { m.deleteRuns[game.id]?.running == false }
        XCTAssertEqual(m.deleteRuns[game.id]?.freed, 0); XCTAssertEqual(m.deleteRuns[game.id]?.freeing, Self.gb(22.7))
    }

    func testDoneOnceSeenIsNotRepeated() async throws {
        let (f, m, game) = try await fixture()
        f.runner.overrides["delete"] = ["events": Self.begin + [Self.end], "freedBytes": Self.gb(22.7), "trashedBytes": Self.gb(15.9), "failed": []]
        m.openDelete(game); m.deleteGame(game, options: .init(sources: true, saves: true))
        try await waitForUI { m.deleteRuns[game.id]?.running == false && m.libraryNotice?.kind == .done }
        XCTAssertEqual(m.deleteRuns[game.id]?.freed, Self.gb(22.7)); XCTAssertEqual(m.deleteRuns[game.id]?.trashed, Self.gb(15.9)); XCTAssertEqual(m.libraryNotice?.key, "s2arm.notice.delete.both")
        m.deleteSheetClosed(game.id)
        XCTAssertNil(m.libraryNotice); XCTAssertNil(m.deleteRuns[game.id])
        // 什么都没勾：发出去的就是都保留
        m.deleteGame(game); try await waitForUI { m.libraryNotice?.kind == .done }
        XCTAssertEqual(sent(f).last?["sources"] as? Bool, false); XCTAssertEqual(sent(f).last?["saves"] as? Bool, false); XCTAssertEqual(m.libraryNotice?.key, "s2arm.notice.delete")
    }

    func testOnlyWhatFailedIsRetried() async throws {
        let (f, m, game) = try await fixture()
        f.runner.overrides["delete"] = Self.unpluggedResult
        m.deleteGame(game, options: .init(sources: true))
        try await waitForUI { m.libraryNotice?.kind == .failed }
        XCTAssertEqual(m.deleteRuns[game.id]?.failed, [.sources]); XCTAssertEqual(m.deleteRuns[game.id]?.reasons[.sources], .init(kind: "unmounted", volume: "Games")); XCTAssertEqual(m.deleteRuns[game.id]?.freed, Self.gb(22.7), "删掉的照算")
        let task = try XCTUnwrap(m.tasks.first { $0.kind == .delete }); XCTAssertEqual(task.state, .failed)
        f.runner.overrides["catalog"] = ["games": [LauncherGalleryTests.game("other", "示例赛车")]]   // 已经不在游戏库
        m.refresh(); try await waitForUI { !m.games.contains { $0.id == game.id } }
        try XCTUnwrap(m.taskRetry(task))(); XCTAssertEqual(m.deleteFor?.id, game.id, "从清单重试回到同一个窗口"); XCTAssertNotNil(m.deleteRuns[game.id])
        f.runner.overrides["delete"] = ["events": [Self.step("sources", "deleting", 0, 1), Self.step("sources", "done", 1, 1)], "trashedBytes": Self.gb(15.9), "failed": []]
        m.retryDelete(game.id)
        try await waitForUI { m.deleteRuns[game.id]?.running == false }
        XCTAssertEqual(sent(f).last?["retry"] as? Bool, true); XCTAssertNil(sent(f).last?["sources"])
        XCTAssertEqual(m.deleteRuns[game.id]?.failed, []); XCTAssertEqual(m.deleteRuns[game.id]?.freed, Self.gb(22.7))
    }

    func testRefusedBeforeStartingLeavesTheChoices() async throws {
        let (f, m, game) = try await fixture()
        f.runner.overrides["delete"] = ["failCode": "library_busy", "message": "游戏库正在使用中"]
        m.openDelete(game); m.deleteGame(game, options: .init(sources: true))
        try await waitForUI { m.deleteRuns[game.id]?.running == false }
        XCTAssertTrue(m.deleteRuns[game.id]?.steps.isEmpty == true); XCTAssertFalse(m.deleteRuns[game.id]?.error.isEmpty ?? true)
        XCTAssertFalse(m.games.isEmpty)
        m.openDelete(game); XCTAssertNil(m.deleteRuns[game.id], "再打开从头选")
    }

    func testBrokenOffMidwayCanBeRetried() async throws {
        let (f, m, game) = try await fixture()
        f.runner.overrides["delete"] = ["events": Array(Self.begin.prefix(3)), "failCode": "job_failed", "message": "断了"]
        m.deleteGame(game, options: .init(sources: true, saves: true))
        try await waitForUI { m.deleteRuns[game.id]?.running == false }
        XCTAssertEqual(m.deleteRuns[game.id]?.failed, [.saves]); XCTAssertEqual(m.deleteRuns[game.id]?.reasons[.saves]?.kind, "interrupted")
    }

    /// 上次没移完：问一次，不自己接着移；按 × 就是不移了
    func testInterruptedLastTimeAsksOnce() async throws {
        let f = try SettingsFixture(); defer { f.remove() }
        let m = f.model
        f.runner.overrides["catalog"] = ["games": [LauncherGalleryTests.game("other", "示例赛车")], "pendingDeletes": [["gameId": "GONE", "name": "示例冒险", "items": ["sources", "saves"]]]]
        m.refresh(); try await waitForUI { m.libraryNotice != nil }
        XCTAssertEqual(m.libraryNotice, .init(kind: .failed, key: "s2arm.notice.delete.part", name: "示例冒险", detail: "2", gameID: "GONE"))
        XCTAssertTrue(sent(f).isEmpty, "不自动接着移")
        m.openDelete("GONE"); XCTAssertEqual(m.deleteFor?.name, "示例冒险"); m.deleteFor = nil; m.deleteSheetClosed("GONE")
        XCTAssertNotNil(m.deleteRuns["GONE"])
        m.closeLibraryNotice(); try await waitForUI { !self.sent(f).isEmpty }
        XCTAssertEqual(sent(f).last?["forget"] as? Bool, true); XCTAssertNil(m.deleteRuns["GONE"])
    }

    /// 只忘掉这台、这一款的同步记录
    func testForgettingTheCloudBaseTouchesNothingElse() throws {
        let name = "s2a-delete-tests-" + UUID().uuidString, d = try XCTUnwrap(UserDefaults(suiteName: name)); defer { d.removePersistentDomain(forName: name) }
        for key in ["S2ASaveSync.base.Drive.A1", "S2ASaveSync.base.Old.A1", "S2ASaveSync.base.Drive.B2", "S2ASaveSync.device", "S2ASaveSync.last.Drive.A1"] { d.set("x", forKey: key) }
        S2ArmLauncherModel.forgetCloudBase("A1", in: d)
        XCTAssertEqual(Set(d.persistentDomain(forName: name)?.keys.map { $0 } ?? []), ["S2ASaveSync.base.Drive.B2", "S2ASaveSync.device", "S2ASaveSync.last.Drive.A1"])
    }
}
