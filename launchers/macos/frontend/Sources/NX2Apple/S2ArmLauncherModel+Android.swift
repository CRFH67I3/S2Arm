// S2Arm（不是上游文件）：出安卓包 + 装到已连接的安卓手机（开关后，缺省开，S2A_ANDROID_EXPORT=0 关）。作业层 pack/jobs/android_export.py：
// androidDevices（开关开没开 + adb 列出的手机）、android（出包，请求带 installSerial 就接着装）；出包走同一个 export 编排。
import Foundation
import S2ArmAppleAdapter

extension S2ArmLauncherModel {
    /// 问一次作业层：安卓出包开没开（开关只在后端读）、连着哪些手机；选过的那台不在了就清掉选择
    func loadAndroidPhones() {
        Task { @MainActor [weak self] in await self?.refreshAndroidPhones() }
    }

    func refreshAndroidPhones() async {
        // 探测失败（没网下不到 adb、adb devices 报错）：安卓卡照常开着、手机列表清空（那一行显示「没连手机，不连也能出两个文件」，刷新可重试）；
        //   只有作业层明说 enabled = false（S2A_ANDROID_EXPORT=0）才关。出两个文件用不到 adb，不能因为 adb 拿不到就把安卓卡锁成「即将推出」
        guard let result = try? await provider.androidDevices() else { androidPhones = []; return }
        let on = result["enabled"] as? Bool != false
        ExportPlatform.androidEnabled = on
        androidEnabled = on
        let rows = result["devices"] as? [[String: Any]] ?? []
        androidPhones = rows
        if let pick = androidPhoneChoice, !rows.contains(where: { ($0["serial"] as? String) == pick }) { androidPhoneChoice = nil }
    }

    /// 只出这几款的安卓包（导出确认页「出安卓包」、总控台「推到这台安卓手机」）：不看出包页勾的平台，一款一单按出包队列排；
    ///   serial = 出好推到哪台（nil = 只出两个文件；作业层判两件套没变就只推不重出）。返回每款挡住的原因（没挡的不列）
    @discardableResult
    func exportAndroidOnly(_ ids: [String], serial: String?) -> [String: ExportBlocker] {
        var blocked: [String: ExportBlocker] = [:]
        for id in ids {
            guard let game = games.first(where: { $0.id.uppercased() == id.uppercased() }) else { continue }
            if let b = export(game, platforms: [.android], androidSerial: serial ?? "") { blocked[game.id] = b }
        }
        return blocked
    }

    /// 总控台里的安卓手机：adb 认出的（任何状态都算，没允许调试的也列出来）；安卓出包关着（S2A_ANDROID_EXPORT=0）不算
    var consoleAndroidPhones: [[String: Any]] { androidEnabled ? androidPhones : [] }
    /// 总控台出不出：有 iPhone 总览（作业 phoneOverview 回了）或 adb 认出了安卓手机，任一就出——只有安卓手机的玩家也看得到自己的手机
    var consoleShown: Bool { phoneOverview != nil || !consoleAndroidPhones.isEmpty }
    /// 没有 iPhone、只有安卓手机：总控台整页给安卓（不出「连上 iPhone 开始」那张介绍卡当主页）
    var consoleAndroidOnly: Bool { consolePhone == nil && !consoleAndroidPhones.isEmpty }
    /// 总控台这台安卓手机：选了推到哪台就是哪台 > 只连着一台可用的 > 列表第一台
    var consoleAndroidPhone: [String: Any]? {
        let phones = consoleAndroidPhones
        if let serial = androidPhone, let row = phones.first(where: { $0["serial"] as? String == serial }) { return row }
        return phones.first
    }
    static func androidPhoneName(_ row: [String: Any]) -> String {
        (row["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? row["serial"] as? String ?? ""
    }
    /// 安卓手机上装着的一款（androidDevices 请求带 games: true 时每台的 games 一项）：名字、出包版本、和游戏库是否一致（库目录 android.update 为空 = 一致；没给 = nil）
    struct AndroidInstalledGame: Equatable { let gameId: String; let name: String; let packedBy: String; let matchesLibrary: Bool? }
    /// 这台安卓手机上装了哪些游戏。作业层没回 games（旧作业层不认 games 开关）→ nil，界面写一句「暂时看不到」，不猜、不拿出包记录充数
    static func androidInstalled(_ row: [String: Any]?) -> [AndroidInstalledGame]? {
        guard let list = row?["games"] as? [[String: Any]] else { return nil }
        return list.compactMap { g in
            guard let id = g["gameId"] as? String, !id.isEmpty else { return nil }
            return AndroidInstalledGame(gameId: id.uppercased(), name: g["name"] as? String ?? "", packedBy: g["packedBy"] as? String ?? "",
                                        matchesLibrary: g["matchesLibrary"] as? Bool)
        }
    }

    /// 出好装到哪台：玩家选的 > 只连着一台可用的就是它 > nil（只出 APK，不装）。"" = 玩家选了「不装」
    var androidPhone: String? {
        if let pick = androidPhoneChoice { return pick.isEmpty ? nil : pick }
        let ready = androidPhones.filter { ($0["state"] as? String) == "device" }
        return ready.count == 1 ? ready[0]["serial"] as? String : nil
    }
}
