// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 一款游戏「存档」那一页的状态：这台 Mac 和各台设备的备份、正在备份哪几台、正在恢复哪一份。
// 挂在模型上，不跟着窗口走：备份时关掉窗口照样做完，再打开看得到结果。
import Foundation
import SwiftUI
import NXLauncher
import NXModel
import S2ArmAppleAdapter

/// saveList 的结果
struct SaveShelf: Equatable {
    struct Current: Equatable { let bytes: Int64; let at: Date }
    struct Backup: Equatable, Identifiable {
        let id: String, path: String
        /// 恢复前自动留的那份
        let before: Bool
        let at: Date
        let bytes: Int64
        let version: Int64?
        let readable: Bool
        /// 内容和目前的存档一样
        let same: Bool
        /// 更新的那份内容一样的是什么时候留的
        let twinAt: Date?
    }
    var current: Current?
    var backups: [Backup] = []
    var folder = ""
    var version: Int64?
    /// 待放区里等着的存档文件数（#2066）
    var pendingFiles: Int?

    init() {}
    init?(_ r: [String: Any]) {
        guard let rows = r["backups"] as? [[String: Any]] else { return nil }
        func number(_ v: Any?) -> NSNumber? { v as? NSNumber }
        if let c = r["current"] as? [String: Any] { current = Current(bytes: number(c["bytes"])?.int64Value ?? 0, at: Date(timeIntervalSince1970: number(c["at"])?.doubleValue ?? 0)) }
        backups = rows.compactMap { b in
            guard let id = b["id"] as? String, let at = number(b["at"])?.doubleValue else { return nil }
            return Backup(id: id, path: b["path"] as? String ?? "", before: b["kind"] as? String == "restore", at: Date(timeIntervalSince1970: at), bytes: number(b["bytes"])?.int64Value ?? 0,
                          version: number(b["version"])?.int64Value, readable: b["readable"] as? Bool ?? true, same: b["same"] as? Bool ?? false,
                          twinAt: number(b["twinAt"]).map { Date(timeIntervalSince1970: $0.doubleValue) })
        }
        folder = r["folder"] as? String ?? ""
        version = number(r["version"])?.int64Value
        pendingFiles = number((r["pendingSeed"] as? [String: Any])?["fileCount"])?.intValue
    }
}

/// 选择存档里的一项
enum SaveSource: Hashable {
    case macNow, mac(String), deviceNow(String), phone(String), file
    var value: String {
        switch self {
        case .macNow: return "mac.now"
        case .mac(let id): return "mac:" + id
        case .deviceNow(let id): return "now:" + id
        case .phone(let id): return "phone:" + id
        case .file: return "file"
        }
    }
    init?(_ value: String) {
        func rest(_ n: Int) -> String { String(value.dropFirst(n)) }
        switch value {
        case "mac.now": self = .macNow
        case "file": self = .file
        case _ where value.hasPrefix("mac:"): self = .mac(rest(4))
        case _ where value.hasPrefix("now:"): self = .deviceNow(rest(4))
        case _ where value.hasPrefix("phone:"): self = .phone(rest(6))
        default: return nil
        }
    }
}

@MainActor final class SaveDesk: ObservableObject {
    /// 这台 Mac 在清单和选单里的编号；设备用设备号
    static let mac = "mac"

    /// 一台的备份走到哪了；写在那一列的副标
    enum Backing: Equatable {
        case running(JobWait?)
        case done(added: Bool)
        /// 设备上还没有这款的存档
        case none
        case lost
        case failed(String)
        var live: Bool { if case .running = self { return true }; return false }
    }

    struct Restore: Equatable {
        enum Step: Equatable {
            /// 先把设备上的存档拉回来，还没动目标
            case reading
            case working
            case done(note: String)
            case failed(FailureCopy)
            /// partial：已经开始写，设备上可能不完整
            case lost(partial: Bool)
        }
        let source: SaveSource
        let target: String
        /// 开始时就定下来：恢复完清单会变
        let from: String, to: String
        var step: Step = .working
        var wait: JobWait?
        var fraction: Double = 0
        /// 开始改目标上的存档了：不能停、不能关
        var writing = false
        var stopping = false
        /// 恢复前自动留的那份
        var safety: String?
        var safetyAt: Date?
        var live: Bool { step == .reading || step == .working }
        /// 从设备读，或写进设备：要一直解锁
        var touchesDevice: Bool { step == .reading || target != SaveDesk.mac }
    }

    let gameID: String
    private unowned let model: S2ArmLauncherModel
    @Published private(set) var shelf: SaveShelf?
    @Published private(set) var phones = PhoneSaves()
    /// 清单读不到的原因
    @Published private(set) var problem: String?
    @Published private(set) var recovered = false
    @Published private(set) var recoveryFailed = ""
    @Published private(set) var backing: [String: Backing] = [:]
    @Published private(set) var restore: Restore?
    @Published private(set) var deleting = false
    /// 没删掉、没丢弃成的原因
    @Published var deleteProblem: String?
    /// 选择存档、恢复到
    @Published private(set) var source: SaveSource?
    @Published private(set) var target = SaveDesk.mac
    /// 别处的备份文件：检查过才能选
    @Published private(set) var file: SavePreviewInfo?
    @Published private(set) var checkingFile = false
    @Published private(set) var fileProblem: String?
    /// 装着不止一个 S2Arm、还没选用哪个：先选好，再接着备份或恢复
    struct Choice: Identifiable {
        let id = UUID()
        let device: String, name: String
        let candidates: [PhoneOverview.Candidate]
        let restoring: Bool
        fileprivate let next: () -> Void
    }
    @Published var choice: Choice?
    /// 正在记下选的那个
    @Published private(set) var choosing = false
    @Published private(set) var choiceProblem: String?
    /// 各个 S2Arm 里有几款游戏；还没读到就没有
    @Published private(set) var choiceGames: [String: Int] = [:]
    private var afterChoice: (() -> Void)?
    private var chosen = false   // 玩家自己选过来源：清单更新时不替玩家换
    private var restoring: Task<Void, Never>?

    init(gameID: String, model: S2ArmLauncherModel) { self.gameID = gameID; self.model = model }

    private var loc: Localizer { Localizer() }

    // ---- 清单 ----

    var devices: [SaveDevice] { model.saveDevices(gameID, phones) }
    func device(_ id: String) -> SaveDevice? { devices.first { $0.id == id } }
    /// 这台的备份，新的在前。Apple TV 的不列在这里；很早以前的备份没记是哪一台，归在空的编号下
    func phoneBackups(_ device: String) -> [PhoneSaveInfo] { phones.backups.filter { !$0.tv && $0.device == device } }
    /// 列哪几台：装着这款的，和留着备份的
    var places: [SaveDevice] {
        let known = devices.filter { $0.hasGame || !phoneBackups($0.id).isEmpty }
        return phoneBackups("").isEmpty ? known : known + [SaveDevice(id: "", name: "iPhone", online: nil, hasGame: false, last: nil)]
    }
    var hasBackups: Bool { shelf?.backups.isEmpty == false || phones.backups.contains { !$0.tv } }

    func load() async {
        do {
            guard let found = SaveShelf(try await model.saveJob("saveList", gameID: gameID)) else { throw SaveResultIncomplete() }
            shelf = found; problem = nil
        } catch { problem = Self.reason(error, loc) }
        if let found = try? await model.phoneSaves(gameID) { phones = found }   // 读不到不挡这台 Mac 的
        settle()
    }

    /// 打开这一页：先列清单；没有别的任务时再看上次有没有没做完的恢复（会把它撤回）
    func open() async {
        await load()
        guard !model.busy, restore == nil, let s = try? await model.saveStatus(gameID) else { return }
        recovered = s.recovered; recoveryFailed = s.recoveryFailed
        if s.recovered { await load() }
    }

    /// 看过的结果收掉，还在做的留着
    func close() { backing = backing.filter { $0.value.live }; deleteProblem = nil; fileProblem = nil }

    /// 选着的那份不在了，或玩家还没选过：换成这台 Mac 最新的一份
    private func settle() {
        if let source, chosen, exists(source) {} else { chosen = false; source = shelf?.backups.first(where: \.readable).map { .mac($0.id) } }
        if target != Self.mac, device(target).map({ !reachable($0) }) ?? true { target = Self.mac }
    }

    private func exists(_ s: SaveSource) -> Bool {
        switch s {
        case .macNow: return shelf?.current != nil
        case .mac(let id): return shelf?.backups.contains { $0.id == id } == true
        case .phone(let id): return phones.backups.contains { $0.id == id }
        case .deviceNow(let id): return device(id).map(reachable) == true
        case .file: return file != nil
        }
    }

    func symbol(_ place: String) -> String {
        if place == Self.mac { return "laptopcomputer" }
        return model.taskDevice(place)?.kind == "iPad" || (device(place)?.name.localizedCaseInsensitiveContains("iPad") ?? false) ? "ipad" : "iphone"
    }

    // ---- 选 ----

    /// 这份能不能放到这一台：没带索引的旧备份，换一台游戏认不出
    func fits(_ s: SaveSource, _ target: String) -> Bool {
        guard case .phone(let id) = s, let b = phones.backups.first(where: { $0.id == id }), !b.indexed else { return true }
        return target != Self.mac && (b.device.isEmpty || b.device == target && !fromOther(b))
    }
    /// 这份是从同一台上的另一个 S2Arm 来的。旧备份没记、独立 App 的、还没选用哪个：不算
    func fromOther(_ b: PhoneSaveInfo) -> Bool {
        guard !b.bundleId.isEmpty, !b.standalone, let phone = phone(b.device), phone.candidates.count > 1, !phone.needsChoice, !phone.bundleId.isEmpty else { return false }
        return b.bundleId.lowercased() != phone.bundleId.lowercased()
    }
    func phone(_ device: String) -> PhoneOverview.Phone? { model.phoneOverview?.phones.first { $0.device == device } }
    /// 这台装着几个 S2Arm、还没选：几个；不用选为 nil
    func unchosen(_ device: String) -> Int? {
        guard let phone = phone(device), phone.needsChoice, phone.candidates.count > 1, !standalone(phone), !inLiveContainer(device) else { return nil }
        return phone.candidates.count
    }
    /// 这台用的 S2Arm 在 LiveContainer 里（还没选、但装着的全在里面也算）：读写不到它的存档
    func inLiveContainer(_ device: String) -> Bool {
        guard let phone = phone(device), !standalone(phone) else { return false }
        return phone.needsChoice ? !phone.candidates.isEmpty && phone.candidates.allSatisfy { $0.source == .liveContainer } : PhoneOverview.Source(bundleId: phone.bundleId, mine: false) == .liveContainer
    }
    /// 这款在这台上是自己的独立 App：和选用哪个 S2Arm 无关
    private func standalone(_ phone: PhoneOverview.Phone) -> Bool { phone.apps.contains { $0.gameId.uppercased() == gameID.uppercased() } }
    /// 能把存档读出来、放回去
    func reachable(_ d: SaveDevice) -> Bool { d.online != false && d.hasGame && !inLiveContainer(d.id) }
    /// 目前的存档放回同一台没有意义
    func pointless(_ s: SaveSource, _ target: String) -> Bool {
        switch s {
        case .macNow: return target == Self.mac
        case .deviceNow(let id): return id == target
        default: return false
        }
    }
    /// 能选来当目标的设备
    var targets: [SaveDevice] { devices.filter(reachable) }

    /// 备份列和恢复选单共用同一条可选规则。
    func canPickBackup(_ s: SaveSource) -> Bool {
        guard restore?.live != true else { return false }
        switch s {
        case .mac(let id): return shelf?.backups.contains { $0.id == id && $0.readable } == true
        case .phone: return exists(s) && (fits(s, Self.mac) || targets.contains { fits(s, $0.id) })
        default: return false
        }
    }

    func pick(_ s: SaveSource) {
        source = s; chosen = true; fileProblem = nil
        guard !fits(s, target) || pointless(s, target) else { return }
        if let other = ([Self.mac] + targets.map(\.id)).first(where: { fits(s, $0) && !pointless(s, $0) }) { target = other }
    }
    func aim(_ id: String) { target = id; fileProblem = nil }

    /// 选了别处的备份文件：先检查，用不了就写原因、原本选的不动
    func take(_ url: URL) {
        guard !checkingFile, restore == nil else { return }
        checkingFile = true; fileProblem = nil
        Task {
            defer { checkingFile = false }
            do { file = try await model.saveInspect(gameID, source: url); pick(.file) }
            catch {
                let code = (error as? JobFailure)?.code
                fileProblem = code == "save_wrong_game" ? loc.t("save.bad.game") : loc.t("save.bad.file").replacingOccurrences(of: "{0}", with: LauncherCopy.note(Self.reason(error, loc)))
            }
        }
    }

    /// 恢复按钮左边那一句的提醒：版本不同、比目前的旧，两样都有就合成一句
    var caution: (version: Bool, older: Bool) {
        guard let source else { return (false, false) }
        var version: Int64?, at: Date?
        switch source {
        case .mac(let id): if let b = shelf?.backups.first(where: { $0.id == id }) { version = b.version; at = b.same ? nil : b.at }
        case .phone(let id): if let b = phones.backups.first(where: { $0.id == id }) { version = b.version; at = b.at }
        case .file: version = file?.gameVersion; at = file?.createdAt
        case .macNow, .deviceNow: break
        }
        let game = shelf?.version
        // 设备上目前的存档是什么时候的，没拉回来就不知道：只跟这台 Mac 的比
        // 目前的跟哪份备份内容一样，就算那份的时间：刚恢复过的，文件是新写的，进度还是那份的
        let now = target == Self.mac ? shelf?.backups.filter(\.same).map(\.at).max() ?? shelf?.current?.at : nil
        return (version != nil && game != nil && version != game, at.flatMap { a in now.map { a < $0 } } ?? false)
    }

    // ---- 先选用哪个 S2Arm ----

    private func ask(_ device: String, _ candidates: [PhoneOverview.Candidate], restoring: Bool, next: @escaping () -> Void) {
        choiceProblem = nil; choiceGames = [:]
        let asked = Choice(device: device, name: self.device(device)?.name ?? phone(device)?.name ?? "", candidates: candidates, restoring: restoring, next: next)
        choice = asked
        Task {
            guard let info = try? await model.provider.signingInfo(device: device, tv: false, online: false), choice?.id == asked.id else { return }
            for app in info.apps { choiceGames[app.bundleId.lowercased()] = app.games }
        }
    }
    /// 选好：记下来，窗口收起后接着做（afterChoosing）；没记成就留在窗口里写原因
    func choose(_ bundleId: String) {
        guard let choice, !choosing else { return }
        choosing = true; choiceProblem = nil
        Task {
            do {
                try await model.provider.phoneChooseApp(device: choice.device, bundleId: bundleId)
                await model.loadPhoneOverview(probe: true)
                afterChoice = choice.next; self.choice = nil
            } catch { choiceProblem = LauncherCopy.note(Self.reason(error, loc)) }
            choosing = false
        }
    }
    /// 取消：什么都不做，也不记
    func cancelChoice() { if !choosing { choice = nil } }
    func afterChoosing() { let next = afterChoice; afterChoice = nil; next?() }
    /// 作业说还没选（总览是旧的）：用它给的候选来问
    private func required(_ error: Error) -> (device: String, candidates: [PhoneOverview.Candidate])? {
        (error as? JobFailure).flatMap { PhoneOverview.choiceFacts($0.outcome.diagnostics) }
    }

    // ---- 备份 ----

    func backUp(_ place: String) {
        guard backing[place]?.live != true else { return }
        if unchosen(place) != nil, let phone = phone(place) { ask(place, phone.candidates, restoring: false) { [weak self] in self?.pull(place) }; return }
        pull(place)
    }
    private func pull(_ place: String) {
        guard backing[place]?.live != true else { return }
        backing[place] = .running(nil)
        let sink = EventSink { [weak self] e in
            guard let w = e.fields["waiting"] as? [String: Any] else { return }
            DispatchQueue.main.async { if self?.backing[place]?.live == true { self?.backing[place] = .running(JobWait(w)) } }
        }
        Task {
            var end: Backing
            do {
                if place == Self.mac {
                    let r = try await model.saveJob("saveBackup", gameID: gameID, events: sink)
                    end = .done(added: r["added"] as? Bool ?? true)
                } else if let kept = try await model.phoneSaveBackup(gameID, device: place, events: sink) { end = .done(added: kept.added) } else { end = .none }
            } catch {
                if place != Self.mac, let need = required(error) {
                    await load(); backing[place] = nil
                    ask(place, need.candidates, restoring: false) { [weak self] in self?.pull(place) }; return
                }
                let code = (error as? JobFailure)?.code ?? ""
                if place != Self.mac, Self.lost.contains(code) { end = .lost }
                else if place != Self.mac, ["save_backup_failed", "device_locked"].contains(code) { end = .failed(loc.t("save.back.failed.unlock")) }
                else { end = .failed(loc.t("save.back.failed").replacingOccurrences(of: "{0}", with: LauncherCopy.note(Self.reason(error, loc)))) }
            }
            await load()
            backing[place] = end
        }
    }

    // ---- 删除 ----

    func delete(_ id: String, mac: Bool) {
        guard !deleting else { return }
        deleting = true; deleteProblem = nil
        Task {
            do {
                let r = try await model.saveJob("saveDelete", gameID: gameID, extra: ["backups": mac ? [id] : [], "phoneBackups": mac ? [] : [id]])
                if let left = r["failed"] as? [String], !left.isEmpty { deleteProblem = loc.t("save.delete.left").replacingOccurrences(of: "{0}", with: "\(left.count)") }
            } catch { deleteProblem = LauncherCopy.note(Self.reason(error, loc)) }
            await load()
            deleting = false
        }
    }

    /// 「不要了」：删掉待放区里等着的存档（#2066）
    func discardPending() {
        guard !deleting else { return }
        deleting = true; deleteProblem = nil
        Task {
            do { try await model.saveDiscardSeed(gameID) } catch { deleteProblem = LauncherCopy.note(Self.reason(error, loc)) }
            await load()
            deleting = false
        }
    }

    // ---- 恢复 ----

    func start(from: String, to: String) {
        guard let source, restore?.live != true, fits(source, target), !pointless(source, target) else { return }
        begin(Restore(source: source, target: target, from: from, to: to), chosen: [])
    }
    /// 要读的、要写的那台还没选用哪个 S2Arm：先选（两台都要就一台一台来）
    private func begin(_ r: Restore, chosen: Set<String>) {
        var devices = [r.target]
        if case .deviceNow(let id) = r.source { devices.insert(id, at: 0) }
        guard let id = devices.first(where: { !chosen.contains($0) && unchosen($0) != nil }), let phone = phone(id) else { run(r); return }
        ask(id, phone.candidates, restoring: true) { [weak self] in self?.begin(r, chosen: chosen.union([id])) }
    }
    func retry() { if let r = restore, !r.live { run(r) } }
    /// 还没动目标才停得了
    func stop() { guard let r = restore, r.live, !r.writing else { return }; restore?.stopping = true; restoring?.cancel() }
    func finish() { if restore?.live != true { restore = nil } }

    private func run(_ last: Restore) {
        var r = Restore(source: last.source, target: last.target, from: last.from, to: last.to)
        // 上次写到一半：设备上现在可能不完整，不拿它当恢复前的备份，沿用上次留的那份
        if last.writing, last.target != Self.mac { r.safety = last.safety; r.safetyAt = last.safetyAt }
        let reads: String? = if case .deviceNow(let id) = r.source { id } else { nil }
        r.step = reads == nil ? .working : .reading
        restore = r
        let kept = r.safety
        restoring = Task {
            do {
                var source = r.source
                if let reads {
                    guard let got = try await model.phoneSaveBackup(gameID, device: reads, events: progress(0, 0.5)) else {
                        end(.failed(FailureCopy(reason: loc.t("save.back.none"), next: loc.t("save.end.none.note")))); return
                    }
                    source = .phone(got.id)
                    try Task.checkCancellation()
                    restore?.step = .working; restore?.wait = nil
                }
                let sink = progress(reads == nil ? 0 : 0.5, reads == nil ? 1 : 0.5)
                let note = r.target == Self.mac ? try await toMac(source, sink) : try await toDevice(source, r.target, kept, sink)
                await load()
                if let id = restore?.safety {   // 反悔时再按一次恢复就换回来
                    let at = r.target == Self.mac ? shelf?.backups.first { $0.id == id }?.at : phones.backups.first { $0.id == id }?.at
                    if let at { restore?.safetyAt = at; self.source = r.target == Self.mac ? .mac(id) : .phone(id); chosen = true }
                }
                end(.done(note: note))
            } catch {
                await load()
                if let need = required(error) {
                    restoring = nil; restore = nil
                    ask(need.device, need.candidates, restoring: true) { [weak self] in self?.begin(r, chosen: [need.device]) }; return
                }
                failed(error)
            }
        }
    }

    private func toMac(_ source: SaveSource, _ sink: EventSink) async throws -> String {
        let preview: SavePreviewInfo
        switch source {
        case .mac(let id):
            guard let b = shelf?.backups.first(where: { $0.id == id }) else { throw SaveResultIncomplete() }
            preview = try await model.saveInspect(gameID, source: URL(fileURLWithPath: b.path))
        case .phone(let id): preview = try await model.saveInspect(gameID, phoneBackup: id)
        case .file:
            guard let file else { throw SaveResultIncomplete() }
            preview = try await model.saveInspect(gameID, source: file.source)   // 选好以后可能又变了
        case .macNow, .deviceNow: throw SaveResultIncomplete()
        }
        try Task.checkCancellation()
        restore?.writing = true
        let done = try await model.saveRestore(gameID, preview: preview, events: sink)
        restore?.safety = done.backup.isEmpty ? nil : done.backup
        if !done.cleanupWarning.isEmpty { return LauncherCopy.note(loc.backend(done.cleanupWarning)) }
        return done.pending ? BackendText.launcherText("save.restoreDonePending", language: loc.lang.sharedCode) : ""   // #2066：只放进了待放区
    }

    private func toDevice(_ source: SaveSource, _ device: String, _ kept: String?, _ sink: EventSink) async throws -> String {
        var extra: [String: Any] = [:]
        switch source {
        case .mac(let id): extra["macBackup"] = id
        case .macNow: extra["current"] = true
        case .phone(let id): extra["backup"] = id
        case .file: extra["path"] = file?.source.path ?? ""
        case .deviceNow: throw SaveResultIncomplete()
        }
        if let kept { extra["kept"] = kept }
        let r = try await model.phoneSaveRestore(gameID, device: device, from: extra, events: sink)
        restore?.safety = r.safety.isEmpty ? nil : r.safety
        return r.indexed ? "" : loc.t("save.phone.done.unindexed")
    }

    /// 一次恢复里的几个作业共用一条进度，只往前走
    private func progress(_ base: Double, _ span: Double) -> EventSink {
        final class Box: @unchecked Sendable { var p = JobProgress() }   // 只在主线程上动
        let box = Box()
        return EventSink { [weak self] e in
            DispatchQueue.main.async {
                guard let self, self.restore?.live == true, e.ev != "heartbeat" else { return }
                box.p.ingest(e)
                if let w = e.fields["waiting"] as? [String: Any] { self.restore?.wait = JobWait(w) }
                if let id = e.fields["safetyBackup"] as? String, !id.isEmpty {
                    self.restore?.safety = id
                    self.restore?.safetyAt = (e.fields["safetyAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                }
                // 恢复到设备：先备份那台现在的（safetyBackup 那条说备份好了），接着就写，写起来不能停
                let device = self.restore?.step == .working && self.restore?.target != Self.mac
                if device, self.restore?.writing == false, e.fields["safetyBackup"] != nil || e.fields["installing"] as? Bool == true {
                    self.restore?.writing = true; box.p = JobProgress()   // 备份那一段数完了，写入从头数
                }
                let p = box.p
                let count = Double(max(1, p.count ?? 1)), index = Double(max(0, (p.index ?? 1) - 1))
                var part = min(1, (index + (p.fraction ?? 0)) / count)
                if device { part = self.restore?.writing == true ? 0.5 + part / 2 : part / 2 }
                self.restore?.fraction = max(self.restore?.fraction ?? 0, base + span * part)
            }
        }
    }

    private func end(_ step: Restore.Step) {
        restore?.step = step; restore?.wait = nil; restore?.stopping = false; restoring = nil
        if case .done = step { restore?.fraction = 1 }
    }

    private func failed(_ error: Error) {
        let f = error as? JobFailure, code = f?.code ?? ""
        if error is CancellationError || f?.state == .cancelled { restoring = nil; restore = nil; return }   // 玩家停下的：回到这一页
        let partial = restore?.writing == true && restore?.target != Self.mac
        if Self.lost.contains(code) { end(.lost(partial: partial)); return }
        if code == "phone_app_running" {
            let name = restore.flatMap { device($0.target)?.name } ?? "iPhone"
            end(.failed(FailureCopy(reason: loc.t("save.fail.running").replacingOccurrences(of: "{0}", with: name), next: loc.t("save.fail.running.next")))); return
        }
        guard let f, f.state != .interrupted else { end(.failed(FailureCopy(reason: LauncherCopy.note(Self.reason(error, loc)), next: ""))); return }
        end(.failed(FailureCopy(code: code, message: f.errorDescription ?? "", suggestion: f.outcome.failureDiagnostic?["suggestion"] as? String ?? "", loc: loc)))
    }

    static let lost: Set<String> = ["device_disconnected", "device_not_connected", "device_not_ready", "device_tunnel_unavailable"]

    /// 失败原因：作业层原话按界面语言显示；读不全 / 起不来给界面自己的话
    static func reason(_ error: Error, _ loc: Localizer) -> String {
        func t(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }
        if error is SaveResultIncomplete { return t("save.incomplete") }
        if let f = error as? JobFailure { return f.state == .interrupted || (f.errorDescription ?? "").isEmpty ? t("save.interrupted") : loc.backend(f.errorDescription ?? "") }
        if let e = error as? JobClientError { return loc.backend(e.message) }
        return t("save.interrupted")
    }
}

extension S2ArmLauncherModel {
    /// 这款的存档页：第一次要的时候建，之后一直是同一个
    func saveDesk(_ gameID: String) -> SaveDesk {
        if let desk = saveDesks[gameID] { return desk }
        let desk = SaveDesk(gameID: gameID, model: self)
        saveDesks[gameID] = desk
        return desk
    }
}
