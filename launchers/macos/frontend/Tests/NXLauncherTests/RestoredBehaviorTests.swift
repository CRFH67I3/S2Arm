// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
//
// #3591 界面改版合入前补回：改版重做任务页、存档页、顶栏时丢掉的、玩家看得到的行为。每条注明原先加它的提交。
//   画到不上屏的舞台：按钮按手柄登记的控件标识认，文字按实际字形认（英文界面，Vision 识别；SwiftUI 不完整暴露静态文字的无障碍树）。期望手写
//
import AppKit
import SwiftUI
import Vision
import XCTest
import TestPixels
import NXCore
import NXLauncher
import NXModel
import S2ArmAppleAdapter
@testable import NX2AppleUI

@MainActor final class RestoredBehaviorTests: XCTestCase {
    private var fixture: SettingsFixture!
    private var model: S2ArmLauncherModel { fixture.model }

    override func setUp() async throws { fixture = try SettingsFixture() }
    override func tearDown() async throws { fixture.remove() }

    /// 画出一页：手柄能到的控件标识 + 认出来的整页文字（去空白、小写）
    private func screen(_ view: AnyView, size: CGSize = CGSize(width: 900, height: 1000)) async throws -> (ids: Set<String>, text: String) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.environmentObject(Localizer(.en)).environment(\.padControls, fixture.navigation).environment(\.colorScheme, .dark)
            .frame(width: size.width, height: size.height, alignment: .topLeading).background(Color.black)
            .transaction { $0.disablesAnimations = true; $0.animation = nil })
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: size), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        UIStage.show(window)
        fixture.navigation.source.controllers = { [] }; fixture.navigation.attach(window)
        defer { fixture.navigation.detach(); window.close() }
        try await settledUI(window, fixture.navigation)
        let ids = Set(fixture.navigation.controlTargets(in: window).map(\.id))
        let bitmap = try XCTUnwrap(TestPixels.render(host))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        return (ids, Self.plain(text))
    }
    private static func plain(_ s: String) -> String { s.filter { !$0.isWhitespace }.lowercased() }
    private func has(_ shown: (ids: Set<String>, text: String), _ phrase: String) -> Bool { shown.text.contains(Self.plain(phrase)) }

    private func detail(_ task: LauncherTask) -> AnyView {
        AnyView(TaskDetail(model: model, covers: CoverCache(), task: task, install: { _ in }, freeSpace: { _ in }, uiLanguage: "en"))
    }
    private func task(_ s: JobSession, _ state: LauncherTask.State, device: TaskDevice? = nil) -> LauncherTask {
        var t = LauncherTask(id: "t1", kind: s.kind, gameID: s.gameID, name: s.name, device: device, state: state, place: .history, session: s)
        t.ended = Date()
        return t
    }
    private func exported(_ platform: ExportPlatform, _ set: (inout ExportRun.Outcome) -> Void) -> JobSession {
        var s = JobSession(kind: .export, gameID: "fixture", name: "Demo", phase: .finished(.completed))
        var run = ExportRun(platforms: [platform])
        var o = ExportRun.Outcome(state: .completed); set(&o)
        run.outcomes[platform] = o
        s.export = run
        return s
    }
    private func loadGame() async throws {
        fixture.runner.overrides["catalog"] = ["keys": ["ready": true], "games": [LauncherGalleryTests.game()]]
        model.refresh()
        try await waitForUI { !model.loading && model.games.contains { $0.id == "fixture" } }
    }

    // 8cb6359699 / 8e7f50ad42：装好后「信任开发者」那一步写到要点的证书名、在哪种设备上点；不知道证书名才写通用的
    func testTrustStepNamesTheCertificateAndDevice() async throws {
        let ipad = TaskDevice(id: "D1", name: "My iPad", kind: "iPad")
        var s = JobSession(kind: .install, gameID: nil, name: "S2Arm", phase: .finished(.completed))
        s.next = [.key("install.done.trustNamed", "Apple Development: Demo Team", "iPad")]
        let named = try await screen(detail(task(s, .completed, device: ipad)))
        XCTAssertTrue(has(named, "on your iPad"), "写出设备种类：\(named.text)")
        XCTAssertTrue(has(named, "Apple Development: Demo Team"), "写出要点的证书名：\(named.text)")
        s.next = [.key("install.done.trust", "")]
        let plain = try await screen(detail(task(s, .completed, device: ipad)))
        XCTAssertTrue(has(plain, "Trust the developer"), plain.text)
        XCTAssertFalse(has(plain, "on your iPad"), "不知道证书名：通用的那句")
    }

    // 8ac5f62d56（#1770）：出包当前步写「上次前进 N 秒前」——计数停着、这个数一直涨就是卡住了；作业没报前进时刻的不写
    func testRunningJobShowsSinceLastAdvance() async throws {
        var s = JobSession(kind: .export, gameID: "fixture", name: "Demo")
        s.progress.ingest(EngineEvent(ev: "progress", t: 0, code: nil, severity: .info,
                                      fields: ["stage": "shaders", "stageIndex": 3, "done": 5, "total": 10, "advancedAt": Date().timeIntervalSince1970 - 40]))
        let shown = try await screen(detail(task(s, .running)))
        XCTAssertTrue(has(shown, "last moved"), shown.text)
        let old = try await screen(detail(task(JobSession(kind: .export, gameID: "fixture", name: "Demo"), .running)))
        XCTAssertFalse(has(old, "last moved"), "没有前进时刻（旧作业层）不写")
    }

    // f7e0b6fd74：出好 iPhone 版后结果里「显示 IPA」与「打开游戏文件夹」两个都在（IPA 整个库共用一份，游戏文件夹可能在另选位置）；没有 IPA 路径不给
    func testExportResultRevealsIpaAndGameFolder() async throws {
        try await loadGame()
        let ios = try await screen(detail(task(exported(.ios) { $0.ipa = "/tmp/lib/S2Arm.ipa" }, .completed)))
        XCTAssertTrue(ios.ids.contains("tasks.revealIpa"), ios.ids.sorted().joined(separator: ","))
        XCTAssertTrue(ios.ids.contains("tasks.openGameFolder"), ios.ids.sorted().joined(separator: ","))
        let noIpa = try await screen(detail(task(exported(.ios) { $0.ipa = "" }, .completed)))
        XCTAssertFalse(noIpa.ids.contains("tasks.revealIpa"), "没有 IPA 路径不给一个打开空窗口的按钮")
    }

    // abd8474860：安卓出好后写出两个文件名；推到手机了只说打开 S2Arm 会自动导入，没推才列三步装法；打开的是两个文件所在的文件夹，不是游戏文件夹
    func testAndroidResultNamesFilesAndSaysWhatToDoNext() async throws {
        try await loadGame()
        let pushed = try await screen(detail(task(exported(.android) { $0.s2arm = "/d/out/demo.s2arm"; $0.img = "/d/out/demo.img"; $0.installedSerial = "SER1" }, .completed)))
        XCTAssertTrue(has(pushed, "Two files") && has(pushed, "demo.s2arm") && has(pushed, "demo.img"), pushed.text)
        XCTAssertTrue(has(pushed, "imports the files automatically"), "推到了：说打开 S2Arm 自动导入：\(pushed.text)")
        XCTAssertFalse(pushed.ids.contains("result.android.download"), "推到了不再列三步装法")
        XCTAssertTrue(pushed.ids.contains("tasks.android.reveal"), pushed.ids.sorted().joined(separator: ","))
        XCTAssertFalse(pushed.ids.contains("tasks.openGameFolder"), "安卓的两个文件不在游戏文件夹里")
        let kept = try await screen(detail(task(exported(.android) { $0.s2arm = "/d/out/demo.s2arm"; $0.img = "/d/out/demo.img" }, .completed)))
        XCTAssertFalse(has(kept, "imports the files automatically"), "没推：不说已经在导入")
        XCTAssertTrue(has(kept, "How to install"), "没推：列怎么装到手机：\(kept.text)")
    }

    func testExportReadFailureOnlyRetriesOnePhone() async throws {
        let failed = try XCTUnwrap(PhoneOverview(result: ["phones": [
            ["device": "A", "online": "usb", "kind": "iPad", "liveContainerProbeIssue": "locked",
             "liveContainerProbeError": "DeviceLocked [REDACTED]"],
            ["device": "B", "online": "usb", "name": "Other", "installed": true]
        ]]))
        model.exportPhones = failed.phones
        let sheet = ExportSheetView(model: model, request: .init(gameID: "fixture"), refreshOnAppear: false, sign: "appleId", picked: ["B"])
        let row = try XCTUnwrap(sheet.rows.first)
        XCTAssertEqual(row.probeDiagnostic, "DeviceLocked [REDACTED]")
        XCTAssertEqual(row.probeIssue, .locked)
        XCTAssertEqual(sheet.chosen.map(\.device), ["B"])
        let shown = try await screen(AnyView(ExportReadFailure(model: model, row: row)), size: CGSize(width: 614, height: 110))
        XCTAssertTrue(shown.ids.contains("exportsheet.retry.A") && shown.ids.contains("exportsheet.copy.A"), shown.text)
        XCTAssertTrue(has(shown, "This iPad is locked"), shown.text)
        XCTAssertFalse(has(shown, "DeviceLocked"), shown.text)
        fixture.runner.overrides["phoneOverview"] = ["phones": [
            ["device": "A", "online": "usb", "installed": true],
            ["device": "B", "name": "Changed"], ["device": "C"]
        ]]
        await model.retryExportPhone("A")
        XCTAssertEqual(fixture.runner.requests.last?["probeDevice"] as? String, "A")
        XCTAssertEqual(model.exportPhones?.map(\.device), ["A", "B"])
        XCTAssertEqual(model.exportPhones?.last, failed.phones.last)
        XCTAssertTrue(sheet.rows[0].selectable)
        XCTAssertEqual(sheet.chosen.map(\.device), ["B"])
    }

    // a8024e2054：单独出好的 iPhone 版，结果里写下一步「点导出」；导出确认页要接着装的不写这句（接着做的那一单在任务里自己一件）
    func testIphoneBuildResultSaysWhatHappensNext() async throws {
        var built = exported(.ios) { $0.ipa = "/tmp/lib/S2Arm.ipa" }
        built.ended = built.started.addingTimeInterval(728)
        let alone = try await screen(detail(task(built, .completed)))
        let total = try XCTUnwrap(alone.text.range(of: "totaltime"), alone.text)
        let ready = try XCTUnwrap(alone.text.range(of: "ready"), alone.text)
        XCTAssertLessThan(total.lowerBound, ready.lowerBound, alone.text)
        XCTAssertTrue(has(alone, "Next: click Export"), alone.text)
        model.exportAfterPack["fixture"] = ExportPlan(sign: "appleId", devices: [.init(key: "U1", kind: "iPhone", name: "My iPhone")])
        let follow = try await screen(detail(task(built, .completed)))
        XCTAssertFalse(has(follow, "Next: click Export"), "接着装的：不叫玩家再点导出")
    }

    // ca28d9e214（#1966）：多台导出里没成的那一台停在「装着不止一个 S2Arm、还没选」——就在它的结果里列候选，选好接着推；不给必然再失败的重试。
    //   不是最近那一单（手机作业页管不到）也要有；候选是别的设备的不列
    func testFailedDeviceInMultiExportOffersWhichS2ArmToUse() async throws {
        let ipad = TaskDevice(id: "D2", name: "My iPad", kind: "iPad")
        var s = JobSession(kind: .install, gameID: "fixture", name: "Demo", phase: .finished(.failed))
        s.device = ipad; s.failureCode = PhoneOverview.choiceRequiredCode; s.message = "More than one S2Arm"
        model.phoneSession = nil; model.lastPhoneSession = nil
        let mine = PhoneOverview.Candidate(bundleId: "io.s2arm.shell", team: "TEAMOWN", byThisLauncher: true, identityTeam: nil)
        let alt = PhoneOverview.Candidate(bundleId: "com.example.alt.s2arm", team: "TEAMALT", byThisLauncher: false, identityTeam: nil)
        model.pushChoice = .init(device: "D2", candidates: [mine, alt], retry: {})
        let shown = try await screen(detail(task(s, .failed, device: ipad)))
        XCTAssertTrue(shown.ids.contains("phone.chooseApp.io.s2arm.shell") && shown.ids.contains("phone.chooseApp.com.example.alt.s2arm"), shown.ids.sorted().joined(separator: ","))
        XCTAssertFalse(shown.ids.contains("tasks.retry"), "没选之前重试必然再失败")
        model.pushChoice = .init(device: "D9", candidates: [mine], retry: {})
        let other = try await screen(detail(task(s, .failed, device: ipad)))
        XCTAssertFalse(other.ids.contains("phone.chooseApp.io.s2arm.shell"), "候选是别的设备的：这台不列")
    }

    // dd218810f9 / b239c2c9b3：上一批停下来、只剩取消的（或磁盘满暂停着只剩失败的）——任务里照样有这一款，点开有「继续」；正在出的批次里取消的不算排着
    func testStoppedBatchWithOnlyCancelledOrFailedStillOffersToContinue() async throws {
        func item(_ id: String, _ state: String) -> [String: Any] { ["gameId": id, "name": "Game " + id, "platforms": ["iphone"], "results": ["iphone": ["state": state]]] }
        func batchRows() -> [String] { model.tasks.filter { $0.place == .batch }.compactMap(\.gameID) }
        model.batchRunning = false; model.batchWaiting = false
        model.batchState = ["batch": ["items": [item("A", "completed"), item("B", "cancelled")]]]
        XCTAssertEqual(batchRows(), ["B"], "只剩取消的：照样列出来")
        let row = try XCTUnwrap(model.tasks.first { $0.place == .batch })
        let shown = try await screen(detail(row))
        XCTAssertTrue(shown.ids.contains("tasks.batch.resume"), "有地方点继续：\(shown.ids.sorted())")
        model.batchState = ["batch": ["paused": "disk_full", "items": [item("A", "completed"), item("C", "failed")]]]
        XCTAssertEqual(batchRows(), ["C"], "磁盘满暂停着、只剩失败的：列出来等重试")
        model.batchState = ["batch": ["items": [item("A", "completed"), item("C", "failed")]]]
        XCTAssertEqual(batchRows(), [], "没暂停时失败的是结局，不算没出完")
        model.batchRunning = true
        model.batchState = ["batch": ["items": [item("B", "cancelled"), item("D", "pending")]]]
        XCTAssertEqual(batchRows(), ["D"], "正在出：取消的不当成排着")
    }

    // 6078f2bb75（#3553 合入）Apple TV 结果页：装好说怎么玩、传了多少、免费签名 7 天要重装；没装成说已传的保留，包过期给「重新出包」不给必败的重试
    func testAppleTVResultSaysHowToPlayAndWhatWasKept() async throws {
        try await loadGame()
        model.appleTVRun = AppleTVRun(gameID: "fixture", install: true, export: false, device: "TV1", deviceName: "Living Room", folder: nil, packBytes: 1_500_000_000, free: true)
        let tv = TaskDevice(id: "TV1", name: "Living Room", kind: "Apple TV")
        let done = try await screen(detail(task(JobSession(kind: .installTV, gameID: "fixture", name: "Demo", phase: .finished(.completed)), .completed, device: tv)))
        XCTAssertTrue(has(done, "Open S2Arm on the Apple TV to play"), "装好说在电视上怎么打开：\(done.text)")
        XCTAssertTrue(has(done, "Sent to the TV") && has(done, "1.5 GB"), "传到电视多少：\(done.text)")
        XCTAssertTrue(has(done, "install again after 7 days"), "免费 Apple ID 的 7 天提醒：\(done.text)")

        var s = JobSession(kind: .installTV, gameID: "fixture", name: "Demo", phase: .finished(.failed))
        s.failureCode = "tv_unreachable"; s.message = "The TV went to sleep"
        let failed = try await screen(detail(task(s, .failed, device: tv)))
        XCTAssertTrue(has(failed, "What was already sent stays there"), "没装成：已传的不重传、App 和存档保留：\(failed.text)")
        XCTAssertTrue(failed.ids.contains("tasks.retry") && !failed.ids.contains("tasks.repack"), failed.ids.sorted().joined(separator: ","))

        s.failureCode = "device_not_connected"; s.message = "Can’t reach “Living Room”"; s.suggestion = "Make sure the Apple TV is on and on the same network as this Mac"
        let away = try await screen(detail(task(s, .failed, device: tv)))
        XCTAssertTrue(has(away, "Living Room"), "电视连不上：照作业层原句说哪台：\(away.text)")
        XCTAssertTrue(has(away, "Make sure the Apple TV is on"), "电视连不上：照作业层原句说怎么办：\(away.text.suffix(240))")
        XCTAssertFalse(has(away, "Plug in the cable"), "电视不给手机那句「插上数据线并解锁」：\(away.text)")

        s.failureCode = "container_stale"; s.message = "The package is out of date"; s.suggestion = ""
        let stale = try await screen(detail(task(s, .failed, device: tv)))
        XCTAssertTrue(stale.ids.contains("tasks.repack") && !stale.ids.contains("tasks.retry"), "包过期：先重新出包，不给必败的重试：\(stale.ids.sorted().joined(separator: ","))")
        XCTAssertFalse(has(stale, "What was already sent stays there"), "包过期不说「已传的保留」")
    }

    // 7b611a162d（本地玩家 #623）：存档页写明这些存档是哪位玩家的；51709c6d6d：备份 / 恢复在等库锁时写作业层原句「在等「…」结束…」
    func testSavesPageSaysWhosePlayerAndWhatItWaitsFor() async throws {
        try await loadGame()
        let desk = model.saveDesk("fixture")
        let page = AnyView(SavesTab(model: model, desk: desk, openSettings: {}))
        let size = CGSize(width: 1280, height: 900)
        let idle = try await screen(page, size: size)
        XCTAssertTrue(has(idle, "Player 1"), "写出当前玩家：\(idle.text)")
        XCTAssertTrue(has(idle, "1 backup,") && !idle.text.contains("{"), "只有一份备份的那行把时间填上，不留占位符：\(idle.text)")
        model.lockWaitNote = "Waiting for Export Demo to finish"
        let elsewhere = try await screen(page, size: size)
        XCTAssertFalse(has(elsewhere, "Waiting for Export Demo"), "没有存档作业在跑：不写别处在等锁的话")
        let now = Date().timeIntervalSince1970
        fixture.runner.overrides["saveList"] = ["current": ["bytes": 20_480, "at": now - 600], "folder": "/tmp", "version": 1, "backups": [] as [Any]]
        await desk.load()
        // 作业层等锁时发的就是这条进度（phase=waiting_lock，原句在 message）：走真接线（saveJob → lockWaitSink → lockWaitNote）
        fixture.runner.overrides["saveBackup"] = ["stayAt": 0.0, "event": ["phase": "waiting_lock", "message": "Waiting for Export Demo to finish"]]
        model.lockWaitNote = nil
        desk.backUp(SaveDesk.mac)
        try await waitForUI { desk.backing[SaveDesk.mac]?.live == true && model.lockWaitNote != nil }
        let waiting = try await screen(page, size: size)
        XCTAssertTrue(has(waiting, "Waiting for Export Demo"), "备份在等库锁：写在等谁：\(waiting.text)")
        desk.stop()
    }

}
