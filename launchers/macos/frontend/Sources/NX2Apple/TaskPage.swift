// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 任务整页：左边清单（出包、装置两页），右边选中那一件的进度、结果和详细记录。离开这一页不会停任务。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 任务上写的字：清单、详情、停止确认共用
@MainActor struct TaskText {
    let loc: Localizer

    static func verb(_ t: LauncherTask) -> String {
        switch t.kind {
        case .export, .prepare: return t.device == nil ? "pack" : "send"
        case .install: return t.device == nil ? "export" : "install"
        case .pushSelected: return "update"
        case .installUpdate: return t.device == nil ? "export" : "update"
        case .installRemove: return "remove"
        case .installRestore: return "restore"
        case .installTV: return "install"
        case .exportTV: return "export"
        case .phoneIdentity: return "identity"
        case .delete: return "delete"
        case .moveGame: return "move"
        case .clearCache: return "clear"
        case .importGames: return "import"
        case .setupLibrary: return "library"
        default: return "tool"
        }
    }
    /// 重做的出包单独叫「重新出包」
    private static func word(_ t: LauncherTask) -> String { let v = verb(t); return v == "pack" && t.rebuild ? "rebuild" : v }
    func noun(_ t: LauncherTask) -> String { loc.t("task.verb." + Self.word(t)) }
    /// 「{0}」换成这件事的名字；拼音文字的动作名放在句子中间时小写
    func about(_ key: String, _ t: LauncherTask) -> String {
        let s = loc.t(key), n = noun(t)
        return s.replacingOccurrences(of: "{0}", with: s.hasPrefix("{0}") ? n : n.prefix(1).lowercased() + n.dropFirst())
    }
    func name(_ t: LauncherTask) -> String {
        switch t.kind {
        case .installUpdate, .installRestore, .phoneIdentity: return "S2Arm"
        case .downloadMetal, .downloadIosPlatform, .installDotnet: return loc.backend(t.name)
        default: return t.name.isEmpty ? noun(t) : t.name
        }
    }
    /// 清单那一行小字
    func status(_ t: LauncherTask) -> String {
        switch t.state {
        case .running: return items(t) ?? t.fraction.map { noun(t) + " \(Int($0 * 100))%" } ?? about("task.doing", t)
        case .stopping: return loc.t("task.stopping")
        case .waiting(let w): return loc.t("task.wait." + w.reason.rawValue)
        case .queued: return loc.t(!t.note.isEmpty ? t.note : Self.verb(t) == "pack" ? "task.queued." + Self.word(t) : "task.queued")
        case .completed: return about("task.done.verb", t)
        case .failed: return t.session?.wrong(in: t) == .reconnect ? loc.t("task.wait.lost") : about("task.failed", t)
        case .cancelled: return loc.t(t.note.isEmpty ? "task.cancelled" : t.note)
        }
    }
    /// 「正在删除… 2 / 3 项」
    func items(_ t: LauncherTask) -> String? {
        t.items.map { loc.t("space.deleting").replacingOccurrences(of: "{0}", with: "\($0.done)").replacingOccurrences(of: "{1}", with: "\($0.count)") }
    }
    func color(_ t: LauncherTask) -> Color {
        switch t.state {
        case .waiting: return LauncherPalette.warning
        case .failed: return LauncherPalette.danger
        case .completed: return LauncherPalette.ready
        case .running: return LauncherPalette.cream
        default: return LauncherTheme.Colors.secondary
        }
    }
    /// 时间的完整说法：鼠标停上去、VoiceOver 念的
    func time(_ t: LauncherTask) -> String {
        loc.t(t.state == .queued ? "task.time.added" : t.state.live ? "task.time.started" : "task.time.ended")
            .replacingOccurrences(of: "{0}", with: LauncherClock.full(t.time, locale: LauncherClock.locale(loc.lang.code)))
    }
    /// 详情标题旁边：做什么、做到哪台
    func sub(_ t: LauncherTask) -> String {
        guard let device = t.device else {
            return ([noun(t)] + (t.platforms.isEmpty ? [] : [t.platforms.map { $0.title(loc) }.joined(separator: loc.t("task.and"))])).joined(separator: " · ")
        }
        return loc.t("task.sub." + Self.verb(t)).replacingOccurrences(of: "{0}", with: deviceName(device))
            .replacingOccurrences(of: "{1}", with: restoreLabel(t.session?.version ?? "", loc))
    }
    func deviceName(_ d: TaskDevice) -> String { d.name.isEmpty ? (d.kind.isEmpty ? "iPhone / iPad" : d.kind) : d.name }
}

private extension JobSession {
    /// 等重新连线等到超时才没成的
    func wrong(in t: LauncherTask) -> JobWait.Reason? {
        let code = t.push?.code ?? failureCode
        return code == "device_disconnected" ? .reconnect : nil
    }
}

extension ExportPlatform {
    /// 任务里的小图标：Android 用机器人，其余同平台卡
    var mark: String { self == .android ? "android" : symbol }
}

@MainActor extension TaskDevice {
    var symbol: String { tv ? "appletv" : android ? "android" : S2ArmLauncherModel.deviceSymbol(kind) }
}

/// 平台、装置的小图标：平常一律白灰；只有任务清单的平台胶囊照状态上色
struct PlatformMark: View {
    let symbol: String
    var size = LauncherTheme.IconSize.small
    var color = LauncherTheme.Colors.secondary
    var body: some View {
        Group {
            if symbol == "appletv" { AppleTVGlyph(width: size + 6) }
            else if symbol == "android" { AndroidGlyph().scaleEffect((size + 2) / 22).frame(width: size + 2, height: size) }
            else { Image(systemName: symbol).font(.system(size: size, weight: .medium)) }
        }
        .foregroundStyle(color)
    }
}

struct TaskPage: View {
    @ObservedObject var model: S2ArmLauncherModel
    @ObservedObject var covers: CoverCache
    @EnvironmentObject var loc: Localizer
    let install: (String) -> Void
    let freeSpace: (String) -> Void
    let uiLanguage: String
    /// 窄窗口：先看清单，点一行才进详情
    @State private var opened = false
    /// 过了午夜，「14:05」要换成「昨天」
    @State private var day = Date()

    static let listWidth: CGFloat = 376
    static let twoColumns: CGFloat = 1040
    private var text: TaskText { TaskText(loc: loc) }

    var body: some View {
        let all = model.tasks, selected = model.selectedTask(all)
        GeometryReader { area in
            let narrow = area.size.width < Self.twoColumns
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.section) {
                    header(all, back: narrow && opened && selected != nil)
                    if all.isEmpty { empty }
                    else if narrow {
                        if opened, let selected { detail(selected) } else { list(all, selected: nil) }
                    } else {
                        HStack(alignment: .top, spacing: 0) {
                            list(all, selected: selected?.id).frame(width: Self.listWidth)
                            Rectangle().fill(LauncherTheme.Colors.divider).frame(width: 1).frame(maxHeight: .infinity)
                                .padding(.horizontal, LauncherTheme.Space.page).accessibilityHidden(true)
                            if let selected { detail(selected) }
                        }
                    }
                }
                .padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.top, LauncherTheme.Space.page).padding(.bottom, LauncherTheme.Space.section)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1)
                footer(narrow && !opened ? nil : selected)
            }
        }
        .sheet(item: Binding(get: { all.first { $0.id == model.taskConfirm && $0.action != .none } }, set: { if $0 == nil { model.taskConfirm = nil } })) { task in
            TaskConfirmSheet(model: model, task: task).environmentObject(loc)
        }
        .onChange(of: all.first { $0.id == model.taskConfirm }?.action == LauncherTask.Action.none) { over in if over { model.taskConfirm = nil } }   // 问着的时候它做完了，或开始装进手机
        .accessibilityElement(children: .contain).accessibilityIdentifier("tasks.page")
    }

    private func header(_ all: [LauncherTask], back: Bool) -> some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            if back {
                Button { opened = false } label: { Image(systemName: "chevron.left") }.controllerButtonStyle(LauncherIconButtonStyle())
                    .accessibilityLabel(loc.t("task.back")).controllerID("tasks.back").controllerShortcut(.back)
            }
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(loc.t("task.title")).font(LauncherTheme.TypeStyle.page).accessibilityAddTraits(.isHeader)
                if !all.isEmpty { Text(loc.t("task.keep")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: LauncherTheme.Space.medium)
            if !all.isEmpty {
                Button(loc.t("task.clear"), icon: "trash") { model.clearFinishedTasks() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true, size: .compact)).disabled(model.taskHistory.isEmpty)
                    .launcherTooltip(loc.t("task.clear.tip")).controllerID("tasks.clear")
            }
        }
    }

    private var empty: some View {
        VStack(spacing: LauncherTheme.Space.medium) {
            Image(systemName: "square.stack.3d.up").font(.system(size: LauncherTheme.IconSize.large, weight: .light)).foregroundStyle(LauncherTheme.Colors.secondary).accessibilityHidden(true)
            Text(loc.t("task.empty")).font(LauncherTheme.TypeStyle.panelTitle)
            Text(loc.t("task.empty.note")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { model.openBatchSetup() } label: { Label(loc.t("task.batch"), systemImage: "shippingbox") }
                .controllerButtonStyle(LauncherPrimaryButtonStyle()).disabled(model.games.isEmpty)
                .controllerID("tasks.batch").padding(.top, LauncherTheme.Space.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // ---- 清单 ----

    private func list(_ all: [LauncherTask], selected: String?) -> some View {
        let pages = [LauncherTask.Page.pack, .device].filter { p in all.contains { $0.page == p } }
        let page = pages.contains(model.taskPage) ? model.taskPage : pages.first ?? .pack
        let shown = all.filter { $0.page == page }
        return VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            if pages.count > 1 {
                LauncherTabs(options: pages.map { ($0.rawValue, loc.t("task.tab." + $0.rawValue)) }, selection: page.rawValue, idPrefix: "tasks.tab.",
                             symbols: ["pack": "shippingbox", "device": "iphone"],
                             counts: Dictionary(uniqueKeysWithValues: pages.map { p in (p.rawValue, all.filter { $0.page == p }.count) }),
                             alerts: Set(pages.filter { p in all.contains { $0.page == p && $0.state == .failed } }.map(\.rawValue))) { model.showTaskPage(LauncherTask.Page(rawValue: $0) ?? .pack) }
            }
            LauncherScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                    ForEach(LauncherTask.sections(shown), id: \.section) { section, tasks in
                        VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                            HStack(spacing: LauncherTheme.Space.small) {
                                Text(loc.t("task.section." + section.rawValue)).font(LauncherTheme.TypeStyle.captionStrong)
                                Text("\(tasks.count)").font(LauncherTheme.TypeStyle.caption).monospacedDigit()
                            }
                            .foregroundStyle(LauncherTheme.Colors.secondary).padding(.horizontal, LauncherTheme.Space.small)
                            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                            ForEach(tasks) { t in
                                TaskRow(model: model, navigation: model.gamepad, covers: covers, task: t, selected: t.id == selected, day: day) { model.taskSelection = t.id; opened = true }
                            }
                        }
                    }
                }
                .padding(.bottom, LauncherTheme.Space.section)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in day = Date() }
    }

    // ---- 详情 ----

    private func detail(_ t: LauncherTask) -> some View {
        TaskDetail(model: model, covers: covers, task: t, install: install, freeSpace: freeSpace, uiLanguage: uiLanguage).id(t.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // ---- 底栏 ----

    private func footer(_ t: LauncherTask?) -> some View {
        HStack(spacing: LauncherTheme.Space.small) {
            if t?.state == .failed { ContactLinks() }
            Spacer(minLength: LauncherTheme.Space.medium)
            Button { model.closeTasks() } label: { Label(loc.t("s2arm.play.back"), systemImage: "square.grid.2x2") }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)).keyboardShortcut(.cancelAction)
                .controllerID("tasks.library").controllerShortcut(.back, focused: opened)
            if let t { actions(t) }
        }
        .launcherPageFooter().frame(maxWidth: .infinity)
    }

    @ViewBuilder private func actions(_ t: LauncherTask) -> some View {
        switch t.action {
        case .stop:
            Button { model.taskConfirm = t.id } label: { Label(loc.t("task.stop"), systemImage: "stop.fill") }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger, prominent: true)).controllerID("tasks.stop")
        case .cancel:
            Button(loc.t("task.cancel"), icon: "xmark") { model.taskConfirm = t.id }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)).controllerID("tasks.cancel")
        case .none:
            if t.state == .stopping {
                Button(loc.t("task.stopping"), icon: "stop.fill") {}.controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)).disabled(true)
            } else if t.state.live == false, let run = t.session?.export { results(t, run) }
        }
    }

    /// 出好的包接下来做什么：只有一颗奶油色
    @ViewBuilder private func results(_ t: LauncherTask, _ run: ExportRun) -> some View {
        let done = Set(run.platforms.filter { run.outcomes[$0]?.state == .completed })
        let game = model.games.first { $0.id == t.gameID }
        let main: ExportPlatform? = t.state == .completed ? [.ios, .tvos, .android, .mac].first(where: done.contains) : nil
        if done.contains(.mac), let game {
            Button { model.closeTasks(); model.play(game, uiLanguage: uiLanguage) } label: { Label(loc.t("library.play"), systemImage: "play.fill") }
                .modifier(MainButton(main == .mac)).disabled(!model.canPlay(game.id)).controllerID("result.mac.play")
        }
        if done.contains(.android), t.device == nil {
            let o = run.outcomes[.android]
            Button { model.revealAndroidFiles(AndroidResult.folder(folder: o?.folder, s2arm: o?.s2arm)) } label: { Label(loc.t("task.reveal"), systemImage: "folder") }
                .modifier(MainButton(main == .android)).controllerID("result.android.reveal")
        }
        if done.contains(.tvos), let game {
            Button { model.deviceExport = DeviceExportRequest(kind: .appleTV, gameID: game.id) } label: { Label(loc.t("task.installTV"), systemImage: "appletv") }
                .modifier(MainButton(main == .tvos)).controllerID("result.tvos.install")
        }
        if done.contains(.ios), let id = t.gameID {
            Button { install(id) } label: { Label(loc.t("task.verb.install"), systemImage: "iphone") }
                .modifier(MainButton(main == .ios)).controllerID("result.ios.install")
        }
    }

    private struct MainButton: ViewModifier {
        let main: Bool
        init(_ main: Bool) { self.main = main }
        func body(content: Content) -> some View {
            if main { content.controllerButtonStyle(LauncherPrimaryButtonStyle(prominent: true)).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger) }
            else { content.controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)) }
        }
    }
}

private extension LauncherTask.State {
    var lostDevice: Bool { if case .waiting(let w) = self { return w.reason == .reconnect }; return false }
}

/// 清单上的一件：整列是一颗按钮，右边那颗停止、取消或清掉叠在上面。
/// 平常右边写时间，鼠标或导航停在这一列才换成 ×；两样占同一个位置，文字不动
private struct TaskRow: View {
    @ObservedObject var model: S2ArmLauncherModel
    @ObservedObject var navigation: LauncherPadNavigation
    @ObservedObject var covers: CoverCache
    @EnvironmentObject var loc: Localizer
    let task: LauncherTask
    let selected: Bool
    /// 换日时跟着换，让时间重写
    let day: Date
    let open: () -> Void
    @State private var over = false
    @State private var overEnd = false
    @FocusState private var key: Part?
    private enum Part { case row, end }

    private var text: TaskText { TaskText(loc: loc) }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius, style: .continuous) }
    private var rowID: String { "task." + task.id }
    private var endID: String { "task.end." + task.id }
    private func holds(_ part: Part) -> Bool { key == part || navigation.visible && navigation.focusedID == (part == .row ? rowID : endID) }
    /// 亮的那一块就是按下去会执行的：在右边那颗上时只亮它，列不亮；在列上时右边那颗变暗
    private var onEnd: Bool { overEnd || holds(.end) }
    private var onRow: Bool { !onEnd && (over || holds(.row)) }

    /// 右边那颗按下去做什么；nil = 没有按钮（正在装进手机、正在停止）
    private var end: (symbol: String, title: String, run: () -> Void)? {
        switch task.action {
        case .stop: return ("stop.fill", loc.t("task.stop"), { model.taskConfirm = task.id })
        case .cancel: return ("xmark", loc.t("task.cancel"), { model.taskConfirm = task.id })
        case .none:
            guard !task.state.live, task.place == .history else { return nil }
            return ("xmark", loc.t("task.forget"), forget)
        }
    }
    /// 清掉以后焦点移到下一列，没有就上一列，都没有就到分页
    private func forget() {
        let next = model.taskAfter(task.id), here = navigation.visible && [rowID, endID].contains(navigation.focusedID)
        model.clearTask(task.id)
        if here { navigation.focus(next.map { "task." + $0 } ?? "tasks.tab." + model.taskPage.rawValue) }
    }

    var body: some View {
        let end = end, stops = task.action == .stop, time = LauncherClock.short(task.time, now: max(day, Date()), locale: LauncherClock.locale(loc.lang.code))
        Button(action: open) {
            HStack(spacing: LauncherTheme.Space.medium) {
                artwork
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Text(text.name(task)).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.text).launcherWrap()
                    status
                    if let f = task.fraction, task.section == .running { LauncherProgressBar(value: f, moving: !task.state.waits).frame(height: 2) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(time).font(LauncherTheme.TypeStyle.caption).monospacedDigit().foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    .opacity(end != nil && (onRow || onEnd || stops) ? 0 : 1)
                    .frame(width: 64, alignment: .trailing)
            }
            .padding(LauncherTheme.Space.small)
            .background(selected ? LauncherTheme.Colors.active : onRow ? LauncherTheme.Colors.control : .clear, in: shape)
            .contentShape(shape)
        }
        .controllerButtonStyle(.launcherSteady).controllerID(rowID).controllerRingRadius(LauncherTheme.Metrics.controlRadius).focused($key, equals: .row)
        .launcherTooltip(text.time(task))
        .accessibilityElement(children: .ignore).accessibilityLabel(spoken).accessibilityValue(text.time(task)).accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityActions { if let end { Button(end.title, action: end.run) } }
        .overlay(alignment: .trailing) {
            if let end {
                Button(action: end.run) { Image(systemName: end.symbol) }.controllerButtonStyle(TaskRowButtonStyle(stops: stops, lit: onEnd, dim: onRow))
                    .onHover { overEnd = $0 }.controllerID(endID).focused($key, equals: .end).launcherTooltip(end.title).accessibilityLabel(end.title + " · " + text.name(task))
                    .opacity(onRow || onEnd || stops ? 1 : 0).padding(.trailing, LauncherTheme.Space.small)
            }
        }
        .onHover { over = $0 }
    }

    /// 出包：各平台一颗胶囊；装置：图标和名称。后面接整件的状态，放不下时省略的是装置名称
    private var status: some View {
        HStack(spacing: 6) {
            if let d = task.device {
                PlatformMark(symbol: task.state.lostDevice ? "iphone.slash" : d.symbol)
                Text(text.deviceName(d)).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).truncationMode(.tail)
                Text("·").foregroundStyle(LauncherTheme.Colors.secondary)
            } else { ForEach(task.platforms, id: \.self) { PlatformPill(platform: $0, state: task.state(of: $0)) } }
            if task.state == .running, task.fraction == nil { LauncherSpinner(size: 10) }
            Text(text.status(task)).monospacedDigit().lineLimit(1).launcherProcessing(task.moving, idle: text.color(task)).layoutPriority(1)
        }
        .font(LauncherTheme.TypeStyle.caption)
    }

    /// 逐个平台念名称和状态
    private var spoken: String {
        ([text.name(task)] + (task.device.map { [text.deviceName($0)] } ?? task.platforms.map { $0.title(loc) + " " + loc.t("task.section." + task.state(of: $0).rawValue) }) + [text.status(task)])
            .joined(separator: loc.t("task.and"))
    }

    private var artwork: some View {
        TaskArtwork(covers: covers, game: task.game(in: model.games)).frame(width: 70, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.small, style: .continuous)).accessibilityHidden(true)
    }
}

/// 任务的图：游戏封面；更新 S2Arm 这类没有游戏的，画 S2Arm 标志。大小由外面给
struct TaskArtwork: View {
    @ObservedObject var covers: CoverCache
    let game: GameSummary?

    var body: some View {
        if let game { GameArtwork(covers: covers, cover: game.cover) }
        else {
            GeometryReader { g in
                ZStack { LauncherPalette.emptyArt; Image(nsImage: BrandArt.mark).resizable().scaledToFit().frame(height: g.size.height / 2) }
                    .frame(width: g.size.width, height: g.size.height)
            }
        }
    }
}

extension LauncherTask {
    /// 游戏库里的这一款；更新 S2Arm 这类任务没有
    func game(in games: [GameSummary]) -> GameSummary? { gameID.flatMap { id in games.first { $0.id.uppercased() == id.uppercased() } } }
    /// 出包：其中一个平台自己走到哪了；整件停了、还没做的算取消
    func state(of p: ExportPlatform) -> Section {
        switch session?.export?.outcomes[p]?.state {
        case .completed?: return .done
        case .cancelled?: return .cancelled
        case .some: return .failed
        case nil: return !state.live ? .cancelled : session?.export?.current == p ? .running : .queued
        }
    }
}

/// 一个平台一颗小胶囊，照它自己的状态上色；完成加勾、没成加惊叹号，不只靠颜色
private struct PlatformPill: View {
    let platform: ExportPlatform
    let state: LauncherTask.Section
    var body: some View {
        let color: Color? = [.running: LauncherPalette.cream, .done: LauncherPalette.ready, .failed: LauncherPalette.danger][state]
        HStack(spacing: 3) {
            PlatformMark(symbol: platform.mark, size: LauncherTheme.IconSize.tiny, color: color ?? LauncherTheme.Colors.secondary)
            if let badge = [LauncherTask.Section.done: "checkmark", .failed: "exclamationmark"][state] {
                Image(systemName: badge).font(.system(size: LauncherTheme.IconSize.tiny, weight: .bold)).imageScale(.small).foregroundStyle(color ?? LauncherTheme.Colors.secondary)
            }
        }
        .padding(.horizontal, LauncherTheme.Space.small).frame(height: 18)
        .background(color.map { $0.opacity(0.22) } ?? LauncherTheme.Colors.control, in: Capsule(style: .circular))
    }
}

/// 清单行右边的小按钮：停止是有圆框的方块，取消和清掉是没有框的 ×，指到才有底
private struct TaskRowButtonStyle: ButtonStyle, PadRingShaped {
    /// 停止用危险色，一直看得到；叉是白的，因为取消会先问、清除不删文件
    let stops: Bool
    let lit: Bool
    let dim: Bool
    var padRingRadius: CGFloat { .infinity }
    var padRingTint: Color? { stops ? LauncherPalette.danger : nil }
    func makeBody(configuration: Configuration) -> some View {
        let tint = stops ? LauncherPalette.danger : LauncherTheme.Colors.text
        configuration.label.font(.system(size: stops ? LauncherTheme.IconSize.tiny : LauncherTheme.IconSize.small, weight: .semibold))
            .foregroundStyle(tint.opacity(dim ? 0.45 : 1)).frame(width: 28, height: 28)
            .background(lit ? stops ? tint.opacity(0.18) : LauncherTheme.Colors.hover : stops && !dim ? LauncherTheme.Colors.control : .clear, in: Circle())
            .overlay { if stops, !dim { Circle().strokeBorder(lit ? tint : LauncherTheme.Colors.border) } }
            .opacity(configuration.isPressed ? 0.6 : 1).contentShape(Circle())
    }
}

/// 失败时底栏左边：去哪里找人
struct ContactLinks: View {
    @EnvironmentObject var loc: Localizer
    private func x(_ id: String) -> String { BackendText.launcherText("export." + id, language: loc.lang.sharedCode) }
    var body: some View {
        HStack(spacing: LauncherTheme.Space.large) {
            LauncherWebLink(x("fail.github"), url: URL(string: "https://github.com/jhaizhou-ops/S2Arm/issues")!)
            LauncherWebLink(x("fail.x"), url: URL(string: "https://x.com/happyjoejiang")!)
        }
    }
}

/// 停止、取消前问一句：只写停下来会怎样。预设是继续执行
struct TaskConfirmSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let task: LauncherTask
    private var text: TaskText { TaskText(loc: loc) }
    private var stops: Bool { task.action == .stop }

    /// 第一句是后果，第二句是之后怎么办；`warn`：停下后这款不能玩
    static func lines(_ t: LauncherTask, installed: Bool) -> (first: String, second: String, warn: Bool) {
        let verb = TaskText.verb(t)
        if t.state == .queued { return (verb == "delete" ? "task.end.keepGame" : "task.end.notStarted", "", false) }
        switch verb {
        case "pack":
            return (t.session?.export?.outcomes.values.contains { $0.state == .completed } == true ? "task.end.packs" : "task.end.steps", "", false)
        case "install", "update":
            if t.kind == .installUpdate { return ("task.end.app", "task.end.appNote", false) }
            let update = verb == "update" || installed
            if t.session?.wrote == true { return (update ? "task.end.cut" : "task.end.half", update ? "task.end.cutNote" : "task.end.halfNote", true) }
            return (update ? "task.end.old" : "task.end.device", "task.end.noData", false)
        case "restore": return ("task.end.app", "task.end.appNote", false)
        case "remove": return ("task.end.remove", "", false)
        case "send": return ("task.end.send", "", false)
        default: return ("task.end.part", "", false)
        }
    }

    var body: some View {
        let installed = model.phoneOverview?.phones.first { $0.device == task.device?.id }?.games.contains { $0.gameId == task.gameID?.uppercased() && [.latest, .suggested, .present].contains($0.state) } == true
        let l = Self.lines(task, installed: installed)
        let chained = task.page == .pack && task.gameID.map { id in model.tasks.contains { $0.gameID == id && $0.note == "task.after.pack" } } == true
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(text.about(stops ? "task.stop.title" : "task.cancel.title", task),
                                 game: task.name == "S2Arm" || task.kind == .installUpdate ? task.device.map(text.deviceName) ?? "" : text.name(task)).launcherSheetHeader()
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(loc.t(l.first)).font(LauncherTheme.TypeStyle.section).foregroundStyle(l.warn ? LauncherPalette.warning : LauncherTheme.Colors.text).launcherWrap()
                ForEach([l.second, chained ? "task.end.chained" : ""].filter { !$0.isEmpty }, id: \.self) {
                    Text(loc.t($0)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
                }
            }
            .launcherSheetBody()
            LauncherSheetFooter {
                Spacer()
                Button(loc.t("task.goOn"), icon: "play.fill") { model.taskConfirm = nil }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerID("task.goOn").controllerShortcut(.back)
                Button { let id = task.id; model.taskConfirm = nil; model.endTask(id) } label: {
                    if stops { Label(loc.t("task.stop"), systemImage: "stop.fill") } else { Label(text.about("task.cancel.title", task), systemImage: "xmark") }
                }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: stops ? LauncherPalette.danger : nil)).controllerID("task.end")
            }
        }
        .launcherSheet(.compact, height: nil)
        .accessibilityElement(children: .contain).accessibilityIdentifier("task.confirm")
    }
}

/// 顶栏的任务入口：最左边，每一页都在。有进行中或排着的写件数；有没成的带红点，打开过就收掉
struct TaskToolbarButton: View {
    @ObservedObject var model: S2ArmLauncherModel
    let title: String
    var body: some View {
        let live = model.liveTaskCount
        Button { model.openTasksFromTopBar() } label: {
            if live > 0 {
                Label { Text(title + " \(live)").monospacedDigit() } icon: { icon }
            } else { icon }
        }
        .modifier(TaskToolbarStyle(live: live > 0))
        .launcherTooltip(title, placement: .below).accessibilityLabel(title).accessibilityValue(live > 0 ? "\(live)" : "").controllerID("top.tasks")
    }
    private var icon: some View {
        Image(systemName: model.taskDone ? "checkmark.circle" : "square.stack.3d.up").modifier(StatusDot(on: model.taskAlert, color: LauncherPalette.danger))
    }

    private struct TaskToolbarStyle: ViewModifier {
        let live: Bool
        func body(content: Content) -> some View {
            if live { content.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact, shape: .capsule)) }
            else { content.controllerButtonStyle(ConsoleIconButtonStyle(backgroundless: true)) }
        }
    }
}
