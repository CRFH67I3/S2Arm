// S2Arm（不是上游文件）：释放空间（spaceSurvey / spaceFree 作业）。列这款可删的 5 项（解包、中间产物、着色器缓存、Mac 运行版本、
// iPhone 包），每项给大小与「删了会怎样」（作业层定句），可勾选；存档、日志只显示大小、不能删。底部是勾选合计与「释放」：
// 直接删除、不进废纸篓，点了先二次确认；删完重读大小并显示释放了多少。有作业在跑时「释放」置灰，作业层拒绝时显示它的原话。
// 从某一款的菜单进来有三个分页：存储总览、存档（SavesTab）、释放空间；停在哪一页看入口。从设置进来（没有指定哪一款）：先是总览，没有分页，点某一款才进它的释放空间，「返回」回总览（游戏库结构 v3「查」，StorageOverview.swift）：各存放位置占用 / 剩余、公共文件、各款大小。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct FreeSpaceView: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @Environment(\.padControls) private var padControls
    @Environment(\.dismiss) private var dismiss
    /// 从哪一款进来；`allGames` = 设置页的「存储总览」，没有指定哪一款
    let entry: String
    enum Tab: String { case overview, saves, game }
    /// 去设置里的 iCloud 同步那一列，关掉后回到存档分页
    var openCloudSettings: () -> Void = {}
    /// 拖到卡片上的存档：打开就选它来恢复
    let file: URL?
    init(model: S2ArmLauncherModel, entry: String, tab: Tab = .game, file: URL? = nil, openCloudSettings: @escaping () -> Void = {}) {
        self.model = model; self.entry = entry; self.file = file; self.openCloudSettings = openCloudSettings
        _tab = State(initialValue: tab)
    }
    static let allGames = "*"
    @State private var picked: StorageOverview.Game?
    @State private var last: String?   // 上一次从总览点进去的那款
    private var fromSettings: Bool { entry == Self.allGames }
    private var gameID: String { picked?.id ?? entry }
    @State private var chosen: Set<String> = []
    @State private var confirming = false
    @State private var tab: Tab
    private var overviewMode: Bool { picked == nil && (fromSettings || tab == .overview) }
    private var savesMode: Bool { tabbed && tab == .saves }
    /// 有分页：从某一款的菜单进来、又没有从总览点进别的款
    private var tabbed: Bool { !fromSettings && picked == nil }
    /// 总览量的最新；还没读过总览就用游戏库里记的
    private var sizes: GameSizes? { model.overview?.games.first { $0.id == gameID }?.sizes ?? game?.sizes ?? picked?.sizes }

    private var game: GameSummary? { model.games.first { $0.id == gameID } }
    private var space: GameSpace? { model.space?.gameId == gameID ? model.space : nil }
    private var total: Int64 { space?.bytes(of: chosen) ?? 0 }
    /// 正在删、或刚删完的这一款；别款的不在这页显示
    private var run: S2ArmLauncherModel.SpaceRun? { model.spaceRun?.gameID == gameID ? model.spaceRun : nil }
    private var canFree: Bool { !chosen.isEmpty && total > 0 && !model.busy && !model.spaceFreeing && !model.spaceLoading }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
            HStack {
                // 总览不针对某一款；单款页的游戏名跟在标题后。
                LauncherSheetHeading(tabbed ? storage("sheet") : overviewMode ? storage("title") : loc.t("s2arm.space.title"),   // 有分页时两页同一个标题，右边写哪一款或「全部游戏」
                                     game: overviewMode ? loc.t("home.group.all") : game?.name ?? space?.name ?? picked?.name ?? gameID)
                Spacer(minLength: 12)
                if model.spaceFreeing, let note = model.lockWaitNote { Text(loc.backend(note)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary) }
                if overviewMode {
                    if model.overviewLoading {
                        let step = model.overviewStep
                        LauncherSheetProgress(text: step.map { fill("storage.counting", $0.index, $0.count) } ?? storage("loading"), value: step.map { Double($0.index) / Double(max(1, $0.count)) }, id: "space.status")
                    } else if let error = model.overviewError {
                        LauncherSheetStatus(text: loc.t("sheet.status.count"), reason: error, hint: model.hints[error] ?? "", id: "space.status")
                    }
                }
                else if let run, run.running {
                    LauncherSheetProgress(text: fill("space.deleting", min(run.index, run.parts.count), run.parts.count), value: Double(run.index) / Double(max(1, run.parts.count)), id: "space.status")
                }
                else if let run, !run.failed.isEmpty { LauncherSheetStatus(text: fill("space.failed", run.failed.count), reason: run.reason, hint: model.hints[run.reason] ?? "", id: "space.status") }
                else if let error = model.spaceError { LauncherSheetStatus(text: loc.t(space == nil ? "sheet.status.read" : "sheet.status.free"), reason: error, hint: model.hints[error] ?? "", id: "space.status") }
                else if let run { LauncherSheetStatus(text: String(format: loc.t("s2arm.space.freed"), Self.size(run.freed)), ok: true, id: "space.status") }
                else if model.spaceLoading { LauncherSpinner() }
            }
            // 切换单独一行，与页头和内容左对齐。两段都是固定的短词，不放游戏名。
            if tabbed {
                LauncherTabs(options: [(Tab.overview.rawValue, storage("title")), (Tab.saves.rawValue, loc.t("save.tab")), (Tab.game.rawValue, loc.t("s2arm.space.title"))],
                                  selection: tab.rawValue, idPrefix: "space.mode.", symbols: ["overview": "internaldrive", "saves": "tray", "game": "trash"]) { tab = Tab(rawValue: $0) ?? .game }
            }
            }
            .launcherSheetHeader(tabbed ? .tabs : .title)
            if savesMode { SavesTab(model: model, desk: model.saveDesk(entry), openSettings: openCloudSettings) } else {
            ScrollViewReader { proxy in
                LauncherSheetScroll {
                    LauncherGroups(label: loc.groupLabelNarrow) {
                        if overviewMode {
                            StorageOverviewSection(model: model, openGame: pick)
                        } else {
                            if let sizes { GameUsageSection(sizes: sizes) }   // 手上已有的大小先给，不等可以删除的清单读完
                            if let space {
                                CardGroup(loc.t("s2arm.space.parts"), footnote: space.sharedBytes > 0 ? String(format: loc.t("s2arm.space.sharedNote"), Self.size(space.sharedBytes)) : "") {
                                    if space.parts.isEmpty { EmptyValueRow() }
                                    ForEach(space.parts) { part in
                                        CardRow(loc.backend(part.title), detail: ["android", "shaders"].contains(part.id) ? loc.t("s2arm.space.\(part.id).detail") : loc.backend(part.rebuild),
                                                accessory: part.id == "android" ? AnyView(LauncherInfoTip(text: loc.t("s2arm.space.android.info"), id: "space.android.info",
                                                                                                                          content: LauncherTipContent(title: loc.backend(part.title), note: loc.t("s2arm.space.android.info")))) : nil) {
                                            trailing(part)
                                        }
                                        if part.id != space.parts.last?.id { CardDivider() }
                                    }
                                }
                                CardGroup(loc.t("s2arm.space.kept"), plain: true) {
                                    if space.kept.isEmpty { EmptyValueRow() }
                                    ForEach(space.kept) { item in
                                        CardRow(keptTitle(item.id)) {
                                            HStack(spacing: LauncherTheme.Space.medium) {
                                                if item.id == "saves", tabbed {
                                                    Button { tab = .saves } label: { Label(loc.t("s2arm.space.saves.open"), systemImage: "tray") }
                                                        .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerID("space.saves.open")
                                                }
                                                Text(Self.size(item.bytes)).font(LauncherTheme.TypeStyle.detail).monospacedDigit().foregroundStyle(.secondary)
                                            }
                                        }
                                        if item.id != space.kept.last?.id { CardDivider() }
                                    }
                                }
                            }
                        }
                    }
                }
                .onAppear {   // 返回总览：停在刚才那一款
                    guard overviewMode, let last else { return }
                    Task { @MainActor in
                        proxy.scrollTo(last, anchor: .center)
                        try? await Task.sleep(for: .milliseconds(80))   // 等滚到了再移焦点：还在画面外的行留不住焦点
                        if let pad = padControls as? LauncherPadNavigation, pad.visible { pad.focus("space.game." + last) }
                    }
                }
                .id(overviewMode ? Self.allGames : gameID)   // 每一页各从最上面开始，不沿用上一页滚到的位置
            }
            }
            LauncherSheetFooter {
                // 总览页没有可删的东西：不显示「已选」与「直接删除」。
                if savesMode {
                    if model.busy, let note = model.lockWaitNote { LauncherSheetNote(loc.backend(note)) }
                    else if model.busy || model.phoneBusy {   // 为什么按钮是灰的：先说状态，再说什么时候能用
                        LauncherStateTag(loc.t(model.playBusy ? "save.state.playing" : "save.state.working"), symbol: model.playBusy ? "gamecontroller.fill" : "hourglass").layoutPriority(1)
                        LauncherSheetNote(loc.t(model.playBusy ? "save.state.playing.note" : "save.state.working.note"))
                    }
                } else if !overviewMode {
                    VStack(alignment: .leading, spacing: 4) {
                        if let run, run.running {
                            Text(fill("space.total.deleting", Self.size(run.total))).font(LauncherTheme.TypeStyle.section).monospacedDigit().launcherProcessing()
                            Text(loc.t("space.leave")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary)
                        } else if retry {
                            Text(String(format: loc.t("s2arm.space.freed"), Self.size(run?.freed ?? 0))).font(LauncherTheme.TypeStyle.section).monospacedDigit()
                            Text(loc.t("space.retry.note")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary)
                        } else {
                            Text(String(format: loc.t("s2arm.space.total"), Self.size(total))).font(LauncherTheme.TypeStyle.section).monospacedDigit()
                            Text(loc.t("s2arm.space.warn")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(chosen.isEmpty ? LauncherTheme.Colors.secondary : LauncherPalette.danger)   // 选了要删的才标红
                        }
                        if model.busy { Text(loc.t("s2arm.space.busy")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary) }
                    }
                }
                Spacer(minLength: 8)
                if overviewMode {
                    Button(storage("refresh"), icon: "arrow.clockwise") { model.loadOverview() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(model.overviewLoading).controllerShortcut(.secondary)
                }
                Button { back() } label: {
                    if picked == nil { Label(loc.t("action.close"), systemImage: "xmark") } else { Label(loc.t("home.back"), systemImage: "chevron.left") }
                }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerShortcut(.rightTrigger, .back, focused: !overviewMode && !savesMode).controllerID("space.close")
                if !overviewMode, !savesMode {
                    if retry, let run {
                        Button { model.freeSpace(gameID, parts: Set(run.failed)) } label: { Label(loc.t("space.retry"), systemImage: "arrow.clockwise") }
                            .controllerButtonStyle(LauncherPrimaryButtonStyle()).disabled(model.busy || model.spaceFreeing).controllerShortcut(.rightTrigger).controllerID("space.retry")
                    } else {
                        Button { confirming = true } label: { Label(loc.t("s2arm.space.free"), systemImage: "trash") }
                            .controllerButtonStyle(LauncherPrimaryButtonStyle()).disabled(!canFree).controllerShortcut(.rightTrigger)
                    }
                }
            }
        }
        .alert(String(format: loc.t("s2arm.space.confirmTitle"), Self.size(total)), isPresented: $confirming) {
            Button(loc.t("s2arm.space.confirm"), role: .destructive) {
                let parts = chosen
                chosen = []
                model.freeSpace(gameID, parts: parts)
            }
            Button(loc.t("s2arm.job.cancel"), role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
        .onAppear {
            model.cloudConflictInSpace = true
            if !fromSettings { model.loadSpace(entry) }
            if let file { model.saveDesk(entry).take(file) }
        }
        .background(CloudConflictHost(model: model, space: true))
        .launcherSheet(.form, height: fromSettings ? 560 : LauncherTheme.Metrics.storageHeight)
        .onDisappear { model.clearSpaceFreed(); model.cloudConflictInSpace = false }
        .onExitCommand { back() }
    }

    private func pick(_ game: StorageOverview.Game) { chosen = []; model.clearSpaceFreed(); picked = game; last = game.id; model.loadSpace(game.id) }
    /// 从总览点进来的先回总览，其余的关掉
    private func back() {
        guard picked != nil else { dismiss(); return }
        chosen = []; model.clearSpaceFreed(); picked = nil
        if !fromSettings { model.loadSpace(entry) }   // 分页那一款的内容被刚才点的那款换掉了
    }

    private func storage(_ id: String) -> String { BackendText.launcherText("storage." + id, language: loc.lang.sharedCode) }

    private func fill(_ key: String, _ values: any CustomStringConvertible...) -> String {
        values.enumerated().reduce(loc.t(key)) { $0.replacingOccurrences(of: "{\($1.offset)}", with: $1.element.description) }
    }

    /// 有没删完的，而且没有另外勾选：主按钮只重试没删完的
    private var retry: Bool { run?.running == false && run?.failed.isEmpty == false && chosen.isEmpty }

    /// 一项右边：平常是大小和勾选框；正在删、删好了、没删完各写各的。全部删完就回到大小（0 KB）
    @ViewBuilder private func trailing(_ part: SpacePart) -> some View {
        let state = run.flatMap { $0.running || !$0.failed.isEmpty ? $0.steps[part.id] : nil }, bytes = Self.size(run?.bytes[part.id] ?? part.bytes)
        switch state {
        case .deleting: HStack(spacing: LauncherTheme.Space.small) { LauncherSpinner(); Text(fill("space.row.deleting", bytes)).font(LauncherTheme.TypeStyle.detail).monospacedDigit().launcherProcessing() }
        case .done: outcome(fill("space.row.deleted", bytes), "checkmark", LauncherPalette.ready)
        case .failed: outcome(loc.t("space.row.failed"), "exclamationmark.triangle", LauncherPalette.danger)
        case nil:
            HStack(spacing: 12) {
                Text(Self.size(part.bytes)).font(LauncherTheme.TypeStyle.detail).monospacedDigit()
                    .foregroundStyle(part.bytes > 0 ? .primary : .secondary)
                Toggle("", isOn: binding(part.id)).toggleStyle(PadToggleStyle(.checkbox)).labelsHidden()
                    .disabled(part.bytes == 0 || model.spaceFreeing)
                    .accessibilityLabel(loc.backend(part.title))
            }
        }
    }
    private func outcome(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol).font(LauncherTheme.TypeStyle.detail).monospacedDigit().labelStyle(LauncherLabelStyle(iconSize: LauncherTheme.IconSize.small)).foregroundStyle(color)
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { chosen.contains(id) || run?.running == true && run?.parts.contains(id) == true }, set: { on in if on { chosen.insert(id) } else { chosen.remove(id) } })
    }

    /// 勾选的几项（显示名）+「直接删除、不能撤销」。
    private var confirmMessage: String {
        let names = (space?.parts ?? []).filter { chosen.contains($0.id) }.map { loc.backend($0.title) }.joined(separator: loc.t("s2arm.punct.list"))
        return String(format: loc.t("s2arm.space.confirmMessage"), names)
    }

    private func keptTitle(_ id: String) -> String {
        let key = "s2arm.space.kept." + id
        return loc.t(key) == key ? id : loc.t(key)
    }

    /// 字节 → 「1.2 GB」（同访达：十进制）。
    static func size(_ bytes: Int64) -> String {
        bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
