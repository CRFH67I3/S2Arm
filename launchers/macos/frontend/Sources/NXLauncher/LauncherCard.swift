// Derived from NX2Apple (MIT; see frontend/NOTICE).
// S2Arm: shared theme spacing and typography; inline page subtitles; card actions participate in controller navigation.
import SwiftUI
import AppKit
import NXCore
import NXModel

// The pieces every card of the Builds and Settings pages is made of: a titled group, a row, a divider, a disclosure row.
// They are the library's and the launch options' look (LNPANDY/NX2Apple#387, step 8).

extension StepState {
    package var color: Color {
        switch self {
        case .pending: return .gray
        case .running: return LauncherTheme.Colors.progress
        case .done: return LauncherPalette.ready
        case .failed: return LauncherPalette.danger
        }
    }
}

/// The big title of a page with an inline subtitle.
package struct CardPageHeading: View {
    let title: String
    let note: String

    package init(_ title: String, note: String) {
        self.title = title
        self.note = note
    }

    package var body: some View {
        LauncherHeadingLine {
            Text(title).font(LauncherTheme.TypeStyle.display)
        } subtitle: {
            Text(note).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherTooltip(note)
        }
    }
}

/// 一组设置：标题、一条细线、无框的行；行与行之间放 CardDivider
package struct CardGroup<Content: View>: View {
    let label: String
    let footnote: String
    let accessory: AnyView?   // 标题旁的小控件（ⓘ）：少用到的说明放这里，不在列表下面再排一行小字
    let plain: Bool
    let content: Content
    @Environment(\.launcherGroupLabelWidth) private var labelWidth

    /// `plain`：整组的行都只有名称、没有说明
    package init(_ label: String, footnote: String = "", accessory: AnyView? = nil, plain: Bool = false, @ViewBuilder _ content: () -> Content) {
        self.label = label
        self.plain = plain
        self.accessory = accessory
        self.footnote = footnote
        self.content = content()
    }

    package var body: some View {
        Group {
            if let labelWidth, !label.isEmpty {
                HStack(alignment: .launcherGroupLine, spacing: LauncherTheme.Space.section) {
                    LauncherGroupTitle(label, accessory: accessory).frame(width: labelWidth, alignment: .leading)
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(spacing: 0) { content }.frame(maxWidth: .infinity).launcherList()
                        if !footnote.isEmpty { note.padding(.bottom, LauncherTheme.Space.medium) }
                    }
                }
            } else { stacked }
        }
        .environment(\.launcherPlainRows, plain)
        .accessibilityElement(children: .contain)
    }

    private var note: some View {
        Text(LauncherCopy.note(footnote)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
            .launcherWrap()
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            if !label.isEmpty { LauncherGroupTitle(label, accessory: accessory) }   // 只有一行、行名就是分区名时不重复写标题
            VStack(spacing: 0) {
                if !label.isEmpty {   // 没有标题的一组不画线：上面已经有页头的线
                    Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1).padding(.horizontal, LauncherTheme.Metrics.rowInset).accessibilityHidden(true)
                }
                content
            }
            .frame(maxWidth: .infinity)
            .launcherList()
            if !footnote.isEmpty { note }
        }
    }
}

/// A card row: title, optional status/disclosure indicator, description, and one trailing control column.
/// Rows without status indicators keep the full reading width instead of reserving an empty icon slot.
/// Its buttons are as wide as their label, its dropdowns LauncherControl.width; all of them end at the card inset.
/// 一行现在怎样：图标加两三个字，写在说明前面。没好的一律黄字
package struct CardRowStatus {
    let text: String, ok: Bool, id: String
    package init(_ text: String, ok: Bool, id: String) { self.text = text; self.ok = ok; self.id = id }
    var color: Color { ok ? LauncherPalette.ready : LauncherPalette.warning }
    var symbol: String { ok ? "checkmark" : "exclamationmark.triangle" }
}

package struct CardRow<Trailing: View>: View {
    let title: String
    let detail: String
    let tone: Color
    let detail2: String
    let warning: String
    let ready: String
    let dot: Color?
    let help: String
    let open: Bool?
    let accessory: AnyView?
    let toggles: Bool
    let pressable: Bool
    let symbol: String?
    let path: [String]?
    let status: CardRowStatus?
    let oneLine: Bool
    let trailing: Trailing
    @Environment(\.launcherPlainRows) private var plain

    /// `symbol`：有 `dot` 时用这个线条图标代替圆点；`path`：说明是一条路径，各层文件夹分开给，放不下时省略中间
    /// `status`：说明前面的状态，中间用 · 隔开；`oneLine`：说明是一条路径，放不下时省略中间（状态不省略）
    /// `tone`：说明的颜色（没存成时用黄字）
    /// `warning`：说明下面一行黄字提醒，带三角图标
    /// `ready`：说明下面一行绿字状态，带打勾
    /// `accessory`：行名旁的 ⓘ；`toggles`：右边是开关，开关对齐行名那一行，按钮和下拉则对齐整行的中线
    package init(_ title: String, detail: String = "", tone: Color = .secondary, detail2: String = "", warning: String = "", ready: String = "", dot: Color? = nil, help: String = "", open: Bool? = nil,
                 symbol: String? = nil, path: [String]? = nil, accessory: AnyView? = nil, toggles: Bool = false, pressable: Bool = false, status: CardRowStatus? = nil, oneLine: Bool = false, @ViewBuilder trailing: () -> Trailing) {
        self.symbol = symbol
        self.path = path
        self.status = status
        self.oneLine = oneLine
        self.accessory = accessory
        self.toggles = toggles
        self.pressable = pressable
        self.title = title
        self.detail = detail
        self.tone = tone
        self.detail2 = detail2
        self.warning = warning
        self.ready = ready
        self.dot = dot
        self.help = help
        self.open = open
        self.trailing = trailing()
    }

    package var body: some View {
        HStack(alignment: toggles ? .top : .center, spacing: LauncherTheme.Space.section) {
            texts
            trailing.launcherRowControls()
            if let open {   // 展开箭头：没有外框，固定在最右边
                LauncherDisclosureArrow(open: open)
            }
        }
        .launcherRow(interactive: open != nil || pressable)   // 能展开、点了进下一页的行整行可点；右边有控件的行，亮框在控件上
    }

    private static var dotSize: CGFloat { 7 }

    private var texts: some View {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {   // 名称折成两行时，状态点和 ⓘ 对着第一行
                    if let dot, let symbol {
                        Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.button, weight: .semibold)).foregroundStyle(dot).frame(width: 16).accessibilityHidden(true)
                    } else if let dot { Circle().fill(dot).frame(width: Self.dotSize, height: Self.dotSize).alignmentGuide(.firstTextBaseline) { $0.height / 2 + LauncherTheme.Space.xSmall + 1 }.accessibilityHidden(true) }
                    Text(title).font(plain ? LauncherTheme.TypeStyle.body : LauncherTheme.TypeStyle.section).launcherWrap()
                    accessory.frame(height: LauncherTheme.IconSize.button).alignmentGuide(.firstTextBaseline) { $0.height / 2 + LauncherTheme.Space.xSmall + 1 }.padding(.leading, -LauncherTheme.Space.xSmall)
                }
                .launcherGroupLine()
                Group {
                    if let status { line(status) } else if oneLine { cut } else if !detail.isEmpty {
                        // A path is technical text: the system's monospaced face, on one line, cut in the middle when
                        // too long. Everything else is prose in Manrope and wraps, so no word is ever cut.
                        if detail.hasPrefix("/") || detail.hasPrefix("~") {
                            PathLink(detail, help: help)
                        } else {
                            Text(LauncherCopy.note(detail)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(tone)
                                .launcherWrap().launcherTooltip(help.isEmpty ? "" : LauncherCopy.note(help))
                        }
                    }
                    if let path { ShortPath(path) }
                    if !detail2.isEmpty {
                        if detail2.hasPrefix("/") || detail2.hasPrefix("~") { PathLink(detail2) }
                        else { Text(detail2).font(.mono(12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).launcherTooltip(detail2) }
                    }
                    if !ready.isEmpty { note(ready, "checkmark", LauncherPalette.ready) }
                    if !warning.isEmpty { note(warning, "exclamationmark.triangle", LauncherPalette.warning) }
                }
                .padding(.leading, dot == nil || symbol != nil ? 0 : Self.dotSize + 6)   // 说明和标题的字对齐，不对齐前面的状态点
            }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cut: some View {
        Text(detail).font(LauncherTheme.TypeStyle.caption).foregroundStyle(tone).lineLimit(1).truncationMode(.middle).launcherTooltip(detail)
    }
    private func line(_ status: CardRowStatus) -> some View {
        let word = Text(status.text).font(LauncherTheme.TypeStyle.captionStrong).foregroundColor(status.color), dot = Text(verbatim: " · ").font(LauncherTheme.TypeStyle.caption).foregroundColor(tone)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {   // 折成两行时图标对着第一行
            Image(systemName: status.symbol).font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).foregroundStyle(status.color).frame(width: LauncherTheme.IconSize.small + 2).accessibilityHidden(true)
            if oneLine { HStack(alignment: .firstTextBaseline, spacing: 0) { (word + dot).fixedSize(); cut } }
            else { (detail.isEmpty ? word : word + dot + Text(LauncherCopy.note(detail)).font(LauncherTheme.TypeStyle.caption).foregroundColor(tone)).launcherWrap() }
        }
        .accessibilityElement(children: .combine).accessibilityIdentifier(status.id)
    }

    private func note(_ text: String, _ symbol: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {   // 折成两行时图标对着第一行
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text).launcherWrap()
        }
        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(color)
    }
}

/// A path shown on a card: monospaced, one line, cut in the middle. When it exists on disk it is a link — a click opens the folder
/// in Finder (a file is selected in its folder), so nobody has to copy the path by hand. A path that is not there (a disk not
/// plugged in) stays plain text.
package struct PathLink: View {
    let path: String
    let help: String
    @State private var hovering = false

    package init(_ path: String, help: String = "") { self.path = path; self.help = help }

    private var url: URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }

    package var body: some View {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let text = Text(path).font(.mono(12)).lineLimit(1).truncationMode(.middle)
        if exists {
            Button {
                if isDir.boolValue { NSWorkspace.shared.open(url) } else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } label: {
                text.underline(hovering).foregroundStyle(hovering ? Color.primary : Color.secondary)
            }
            .buttonStyle(.plain).launcherKeyboardFocus(radius: nil).controllerExcluded("path.link")   // 只给鼠标点：同一行右边有按钮，手柄不用在路径上多停一下
            .onHover { hovering = $0 }.launcherHandCursor()
            .launcherTooltip(help.isEmpty ? path : help)
            .accessibilityHint(Text(path))
        } else {
            text.foregroundStyle(.secondary).launcherTooltip(help.isEmpty ? path : help)
        }
    }
}

/// 一条路径写成「iCloud 云盘 › 文件夹」：只占一行，放不下时省略中间几层，开头和最后一个文件夹一直看得到
package struct ShortPath: View {
    let parts: [String]
    package init(_ parts: [String]) { self.parts = parts }
    /// iCloud 云盘里的路径换成访达里看得到的名字；别的路径照旧写 ~/…
    package static func parts(_ path: String, cloud: String) -> [String] {
        let root = "/Library/Mobile Documents/com~apple~CloudDocs"
        guard let range = path.range(of: root) else { return [(path as NSString).abbreviatingWithTildeInPath] }
        return [cloud] + path[range.upperBound...].split(separator: "/").map(String.init)
    }
    package var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(choices.enumerated()), id: \.offset) { _, text in line(text).fixedSize() }
            line(choices.last ?? "").truncationMode(.tail)
        }
        .launcherTooltip(parts.joined(separator: " › ")).accessibilityLabel(parts.joined(separator: " › "))
    }
    private func line(_ text: String) -> some View { Text(text).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).lineLimit(1) }
    /// 从写全到只剩头尾，一层一层省
    private var choices: [String] {
        guard parts.count > 2, let last = parts.last else { return [parts.joined(separator: " › ")] }
        return [parts.joined(separator: " › ")] + stride(from: parts.count - 2, through: 1, by: -1).map { kept in
            (parts.prefix(kept) + ["…", last]).joined(separator: " › ")
        }
    }
}

/// 行与行之间的线。左栏分组里组内不画线，`always` 时照画（一款一行的游戏清单）
package struct CardDivider: View {
    let always: Bool
    /// 行没有左右内距的地方（弹窗里的勾选项）：线画满，和字对齐
    let full: Bool
    @Environment(\.launcherGroupLabelWidth) private var labelWidth
    package init(always: Bool = false, full: Bool = false) { self.always = always || full; self.full = full }
    package var body: some View {
        if always || labelWidth == nil { line }
    }
    private var line: some View {
        Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1)
            .padding(.horizontal, full ? 0 : LauncherTheme.Metrics.rowInset).accessibilityHidden(true)
    }
}

/// A row that opens the rows under it.
package struct CardDisclosure: View {
    let title: String
    let detail: String
    let isOpen: Bool
    let toggle: () -> Void

    package init(_ title: String, detail: String = "", isOpen: Bool, toggle: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.isOpen = isOpen
        self.toggle = toggle
    }

    package var body: some View {
        Button(action: { withAnimation(.easeInOut(duration: 0.18)) { toggle() } }) {
            CardRow(title, detail: detail, open: isOpen) { EmptyView() }
                .contentShape(Rectangle())
        }
        .controllerButtonStyle(.launcherSteady)
    }
}

/// The scrolling column of a page of cards. A controller's focus on one of its `set.` targets scrolls into view.
package struct LauncherPageScroll<Content: View>: View {
    let content: Content
    @EnvironmentObject private var padFocus: PadFocus

    package init(@ViewBuilder _ content: () -> Content) { self.content = content() }

    package var body: some View {
        ScrollViewReader { proxy in
            LauncherScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.page) { content }
                    .padding(LauncherTheme.Space.page)
                    .frame(maxWidth: 900)
                    .frame(maxWidth: .infinity)
            }
            .onChange(of: padFocus.focused) { id in   // a controller's focus on this page scrolls into view
                if let id, id.hasPrefix("set.") { withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
        .controllerButtonStyle(LauncherSecondaryButtonStyle())
    }
}

package func revealInFinder(_ path: String) {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

/// 展开 / 收合的箭头：全站同一个大小，放在标题列最右边；标题整列可点，不另放「展开 / 收起」文字按钮
package struct LauncherDisclosureArrow: View {
    let open: Bool

    package init(open: Bool) { self.open = open }

    package var body: some View {
        Image(systemName: "chevron.right").font(.system(size: LauncherTheme.IconSize.button, weight: .semibold))
            .foregroundStyle(LauncherTheme.Colors.secondary).rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
    }
}
