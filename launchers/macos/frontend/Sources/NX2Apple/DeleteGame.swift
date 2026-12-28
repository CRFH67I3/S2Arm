// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 删除游戏：从游戏库删掉一定做，原件和存档玩家勾了才移到废纸篓。按下删除后窗口留着写每一项的进度，关掉照样删，进度和结果接到首页顶部那条提示。
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 一款删到哪了。`steps` 空着 = 还没动手（在等任务停下，或起不来）
struct DeleteRun: Equatable {
    typealias Item = DeleteStep.Item
    let game: GameSummary
    var options: DeleteOptions
    var steps: [Item: DeleteStep.State] = [:], reasons: [Item: DeleteReason] = [:]
    var index = 0, count = 0
    var bytes: Int64 = 0, freed: Int64 = 0, freeing: Int64 = 0, trashed: Int64 = 0
    var running = true
    /// 起不来的原因：什么都没删
    var error = ""
    init(game: GameSummary, options: DeleteOptions, bytes: Int64 = 0) { self.game = game; self.options = options; self.bytes = bytes; count = items.count }
    var items: [Item] { Item.allCases.filter(has) }
    func has(_ item: Item) -> Bool { switch item { case .library: true; case .sources: options.sources; case .saves: options.saves } }
    var failed: [Item] { items.filter { steps[$0] == .failed } }
}

/// 有几项没移成：任务清单上算没成
struct DeleteIncomplete: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

extension S2ArmLauncherModel {
    /// 打开删除窗口。正在删、或有没移成的：接着看那一次；其余从头选
    func openDelete(_ game: GameSummary) {
        if let run = deleteRuns[game.id], !run.running, run.failed.isEmpty || games.contains(where: { $0.id == game.id }) { deleteRuns[game.id] = nil }
        deleteFor = game
    }
    func openDelete(_ id: String) {
        if let run = deleteRuns[id] { closeTasks(); deleteFor = run.game }
    }
    /// 窗口关掉：结果已经在窗口里看过，顶部不再说一次
    func deleteSheetClosed(_ id: String) {
        guard let run = deleteRuns[id], !run.running else { return }
        if run.failed.isEmpty, run.error.isEmpty { deleteRuns[id] = nil }
        if libraryNotice?.gameID == id, libraryNotice?.kind == .done { libraryNotice = nil }
    }

    func runDelete(_ run: DeleteRun, game: GameSummary, retry: Bool = false) {
        let id = game.id
        failAction(nil, game: nil)
        deleteRuns[id] = run
        libraryNotice = LibraryNotice(kind: .running, key: "s2arm.notice.delete", name: game.name, gameID: id)
        start(.delete, game: game, name: game.name) { [weak self] sink in
            guard let self else { return nil }
            do {
                let result = try await self.follow({ [provider = self.provider] in try await provider.deleteGame(id, options: run.options, retry: retry, events: $0) }) { [weak self] event in
                    sink.emit(event)
                    if let step = DeleteStep(event) { self?.apply(step, to: id) }
                }
                if !retry { self.deleteRuns[id]?.freed = result.freedBytes; self.deleteRuns[id]?.freeing = result.freeingBytes; self.dropFromOverview(game, freed: result.freedBytes, freeing: result.freeingBytes) }
                self.deleteRuns[id]?.trashed = result.trashedBytes
                self.endDelete(id, failed: result.failed)
            } catch {
                if self.deleteRuns[id]?.steps.isEmpty != false { self.deleteRuns[id]?.error = self.explain(error) }
                self.endDelete(id, failed: nil)
                throw error
            }
            if let n = self.deleteRuns[id]?.failed.count, n > 0 { throw DeleteIncomplete(text: Localizer().t("delete.failed.count").replacingOccurrences(of: "{0}", with: "\(n)")) }
            return nil
        }
    }
    /// 只再试没移成的
    func retryDelete(_ id: String) {
        guard var run = deleteRuns[id], !run.running, !run.failed.isEmpty else { return }
        run.failed.forEach { run.steps[$0] = nil; run.reasons[$0] = nil }
        run.index = 0; run.count = run.items.filter { run.steps[$0] == nil }.count; run.running = true
        runDelete(run, game: run.game, retry: true)
    }

    private func apply(_ step: DeleteStep, to id: String) {
        guard var run = deleteRuns[id] else { return }
        run.steps[step.item] = step.state; run.reasons[step.item] = step.reason
        run.index = step.index; run.count = step.count
        if step.item == .library, step.state == .done { run.freed = step.bytes; run.freeing = step.freeing }
        deleteRuns[id] = run
        if step.item == .saves, step.state == .deleting { Self.forgetCloudBase(id) }
        if step.item == .library, step.state == .deleting {   // 已经从清单拿掉
            if selectedID == id { selectedID = nil }
            refresh()
        }
    }
    /// 作业结束。`failed` 为 nil = 中途断了：还没做完的勾选项记成没移成（留在原处，能重试）；游戏那份已经挪走，空闲时接着删
    private func endDelete(_ id: String, failed: [DeleteStep.Item: DeleteReason]?) {
        guard var run = deleteRuns[id] else { return }
        run.running = false
        if !run.steps.isEmpty {
            run.steps[.library] = .done
            for item in run.items where item != .library && run.steps[item] != .done {
                if let failed, failed[item] == nil { run.steps[item] = .done } else { run.steps[item] = .failed; run.reasons[item] = failed?[item] ?? run.reasons[item] ?? DeleteReason(kind: "interrupted") }
            }
        }
        deleteRuns[id] = run
    }

    /// 顶部那条提示的结果
    func deleteNotice(_ session: JobSession, _ state: JobOutcome.State) -> LibraryNotice {
        let id = session.gameID ?? "", key = "s2arm.notice.delete", run = deleteRuns[id]
        if state == .completed {
            let more = run.map { $0.options.sources ? $0.options.saves ? ".both" : ".sources" : $0.options.saves ? ".saves" : "" } ?? ""
            return LibraryNotice(kind: .done, key: key + more, name: session.name, gameID: id)
        }
        if let run, !run.failed.isEmpty { return LibraryNotice(kind: .failed, key: key + ".part", name: session.name, detail: "\(run.failed.count)", gameID: id) }
        return LibraryNotice(kind: .failed, key: key, name: session.name, detail: session.message.isEmpty ? JobOutcome.interruptedMessage : session.message, gameID: id)
    }

    /// 上次删到一半就断电 / 被强制结束，勾选的还在原处：不自动接着移，提示一次让玩家决定
    func offerPendingDeletes() {
        for p in provider.library.takePendingDeletes() where deleteRuns[p.gameId]?.running != true {
            var run = DeleteRun(game: GameSummary(id: p.gameId, name: p.name), options: .init(sources: p.items.contains(.sources), saves: p.items.contains(.saves)))
            run.steps[.library] = .done; run.running = false
            for item in p.items { run.steps[item] = .failed; run.reasons[item] = DeleteReason(kind: "interrupted") }
            deleteRuns[p.gameId] = run
        }
        showPendingDelete()
    }
    private func showPendingDelete() {
        guard libraryNotice == nil, let run = deleteRuns.values.filter({ interrupted($0) }).min(by: { $0.game.name < $1.game.name }) else { return }
        libraryNotice = LibraryNotice(kind: .failed, key: "s2arm.notice.delete.part", name: run.game.name, detail: "\(run.failed.count)", gameID: run.game.id)
    }
    private func interrupted(_ run: DeleteRun) -> Bool { !run.running && run.failed.contains { run.reasons[$0]?.kind == "interrupted" } }
    /// 按 × 关掉提示。上次没移完的那种：不移了，以后不再问，文件留在原处
    func closeLibraryNotice() {
        let id = libraryNotice?.gameID
        libraryNotice = nil
        guard let id, let run = deleteRuns[id], interrupted(run) else { return }
        deleteRuns[id] = nil
        Task { [provider] in try? await provider.forgetDelete(id) }
        showPendingDelete()
    }

    /// 存档删了：忘掉上次和 iCloud 同步到哪。留着的话，下次同步会以为这台还是那份。只改本机的记录，同步文件夹里的一概不动
    static func forgetCloudBase(_ id: String, in defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("S2ASaveSync.base.") && key.hasSuffix("." + id) { defaults.removeObject(forKey: key) }
    }
}

struct DeleteGameSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    let game: GameSummary
    /// 两个勾选每次打开都从没勾开始
    @State private var options = DeleteOptions()
    @State private var stopping = false
    @State private var plan: DeletePlan?
    /// 打开那一刻还有没有任务：问着的时候任务做完了、按下删除以后，窗口都不换高度
    @State private var asked: Bool?
    private var text: TaskText { TaskText(loc: loc) }
    /// 起不来的那次什么都没删：照样停在选择
    private var run: DeleteRun? { model.deleteRuns[game.id].flatMap { $0.error.isEmpty ? $0 : nil } }

    var body: some View {
        let left = model.gameTasks(game.id), asking = asked ?? !left.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            HStack { LauncherSheetHeading(loc.t("task.delete.title"), game: game.name); Spacer(minLength: LauncherTheme.Space.medium); status }.launcherSheetHeader()
            VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                if run == nil, asking {
                    if !left.isEmpty { Text(left.count == 1 ? loc.t("task.delete.left.one") : fill("task.delete.left", "\(left.count)")).font(LauncherTheme.TypeStyle.detailStrong) }
                    option(false, "task.delete.wait", fill("task.delete.wait.note", names(left)))
                    option(true, "task.delete.stop", fill("task.delete.stop.note", names(left)))
                }
                HStack(spacing: LauncherTheme.Space.small) {
                    if run != nil { Text(loc.t("delete.library")) }
                    else if let plan { Text(fill("delete.library.frees", FreeSpaceView.size(plan.gameBytes))) }
                    else { Text(loc.t("delete.library")); LauncherSpinner() }
                    Spacer(minLength: 0)
                    if run != nil { state(.library) }
                }
                .font(LauncherTheme.TypeStyle.detailStrong)
                row(.sources, "delete.sources", sourcesNote.text, sourcesNote.warn, on: $options.sources, bytes: plan?.sourcesBytes, empty: plan?.sourcesGone == true)
                row(.saves, "delete.saves", loc.t("delete.saves.note"), false, on: $options.saves, bytes: plan?.savesBytes, empty: plan?.savesBytes == 0)
                if game.onPhone { Text(loc.t("home.delete.onPhone")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap() }
            }
            .launcherSheetBody()
            Spacer(minLength: 0)
            LauncherSheetFooter {
                Text(note).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap().layoutPriority(1)
                Spacer(minLength: 0)
                Button(loc.t(run == nil ? "task.cancel" : "action.close"), icon: "xmark") { dismiss() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerShortcut(.back).controllerID("delete.cancel")
                if let run, !run.running {
                    if !run.failed.isEmpty {
                        Button(loc.t("space.retry"), icon: "arrow.clockwise") { model.retryDelete(game.id) }.controllerButtonStyle(LauncherPrimaryButtonStyle()).controllerID("delete.retry")
                    }
                } else {
                    Button(loc.t("task.delete.go"), icon: "trash") { go() }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger)).disabled(run != nil).controllerID("delete.go")
                }
            }
            .overlay(alignment: .top) { LauncherSheetRule() }
        }
        .launcherSheet(.form, height: nil, minHeight: asking ? 432 : 290)
        .accessibilityElement(children: .contain).accessibilityIdentifier("delete.sheet")
        .task {
            if asked == nil { asked = !left.isEmpty }
            if run == nil { plan = try? await model.provider.deletePlan(game.id) }   // 量不出来就不写大小，照样能删
        }
        .onDisappear { model.deleteSheetClosed(game.id) }
    }

    private func go() {
        let stop = stopping && !model.gameTasks(game.id).isEmpty
        model.deleteGame(game, stopping: stop, options: options, bytes: plan?.gameBytes ?? 0)
        if model.deleteRuns[game.id] == nil { dismiss() }   // 排在任务后面：轮到时照顶部提示走
    }

    @ViewBuilder private var status: some View {
        if let run {
            if run.running { LauncherSheetProgress(text: fill("space.deleting", "\(min(run.index, run.count))", "\(run.count)"), value: Double(run.index) / Double(max(1, run.count)), id: "delete.status") }
            else if !run.failed.isEmpty { LauncherSheetStatus(text: fill("delete.failed.count", "\(run.failed.count)"), id: "delete.status") }
            else { LauncherSheetStatus(text: loc.t("delete.done"), ok: true, id: "delete.status") }
        } else if let error = model.deleteRuns[game.id]?.error {
            LauncherSheetStatus(text: loc.t("sheet.status.free"), reason: error, hint: model.hints[error] ?? "", id: "delete.status")
        }
    }

    /// 左下那一句
    private var note: String {
        guard let run else { return loc.t(options.sources ? options.saves ? "delete.note.both" : "delete.note.sources" : options.saves ? "delete.note.saves" : "delete.note.none") }
        if run.running { return loc.t("delete.leave") }
        if !run.failed.isEmpty { return loc.t(run.failed.contains { run.reasons[$0]?.kind == "unmounted" } ? "delete.again.drive" : "delete.again") }
        return run.trashed > 0 ? fill("delete.trash.frees", FreeSpaceView.size(run.trashed)) : ""
    }

    private var sourcesNote: (text: String, warn: Bool) {
        guard run == nil, let plan else { return (loc.t("delete.sources.note"), false) }
        if plan.sourcesGone { return (loc.t("originals.moved"), false) }
        if !plan.volume.isEmpty { return (fill("delete.reason.unmounted.sources", plan.volume), true) }
        if !plan.sharedWith.isEmpty { return (fill("delete.shared", plan.sharedWith.joined(separator: loc.t("task.and"))), true) }
        return (loc.t("delete.sources.note"), false)
    }

    /// 原件 / 存档那一行：选择时是勾选框、大小；删的时候换成状态，没移成的下面写原因
    private func row(_ item: DeleteRun.Item, _ title: String, _ note: String, _ warn: Bool, on: Binding<Bool>, bytes: Int64?, empty: Bool) -> some View {
        let why = run?.steps[item] == .failed ? run?.reasons[item].map { reason($0, item) } : nil
        return HStack(spacing: LauncherTheme.Space.medium) {
            VStack(alignment: .leading, spacing: 2) {
                if run == nil { Toggle(loc.t(title), isOn: on).toggleStyle(PadToggleStyle(.checkbox)).controllerID(title).disabled(empty) }
                else { Text(loc.t(title)) }
                Text(why ?? note).foregroundStyle(why != nil ? LauncherPalette.danger : warn ? LauncherPalette.warning : LauncherTheme.Colors.secondary).launcherWrap()
                    .padding(.leading, run == nil ? 22 : 0)   // 和勾选框右边的字对齐
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            if run != nil { state(item) } else {
                if item == .sources, let paths = plan?.sourcePaths, !paths.isEmpty {
                    Button(loc.t("task.reveal"), icon: "folder") { NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) }) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerID("delete.reveal").fixedSize()
                }
                if let bytes { Text(FreeSpaceView.size(bytes)).monospacedDigit().foregroundStyle(LauncherTheme.Colors.secondary) }
            }
        }
        .font(LauncherTheme.TypeStyle.detail)
    }

    /// 一项右边的状态
    @ViewBuilder private func state(_ item: DeleteRun.Item) -> some View {
        if let run {
            Group {
                switch run.steps[item] {
                case _ where !run.has(item): Text(loc.t("delete.kept")).foregroundStyle(LauncherTheme.Colors.secondary)
                case nil: Text(loc.t("delete.waiting")).foregroundStyle(LauncherTheme.Colors.secondary)
                case .deleting:
                    HStack(spacing: LauncherTheme.Space.small) {
                        LauncherSpinner()
                        Text(item == .library ? sized("space.row.deleting", run.bytes) : loc.t("delete.trashing")).launcherProcessing()
                    }
                case .done: outcome(item != .library ? loc.t("delete.trashed") : run.freeing > 0 ? fill("delete.freeing", FreeSpaceView.size(run.freeing)) : run.freed > 0 ? String(format: loc.t("s2arm.space.freed"), FreeSpaceView.size(run.freed)) : sized("space.row.deleted", 0), "checkmark", LauncherPalette.ready)
                case .failed: outcome(loc.t("delete.row.failed"), "exclamationmark.triangle", LauncherPalette.danger)
                }
            }
            .font(LauncherTheme.TypeStyle.detail).monospacedDigit().fixedSize()
        }
    }
    private func outcome(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol).labelStyle(LauncherLabelStyle(iconSize: LauncherTheme.IconSize.small)).foregroundStyle(color)
    }
    /// 不知道多大就不写大小
    private func sized(_ key: String, _ bytes: Int64) -> String {
        bytes > 0 ? fill(key, FreeSpaceView.size(bytes)) : loc.t(key).replacingOccurrences(of: " {0}", with: "").replacingOccurrences(of: "{0} ", with: "").replacingOccurrences(of: "{0}", with: "")
    }

    private func reason(_ r: DeleteReason, _ item: DeleteRun.Item) -> String {
        switch r.kind {
        case "unmounted": fill("delete.reason.unmounted." + item.rawValue, r.volume)
        case "noTrash", "denied", "interrupted": loc.t("delete.reason." + r.kind)
        default: loc.t("delete.reason.failed")
        }
    }
    private func fill(_ key: String, _ values: String...) -> String {
        values.enumerated().reduce(loc.t(key)) { $0.replacingOccurrences(of: "{\($1.offset)}", with: $1.element) }
    }

    /// 出包、安装到 iPhone……同一句的不重复写
    private func names(_ tasks: [LauncherTask]) -> String {
        var seen = Set<String>()
        return tasks.map { $0.device == nil ? text.noun($0) : text.sub($0) }.filter { seen.insert($0).inserted }.joined(separator: loc.t("task.and"))
    }
    private func option(_ value: Bool, _ key: String, _ note: String) -> some View {
        LauncherRadioRow(selected: stopping == value, action: { stopping = value }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(loc.t(key)).font(LauncherTheme.TypeStyle.body)
                Text(note).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
            }
        }
        .controllerID(key)
    }
}
