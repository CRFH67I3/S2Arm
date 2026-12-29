// S2Arm（不是上游文件）：iCloud 存档同步的 Mac 一侧（方案见 launchers/shared/SaveSync）。
//   玩家在环境页选 iCloud 云盘里的一个文件夹（iPhone / iPad 上选同一个）；开始游戏前取回、游戏退出后上传。
//   导出 / 检查 / 恢复都走现成的存档作业（saveStatus / saveBackup / saveInspect / saveRestore，pack/jobs/saves.py），这里不碰存档目录。
//   同步失败不改本地存档，照常开始游戏，原因写在出包页的错误行上。
import AppKit
import Foundation
import NXLauncher
import NXModel
import S2ArmAppleAdapter
import SaveSync

extension S2ArmLauncherModel {
    static let cloudDeviceKey = "S2ASaveSync.device"

    var cloudFolder: URL? { provider.settings.cloudSavesFolder.map { URL(fileURLWithPath: $0, isDirectory: true) } }

    static let lastCloudFolderKey = "S2ASaveSync.lastFolder"
    /// 关掉同步前用的文件夹：重新打开时沿用；文件夹已经不在了就当没选过
    var lastCloudFolder: URL? {
        guard let path = UserDefaults.standard.string(forKey: Self.lastCloudFolderKey) else { return nil }
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }

    func setCloudFolder(_ url: URL?) throws {
        if let keep = url ?? cloudFolder { UserDefaults.standard.set(keep.path, forKey: Self.lastCloudFolderKey) }
        try provider.settings.setCloudSavesFolder(url?.path)
        objectWillChange.send()
    }

    /// 出包页错误行上的那句（本地存档没动，游戏照常开始）
    /// 同步期间别的作业开始了、这次没开局
    static var cloudBusyAfterSync: String { Localizer().t("s2arm.cloud.busyAfterSync") }

    /// 同步失败的原因句：SaveSyncError 只带文件名 / 设备名 / 原因，文字按界面语言取 Localizer 表 s2arm.cloud.error.*（中文与原先 SaveSync 里的句子逐字相同，#316）；别的错误照旧
    static func cloudErrorText(_ error: Error, _ loc: Localizer = Localizer()) -> String {
        func fill(_ key: String, _ args: String...) -> String {
            args.enumerated().reduce(loc.t(key)) { $0.replacingOccurrences(of: "{\($1.offset)}", with: $1.element) }
        }
        switch error {
        case SaveSyncError.notDownloaded(let name): return fill("s2arm.cloud.error.notDownloaded", name)
        case SaveSyncError.corrupt(let name): return fill("s2arm.cloud.error.corrupt", name)
        case SaveSyncError.cloudWriteAfterRestore(let from, let why): return fill("s2arm.cloud.error.writeBack", from, why)
        // 云端那份版本 / 账号对不上或有文件坏了：自动同步不覆盖本机进度（作业层带 sync 时照旧拒绝），告诉玩家可以去存档管理手动恢复
        case let f as JobFailure where ["save_version", "save_wrong_user", "save_damaged"].contains(f.code ?? ""): return loc.t("s2arm.cloud.error.notApplied")
        default: return error.localizedDescription
        }
    }

    static func cloudFailure(_ why: String) -> String { Localizer().t("s2arm.cloud.failed").replacingOccurrences(of: "{0}", with: why) }

    private static func deviceID() -> String {
        if let id = UserDefaults.standard.string(forKey: cloudDeviceKey) { return id }
        let id = UUID().uuidString.lowercased(); UserDefaults.standard.set(id, forKey: cloudDeviceKey); return id
    }

    /// 控制口「立即同步」：和开局前 / 退出后的自动同步互斥（11-09 审查：并发会弹两次冲突窗、重复上传）
    func cloudSyncNow(_ gameID: String) async -> String? {
        guard !cloudSyncing else { return Localizer().t("s2arm.cloud.syncing") }
        cloudSyncing = true
        defer { cloudSyncing = false }
        return await cloudSync(gameID)
    }

    /// 一次同步的结局，写在这一局的页面上：原因取记录里的短句
    func cloudResult(_ why: String?, _ gameID: String) -> JobSession.CloudSync {
        let record = cloudRecord(gameID)
        if why != nil || record.result == .unkept { return .failed(record.why.isEmpty ? why ?? "" : record.why) }
        return record.result == .conflict ? .conflict : .done
    }

    /// 一次同步：没开云存档回 nil；失败回原因（本地存档没动）。`asks` 回 false：两边不同时不弹窗，按「稍后」算
    func cloudSync(_ gameID: String, asks: @escaping @MainActor () -> Bool = { true }) async -> String? {
        guard let folder = cloudFolder else { return nil }
        let key = "S2ASaveSync.base.\(folder.lastPathComponent).\(gameID)"
        cloudGame = gameID
        defer { cloudGame = nil }
        var record = cloudRecord(gameID)
        let unkept = Unkept()
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("s2a-cloud-sync", isDirectory: true)
        let ports = SaveSyncPorts(
            export: { url in
                let status = try await self.saveStatus(gameID)
                await MainActor.run { self.cloudLocalSavedAt = status.savedAt }
                guard status.hasSave else { return false }
                _ = try await self.saveBackup(gameID, to: url); return true
            },
            inspect: { url in
                let r = try await self.saveJob("saveInspect", gameID: gameID, extra: ["path": url.path, "sync": true])
                guard let list = (r["manifest"] as? [String: Any])?["files"] as? [[String: Any]] else { throw SaveResultIncomplete() }
                return try list.map {
                    guard let path = $0["path"] as? String, let sha = $0["sha256"] as? String else { throw SaveResultIncomplete() }
                    return SaveFile(path: path, sha256: sha)
                }
            },
            restore: { url, chosen in   // 自动同步：对不上照旧拒绝，不悄悄换掉进度；chosen = 玩家在冲突弹窗亲手选了这份（#3126）→ 按手动恢复处理
                let preview = try await self.saveInspect(gameID, source: url, sync: !chosen)
                _ = try await self.saveRestore(gameID, preview: preview, sync: !chosen)
            },
            keep: { url, _ in   // 没选的云端版本收成这台 Mac 的备份；收不进去不拦同步，原因写在同步那一行
                do { _ = try await self.saveJob("saveKeep", gameID: gameID, extra: ["path": url.path]) } catch { await unkept.add(error) }
            })
        let engine = SaveSyncEngine(folder: CloudSaveFolder(root: folder, gameID: gameID), device: Self.deviceID(),
                                    deviceName: Host.current().localizedName ?? "Mac", platform: "mac", work: work, ports: ports,
                                    loadBase: { UserDefaults.standard.string(forKey: key) }, storeBase: { UserDefaults.standard.set($0, forKey: key) })
        do {
            let outcome = try await engine.sync { choices in await asks() ? await self.askCloudConflict(gameID, choices) : nil }
            NSLog("S2Arm 云存档：%@ %@", gameID, String(describing: outcome))
            record.result = outcome == .conflictSkipped ? .conflict : .fine
            if record.result == .fine { record.at = Date() }
            if let why = unkept.why {
                record.result = .unkept; record.why = Localizer().t("save.cloud.unkept").replacingOccurrences(of: "{0}", with: LauncherCopy.note(SaveDesk.reason(why, Localizer())))
            }
            setCloudRecord(record, gameID)
            return nil
        } catch {
            record.result = .failed
            if case SaveSyncError.notDownloaded = error { record.why = Localizer().t("save.cloud.notDownloaded") } else { record.why = Self.cloudErrorText(error) }
            setCloudRecord(record, gameID)
            NSLog("S2Arm 云存档：【红】%@ 同步失败：%@", gameID, error.localizedDescription)
            return Self.cloudErrorText(error)
        }
    }

    /// 上次同步的时间和结果，按文件夹和游戏各记一份
    struct CloudRecord: Codable, Equatable {
        enum Result: String, Codable {
            case never, fine, conflict, failed
            /// 同步成了，没选的那份没能留成备份
            case unkept
        }
        var result = Result.never
        /// 上次成功
        var at: Date?
        var why = ""
    }
    @MainActor private final class Unkept { var why: Error?; nonisolated init() {}; func add(_ e: Error) { why = e } }

    private func cloudRecordKey(_ gameID: String) -> String { "S2ASaveSync.last.\(cloudFolder?.lastPathComponent ?? "").\(gameID)" }
    func cloudRecord(_ gameID: String) -> CloudRecord {
        UserDefaults.standard.data(forKey: cloudRecordKey(gameID)).flatMap { try? JSONDecoder().decode(CloudRecord.self, from: $0) } ?? CloudRecord()
    }
    func setCloudRecord(_ record: CloudRecord, _ gameID: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(record), forKey: cloudRecordKey(gameID))
        objectWillChange.send()
    }

    /// 冲突：弹窗列出本机和各设备的版本（CloudConflictSheet），选一份；「稍后」两边都不动
    @MainActor func askCloudConflict(_ gameID: String, _ choices: [SaveSyncChoice]) async -> SaveSyncChoice? {
        cloudConflict?.answer(nil)   // 不该同时有两张；真撞上时前一张按「稍后」算，不让它一直等着
        return await withCheckedContinuation { reply in
            cloudConflict = CloudConflict(game: games.first { $0.id == gameID }?.name ?? "", choices: choices, localSavedAt: cloudLocalSavedAt, reply: reply)
        }
    }
}
