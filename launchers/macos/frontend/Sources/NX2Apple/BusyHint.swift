// S2Arm（不是上游文件）：因为「有任务在跑」而置灰的按钮，悬停说明在等哪个任务、为什么要等（维护者 11-11：同一时间只跑一个任务是单壳方案的特点，
//   不改；但玩家看不出按钮为什么是灰的）。一条模板：「正在＜作业＞《游戏名》。所有游戏都装在同一个 S2Arm App 里……」，作业名取 s2arm.job.title.<种类>。
// 置灰的按钮自己收不到悬停，所以忙时在它上面盖一层透明的悬停区挂说明（只在忙时盖，不忙时什么都不加、不挡点击）。
import SwiftUI
import NXModel
import S2ArmAppleAdapter
import NXLauncher

extension S2ArmLauncherModel {
    /// 有任务在跑时的说明；不忙为 nil
    func busyHint(_ loc: Localizer) -> String? {
        guard let s = busySession else { return nil }   // 主槽优先，其次一局、手机作业
        let key = "s2arm.job.title." + s.kind.rawValue
        let action = loc.t(key) == key ? loc.t("s2arm.job.running") : loc.t(key)
        let name = s.gameID == nil ? "" : loc.t("s2arm.busy.game").replacingOccurrences(of: "{0}", with: s.name)
        return loc.t("s2arm.busy.hint").replacingOccurrences(of: "{0}", with: action).replacingOccurrences(of: "{1}", with: name)
    }
}

extension S2ArmLauncherModel {
    /// 游戏页这款的按钮为什么灰（0.7.3）：共享文案键 entry.blocked.*，nil = 不灰。按钮的置灰判据就是它（不另写一份），说的一定是真原因。
    ///   基础项（iPhone「更新这款」原判据 mainHolds || phoneHolds）：这款在玩 / 主槽在出这款或做别的事 / 手机槽在推这款；
    ///   queue：排在出包队列里也算；androidCheck：点了安卓按钮、正在现读手机列表也算（安卓两颗按钮原判据）
    func entryBlockKey(_ game: GameSummary, queue: Bool = false, androidCheck: Bool = false) -> String? {
        let id = game.id
        if playHolds(id) { return "entry.blocked.playing" }
        if let job = mainJobs.first(where: { $0.gameID == id }) {
            return Self.packKinds.contains(job.kind) ? "entry.blocked.packing" : "entry.blocked.busy"
        }
        if deleting(id) { return "entry.blocked.busy" }
        if phoneHolds(id) { return "entry.blocked.phone" }
        if queue, exportQueue.contains(where: { $0.game.id == id }) { return "entry.blocked.queued" }
        if androidCheck, androidUpdating.contains(id) { return "entry.blocked.androidCheck" }
        return nil
    }
}

/// 游戏卡片右键菜单的一行：菜单、「⋯」和离屏核对图用同一份（cardMenuRows）。菜单里只放点得下去的项，不写说明、不留灰项
struct CardMenuRow: Identifiable, Equatable {
    enum Title: Equatable { case mac(String), shared(String) }   // Mac 字符串表键 / 共享文案键
    enum Kind: Equatable { case item(danger: Bool), divider }
    let id: String
    let kind: Kind
    var title: Title = .shared("")
    var symbol = ""
}

extension CardMenuRow.Title {
    @MainActor func text(_ loc: Localizer) -> String {
        switch self {
        case .mac(let key): return loc.t(key)
        case .shared(let key): return BackendText.launcherText(key, language: loc.lang.sharedCode)
        }
    }
}

extension S2ArmLauncherModel {
    /// 存放位置没连上 / 找不到游戏文件：要读这款文件的项都用不了
    static func reachable(_ game: GameSummary) -> Bool { !["offline", "missing"].contains(game.location.state) }

    /// 游戏卡片右键菜单：用不了的项直接不放（没连上在卡片上已写明；找不到文件换成「重新指定文件夹」；没出过包就没有文件夹可显示、可移动）。
    ///   有作业在跑只是暂时的，移动、清除缓存照常放，点了才说在等谁（menuMustWait）
    func cardMenuRows(_ game: GameSummary) -> [CardMenuRow] {
        let reachable = Self.reachable(game)
        var groups: [[CardMenuRow]] = [[]]
        func item(_ id: String, _ title: CardMenuRow.Title, _ symbol: String, _ show: Bool = true, danger: Bool = false) {
            if show { groups[groups.count - 1].append(CardMenuRow(id: id, kind: .item(danger: danger), title: title, symbol: symbol)) }
        }
        item("relink", .shared("library.missing.relink"), "folder.badge.questionmark", game.location.state == "missing")
        item("play", .mac("library.play"), "play", game.playable && reachable)
        item("export", .mac("home.menu.export"), "shippingbox", reachable)
        groups.append([])
        item("launchSettings", .shared("library.menu.launchSettings"), "gearshape", reachable)
        item("saves", .shared("game.saves"), "tray.full")
        item("input", .mac("home.menu.input"), "gamecontroller")
        groups.append([])
        item("reveal", .shared("library.menu.reveal"), "folder", reachable && !game.location.path.isEmpty)
        item("move", .shared("library.menu.move"), "arrow.up.right.square", reachable && game.location.state != "none")
        item("clearCache", .mac("home.menu.clearCache"), "arrow.triangle.2.circlepath", reachable)
        groups.append([])
        item("delete", .shared("game.delete"), "trash", danger: true)
        let filled = groups.filter { !$0.isEmpty }   // 整组都没有时，分隔线也不留
        return filled.enumerated().flatMap { i, rows in (i == 0 ? [] : [CardMenuRow(id: "divider.\(i)", kind: .divider)]) + rows }
    }

    /// 点了移动 / 清除缓存，但有作业占着：出一条提示说在等谁，返回 true。移动只看这款（出别的款照常搬），清除缓存是整库口径（clearCache 注释）
    func menuMustWait(_ id: String, _ game: GameSummary) -> Bool {
        switch id {
        case "move" where gameJobHeld(game.id): refuseNotice(then: "move"); return true
        case "clearCache" where busy: refuseNotice(then: "clearCache"); return true
        default: return false
        }
    }
}

/// 右键菜单的离屏核对图（0.7.3）：系统菜单（NSMenu）只能在弹出时由系统画、离屏画不出来，这里按 cardMenuRows 同一份数据画一个菜单样子的视图，
///   只给单测出图核有哪几项，不进界面
struct CardMenuPreview: View {
    let rows: [CardMenuRow]
    @EnvironmentObject var loc: Localizer
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                switch row.kind {
                case .item(let danger):
                    Label(row.title.text(loc), systemImage: row.symbol).font(.system(size: LauncherTheme.IconSize.small))
                        .foregroundStyle(danger ? LauncherPalette.danger : Color.primary)
                        .padding(.horizontal, 12).padding(.vertical, 4)
                case .divider:
                    Divider().padding(.vertical, 4)
                }
            }
        }
        .padding(.vertical, 6).frame(width: 300, alignment: .leading)
        .launcherFloatingSurface(radius: LauncherTheme.Radius.control)
    }
}

private struct BlockHintModifier: ViewModifier {
    let hint: String?
    func body(content: Content) -> some View {
        content.overlay {
            if let hint {   // 只在置灰时盖（hint 非空 = 置灰），不挡可点时的点击
                Color.clear.contentShape(Rectangle()).launcherTooltip(hint, placement: .above)
                    .accessibilityElement().accessibilityLabel(hint).accessibilityIdentifier("block.hint")
            }
        }
    }
}

private struct BusyHintModifier: ViewModifier {
    @ObservedObject var model: S2ArmLauncherModel
    let disabled: Bool
    @EnvironmentObject var loc: Localizer
    func body(content: Content) -> some View {
        content.overlay {
            if disabled, let hint = model.busyHint(loc) {   // 忙时仍能点的按钮（如出包排队）不盖，免得挡住点击
                Color.clear.contentShape(Rectangle()).launcherTooltip(hint, placement: .above)
                    .accessibilityElement().accessibilityLabel(hint).accessibilityIdentifier("busy.hint")
            }
        }
    }
}

extension View {
    /// 放在 .disabled(…) 之后：忙时悬停说明在等谁、为什么。disabled = 这个按钮此刻是否被禁用（缺省 = 只要忙就禁用的按钮）
    func busyHint(_ model: S2ArmLauncherModel, disabled: Bool = true) -> some View { modifier(BusyHintModifier(model: model, disabled: disabled)) }
    /// 放在 .disabled(…) 之后：hint = 这颗为什么灰（entryBlockKey 的译文），nil = 不灰、什么都不加
    func blockHint(_ hint: String?) -> some View { modifier(BlockHintModifier(hint: hint)) }
}
