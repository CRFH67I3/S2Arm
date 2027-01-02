// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import XCTest
import S2ArmAppleAdapter
@testable import NX2AppleUI

@MainActor final class SaveDeskTests: XCTestCase {
    private var fixture: SettingsFixture!
    private var m: S2ArmLauncherModel { fixture.model }
    private var desk: SaveDesk { m.saveDesk("fixture") }
    override func setUp() async throws { fixture = try SettingsFixture() }
    override func tearDown() async throws { fixture.remove() }

    private func set(_ op: String, _ answer: [String: Any]?) { fixture.runner.overrides[op] = answer }
    private func backup(_ id: String, _ at: Double, same: Bool = false, version: Int = 1) -> [String: Any] {
        ["id": id, "path": "/tmp/\(id).s2asave", "kind": "manual", "at": at, "bytes": 10, "version": version, "readable": true, "same": same]
    }
    private func ready(indexed: Bool = true) async {
        m.phoneOverview = PhoneOverview(phones: [("D1", "甲", "usb"), ("D2", "乙", "usb"), ("D3", "丙", nil)].map { id, name, online in
            .init(device: id, name: name, installed: true, shellCurrent: true, bundleId: "a", signedAt: nil, free: true, expiresAtEstimate: nil, online: .some(online), lastSeen: nil, signMode: .appleId, games: [])
        })
        set("saveList", ["current": ["bytes": 10, "at": 500], "folder": "/tmp", "version": 1, "backups": [backup("new", 400), backup("old", 300, version: 2)]])
        set("phoneSaves", ["games": [["backups": [["id": "p1", "device": "D1", "deviceName": "甲", "at": 200, "bytes": 5, "indexed": indexed], ["id": "p3", "device": "D3", "deviceName": "丙", "at": 100, "bytes": 5, "indexed": indexed]]]],
                           "keep": 10, "devices": ["D1", "D2", "D3"].map { ["device": $0, "name": ""] }])
        await desk.load()
    }
    private func wait(_ done: () -> Bool) async throws { for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }; XCTAssertTrue(done()) }
    private func sent(_ op: String) -> [[String: Any]] { fixture.runner.requests.filter { $0["operation"] as? String == op } }

    /// 预设这台 Mac 最新的一份放回这台 Mac；玩家选过以后清单更新不替他换，那份不在了才换
    func testDefaultsAndKeepsTheChoice() async throws {
        await ready()
        XCTAssertEqual(desk.source, .mac("new")); XCTAssertEqual(desk.target, SaveDesk.mac)
        desk.pick(.mac("old")); await desk.load(); XCTAssertEqual(desk.source, .mac("old"))
        XCTAssertTrue(desk.caution.version); XCTAssertTrue(desk.caution.older)
        // 刚把旧的那份换上：文件是现在写的，进度是那份的，恢复前留的那份不算旧
        set("saveList", ["current": ["bytes": 10, "at": 500], "folder": "", "version": 1, "backups": [backup("new", 400), backup("old", 300, same: true)]]); await desk.load()
        desk.pick(.mac("new")); XCTAssertFalse(desk.caution.older); desk.pick(.mac("old"))
        set("saveList", ["current": NSNull(), "folder": "", "backups": [backup("new", 400)]]); await desk.load()
        XCTAssertEqual(desk.source, .mac("new"))
    }

    /// 目前的存档放回同一台没有意义，自动换到另一台；没连上的不能当目标
    func testCurrentSaveMovesTheTarget() async throws {
        await ready()
        desk.pick(.macNow); XCTAssertEqual(desk.target, "D1")
        desk.pick(.deviceNow("D1")); XCTAssertEqual(desk.target, SaveDesk.mac)
        XCTAssertEqual(desk.targets.map(\.id), ["D1", "D2"])
    }

    /// 没带索引的旧备份只能放回原来那台
    func testBackupWithoutIndexStaysOnItsDevice() async throws {
        await ready(indexed: false)
        XCTAssertFalse(desk.fits(.phone("p1"), SaveDesk.mac)); XCTAssertFalse(desk.fits(.phone("p1"), "D2")); XCTAssertTrue(desk.fits(.phone("p1"), "D1"))
        XCTAssertTrue(desk.canPickBackup(.phone("p1")))
        XCTAssertFalse(desk.canPickBackup(.phone("p3")))
        desk.pick(.phone("p1")); XCTAssertEqual(desk.target, "D1")
        desk.aim(SaveDesk.mac); desk.start(from: "", to: ""); XCTAssertNil(desk.restore)
    }

    /// 关掉窗口备份照样做完，再打开看得到结果；看过才收掉
    func testBackupOutlivesTheWindow() async throws {
        await ready()
        set("phoneSaveBackup", ["backup": "p1", "added": false])
        desk.backUp("D1"); XCTAssertEqual(desk.backing["D1"], .running(nil))
        desk.close(); XCTAssertNotNil(desk.backing["D1"])
        try await wait { desk.backing["D1"] == .done(added: false) }
        desk.close(); XCTAssertNil(desk.backing["D1"])
        for (answer, end) in [(["backup": ""], .none), (["failCode": "device_disconnected"], .lost)] as [([String: Any], SaveDesk.Backing)] {
            set("phoneSaveBackup", answer); desk.backUp("D1")
            try await wait { desk.backing["D1"]?.live == false }
            XCTAssertEqual(desk.backing["D1"], .some(end))
        }
        set("phoneSaveBackup", ["failCode": "save_backup_failed"]); desk.backUp("D1")
        try await wait { desk.backing["D1"]?.live == false }
        guard case .failed = desk.backing["D1"] else { return XCTFail() }
    }

    /// 还没写进设备时可以停、停下不算失败；一开始写就停不了
    func testRestoreStopsOnlyBeforeWriting() async throws {
        await ready()
        set("phoneSaveRestore", ["stayAt": 0.2])
        desk.aim("D1"); desk.start(from: "a", to: "b")
        try await wait { (desk.restore?.fraction ?? 0) > 0 }
        XCTAssertEqual(desk.restore?.writing, false); desk.stop()
        try await wait { desk.restore == nil }
        set("phoneSaveRestore", ["stayAt": 0.2, "event": ["safetyBackup": "p1", "safetyAt": 200, "done": 3, "total": 3]])
        desk.start(from: "a", to: "b")
        try await wait { desk.restore?.writing == true }
        XCTAssertEqual(desk.restore?.safety, "p1"); XCTAssertEqual(desk.restore?.fraction ?? 0, 0.5, accuracy: 0.11, "备份数完了，写入从一半开始数")
        desk.stop(); XCTAssertEqual(desk.restore?.stopping, false); XCTAssertTrue(desk.restore?.live == true)
        desk.finish(); XCTAssertNotNil(desk.restore)
    }

    /// 写到一半断线：重试时沿用第一次留的那份，不拿设备上可能不完整的当备份
    func testRetryAfterHalfWrittenKeepsTheFirstBackup() async throws {
        await ready()
        set("phoneSaveRestore", ["failCode": "device_disconnected", "event": ["safetyBackup": "p1", "safetyAt": 200]])
        desk.aim("D1"); desk.start(from: "a", to: "b")
        try await wait { desk.restore?.live == false }
        XCTAssertEqual(desk.restore?.step, .lost(partial: true))
        set("phoneSaveRestore", ["indexed": true, "safetyBackup": "p1"]); desk.retry()
        try await wait { desk.restore?.live == false }
        XCTAssertEqual(desk.restore?.step, .done(note: ""))
        let kept = sent("phoneSaveRestore").map { $0["kept"] as? String }
        XCTAssertEqual(kept, [nil, "p1"])
        XCTAssertEqual(desk.source, .phone("p1"))   // 反悔时再按一次恢复
        XCTAssertEqual(desk.restore?.safetyAt, Date(timeIntervalSince1970: 200))
    }

    /// 从设备读：先备份那台，再把那一份放到目标；读的时候可以停
    func testReadingFromADeviceComesFirst() async throws {
        await ready()
        set("phoneSaveBackup", ["backup": "p1", "added": true]); set("phoneSaveRestore", ["indexed": true, "safetyBackup": ""])
        desk.pick(.deviceNow("D1")); desk.aim("D2"); desk.start(from: "a", to: "b")
        XCTAssertEqual(desk.restore?.step, .reading)
        try await wait { desk.restore?.live == false }
        XCTAssertEqual(desk.restore?.step, .done(note: ""))
        XCTAssertEqual(sent("phoneSaveBackup").last?["device"] as? String, "D1")
        XCTAssertEqual(sent("phoneSaveRestore").last?["backup"] as? String, "p1"); XCTAssertEqual(sent("phoneSaveRestore").last?["device"] as? String, "D2")
    }

    /// 备份文件用不了：写原因，原本选的不动
    func testBadFileKeepsTheChoice() async throws {
        await ready()
        set("saveInspect", ["failCode": "save_wrong_game"])
        desk.take(URL(fileURLWithPath: "/tmp/x.s2asave"))
        try await wait { desk.fileProblem != nil }
        XCTAssertEqual(desk.source, .mac("new")); XCTAssertNil(desk.file)
        desk.aim("D1"); XCTAssertNil(desk.fileProblem)
    }

    // ---- 手机上装着两个 S2Arm ----

    private static let apps: [PhoneOverview.Candidate] = [.init(bundleId: "io.s2arm.games.team1", team: "TEAM1", byThisLauncher: true, identityTeam: nil),
                                                         .init(bundleId: "io.s2arm.games.team1.TEAMALT", team: "TEAMALT", byThisLauncher: false, identityTeam: nil)]
    /// `using` 空 = 还没选
    private func two(_ using: String = "", indexed: Bool = true) async {
        await ready(indexed: indexed)
        func phone(_ id: String, _ name: String) -> PhoneOverview.Phone {
            .init(device: id, name: name, installed: true, shellCurrent: true, bundleId: using, signedAt: nil, free: true, expiresAtEstimate: nil, online: .some("usb"), lastSeen: nil, signMode: .appleId, games: [],
                  needsChoice: using.isEmpty, candidates: Self.apps)
        }
        m.phoneOverview = PhoneOverview(phones: [phone("D1", "甲"), phone("D2", "乙")])
        set("signingInfo", ["mode": "appleId", "apps": [["bundleId": "io.s2arm.games.team1", "games": 3], ["bundleId": "io.s2arm.games.team1.TEAMALT", "games": 1]]])
        set("phoneOverview", ["phones": ["D1", "D2"].map { ["device": $0, "name": "x", "installed": true, "bundleId": Self.apps[0].bundleId, "online": "usb", "games": []] as [String: Any] }])
    }

    /// 还没选：先问，取消就什么都不做；选好记下来，窗口收起后接着备份
    func testBackupAsksWhichAppFirst() async throws {
        await two()
        set("phoneSaveBackup", ["backup": "p9", "added": true]); set("phoneChooseApp", [:])
        XCTAssertEqual(desk.unchosen("D1"), 2)
        desk.backUp("D1")
        XCTAssertEqual(desk.choice?.device, "D1"); XCTAssertEqual(desk.choice?.restoring, false); XCTAssertNil(desk.backing["D1"])
        try await wait { desk.choiceGames.count == 2 }
        XCTAssertEqual(desk.choiceGames[Self.apps[0].bundleId], 3)
        desk.cancelChoice(); desk.afterChoosing()
        XCTAssertNil(desk.choice); XCTAssertNil(desk.backing["D1"]); XCTAssertTrue(sent("phoneChooseApp").isEmpty); XCTAssertTrue(sent("phoneSaveBackup").isEmpty)

        desk.backUp("D1"); desk.choose(Self.apps[0].bundleId)
        try await wait { desk.choice == nil && !desk.choosing }
        XCTAssertEqual(sent("phoneChooseApp").last?["bundleId"] as? String, Self.apps[0].bundleId)
        XCTAssertTrue(sent("phoneSaveBackup").isEmpty)
        desk.afterChoosing()
        try await wait { desk.backing["D1"] == .done(added: true) }
        XCTAssertEqual(sent("phoneSaveBackup").count, 1)
    }

    /// 没记成：留在窗口里写原因，不接着备份
    func testFailedChoiceStaysOpen() async throws {
        await two()
        set("phoneChooseApp", ["failCode": "phone_app_gone", "message": "不在了"])
        desk.backUp("D1"); desk.choose("x")
        try await wait { desk.choiceProblem != nil && !desk.choosing }
        XCTAssertNotNil(desk.choice)
        desk.cancelChoice(); desk.afterChoosing()
        XCTAssertNil(desk.backing["D1"])
    }

    /// 从一台读、放到另一台，两台都没选：一台一台问，都选好才开始
    func testRestoreAsksForBothDevices() async throws {
        await two()
        set("phoneChooseApp", [:]); set("phoneSaveBackup", ["backup": "p1", "added": true]); set("phoneSaveRestore", ["indexed": true])
        let stale = m.phoneOverview
        desk.pick(.deviceNow("D1")); desk.aim("D2"); desk.start(from: "a", to: "b")
        XCTAssertEqual(desk.choice?.device, "D1"); XCTAssertEqual(desk.choice?.restoring, true); XCTAssertNil(desk.restore)
        desk.choose(Self.apps[0].bundleId)
        try await wait { desk.choice == nil && !desk.choosing }
        m.phoneOverview = stale   // 总览还是旧的：选过的那台不再问一次
        desk.afterChoosing()
        XCTAssertEqual(desk.choice?.device, "D2"); XCTAssertNil(desk.restore)
        desk.choose(Self.apps[1].bundleId)
        try await wait { desk.choice == nil && !desk.choosing }
        desk.afterChoosing()
        try await wait { desk.restore?.step == .done(note: "") }
        XCTAssertEqual(sent("phoneSaveRestore").last?["device"] as? String, "D2")
    }

    /// 总览是旧的、作业才说要选：照样跳出来选，不写成失败
    func testStaleOverviewStillAsks() async throws {
        await two(Self.apps[0].bundleId)
        let need: [String: Any] = ["failCode": "phone_app_choice_required", "message": "x", "facts": ["device": "D1", "candidates": Self.apps.map { ["bundleId": $0.bundleId, "team": $0.team, "byThisLauncher": $0.byThisLauncher] }]]
        set("phoneSaveBackup", need); set("phoneSaveRestore", need)
        desk.backUp("D1")
        try await wait { desk.choice != nil }
        XCTAssertEqual(desk.choice?.candidates.count, 2); XCTAssertNil(desk.backing["D1"])
        desk.cancelChoice()
        desk.pick(.mac("new")); desk.aim("D1"); desk.start(from: "a", to: "b")
        try await wait { desk.choice != nil }
        XCTAssertEqual(desk.choice?.restoring, true); XCTAssertNil(desk.restore)
    }

    /// 从另一个 S2Arm 来的备份认得出；没带索引的不能放到现在用的这个
    func testBackupsFromTheOtherApp() async throws {
        await two(Self.apps[0].bundleId, indexed: false)
        func row(_ id: String, _ bundle: String?, _ standalone: Bool = false) -> [String: Any] {
            var r: [String: Any] = ["id": id, "device": "D1", "at": 1, "bytes": 1, "indexed": false, "standalone": standalone]; r["bundleId"] = bundle; return r
        }
        set("phoneSaves", ["games": [["backups": [row("same", "IO.s2arm.games.team1"), row("other", Self.apps[1].bundleId), row("old", nil), row("own", "io.s2arm.games.x", true)]]], "devices": [["device": "D1", "name": ""]]])
        await desk.load()
        XCTAssertEqual(desk.phones.backups.filter(desk.fromOther).map(\.id), ["other"])
        XCTAssertEqual(["same", "other", "old", "own"].map { desk.fits(.phone($0), "D1") }, [true, false, true, true])
    }

    // ---- LiveContainer 里的 S2Arm ----

    private func inside(_ using: String, _ candidates: [PhoneOverview.Candidate], standalone: Bool = false) {
        var one = PhoneOverview.Phone(device: "D1", name: "甲", installed: true, shellCurrent: true, bundleId: using, signedAt: nil, free: true, expiresAtEstimate: nil, online: .some("usb"), lastSeen: nil, signMode: .external, games: [],
                                      needsChoice: using.isEmpty, candidates: candidates)
        if standalone { one.apps = [.init(gameId: "FIXTURE", bundleId: "io.s2arm.games.x", shellCurrent: true, signedAt: nil, expiresAtEstimate: nil)] }
        m.phoneOverview = PhoneOverview(phones: [one])
    }

    /// 用着里面的：事先就不能选它，不等作业报错；独立 App 的那款不受影响
    func testAppInsideLiveContainerCannotBeUsed() async throws {
        await ready()
        let lc = PhoneOverview.Candidate(bundleId: "lc:one", team: "", byThisLauncher: false, identityTeam: nil, displayName: "LiveContainer / S2Arm / one")
        desk.aim("D1")
        inside("lc:one", [lc, Self.apps[0]])
        await desk.load()
        XCTAssertTrue(desk.inLiveContainer("D1")); XCTAssertEqual(desk.target, SaveDesk.mac); XCTAssertFalse(desk.targets.contains { $0.id == "D1" })
        XCTAssertEqual(desk.phoneBackups("D1").count, 1, "已有的备份照旧")
        inside("lc:one", []); XCTAssertTrue(desk.inLiveContainer("D1"), "只有里面的一个")
        inside(Self.apps[0].bundleId, [lc, Self.apps[0]]); XCTAssertFalse(desk.inLiveContainer("D1"))
        inside("", [lc, Self.apps[0]]); XCTAssertFalse(desk.inLiveContainer("D1")); XCTAssertEqual(desk.unchosen("D1"), 2)
        inside("", [lc, .init(bundleId: "lc:two", team: "", byThisLauncher: false, identityTeam: nil)]); XCTAssertTrue(desk.inLiveContainer("D1")); XCTAssertNil(desk.unchosen("D1"), "没有能选的，不问")
        inside("lc:one", [lc, Self.apps[0]], standalone: true); XCTAssertFalse(desk.inLiveContainer("D1"))
        inside("", Self.apps, standalone: true); XCTAssertNil(desk.unchosen("D1"))
    }

    func testOnlyReadableBackupsCanBePicked() async throws {
        await ready()
        var bad = backup("bad", 100); bad["readable"] = false
        set("saveList", ["current": NSNull(), "folder": "", "backups": [backup("ok", 200), bad]])
        await desk.load()
        XCTAssertTrue(desk.canPickBackup(.mac("ok")))
        XCTAssertFalse(desk.canPickBackup(.mac("bad")))
        XCTAssertFalse(desk.canPickBackup(.mac("gone")))
    }

    /// 每次只删一份，失败时给出提示
    func testDeleteReportsWhatIsLeft() async throws {
        await ready()
        set("saveDelete", ["deleted": 1, "phoneDeleted": 0, "failed": []])
        desk.delete("old", mac: true)
        try await wait { !desk.deleting }
        XCTAssertEqual(sent("saveDelete").last?["backups"] as? [String], ["old"])
        XCTAssertEqual(sent("saveDelete").last?["phoneBackups"] as? [String], [])
        XCTAssertNil(desk.deleteProblem)
        set("saveDelete", ["deleted": 0, "phoneDeleted": 0, "failed": ["p1"]])
        desk.delete("p1", mac: false)
        try await wait { !desk.deleting }
        XCTAssertEqual(sent("saveDelete").last?["backups"] as? [String], []); XCTAssertEqual(sent("saveDelete").last?["phoneBackups"] as? [String], ["p1"])
        XCTAssertNotNil(desk.deleteProblem)
    }

    /// 每台一行：装着的、连着的、留着备份的；没连线的认得出；名字读不到用备份时记下的
    func testDevicesListed() async throws {
        let model = try SettingsFixture().model
        func phone(_ id: String, _ name: String, _ online: String?, _ games: [PhoneOverview.Game] = []) -> PhoneOverview.Phone {
            .init(device: id, name: name, installed: true, shellCurrent: true, bundleId: "a", signedAt: nil, free: true, expiresAtEstimate: nil, online: .some(online), lastSeen: nil, signMode: .appleId, games: games)
        }
        model.phoneOverview = PhoneOverview(phones: [phone("A", "甲", "usb", [.init(gameId: "FIXTURE", state: .latest, reasons: [], dataOnComputer: true)]), phone("B", "乙", "wifi"), phone("C", "丙", nil)])
        let saves = PhoneSaves(["games": [["backups": [["id": "2", "device": "D", "deviceName": "丁", "at": 2, "bytes": 1], ["id": "1", "device": "D", "deviceName": "旧名", "at": 1, "bytes": 1]]]], "keep": 7, "devices": [["device": "D", "name": ""]]])
        XCTAssertEqual(saves.keep, 7)
        let rows = model.saveDevices("fixture", saves)
        XCTAssertEqual(rows.map(\.name), ["甲", "乙", "丁"])   // 丙没连、没装、没备份：不列
        XCTAssertEqual(rows.map(\.hasGame), [true, false, true]); XCTAssertEqual(rows.map(\.online), [true, true, nil]); XCTAssertEqual(rows[2].last?.id, "2")
    }
}
