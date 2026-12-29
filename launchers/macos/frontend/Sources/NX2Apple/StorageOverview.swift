// S2Arm（不是上游文件）：游戏库结构 v3「查」：每款四项大小（catalog sizes，作业收尾量好的，不现场量）与存储总览（storageOverview 作业）。
// 四项大小显示在游戏库「更多」菜单顶上；总览是「释放空间」页的第二页：各存放位置的 S2Arm 占用 / 剩余 / 总量、公共文件、各款大小。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

private func size(_ bytes: Int64) -> String { FreeSpaceView.size(bytes) }

/// 一款的四项大小 + 原件（共用的按款数平摊）。没量过显示「未统计」。
struct GameSizesList: View {
    @EnvironmentObject var loc: Localizer
    let sizes: GameSizes

    private func t(_ id: String) -> String { BackendText.launcherText("library.sizes." + id, language: loc.lang.sharedCode) }

    /// 0.6.0 四类（作业层带了 categories）：资源、程序、玩家数据、缓存 + 原件；没带照旧五项
    static func rows(_ s: GameSizes) -> [(id: String, bytes: Int64)] {
        if let c = s.categories { return GameSizes.categoryOrder.map { ($0, c[$0] ?? 0) } + [("sources", s.sources)] }
        return [("imageMac", s.imageMac), ("imageIos", s.imageIos), ("saves", s.saves), ("cache", s.cache), ("sources", s.sources)]
    }

    /// 悬停说明：原件说平摊；四类说「删了会怎样」
    static func note(_ id: String, _ sizes: GameSizes, language: String) -> String {
        guard id == "sources" || sizes.categories != nil else { return "" }
        return BackendText.launcherText("library.sizes." + id + "Note", language: language)
    }
    static func total(_ s: GameSizes) -> Int64 { rows(s).reduce(0) { $0 + $1.bytes } }

    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
            ForEach(Self.rows(sizes), id: \.id) { row in
                let note = Self.note(row.id, sizes, language: loc.lang.sharedCode)
                HStack(spacing: LauncherTheme.Space.info) {
                    Text(t(row.id)).foregroundStyle(.secondary)
                    if !note.isEmpty { LauncherInfoTip(text: note, id: "menu.size." + row.id) }
                    Spacer(minLength: 8)
                    Text(row.bytes > 0 ? size(row.bytes) : "-").monospacedDigit()
                }
            }
        }
        .font(LauncherTheme.TypeStyle.caption)
    }
}

/// 一组里没有内容：写淡色「-」，看得出是没有，不是没画出来
struct EmptyValueRow: View {
    var body: some View {
        Text("-").font(LauncherTheme.TypeStyle.body).foregroundStyle(LauncherTheme.Colors.tertiary).launcherGroupLine().frame(maxWidth: .infinity, alignment: .leading)
            .launcherRow()
    }
}

/// 总览里的一款：只有名字和合计；点了进这一款的「释放空间」，各项大小在那里
struct GameUsageRow: View {
    @EnvironmentObject var loc: Localizer
    let name: String
    let sizes: GameSizes
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            CardRow(name, pressable: true) {
                HStack(spacing: LauncherTheme.Space.small) {
                    Text(sizes.measured ? size(GameSizesList.total(sizes)) : loc.t("s2arm.space.unmeasured")).font(LauncherTheme.TypeStyle.detail).monospacedDigit()
                        .foregroundStyle(sizes.measured ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
                    Image(systemName: "chevron.right").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).foregroundStyle(LauncherTheme.Colors.secondary).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .controllerButtonStyle(.launcherRow)
    }
}

/// 「释放空间」最上面：这一款各项占多少，一项一行；悬停看每项删了会怎样
struct GameUsageSection: View {
    @EnvironmentObject var loc: Localizer
    let sizes: GameSizes

    var body: some View {
        let rows = GameSizesList.rows(sizes), language = loc.lang.sharedCode
        CardGroup(BackendText.launcherText("library.sizes.title", language: language), plain: true) {
            if !sizes.measured { CardRow(loc.t("s2arm.space.unmeasured")) { EmptyView() } }
            else {
                ForEach(rows, id: \.id) { row in
                    let note = GameSizesList.note(row.id, sizes, language: language)
                    CardRow(BackendText.launcherText("library.sizes." + row.id, language: language),
                            accessory: note.isEmpty ? nil : AnyView(LauncherInfoTip(text: note, id: "space.size." + row.id))) {
                        Text(size(row.bytes)).font(LauncherTheme.TypeStyle.detail).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if row.id != rows.last?.id { CardDivider() }
                }
            }
        }
    }
}

/// 存储总览：进来先起一次 storageOverview（作业层会补量没量过的款）。
struct StorageOverviewSection: View {
    @ObservedObject var model: S2ArmLauncherModel
    let openGame: (StorageOverview.Game) -> Void
    @EnvironmentObject var loc: Localizer

    private func t(_ id: String) -> String { BackendText.launcherText("storage." + id, language: loc.lang.sharedCode) }

    var body: some View {
        Group {
            if let o = model.overview {
                CardGroup(t("locations")) {
                    if o.locations.isEmpty { waiting }
                    ForEach(o.locations) { l in
                        // 行首给具体路径（不再给卷名、路径缩到副行）：几行都叫「系统盘」分不清（名字同出包页下拉框 locationName）
                        CardRow(S2ArmLauncherModel.locationName(path: l.path, volume: l.volume), detail: detail(l)) {
                            Text(l.isDefault ? t("location.default") : "").font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                        }
                        if l.id != o.locations.last?.id { CardDivider() }
                    }
                }
                CardGroup(t("shared"), plain: true) {
                    if o.shared.isEmpty { waiting }
                    ForEach(o.shared) { part in
                        CardRow(t("shared." + part.id)) {
                            Text(size(part.bytes)).font(LauncherTheme.TypeStyle.detail).monospacedDigit()
                        }
                        if part.id != o.shared.last?.id { CardDivider() }
                    }
                }
                // 占得最多的排最前，没统计过的最后，统计途中不动（model.overviewOrder）；0.6.0 四类时多一句：这里是盘上真实占用，访达显示逻辑大小（克隆、硬链接不额外占盘）
                let order = Dictionary(uniqueKeysWithValues: model.overviewOrder.enumerated().map { ($1, $0) })
                let games = o.games.sorted { (order[$0.id] ?? .max) < (order[$1.id] ?? .max) }
                CardGroup(t("games"), accessory: games.isEmpty ? nil : AnyView(LauncherInfoTip(text: note(games), id: "space.games.info"))) {
                    if games.isEmpty { EmptyValueRow() }
                    ForEach(games) { g in
                        GameUsageRow(name: g.name, sizes: g.sizes, open: { openGame(g) }).controllerID("space.game." + g.id)
                        if g.id != games.last?.id { CardDivider() }
                    }
                }
            } else if model.overviewError != nil {   // 第一次就没统计完：一个数字都没有；原因在标题右边
                Text(loc.t("storage.failed.note")).font(LauncherTheme.TypeStyle.detail).lineSpacing(LauncherTheme.Space.xSmall).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
            } else {   // 还在读：说在统计，不留一片空白
                HStack(spacing: 8) { LauncherSpinner(); Text(t("loading")).font(LauncherTheme.TypeStyle.detail).launcherProcessing() }
            }
        }
        .onAppear { model.loadOverview() }
    }

    /// 第一次打开，这几格还没有上次的数字：在统计就说在统计
    @ViewBuilder private var waiting: some View {
        if model.overviewLoading { Text(t("loading")).font(LauncherTheme.TypeStyle.detail).launcherProcessing().frame(maxWidth: .infinity, alignment: .leading).launcherRow() } else { EmptyValueRow() }
    }

    static func largestFirst(_ games: [StorageOverview.Game]) -> [StorageOverview.Game] {
        func total(_ g: StorageOverview.Game) -> Int64 { g.sizes.measured ? GameSizesList.total(g.sizes) : -1 }
        return games.enumerated().sorted { (total($0.element), -$0.offset) > (total($1.element), -$1.offset) }.map(\.element)
    }
    private func note(_ games: [StorageOverview.Game]) -> String {
        BackendText.launcherText("library.sizes.sourcesNote", language: loc.lang.sharedCode)
            + (games.contains { $0.sizes.categories != nil } ? "\n" + loc.t("s2arm.storage.finderNote") : "")
    }

    private func detail(_ l: StorageOverview.Location) -> String {
        guard l.connected, let free = l.freeBytes, let total = l.totalBytes else { return t("location.offline") }
        return t("location.usage").replacingOccurrences(of: "{0}", with: l.usedBytes.map(size) ?? "-")
            .replacingOccurrences(of: "{1}", with: size(free)).replacingOccurrences(of: "{2}", with: size(total))
    }
}
