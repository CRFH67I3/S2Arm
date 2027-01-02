// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import Foundation
import NXModel
import S2ArmAppleAdapter

/// 0.6.0 iPhone 总控台（通用壳开关后面，《0.6.0 极简流程》界面一节「iPhone 总控台」）：游戏库首位固定「S2Arm」卡，选中它就是这台手机的总控台。
///   不加门、不加锁：要手机的按钮只在没连时灰并就近写原因，其余都能点。
extension S2ArmLauncherModel {
    /// 首位卡的选中号（不是游戏号，永远排第一、不能删不能挪、不算进游戏数）
    static let consoleID = "s2arm.console"
    var consoleSelected: Bool { selectedID == Self.consoleID }

    /// 选中首位的总控台；刚选中时现查一次连着的手机（几秒）
    func selectConsole() {
        guard !consoleSelected else { return }
        selectedID = Self.consoleID
        refreshPhoneOverview(probe: true)
    }

    func refreshPhoneOverview(probe: Bool = false) {
        backgroundReads += 1
        Task { await loadPhoneOverview(probe: probe); backgroundReads -= 1 }
    }

    /// 页顶切换器的一项：iPhone、安卓手机、Apple TV 排在同一张单子里
    enum ConsoleDevice: Equatable {
        case iphone(String), android(String), appleTV(String)
        var key: String { switch self { case .iphone(let id): return "ios:" + id; case .android(let id): return "android:" + id; case .appleTV(let id): return "tv:" + id } }
        init?(key: String) {
            if key.hasPrefix("ios:") { self = .iphone(String(key.dropFirst(4))) }
            else if key.hasPrefix("android:") { self = .android(String(key.dropFirst(8))) }
            else if key.hasPrefix("tv:") { self = .appleTV(String(key.dropFirst(3))) }
            else { return nil }
        }
    }

    /// 此刻页顶写着的那台
    var consoleCurrent: ConsoleDevice? {
        if consoleShowsTV { return (consoleTV?["id"] as? String).map(ConsoleDevice.appleTV) }
        if consoleShowsAndroid { return (consoleAndroidPhone?["serial"] as? String).map(ConsoleDevice.android) }
        return consolePhone.map { .iphone($0.device) }
    }

    func switchConsole(to device: ConsoleDevice) {
        guard device != consoleCurrent else { return }
        consoleArrived = nil   // 玩家自己选的为准
        switch device {
        case .iphone(let id):   // 换了一台：现查它装了哪些 S2Arm
            consolePlatform = .iphone
            if id != consolePhone?.device { consoleSelection = []; consoleSeeded = [] }   // 上一台 iPhone 勾的不带到这一台；只是从 Android 切回来就留着
            consoleDevice = id; consoleChooseError = nil
            seedConsoleSelection(); refreshPhoneOverview(probe: true)
        case .android(let serial):
            consolePlatform = .android
            androidPhoneChoice = serial
        case .appleTV(let id):
            if id != consoleTV?["id"] as? String { consoleTVSelection = []; tvBackupFailure = nil }
            consolePlatform = .appleTV
            consoleTVChoice = id
        }
    }

    /// App 起来后开始看数据线插拔（可以重复叫）
    public func watchPhones() {
        guard phoneUSB == nil else { return }
        let watch = PhoneUSBWatch(); phoneUSB = watch
        watch.start { [weak self] kind, attached in MainActor.assumeIsolated { self?.phoneCable(kind, attached: attached) } }
    }

    /// 插上哪种手机，总控台就换到哪种；拔掉正在看的那种，回到按连着谁判断。
    ///   刚插上时手机还没准备好（要点「信任」/「允许调试」），隔一阵再读几次。总控台、签署管理都没开着时只记下来，点进去那次现查再换
    func phoneCable(_ kind: ConsolePlatform, attached: Bool, waits: [Double] = [1.2, 3, 5, 8, 12]) {
        if attached { consoleArrived = kind } else {
            if consoleArrived == kind { consoleArrived = nil }
            if consolePlatform == kind { consolePlatform = nil }
        }
        consoleArrivalTask?.cancel()
        guard consoleSelected || signingFor != nil else { return }
        consoleArrivalTask = Task { [weak self] in
            for wait in waits {
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !Task.isCancelled else { return }
                if self.phoneBusy { continue }   // 手机作业正用着连接，不插进去读
                await self.loadPhoneOverview(probe: true)
                if self.consoleArrived == nil { return }
            }
        }
    }

    /// 现查读完：刚插上的那种读出来了就换过去（正在更新 iPhone 时不换页）。安卓还没允许调试时先换过去写着「待允许」，留着记号接着读
    private func settleArrival(online: Set<String>, serials: Set<String>) {
        guard let kind = consoleArrived else { return }
        switch kind {
        case .iphone:
            let now = Self.onlinePhones(phoneOverview)
            guard !now.isEmpty else { return }
            if !consoleUpdating { consolePlatform = .iphone; if let new = now.first(where: { !online.contains($0) }) { consoleDevice = new; seedConsoleSelection() } }
            consoleArrived = nil
        case .android:
            guard !consoleAndroidPhones.isEmpty else { return }
            if !consoleUpdating {
                consolePlatform = .android
                if let new = consoleAndroidPhones.compactMap({ $0["serial"] as? String }).first(where: { !serials.contains($0) }) { androidPhoneChoice = new }
            }
            if consoleAndroidSerial != nil { consoleArrived = nil }
        case .appleTV: consoleArrived = nil   // 电视不用数据线
        }
    }

    private static func onlinePhones(_ o: PhoneOverview?) -> [String] {
        (o?.phones ?? []).filter { if case .some(.some) = $0.online { return true }; return false }.map(\.device)
    }

    /// 页顶「刷新」：连着的 iPhone 和安卓手机一起重读。玩家自己点的，本机没有 adb 也问安卓
    func refreshConsoleDevices() {
        guard !consoleRefreshing else { return }
        consoleRefreshing = true; backgroundReads += 1
        Task { await loadPhoneOverview(probe: true, android: true); consoleRefreshing = false; backgroundReads -= 1 }
    }

    /// `android`：安卓手机一定一起问；不给 = 本机已经有 adb 才问（不触发下载）
    func loadPhoneOverview(probe: Bool, android: Bool = false) async {
        let online = Set(Self.onlinePhones(phoneOverview)), serials = Set(consoleAndroidPhones.compactMap { $0["serial"] as? String })
        // 读不到不弹框（首位卡是附带的入口），但不吞：记日志，保持上次的值
        do {
            let o = try await provider.phoneOverview(probe: probe, device: consoleDevice)   // 带上总控台当前这台
            phoneOverview = o
            if let o, !o.phones.contains(where: { $0.device == consoleDevice }) { consoleDevice = nil }
            seedConsoleSelection()
        } catch { NSLog("S2Arm phoneOverview: %@", String(describing: error)) }
        if probe, android || consoleArrived == .android || adbPresent() { await refreshAndroidPhones(games: true) }   // 现查连着谁时安卓手机（adb）一起查：总控台有任一手机就出；没有 adb 不问（不触发下载）
        if probe { loadAppleTVs(); settleArrival(online: online, serials: serials) }
    }

    /// 介绍卡「连上 iPhone 开始」（11-19 自签走查结构 5：从连着的手机上实际装了什么出发）：先现查连着的手机（probe）；
    ///   查到手机上已有 S2Arm（别的工具装的 → 总控台「用别的工具装的」那套按钮；启动器装的 → 它自己的状态）就停在总控台，不装第二个；
    ///   什么都没装（或查不出）才接着原来的装机（安装 S2Arm）。只在玩家点了才 probe，启动时不多发
    func consoleIntroStart(language: String) {
        consolePlatform = .iphone   // 从安卓总控台点「连接 iPhone」：连上以后就看 iPhone
        Task {
            await loadPhoneOverview(probe: true)
            if let p = consolePhone, p.installedBy != nil { consoleDevice = p.device; return }
            updatePhone(acceptStale: false, repack: [], language: language, device: consolePhone?.device)
        }
    }

    /// 总控台一台手机上的按钮（界面和控制口 GET /state 的 phoneConsole 同一个来源；动作名同控制口 POST /console-action）
    enum ConsoleAction: String, CaseIterable {
        case installShell, updateShell, renewShell   // ① 启动器装的：安装 / 更新 / 续签 S2Arm（同一颗按钮随状态变）
        case exportShellIpa                          // ① 别的工具装的：导出通用 S2Arm.ipa（玩家拿去用原来的工具签、覆盖装新版）
        case handOverIdentity                        // ① 把签名身份交给手机（作业 phoneIdentity）
        case updateSelected                          // ② 启动器装的：更新所选（作业 pushSelected）
        case pushS2arm                               // ② 别的工具装的：把所选推到 iPhone（同一单 pushSelected，作业层推未签名 .s2arm、手机自己签）
        case exportS2arm                             // ② 别的工具装的：导出所选的 .s2arm
        case chooseApp                               // ① 同一台手机上装着不止一个 S2Arm：选用哪一个（作业 phoneChooseApp）；选过了也能「换一个」
    }

    /// 这台手机显示哪些按钮。别的工具装的：按作业给的 actions（认不得的丢掉；作业没给按四个缺省），绝不出安装 / 续签 / 更新 S2Arm——
    ///   同一个 Apple ID 在另一台电脑上装的（sameAccount，#2461）例外：作业给了「更新 S2Arm」就出；
    ///   其余：① 安装 / 更新 / 续签 一颗 + 交签名身份，② 更新所选
    ///   装着不止一个、玩家还没选（needsChoice）：只出「选用哪个 S2Arm」；选过了、候选不止一个：末尾加「换一个」
    func consoleActions(_ p: PhoneOverview.Phone) -> [ConsoleAction] {
        if p.needsChoice { return [.chooseApp] }
        let change: [ConsoleAction] = p.candidates.count > 1 ? [.chooseApp] : []
        if p.installedBy == .external {
            var shell: Set<ConsoleAction> = [.installShell, .updateShell, .renewShell, .updateSelected, .chooseApp]
            if p.sameAccount { shell.remove(.updateShell) }
            let given = p.actions.compactMap(ConsoleAction.init).filter { !shell.contains($0) }
            return (given.isEmpty ? [.exportShellIpa, .pushS2arm, .exportS2arm, .handOverIdentity] : given) + change
        }
        // 还没装 S2Arm：只给「安装 S2Arm」——交签名身份要手机上先有 S2Arm，列出来新手会以为要先点它。
        //   已装着启动器装的独立 App（apps 非空）再加「更新所选」：独立 App 推送不要通用壳（作业 push_selected 所选全是独立 App 时走 phone_for），
        //   显式描述文件的玩家靠它一次推多款、每款保留原包名（#2714 D-A538，12-18；Windows 同款没装 S2Arm 也出更新所选）
        if !p.installed { return [.installShell] + (p.apps.isEmpty ? [] : [.updateSelected]) + change }
        return [!p.shellCurrent ? .updateShell : .renewShell, .handOverIdentity, .updateSelected] + change
    }

    /// 候选下面那行小字：启动器装的写「S2Arm 启动器安装」，别的写名字或包名（分得出同一种工具装的两个）；后面是团队
    static func candidateNote(_ c: PhoneOverview.Candidate, _ loc: Localizer) -> String {
        let launcher = c.source == .here || c.source == .elsewhere
        return [launcher ? loc.t("console.choose.launcher") : c.displayName ?? c.bundleId, teamText(c.team, loc)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 现在用的那个 S2Arm 是哪来的；判不出是谁装的为 nil
    static func source(of phone: PhoneOverview.Phone) -> PhoneOverview.Source? {
        phone.candidates.first { $0.bundleId == phone.bundleId }?.source ?? phone.installedBy.map { .init(bundleId: phone.bundleId, mine: $0 == .launcher) }
    }

    /// 总控台「签署管理」那行小字：现在用的 S2Arm 是怎么装的。签署方式、团队名和证书到期日只有这台电脑装的才对得上
    static func consoleSigningNote(_ phone: PhoneOverview.Phone, _ loc: Localizer) -> String? {
        guard phone.installed, let source = source(of: phone) else { return phone.signing.map { signingSummary($0, loc) } }
        let own = phone.signing.flatMap { source == .here && $0.mode == phone.signMode ? signingSummary($0, loc, named: false) : nil } ?? ""
        let team = source == .here ? own : teamText(phone.candidates.first { $0.bundleId == phone.bundleId }?.team ?? "", loc)
        return [loc.t(installedKey(source, mode: phone.signMode)), team].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// 小字下面那行绿字：装着不止一个 S2Arm 时，写现在用的是哪个（和选项卡同一个名字）、共几个；只装一个为空
    static func consoleUsing(_ phone: PhoneOverview.Phone, _ loc: Localizer) -> String {
        guard phone.installed, phone.candidates.count > 1, let source = source(of: phone) else { return "" }
        return loc.t("console.choose.using").replacingOccurrences(of: "{0}", with: loc.t("console.choose." + source.rawValue)) + " · "
            + loc.t("sign.installed.many").replacingOccurrences(of: "{0}", with: "\(phone.candidates.count)")
    }
    private static func teamText(_ team: String, _ loc: Localizer) -> String {
        team.isEmpty ? "" : BackendText.launcherText("console.choose.team", language: loc.lang.sharedCode).replacingOccurrences(of: "{0}", with: team)
    }

    /// 手机上那个 S2Arm 是怎么装的（文案键）：总控台「签署管理」的小字和签署管理的清单共用
    static func installedKey(_ source: PhoneOverview.Source, mode: PhoneOverview.SignMode?) -> String {
        switch source {
        case .here: return mode == .devCert ? "sign.app.cert" : "sign.app.appleId"
        case .elsewhere: return "sign.app.elsewhere"
        case .liveContainer: return "sign.app.liveContainer"
        case .tools: return "sign.app.tools"
        }
    }

    /// 总览里那台的签署方式；选用 LiveContainer 里的时总览写的是自签，外面那几个照这台自己的设置
    static func signMode(_ phone: PhoneOverview.Phone?) -> PhoneOverview.SignMode? {
        phone.flatMap { source(of: $0) == .liveContainer ? $0.signing?.mode ?? $0.signMode : $0.signMode }
    }
    /// 这个 S2Arm 里有几款游戏；不知道为空
    static func gamesText(_ count: Int?, _ loc: Localizer) -> String {
        count.map { loc.t($0 == 1 ? "sign.app.game" : "sign.app.games").replacingOccurrences(of: "{0}", with: "\($0)") } ?? ""
    }

    /// 「选用哪个 S2Arm」：作业 phoneChooseApp 核对它确在这台手机上后记进设备记录；成没成都重新现查总览（选的已不在 → 列表跟着变）。
    ///   选成了、这台手机有推送因「还没选」停着（pushChoice）：接着重推那一次（同一台、同样的游戏）
    func chooseApp(device: String, bundleId: String) {
        guard consoleChoosing == nil else { return }
        consoleChoosing = bundleId; consoleChooseError = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            var retry: (() -> Void)?
            do {
                try await self.provider.phoneChooseApp(device: device, bundleId: bundleId)
                if let p = self.pushChoice, p.device == device { retry = p.retry; self.pushChoice = nil }
            } catch { self.consoleChooseError = error.localizedDescription }
            self.consoleChoosing = nil
            await self.loadPhoneOverview(probe: true)
            retry?()
        }
    }

    /// 推送停在「装着不止一个 S2Arm、还没选」（phone_app_choice_required）时失败页就地列的候选（作业诊断 facts，install.owner_for_push），
    ///   retry = 选好后重推的那一次（推单款 / 更新所选，同样的参数）
    struct PushChoice {
        let device: String
        let candidates: [PhoneOverview.Candidate]
        let retry: () -> Void
    }

    /// 推送失败：是「还没选」就记下候选与重推（失败页据此列候选）；别的失败清掉
    func notePushChoice(_ f: JobFailure, retry: @escaping () -> Void) {
        pushChoice = PhoneOverview.choiceFacts(f.outcome.diagnostics).map { PushChoice(device: $0.device, candidates: $0.candidates, retry: retry) }
    }

    /// 点总控台按钮（界面和控制口走这同一个函数）。ids：推 / 导出哪几款（控制口可给；不给 = 总控台勾选的、按游戏库顺序）。→ 没做的原因（nil = 已发起）
    @discardableResult
    ///   bundleId：chooseApp 选哪一个（必须是这台手机的候选之一）
    func runConsoleAction(_ a: ConsoleAction, device: String, ids: [String]? = nil, bundleId: String? = nil, language: String) -> String? {
        let order = ids?.map { $0.uppercased() } ?? games.filter { consoleSelection.contains($0.id.uppercased()) }.map { $0.id.uppercased() }
        switch a {
        case .installShell, .updateShell, .renewShell:
            updatePhone(acceptStale: false, repack: [], language: language, device: device)
        case .exportShellIpa:
            updatePhone(acceptStale: false, repack: [], language: language, mode: "export")
        case .handOverIdentity:
            phoneIdentity(device: device)
        case .updateSelected, .pushS2arm:
            if order.isEmpty { return "没选游戏" }
            if consoleUpdating { return "正在更新所选" }
            updateSelected(ids: order, device: device)
        case .exportS2arm:
            let picked = order.compactMap { id in games.first { $0.id.uppercased() == id } }
            if picked.isEmpty { return "没选游戏" }
            picked.forEach(exportSelfSign)
        case .chooseApp:
            let cands = phoneOverview?.phones.first { $0.device == device }?.candidates ?? []
            guard let bid = bundleId, cands.contains(where: { $0.bundleId == bid }) else {
                return "bundleId 不在这台手机的候选里（此刻有：\(cands.map(\.bundleId).joined(separator: " / "))）"
            }
            if consoleChoosing != nil { return "正在记下上一次的选择" }
            chooseApp(device: device, bundleId: bid)
        }
        return nil
    }

    /// 总控台当前这台：选过的那台；没选过 → 连着的那台 → 最近同步过的那台
    var consolePhone: PhoneOverview.Phone? {
        guard let phones = phoneOverview?.phones, !phones.isEmpty else { return nil }
        if let d = consoleDevice, let p = phones.first(where: { $0.device == d }) { return p }
        if let p = phones.first(where: { if case .some(.some) = $0.online { return true }; return false }) { return p }
        return phones.max { ($0.lastSeen ?? .distantPast) < ($1.lastSeen ?? .distantPast) }
    }

    /// 首位卡状态行（流程稿表格，自上而下取第一条成立的）
    enum ConsoleStatus: Equatable {
        case introduce                       // 从没装过、也没连过：「在 iPhone 上玩」介绍卡
        case updating(done: Int, total: Int) // 正在更新所选
        case notConnected(lastSeen: Date?)   // 问过 USB、没连
        case chooseApp                       // 装着不止一个 S2Arm、玩家还没选用哪一个
        case externalApp                     // 手机上的 S2Arm 是别的工具（AltStore / SideStore…）装的：没有我们的签名时刻与壳号，不判没装 / 有新版 / 到期
        case sameAccountApp                  // 同一个 Apple ID 在另一台电脑上用启动器装的（#2461）：这台没有它的签名记录，点「更新 S2Arm」原地覆盖
        case notInstalled
        case appOutdated
        case expired
        case expiring(days: Int)             // ≤ 2 天
        case suggested(count: Int)
        case ok(days: Int?)                  // 还剩约 N 天（证书用户没有估值时 nil）
    }

    func consoleStatus(now: Date = Date()) -> ConsoleStatus {
        guard let p = consolePhone else { return .introduce }
        if consoleUpdating { let p = consoleProgress; return .updating(done: p.done, total: p.total) }
        if case .some(.none) = p.online { return .notConnected(lastSeen: p.lastSeen) }
        if p.needsChoice { return .chooseApp }
        if p.installedBy == .external { return p.sameAccount ? .sameAccountApp : .externalApp }
        if !p.installed { return .notInstalled }
        if !p.shellCurrent { return .appOutdated }
        let days = p.expiresAtEstimate.map { Self.daysLeft(until: $0, now: now) }
        if let d = days, d <= 0 { return .expired }
        if let d = days, d <= 2 { return .expiring(days: d) }
        let n = p.games.filter { $0.state == .suggested }.count
        if n > 0 { return .suggested(count: n) }
        return .ok(days: days)
    }

    /// 签名快到期（3 天以内）或已到期：写到它的地方都用提醒色
    static func signingDue(_ end: Date?, now: Date = Date()) -> Bool { end.map { daysLeft(until: $0, now: now) <= 3 } ?? false }

    /// 还剩几天（不足一天按一天，过了就是 0）：到期时刻本来就是估的，界面写「约」
    static func daysLeft(until end: Date, now: Date) -> Int {
        let s = end.timeIntervalSince(now)
        return s <= 0 ? 0 : Int((s / 86_400).rounded(.up))
    }

    /// 这款在当前这台上的状态（② 一行）；表里没有的款按没推过
    func consoleGame(_ game: GameSummary) -> PhoneOverview.Game {
        consolePhone?.games.first { $0.gameId == game.id.uppercased() }
            ?? PhoneOverview.Game(gameId: game.id.uppercased(),
                                  state: consolePhone?.bundleId.hasPrefix("lc:") == true ? .unknown : .notPushed,
                                  reasons: [], dataOnComputer: nil)
    }

    /// 建议更新的默认勾上（每次读到新总览时补勾新出现的建议更新款；玩家取消的不重勾，直到它的状态变了）
    func seedConsoleSelection() {
        let suggested = Set(consolePhone?.games.filter { $0.state == .suggested }.map(\.gameId) ?? [])
        consoleSelection.formUnion(suggested.subtracting(consoleSeeded))
        consoleSeeded = suggested
    }

    /// 「更新所选」正在跑（作业 pushSelected 占着手机槽）
    ///   只认总控台正在看的这台：切到别台时不把进度写到别台上
    var consoleUpdating: Bool { phoneBusy && phoneSession?.kind == .pushSelected && (phoneSession?.device).map { $0.id == consolePhone?.device } ?? true }

    /// 这台上「更新所选」还没了结的几款（游戏号大写）：排着、正在传、没传成。没传成的留到下次传成
    func consolePushes() -> [String: LauncherTask] {
        guard let device = consolePhone?.device else { return [:] }
        var out: [String: LauncherTask] = [:]
        for t in tasks where t.kind == .pushSelected && t.device?.id == device && (t.state.live || t.state == .failed) {
            guard let id = t.gameID?.uppercased() else { continue }
            if out[id] == nil || t.state.live { out[id] = t }
        }
        return out
    }
    /// 做完这台接着更新哪台
    var consoleNextDevice: String? {
        phoneQueue.first { $0.kind == .pushSelected && $0.device?.id != phoneSession?.device?.id }?.device?.name
    }
    /// 这一轮推到第几款 / 共几款（作业每款 begin(i, n)）
    var consoleProgress: (done: Int, total: Int) {
        guard consoleUpdating, let session = phoneSession else { return (0, 0) }
        if !session.pushes.isEmpty { return (session.pushes.filter { $0.state != .queued && $0.state != .running }.count, session.pushes.count) }
        guard let i = session.progress.index, let n = session.progress.count else { return (0, 0) }
        return (max(i - 1, 0), n)
    }

    /// 「更新所选」：一单作业 pushSelected 按游戏库顺序推总控台这台（作业层一款失败接着推下一款，做不下去的才整轮停）。
    /// ids / device 给了就推这几款到那台（「更新 S2Arm」成功页「更新这 N 款」：刚装好 App 的那台上的 0.5.x 老款）
    func updateSelected(resume: Bool = false, ids: [String]? = nil, device: String? = nil) {
        guard let device = device ?? consolePhone?.device else { return }
        // 这台上已经排着、正在传的不再排第二次
        let waiting = Set(tasks.filter { $0.kind == .pushSelected && $0.device?.id == device && $0.state.live }.compactMap { $0.gameID?.uppercased() })
        let order = (ids ?? games.filter { consoleSelection.contains($0.id.uppercased()) }.map { $0.id.uppercased() }
            .filter { !deleting($0) }).filter { !waiting.contains($0.uppercased()) }
        guard resume || !order.isEmpty else { return }
        guard !phoneBusy else { 
            phoneQueue.append(QueuedPhone(gameID: nil, kind: .pushSelected, device: taskDevice(device), pushes: pushItems(order)) { [weak self] in self?.updateSelected(resume: resume, ids: order, device: device) }); return
        }
        consolePushing = nil
        lastPushSelectedDevice = device
        var session = JobSession(kind: .pushSelected, gameID: nil, name: BackendText.launcherText("console.updateSelected", language: dynamicLanguage)
            .replacingOccurrences(of: "{0}", with: "\(order.count)"))
        session.device = taskDevice(device); session.pushes = pushItems(order)
        start(session) { [weak self] sink in
            let watch = EventSink { ev in
                if let cur = ev.fields["current"] as? String { Task { @MainActor in self?.consolePushing = cur.uppercased() } }
                sink.emit(ev)
            }
            defer { Task { @MainActor in self?.consolePushing = nil; self?.refreshPhoneOverview() } }
            do {
                _ = try await self?.provider.pushSelected(gameIds: order, device: device, resume: resume, events: watch)
                if self?.consolePhone?.device == device { self?.consoleSelection.subtract(order) }   // 看着别台时不动那边的勾选。都更新好了：不再勾着，按钮不会还写「更新所选 N 款」
            }
            catch let f as JobFailure {   // 装着不止一个 S2Arm、还没选：失败页就地列候选，选好重推这一轮
                self?.notePushChoice(f) { [weak self] in self?.updateSelected(resume: resume, ids: order, device: device) }
                throw f
            }
            return nil
        }
    }

    /// 「把签名身份交给手机」：作业 phoneIdentity 把这台电脑的签名身份交给总控台这台手机上的 S2Arm（别的工具装的团队对得上也交），
    ///   以后手机上自己签导入的游戏包。成功记下 delivered（完成提示分「交好了」/「已经有了」）；失败走手机作业的失败页（PhoneJobPanel）
    ///   bundleId：交给哪个 S2Arm（不给 = 选用的那个）；account：一定用这个 Apple ID 的证书
    func phoneIdentity(device: String? = nil, bundleId: String? = nil, account: String? = nil, force: Bool = false) {
        guard let device = device ?? consolePhone?.device else { return }
        guard !phoneBusy else { 
            phoneQueue.append(QueuedPhone(gameID: nil, kind: .phoneIdentity, name: "S2Arm", device: taskDevice(device)) { [weak self] in self?.phoneIdentity(device: device, bundleId: bundleId, account: account, force: force) }); return
        }
        identityDelivered = nil
        var session = JobSession(kind: .phoneIdentity, gameID: nil, name: BackendText.launcherText("phone.title.phoneIdentity", language: dynamicLanguage))
        session.device = taskDevice(device); session.app = bundleId; session.account = account
        start(session) { [weak self] sink in
            let r = try await self?.provider.phoneIdentity(device: device, bundleId: bundleId, account: account, force: force, events: sink)
            self?.identityDelivered = r?.delivered
            return nil
        }
    }

    /// 「更新所选」失败页的「重试」（#1756）：同一台续推（作业层 resume：只推上一轮没推成的）
    func retryUpdateSelected() {
        guard let device = lastPushSelectedDevice else { return }
        updateSelected(resume: true, device: device)
    }

    /// 「停下」：取消这一单（作业层推完的留着；没推完的那款下次续推）
    func stopUpdateSelected() { if consoleUpdating { stopPhone() } }

    var dynamicLanguage: String { provider.client.environment.uiLanguage.flatMap { $0.isEmpty ? nil : $0 } ?? "zh-Hans" }

    /// 顶栏「更新手机 S2Arm」：到总控台、切到要更新的那台。失败的红点留着
    func openConsoleForUpdate() {
        consoleDevice = phoneUpdate?.device ?? consoleDevice
        consolePlatform = .iphone
        Task {
            if phoneOverview == nil { await loadPhoneOverview(probe: false) }   // 还没读到就先读；读不到也进总控台，由那里连手机
            if phoneOverview == nil { phoneOverview = PhoneOverview(phones: []) }
            goToLibrary()
            batchShown = false
            selectedID = Self.consoleID
        }
    }

    /// 直接到总控台（选中首位卡）
    func openConsoleFromTopBar() {
        consolePlatform = .iphone
        goToLibrary()
        selectedID = Self.consoleID
    }
}
