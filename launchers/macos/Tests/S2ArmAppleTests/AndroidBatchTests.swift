// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import XCTest
import TestPixels
@testable import NX2AppleUI
@testable import S2ArmAppleAdapter

/// 批量出包加「安卓（Beta）」（0.7.0 开放安卓，同 Windows BatchPage）：期望手写——
///   出包页上次勾了安卓 → 刚加入的每款先勾安卓；选了手机 → 那一款的批次条目带 androidSerial，出好的包只传不重出。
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
        XCTAssertEqual(model.batchDraft.map(\.picked), [[.android], [.android]], "出包页勾了安卓：刚加入的跟着勾")
        // 批量清单里缺文件的原因（作业层原词「本体」）、认不出的来源原因：英 / 法 / 西界面不混中文
        for lang in ["en", "fr", "es"] {
            for text in [S2ArmLauncherModel.requirementsText(GameSummary(catalog: ["id": "0100AAAA00000000", "name": "Alpha", "missing": ["本体"]])!),
                         "请选择 NSP、XCI 文件、解包好的游戏文件夹或包含它们的文件夹。"] {
                XCTAssertNil(BackendText.translate(text, language: lang).range(of: #"\p{Han}"#, options: .regularExpression), "\(lang)：\(BackendText.translate(text, language: lang))")
            }
        }
        XCTAssertEqual(BackendText.launcherText("batch.android.serial", language: "zh-Hans").hasPrefix("选了手机，这批每一款的安卓包出好后都会推到这台手机"), true)
    }

    /// 按开始：没出过的交给批次，出好的直接排去装，要等出包的跟在后面；没选设备只出包。
    ///   选手机：缺省挑连着的，选了就用选的（没连着也行），选「不安装」就不装
    func testStartSplitsPackingAndInstalling() async throws {
        let ids = ["0100AAAA00000000", "0100BBBB00000000", "0100CCCC00000000"]
        let runner = AndroidShotRunner()
        runner.games = [AndroidEntryShotTests.game(ids[0], "Alpha"),
                        AndroidEntryShotTests.game(ids[1], "Beta").merging(["iphoneReady": true, "androidReady": true]) { $1 },
                        AndroidEntryShotTests.game(ids[2], "Gamma")]
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "batch-phone"), runner: runner))
        model.refresh()
        for _ in 0..<300 where model.games.count != 3 { try? await Task.sleep(for: .milliseconds(10)) }
        func phone(_ id: String, _ online: String?) -> PhoneOverview.Phone {
            .init(device: id, name: "Probe " + id, installed: true, shellCurrent: true, bundleId: "com.s2arm.app", signedAt: nil, free: false,
                  expiresAtEstimate: nil, online: .some(online), lastSeen: nil, signMode: .appleId, games: [])
        }
        model.openBatch()
        for _ in 0..<300 where model.batchReading || model.androidPhones.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.batchDraft.map(\.id), ids, "整个游戏库都列出来")
        XCTAssertTrue(model.batchDraft.allSatisfy(\.picked.isEmpty), "从首页进来：没有可更新的就都不勾")
        model.exportPhones = [phone("AWAY", nil), phone("USB", "usb")]
        XCTAssertEqual(model.batchPhoneTarget?.key, "USB", "没选过：用连着的那台")
        model.batchPhoneChoice = "AWAY"
        XCTAssertEqual(model.batchPhoneTarget?.key, "AWAY", "没连着的也能选，不换成别的")
        model.batchPhoneChoice = ""
        XCTAssertNil(model.batchPhoneTarget, "不安装，只出包")

        model.batchPhoneChoice = "USB"
        model.phoneSession = JobSession(kind: .install, gameID: "OTHER", name: "Other")   // 手机槽占着：只排队，看得到排了什么
        let cells = model.batchCells()
        for (i, p) in [(0, ExportPlatform.ios), (1, .ios), (1, .android), (2, .mac)] { model.batchDraft[i].set(p, true, cells[ids[i]] ?? [:]) }
        model.startBatch()
        for _ in 0..<300 where model.batchShown { try? await Task.sleep(for: .milliseconds(10)) }
        let items = runner.appended.first?["items"] as? [[String: Any]] ?? []
        XCTAssertEqual(items.compactMap { $0["gameId"] as? String }, ids)
        XCTAssertEqual(items.map { $0["platforms"] as? [String] ?? [] }, [["iphone"], ["android"], ["mac"]], "出好的 iPhone 包不重出")
        XCTAssertEqual(items[1]["androidPackage"] as? String, "keep", "出好的 Android 包只传过去")
        XCTAssertEqual(items[1]["androidSerial"] as? String, "R5CT00PROBE")
        XCTAssertNil(items[0]["androidSerial"])
        XCTAssertEqual(model.exportAfterPack[ids[0]]?.devices.map(\.key), ["USB"], "等出包完成再装")
        XCTAssertEqual(model.installAfterQueue, [ids[1]], "出好的先去排")
        let waiting = model.tasks.filter { $0.kind == .install }
        XCTAssertEqual(Set(waiting.compactMap(\.gameID)), ["OTHER", ids[0], ids[1]], "两件安装都在设备页")
        // 出包没成：只取消等它的那一件
        var run = ExportRun(platforms: [.ios]); run.outcomes[.ios] = .init(state: .failed)
        model.dropFollowing(ids[0], after: run); model.dropFollowing(ids[1], after: ExportRun(platforms: [.android]))
        XCTAssertNil(model.exportAfterPack[ids[0]]); XCTAssertEqual(model.installAfterQueue, [ids[1]])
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
        try shot(AnyView(ExportSheetView(model: model, request: ExportSheetRequest(gameID: "0100AAAA00000000", preselect: nil), refreshOnAppear: false,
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
        let rep = try XCTUnwrap(TestPixels.render(host))
        if let dir = ProcessInfo.processInfo.environment["S2A_ANDROID_SHOT"] {
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    /// Mac 欢迎页第 1 步打不打勾（只管显示，不挡后面的步骤）：Apple 分页要 Xcode / Metal，Android 分页不用；别的「准备」项真缺两边都不打勾。
    /// 负对照：macDone 不看分页 → 第二例红
    func testWelcomeNotGatedByAppleBuildTools() async throws {
        func done(_ m: S2ArmLauncherModel, android: Bool) -> Bool { WelcomeView.macDone(m.checks, android: android) }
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
        XCTAssertFalse(done(only, android: false), "Apple 分页：还差 Xcode / Metal")
        XCTAssertTrue(done(only, android: true), "Android 分页：不用 Xcode / Metal")
        let more = await model(AndroidEntryShotTests.appleToolsMissing + [["id": "engine", "name": "S2Arm 内置引擎", "ok": false, "requiredFor": ["prepare", "launch"]]])
        XCTAssertFalse(done(more, android: true), "别的准备项真缺：Android 分页也不算好")
        let none = await model([])
        XCTAssertFalse(done(none, android: false), "还没查到任何项：不算准备好")
        XCTAssertEqual(BackendText.launcherText("welcome.tool.appleBuildOnly", language: "zh-Hans").hasPrefix("出 iPhone / iPad / Mac 包时需要"), true)
    }

    /// 总控台有 iPhone 或安卓手机任一就出（只有安卓手机的玩家也看得到自己的手机）：启动时就问 adb；没有 iPhone 时整页给安卓；
    ///   问 adb 时带 games: true；这台安卓手机上装了哪些游戏，旧作业层没回 games → nil（界面写「暂时看不到」），回了照读名字 / 出包版本 / 一致与否。
    ///   负对照：启动不问 adb → 等不到手机；consoleShown 退回只看 phoneOverview → 没回总览时不出；androidInstalled 不读 games → 回了也是 nil；
    ///   请求不带 games → 「带 games: true」红
    func testConsoleAndroidOnly() async throws {
        let runner = AndroidShotRunner()
        runner.games = [AndroidEntryShotTests.game("0100AAAA00000000", "Alpha Probe Game"), AndroidEntryShotTests.game("0100BBBB00000000", "Beta Probe Game")]
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-console"), runner: runner))
        model.adbPresent = { true }   // 本机已有 adb：启动时顺带问
        model.refresh()
        for _ in 0..<300 where model.games.count != 2 || model.androidPhones.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.androidPhones.first?["serial"] as? String, "R5CT00PROBE", "启动时就问过 adb（没点进出包页）")
        XCTAssertNil(model.phoneOverview, "夹具：phoneOverview 没回（结果里没有 phones）")
        XCTAssertTrue(model.consoleShown, "只有安卓手机：总控台照出")
        XCTAssertTrue(model.consoleShowsAndroid, "没有 iPhone：整页给安卓")
        XCTAssertEqual(model.consoleAndroidPhone?["serial"] as? String, "R5CT00PROBE")
        XCTAssertEqual(runner.androidRequests.first?["games"] as? Bool, true, "总控台（启动时）问 adb 带 games: true（要每台装了哪些游戏）")
        XCTAssertNil(S2ArmLauncherModel.androidInstalled(model.consoleAndroidPhone), "旧作业层没回 games：不知道，不编")
        model.selectedID = S2ArmLauncherModel.consoleID; model.consoleAndroidSelection = ["0100AAAA00000000"]
        try shot(AnyView(S2ArmAppleRootView(model: model, brand: "S2Arm")), "mac_console_android_only", width: 1280, height: 1000)
        model.phoneOverview = PhoneOverview(phones: [])
        XCTAssertTrue(model.consoleShown && model.consoleShowsAndroid, "总览回了空表（从没连过 iPhone）：同样整页给安卓")
        // 新作业层（androidDevices 带 games: true）的样子：每台 appInstalled / appVersion / games[{gameId, name, packedBy, matchesLibrary}]
        model.androidPhones = [["serial": "R5CT00PROBE", "state": "device", "model": "Pixel Probe", "appInstalled": true, "appVersion": "0.7.2",
                                "games": [["gameId": "0100bbbb00000000", "name": "Beta Probe Game", "packedBy": ["packed_by_version": "v0.7.2", "packed_by_build": "abc1234"], "matchesLibrary": true],
                                          ["gameId": "0100AAAA00000000", "name": "Alpha Probe Game", "packedBy": ["packed_by_version": "v0.7.1", "packed_by_build": "def5678"], "matchesLibrary": false]]]]
        XCTAssertEqual(S2ArmLauncherModel.androidInstalled(model.consoleAndroidPhone), [
            .init(gameId: "0100BBBB00000000", name: "Beta Probe Game", packedBy: "v0.7.2", matchesLibrary: true),
            .init(gameId: "0100AAAA00000000", name: "Alpha Probe Game", packedBy: "v0.7.1", matchesLibrary: false)], "作业层回了：照读（游戏号大写、名字、出包版本、一致与否）")
        try shot(AnyView(S2ArmAppleRootView(model: model, brand: "S2Arm")), "mac_console_android_only_installed", width: 1280, height: 1000)
        model.androidEnabled = false; model.phoneOverview = nil
        XCTAssertFalse(model.consoleShown, "安卓出包关着、也没有 iPhone 总览：不出")
    }

    /// 总控台给 iPhone 还是安卓：没切过时只连着安卓才给安卓（记住但没连的 iPhone 不算），页顶切过就照切的；两边勾选各管各的；
    ///   推给页顶写着的那台，在出包页选过「不装」也不影响。负对照：consoleShowsAndroid 只看有没有 iPhone → 「只连安卓」红
    func testConsoleFollowsConnectedPhoneAndSwitches() {
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-switch"), runner: AndroidShotRunner()))
        func overview(_ online: String??) -> PhoneOverview {
            PhoneOverview(phones: [.init(device: "U1", name: "Probe iPhone", installed: true, shellCurrent: true, bundleId: "com.s2arm.app", signedAt: nil, free: false,
                                         expiresAtEstimate: nil, online: online, lastSeen: nil, signMode: .appleId, games: [])])
        }
        let pixel: [String: Any] = ["serial": "A1", "state": "device", "model": "Pixel Probe"], locked: [String: Any] = ["serial": "A0", "state": "unauthorized", "model": "Locked Probe"]
        model.phoneOverview = overview(.some(nil))
        XCTAssertEqual(model.consoleCurrent, .iphone("U1"), "只有记住的 iPhone、没连安卓：iPhone 总控台")
        model.androidPhones = [locked, pixel]
        XCTAssertEqual(model.consoleCurrent, .android("A1"), "记住的 iPhone 没连、只连着安卓：安卓总控台，先给能用的那台")
        model.phoneOverview = overview(nil)
        XCTAssertEqual(model.consoleCurrent, .iphone("U1"), "还没问过 iPhone 连没连：不抢着换")
        model.phoneOverview = overview(.some("usb"))
        XCTAssertEqual(model.consoleCurrent, .iphone("U1"), "两边都连着：先给 iPhone")

        model.consoleSelection = ["G1"]
        model.switchConsole(to: .android("A1"))
        XCTAssertEqual(model.consoleCurrent, .android("A1"), "页顶切到安卓")
        XCTAssertEqual(model.consoleAndroidSelection, [], "iPhone 那边勾的不带过来")
        model.androidPhoneChoice = ""
        XCTAssertEqual(model.consoleAndroidSerial, "A1", "出包页选过「不装」：总控台照样推给页顶那台")
        model.switchConsole(to: .android("A0"))
        XCTAssertNil(model.consoleAndroidSerial, "还没允许调试：推不了")
        model.switchConsole(to: .iphone("U1"))
        XCTAssertEqual(model.consoleCurrent, .iphone("U1")); XCTAssertEqual(model.consoleSelection, ["G1"])
        model.switchConsole(to: .android("A1")); model.androidPhones = []
        XCTAssertEqual(model.consoleCurrent, .iphone("U1"), "安卓拔掉：回到 iPhone")

        let installed: [S2ArmLauncherModel.AndroidInstalledGame] = [("G1", true), ("G2", false), ("G3", nil)].map { .init(gameId: $0.0, name: "", packedBy: "", matchesLibrary: $0.1) }
        XCTAssertEqual(["g1", "G2", "G3", "G4"].map { S2ArmLauncherModel.androidGameState($0, installed: installed) }, [.same, .changed, .present, .notSent])
        XCTAssertNil(S2ArmLauncherModel.androidGameState("G1", installed: nil), "读不到装了什么：不写状态")
        XCTAssertTrue(S2ArmLauncherModel.androidWireless(["serial": "192.168.1.5:5555"])); XCTAssertFalse(S2ArmLauncherModel.androidWireless(pixel))
    }

    /// 数据线插上哪种手机，总控台就自动换到哪种；拔掉正在看的那种就回去。夹具：作业 androidDevices 回一台可用的 R5CT00PROBE。
    ///   负对照：loadPhoneOverview 不接 settleArrival → 「插上安卓」红
    func testConsoleSwitchesWhenPhoneIsPluggedIn() async throws {
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-cable"), runner: AndroidShotRunner()))
        model.adbPresent = { false }   // 看到了安卓的接口：没有 adb 也问
        let phone = PhoneOverview.Phone(device: "U1", name: "Probe iPhone", installed: true, shellCurrent: true, bundleId: "com.s2arm.app", signedAt: nil, free: false,
                                        expiresAtEstimate: nil, online: .some("usb"), lastSeen: nil, signMode: .appleId, games: [])
        model.phoneOverview = PhoneOverview(phones: [phone])
        model.phoneCable(.android, attached: true, waits: [0])
        XCTAssertNil(model.consoleArrivalTask, "没开着总控台：只记下来，不现查")
        model.selectedID = S2ArmLauncherModel.consoleID
        await model.loadPhoneOverview(probe: true)
        XCTAssertTrue(model.consoleShowsAndroid, "点进总控台那次现查：换到刚插上的安卓")
        XCTAssertNil(model.consoleArrived)
        model.phoneOverview = PhoneOverview(phones: [phone])
        model.switchConsole(to: .iphone("U1"))
        model.phoneCable(.android, attached: true, waits: [0]); await model.consoleArrivalTask?.value
        XCTAssertTrue(model.consoleShowsAndroid, "开着总控台时插上安卓：自动换过去")
        model.phoneOverview = PhoneOverview(phones: [phone])
        model.phoneCable(.android, attached: false, waits: [])
        XCTAssertNil(model.consolePlatform, "拔掉正在看的那种：回到按连着谁判断")
        XCTAssertTrue(PhoneUSBWatch.isAppleMobile("iPhone") && PhoneUSBWatch.isAppleMobile("iPad"))
        XCTAssertFalse(PhoneUSBWatch.isAppleMobile("Magic Keyboard") || PhoneUSBWatch.isAppleMobile(nil))
        XCTAssertTrue(PhoneUSBWatch().start { _, _ in }, "四条系统通知都登记得上")
    }

    /// 作业层缺件原句（library.requirement_errors，catalog 的 missing 原样不动）：出包阻断原因按界面语言翻。
    ///   en / es / fr 不混中文；ja / zh-Hant 不出简中原句。负对照：Localizable.json 里删掉「找不到游戏文件「{0}」…」那条原句 → 五种语言都红（叠加语言缺句回落英文，也就不会只红一种）
    func testMissingReasonsTranslated() {
        let game = GameSummary(catalog: ["id": "0100AAAA00000000", "name": "Alpha", "missing": [
            "缺游戏本体：只放了更新或 DLC，把本体的 NSP / XCI 也放进来",
            "找不到游戏文件「Alpha.nsp」：它所在的磁盘没接上，或文件被挪走了。接上磁盘，或重新添加这款游戏"]])!
        let text = S2ArmLauncherModel.requirementsText(game)
        for lang in ["en", "es", "fr", "ja", "zh-Hant"] {
            let shown = BackendText.translate(text, language: lang)   // 出包页 reason(.game) = loc.backend = 这一步 + LauncherCopy.note
            if ["en", "es", "fr"].contains(lang) {
                XCTAssertNil(shown.range(of: #"\p{Han}"#, options: .regularExpression), "\(lang)：\(shown)")
            } else {
                XCTAssertFalse(shown.contains("缺游戏本体") || shown.contains("找不到游戏文件") || shown.contains("这款还缺文件"), "\(lang)：\(shown)")
            }
            XCTAssertTrue(shown.contains("Alpha.nsp"), "\(lang)：文件名留着：\(shown)")
        }
    }

    /// 窄窗欢迎页长介绍句：设备名（安卓手机 / iPhone / iPad / Android スマホ …）不拆到两行。同字体同字号（Manrope 16，中日文回落系统字体）
    ///   在 200–560 宽逐 4 点排一遍（TextKit），断行点不落在设备名里。负对照：keepTogether 原样返回 → zh-Hans 宽 208 扫到「安卓手机」拆开（扫到第一处即停）
    func testWelcomeLeadKeepsDeviceNames() throws {
        // 界面字体 Manrope 在测试进程里不一定注册了：断行看的是字符类（中日文逐字可断、空格处可断），字宽差别由逐 4 点扫宽覆盖
        let font = NSFont(name: "Manrope-Regular", size: 16) ?? NSFont.systemFont(ofSize: 16)
        for lang in ["zh-Hans", "en", "es", "fr", "ja", "zh-Hant"] {
            let lead = WelcomeView.keepTogether(NS2LauncherController.text("s2arm.welcome.lead", lang == "zh-Hans" ? "zh" : lang)) as NSString
            let terms = WelcomeView.deviceTerms.map(WelcomeView.keepTogether) + ["iPhone", "iPad", "Android"]
            let ranges = terms.flatMap { term -> [NSRange] in
                var out: [NSRange] = [], from = 0
                while from < lead.length {
                    let r = lead.range(of: term, range: NSRange(location: from, length: lead.length - from))
                    if r.location == NSNotFound { break }
                    out.append(r); from = r.location + 1
                }
                return out
            }
            XCTAssertFalse(ranges.isEmpty, "\(lang)：介绍句里一个设备名都没有")
            for width in stride(from: 200.0, through: 560.0, by: 4.0) {
                let storage = NSTextStorage(string: lead as String, attributes: [.font: font])
                let layout = NSLayoutManager(); storage.addLayoutManager(layout)
                let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude)); container.lineFragmentPadding = 0
                layout.addTextContainer(container); layout.ensureLayout(for: container)
                var breaks: [Int] = []
                layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, _, glyphs, _ in
                    let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                    if chars.location > 0 { breaks.append(chars.location) }
                }
                for r in ranges where breaks.contains(where: { $0 > r.location && $0 < NSMaxRange(r) }) {
                    XCTFail("\(lang) 宽 \(Int(width))：「\(lead.substring(with: r))」被拆开"); return
                }
            }
        }
    }

    /// 窄窗（最小宽 800）欢迎页六语出图：长介绍句里的设备名不拆
    func testWelcomeNarrowShots() async throws {
        for lang in ["zh", "en", "es", "fr", "ja", "zh-Hant"] {
            do { let d = UserDefaults.standard; var a = d.volatileDomain(forName: UserDefaults.argumentDomain); a["appLanguage"] = lang; d.setVolatileDomain(a, forName: UserDefaults.argumentDomain) }
            let runner = AndroidShotRunner()
            let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
                privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-welcome-narrow"), runner: runner))
            model.runAlert = { _ in .alertFirstButtonReturn }
            model.refresh()
            for _ in 0..<300 where !model.libraryLoaded { try? await Task.sleep(for: .milliseconds(10)) }
            try shot(AnyView(S2ArmAppleRootView(model: model, brand: "S2Arm")), "mac_welcome_narrow_" + lang, width: 800, height: 760)
        }
        do { let d = UserDefaults.standard; var a = d.volatileDomain(forName: UserDefaults.argumentDomain); a.removeValue(forKey: "appLanguage"); d.setVolatileDomain(a, forName: UserDefaults.argumentDomain) }
    }

    /// 什么时候问 androidDevices、带不带 games：本机没有 adb（不下载就拿不到）→ 启动、点进总控台现查都不问（不触发下载），总控台照旧只看 iPhone；
    ///   出包页 / 批量页刷新手机不带 games，总控台带；不带 games 的刷新保留那台上次读到的已装游戏。
    ///   负对照：启动不判 adb → 「没 adb 启动不问」红；出包页刷新也带 games → 「出包页不带 games」红
    func testAndroidDevicesWhenAndWithGames() async throws {
        let runner = AndroidShotRunner()
        runner.games = [AndroidEntryShotTests.game("0100AAAA00000000", "Alpha Probe Game")]
        let model = S2ArmLauncherModel(client: JobClient(environment: JobEnvironment(
            privateRoot: root, resources: root, library: root.appendingPathComponent("lib").path, libraryId: "android-ask"), runner: runner))
        model.adbPresent = { false }
        model.refresh()
        for _ in 0..<300 where model.games.count != 1 { try? await Task.sleep(for: .milliseconds(10)) }
        await model.loadPhoneOverview(probe: true)   // 点进总控台的现查
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(runner.androidRequests.isEmpty, "没 adb：启动、总控台现查都不问 androidDevices（作业层会去下载 adb）：\(runner.androidRequests)")
        XCTAssertFalse(model.consoleShown && model.consoleShowsAndroid, "没问 adb：总控台不整页给安卓")
        model.refreshConsoleDevices()   // 总控台页顶「刷新」：玩家自己点的，没 adb 也问安卓
        XCTAssertTrue(model.consoleRefreshing)
        for _ in 0..<300 where model.consoleRefreshing { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(runner.androidRequests.count, 1); XCTAssertEqual(runner.androidRequests.last?["games"] as? Bool, true)
        runner.androidRequests = []
        await model.refreshAndroidPhones()   // 出包页 / 批量页进来、点「刷新」
        XCTAssertEqual(runner.androidRequests.count, 1)
        XCTAssertNil(runner.androidRequests.last?["games"], "出包页 / 批量页刷新不带 games")
        model.androidPhones = [["serial": "R5CT00PROBE", "state": "device", "model": "Pixel Probe", "games": [["gameId": "0100AAAA00000000"]]]]
        await model.refreshAndroidPhones()
        XCTAssertEqual(S2ArmLauncherModel.androidInstalled(model.androidPhones.first)?.map(\.gameId), ["0100AAAA00000000"], "不带 games 的刷新：那台上次读到的已装游戏留着")
        await model.refreshAndroidPhones(games: true)
        XCTAssertEqual(runner.androidRequests.last?["games"] as? Bool, true, "总控台刷新带 games")
        XCTAssertNil(S2ArmLauncherModel.androidInstalled(model.androidPhones.first), "带了 games、旧作业层没回：就是不知道")
        // 本机 adb 找法同作业层 find_adb：自己的目录、SDK、PATH；都没有 = 没有
        let home = NSTemporaryDirectory() + "probe-home"
        XCTAssertFalse(S2ArmLauncherModel.localADB(environment: ["PATH": "/usr/bin:/bin"], home: home, exists: { _ in false }))
        XCTAssertTrue(S2ArmLauncherModel.localADB(environment: [:], home: home, exists: { $0 == home + "/.s2arm/android/platform-tools/adb" }))
        XCTAssertTrue(S2ArmLauncherModel.localADB(environment: ["ANDROID_HOME": "/sdk"], home: home, exists: { $0 == "/sdk/platform-tools/adb" }))
        XCTAssertTrue(S2ArmLauncherModel.localADB(environment: ["PATH": "/usr/bin:/opt/homebrew/bin"], home: home, exists: { $0 == "/opt/homebrew/bin/adb" }))
    }
}
