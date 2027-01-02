// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import Foundation

/// 总控台、设置里一行要写的签署设置（作业 phoneOverview 的 signing）
public struct SigningBrief: Equatable {
    public let mode: PhoneOverview.SignMode
    public var account = "", team = "", teamName = "", certExpires = ""
    /// 套用过、手机上的 S2Arm 还没换过去：更新一次才生效
    public var pending = false

    public init(mode: PhoneOverview.SignMode) { self.mode = mode }
    public init?(result value: Any?) {
        guard let r = value as? [String: Any], let mode = (r["mode"] as? String).flatMap(PhoneOverview.SignMode.init) else { return nil }
        self.init(mode: mode)
        account = r["account"] as? String ?? ""; team = r["team"] as? String ?? ""; teamName = r["teamName"] as? String ?? ""
        certExpires = r["certExpires"] as? String ?? ""; pending = r["pending"] as? Bool == true
    }
}

/// 一台设备的签署设置和能选的东西（作业 signingInfo）
public struct DeviceSigning: Equatable {
    public struct Team: Equatable, Identifiable {
        public let id: String, name: String
        /// nil = 不知道，界面不写
        public let free: Bool?
        public init(id: String, name: String, free: Bool?) { self.id = id; self.name = name; self.free = free }
    }
    public struct App: Equatable, Identifiable {
        public let bundleId: String, version: String, team: String
        /// 这台电脑的启动器装的；using = 传游戏用的那个
        public let mine: Bool, using: Bool
        public let games: Int?
        /// 只有 LiveContainer 里的有：装在哪个 LiveContainer、哪个容器
        public var name = ""
        public var id: String { bundleId }
        public var source: PhoneOverview.Source { .init(bundleId: bundleId, team: team, mine: mine) }
    }
    public var mode: PhoneOverview.SignMode
    public var account: String, team: String, teamName: String
    public var teams: [Team], apps: [App]
    /// 选中的那张证书，和能选的几张
    public var cert: String, certs: [DevCertEntry]
    /// 向苹果问团队没问成的原因（apple_session_expired = 登录过期）
    public var problem: String
    /// 现在按传送会交出去的那张证书是哪个团队的；空 = 没有能交的
    public var identity: String
    /// 只有电视有：装着、免费团队签不了的几款
    public var needsPaid: [String]
    /// 只有电视有：装过 S2Arm
    public var installed: Bool

    public init(result r: [String: Any]) {
        func s(_ d: [String: Any], _ k: String) -> String { d[k] as? String ?? "" }
        mode = PhoneOverview.SignMode(rawValue: s(r, "mode")) ?? .appleId
        account = s(r, "account"); team = s(r, "team"); teamName = s(r, "teamName"); cert = s(r, "cert"); problem = s(r, "problem")
        teams = (r["teams"] as? [[String: Any]] ?? []).compactMap { t in
            (t["id"] as? String).map { Team(id: $0, name: s(t, "name").isEmpty ? $0 : s(t, "name"), free: t["free"] as? Bool) }
        }
        apps = (r["apps"] as? [[String: Any]] ?? []).compactMap { a in
            (a["bundleId"] as? String).map { App(bundleId: $0, version: s(a, "version"), team: s(a, "team"), mine: a["mine"] as? Bool == true, using: a["using"] as? Bool == true, games: (a["games"] as? NSNumber)?.intValue, name: s(a, "name")) }
        }
        certs = (r["certs"] as? [[String: Any]] ?? []).map(DevCertEntry.init(result:))
        identity = s(r, "identity")
        installed = r["installed"] as? Bool == true
        needsPaid = r["needsPaid"] as? [String] ?? []
    }

    /// 选中团队那一项；苹果的清单还没问到时只有名字
    public var chosen: Team? { teams.first { $0.id == team } ?? (team.isEmpty ? nil : Team(id: team, name: teamName.isEmpty ? team : teamName, free: nil)) }
}

extension S2ArmEngineProvider {
    /// online：向苹果问团队、现查手机上装了哪几个；不带只读本机，立刻有。`device` 空 = 新设备的默认
    public func signingInfo(device: String, tv: Bool = false, account: String? = nil, teamId: String? = nil, online: Bool) async throws -> DeviceSigning {
        var extra: [String: Any] = ["tv": tv, "online": online]
        if device.isEmpty { extra["default"] = true } else { extra["device"] = device }
        if let account { extra["account"] = account }
        if let teamId, !teamId.isEmpty { extra["teamId"] = teamId }
        return DeviceSigning(result: try await client.perform("signingInfo", extra: extra).result)
    }

    /// 套用 → 手机上的 S2Arm 要不要更新一次才换过去
    public func signingSet(device: String, tv: Bool = false, _ s: DeviceSigning) async throws -> Bool {
        var extra: [String: Any] = ["tv": tv, "mode": s.mode.rawValue]
        if device.isEmpty { extra["default"] = true } else { extra["device"] = device }
        if s.mode == .appleId || tv { extra["account"] = s.account; extra["team"] = s.team; extra["teamName"] = s.chosen?.name ?? "" }
        if s.mode == .devCert, !s.cert.isEmpty { extra["cert"] = s.cert }
        return try await client.perform("signingSet", extra: extra).result["pending"] as? Bool == true
    }

    /// 先备份存档再删手机上的一个 S2Arm。skip：备份不了、玩家选了仍然删的几款
    public func phoneRemoveApp(device: String, bundleId: String, skip: [String], events: EventSink) async throws {
        _ = try await client.perform("phoneRemoveApp", extra: ["device": device, "bundleId": bundleId, "skipBackup": skip], events: events)
    }

    /// 从清单移除；uninstall：先备份存档、删掉设备上所有的 S2Arm
    public func deviceForget(device: String, tv: Bool, uninstall: Bool, skip: [String] = [], events: EventSink = .discard) async throws {
        _ = try await client.perform("deviceForget", extra: ["device": device, "tv": tv, "uninstall": uninstall, "skipBackup": skip], events: events)
    }
}
