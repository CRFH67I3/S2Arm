// S2Arm（不是上游文件）：原件不在原处时怎么说、什么时候重新核对（批量页、出包页、本机控制口同一套）。
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

extension Array where Element == MissingFile {
    /// 没接上的外接盘，同一块只算一次
    var drives: [String] { reduce(into: []) { if $1.away, !$0.contains($1.volume) { $0.append($1.volume) } } }

    /// 一句话：盘没接上写盘名，盘在就是文件被挪走了
    func sentence(_ loc: Localizer) -> String {
        drives.isEmpty ? loc.t("originals.moved") : loc.t("originals.blockDrive").replacingOccurrences(of: "{0}", with: drives.joined(separator: loc.t("batch.list")))
    }

    /// 悬停提示：标题、盘或位置、文件（最多三个）、怎么办
    func tip(_ loc: Localizer) -> LauncherTipContent {
        func fill(_ key: String, _ value: String) -> String { loc.t("originals." + key).replacingOccurrences(of: "{0}", with: value) }
        var folders: [String] = []
        for f in self where !f.folder.isEmpty && !folders.contains(f.folder) { folders.append(f.folder) }
        let place = drives.isEmpty ? (loc.t("originals.place"), folders.joined(separator: "\n"))
            : (loc.t("originals.drive"), drives.map { fill("driveOff", $0) }.joined(separator: "\n"))
        let names = prefix(3).map(\.name) + (count > 3 ? [fill("more", "\(count - 3)")] : [])
        var tip = LauncherTipContent(title: count > 1 ? fill("titleMany", "\(count)") : loc.t("originals.title"),
                                     foot: loc.t(drives.isEmpty ? "originals.footMoved" : "originals.footDrive"),
                                     rows: (place.1.isEmpty ? [] : [place]) + [(loc.t("originals.file"), names.joined(separator: "\n"))])
        tip.footRule = false
        return tip
    }
}

/// 一块盘没接上，或刚接回来
struct BatchDrive: Identifiable, Equatable {
    let name: String
    var count: Int
    var back = false
    /// 接回来时把玩家的勾还原了
    var restored = false
    var id: String { name }
}

extension S2ArmLauncherModel {
    /// 接回来那一条留多久
    nonisolated static let driveBackShows: Duration = .seconds(8)

    /// 重新核对原件在不在。核对完之前按「拿不准」处理：不停用开始，交给作业核实
    func checkOriginals() {
        guard libraryLoaded else { return }
        originalsChecked = false
        for i in batchDraft.indices where !batchDraft[i].originals.isEmpty { batchDraft[i].checking = true }
        refresh()
    }

    /// 外接盘接上 / 退出：重读游戏库
    func watchVolumes(_ center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    if self?.relink?.running == false { self?.relink = nil }   // 盘变了，上次找的结果不算数
                    self?.checkOriginals()
                }
            }
        }
    }

    /// 批量页上没接上的盘，各影响几款
    var batchDrivesOff: [BatchDrive] {
        var out: [BatchDrive] = []
        for row in batchDraft {
            for name in row.originals.drives {
                if let i = out.firstIndex(where: { $0.name == name }) { out[i].count += 1 } else { out.append(BatchDrive(name: name, count: 1)) }
            }
        }
        return out
    }

    /// 重读游戏库之后：批量清单跟着更新，原件回来的款把刚才取消的勾还原
    func syncBatchOriginals() {
        guard batchShown else { return }
        let before = batchDrivesOff.map(\.name), cells = batchCells()
        var rows = batchDraft, back: [String: Set<String>] = [:]
        for i in rows.indices {
            guard let g = games.first(where: { $0.id == rows[i].id }) else { continue }
            rows[i].problem = batchProblem(g)
            for name in rows[i].originals.drives where g.missingFiles.isEmpty && !relocated.contains(g.id.uppercased()) { back[name, default: []].insert(g.id) }
            rows[i].setOriginals(g.missingFiles, cells[g.id] ?? [:])
        }
        if rows != batchDraft { batchDraft = rows }
        seedBatch()
        let off = batchDrivesOff.map(\.name)
        batchDrivesBack.removeAll { off.contains($0.name) }
        for name in before where !off.contains(name) {
            guard let ids = back[name], !ids.isEmpty else { continue }
            let drive = BatchDrive(name: name, count: ids.count, back: true, restored: batchDraft.contains { ids.contains($0.id) && !$0.picked.isEmpty })
            batchDrivesBack.removeAll { $0.name == name }; batchDrivesBack.append(drive)
            Task { [weak self] in
                try? await Task.sleep(for: Self.driveBackShows)
                self?.batchDrivesBack.removeAll { $0 == drive }
            }
        }
    }

    func batchProblem(_ g: GameSummary) -> String? {
        if !g.missingFiles.isEmpty { return "originals" }
        return !g.buildable ? Self.requirementsText(g) : (g.needsKeys && provider.library.keysReady == false) ? "keys" : nil
    }
}

/// 选择新位置：在玩家选的文件夹里找缺原件的几款
struct RelinkRun: Equatable {
    /// 开始时缺原件的几款（大写）
    let ids: [String]
    /// 在出包页按的：结果写在那一页的底栏
    let export: Bool
    var step = RelinkStep()
    var running = true, stopped = false
    var failure: String?
}

extension S2ArmLauncherModel {
    /// 选文件夹（或直接选文件），取消就什么都不变
    func chooseOriginals(_ ids: [String], message: String, export: Bool = false) {
        let panel = NSOpenPanel()
        panel.message = message
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        guard LauncherWindowPresenter.current.runPanel(panel) == .OK, !panel.urls.isEmpty else { return }
        findOriginals(ids, in: panel.urls, export: export)
    }

    func findOriginals(_ ids: [String], in urls: [URL], export: Bool = false) {
        relinking?.cancel()
        let run = RelinkRun(ids: ids.map { $0.uppercased() }, export: export), key = UUID()
        relink = run; relinkKey = key
        relinking = Task { [weak self] in
            guard let self else { return }
            let sink = EventSink { [weak self] event in
                guard let step = RelinkStep(event) else { return }
                Task { @MainActor in if self?.relinkKey == key { self?.takeRelink(step) } }
            }
            var failure: String?, last: RelinkStep?
            do { last = try await self.provider.relink(gameIds: ids, paths: urls, events: sink) }
            catch { failure = (error as? JobFailure)?.errorDescription ?? error.localizedDescription }
            guard self.relinkKey == key else { return }
            if let last { self.takeRelink(last) }
            self.relink?.running = false
            if self.relink?.stopped == false { self.relink?.failure = failure }
            if self.relinkLeft == 0, failure == nil {   // 都找到了：说一声就收起
                try? await Task.sleep(for: Self.driveBackShows)
                if self.relinkKey == key { self.relink = nil }
            }
        }
    }

    /// 找到一款算一款：当场重读，勾选框和原来的勾跟着恢复
    private func takeRelink(_ step: RelinkStep) {
        guard relink != nil else { return }
        let more = Set(step.found).subtracting(relocated)
        relink?.step = step
        if !more.isEmpty { relocated.formUnion(more); refresh() }
    }

    func stopRelink() { guard relink?.running == true else { return }; relink?.running = false; relink?.stopped = true; relinking?.cancel() }

    /// 还缺几款：盘中途接回来的不算
    var relinkLeft: Int {
        guard let r = relink else { return 0 }
        return games.filter { !$0.missingFiles.isEmpty && r.ids.contains($0.id.uppercased()) && !r.step.found.contains($0.id.uppercased()) }.count
    }
}

/// 原件的状态和「选择新位置」：批量页在大标题右边，出包页在底栏左边。一律一行，放不下时先省略盘名中间，再把按钮收成图标
struct OriginalsStatus: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject private var loc: Localizer
    /// 出包页那一款；nil = 批量页
    var game: GameSummary?

    private struct Part { var text: String, name = "", color: Color, symbol: String?; var tip: LauncherTipContent? = nil }

    var body: some View {
        let parts = parts, busy = run?.running == true, button = busy || !missing.isEmpty && !parts.allSatisfy { $0.color == LauncherPalette.ready }
        if !parts.isEmpty {
            ViewThatFits(in: .horizontal) {
                line(parts, .whole, button: button ? .full : .none)
                line(parts, .name, button: button ? .full : .none)
                line(parts, .name, button: button ? .icon : .none)
                line(parts, .any, button: button ? .icon : .none)
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier("originals.status")
        }
    }

    private var run: RelinkRun? { model.relink.flatMap { $0.export == (game != nil) && (game == nil || $0.ids == [game!.id.uppercased()]) ? $0 : nil } }
    private var missing: [String] { game.map { $0.missingFiles.isEmpty ? [] : [$0.id] } ?? model.batchDraft.filter { !$0.originals.isEmpty }.map(\.id) }
    private func t(_ key: String, _ args: String..., one: Bool = false) -> String {
        args.enumerated().reduce(loc.t(key + (one ? ".one" : ""))) { $0.replacingOccurrences(of: "{\($1.offset)}", with: $1.element) }
    }

    private var parts: [Part] {
        let danger = LauncherPalette.danger, ready = LauncherPalette.ready, alert = "exclamationmark.triangle"
        func bad(_ text: String, _ tip: LauncherTipContent? = nil) -> Part { Part(text: text, color: danger, symbol: alert, tip: tip) }
        if let r = run {
            let n = r.step.found.count, left = model.relinkLeft
            if r.running { return [Part(text: t("relink.checking", "\(n)", "\(r.ids.count)", one: n < 2), color: LauncherTheme.Colors.text, symbol: nil)] }
            if let why = r.failure { let text = loc.backend(why); return [bad(text, LauncherTipContent(title: text))] }
            if left == 0 { return n == 0 ? [] : [Part(text: t("relink.ready", "\(n)", one: n == 1), color: ready, symbol: "checkmark")] }
            let lack = t("relink.missing", "\(left)", one: left == 1)
            if n == 0, !r.stopped {
                if let game, let old = r.step.older[game.id.uppercased()] { return [bad(loc.t("batch.originals.away") + t("relink.older", old), game.missingFiles.tip(loc))] }
                return [Part(text: "{0} · " + lack, name: loc.t("relink.nothing"), color: danger, symbol: alert)]
            }
            return (r.stopped ? [Part(text: loc.t("relink.stopped"), color: LauncherTheme.Colors.secondary, symbol: nil)] : [])
                + (n > 0 ? [Part(text: t("relink.found", "\(n)", one: n == 1), color: ready, symbol: "checkmark")] : []) + [bad(lack)]
        }
        if let game { return game.missingFiles.isEmpty ? [] : [bad(game.missingFiles.sentence(loc), game.missingFiles.tip(loc))] }
        if let d = model.batchDrivesBack.last {
            return [Part(text: loc.t("batch.drive.on" + (d.count == 1 ? ".one" : "")).replacingOccurrences(of: "{1}", with: "\(d.count)"), name: d.name, color: ready, symbol: "checkmark",
                         tip: d.restored ? LauncherTipContent(title: loc.t("batch.drive.on.note")) : nil)]
        }
        let off = model.batchDrivesOff
        if let d = off.first, off.count == 1 {
            return [Part(text: loc.t("batch.drive.off" + (d.count == 1 ? ".one" : "")).replacingOccurrences(of: "{1}", with: "\(d.count)"), name: d.name, color: danger, symbol: alert,
                         tip: LauncherTipContent(title: t("originals.driveOff", d.name), foot: loc.t("batch.drive.off.note")))]
        }
        if !off.isEmpty {
            let n = model.batchDraft.filter { !$0.originals.drives.isEmpty }.count, title = t("batch.drive.many", "\(off.count)", "\(n)", one: n == 1)
            return [bad(title, LauncherTipContent(title: title, foot: loc.t("originals.footDrive"), rows: off.map { ($0.name, t("batch.drive.games", "\($0.count)", one: $0.count == 1)) }))]
        }
        let n = missing.count
        return n == 0 ? [] : [bad(t("batch.originals.moved", "\(n)", one: n == 1))]
    }

    private enum ButtonLook { case none, full, icon }
    /// 省略哪里：都不省略、只省略盘名、整句都能省略
    private enum Cut { case whole, name, any }

    private func line(_ parts: [Part], _ cut: Cut, button: ButtonLook) -> some View {
        HStack(spacing: parts.count > 1 ? LauncherTheme.Space.medium : LauncherTheme.Space.small) {
            ForEach(parts.indices, id: \.self) { i in part(parts[i], cut, tight: button != .full) }
            if button != .none { pick(icon: button == .icon) }
        }
    }

    private func part(_ p: Part, _ short: Cut, tight: Bool) -> some View {
        HStack(spacing: 6) {
            if run?.running == true { LauncherSpinner() }
            if let symbol = p.symbol { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).accessibilityHidden(true) }
            Group {
                if run?.running == true { Text(p.text).monospacedDigit().launcherProcessing() }
                else if short == .any, p.name.isEmpty { Shrink(least: 120) { Text(p.text).truncationMode(.tail) } }
                else if short != .whole, let cut = p.text.range(of: "{0}") {   // 只省略中间那段（盘名），几款一直看得到
                    HStack(spacing: LauncherTheme.Space.xSmall) {
                        if cut.lowerBound > p.text.startIndex { Text(p.text[..<cut.lowerBound].trimmingCharacters(in: .whitespaces)).fixedSize() }
                        Shrink(least: tight ? 56 : 150) { Text(p.name).truncationMode(.middle) }
                        Text(p.text[cut.upperBound...].trimmingCharacters(in: .whitespaces)).fixedSize()
                    }
                } else { Text(p.text.replacingOccurrences(of: "{0}", with: p.name)) }
            }
            .font(LauncherTheme.TypeStyle.detailStrong).lineLimit(1)
        }
        .foregroundStyle(p.color)
        .launcherTooltip(p.tip?.title ?? "", content: p.tip)
        .accessibilityElement(children: .ignore).accessibilityLabel(p.text.replacingOccurrences(of: "{0}", with: p.name)).accessibilityIdentifier("originals.text")
    }

    @ViewBuilder private func pick(icon: Bool) -> some View {
        let busy = run?.running == true, title = loc.t(busy ? "task.stop" : "relink.pick")
        Button { if busy { model.stopRelink() } else { model.chooseOriginals(missing, message: loc.t("relink.panel"), export: game != nil) } } label: {
            if icon { Image(systemName: busy ? "stop.fill" : "folder") } else { Label(title, systemImage: busy ? "stop.fill" : "folder") }
        }
        .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: busy ? LauncherPalette.danger : nil, size: .compact)).controllerID("originals.pick").fixedSize()
        .launcherTooltip(icon ? title : "").accessibilityLabel(title).accessibilityIdentifier("originals.pick")
    }
}

/// 平时照字的宽，放不下时能缩到 `least`
private struct Shrink: Layout {
    let least: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let full = subviews[0].sizeThatFits(.unspecified)
        return CGSize(width: min(full.width, max(proposal.width ?? least, min(least, full.width))), height: full.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
