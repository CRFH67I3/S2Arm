// S2Arm（不是上游文件）：出安卓包 + 装到已连接的安卓手机（开关后，缺省开，S2A_ANDROID_EXPORT=0 关）。作业层 pack/jobs/android_export.py：
// androidDevices（开关开没开 + adb 列出的手机）、android（出包，请求带 installSerial 就接着装）；出包走同一个 export 编排。
import Foundation
import S2ArmAppleAdapter

extension S2ArmLauncherModel {
    /// 问一次作业层：安卓出包开没开（开关只在后端读）、连着哪些手机；选过的那台不在了就清掉选择
    /// games：每台再列装了哪些游戏（只总控台要；出包页、批量页不带，省得每次都去列每台手机的游戏）
    func loadAndroidPhones(games: Bool = false) {
        backgroundReads += 1
        Task { @MainActor [weak self] in await self?.refreshAndroidPhones(games: games); self?.backgroundReads -= 1 }
    }

    /// 本机已经有 adb 了没有，不下载：同作业层 android_export.find_adb 的找法——~/.s2arm/android/platform-tools/adb、
    ///   ANDROID_HOME / ANDROID_SDK_ROOT / ~/Library/Android/sdk 下的 platform-tools/adb、PATH 上的 adb
    static func localADB(environment: [String: String] = ProcessInfo.processInfo.environment,
                         home: String = NSHomeDirectory(), exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> Bool {
        let roots = [home + "/.s2arm/android", environment["ANDROID_HOME"], environment["ANDROID_SDK_ROOT"], home + "/Library/Android/sdk"]
            .compactMap { $0 }.filter { !$0.isEmpty }.map { $0 + "/platform-tools/adb" }
        let path = (environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/adb" }
        return (roots + path).contains(where: exists)
    }

    func refreshAndroidPhones(games: Bool = false) async {
        // 探测失败（没网下不到 adb、adb devices 报错）：安卓卡照常开着、手机列表清空（那一行显示「没连手机，不连也能出两个文件」，刷新可重试）；
        //   只有作业层明说 enabled = false（S2A_ANDROID_EXPORT=0）才关。出两个文件用不到 adb，不能因为 adb 拿不到就把安卓卡锁成「即将推出」
        guard let result = try? await provider.androidDevices(games: games) else { androidPhones = []; return }
        let on = result["enabled"] as? Bool != false
        ExportPlatform.androidEnabled = on
        androidEnabled = on
        var rows = result["devices"] as? [[String: Any]] ?? []
        if !games {   // 这次没要已装游戏（出包页 / 批量页刷新）：还连着的那台留着总控台上次读到的，不因为刷新手机列表就变成「看不到」
            let before = Dictionary(androidPhones.compactMap { r in (r["serial"] as? String).map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
            rows = rows.map { r in
                guard let serial = r["serial"] as? String, let old = before[serial]?["games"] else { return r }
                return r.merging(["games": old]) { a, _ in a }
            }
        }
        androidPhones = rows
        if let pick = androidPhoneChoice, !rows.contains(where: { ($0["serial"] as? String) == pick }) { androidPhoneChoice = nil }
    }

    /// 只出这几款的安卓包（导出确认页「出安卓包」、总控台「推到这台安卓手机」）：不看出包页勾的平台，一款一单按出包队列排；
    ///   serial = 出好推到哪台（nil = 只出两个文件；作业层判两件套没变就只推不重出）。返回每款挡住的原因（没挡的不列）
    @discardableResult
    func exportAndroidOnly(_ ids: [String], serial: String?, keep: Bool? = nil) -> [String: ExportBlocker] {
        var blocked: [String: ExportBlocker] = [:]
        for id in ids {
            guard let game = games.first(where: { $0.id.uppercased() == id.uppercased() }) else { continue }
            if let b = export(game, platforms: [.android], androidSerial: serial ?? "", androidKeep: keep) { blocked[game.id] = b }
        }
        // 原件不在：同导出 iPhone（runExportPlan），带去出包页看原因
        if let id = ids.compactMap({ id in blocked.first { $0.key.uppercased() == id.uppercased() } }).first(where: { if case .originals = $0.value { return true }; return false })?.key {
            exportFor = id
        }
        return blocked
    }

    /// 总控台里的安卓手机：adb 认出的（任何状态都算，没允许调试的也列出来）；安卓出包关着（S2A_ANDROID_EXPORT=0）不算
    var consoleAndroidPhones: [[String: Any]] { androidEnabled ? androidPhones : [] }
    /// 总控台出不出：有 iPhone 总览（作业 phoneOverview 回了）或 adb 认出了安卓手机，任一就出——只有安卓手机的玩家也看得到自己的手机
    var consoleShown: Bool { phoneOverview != nil || !consoleAndroidPhones.isEmpty || !appleTVs.isEmpty }
    enum ConsolePlatform { case iphone, android, appleTV }
    /// 总控台这一页给安卓还是 iPhone：玩家在页顶切过就照切的；没切过 → 只连着安卓时给安卓（记住的 iPhone 都问过、没连也算没连），其余给 iPhone。
    ///   正在更新 iPhone 时不自己换页（中途掉线也留在进度那页）
    var consoleShowsAndroid: Bool {
        guard !consoleAndroidPhones.isEmpty, !consoleShowsTV else { return false }
        guard consolePhone != nil else { return true }
        if let consolePlatform { return consolePlatform == .android }
        return !consoleUpdating && (phoneOverview?.phones ?? []).allSatisfy { if case .some(.none) = $0.online { return true }; return false }
    }
    /// 总控台这台安卓手机：选了推到哪台就是哪台 > 能用的第一台 > 列表第一台（还没允许调试的）
    var consoleAndroidPhone: [String: Any]? {
        let phones = consoleAndroidPhones
        if let serial = androidPhone, let row = phones.first(where: { $0["serial"] as? String == serial }) { return row }
        return phones.first(where: Self.androidUsable) ?? phones.first
    }
    static func androidUsable(_ row: [String: Any]) -> Bool { row["state"] as? String == "device" }
    /// 总控台推给哪台：就是页顶写着的那台；还没允许调试的推不了 → nil
    var consoleAndroidSerial: String? { consoleAndroidPhone.flatMap { Self.androidUsable($0) ? $0["serial"] as? String : nil } }
    /// adb 用无线调试连着的：序列号是「地址:端口」或 mDNS 名
    static func androidWireless(_ row: [String: Any]) -> Bool {
        let serial = row["serial"] as? String ?? ""
        return serial.contains(":") || serial.contains("._adb")
    }
    static func androidPhoneName(_ row: [String: Any]) -> String {
        (row["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? row["serial"] as? String ?? ""
    }
    /// 一款游戏在这台手机上的状态。作业层比的是手机上的包和游戏库里留着的那份：same = 同一份，old = 同一份但那份已经过时（androidState），
    ///   changed = 不是同一份（分不出哪个新），present = 装着但游戏库里没有可比的，notSent = 没装；nil = 读不到这台装了什么（不写，不猜）
    enum AndroidGameState { case same, old, changed, present, notSent }
    func androidState(_ game: GameSummary, installed: [AndroidInstalledGame]?) -> AndroidGameState? {
        let state = Self.androidGameState(game.id, installed: installed)
        return state == .same && androidStale(game) != nil ? .old : state
    }
    static func androidGameState(_ gameID: String, installed: [AndroidInstalledGame]?) -> AndroidGameState? {
        guard let installed else { return nil }
        guard let g = installed.first(where: { $0.gameId == gameID.uppercased() }) else { return .notSent }
        return g.matchesLibrary.map { $0 ? .same : .changed } ?? .present
    }
    /// 安卓手机上装着的一款（androidDevices 请求带 games: true 时每台的 games 一项）：名字、出包版本、和游戏库是否一致（库目录 android.update 为空 = 一致；没给 = nil）
    struct AndroidInstalledGame: Equatable { let gameId: String; let name: String; let packedBy: String; let matchesLibrary: Bool? }
    /// 这台安卓手机上装了哪些游戏。作业层没回 games（旧作业层不认 games 开关）→ nil，界面写一句「暂时看不到」，不猜、不拿出包记录充数
    static func androidInstalled(_ row: [String: Any]?) -> [AndroidInstalledGame]? {
        guard let list = row?["games"] as? [[String: Any]] else { return nil }
        return list.compactMap { g in
            guard let id = g["gameId"] as? String, !id.isEmpty else { return nil }
            // packedBy 是出包记录原样的 {packed_by_version, packed_by_build}（作业层 android_export，同 catalog android.packedBy），界面写版本字
            let packedBy = (g["packedBy"] as? [String: Any])?["packed_by_version"] as? String ?? ""
            return AndroidInstalledGame(gameId: id.uppercased(), name: g["name"] as? String ?? "", packedBy: packedBy,
                                        matchesLibrary: g["matchesLibrary"] as? Bool)
        }
    }

    /// 出好装到哪台：玩家选的 > 只连着一台可用的就是它 > nil（只出 APK，不装）。"" = 玩家选了「不装」
    var androidPhone: String? {
        if let pick = androidPhoneChoice { return pick.isEmpty ? nil : pick }
        let ready = androidPhones.filter { ($0["state"] as? String) == "device" }
        return ready.count == 1 ? ready[0]["serial"] as? String : nil
    }

    /// 详情区安卓按钮的状态：没出过安卓包、或安卓出包关着 → 不出；出过、catalog android.update 空 → 已是最新（照样能点，换一台手机再传）；有 → 加橙点
    func androidUpdateButton(_ game: GameSummary) -> UpdateButtonState {
        guard androidEnabled, game.androidReady else { return .hidden }
        return game.androidUpdate.isEmpty ? .upToDate : .update(game.androidUpdate)
    }

    /// 游戏页「出安卓包」（0.7.3）：安卓出包开着、这款还没出过安卓包 → 安卓那一格出「出安卓包」（点了同「更新这款」走 exportAndroid）；
    ///   出过以后同一格换成上面 androidUpdateButton 的三态（androidEntry）
    func androidFirstPack(_ game: GameSummary) -> Bool { androidEnabled && !game.androidReady }

    /// 游戏页安卓那一格（0.7.3）：「出安卓包」/ 安卓「更新这款」/「无需更新」占同一个固定位置（iPhone 那排下面单独一行），出过包以后只换文字和状态、不跳行
    enum AndroidEntry: Equatable { case hidden, firstPack, update([String]), upToDate }
    func androidEntry(_ game: GameSummary) -> AndroidEntry {
        if androidFirstPack(game) { return .firstPack }
        switch androidUpdateButton(game) {
        case .hidden: return .hidden
        case .upToDate: return .upToDate
        case .update(let codes): return .update(codes)
        }
    }

    /// android.update 的原因码里写给玩家看的那一项（只写第一项；文案键 home.android.tip.* / androidsheet.stale.*）；不认识的码不写句子
    static func androidStaleCode(_ codes: [String]) -> String? { codes.first { ["game", "launcher", "engine"].contains($0) } }

    /// 现有的包是不是该重新出、为什么：游戏或 S2Arm 变了按上面的码；都没变、但 S 级优化开关或横图和上次出包时不同 → settings；nil = 还是最新
    func androidStale(_ game: GameSummary) -> String? {
        guard game.androidReady else { return nil }
        if !game.androidUpdate.isEmpty { return Self.androidStaleCode(game.androidUpdate) }
        return game.androidBannerChanged || (game.androidSgrade.map { $0 != sgradeOn(game.id) } ?? false) ? "settings" : nil
    }

    /// 导出弹窗读手机：先列出手机，再补上每台装了哪些游戏（那一步要逐台读，慢）。不随弹窗关掉而取消——取消会当成读失败、清空手机列表
    func loadAndroidPhonesThenGames() {
        backgroundReads += 1
        Task { @MainActor [weak self] in
            await self?.refreshAndroidPhones()
            if self?.androidPhones.contains(where: Self.androidUsable) == true { await self?.refreshAndroidPhones(games: true) }
            self?.backgroundReads -= 1
        }
    }

    /// 出这款的安卓包、有手机就推过去：导出弹窗、控制口 /android-update 都走这一个（不各写一份）。
    ///   推不推按点下时现读的手机列表定（不读已装游戏，秒回）：不先读的话，刚打开启动器、开机那次带已装游戏的读取还没回来时点，
    ///   列表是空的，只出包不推（12-05 实测）。推给哪台照旧按 androidPhone（出包页选过就按选的，选「不装」就只出包）。
    ///   send = false：玩家在导出弹窗里没勾「传到手机」；folder：出好的两个文件再放一份到这个文件夹；
    ///   keep：弹窗里选的沿用现有 / 重新出包，nil = 没变就沿用。
    ///   现读期间这款的按钮置灰（androidUpdating），回这次推给哪台（nil = 没连手机 / 选了不装，只出包）
    @discardableResult
    func exportAndroid(_ id: String, send: Bool = true, folder: String? = nil, keep: Bool? = nil) async -> String? {
        androidUpdating.insert(id); defer { androidUpdating.remove(id) }
        await refreshAndroidPhones()
        let serial = send ? androidPhone : nil
        androidFolders[id.uppercased()] = folder   // 出好后再放一份到这里（endPlatform）
        exportAndroidOnly([id], serial: serial, keep: keep)
        return serial
    }
}
