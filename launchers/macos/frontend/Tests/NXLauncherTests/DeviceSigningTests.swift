// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import XCTest
import NXModel
@testable import NX2AppleUI
import S2ArmAppleAdapter

/// N20 签署管理：改的先放着、按套用才存；删除前先备份，备份不成不删。N27 总控台里的 Apple TV
@MainActor final class DeviceSigningTests: XCTestCase {
    static let phone: [String: Any] = [
        "device": "P1", "mode": "appleId", "account": "player@example.com", "team": "ABCDE12345", "teamName": "示例团队",
        "teams": [["id": "FGHIJ67890", "name": "Example Studio", "free": false], ["id": "ABCDE12345", "name": "示例团队", "free": true]],
        "apps": [["bundleId": "io.s2arm.games.abcde12345", "version": "0.8.6", "team": "ABCDE12345", "mine": true, "using": true, "games": 3],
                 ["bundleId": "com.altstore.s2arm", "version": "0.8.7", "team": "TEAMFIXC", "mine": false, "using": false, "games": 1]],
        "cert": "", "certs": [LauncherGalleryTests.cert]]
    static let tv: [String: Any] = ["device": "T1", "mode": "appleId", "team": "FGHIJ67890", "teamName": "Example Studio", "installed": true, "needsPaid": ["FIXTURE"],
                                    "teams": [["id": "FGHIJ67890", "name": "Example Studio", "free": false], ["id": "ABCDE12345", "name": "示例团队", "free": true]]]

    private func fixture() throws -> SettingsFixture {
        let f = try SettingsFixture()
        addTeardownBlock { @MainActor in f.remove() }
        f.runner.overrides["signingInfo"] = Self.phone
        return f
    }
    private func state(_ f: SettingsFixture, kind: String = "iPhone") async throws -> DeviceSigningState {
        let s = DeviceSigningState(model: f.model, target: SigningTarget(device: TaskDevice(id: kind == "Apple TV" ? "T1" : "P1", name: "示例", kind: kind), host: "main"))
        s.load()
        try await waitForUI { !s.loading && s.draft != nil }
        return s
    }
    private func sent(_ f: SettingsFixture, _ op: String) -> [[String: Any]] { f.runner.requests.filter { $0["operation"] as? String == op } }

    func testNothingIsSavedUntilApplied() async throws {
        let f = try fixture(), s = try await state(f)
        XCTAssertFalse(s.changed); XCTAssertEqual(s.app, "io.s2arm.games.abcde12345")
        s.draft?.mode = .external
        XCTAssertTrue(s.changed); XCTAssertFalse(s.moves, "自签不知道团队，不问")
        XCTAssertTrue(sent(f, "signingSet").isEmpty)
        s.apply()
        try await waitForUI { !self.sent(f, "signingSet").isEmpty && !s.saving }
        XCTAssertEqual(sent(f, "signingSet").last?["mode"] as? String, "external")
        XCTAssertTrue(sent(f, "phoneChooseApp").isEmpty, "没换 S2Arm 就不发")
    }

    /// 没有改动、也没有问题：「应用」照样能按，按了就关，什么都不发；登录过期又没改过才停用
    func testApplyStaysAvailableWithoutChanges() async throws {
        let f = try fixture()
        f.model.signingFor = SigningTarget(device: TaskDevice(id: "P1", name: "示例", kind: "iPhone"), host: "main")
        let s = try await state(f)
        XCTAssertFalse(s.changed); XCTAssertTrue(s.canApply)
        s.apply()
        try await waitForUI { f.model.signingFor == nil }
        XCTAssertTrue(sent(f, "signingSet").isEmpty); XCTAssertTrue(sent(f, "phoneChooseApp").isEmpty)
        f.runner.overrides["signingInfo"] = Self.phone.merging(["problem": "apple_session_expired"]) { $1 }
        let expired = try await state(f)
        XCTAssertFalse(expired.canApply)
        expired.draft?.mode = .external; XCTAssertTrue(expired.canApply, "换成用得了的签法就能按")
    }

    func testAnotherTeamAsksFirst() async throws {
        let f = try fixture(), s = try await state(f)
        s.draft?.team = "FGHIJ67890"; s.draft?.teamName = "Example Studio"
        XCTAssertTrue(s.moves); XCTAssertEqual(s.newTeam, "Example Studio")
        s.apply()
        XCTAssertEqual(s.step, .confirm); XCTAssertTrue(sent(f, "signingSet").isEmpty)
        s.save()
        try await waitForUI { !self.sent(f, "signingSet").isEmpty }
        XCTAssertEqual(sent(f, "signingSet").last?["team"] as? String, "FGHIJ67890")
    }

    func testOnlyTheAppChanged() async throws {
        let f = try fixture(), s = try await state(f)
        s.app = "com.altstore.s2arm"
        XCTAssertTrue(s.changed); XCTAssertFalse(s.moves)
        s.apply()
        try await waitForUI { !self.sent(f, "phoneChooseApp").isEmpty }
        XCTAssertTrue(sent(f, "signingSet").isEmpty)
    }

    /// 重读不能冲掉玩家正在改的
    func testReloadKeepsWhatThePlayerChanged() async throws {
        let f = try fixture(), s = try await state(f)
        s.draft?.mode = .devCert; s.draft?.cert = "a"
        s.load()
        try await waitForUI { !s.loading }
        XCTAssertEqual(s.draft?.mode, .devCert); XCTAssertTrue(s.changed)
    }

    // ---- 传送证书 ----

    /// 交给画面上选中的那个、用点名的账号；重试照旧
    func testDeliveryCarriesTheChosenAppAndAccount() async throws {
        let f = try fixture(), m = f.model
        f.runner.overrides["phoneIdentity"] = ["failCode": "job_failed", "message": "x"]
        m.phoneIdentity(device: "P1", bundleId: "com.altstore.s2arm", account: "player@example.com")
        try await waitForUI { !self.sent(f, "phoneIdentity").isEmpty && !m.phoneBusy }
        let first = try XCTUnwrap(sent(f, "phoneIdentity").last)
        XCTAssertEqual(first["bundleId"] as? String, "com.altstore.s2arm"); XCTAssertEqual(first["account"] as? String, "player@example.com")
        let task = try XCTUnwrap(m.tasks.first { $0.kind == .phoneIdentity })
        try XCTUnwrap(m.taskRetry(task))()
        try await waitForUI { self.sent(f, "phoneIdentity").count == 2 && !m.phoneBusy }
        let again = try XCTUnwrap(sent(f, "phoneIdentity").last)
        XCTAssertEqual(again["bundleId"] as? String, "com.altstore.s2arm"); XCTAssertEqual(again["account"] as? String, "player@example.com", "重试不能换成别的证书")
        m.phoneIdentity(device: "P1")
        try await waitForUI { self.sent(f, "phoneIdentity").count == 3 && !m.phoneBusy }
        XCTAssertNil(sent(f, "phoneIdentity").last?["account"]); XCTAssertNil(sent(f, "phoneIdentity").last?["bundleId"])
    }

    func testDeliveryFailureSaysWhatToDo() {
        for (code, want) in [("job_failed", IdentityFailure.retry), ("device_locked", .retry), (nil, .retry), ("identity_team_mismatch", .team), ("identity_unavailable", .missing), ("devcert_missing", .missing),
                             ("apple_not_signed_in", .missing), ("apple_session_expired", .expired), ("phone_app_gone", .other)] as [(String?, IdentityFailure)] { XCTAssertEqual(IdentityFailure(code), want, code ?? "nil") }
    }

    /// 签署管理开着时插拔传输线也重读；都没开着不读
    func testCableRereadsWhileSigningIsOpen() async throws {
        let f = try fixture(), m = f.model
        m.phoneCable(.iphone, attached: true, waits: [0.01])
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(sent(f, "phoneOverview").isEmpty)
        m.signingFor = SigningTarget(device: TaskDevice(id: "P1", name: "示例", kind: "iPhone"), host: "main")
        m.phoneCable(.iphone, attached: false, waits: [0.01])
        try await waitForUI { !self.sent(f, "phoneOverview").isEmpty }
        XCTAssertEqual(sent(f, "phoneOverview").last?["probe"] as? Bool, true)
    }

    func testLoggingInWithSeveralTeamsOffersThem() async throws {
        let f = try fixture(), s = try await state(f)
        f.runner.overrides["signingInfo"] = Self.phone.merging(["account": "new@example.com", "team": "FGHIJ67890", "teamName": "Example Studio"]) { $1 }
        s.load(account: "new@example.com")
        try await waitForUI { !s.loading }
        XCTAssertEqual(s.step, .team); XCTAssertEqual(s.draft?.account, "new@example.com"); XCTAssertEqual(s.info?.account, "player@example.com")
    }

    // ---- 新设备的默认 ----

    /// 改了才能套用、套用了才存，请求里不带设备；也不问「手机上会多出一个 S2Arm」
    func testNewDeviceDefaultIsSavedOnlyWhenApplied() async throws {
        let f = try fixture(), m = f.model
        f.runner.overrides["signingInfo"] = Self.fresh
        m.openDefaultSigning()
        let s = DeviceSigningState(model: m, target: try XCTUnwrap(m.signingFor))
        s.load(); try await waitForUI { !s.loading && s.draft != nil }
        let read = try XCTUnwrap(sent(f, "signingInfo").last)
        XCTAssertEqual(read["default"] as? Bool, true); XCTAssertNil(read["device"])
        XCTAssertFalse(s.changed)
        s.draft?.team = "FGHIJ67890"; s.draft?.teamName = "Example Studio"
        XCTAssertTrue(s.changed); XCTAssertFalse(s.moves); XCTAssertTrue(sent(f, "signingSet").isEmpty)
        s.apply()
        try await waitForUI { m.signingFor == nil }
        let saved = try XCTUnwrap(sent(f, "signingSet").last)
        XCTAssertEqual(saved["default"] as? Bool, true); XCTAssertNil(saved["device"]); XCTAssertEqual(saved["team"] as? String, "FGHIJ67890")
    }

    static let fresh = phone.merging(["device": "", "apps": [[String: Any]]()]) { $1 }

    // ---- 删除 ----

    /// 备份不成：停在哪一款、什么都没删；重试不跳过它，「仍然删除」才跳过这一款
    func testFailedBackupStopsAndOnlySkipsWhenAsked() async throws {
        let f = try fixture(), s = try await state(f)
        f.runner.overrides["phoneRemoveApp"] = ["failCode": "save_backup_failed", "message": "没有备份成功", "facts": ["gameId": "FIXTURE", "locked": true]]
        s.ask(.app(try XCTUnwrap(s.draft?.apps.first)))
        s.remove()
        XCTAssertTrue(s.showsProgress)
        try await waitForUI { !s.removing }
        XCTAssertEqual(s.failure?.game, "FIXTURE"); XCTAssertEqual(s.failure?.locked, true); XCTAssertEqual(s.failure?.began, false); XCTAssertEqual(s.step, .remove)
        XCTAssertEqual(sent(f, "phoneRemoveApp").last?["skipBackup"] as? [String], [])
        s.remove()
        try await waitForUI { !s.removing }
        XCTAssertEqual(sent(f, "phoneRemoveApp").last?["skipBackup"] as? [String], [], "重试照样要备份")
        f.runner.overrides["phoneRemoveApp"] = [:]
        s.remove(evenWithoutBackup: true)
        try await waitForUI { !s.removing }
        XCTAssertEqual(sent(f, "phoneRemoveApp").last?["skipBackup"] as? [String], ["FIXTURE"])
        XCTAssertNil(s.step)
    }

    /// 备份时能停；开始删了就停不了
    func testStopOnlyBeforeDeleting() async throws {
        let f = try fixture(), s = try await state(f)
        f.runner.overrides["phoneRemoveApp"] = ["stayAt": 0.4, "event": ["current": "FIXTURE"]]
        s.ask(.app(try XCTUnwrap(s.draft?.apps.first))); s.remove()
        try await waitForUI { s.current == "FIXTURE" }
        XCTAssertFalse(s.locked)
        s.stop()
        try await waitForUI { !s.removing }
        XCTAssertNil(s.step); XCTAssertNil(s.failure, "自己停的不算失败")

        f.runner.overrides["phoneRemoveApp"] = ["stayAt": 0.9, "event": ["installing": true]]
        s.ask(.app(try XCTUnwrap(s.draft?.apps.first ?? DeviceSigning(result: Self.phone).apps.first))); s.remove()
        try await waitForUI { s.locked }
        s.stop()
        XCTAssertFalse(s.stopping); XCTAssertTrue(s.removing)
    }

    func testForgettingLeavesTheDeviceAlone() async throws {
        let f = try fixture(), m = f.model, s = try await state(f)
        m.phoneOverview = PhoneOverview(phones: [LauncherGalleryTests.device("P1", "一号"), LauncherGalleryTests.device("P2", "二号")])
        m.signingFor = s.target
        f.runner.overrides["phoneOverview"] = ["phones": [["device": "P2", "name": "二号"]]]
        s.ask(.device); XCTAssertFalse(s.uninstall, "缺省不删手机上的东西")
        s.remove()
        XCTAssertFalse(s.showsProgress)
        try await waitForUI { !s.removing }
        XCTAssertEqual(sent(f, "deviceForget").last?["uninstall"] as? Bool, false)
        XCTAssertEqual(m.phoneOverview?.phones.map(\.device), ["P2"]); XCTAssertNil(m.signingFor)
    }

    // ---- Apple TV ----

    private static let row: [String: Any] = ["id": "T1", "name": "客厅", "online": true, "installed": true, "version": "0.8.5", "current": false, "teamName": "Example Studio",
                                             "games": [["gameId": "FIXTURE", "matchesLibrary": true], ["gameId": "FIXTURE-1", "matchesLibrary": false]]]

    func testTVShowsAloneButYieldsToPhones() throws {
        let m = try fixture().model
        XCTAssertFalse(m.consoleShowsTV)
        m.appleTVs = [Self.row]
        XCTAssertTrue(m.consoleShown); XCTAssertTrue(m.consoleShowsTV); XCTAssertEqual(m.consoleCurrent?.key, "tv:T1")
        m.phoneOverview = PhoneOverview(phones: [LauncherGalleryTests.device("P1", "一号")])
        XCTAssertFalse(m.consoleShowsTV, "有手机时先给手机")
        m.switchConsole(to: .appleTV("T1"))
        XCTAssertTrue(m.consoleShowsTV); XCTAssertFalse(m.consoleShowsAndroid)
    }

    func testTVGameStatesAndTeamMove() async throws {
        XCTAssertEqual(S2ArmLauncherModel.tvGames(Self.row), ["FIXTURE": .latest, "FIXTURE-1": .old])
        let f = try fixture()
        f.runner.overrides["signingInfo"] = Self.tv
        let s = try await state(f, kind: "Apple TV")
        s.draft?.team = "ABCDE12345"
        XCTAssertTrue(s.moves)
        s.save()
        try await waitForUI { !self.sent(f, "signingSet").isEmpty }
        XCTAssertEqual(sent(f, "signingSet").last?["tv"] as? Bool, true)
    }

    func testBackupTVReportsUnreachable() async throws {
        let f = try fixture(), m = f.model
        f.runner.overrides["tvSaveBackup"] = ["state": "unreachable"]
        m.backupTV("T1")
        XCTAssertEqual(m.tvBackingUp, "T1")
        try await waitForUI { m.tvBackingUp == nil }
        XCTAssertEqual(sent(f, "tvSaveBackup").last?["device"] as? String, "T1")
        XCTAssertEqual(m.tvBackupFailure, "console.tv.backup.unreachable")
    }

    /// 总控台「签署管理」：小字写怎么装的；装了不止一个时下面多一行写用的是哪个，只装一个不写
    func testConsoleNamesTheS2ArmInUse() {
        func note(_ bundle: String, by: String, many: Bool) -> [String] {
            let all: [[String: Any]] = [["bundleId": "io.s2arm.games.teamfixa", "team": "TEAMFIXA", "byThisLauncher": true], ["bundleId": "io.s2arm.games.teamfixc", "team": "TEAMFIXC"],
                                        ["bundleId": "com.altstore.s2arm.TEAMFIXB", "team": "TEAMFIXB"]]
            let phone: [String: Any] = ["device": "D1", "installed": true, "bundleId": bundle, "installedBy": by, "signMode": "appleId", "candidates": many ? all : [],
                                        "signing": ["mode": "appleId", "team": "TEAMFIXA", "teamName": "示例团队"]]
            return PhoneOverview(result: ["phones": [phone]])?.phones.first.map { [S2ArmLauncherModel.consoleSigningNote($0, Localizer(.zh)) ?? "", S2ArmLauncherModel.consoleUsing($0, Localizer(.zh))] } ?? []
        }
        XCTAssertEqual(note("io.s2arm.games.teamfixa", by: "launcher", many: false), ["用 Apple ID 安装 · 示例团队", ""])
        XCTAssertEqual(note("io.s2arm.games.teamfixa", by: "launcher", many: true), ["用 Apple ID 安装 · 示例团队", "使用中：这台电脑 · 共 3 个 S2Arm"])
        XCTAssertEqual(note("io.s2arm.games.teamfixc", by: "external", many: true), ["从另一台电脑安装 · 团队 TEAMFIXC", "使用中：另一台电脑 · 共 3 个 S2Arm"])
        XCTAssertEqual(note("com.altstore.s2arm.TEAMFIXB", by: "external", many: true), ["用 AltStore 或 SideStore 安装 · 团队 TEAMFIXB", "使用中：AltStore / SideStore 等工具 · 共 3 个 S2Arm"])
    }
}
