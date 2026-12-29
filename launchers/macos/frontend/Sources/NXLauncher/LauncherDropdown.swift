// Derived from NX2Apple (MIT; see frontend/NOTICE).
// S2Arm: one themed control face, window-local menus, controller actions and isolated dropdown focus.
import SwiftUI

/// Where the list of an open dropdown goes and how big it is. Pure, so the rules are tested (LauncherDropdownTests).
package enum LauncherDropdownLayout {
    package static let rowHeight: CGFloat = 34
    package static let tallRowHeight: CGFloat = 56   // 每项下面还有一行小字（选手机：机型、系统、怎么连着的）
    package static let rowSpacing: CGFloat = 2
    package static let padding: CGFloat = 6
    package static let gap: CGFloat = 6        // between the button and its list
    package static let margin: CGFloat = 8     // kept free at the edges of the window
    package static let maxHeight: CGFloat = 320
    package static let minWidth: CGFloat = 180
    package static let maxWidth: CGFloat = 360

    /// 「选择其他文件夹…」这类另一件事，和上面的选项隔一条线；线两边多留这么多，选中框才不贴着线
    package static let separatorSpace: CGFloat = 8
    package static func separated(_ value: String, at index: Int) -> Bool { index > 0 && value.hasPrefix("__") }
    package static func separators(_ values: [String]) -> Int { values.enumerated().filter { separated($1, at: $0) }.count }

    /// 一组选项上面的灰色小标题
    package static let headingHeight: CGFloat = 28

    package static func contentHeight(rows: Int, tall: Bool = false, separators: Int = 0, headings: Int = 0) -> CGFloat {
        CGFloat(headings) * headingHeight + CGFloat(rows) * (tall ? tallRowHeight : rowHeight) + CGFloat(max(rows - 1, 0)) * rowSpacing + CGFloat(separators) * separatorSpace + padding * 2
    }

    /// 量宽用的整行字：图标占的位置折成几个空格
    package static func label(_ option: (value: String, label: String), _ mark: LauncherDropdownMark?) -> String {
        guard let mark else { return option.label }
        return (mark.icon == nil ? "" : "　　") + option.label + (mark.warning.isEmpty ? "" : " · " + mark.warning)
    }

    /// As wide as the longest label needs (plus room for the checkmark), never narrower than the button.
    package static func width(labels: [String], button: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let widest = labels.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width * 1.1) }.max() ?? 0
        return min(max(widest + 12 * 2 + 16 + 12 + 8 * 2 + padding * 2, button, minWidth), maxWidth)
    }

    /// The list opens below the button, above it when there is no room below, and takes the bigger side when it fits on
    /// neither (then it scrolls). A button in the right half of the window gets its list aligned to its right edge.
    package static func place(button: CGRect, container: CGSize, rows: Int, width: CGFloat, tall: Bool = false, separators: Int = 0, headings: Int = 0, fixed: CGFloat? = nil) -> (origin: CGPoint, size: CGSize) {
        let wanted = fixed ?? min(contentHeight(rows: rows, tall: tall, separators: separators, headings: headings), maxHeight)
        let below = container.height - margin - (button.maxY + gap)
        let above = button.minY - gap - margin
        let opensBelow = below >= wanted || below >= above
        let height = max(min(wanted, opensBelow ? below : above), rowHeight + padding * 2)
        let y = opensBelow ? button.maxY + gap : button.minY - gap - height
        let preferredX = button.midX > container.width / 2 ? button.maxX - width : button.minX
        let x = min(max(preferredX, margin), max(margin, container.width - width - margin))
        return (CGPoint(x: x, y: max(y, margin)), CGSize(width: width, height: height))
    }

    /// The row an arrow key lands on, wrapping at the ends. Without a highlighted row Down takes the first, Up the last.
    package static func step(from current: Int?, by delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return delta > 0 ? 0 : count - 1 }
        return (current + delta % count + count) % count
    }
}

/// What a row carries besides its label: the heading of the group it starts, an icon, a warning after the name, and a
/// short value at the right end (`trailing`, drawn by the compact list only).
package struct LauncherDropdownMark {
    package var heading = "", warning = "", trailing = ""
    package var icon: AnyView?, headingIcon: AnyView?
    package init(heading: String = "", headingIcon: AnyView? = nil, icon: AnyView? = nil, warning: String = "", trailing: String = "") {
        self.heading = heading; self.headingIcon = headingIcon; self.icon = icon; self.warning = warning; self.trailing = trailing
    }
}

/// 份数多的清单（选择存档）：行矮一点、勾在左边、右边写大小，分组之间一条线；「__」开头的最后一项固定在底部，不跟着滚
extension LauncherDropdownLayout {
    package static let compactRow: CGFloat = 28, compactLine: CGFloat = 11, compactFoot: CGFloat = 36, compactMaxHeight: CGFloat = 380
    package static func pinned(_ values: [String]) -> Bool { values.count > 1 && values.last?.hasPrefix("__") == true }
    package static func compactHeight(_ values: [String], headings: Int) -> CGFloat {
        let foot = pinned(values)
        return min(CGFloat(values.count - (foot ? 1 : 0) + headings) * compactRow + CGFloat(max(0, headings - 1)) * compactLine + padding * 2 + (foot ? compactFoot : 0), compactMaxHeight)
    }
}

/// One dropdown being open: what its list shows and what a pick does.
package struct LauncherDropdownRequest {
    package init(id: UUID, options: [(value: String, label: String)], selection: String, label: String,
                 artwork: ((String) -> AnyView)? = nil, disabledOptions: Set<String> = [], details: [String: String] = [:], marks: [String: LauncherDropdownMark] = [:], compact: Bool = false, choose: @escaping (String) -> Void) {
        self.details = details; self.marks = marks; self.compact = compact
        self.id = id; self.options = options; self.selection = selection; self.label = label; self.choose = choose
        self.artwork = artwork; self.disabledOptions = disabledOptions
    }
    package let id: UUID
    package let options: [(value: String, label: String)]
    package let selection: String
    package let label: String
    package let artwork: ((String) -> AnyView)?
    package let disabledOptions: Set<String>
    package let details: [String: String]
    package let marks: [String: LauncherDropdownMark]
    package let compact: Bool
    package let choose: (String) -> Void
}

/// The open dropdown of one window or sheet, shared by the host (which draws the list) and the buttons (which open it).
package final class LauncherDropdownState: ObservableObject {
    /// 先存好再通知，不用 @Published：它在存之前就通知，同一刻还有别的画面更新没送出时（手柄焦点刚移过来），
    ///   SwiftUI 会当场重画、读到「没打开」的旧值，之后不再重画——按了 A，单子却没出来
    package var request: LauncherDropdownRequest? { didSet { objectWillChange.send() } }
    package func close() { withAnimation(.easeOut(duration: 0.12)) { request = nil } }
}

private struct LauncherDropdownHostKey: EnvironmentKey { static let defaultValue: LauncherDropdownState? = nil }

extension EnvironmentValues {
    package var launcherDropdownHost: LauncherDropdownState? {
        get { self[LauncherDropdownHostKey.self] }
        set { self[LauncherDropdownHostKey.self] = newValue }
    }
}

/// Each dropdown button reports its frame here, so the list opens against it and follows it when the page scrolls.
package struct LauncherDropdownAnchorKey: PreferenceKey {
    package static var defaultValue: [UUID: Anchor<CGRect>] = [:]
    package static func reduce(value: inout [UUID: Anchor<CGRect>], nextValue: () -> [UUID: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private extension View {
    /// 手柄焦点框：有底的贴着底，没底的按文字钮往外让开
    @ViewBuilder func dropdownRing(bare: Bool) -> some View {
        if bare { self } else { controllerRingRadius(LauncherTheme.Metrics.controlRadius) }
    }
}

extension View {
    /// Draws the open LauncherDropdown's list over this view, outside the clipping of the scroll view the button sits in.
    /// Every window and sheet with dropdowns needs one at its root, because a sheet is a window of its own.
    /// A dropdown without a host opens its list as a popover.
    package func launcherDropdownHost() -> some View { modifier(LauncherDropdownHost()) }
}

extension View {
    /// The list's own surface: the floating surface with its border, radius and shadow.
    package func launcherDropdownSurface() -> some View {
        launcherFloatingSurface()
            .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Metrics.cardRadius, style: .continuous).strokeBorder(LauncherTheme.Colors.border))
            .launcherFloatingShadow()
    }
}

private struct LauncherDropdownHost: ViewModifier {
    @StateObject private var state = LauncherDropdownState()
    func body(content: Content) -> some View {
        content
            .environment(\.launcherDropdownHost, state)
            .overlayPreferenceValue(LauncherDropdownAnchorKey.self) { anchors in
                LauncherDropdownLayer(state: state, anchors: anchors)
            }
    }
}

private struct LauncherDropdownLayer: View {
    @ObservedObject var state: LauncherDropdownState
    let anchors: [UUID: Anchor<CGRect>]
    var body: some View {
        GeometryReader { g in
            if let request = state.request, let anchor = anchors[request.id] {
                let button = g[anchor]
                let headings = request.marks.values.filter { !$0.heading.isEmpty }.count
                let width = request.compact ? button.width : LauncherDropdownLayout.width(labels: request.options.map { LauncherDropdownLayout.label($0, request.marks[$0.value]) } + request.details.values, button: button.width)
                let spot = LauncherDropdownLayout.place(button: button, container: g.size, rows: request.options.count, width: width, tall: !request.details.isEmpty,
                                                        separators: LauncherDropdownLayout.separators(request.options.map(\.value)), headings: headings,
                                                        fixed: request.compact ? LauncherDropdownLayout.compactHeight(request.options.map(\.value), headings: headings) : nil)
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001).contentShape(Rectangle())
                        .onTapGesture { state.close() }
                        .accessibilityHidden(true)
                    LauncherDropdownList(options: request.options, selection: request.selection, label: request.label, artwork: request.artwork, disabledOptions: request.disabledOptions, details: request.details, marks: request.marks, compact: request.compact,
                                         choose: { value in request.choose(value); state.close() }, close: { state.close() })
                        .frame(width: spot.size.width, height: spot.size.height)
                        .launcherDropdownSurface()
                        .offset(x: spot.origin.x, y: spot.origin.y)
                        .transition(.opacity)
                }
            }
        }
    }
}

/// The rows of an open dropdown: the chosen one with a checkmark, the one under the pointer or the arrow keys lit.
/// Arrow keys move, Return or Space pick, Esc closes (a local key monitor while it is open, as in the Manage menu).
package extension Notification.Name {
    /// 手柄 B：收起这个窗口里开着的下拉选单（object = 窗口；只关选单，不关底下的面板）
    static let launcherDropdownClose = Notification.Name("S2ALauncherDropdownClose")
}

package struct LauncherDropdownList: View {
    package init(options: [(value: String, label: String)], selection: String, label: String, artwork: ((String) -> AnyView)? = nil, disabledOptions: Set<String> = [],
                 details: [String: String] = [:], marks: [String: LauncherDropdownMark] = [:], compact: Bool = false, choose: @escaping (String) -> Void, close: @escaping () -> Void) {
        self.compact = compact
        self.options = options; self.selection = selection; self.label = label; self.choose = choose; self.close = close; self.details = details; self.marks = marks
        self.artwork = artwork; self.disabledOptions = disabledOptions
    }
    package let options: [(value: String, label: String)]
    package let selection: String
    package let label: String
    package let artwork: ((String) -> AnyView)?
    package let disabledOptions: Set<String>
    package let details: [String: String]
    package let marks: [String: LauncherDropdownMark]
    package let compact: Bool
    package let choose: (String) -> Void
    package let close: () -> Void
    @State private var highlighted: Int?
    @State private var pointed: Int?   // 指针停在哪一行：本来就看得见，不滚动
    @State private var monitor: Any?
    @AccessibilityFocusState private var spoken: Int?

    package var body: some View {
        let pinned = compact && LauncherDropdownLayout.pinned(options.map(\.value))
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
            LauncherScroll {
                VStack(alignment: .leading, spacing: compact ? 0 : LauncherDropdownLayout.rowSpacing) {
                    ForEach(Array(options.enumerated().prefix(options.count - (pinned ? 1 : 0))), id: \.offset) { index, option in 
                        let apart = LauncherDropdownLayout.separated(option.value, at: index)
                        let mark = marks[option.value]
                        if let heading = mark?.heading, !heading.isEmpty, compact {
                            if index > 0 { Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1).frame(height: LauncherDropdownLayout.compactLine).accessibilityHidden(true) }
                            HStack(spacing: LauncherTheme.Space.small) {
                                if let icon = mark?.headingIcon { icon.frame(width: 14).accessibilityHidden(true) }
                                Text(heading).font(LauncherTheme.TypeStyle.captionStrong).lineLimit(1).truncationMode(.tail)
                            }
                            .foregroundStyle(LauncherTheme.Colors.secondary).padding(.horizontal, LauncherTheme.Space.small)
                            .frame(height: LauncherDropdownLayout.compactRow).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                        } else if let heading = mark?.heading, !heading.isEmpty {
                            Text(heading).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1)
                                .padding(.horizontal, 12).frame(height: LauncherDropdownLayout.headingHeight - LauncherDropdownLayout.rowSpacing)
                                .accessibilityAddTraits(.isHeader)
                        }
                        row(option, index: index).id(index)
                            .padding(.top, apart ? LauncherDropdownLayout.separatorSpace : 0)
                            .overlay(alignment: .top) {
                                if apart {
                                    Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1)
                                        .offset(y: (LauncherDropdownLayout.separatorSpace - LauncherDropdownLayout.rowSpacing) / 2).accessibilityHidden(true)
                                }
                            }
                    }
                }
                .padding(LauncherDropdownLayout.padding)
            }
            if pinned, let last = options.last {
                Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1).accessibilityHidden(true)
                row(last, index: options.count - 1).padding(.horizontal, LauncherDropdownLayout.padding).frame(height: LauncherDropdownLayout.compactFoot - 1)
            }
            }
            .onChange(of: highlighted) { index in if let index, index != pointed { proxy.scrollTo(index, anchor: .center) } }   // 居中：贴边会落在淡出里
            .onAppear {
                let at = options.firstIndex { $0.value == selection }
                highlighted = at
                if let at { proxy.scrollTo(at, anchor: .center) }
                spoken = at ?? 0
                startKeys()
            }
        }
        .onDisappear(perform: stopKeys)
        .onReceive(NotificationCenter.default.publisher(for: .launcherDropdownClose)) { _ in close() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("launcher.dropdown")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
        .controllerScope("dropdown")
    }

    private func row(_ option: (value: String, label: String), index: Int) -> some View {
        let selected = option.value == selection
        return Button { choose(option.value) } label: {
            Group { if compact { compactFace(option, selected: selected, lit: highlighted == index) } else {
            HStack(spacing: 8) {
                if let artwork { artwork(option.value) }
                else {
                    if let icon = marks[option.value]?.icon { icon.frame(width: 18).foregroundStyle(LauncherTheme.Colors.secondary).accessibilityHidden(true) }
                    VStack(alignment: .leading, spacing: 2) {
                        (Text(option.label) + warning(option.value)).font(selected ? LauncherTheme.TypeStyle.detailStrong : LauncherTheme.TypeStyle.detail).lineLimit(1)
                        if let detail = details[option.value] { Text(detail).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
                Spacer(minLength: 16)
                Image(systemName: "checkmark").font(.system(size: LauncherTheme.IconSize.small, weight: .bold)).foregroundStyle(LauncherPalette.cream)
                    .opacity(selected ? 1 : 0)
            }
            .foregroundStyle(LauncherTheme.Colors.text)
            .padding(.horizontal, 12).frame(height: details.isEmpty ? LauncherDropdownLayout.rowHeight : LauncherDropdownLayout.tallRowHeight)
            } }
            .background(highlighted == index ? LauncherTheme.Colors.hover : (selected ? LauncherTheme.Colors.card : .clear),
                        in: RoundedRectangle(cornerRadius: LauncherTheme.Radius.control))
            .contentShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.control))
        }
        .controllerButtonStyle(.launcherSteady)
        .controllerRingRadius(LauncherTheme.Radius.control)
        .disabled(disabledOptions.contains(option.value))
        .opacity(disabledOptions.contains(option.value) ? 0.45 : 1)
        .onHover { inside in
            pointed = inside ? index : nil
            if inside { highlighted = index } else if highlighted == index { highlighted = nil }
        }
        .accessibilityLabel([option.label, marks[option.value]?.warning ?? "", marks[option.value]?.trailing ?? "", details[option.value] ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityFocused($spoken, equals: index)
        .controllerID("dropdown." + option.value)
        .controllerPreferredFocus(selected)
    }

    private func compactFace(_ option: (value: String, label: String), selected: Bool, lit: Bool) -> some View {
        let mark = marks[option.value], other = option.value.hasPrefix("__")
        return HStack(spacing: 6) {
            Image(systemName: "checkmark").font(.system(size: LauncherTheme.IconSize.small, weight: .bold)).frame(width: 14).opacity(selected ? 1 : 0).accessibilityHidden(true)
            if let icon = mark?.icon { icon.frame(width: 14).accessibilityHidden(true) }
            (Text(option.label) + warning(option.value)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: LauncherTheme.Space.small)
            if other { Image(systemName: "square.and.arrow.up").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).foregroundStyle(lit ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary).accessibilityHidden(true) }
            else if let words = mark?.trailing { Text(words).monospacedDigit().foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).fixedSize() }
        }
        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.text)
        .padding(.horizontal, LauncherTheme.Space.small).frame(height: LauncherDropdownLayout.compactRow)
    }

    private func warning(_ value: String) -> Text {
        guard let words = marks[value]?.warning, !words.isEmpty else { return Text(verbatim: "") }
        return Text(verbatim: " · ").foregroundColor(LauncherTheme.Colors.secondary) + Text(words).foregroundColor(LauncherPalette.warning)
    }

    private func startKeys() {
        stopKeys()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch event.keyCode {
            case 125: highlighted = LauncherDropdownLayout.step(from: highlighted, by: 1, count: options.count)
            case 126: highlighted = LauncherDropdownLayout.step(from: highlighted, by: -1, count: options.count)
            case 36, 76, 49: if let i = highlighted, options.indices.contains(i), !disabledOptions.contains(options[i].value) { choose(options[i].value) }
            case 53: close()
            case 48: close(); return event
            default: return event
            }
            return nil
        }
    }

    private func stopKeys() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// The launcher's dropdown: a button with the current choice that opens a list drawn in the app's own style
/// (its dark surface, Manrope, a checkmark on the chosen row). It never cuts the label short unless it is given
/// `fill` (the width of its container). Inside a setting row it is exactly LauncherControl.width wide and LauncherControl.height high, its choice at
/// the left and the chevron at the right, the choice a little smaller when it does not fit.
/// `label` names the setting for VoiceOver, which then reads the choice as the value.
package struct LauncherDropdown: View {
    /// `none`：一项都没有时框照样在，写这几个字（「无选项」），点开也只有这一行、点不动。不要因为没有选项就把下拉拿掉
    package init(options: [(value: String, label: String)], selection: String, label: String = "",
                  title: String? = nil, fill: Bool = false, face: AnyView? = nil, artwork: ((String) -> AnyView)? = nil, disabledOptions: Set<String> = [], details: [String: String] = [:], marks: [String: LauncherDropdownMark] = [:], compact: Bool = false, none: String? = nil, choose: @escaping (String) -> Void) {
        self.compact = compact
        self.label = label; self.fill = fill; self.bare = face; self.artwork = artwork; self.details = details; self.marks = marks
        if let none, options.isEmpty {
            self.options = [("none", none)]; self.selection = ""; self.title = none; self.disabledOptions = ["none"]; self.choose = { _ in }
        } else {
            self.options = options; self.selection = selection; self.title = title; self.disabledOptions = disabledOptions; self.choose = choose
        }
    }
    package let options: [(value: String, label: String)]
    package let selection: String
    package var label = ""
    /// 按钮上固定写的字：选单是「套用一组设置」这种动作，不是在几个值里选一个。不要把它当成选单里的第一项
    package var title: String?
    package var fill = false
    /// 不要按钮底：整个按钮就是这块内容（总控台页顶的手机名），单子、键盘和手柄操作照旧
    package var bare: AnyView?
    package let artwork: ((String) -> AnyView)?
    package let disabledOptions: Set<String>
    /// 每项名字下面的一行小字（选项值 → 字）；给了就整张单子都用高的行
    package let details: [String: String]
    package let marks: [String: LauncherDropdownMark]
    package let compact: Bool
    package let choose: (String) -> Void
    @Environment(\.launcherDropdownHost) private var host
    @State private var id = UUID()

    package var body: some View {
        if let host {
            Hosted(host: host, dropdown: self)
        } else {
            Popped(dropdown: self)
        }
    }

    fileprivate var current: String { options.first { $0.value == selection }?.label ?? (selection.isEmpty ? "-" : selection) }   // 还没读到值时不留一个空框

    @ViewBuilder private var choiceLabel: some View {
        if let artwork { artwork(selection) }
        else if compact {   // 图标 + 「哪一台　哪一份」；没选时是淡的提示字
            HStack(spacing: LauncherTheme.Space.small) {
                if let icon = marks[selection]?.icon ?? marks[selection]?.headingIcon { icon.frame(width: 16) }
                Text(title ?? current).font(LauncherTheme.TypeStyle.detail).truncationMode(.tail)
                    .foregroundStyle(options.contains { $0.value == selection } ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
            }
        }
        else { Text(title ?? current).font(LauncherTheme.TypeStyle.button) }
    }

    /// 一页下拉共用的宽度：照最长的选项（容许它缩小一点），最小 160、最大整栏宽，换选项或换页都不变宽窄
    package static func pageWidth(_ labels: [String]) -> CGFloat {
        guard let face = Typography.manropeFont(size: 13, weight: .semibold) else { return LauncherTheme.Metrics.choiceMinWidth }
        let text = labels.map { CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [.font: face])), nil, nil, nil)) }.max() ?? 0
        return min(max(LauncherTheme.Metrics.choiceMinWidth, ceil(text * LauncherControl.minimumLabelScale) + 2 * LauncherTheme.Space.large + LauncherTheme.Space.small + 12), LauncherControl.width)
    }

    @ViewBuilder fileprivate func face(open: Bool, rowWidth: CGFloat?) -> some View {
        if let bare { bare.contentShape(Rectangle()).launcherHandCursor() } else { chrome(open: open, rowWidth: rowWidth) }
    }

    private func chrome(open: Bool, rowWidth: CGFloat?) -> some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius, style: .continuous)
        let width = fill ? nil : rowWidth
        return HStack(spacing: LauncherTheme.Space.small) {
            choiceLabel.lineLimit(1)
                .minimumScaleFactor(width == nil ? 1 : 0.85)
                .fixedSize(horizontal: !fill && width == nil, vertical: false)
                .frame(maxWidth: fill || width != nil ? .infinity : nil, alignment: .leading)
            Image(systemName: "chevron.down").font(.system(size: LauncherTheme.IconSize.tiny, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 10).rotationEffect(.degrees(open ? 180 : 0)).accessibilityHidden(true)
        }
        .padding(.horizontal, LauncherTheme.Space.large)
        .frame(width: width, height: LauncherControl.height)
        .frame(maxWidth: fill ? .infinity : nil)
        .launcherGlass(open ? LauncherTheme.Colors.active : LauncherTheme.Colors.control, in: shape)
        .overlay(shape.strokeBorder(open ? LauncherPalette.cream.opacity(0.4) : LauncherTheme.Colors.border))
        .foregroundStyle(LauncherTheme.Colors.text)
        .modifier(DropdownFocusTooltip(text: title == nil ? current : "", open: open))   // 固定写字的按钮由外面给悬停提示
        .launcherControlHover()
        .launcherMeasured(label: choiceLabel, room: LauncherControl.choiceWidth - LauncherControl.width + (width ?? LauncherControl.width))
    }

    fileprivate func accessible<V: View>(_ view: V) -> some View {
        view.accessibilityLabel(label.isEmpty ? current : label).accessibilityValue(label.isEmpty || title != nil ? "" : current)
    }

    private struct Hosted: View {
        @ObservedObject var host: LauncherDropdownState
        let dropdown: LauncherDropdown
        @Environment(\.isEnabled) private var enabled
        @Environment(\.launcherControlWidth) private var rowWidth
        @Environment(\.launcherChoiceWidth) private var choiceWidth
        var body: some View {
            let open = host.request?.id == dropdown.id
            dropdown.accessible(
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        host.request = open ? nil : LauncherDropdownRequest(id: dropdown.id, options: dropdown.options, selection: dropdown.selection,
                                                                            label: dropdown.label, artwork: dropdown.artwork, disabledOptions: dropdown.disabledOptions, details: dropdown.details, marks: dropdown.marks, compact: dropdown.compact, choose: dropdown.choose)
                    }
                } label: { dropdown.face(open: open, rowWidth: rowWidth == nil ? nil : choiceWidth ?? rowWidth) }
                .controllerButtonStyle(.plain)
                .dropdownRing(bare: dropdown.bare != nil)
                .opacity(enabled ? 1 : 0.55)
                .anchorPreference(key: LauncherDropdownAnchorKey.self, value: .bounds) { [dropdown.id: $0] }
            )
        }
    }

    /// Without a host the same list opens in a popover.
    private struct Popped: View {
        let dropdown: LauncherDropdown
        @State private var open = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.launcherControlWidth) private var rowWidth
        @Environment(\.launcherChoiceWidth) private var choiceWidth
        var body: some View {
            dropdown.accessible(
                Button { open.toggle() } label: { dropdown.face(open: open, rowWidth: rowWidth == nil ? nil : choiceWidth ?? rowWidth) }
                    .controllerButtonStyle(.plain)
                    .dropdownRing(bare: dropdown.bare != nil)
                    .opacity(enabled ? 1 : 0.55)
                    .popover(isPresented: $open, arrowEdge: .bottom) {
                        LauncherDropdownList(options: dropdown.options, selection: dropdown.selection, label: dropdown.label, artwork: dropdown.artwork, disabledOptions: dropdown.disabledOptions, details: dropdown.details, marks: dropdown.marks, compact: dropdown.compact,
                                             choose: { dropdown.choose($0); open = false }, close: { open = false })
                            .frame(width: LauncherDropdownLayout.width(labels: dropdown.options.map { LauncherDropdownLayout.label($0, dropdown.marks[$0.value]) } + dropdown.details.values, button: 0),
                                   height: min(LauncherDropdownLayout.contentHeight(rows: dropdown.options.count, tall: !dropdown.details.isEmpty, separators: LauncherDropdownLayout.separators(dropdown.options.map(\.value)), headings: dropdown.marks.values.filter { !$0.heading.isEmpty }.count), LauncherDropdownLayout.maxHeight))
                            .preferredColorScheme(.dark)
                            .controllerBackAction("dropdown.pop.close") { open = false }
                    }
            )
        }
    }
}

/// 弹窗里的说明泡泡：Esc 只关泡泡，不连底下的弹窗一起关（按键窗口还是弹窗，它会把同一次 Esc 当成「取消」）
private struct PopoverEscape: ViewModifier {
    let close: () -> Void
    @State private var monitor: Any?
    func body(content: Content) -> some View {
        content
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard event.keyCode == 53 else { return event }
                    close(); return nil
                }
            }
            .onDisappear { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
    }
}
package extension View {
    /// 放在 .popover 的内容上
    func launcherPopoverEscape(_ close: @escaping () -> Void) -> some View { modifier(PopoverEscape(close: close)) }
}

/// 下拉按钮的提示：鼠标悬停或手柄/键盘导航停焦 0.5 秒后显示当前选中项（展开列表时收起）
private struct DropdownFocusTooltip: ViewModifier {
    let text: String
    let open: Bool
    @Environment(\.padControls) private var registry
    func body(content: Content) -> some View {
        if let presentation = registry?.presentation {
            DropdownPadTooltip(content: content, text: text, open: open, presentation: presentation)
        } else {
            content.launcherTooltip(text, placement: .above, delay: 0.5)
        }
    }
}

private struct DropdownPadTooltip<Content: View>: View {
    let content: Content
    let text: String
    let open: Bool
    @ObservedObject var presentation: PadPresentation
    @Environment(\.padToken) private var token
    var body: some View {
        let focused = !open && !text.isEmpty && token != nil && presentation.focusedToken == token
        content.launcherTooltip(text, placement: .above, shown: focused, delay: 0.5)
    }
}
