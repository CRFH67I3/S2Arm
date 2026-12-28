// S2Arm（不是上游文件）：批量出包和安装。整个游戏库列成清单，每款勾平台 → 没出过的先出包，出好的直接装 →
// 一批共用一个存放位置 → 一款接一款地出；同一款的两个平台连着出，解包等平台无关阶段作业层本来就共用。
// 清单、状态和规则（下一个出谁、磁盘满暂停、继续 / 重试 / 取消、汇总）在共用后端 pack/jobs/batch.py，执行在 pack/jobs/export_plan.py（剃刀 H13），
// Windows 同一份；这里只发起作业、画状态。勾选规则在 BatchPicker.swift。
import Foundation
import S2ArmAppleAdapter

extension S2ArmLauncherModel {
    static func batchPlatform(_ p: ExportPlatform) -> String? { p == .ios ? "iphone" : p == .tvos ? "appletv" : p == .mac ? "mac" : p == .android ? "android" : nil }
    static func exportPlatform(_ p: String) -> ExportPlatform? { p == "iphone" ? .ios : p == "appletv" ? .tvos : p == "mac" ? .mac : p == "android" ? .android : nil }

    /// 后端批次里的各款（show 的 batch.items）
    var batchItems: [[String: Any]] { (batchState?["batch"] as? [String: Any])?["items"] as? [[String: Any]] ?? [] }
    var batchSummary: [String: Any] { batchState?["summary"] as? [String: Any] ?? [:] }
    var batchPaused: String? { (batchState?["batch"] as? [String: Any])?["paused"] as? String }
    /// 这批里还有平台排着 / 正在出的款：一局不开这几款（出到它时作业层要等这款的按款锁）
    var batchPendingIDs: Set<String> {
        Set(batchItems.filter { item in (item["results"] as? [String: [String: Any]] ?? [:]).values.contains { ["pending", "running"].contains($0["state"] as? String ?? "") } }
            .compactMap { $0["gameId"] as? String })
    }
    /// 这几款里有正在玩的那款：先不开始批量出 / 继续 / 重试（同一款不边玩边出包）。gid 不给 = 这批里还没出完的各款
    func batchHoldsPlay(_ ids: [String]? = nil) -> Bool {
        let unfinished = { self.batchItems.filter { item in (item["results"] as? [String: [String: Any]] ?? [:]).values.contains { $0["state"] as? String != "completed" } }
            .compactMap { $0["gameId"] as? String } }
        return (ids ?? unfinished()).contains { playHolds($0) }
    }
    /// 有批次、还有没出完的（还有平台没出的、取消的；暂停着时失败的也算，等「重试」）：库页顶部提示「上次还有 N 款没出完」（审计 P1-168）
    var batchUnfinished: Int {
        guard batchState != nil else { return 0 }
        return (batchSummary["pending"] as? Int ?? 0) + (batchSummary["cancelled"] as? Int ?? 0) + (batchPaused != nil ? batchSummary["failed"] as? Int ?? 0 : 0)
    }

    /// 重开启动器后说「上次停在第几款」（从 1 数）：被打断的那款（启动器退出时正在出、作业层重新排队并记 interrupted）；
    /// 没有被打断的就是第一款还有平台排着队的；都没有是 0（同 Windows BatchState.StoppedAt）
    var batchStoppedAt: Int {
        func first(_ hit: ([String: Any]) -> Bool) -> Int {
            for (n, item) in batchItems.enumerated() {
                let results = item["results"] as? [String: [String: Any]] ?? [:]
                if (item["platforms"] as? [String] ?? []).contains(where: { results[$0].map(hit) ?? false }) { return n + 1 }
            }
            return 0
        }
        let interrupted = first { $0["state"] as? String == "pending" && $0["interrupted"] as? Bool == true }
        return interrupted > 0 ? interrupted : first { ["pending", "running"].contains($0["state"] as? String ?? "") }
    }

    /// 还没选存放位置时用第一款的缺省位置；位置列表读到之后再补一次（第一次打开时还没读完，会是空的）
    func fillBatchLocation() {
        if batchLocation.isEmpty, let first = batchDraft.first.flatMap({ row in games.first { $0.id == row.id } }) { batchLocation = defaultLocation(for: first) }
    }

    /// 打开批量出包/安装：整个游戏库都列出来。`added` = 刚加入的几款，排最前面、先勾好出包页上次勾的平台；其余的只先勾可更新的。
    ///   页面开着时又加了游戏：玩家已经改过的勾留着
    func openBatch(_ added: [String] = [], unrecognized: [ImportSource] = []) {
        let kept = batchShown ? Dictionary(uniqueKeysWithValues: batchDraft.filter(\.touched).map { ($0.id, $0) }) : [:]
        let first = added.compactMap { id in games.first { $0.id == id } }
        let cells = batchCells()
        batchDraft = (first + games.filter { !added.contains($0.id) }).map { g in
            var row = kept[g.id] ?? BatchRow(id: g.id, name: g.name)
            row.problem = batchProblem(g)
            row.setOriginals(g.missingFiles, cells[g.id] ?? [:])
            if added.contains(g.id) { row.wanted = exportTargets.isEmpty ? [.ios] : Set(exportTargets) }
            return row
        }
        batchUnrecognized = unrecognized
        batchError = nil
        if !batchShown { batchRebuild = false; batchPhoneChoice = nil; batchTVChoice = nil; relocated = []; if relink?.running != true { relink = nil } }
        fillBatchLocation()
        seedBatch()
        exportFor = nil
        batchShown = true
        refreshUpdateHints()
        checkOriginals()
        Task { await refreshBatchPhones() }
    }

    /// 没动过的款按现在的状态重新勾（换设备、读到新的状态）
    func seedBatch() {
        let cells = batchCells()
        var rows = batchDraft
        for i in rows.indices { if let c = cells[rows[i].id] { rows[i].seed(c) } }
        if rows != batchDraft { batchDraft = rows }
    }

    /// 清单上有哪几栏
    var batchColumns: [ExportPlatform] { BatchRow.platforms.filter { $0 != .android || androidEnabled } }

    /// 每款每个平台现在什么样。设备状态读不到（没连上、没选）就当没装，不猜
    func batchCells() -> [String: [ExportPlatform: BatchCell]] {
        let phone = batchPhoneTarget.flatMap { t in exportPhones?.first { $0.device == t.key } }
        let onPhone = Dictionary((phone?.games ?? []).map { ($0.gameId, $0.state) }, uniquingKeysWith: { a, _ in a })
        let android = androidPhone, installed = Self.androidInstalled(androidPhones.first { $0["serial"] as? String == android })
        let tv = batchTVTarget
        let onTV = Dictionary((appleTVs.first { $0["id"] as? String == tv?.id }?["games"] as? [[String: Any]] ?? [])
            .compactMap { g in (g["gameId"] as? String).map { ($0.uppercased(), g["matchesLibrary"] as? Bool ?? false) } }, uniquingKeysWith: { a, _ in a })
        let packing = batchPacking()
        return Dictionary(games.map { g in
            let id = g.id.uppercased()
            var cells: [ExportPlatform: BatchCell] = [:]
            for p in batchColumns {
                var c = BatchCell(busy: packing[id]?.contains(p) == true)
                switch p {
                case .ios:
                    c.packed = g.iphoneReady; c.stale = c.packed && (!updateReasons(g).isEmpty || repackNoteNeeded(g)); c.device = phone != nil
                    c.current = onPhone[id] == .latest; c.old = onPhone[id] == .suggested
                case .tvos:
                    c.packed = g.appleTvReady; c.device = tv != nil
                    c.current = onTV[id] == true; c.old = onTV[id] == false
                case .android:
                    c.packed = g.androidReady; c.stale = androidStale(g) != nil; c.device = android != nil
                    let state = Self.androidGameState(id, installed: installed)
                    c.current = state == .same; c.old = state == .changed
                default:
                    c.packed = g.playable; c.current = g.playable; c.mac = true
                }
                cells[p] = c
            }
            return (g.id, cells)
        }, uniquingKeysWith: { a, _ in a })
    }

    /// 正在出、排着要出的平台（暂停着的批次不算：按了开始会接着出）
    func batchPacking() -> [String: Set<ExportPlatform>] {
        var out: [String: Set<ExportPlatform>] = [:]
        func add(_ id: String?, _ platforms: [ExportPlatform]) { if let id { out[id.uppercased(), default: []].formUnion(platforms) } }
        if mainBusy, let run = session?.export { add(session?.gameID, run.platforms.filter { run.outcomes[$0] == nil }) }
        for item in exportQueue { add(item.game.id, item.platforms) }
        if batchRunning || batchWaiting {
            for item in batchItems {
                let results = item["results"] as? [String: [String: Any]] ?? [:]
                add(item["gameId"] as? String, results.filter { ["pending", "running"].contains($0.value["state"] as? String ?? "") }.compactMap { Self.exportPlatform($0.key) })
            }
        }
        return out
    }

    /// 这一款现在整行都不能勾：正在删、正在玩
    func batchLocked(_ id: String) -> Bool { deleting(id) || playHolds(id) }

    /// 按开始：先把要出的接到批次后面，再排好要装的；不用出包的直接去装。做什么在任务页看
    func startBatch() {
        guard !batchStarting else { return }
        let cells = batchCells(), phone = batchPhoneTarget, tv = batchTVTarget, all = batchRebuild
        var items: [BatchItem] = [], installs: [(id: String, name: String, phone: Bool, tv: Bool, work: BatchWork)] = []
        for row in batchDraft where !batchLocked(row.id) {
            guard let c = cells[row.id] else { continue }
            let work = row.work(c, all: all)
            guard !work.isEmpty else { continue }
            var item = BatchItem(id: row.id, name: row.name, platforms: work.pack.compactMap(Self.batchPlatform))
            item.update = !all && work.pack.contains(.ios) && c[.ios]?.stale == true   // 要全部重做就不走只补变了的部分
            if work.install.contains(.android) {
                item.androidSerial = androidPhone ?? ""
                if !work.pack.contains(.android) { item.platforms.append("android"); item.androidPackage = "keep" }
            }
            if work.pack.contains(.android), c[.android]?.packed == true { item.androidPackage = "rebuild" }
            if !item.platforms.isEmpty { items.append(item) }
            installs.append((row.id, row.name, work.install.contains(.ios), work.install.contains(.tvos), work))
        }
        guard !installs.isEmpty else { return }
        batchStarting = true; batchError = nil
        Task {
            defer { batchStarting = false }
            if !items.isEmpty, let why = await addBatch(items) { batchError = why; return }
            for i in installs {
                if i.phone, let phone { installAfterPacking(i.id, phone, ready: !i.work.pack.contains(.ios)) }
                if i.tv, let tv { installAfterPacking(i.id, i.name, tv: tv, ready: !i.work.pack.contains(.tvos)) }
            }
            leaveBatch()
            launchBatch()
            pumpQueue()
            let first = installs[0]
            openTasks(tasks.first { $0.state.live && $0.gameID == first.id && ($0.page == .pack) == !first.work.pack.isEmpty }?.id)
        }
    }

    /// 总控台「更新所选」：还没出 Apple TV 包的先出，出好接着装；一款一件任务
    func updateAppleTV(_ ids: [String], device: TaskDevice) {
        let picked = ids.compactMap { id in games.first { $0.id.uppercased() == id.uppercased() } }.filter { tvTask($0.id, on: device.id)?.state.live != true }
        let packs = picked.filter { !$0.appleTvReady }
        consoleTVError = nil
        Task {
            if !packs.isEmpty, let why = await addBatch(packs.map { BatchItem(id: $0.id, name: $0.name, platforms: [Self.batchPlatform(.tvos)].compactMap { $0 }) }) {
                consoleTVError = why; return
            }
            for g in picked { installAfterPacking(g.id, g.name, tv: device, ready: g.appleTvReady) }
            consoleTVSelection.subtract(picked.map { $0.id.uppercased() })
            if !packs.isEmpty { launchBatch() }
            pumpQueue()
        }
    }

    /// iPhone / iPad：出好就装；`ready` = 包已经在，手机槽空了就装
    private func installAfterPacking(_ id: String, _ phone: ExportPlan.Device, ready: Bool) {
        var plan = exportAfterPack[id] ?? ExportPlan(sign: defaultExportSign(), devices: [])
        if !plan.devices.contains(where: { $0.key == phone.key }) { plan.devices.append(phone) }
        exportAfterPack[id] = plan
        if ready, !installAfterQueue.contains(id) { installAfterQueue.append(id) }
    }
    private func installAfterPacking(_ id: String, _ name: String, tv: TaskDevice, ready: Bool) {
        tvAfterPack.removeAll { $0.id == id && $0.device.id == tv.id }
        tvAfterPack.append(QueuedTVInstall(id: id, name: name, device: tv, ready: ready))
    }

    /// iPhone / iPad 那个下拉现在选的；没连着的也能选，装的时候接上就行。缺省 = 平时装的那台，它没连着就用连着的第一台
    var batchPhoneTarget: ExportPlan.Device? {
        let phones = exportPhones ?? [], online = phones.filter { ($0.online ?? nil) != nil }
        let wanted = batchPhoneChoice ?? (online.first { $0.device == installDeviceID } ?? online.first)?.device
        return phones.first { $0.device == wanted }.map { .init(key: $0.device, kind: $0.kind, name: $0.name) }
    }

    /// Apple TV 那个下拉现在选的；缺省 = 上次装过的，它不在线就用在线的第一台
    var batchTVTarget: TaskDevice? {
        let online = appleTVs.filter { $0["online"] as? Bool != false }.compactMap { $0["id"] as? String }
        let wanted = batchTVChoice ?? preferredAppleTV.flatMap { online.contains($0) ? $0 : nil } ?? online.first
        return appleTVs.first { $0["id"] as? String == wanted }.map {
            TaskDevice(id: wanted ?? "", name: ($0["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Apple TV", kind: "Apple TV")
        }
    }
    /// 选的那台电视上次是用免费团队装的
    var batchTVFree: Bool { appleTVs.first { $0["id"] as? String == batchTVTarget?.id }?["free"] as? Bool == true }

    /// 重新读三种设备和上面装了什么；读着的时候原来的列表留着
    func refreshBatchPhones() async {
        guard !batchReading else { return }
        batchReading = true; defer { batchReading = false }
        async let android: Void = refreshAndroidPhones(games: true)
        async let tvs = try? provider.appleTVDevices()
        do { exportPhones = try await provider.phoneOverview(probe: true)?.phones ?? [] }
        catch { exportPhones = exportPhones ?? []; NSLog("S2Arm batch phones: %@", String(describing: error)) }
        if let rows = await tvs { appleTVs = rows; appleTVsLoaded = true }
        await android
        seedBatch()
    }

    /// 接到批次后面 → nil；没成 → 原因。批次没在出、也没有剩下的，就是新的一批
    private func addBatch(_ items: [BatchItem], location: String? = nil) async -> String? {
        // 出包页取消过「S 级优化（Beta）· 出包时打入」的款（按款记住）：批量出也不带社区补丁与金手指（pack/jobs/batch.py → export_plan）
        let rows = items.map { i -> [String: Any] in
            var item: [String: Any] = ["gameId": i.id, "name": i.name, "platforms": i.platforms]
            if i.update { item["update"] = ["iphone"] }
            if i.platforms.contains("android") {
                item["androidSerial"] = i.androidSerial
                if let package = i.androidPackage { item["androidPackage"] = package }
            }
            if !sgradeOn(i.id) { item["sgrade"] = false }
            let again = repacked(i)
            if !again.isEmpty { item["rebuild"] = again }
            return item }
        let place = location ?? batchLocation
        guard let data = try? JSONSerialization.data(withJSONObject: ["items": rows, "location": place.isEmpty ? NSNull() : place] as [String: Any]),
              let json = String(data: data, encoding: .utf8) else { return "批次清单组不出来" }
        guard let state = await provider.client.batch("append", ["--json", json]) else { return "批次脚本起不来" }
        guard state["batch"] != nil else { return state["error"] as? String ?? "建批次失败" }
        batchState = state
        return nil
    }

    /// 这一款里早就出过、这次重做的平台：批次记着，任务清单写「重新出包」。沿用现有 Android 包的不算
    private func repacked(_ item: BatchItem) -> [String] {
        guard let g = games.first(where: { $0.id.uppercased() == item.id.uppercased() }) else { return [] }
        let packed = ["iphone": g.iphoneReady, "appletv": g.appleTvReady, "mac": g.playable, "android": g.androidReady && item.androidPackage == "rebuild"]
        return item.platforms.filter { packed[$0] == true }
    }

    /// 要出的这几个平台是不是全都重做；有第一次出的就写「出包」。旧的批次记录没有这一项
    static func batchRepacks(_ item: [String: Any], _ platforms: [String]) -> Bool {
        let again = item["rebuild"] as? [String] ?? [], packs = platforms.filter { $0 != "android" || item["androidPackage"] as? String != "keep" }
        return !packs.isEmpty && packs.allSatisfy(again.contains)
    }

    /// 不经过清单页直接出这几款（控制口、「更新并重新出」、整款重新出包）→ nil；没建成 → 原因（控制口 POST /batch 据此回 409，审计 P1-166）
    func createBatch(_ items: [BatchItem]) async -> String? {
        let items = items.filter { !$0.platforms.isEmpty }
        guard !items.isEmpty else { return "没有能出的游戏" }
        guard !batchHoldsPlay(items.map(\.id)) else { return "正在玩这批里的一款：退出这局再出" }   // 玩别的款不挡
        if batchLocation.isEmpty, let first = games.first(where: { $0.id == items[0].id }) { batchLocation = defaultLocation(for: first) }
        if let why = await addBatch(items) { return why }
        launchBatch()
        openTasks(LauncherTask.key(.export, items[0].id, nil, ""))
        return nil
    }

    /// 开始出：已经在出就由它接着往后出；主槽在忙别的就等它做完（pumpQueue）
    func launchBatch() {
        guard batchState?["next"] is [String: Any] || batchRunning else { return }
        if batchRunning { extendBatchSession() } else if mainBusy || sideBusy { batchWaiting = true } else { runBatchExport() }
    }

    /// 正在出的那款又加了平台：进度按新的平台数算
    private func extendBatchSession() {
        guard let gid = session?.gameID, session?.export != nil, let item = batchItems.first(where: { $0["gameId"] as? String == gid }) else { return }
        let platforms = (item["platforms"] as? [String] ?? []).compactMap(Self.exportPlatform)
        if session?.export?.platforms != platforms {
            session?.export?.platforms = platforms
            session?.export?.rebuild = Self.batchRepacks(item, item["platforms"] as? [String] ?? [])
        }
    }

    /// 按批次文件起出包编排作业（剃刀 H13，pack/jobs/export_plan.py）：下一个出谁、记账、磁盘满暂停、这台电脑出不了的平台都在作业层；
    /// 这里只按它的事件一款换一个出包会话（exportSink → batchStepStarted），留在清单页看整批进度（单款运行页可从顶部胶囊打开）
    func runBatchExport() {
        batchRunning = true; batchWaiting = false; batchError = nil
        let hasIPhone = batchItems.contains { ($0["platforms"] as? [String] ?? []).contains("iphone") }
        let before = batchPending
        batchWork = Task { [weak self] in
            guard let self else { return }
            let sink = self.exportSink(EventSink { [weak self] e in self?.ingest(e) })
            var failure: JobFailure?, other: Error?
            do { _ = try await self.provider.export(plan: ["source": "batch"], hasIPhone: hasIPhone, events: sink) }
            catch let f as JobFailure { failure = f } catch { other = error }
            self.finishBatchGame()   // 最后一款的会话收尾（取消时正在出的那个平台由作业层记成已取消）
            self.batchRunning = false
            if let s = await self.provider.client.batch("show"), s["batch"] != nil { self.batchState = s }
            if await self.resumeAfterDrop() { return }
            // 编排作业自己没成（批次记录写不进、已有一个在出、起不来）：原因写在清单页。暂停（磁盘满 / 启动器退出）与取消看批次状态
            if let failure, failure.state == .failed || failure.state == .interrupted { self.batchError = failure.errorDescription ?? "" }
            else if let other { self.batchError = other.localizedDescription }
            else if other == nil, failure == nil, self.batchPaused == nil, self.batchState?["next"] is [String: Any], self.batchPending != before { self.runBatchExport(); return }   // 收尾那一刻又加进来的
            self.pumpQueue()
        }
    }

    /// 还没出的「游戏/平台」：编排作业结束时一样都没少，就不再自动接着起
    private var batchPending: Set<String> {
        Set(batchItems.flatMap { item in
            (item["results"] as? [String: [String: Any]] ?? [:]).filter { $0.value["state"] as? String == "pending" }.keys.map { "\(item["gameId"] ?? "")/\($0)" }
        })
    }

    /// 只停了这一批里的一款：别的款接回来接着出。→ 有没有接着出
    private func resumeAfterDrop() async -> Bool {
        guard let gid = batchDrop else { return false }
        batchDrop = nil
        guard batchPaused == nil, await provider.client.batch("cancel", ["--game", gid]) != nil,
              let state = await provider.client.batch("resume"), state["batch"] != nil else { return false }
        batchState = state
        guard state["next"] is [String: Any] else { return false }
        runBatchExport()
        return true
    }
    /// 这一批里还没轮到的一款不出了
    func dropBatchGame(_ gid: String) {
        Task { if let s = await provider.client.batch("cancel", ["--game", gid]), s["batch"] != nil { batchState = s } }
    }

    /// 编排作业开始出某一款：换到这一款的出包会话（上一款的按它各平台的结局收尾）
    func batchStepStarted(_ gid: String) {
        guard batchRunning else { return }
        if session?.gameID == gid { extendBatchSession() }
        guard session?.gameID != gid || session.map({ if case .finished = $0.phase { return true }; return false }) == true else { return }
        finishBatchGame()
        guard let item = batchItems.first(where: { $0["gameId"] as? String == gid }) else { return }
        var s = JobSession(kind: .export, gameID: gid, name: item["name"] as? String ?? gid)
        s.export = ExportRun(platforms: (item["platforms"] as? [String] ?? []).compactMap(Self.exportPlatform))
        s.export?.rebuild = Self.batchRepacks(item, item["platforms"] as? [String] ?? [])
        s.device = batchSendDevice(item)
        session = s
    }

    /// 不出包、只把现有的 Android 包传过去的那一款：归到那台手机
    func batchSendDevice(_ item: [String: Any]) -> TaskDevice? {
        guard item["platforms"] as? [String] == ["android"], item["androidPackage"] as? String == "keep", let serial = item["androidSerial"] as? String, !serial.isEmpty else { return nil }
        return androidTaskDevice(serial)
    }

    /// 一个平台出完：重读批次（清单页各款的状态）
    func batchStepEnded() {
        Task { if let s = await provider.client.batch("show"), s["batch"] != nil { batchState = s } }
    }

    /// 当前这一款的会话收尾：有平台被取消 = 已取消；有平台没成 = 失败；否则完成
    private func finishBatchGame() {
        guard let s = session, s.kind == .export, !{ if case .finished = s.phase { return true }; return false }() else { return }
        let outcomes = s.export?.outcomes.values.map(\.state) ?? []
        finish(outcomes.contains(.cancelled) ? .cancelled : (s.export?.failed.isEmpty == false ? .failed : .completed), message: "")
    }

    /// 批次脚本的回复：有 batch 就收下；没有（脚本起不来 / 报错，如另一个进程正改着批次）就记原因、不往下出
    private func accept(_ reply: [String: Any]?) -> Bool {
        if let reply, reply["batch"] != nil { batchState = reply; batchError = nil; return true }
        batchError = reply?["error"] as? String ?? "批次脚本没有回应"
        batchRunning = false
        return false
    }

    /// 继续出剩下的（取消后 / 启动器退出后重开）；重试失败的（给游戏号只重试这一款，磁盘满那款释放空间后也走这里）：
    /// 后端改好批次再起编排作业，只出还没出的
    func resumeBatch() { batchCommand("resume", games: nil) }
    func retryBatch(_ gid: String? = nil) { batchCommand("retry", gid.map { ["--game", $0] } ?? [], games: gid.map { [$0] }) }

    private func batchCommand(_ command: String, _ args: [String] = [], games: [String]?) {
        guard !mainBusy, !batchRunning, !batchHoldsPlay(games) else { return }
        Task {
            guard accept(await provider.client.batch(command, args)) else { return }   // 没成：原因写在任务页那一款下面
            runBatchExport()
        }
    }

    /// 离开这一页：清单只是勾选，不留
    func leaveBatch() { batchShown = false; batchDraft = []; batchUnrecognized = []; batchDrivesBack = [] }

    /// 启动器刚打开：上次没出完的批次读回来（正在出的那款记成被打断、重新排队），出包页顶部提示继续
    func recoverBatch(_ done: @escaping () -> Void = {}) {
        Task {
            defer { done() }
            guard let s = await provider.client.batch("recover"), s["batch"] != nil else { return }
            batchState = s
        }
    }
}
