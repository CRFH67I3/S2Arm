// S2Arm（不是上游文件）：启动设置里的「金手指」「社区补丁」子弹窗。
//   叠在启动设置中间、后面盖一层暗底，不再套一层 .sheet（系统的 sheet 点外面不会关，也会把下面那页的滚动位置盖掉）。
//   开关即时生效，关掉不会丢东西：点暗底、Esc、手柄 B、底栏「关闭」都只关这一层
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 启动设置上面开着哪一张子弹窗
enum LaunchLayer: String { case cheats, patches }

/// 子弹窗的外壳：标题、（可选的分页）、内容、底栏一句说明加「关闭」。`fill`：高度固定，内容自己滚；否则跟着内容高
struct LaunchLayerPanel<Header: View, Content: View>: View {
    let title: String, game: String, note: String, closeTitle: String, id: String
    var fill = true
    let close: () -> Void
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content
    @State private var card = CGRect.zero

    private static var space: String { "launch.layer" }

    var body: some View {
        GeometryReader { g in
            ZStack {
                LauncherTheme.Colors.scrim.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)).onEnded { v in
                        // 按下和松开都在暗底上才算：从清单里拖出来放开不关
                        if !card.contains(v.startLocation), !card.contains(v.location) { close() }
                    })
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                        LauncherSheetHeading(title, game: game)
                        header()
                    }
                    .launcherSheetHeader(Header.self == EmptyView.self ? .title : .tabs)
                    content()
                    LauncherSheetFooter {
                        LauncherSheetNote(note)
                        Button(closeTitle, icon: "xmark", action: close).controllerButtonStyle(LauncherSecondaryButtonStyle())
                            .keyboardShortcut(.cancelAction)   // Esc 先给这一层；只靠 onExitCommand 的话，同一次按键底下那页也会收到，两层一起关
                            .controllerShortcut(.rightTrigger, .back).controllerID(id + ".close")
                    }
                }
                .frame(width: min(LauncherTheme.Metrics.formWidth, g.size.width - LauncherTheme.Space.page * 2))
                .frame(height: fill ? min(LauncherTheme.Metrics.layerHeight, g.size.height - LauncherTheme.Space.wide * 2) : nil)
                .frame(maxHeight: g.size.height - LauncherTheme.Space.wide * 2)
                .fixedSize(horizontal: false, vertical: !fill)
                .clipShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.card, style: .continuous))
                .launcherFloatingSurface(radius: LauncherTheme.Radius.card)
                .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Radius.card, style: .continuous).strokeBorder(LauncherTheme.Colors.border).allowsHitTesting(false))
                .launcherFloatingShadow()
                .background(GeometryReader { p in
                    Color.clear.onAppear { card = p.frame(in: .named(Self.space)) }.onChange(of: p.frame(in: .named(Self.space))) { card = $0 }
                })
                .controllerScope("layer")
                .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal).accessibilityIdentifier(id)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .coordinateSpace(name: Self.space)
        .onExitCommand(perform: close)
        .transition(.opacity)
    }
}

/// 一长串开关里的一条：开关在名称左边，看得出哪个开关管哪一条；整行都能点
struct LaunchSwitchRow: View {
    let title: String, detail: String, id: String
    let on: Bool
    var enabled = true
    let set: (Bool) -> Void
    var body: some View {
        HStack(alignment: .top, spacing: LauncherTheme.Space.medium) {
            Toggle("", isOn: Binding(get: { on }, set: set)).toggleStyle(LauncherSwitchStyle()).labelsHidden()
                .accessibilityLabel(title).accessibilityHint(Text(detail)).accessibilityIdentifier(id)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(title).font(LauncherTheme.TypeStyle.body).frame(minHeight: LauncherTheme.Metrics.switchHeight).launcherGroupLine()
                if !detail.isEmpty { Text(LauncherCopy.note(detail)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle()).onTapGesture { if enabled { set(!on) } }.launcherControlCursor(enabled).accessibilityHidden(true)
        }
        .disabled(!enabled)
        .launcherRow(interactive: enabled)
    }
}

/// 金手指子弹窗：全部 / 启用中两页，按来源分组
struct LaunchCheatSheet: View {
    @EnvironmentObject private var loc: Localizer
    let gameName: String
    let cheats: [LaunchCheat]
    /// 正在存的改动先照玩家选的画
    let isOn: (LaunchCheat) -> Bool
    /// 第二行只写这一条特有的（版本不对、运行状态、地址固定）；来源、作者、授权在组名旁的 ⓘ
    let detail: (LaunchCheat) -> String
    var busy = false
    var togglesBusy = false
    let toggle: (String, Bool) -> Void
    let importFiles: () -> Void
    let close: () -> Void
    @State private var onlyEnabled = false
    /// 「启用中」这一页打开时开着的那些：在这页关掉的先留在原位，按错能马上开回来
    @State private var kept: Set<String> = []
    @State private var query = ""

    enum Source: String, CaseIterable { case library, shared, mine }
    static func source(_ ch: LaunchCheat) -> Source { ch.shared ? .shared : ch.fromLibrary ? .library : .mine }

    private func t(_ key: String) -> String { loc.t("launch.cheats." + key) }
    private func n(_ key: String, _ count: Int) -> String { t(key).replacingOccurrences(of: "{0}", with: String(count)) }
    private var visible: [LaunchCheat] {
        let page = onlyEnabled ? cheats.filter { isOn($0) || kept.contains($0.id) } : cheats
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return page }
        return page.filter { c in [c.name, c.repo, c.author, detail(c)].contains { $0.localizedCaseInsensitiveContains(q) } }
    }

    var body: some View {
        LaunchLayerPanel(title: t("title"), game: gameName, note: t("live"),
                         closeTitle: loc.t("action.close"), id: "launch.cheats", close: close) {
            LauncherTabs(options: [("all", n("tab.all", cheats.count)), ("on", n("tab.on", cheats.filter(isOn).count))],
                         selection: onlyEnabled ? "on" : "all", idPrefix: "launch.cheats.tab.") { page in
                onlyEnabled = page == "on"
                kept = onlyEnabled ? Set(cheats.filter(isOn).map(\.id)) : []
            }
        } content: {
            HStack(spacing: LauncherTheme.Space.medium) {
                LauncherSearchField(BackendText.launcherText("display.cheats.search", language: loc.lang.sharedCode), text: $query, clearTitle: loc.t("home.clearSearch"))
                    .controllerID("launch.cheats.search")
                Button(BackendText.launcherText("display.cheats.import", language: loc.lang.sharedCode), icon: "square.and.arrow.down", action: importFiles)
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("launch.cheats.import").disabled(busy)
            }
            .padding(.horizontal, LauncherTheme.Space.page).padding(.top, LauncherTheme.Space.xLarge).padding(.bottom, LauncherTheme.Space.xSmall)
            let shown = visible
            if shown.isEmpty { empty } else { list(shown) }
        }
    }

    private var empty: some View {
        VStack(spacing: LauncherTheme.Space.medium) {
            Text(t(query.isEmpty ? "empty.on" : "empty.search")).font(LauncherTheme.TypeStyle.body).foregroundStyle(.secondary)
            if !query.isEmpty {
                Button(loc.t("home.clearSearch"), icon: "xmark") { query = "" }.controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("launch.cheats.clearSearch")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func list(_ shown: [LaunchCheat]) -> some View {
        LauncherScroll {
            LauncherGroups(label: loc.groupLabelNarrow) {
                ForEach(Source.allCases.filter { s in shown.contains { Self.source($0) == s } }, id: \.self) { s in
                    let rows = shown.filter { Self.source($0) == s }
                    CardGroup(t("group." + s.rawValue), accessory: info(s)) {
                        ForEach(rows) { c in
                            LaunchSwitchRow(title: c.name, detail: detail(c), id: "launch.cheat." + c.id, on: isOn(c), enabled: c.ok && !togglesBusy) { toggle(c.id, $0) }
                        }
                    }
                }
            }
            .padding(.horizontal, LauncherTheme.Space.page).padding(.top, LauncherTheme.Space.medium).padding(.bottom, LauncherTheme.Space.section)
        }
    }

    /// 每条都查得到来源、作者和授权：一个来源库一段，没有的那行不写
    private func info(_ s: Source) -> AnyView? {
        switch s {
        case .mine: return nil
        case .shared: return AnyView(LauncherInfoTip(text: t("shared.note"), id: "launch.cheats.info.shared"))
        case .library:
            let text = Self.credits(cheats.filter { Self.source($0) == .library }, line: { t("info." + $0).replacingOccurrences(of: "{0}", with: $1) }, separator: loc.t("s2arm.punct.list"))
            return text.isEmpty ? nil : AnyView(LauncherInfoTip(text: text, id: "launch.cheats.info.library"))
        }
    }
    static func credits(_ cheats: [LaunchCheat], line: (String, String) -> String, separator: String) -> String {
        func unique(_ list: [String]) -> [String] { list.reduce(into: []) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } } }
        return unique(cheats.map(\.repo)).map { repo in
            let mine = cheats.filter { $0.repo == repo }
            let authors = unique(mine.map(\.author)), licenses = unique(mine.map(\.license))
            return ([line("source", repo)] + (authors.isEmpty ? [] : [line("author", authors.joined(separator: separator))])
                    + (licenses.isEmpty ? [] : [line("license", licenses.joined(separator: separator))])).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

/// 社区补丁子弹窗：条数少，不分页、不分组
struct LaunchPatchSheet: View {
    @EnvironmentObject private var loc: Localizer
    let gameName: String
    let patches: [SGradeToggle]
    var busy = false
    let toggle: (String, Bool) -> Void
    let close: () -> Void
    var body: some View {
        LaunchLayerPanel(title: BackendText.launcherText("sgrade.cpatch.detail", language: loc.lang.sharedCode), game: gameName, note: loc.t("launch.patches.note"),
                         closeTitle: loc.t("action.close"), id: "launch.patches", fill: false, close: close) { EmptyView() } content: {
            VStack(spacing: 0) {
                ForEach(patches) { p in
                    LaunchSwitchRow(title: p.label, detail: p.detail, id: "launch.patch." + p.id, on: p.on, enabled: p.enabled && !busy) { toggle(p.id, $0) }
                }
            }
            .launcherList().padding(.horizontal, LauncherTheme.Space.page).padding(.vertical, LauncherTheme.Space.large)
        }
    }
}
