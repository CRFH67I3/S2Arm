// S2Arm（不是上游文件）：一款游戏的存档弹窗（saveStatus / saveBackup / saveInspect / saveRestore，见 S2ArmLauncherModel+Saves）。
// 打开就读当前存档；「备份到…」存成玩家选位置的 .s2asave；「选择备份…」选好文件后在 SaveRestoreSheet 里检查、确认、恢复。
// 作业的进度、结果和失败原因都留在弹窗里，不跳作业页。作业由弹窗自己的 SaveSheetState 发起，不占模型的 session；
// 游戏在跑或别的任务在用游戏库时作业层拿不到执行锁、原话报错，界面同时按 model.busy 先把按钮置灰。
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter
import SaveSync

/// 弹窗里正在跑的存档作业、它的进度，和最近一次的结果 / 失败。
@MainActor
final class SaveSheetState: ObservableObject {
    enum Op: String { case status, backup, inspect, restore, discard, phoneBackup, phoneRestore }

    @Published private(set) var running: Op?
    @Published private(set) var progress = JobProgress()
    @Published private(set) var status: SaveStatusInfo?
    /// 手机存档在这台 Mac 上的备份，新的在前
    @Published private(set) var phone: [PhoneSaveInfo] = []
    /// 最近一次做成的结果（标题栏右边的短状态）与它是不是警告。
    @Published private(set) var result: (text: String, warns: Bool)?
    /// 最近一次跑的是哪个：失败原因、要补充的话写在它那一行下面
    @Published private(set) var last: Op?
    /// 做成了、但有话要补充（已按界面语言）
    @Published private(set) var note = ""
    /// 最近一次失败：作业层原话，或界面自己的一句（都已按界面语言给出）。
    @Published private(set) var failure: String?
    private var work: Task<Void, Never>?

    var busy: Bool { running != nil }
    /// 正在写存档（这台 Mac 的或手机的）：不让停、不让关
    var restoring: Bool { running == .restore || running == .phoneRestore }

    /// 起一个作业：清掉上一次的结果与失败，事件转回主线程按顺序进进度。
    func run(_ op: Op, failed: @escaping (Error) -> String, _ body: @escaping @MainActor (EventSink) async throws -> Void) {
        guard running == nil else { return }
        running = op; last = op; progress = JobProgress(); result = nil; failure = nil; note = ""
        let sink = EventSink { [weak self] event in
            DispatchQueue.main.async { if event.ev != "heartbeat" { self?.progress.ingest(event) } }
        }
        work = Task { [weak self] in
            do { try await body(sink) } catch is CancellationError {
            } catch let f as JobFailure where f.state == .cancelled {
            } catch { self?.failure = failed(error) }
            self?.running = nil; self?.work = nil
        }
    }

    /// 停掉读状态 / 备份 / 检查（恢复不停：作业层自己做完或回退）。
    func stop() { if !restoring { work?.cancel() } }

    func setStatus(_ s: SaveStatusInfo) { status = s }
    func setPhone(_ saves: [PhoneSaveInfo]) { phone = saves }
    func setResult(_ text: String, note: String = "") { result = (text, !note.isEmpty); self.note = note }
    /// 在别的弹窗里做成的（恢复存档）：结果写到这个弹窗的标题栏，要补充的话写在那一行下面
    func adopt(_ op: Op, _ text: String, note: String) { last = op; failure = nil; setResult(text, note: note) }
    /// 失败原因：作业层原话按界面语言显示；读不全 / 起不来给界面自己的话。
    static func reason(_ error: Error, _ loc: Localizer) -> String {
        func t(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }
        if error is SaveResultIncomplete { return t("save.incomplete") }
        if let f = error as? JobFailure {
            return f.state == .interrupted || (f.errorDescription ?? "").isEmpty ? t("save.interrupted") : loc.backend(f.errorDescription ?? "")
        }
        if let e = error as? JobClientError { return loc.backend(e.message) }
        return t("save.interrupted")
    }
    /// 「正在检查… 67%」
    func working(_ op: Op, _ loc: Localizer) -> String {
        [loc.t("save.working." + op.rawValue), progress.fraction.map { "\(Int($0 * 100))%" }].compactMap { $0 }.joined(separator: " ")
    }
    /// 这几个作业那一行下面的黄字：没成的原因，或做成后要补充的话
    func remark(_ ops: Op...) -> String { last.map(ops.contains) == true ? failure ?? note : "" }
}

struct SaveManageSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    let gameID: String
    /// 拖到游戏库这款卡片上的存档（LauncherView+Library）：打开就先检查它，同「选择备份…」
    let source: URL?
    @StateObject private var state = SaveSheetState()
    @State private var restoring: SaveRestoreSheet.Source?
    @State private var confirmingPhone = false
    /// 要放回手机的那一份；没选过就是最新的
    @State private var phonePick: String?

    init(model: S2ArmLauncherModel, gameID: String, source: URL? = nil) {
        self.model = model
        self.gameID = gameID
        self.source = source
    }

    static let backupType = UTType(exportedAs: "org.s2arm.save-backup", conformingTo: .zip)
    private var game: GameSummary? { model.games.first { $0.id == gameID } }
    private var gameName: String { game?.name ?? gameID }
    /// 别的作业（一局、出包、导入……）在跑，或弹窗自己在跑：存档动作先不让点。
    private var blocked: Bool { model.busy || state.busy }

    private func t(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 这台 Mac 的存档和手机上的是两份，分开写（#2066）
            HStack(spacing: LauncherTheme.Space.section) {
                LauncherSheetHeading(t("save.title"), game: gameName)
                SaveFeedback(state: state).layoutPriority(1)
            }
            .launcherSheetHeader()
            LauncherSheetScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.section) {
                    if hasNotes { notes }
                    LauncherGroups(label: loc.groupLabelNarrow) { currentCard; backupCard; if showsPhone { phoneCard } }
                }
            }
            LauncherSheetFooter {
                if state.busy, let note = model.lockWaitNote {
                    Text(loc.backend(note)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                } else if model.busy {   // 为什么按钮是灰的：先说状态，再说什么时候能用
                    LauncherStateTag(loc.t(model.playBusy ? "save.state.playing" : "save.state.working"), symbol: model.playBusy ? "gamecontroller.fill" : "hourglass")
                        .layoutPriority(1)
                    Text(loc.t(model.playBusy ? "save.state.playing.note" : "save.state.working.note")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                }
                Spacer(minLength: 0)
                if state.busy, !state.restoring {
                    Button(t("save.stop")) { state.stop() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerShortcut(.secondary)
                }
                Button(loc.t("action.close")) { dismiss() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.rightTrigger, .back)
                    .disabled(state.restoring)
            }
        }
        .sheet(item: $restoring) { source in
            SaveRestoreSheet(model: model, gameID: gameID, gameName: gameName, source: source) { [model, gameID, state] note in
                state.adopt(.restore, loc.t("save.done.restore"), note: note)
                Task { if let s = try? await model.saveStatus(gameID) { state.setStatus(s) } }
            }.environmentObject(loc)
        }
        .alert(loc.t("save.phone.ask.title"), isPresented: $confirmingPhone, presenting: picked) { backup in
            Button(t("save.confirm"), role: .destructive) { restorePhone(backup) }
            Button(t("save.cancel"), role: .cancel) {}
        } message: { backup in
            Text(loc.t("save.phone.ask.body").replacingOccurrences(of: "{0}", with: gameName).replacingOccurrences(of: "{1}", with: when(backup)))
        }
        .onAppear { refresh(); if let source { restoring = SaveRestoreSheet.Source(url: source) } }
        .onDisappear { state.stop() }
        .interactiveDismissDisabled(state.restoring)
        .launcherSheet(.form, height: !showsPhone ? 476 : onPhone ? 608 : 541)
    }

    private var hasNotes: Bool {
        game.flatMap { model.saveFolderProblem($0) } != nil
    }

    /// 说明跟着内容一起滚，不占固定页头的高度
    private var notes: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            if let game, let why = model.saveFolderProblem(game) {   // 上次放进存档位置的没读进来
                Label(t("save.folder.problem").replacingOccurrences(of: "{0}", with: why), systemImage: "exclamationmark.triangle").foregroundStyle(LauncherPalette.danger)
            }
        }
        .font(LauncherTheme.TypeStyle.detail).fixedSize(horizontal: false, vertical: true)
    }

    private var currentCard: some View {
        CardGroup(loc.t("save.group.mac")) {
            // 本地玩家（#623）：写明这里的存档位置是谁的，没建过玩家就是「玩家 1」（同顶栏）；备份 / iCloud 是这款所有玩家一起，写在备份那行
            let first = loc.t("s2arm.players.first")
            CardRow(loc.t("save.player")) {
                LauncherStateTag(S2ArmLauncherModel.playerStore(firstDefault: first).current.displayName(firstDefault: first), symbol: "person.crop.circle").frame(maxWidth: LauncherTheme.Metrics.controlWidth, alignment: .trailing)
            }
            if let s = state.status {
                if s.hasSave {
                    CardRow(t("save.size")) {
                        Text(FreeSpaceView.size(s.totalBytes)).font(LauncherTheme.TypeStyle.detail).monospacedDigit()
                    }
                } else if let pending = s.pendingFiles {   // #2066：待放区有存档，不说「还没有存档」
                    CardRow(t("save.pending").replacingOccurrences(of: "{0}", with: "\(pending)"), warning: state.remark(.discard), dot: LauncherPalette.warning) {
                        Button(t("save.pendingDiscard")) { discard() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(blocked)
                            .accessibilityIdentifier("save.pendingDiscard")
                    }
                } else {
                    CardRow(loc.t("save.empty"), dot: LauncherPalette.unbuilt) { EmptyView() }
                }
                if s.recovered {
                    CardRow(t("save.recovered"), dot: LauncherPalette.warning) { EmptyView() }
                }
                if !s.recoveryFailed.isEmpty {
                    CardRow(t("save.recoveryFailed"), dot: LauncherPalette.danger) {
                        Button(t("save.reveal")) { reveal(s.recoveryFailed) }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    }
                }
                if !s.previousBackup.isEmpty {
                    CardRow(t("save.previous"), detail: t("save.previousDetail")) {
                        Button(t("save.reveal")) { reveal(s.previousBackup) }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    }
                }
            } else {
                CardRow(state.running == .status ? loc.t("save.working.status") : t("save.unknown"), warning: state.remark(.status)) {
                    Button(t("save.recheck")) { refresh() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(blocked)
                }
            }
            if let game {   // 存档位置 SaveData：原生存档放进去下次起局就用（services SaveFolder.cs）
                CardRow(t("save.folder.title"), detail: t("save.folder.note")) {
                    Button(t("save.reveal")) { model.openSaveFolder(game) }.accessibilityLabel(t("save.folder.open")).controllerButtonStyle(LauncherSecondaryButtonStyle())
                        .accessibilityIdentifier("save.folder.open")
                }
            }
        }
    }

    private var backupCard: some View {
        CardGroup(loc.t("save.group.macBackup")) {
            CardRow(t("save.backup"), detail: state.status?.hasSave == false ? loc.t("save.backup.none") : loc.t("save.backup.everyone"), warning: state.remark(.backup)) {
                Button(t("save.backupButton")) { backup() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerShortcut(.rightTrigger, focused: true)
                    .disabled(blocked || state.status?.hasSave != true)
            }
            CardRow(t("save.restore"), detail: loc.t("save.restore.how"), warning: state.remark(.restore)) {
                Button(t("save.choose")) { if let url = SaveRestoreSheet.choose(loc) { restoring = SaveRestoreSheet.Source(url: url) } }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(blocked)
            }
        }
    }

    private var onPhone: Bool { game?.iphoneInstalledAt != nil }
    /// 装在手机上，或从手机删掉了、但留着备份
    private var showsPhone: Bool { onPhone || !state.phone.isEmpty }
    private var picked: PhoneSaveInfo? { state.phone.first { $0.id == phonePick } ?? state.phone.first }

    /// 手机上的存档和这台 Mac 的是两份：拉回来留一份、选一份放回去。备份再多也只占一行
    private var phoneCard: some View {
        CardGroup(loc.t("save.group.phone")) {
            if onPhone {
                CardRow(loc.t("save.phone.backup"), detail: loc.t("save.phone.backup.note"), warning: state.remark(.phoneBackup)) {
                    Button(loc.t("save.phone.backup.action")) { backupPhone() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                        .controllerID("save.phone.backup").disabled(blocked || model.phoneBusy)
                }
            }
            CardRow(loc.t("save.phone.restore"), detail: loc.t(state.phone.isEmpty ? "save.phone.restore.none" : "save.phone.restore.note"), warning: state.remark(.phoneRestore),
                    accessory: AnyView(LauncherInfoTip(text: t("save.phoneHint"), id: "save.phone.info"))) {   // #2066 / #2070：别的工具的存档在设备上导入
                HStack(spacing: LauncherTheme.Space.small) {
                    LauncherDropdown(options: state.phone.map { ($0.id, [when($0), deviceName($0), FreeSpaceView.size($0.bytes)].joined(separator: " · ")) },
                                     selection: picked?.id ?? "", label: loc.t("save.phone.restore"), title: picked.map(when), fill: true, none: loc.t("dropdown.none")) { phonePick = $0 }
                        .frame(width: 150).controllerID("save.phone.pick").disabled(blocked)
                    Button(loc.t("save.phone.restore.action")) { confirmingPhone = true }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                        .fixedSize().controllerID("save.phone.restore").disabled(blocked || model.phoneBusy || picked == nil)
                }
            }
        }
    }

    private func when(_ backup: PhoneSaveInfo) -> String { loc.moment(backup.at) }

    /// 备份时记下的名字；旧备份没记，用连着的那台的名字，再没有就写 iPhone
    private func deviceName(_ backup: PhoneSaveInfo) -> String {
        if !backup.deviceName.isEmpty { return backup.deviceName }
        let here = model.connectedDevices.first { !backup.device.isEmpty && ($0["udid"] as? String == backup.device || $0["id"] as? String == backup.device) }
        return here?["name"] as? String ?? "iPhone"
    }

    private func backupPhone() {
        let done = loc.t("save.done.backup"), none = loc.t("save.done.none"), why = loc.t("save.phone.done.none")
        state.run(.phoneBackup, failed: reason) { [model, gameID, state] events in
            let kept = try await model.phoneSaveBackup(gameID, events: events)
            if let saves = try? await model.phoneSaves(gameID) { state.setPhone(saves) }
            state.setResult(kept ? done : none, note: kept ? "" : why)
        }
        phonePick = nil
    }

    private func restorePhone(_ backup: PhoneSaveInfo) {
        let done = loc.t("save.done.restore"), unsure = loc.t("save.phone.done.unindexed")
        state.run(.phoneRestore, failed: reason) { [model, gameID, state] events in
            let indexed = try await model.phoneSaveRestore(gameID, backup: backup.id, events: events)
            if let saves = try? await model.phoneSaves(gameID) { state.setPhone(saves) }   // 恢复前多留了一份
            state.setResult(done, note: indexed ? "" : unsure)
        }
    }

    private func reason(_ error: Error) -> String { SaveSheetState.reason(error, loc) }

    private func refresh() {
        state.run(.status, failed: reason) { [model, gameID, state] events in
            if let saves = try? await model.phoneSaves(gameID) { state.setPhone(saves) }   // 读不到不挡这台 Mac 的存档
            state.setStatus(try await model.saveStatus(gameID, events: events))
        }
    }

    /// 「不要了」：删掉待放区里等着的存档，再重读状态（#2066）
    private func discard() {
        state.run(.discard, failed: reason) { [model, gameID, state] events in
            try await model.saveDiscardSeed(gameID, events: events)
            state.setStatus(try await model.saveStatus(gameID))
        }
    }

    /// 备份完重读一次状态（文件数可能变了）；失败时原存档不动，作业层原话留在弹窗里。
    private func backup() {
        let panel = NSSavePanel()
        panel.title = t("save.backupPanel")
        panel.allowedContentTypes = [Self.backupType]
        panel.canCreateDirectories = true
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmm"
        let safe = gameName.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: " ")
        panel.nameFieldStringValue = "\(safe) \(stamp.string(from: Date())).s2asave"
        guard LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url else { return }
        let done = loc.t("save.done.backup")
        state.run(.backup, failed: reason) { [model, gameID, state] events in
            _ = try await model.saveBackup(gameID, to: url, events: events)
            state.setResult(done)
        }
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

/// 标题栏右边的短状态：正在做什么和进度，或做完的结果。原因写在那一行下面，不把内容往下推
struct SaveFeedback: View {
    @ObservedObject var state: SaveSheetState
    @EnvironmentObject var loc: Localizer
    var body: some View {
        if let op = state.running {
            HStack(spacing: LauncherTheme.Space.small) {
                Text(state.working(op, loc)).monospacedDigit()
                LauncherProgressBar(value: state.progress.fraction).frame(width: 72)
            }
            .saveStatus(LauncherTheme.Colors.text)
        } else if state.failure != nil {
            Label(loc.t("save.done.failed"), systemImage: "exclamationmark.triangle").saveStatus(LauncherPalette.danger)
        } else if let result = state.result {
            Label(result.text, systemImage: result.warns ? "exclamationmark.triangle" : "checkmark").saveStatus(result.warns ? LauncherPalette.warning : LauncherPalette.ready)
        }
    }
}

private extension View {
    func saveStatus(_ color: Color) -> some View { font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(color).lineLimit(1) }
}

extension Localizer {
    /// 「今天 14:20」「12月24日 21:05」；不是今年的带年份
    func moment(_ at: Date) -> String {
        let f = DateFormatter()
        var locale = Locale.Components(identifier: lang.code)
        locale.hourCycle = Locale.current.hourCycle   // 12 / 24 小时制跟系统
        f.locale = Locale(components: locale); f.formattingContext = .beginningOfSentence
        if Calendar.current.isDateInToday(at) || Calendar.current.isDateInYesterday(at) {
            f.dateStyle = .short; f.timeStyle = .short; f.doesRelativeDateFormatting = true
        } else {
            f.setLocalizedDateFormatFromTemplate(Calendar.current.isDate(at, equalTo: Date(), toGranularity: .year) ? "MMMdjmm" : "yMMMd")
        }
        return f.string(from: at)
    }
    /// 680 宽的弹窗，左边组名那一栏
    var groupLabelNarrow: CGFloat { lang.code.hasPrefix("zh") ? LauncherTheme.Metrics.groupLabelNarrow : LauncherTheme.Metrics.groupLabelNarrowWide }
}
