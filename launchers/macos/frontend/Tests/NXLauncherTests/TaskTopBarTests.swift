// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
//
// #3591 界面改版合入前补回：顶栏任务入口的「做完 / 没成」提示（原先的顶栏动态窗口 bfb5dabb1e，改版后是任务入口）。期望手写
//
import XCTest
import S2ArmAppleAdapter
@testable import NX2AppleUI

@MainActor final class TaskTopBarTests: XCTestCase {
    private var fixture: SettingsFixture!
    private var model: S2ArmLauncherModel { fixture.model }
    override func setUp() async throws { fixture = try SettingsFixture() }
    override func tearDown() async throws { fixture.remove() }

    // bfb5dabb1e：顶栏任务入口——没成的亮红点、点它直接停在那件没成的；别的一件成了红点照留，没成的那件重做成了红点收起；
    //   这一轮都做完闪 ✓ 两秒后回普通图标，没成的不闪
    func testTopBarTaskButtonFlashesDoneClearsAlertAndOpensTheFailure() async throws {
        let phone = TaskDevice(id: "D1", name: "My iPhone", kind: "iPhone")
        func ended(_ gid: String, _ end: JobOutcome.State) -> JobSession {
            var s = JobSession(kind: .install, gameID: gid, name: "Game " + gid, phase: .finished(end)); s.device = phone; return s
        }
        model.recordTask(ended("A", .failed))
        XCTAssertTrue(model.taskAlert, "没成：亮红点")
        XCTAssertFalse(model.taskDone, "没成的不闪 ✓")
        model.recordTask(ended("B", .completed))
        XCTAssertTrue(model.taskAlert, "别的一件成了：没成的 A 还在，红点留着")
        XCTAssertTrue(model.taskDone, "这一轮都做完：闪 ✓")
        try await waitForUI { !model.taskDone }
        model.openTasksFromTopBar()
        let picked = model.tasks.first { $0.id == model.taskSelection }
        XCTAssertEqual(picked?.gameID, "A", "亮红点时点入口：直接停在没成的那件")
        XCTAssertEqual(picked?.state, .failed)
        model.closeTasks()
        model.recordTask(ended("A", .failed))
        XCTAssertTrue(model.taskAlert)
        model.recordTask(ended("A", .completed))
        XCTAssertFalse(model.taskAlert, "没成的那件重做成了：红点收起")
    }
}
