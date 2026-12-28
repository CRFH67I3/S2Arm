import XCTest
import NXCore
@testable import NX2AppleUI
@testable import NXLauncher
import S2ArmAppleAdapter

/// N17 登录（倒数、验证码不对留在原页、冷却、过期后接着做）、N21 更新所选按装置分开、N12 缺元件只停用受影响的平台
@MainActor final class LoginAndConsoleFlowTests: XCTestCase {
    private func fixture() throws -> SettingsFixture {
        let f = try SettingsFixture()
        addTeardownBlock { @MainActor in f.remove() }
        return f
    }

    private func waitUntil(_ ready: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !ready() { try await Task.sleep(for: .milliseconds(20)) }
        guard ready() else { XCTFail("10 秒内没有等到", file: file, line: line); throw CancellationError() }
    }

    func testWrongCodeStaysOnTheCodePage() throws {
        let m = try fixture().model
        m.appleLoginPhase = .signingIn
        m.appleLoginAsked(AppleLoginPrompt(taskId: "t1", canSms: true))
        XCTAssertEqual(m.appleLoginPhase, .needCode(AppleLoginPrompt(taskId: "t1", canSms: true)))
        XCTAssertNotNil(m.appleLoginResendAt, "码刚送出：重新发送先倒数")
        XCTAssertNil(m.submitAppleLoginCode("123456"))
        m.appleLoginFailed(account: "a@example.com", code: "two_factor_wrong", message: "x", suggestion: "")
        XCTAssertNotNil(m.appleLoginPrompt, "不跳回密码页")
        XCTAssertNil(m.appleLoginResendAt, "可以马上重新发送")
        m.appleLoginPhase = .signingIn
        m.appleLoginFailed(account: "a@example.com", code: "apple_id_wrong", message: "x", suggestion: "")
        XCTAssertNil(m.appleLoginPrompt, "别的失败回密码页")
    }

    func testAskingForSmsAfterAWrongCodeSendsItWithoutStopping() throws {
        let f = try fixture(), m = f.model
        m.appleLoginPhase = .signingIn; m.appleLoginWantsSms = true
        m.appleLoginAsked(AppleLoginPrompt(taskId: "t2", canSms: true))
        XCTAssertEqual(m.appleLoginPhase, .signingIn, "直接改发短信，等作业再要一次码")
        XCTAssertEqual(try String(contentsOf: f.root.appendingPathComponent("login/t2.code"), encoding: .utf8), "sms")
        m.appleLoginAsked(AppleLoginPrompt(taskId: "t2", canSms: false, sms: true))
        XCTAssertEqual(m.appleLoginPhase, .needCode(AppleLoginPrompt(taskId: "t2", canSms: false, sms: true)))
    }

    func testRefusalKeepsCountingAcrossReopening() throws {
        let m = try fixture().model
        m.openAppleLogin(host: "main")
        m.appleLoginFailed(account: "A@Example.com", code: "apple_login_refused", message: "x", suggestion: "")
        let until = try XCTUnwrap(m.appleLoginRefused).until
        XCTAssertEqual(until.timeIntervalSinceNow, 600, accuracy: 2)
        m.closeAppleLogin(); m.openAppleLogin(host: "main")
        XCTAssertEqual(m.appleLoginRefused?.account, "a@example.com")
        XCTAssertEqual(m.appleLoginRefused?.until, until, "关掉再开接着倒数，不重来")
    }

    func testCoolingDownNeitherSignsInNorRetriesByItself() async throws {
        let f = try fixture(), m = f.model
        f.runner.overrides["appleLogin"] = ["account": NSNull(), "enabled": true, "wait": 42]
        m.openAppleLogin(host: "main")
        m.startAppleLogin(account: "a@example.com", password: "test-only")
        try await waitUntil { m.appleLoginCool != nil }
        XCTAssertEqual(try XCTUnwrap(m.appleLoginCool).timeIntervalSinceNow, 42, accuracy: 3)
        XCTAssertEqual(m.appleLoginPhase, .idle, "没登录成功")
        let sent = f.runner.received
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(f.runner.received, sent, "不会自己再送一次")
    }

    func testExpiredSessionContinuesWhatWasStopped() async throws {
        let f = try fixture(), m = f.model
        f.runner.overrides["appleLogin"] = ["account": "a@example.com", "team": "T", "teamName": "示例团队", "enabled": true]
        var ran: [String] = []
        m.openAppleLogin(host: "main", reason: "expired") { ran.append("first") }
        m.openAppleLogin(host: "main", reason: "expired") { ran.append("second") }   // 第二台也停在过期：一起接着做，不重开面板
        m.startAppleLogin(account: "a@example.com", password: "test-only")
        try await waitUntil { !ran.isEmpty }
        XCTAssertEqual(ran, ["first", "second"])
        XCTAssertNil(m.appleLoginHost, "面板自己关掉")
        m.openAppleLogin(host: "main") { ran.append("cancelled") }
        m.closeAppleLogin()
        m.openAppleLogin(host: "main")
        XCTAssertTrue(m.appleLoginThen.isEmpty, "取消了就不接着做")
    }

    private func phones(_ m: S2ArmLauncherModel) {
        func phone(_ id: String, _ name: String) -> PhoneOverview.Phone { .init(device: id, name: name, installed: true, shellCurrent: true, bundleId: "a", signedAt: nil, free: true, expiresAtEstimate: nil, online: .some("usb"), lastSeen: nil, signMode: .appleId, games: [], installedBy: .launcher) }
        m.phoneOverview = PhoneOverview(phones: [phone("D1", "示例 iPhone"), phone("D2", "备用 iPhone")])
    }

    func testUpdateProgressBelongsToOnePhone() async throws {
        let f = try fixture(), m = f.model
        f.runner.catalogGameCount = 3; m.refresh()
        try await waitUntil { m.games.count == 3 }
        phones(m); m.consoleDevice = "D1"
        let ids = m.games.map { $0.id.uppercased() }
        var push = JobSession(kind: .pushSelected, gameID: nil, name: "S2Arm"); push.device = TaskDevice(id: "D1", name: "示例 iPhone", kind: "iPhone")
        push.pushes = [PushItem(id: ids[0], name: "一", state: .failed, code: "device_locked"), PushItem(id: ids[1], name: "二", state: .running), PushItem(id: ids[2], name: "三")]
        m.phoneSession = push
        XCTAssertTrue(m.consoleUpdating)
        var rows = m.consolePushes()
        XCTAssertEqual(rows[ids[0]]?.state, .failed); XCTAssertEqual(rows[ids[1]]?.state, .running); XCTAssertEqual(rows[ids[2]]?.state, .queued)

        m.consoleDevice = "D2"
        XCTAssertFalse(m.consoleUpdating, "别台不显示这台的进度")
        XCTAssertTrue(m.consolePushes().isEmpty)
        m.updateSelected(ids: [ids[1]], device: "D2")
        XCTAssertEqual(m.phoneQueue.count, 1, "别台按更新就排队")
        XCTAssertEqual(m.consoleNextDevice, "备用 iPhone")
        XCTAssertEqual(m.consolePushes()[ids[1]]?.state, .queued)

        m.consoleDevice = "D1"
        m.updateSelected(ids: [ids[2]], device: "D1")
        XCTAssertEqual(m.phoneQueue.count, 1, "已经排着的不排第二次")
        m.updateSelected(ids: [ids[0]], device: "D1")
        XCTAssertEqual(m.phoneQueue.count, 2, "没传成的那一款可以单独重试，只传它")
        XCTAssertEqual(m.phoneQueue.last?.pushes.map(\.id), [ids[0]])
        rows = m.consolePushes()
        XCTAssertEqual(rows[ids[0]]?.state, .queued, "重试排着时不再写失败")
    }

    func testMissingComponentsOnlyStopWhatNeedsThem() async throws {
        let f = try fixture(), m = f.model
        for p in [ExportPlatform.ios, .mac] where !m.exportTargets.contains(p) { m.toggleExport(p) }
        for p in m.exportTargets where ![.ios, .mac].contains(p) { m.toggleExport(p) }
        XCTAssertEqual(m.readyTargets, [.ios, .mac], "没读到不挡")
        func read(_ id: String, _ action: String?) async throws {
            var row: [String: Any] = ["id": id, "name": id, "ok": false, "group": "apple", "requiredFor": ["ipa"]]
            row["action"] = action
            f.runner.preflightChecks = [row]; m.checkEnvironment()
            try await waitUntil { !m.checking && m.checks.first?.id == id && m.checks.first?.action == action }
        }
        try await read("ios_platform", nil)
        XCTAssertEqual(m.readyTargets, [.ios, .mac], "读不出能不能装：不挡")
        try await read("ios_platform", "downloadIosPlatform")
        XCTAssertEqual(m.readyTargets, [.mac]); XCTAssertNil(m.missingMetal)
        XCTAssertEqual(m.exportTargets, [.ios, .mac], "勾选留着，下载好就回来")
        try await read("metal", "downloadMetal")
        XCTAssertNotNil(m.missingMetal); XCTAssertEqual(m.readyTargets, [.ios, .mac])
    }
}
