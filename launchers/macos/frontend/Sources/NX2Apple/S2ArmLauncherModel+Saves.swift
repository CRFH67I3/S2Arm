// S2Arm（不是上游文件）：「存档」那一页（SaveDesk）调的作业（pack/jobs/saves.py）：saveStatus 读当前存档、saveBackup 备份到玩家选的位置、
// saveInspect 检查一份备份（我方 .s2asave，或 JKSV / Checkpoint / yuzu / Ryujinx 的存档文件夹 / zip）、saveRestore 用检查过的备份覆盖当前存档。
// 作业自己拿游戏库的执行锁：游戏在跑或别的任务在用游戏库时作业层拒绝，原话由弹窗显示。结果按作业层字段解成下面几个结构，字段缺了算读不全。
import Foundation
import S2ArmAppleAdapter

/// saveStatus 的结果。
struct SaveStatusInfo: Equatable {
    let hasSave: Bool
    let fileCount: Int
    let totalBytes: Int64
    /// 这台 Mac 上最近一次写存档的时间；没有存档为 nil
    let savedAt: Date?
    /// 上一次恢复前自动保留的存档（before-restore.s2asave）；没有为空。
    let previousBackup: String
    /// 这次读状态时把一次没做完的恢复撤回了。
    let recovered: Bool
    /// 没做完的恢复自动撤回失败时的记录位置；没有为空。
    let recoveryFailed: String
    /// 待放区里等着的存档文件数（没在这台 Mac 上玩过的这款，恢复先放进待放区、第一次启动时灌入；#2066）；没有为 nil。
    let pendingFiles: Int?

    init?(_ r: [String: Any]) {
        guard let has = r["hasSave"] as? Bool else { return nil }
        hasSave = has
        fileCount = (r["fileCount"] as? NSNumber)?.intValue ?? 0
        totalBytes = (r["totalBytes"] as? NSNumber)?.int64Value ?? 0
        savedAt = (r["savedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        previousBackup = r["previousBackup"] as? String ?? ""
        recovered = r["recovered"] as? Bool ?? false
        recoveryFailed = r["recoveryFailed"] as? String ?? ""
        pendingFiles = ((r["pendingSeed"] as? [String: Any])?["fileCount"] as? NSNumber)?.intValue
    }
}

/// saveInspect 的结果：给玩家看的几项，加恢复时要原样带回去的三个校验值（备份与当前存档在检查后没变才恢复）。
struct SavePreviewInfo: Equatable {
    let source: URL
    /// 设备备份的 id：来源不是文件时（source 是空的）
    var phoneBackup: String?
    let gameName: String
    let gameVersion: Int64
    let createdAt: Date?
    let fileCount: Int
    let totalBytes: Int64
    /// 社区存档目录结构存疑时作业层的一句提示（STRUCTURE_NOTICE）；正常为空。
    let notice: String
    /// 恢复范围由备份决定：S2Arm 的备份换掉所有玩家的，别的工具的存档只换当前玩家的
    let allPlayers: Bool
    let archiveSha256: String
    let targetFingerprint: String
    let previewLibraryId: String

    init?(_ r: [String: Any], source: URL) {
        guard let manifest = r["manifest"] as? [String: Any], let game = manifest["game"] as? [String: Any],
              let sha = r["archiveSha256"] as? String, let target = r["targetFingerprint"] as? String,
              let library = r["previewLibraryId"] as? String else { return nil }
        self.source = source
        gameName = game["name"] as? String ?? ""
        gameVersion = (game["version"] as? NSNumber)?.int64Value ?? 0
        createdAt = (manifest["createdAt"] as? String).flatMap(Self.parseDate)
        fileCount = (r["fileCount"] as? NSNumber)?.intValue ?? 0
        totalBytes = (r["totalBytes"] as? NSNumber)?.int64Value ?? 0
        notice = r["notice"] as? String ?? ""
        allPlayers = r["allPlayers"] as? Bool ?? true
        archiveSha256 = sha; targetFingerprint = target; previewLibraryId = library
    }

    /// 作业层写的是 datetime.isoformat()（带微秒、带时区）：先按带小数秒解，不行再按不带的解。
    private static func parseDate(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }
}

/// saveRestore 的结果。
struct SaveRestoreInfo: Equatable {
    let hadOriginal: Bool
    let previousBackup: String
    /// 恢复前留的那份在清单里的 id；原本没有存档为空
    let backup: String
    /// 存档已恢复但事务记录没清完时作业层的原话；正常为空。
    let cleanupWarning: String
    /// 只是放进了待放区（这款在这台 Mac 上还没玩过），第一次启动时才进存档（#2066）
    let pending: Bool

    init(_ r: [String: Any]) {
        hadOriginal = r["hadOriginal"] as? Bool ?? false
        pending = r["pending"] as? Bool ?? false
        previousBackup = r["previousBackup"] as? String ?? ""
        backup = r["backup"] as? String ?? ""
        cleanupWarning = r["cleanupWarning"] as? String ?? ""
    }
}

/// 手机存档在这台 Mac 上的一份备份（phoneSaves）。
struct PhoneSaveInfo: Equatable, Identifiable {
    let id: String
    /// 哪台设备的（设备号、备份时记下的名字）；覆盖装前拉的旧备份没记，为空
    let device: String
    let deviceName: String
    let at: Date
    let bytes: Int64
    /// Apple TV 拉回的：还没有放回设备的做法，只列出来
    let tv: Bool
    /// 备份时游戏是哪一版；旧备份没记
    let version: Int64?
    /// 恢复前自动留的那份
    let before: Bool
    /// 带着存档索引和用户资料：换一台游戏也认得出
    let indexed: Bool
    /// 同一台更新的那份内容一样的是什么时候留的
    let twinAt: Date?
    /// 从哪个 S2Arm 拉回来的；旧备份没记，为空。standalone：这款自己的独立 App
    let bundleId: String
    let standalone: Bool

    init?(_ r: [String: Any]) {
        guard let id = r["id"] as? String, let at = (r["at"] as? NSNumber)?.doubleValue else { return nil }
        self.id = id; self.at = Date(timeIntervalSince1970: at)
        device = r["device"] as? String ?? ""; deviceName = r["deviceName"] as? String ?? ""
        bytes = (r["bytes"] as? NSNumber)?.int64Value ?? 0
        tv = r["tv"] as? Bool ?? false
        version = (r["version"] as? NSNumber)?.int64Value
        before = r["before"] as? Bool ?? false
        indexed = r["indexed"] as? Bool ?? false
        twinAt = (r["twinAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        bundleId = r["bundleId"] as? String ?? ""; standalone = r["standalone"] as? Bool ?? false
    }
}

/// phoneSaves 的结果：各台设备的备份（新的在前）、每台留几份、放在哪个文件夹（还没有为空）、这台 Mac 往哪几台装过这款
struct PhoneSaves: Equatable {
    var backups: [PhoneSaveInfo] = []
    var keep = 10
    var folder = ""
    var devices: [String: String] = [:]

    init() {}
    init(_ r: [String: Any]) {
        backups = ((r["games"] as? [[String: Any]])?.first?["backups"] as? [[String: Any]] ?? []).compactMap(PhoneSaveInfo.init)
        keep = (r["keep"] as? NSNumber)?.intValue ?? 10
        folder = r["folder"] as? String ?? ""
        for d in r["devices"] as? [[String: Any]] ?? [] { if let id = d["device"] as? String { devices[id] = d["name"] as? String ?? "" } }
    }
}

/// 「存档」那一页的一台设备
struct SaveDevice: Equatable, Identifiable {
    let id: String
    let name: String
    /// nil = 还没查到连没连着
    let online: Bool?
    let hasGame: Bool
    /// 这台最近一次的备份
    let last: PhoneSaveInfo?
}

/// 存档作业的结果字段缺了（作业层版本不对）。
struct SaveResultIncomplete: Error {}

extension S2ArmLauncherModel {
    /// 交一个存档作业并等它结束，回作业结果。没配游戏库不起作业；失败抛 JobFailure（message 是作业层原话）。
    func saveJob(_ operation: String, gameID: String, extra: [String: Any] = [:], events: EventSink? = nil) async throws -> [String: Any] {
        let client = provider.client
        let token = UUID()
        defer { endLockWait(token) }   // 只收这一单写的：存档页打开时读清单的那一单做完，不清掉正在等锁的备份那句
        let lock = lockWaitSink(token)   // 等锁原句另外显示（剃刀 M3）；调用方的去处（存档弹窗的进度）照收
        let sink = EventSink { e in events?.emit(e); lock.emit(e) }
        guard !client.environment.library.isEmpty else { throw JobClientError(LibraryProvider.noLibraryMessage) }
        var request = extra
        request["gameId"] = gameID
        return try await client.perform(operation, extra: request, events: sink).result
    }

    func saveStatus(_ gameID: String, events: EventSink? = nil) async throws -> SaveStatusInfo {
        guard let info = SaveStatusInfo(try await saveJob("saveStatus", gameID: gameID, events: events)) else { throw SaveResultIncomplete() }
        return info
    }

    /// 存档页「不要了」：删掉待放区里这款等着的存档（saveDiscardSeed，#2066）
    func saveDiscardSeed(_ gameID: String, events: EventSink? = nil) async throws {
        _ = try await saveJob("saveDiscardSeed", gameID: gameID, events: events)
    }

    /// 这款的设备存档在这台 Mac 上的备份
    func phoneSaves(_ gameID: String) async throws -> PhoneSaves { PhoneSaves(try await saveJob("phoneSaves", gameID: gameID)) }

    /// 存档弹窗列哪几台：装着这款的、连着的、留着备份的。名字先用现在读到的，再用备份时记下的
    func saveDevices(_ gameID: String, _ saves: PhoneSaves) -> [SaveDevice] {
        let gid = gameID.uppercased(), phones = phoneOverview?.phones ?? []
        var ids = phones.map(\.device)
        for id in connectedDevices.compactMap({ $0["udid"] as? String ?? $0["id"] as? String }) + saves.devices.keys.sorted() where !ids.contains(id) { ids.append(id) }
        return ids.compactMap { id in
            let phone = phones.first { $0.device == id }
            let here = connectedDevices.first { $0["udid"] as? String == id || $0["id"] as? String == id }
            let last = saves.backups.first { $0.device == id }
            let online: Bool? = here != nil ? true : phone?.online.map { $0 != nil }
            let hasGame = saves.devices[id] != nil || phone.map { p in p.apps.contains { $0.gameId.uppercased() == gid } || p.games.contains { $0.gameId.uppercased() == gid && $0.state != .notPushed } } == true
            guard hasGame || last != nil || online == true else { return nil }
            let names = [here?["name"] as? String, phone?.name, saves.devices[id], last?.deviceName]
            return SaveDevice(id: id, name: names.compactMap { $0 }.first { !$0.isEmpty } ?? "iPhone", online: online, hasGame: hasGame, last: last)
        }
    }

    /// 把这台设备上这款的存档备份到这台 Mac。设备上还没有存档 → nil；added = 这次有没有新增（和上一份一样就没有）
    func phoneSaveBackup(_ gameID: String, device: String, events: EventSink? = nil) async throws -> (id: String, added: Bool)? {
        let r = try await saveJob("phoneSaveBackup", gameID: gameID, extra: ["device": device], events: events)
        guard let kept = r["backup"] as? String else { throw SaveResultIncomplete() }
        return kept.isEmpty ? nil : (kept, r["added"] as? Bool ?? true)
    }

    /// 把一份存档放到指定的设备（作业层先备份设备上现在的）。from：来源四选一 + 重试时上次留的那份，见 install.restore_phone_save。
    ///   indexed = false：设备上和备份里都没有存档索引，游戏可能认不出；safety：恢复前留的那份的 id，设备上原本没有存档为空
    func phoneSaveRestore(_ gameID: String, device: String, from source: [String: Any], events: EventSink? = nil) async throws -> (indexed: Bool, safety: String) {
        var extra = source
        extra["device"] = device
        let r = try await saveJob("phoneSaveRestore", gameID: gameID, extra: extra, events: events)
        return (r["indexed"] as? Bool ?? true, r["safetyBackup"] as? String ?? "")
    }

    /// 备份到 destination（玩家在保存面板里选的文件）；回作业层实际写下的路径。
    func saveBackup(_ gameID: String, to destination: URL, events: EventSink? = nil) async throws -> String {
        let r = try await saveJob("saveBackup", gameID: gameID, extra: ["path": destination.path], events: events)
        return r["outputPath"] as? String ?? destination.path
    }

    /// sync：云存档自动同步调用（没人看提示、不经玩家确认）——版本 / DLC 组合、用户归属对不上时作业层照旧拒绝；玩家手动恢复不带，只提示、照常恢复
    func saveInspect(_ gameID: String, source: URL, sync: Bool = false, events: EventSink? = nil) async throws -> SavePreviewInfo {
        var extra: [String: Any] = ["path": source.path]
        if sync { extra["sync"] = true }
        // 本地玩家（#623）：社区存档导进当前玩家的账号存档（pack/jobs/saves.py external_archive）；恢复时带同一个玩家
        if let player = S2ArmLauncherModel.playerRequest() { extra["player"] = player }
        let r = try await saveJob("saveInspect", gameID: gameID, extra: extra, events: events)
        guard let preview = SavePreviewInfo(r, source: source) else { throw SaveResultIncomplete() }
        return preview
    }
    /// 检查一份设备备份，准备放到这台 Mac
    func saveInspect(_ gameID: String, phoneBackup id: String) async throws -> SavePreviewInfo {
        let r = try await saveJob("saveInspect", gameID: gameID, extra: ["phoneBackup": id])
        guard var preview = SavePreviewInfo(r, source: URL(fileURLWithPath: "/")) else { throw SaveResultIncomplete() }
        preview.phoneBackup = id
        return preview
    }

    /// 用检查过的备份覆盖当前存档：带回检查时的三个校验值，备份或当前存档变了作业层拒绝（save_changed）。
    func saveRestore(_ gameID: String, preview: SavePreviewInfo, sync: Bool = false, events: EventSink? = nil) async throws -> SaveRestoreInfo {
        var extra: [String: Any] = ["archiveSha256": preview.archiveSha256, "targetFingerprint": preview.targetFingerprint, "previewLibraryId": preview.previewLibraryId]
        if let id = preview.phoneBackup { extra["phoneBackup"] = id } else { extra["path"] = preview.source.path }
        if sync { extra["sync"] = true }
        if let player = S2ArmLauncherModel.playerRequest() { extra["player"] = player }
        return SaveRestoreInfo(try await saveJob("saveRestore", gameID: gameID, extra: extra, events: events))
    }
}
