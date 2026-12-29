// S2Arm addition (not in upstream NX2Apple): local players (#623), the same rules as the iPhone / iPad library
// (launchers/shared/SaveSync LocalPlayers). The top bar shows who the next game starts as; its popover picks, adds, renames
// and removes players. The launch job gets the current player (S2ArmLauncherModel.startPlay → pack/jobs/build.py runtime_env).
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import SaveSync

/// 本地玩家（#623）：Mac 启动器顶栏的玩家按钮 + 弹出面板。玩家表存在本机 App 偏好（UserDefaults.standard，同 iOS 的键），不在游戏库文件夹里
struct PlayerToolbarButton: View {
    /// 显式传入：按钮放在标题栏里（UnifiedTitlebar 另起的视图树），环境对象传不进去，用 @EnvironmentObject 起 App 当场崩（11-11 实机发现）
    @ObservedObject var loc: Localizer
    @State private var show = false
    @State private var players: [LocalPlayer] = []
    @State private var current = ""
    private var store: LocalPlayers { S2ArmLauncherModel.playerStore(firstDefault: loc.t("s2arm.players.first")) }
    private func name(_ p: LocalPlayer) -> String { p.displayName(firstDefault: loc.t("s2arm.players.first")) }
    private var currentPlayer: LocalPlayer? { players.first { $0.uid == current } }

    var body: some View {
        Button { reload(); show.toggle() } label: {
            Label(currentPlayer.map(name) ?? loc.t("s2arm.players.first"), systemImage: "person.crop.circle")
                .lineLimit(1).frame(maxWidth: 140)
        }
        .controllerButtonStyle(ConsoleIconButtonStyle(backgroundless: true))
        .launcherTooltip((currentPlayer.map(name) ?? loc.t("s2arm.players.first")) + " · " + loc.t("s2arm.players.help"), placement: .below)
        .accessibilityLabel(loc.t("s2arm.players.player") + "：" + (currentPlayer.map(name) ?? ""))
        .controllerID("top.player")
        .onAppear(perform: reload)
        .launcherPopover(isPresented: $show) { LocalPlayersPanel(loc: loc, close: { show = false }, changed: reload) }
    }
    private func reload() { players = store.all; current = store.current.uid }
}

/// 弹出面板：标题和一句说明、玩家列表、添加。改名和添加时输入框占整行，按钮在它下面靠右
struct LocalPlayersPanel: View {
    @ObservedObject var loc: Localizer
    let close: () -> Void
    let changed: () -> Void
    private static let rowHeight: CGFloat = 48
    @State private var players: [LocalPlayer]   // 打开前就取好：第一次量到的高度就是对的
    @State private var current: String
    @State var editing: Editing = .none
    @State private var text = ""
    @State private var error: String?
    @FocusState private var typing: Bool
    @Environment(\.padControls) private var padControls
    enum Editing: Equatable { case none, adding, renaming(String), removing(String) }
    init(loc: Localizer, close: @escaping () -> Void, changed: @escaping () -> Void, editing: Editing = .none) {
        self.loc = loc; self.close = close; self.changed = changed; _editing = State(initialValue: editing)
        let store = S2ArmLauncherModel.playerStore(firstDefault: loc.t("s2arm.players.first"))
        _players = State(initialValue: store.all); _current = State(initialValue: store.current.uid)
    }

    private var store: LocalPlayers { S2ArmLauncherModel.playerStore(firstDefault: loc.t("s2arm.players.first")) }
    private func name(_ p: LocalPlayer) -> String { p.displayName(firstDefault: loc.t("s2arm.players.first")) }

    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(loc.t("s2arm.players.title")).font(LauncherTheme.TypeStyle.panelTitle).accessibilityAddTraits(.isHeader)
                HStack(spacing: LauncherTheme.Space.info) {
                    Text(loc.t("s2arm.players.intro")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                        .launcherWrap()
                    LauncherInfoTip(text: loc.t("s2arm.players.intro.tip"), id: "players.info")
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(players) { p in divider; row(p).padding(.vertical, LauncherTheme.Space.small) }
                divider
                Group {
                    if editing == .adding { field(loc.t("s2arm.players.add.confirm"), prompt: loc.t("s2arm.players.name")) { commit { try store.add(text) } } }
                    else {
                        Button { start(.adding, "") } label: {
                            line("plus", LauncherTheme.Colors.secondary, loc.t("s2arm.players.add")).modifier(LauncherRowBox(height: Self.rowHeight, hoverable: true))
                        }
                        .controllerButtonStyle(.launcherRow).launcherRowRingBox(height: Self.rowHeight).controllerID("players.add")
                    }
                }
                .padding(.top, LauncherTheme.Space.small)
            }
        }
        .frame(width: 320).padding(LauncherTheme.Space.xLarge).launcherText().background(LauncherSheetGlass())
        .preferredColorScheme(.dark)   // 弹出面板是独立窗口，不跟主窗口的深色；不写时系统控件按浅色画
        .controllerButtonStyle(LauncherSecondaryButtonStyle())
        .controllerBackAction("players.back") { if editing != .none { finish() } else { close() } }
    }

    /// 这个面板没有行内缩，线和标题一样宽
    private var divider: some View { CardDivider().launcherList() }

    /// 一行：图标那一栏一样宽，玩家名和「添加」的字对齐
    private func line(_ symbol: String, _ color: Color, _ title: String, note: String = "") -> some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.button, weight: .medium)).foregroundStyle(color).frame(width: 20, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(note.isEmpty ? LauncherTheme.TypeStyle.body : LauncherTheme.TypeStyle.section).lineLimit(1)
                if !note.isEmpty { Text(note).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.ready).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 32).contentShape(Rectangle())
    }

    @ViewBuilder private func row(_ p: LocalPlayer) -> some View {
        switch editing {
        case .renaming(let uid) where uid == p.uid:
            field(loc.t("s2arm.players.rename.confirm"), prompt: name(p)) { commit { try store.rename(p.uid, to: text) } }
        case .removing(let uid) where uid == p.uid:
            VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Text(loc.t("s2arm.players.remove.title").replacingOccurrences(of: "{0}", with: name(p))).font(LauncherTheme.TypeStyle.section).launcherWrap()
                    Text(loc.t("s2arm.players.remove.body")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                }
                actions(loc.t("s2arm.players.remove"), form: false) { store.remove(p.uid); finish(removed: true); reload(); changed() }
            }
            .padding(.vertical, LauncherTheme.Space.xSmall)
        default:
            let now = p.uid == current
            LauncherActionRow(height: Self.rowHeight, id: "players.row." + (p.isFirst ? "first" : p.uid), accessibilityLabel: name(p),
                              accessibilityValue: now ? loc.t("s2arm.players.now") : "", action: { store.select(p.uid); reload(); changed() }) {   // 选了不关面板：点外面或按返回才关
                line(now ? "checkmark.circle.fill" : "circle", now ? LauncherPalette.cream : LauncherTheme.Colors.secondary, name(p), note: now ? loc.t("s2arm.players.now") : "")
                    .allowsHitTesting(false).accessibilityHidden(true)
            } actions: {
                HStack(spacing: LauncherTheme.Space.xSmall) {
                    icon("pencil", loc.t("s2arm.players.rename"), id: "players.rename." + p.uid) { start(.renaming(p.uid), p.name) }
                    if !p.isFirst { icon("trash", loc.t("s2arm.players.remove"), id: "players.remove." + p.uid, tint: LauncherPalette.danger) { start(.removing(p.uid), "") } }
                }
            }
        }
    }

    private func icon(_ symbol: String, _ title: String, id: String, tint: Color? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.button, weight: .medium)) }
            .controllerButtonStyle(LauncherRowIconStyle(tint: tint, hoverFill: true)).controllerID(id).launcherTooltip(title).accessibilityLabel(title)
    }

    private func field(_ confirm: String, prompt: String, _ action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            TextField("", text: $text).launcherPrompt(prompt, shown: text.isEmpty)
                .textFieldStyle(LauncherTextFieldStyle()).focused($typing).onSubmit(action).accessibilityLabel(loc.t("s2arm.players.name")).controllerID("players.name")
            if let error { Text(error).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning).launcherWrap() }
            actions(confirm, ready: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, action)
        }
        .padding(.vertical, LauncherTheme.Space.xSmall)
    }
    /// 小面板里用小一号的按钮。`form`：填名字的确认用主按钮、Return 也能按；移除用危险色
    private func actions(_ confirm: String, form: Bool = true, ready: Bool = true, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Spacer(minLength: 0)
            Button(loc.t("s2arm.players.cancel"), icon: "xmark") { finish() }.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerShortcut(.back).controllerID("players.cancel")
            if form {
                Button(confirm, icon: "checkmark", action: action).controllerButtonStyle(LauncherPrimaryButtonStyle(size: .compact)).disabled(!ready)
                    .keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
            } else {
                Button(confirm, icon: "trash", action: action).controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger, size: .compact)).controllerShortcut(.rightTrigger, focused: true).controllerID("players.remove.confirm")   // 焦点走到它上面才能按，确认键不会直接删
            }
        }
    }
    private func commit(_ body: () throws -> Void) {
        do { try body(); finish(); reload(); changed() }
        catch {
            switch error as? LocalPlayers.NameError ?? .empty {
            case .empty: self.error = loc.t("s2arm.players.error.empty")
            case .taken: self.error = loc.t("s2arm.players.error.taken")
            }
        }
    }
    private func start(_ mode: Editing, _ initial: String) {
        editing = mode; text = initial; error = nil
        if case .removing = mode { land("players.cancel") } else { land("players.name", field: true) }
    }
    /// 收起后回到刚才按的那一颗；玩家移除了就落在「添加」
    private func finish(removed: Bool = false) {
        let back = switch editing {
        case .renaming(let uid): "players.rename." + uid
        case .removing(let uid) where !removed: "players.remove." + uid
        default: "players.add"
        }
        editing = .none; text = ""; error = nil; land(back)
    }
    /// 等新的一行画出来再落焦点。用手柄时移焦点框；用键盘鼠标时光标直接进输入框
    private func land(_ id: String, field: Bool = false) {
        DispatchQueue.main.async {
            if let pad = padControls as? LauncherPadNavigation, pad.visible { pad.focus(id) } else if field { typing = true }
        }
    }
    private func reload() { players = store.all; current = store.current.uid }
}
