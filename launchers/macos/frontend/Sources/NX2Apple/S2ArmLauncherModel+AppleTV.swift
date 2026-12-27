// S2Arm（不是上游文件）：Apple TV（tvOS 版，11-15）。作业层 pack/jobs/tvos.py：tvDevices（配对过的电视）、tvInstall（装到 Apple TV）、
// tvSaveBackup（电视存档备份一轮）。从电视拉诊断走原来的「拉回诊断」（pullDiagnostics 作业已把 Apple TV 一起列进来）。
import NXModel
import Foundation
import S2ArmAppleAdapter

extension S2ArmLauncherModel {
    /// 存档自动备份间隔（同 TVPort Model.backupInterval：30 分钟）
    static let appleTVBackupInterval: UInt64 = 30 * 60

    /// 读配对过的 Apple TV（出包页「Apple TV」一行的下拉）；选过的那台不在了就清掉选择
    func loadAppleTVs() {
        Task { @MainActor [weak self] in
            guard let self, let rows = try? await self.provider.appleTVDevices() else { return }
            self.appleTVs = rows
            self.appleTVsLoaded = true
            if let pick = self.appleTVChoice, !rows.contains(where: { ($0["id"] as? String) == pick }) { self.appleTVChoice = nil }
        }
    }

    /// 要装的那台：玩家选的 > 只有一台就是它 > nil（作业层按「只连着一台就用它，多台报 device_required」说）
    var appleTVDevice: String? { appleTVChoice ?? (appleTVs.count == 1 ? appleTVs[0]["id"] as? String : nil) }

    /// 界面上先选好的那台：玩家选的 > 上次装过的 > 唯一在线的 > 第一台
    var preferredAppleTV: String? {
        let ids = appleTVs.compactMap { $0["id"] as? String }
        if let pick = appleTVChoice, ids.contains(pick) { return pick }
        if let last = UserDefaults.standard.string(forKey: Self.lastAppleTVKey), ids.contains(last) { return last }
        let online = appleTVs.filter { $0["online"] as? Bool != false }.compactMap { $0["id"] as? String }
        return online.count == 1 ? online[0] : ids.first
    }
    static let lastAppleTVKey = "S2ALastAppleTV"

    /// 下拉里的电视：名字，不在线的在后面写明（offline 是带 {0} 的句子）
    func appleTVOptions(offline: String) -> [(value: String, label: String)] {
        appleTVs.compactMap { d in
            guard let id = d["id"] as? String else { return nil }
            let name = (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Apple TV"
            return (id, d["online"] as? Bool == false ? offline.replacingOccurrences(of: "{0}", with: name) : name)
        }
    }

    /// 「安装到 Apple TV」弹窗的开始：两样都勾就先装再导出，一样没成不挡另一样，各自的结果都写在作业页上（AppleTVJobPage）
    func runAppleTV(_ game: GameSummary, install: Bool, export: Bool, folder: String?, device picked: String? = nil) {
        guard install || export, !busy else { return }
        failAction(nil, game: nil)
        let device = picked ?? preferredAppleTV
        appleTVRun = AppleTVRun(gameID: game.id, install: install, export: export, device: device,
                                deviceName: appleTVOptions(offline: "{0}").first { $0.value == device }?.label ?? "", folder: folder)
        start(install ? .installTV : .exportTV, game: game, name: game.name) { [weak self] sink in
            guard let self else { return nil }
            let l = Localizer()
            @MainActor func say(_ key: String, _ arg: String) { self.appleTVRun?.notes.append(l.t(key).replacingOccurrences(of: "{0}", with: arg)) }
            var failed: JobFailure?
            if install {
                do {
                    let r = try await self.provider.installAppleTV(gameId: game.id, device: device, teamId: Self.enteredTeam, events: sink)   // 手填的 Xcode 团队号（AppleTVXcodeTeam）
                    if let device { UserDefaults.standard.set(device, forKey: Self.lastAppleTVKey) }
                    self.appleTVRun?.packBytes = (r["packBytes"] as? NSNumber)?.int64Value
                    self.appleTVRun?.free = r["free"] as? Bool ?? false
                    if let name = r["deviceName"] as? String, !name.isEmpty { self.appleTVRun?.deviceName = name }
                    self.loadAppleTVs()
                } catch let f as JobFailure where export && f.state != .cancelled { failed = f }
            }
            guard export else { return nil }
            var ipa = ""
            do {
                ipa = try await self.provider.exportAppleTV(gameId: game.id, events: sink)["ipa"] as? String ?? ""
            } catch let f as JobFailure where install && f.state != .cancelled {   // 装好了、只有导出没成：页面照样写装好了，导出的原因写在下面
                say("tvsheet.exportFailed", f.errorDescription ?? "")
                if let failed { throw failed }
                return nil
            }
            let (moved, note) = await ExportFolder.hand([ipa], to: folder)
            if let note { self.appleTVRun?.notes.append(note) }
            ipa = moved?.first ?? ipa
            let place = ((ipa as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
            if let failed { say("tvsheet.ipaKept", place); throw failed }
            say("tvsheet.exported", place)
            return ipa.isEmpty ? nil : ipa
        }
    }

    /// 启动器开着时每 30 分钟备份一轮电视上的存档（作业层自己判连没连电视；没连 / 有任务在跑就跳过这一轮）
    func appleTVBackupLoop() {
        guard !tvBackupStarted else { return }
        tvBackupStarted = true
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.appleTVBackupInterval * 1_000_000_000)
                guard let self else { return }
                await self.appleTVBackupTick()
            }
        }
    }

    /// appleTVBackupLoop 的一轮（单测直接调）→ 作业结果；有任务在跑时不发起（nil）
    @discardableResult func appleTVBackupTick() async -> [String: Any]? {
        if busy { return nil }
        do { return try await provider.appleTVSaveBackup() }
        catch { NSLog("S2Arm：Apple TV 存档自动备份这一轮没成：%@", error.localizedDescription); return nil }
    }
}
