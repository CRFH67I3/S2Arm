// Derived from NX2Apple (MIT; see frontend/NOTICE).
// S2Arm: shared theme metrics/materials, consistent controls, and keyboard/controller/accessibility actions.
import SwiftUI

package struct LauncherWindowChrome: NSViewRepresentable {
    package init() {}
    package final class ChromeView: NSView {
        package override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.backgroundColor = NSColor(LauncherPalette.background)   // 最底下一定有底色：页面淡入淡出时不透出后面别的 App
            window.isOpaque = true
            window.isMovableByWindowBackground = true
        }
    }
    package func makeNSView(context: Context) -> NSView { ChromeView() }
    package func updateNSView(_ nsView: NSView, context: Context) {}
}

/// What a double-click on the title bar does, as System Settings → Desktop & Dock sets it.
package enum TitlebarAction: Equatable {
    case zoom, minimize, none

    /// `AppleActionOnDoubleClick` ("Maximize", "Fill", "Minimize", "None") wins; the older `AppleMiniaturizeOnDoubleClick` bool is read only
    /// without it; with neither, macOS's default (zoom).
    package static func resolve(actionSetting: String?, miniaturizeFlag: Bool?) -> TitlebarAction {
        if let value = actionSetting?.trimmingCharacters(in: .whitespaces).lowercased(), !value.isEmpty {
            switch value {
            case "minimize": return .minimize
            case "none", "do nothing", "nothing": return .none
            default: return .zoom   // Maximize, Fill, or a value a later macOS adds
            }
        }
        return miniaturizeFlag == true ? .minimize : .zoom
    }

    package static var current: TitlebarAction {
        let d = UserDefaults.standard   // the global domain is searched too
        return resolve(actionSetting: d.string(forKey: "AppleActionOnDoubleClick"),
                       miniaturizeFlag: d.object(forKey: "AppleMiniaturizeOnDoubleClick") as? Bool)
    }

    package func perform(on window: NSWindow?) {
        switch self {
        case .zoom: window?.zoom(nil)   // fills the screen, traffic lights kept; a second one restores
        case .minimize: window?.miniaturize(nil)
        case .none: break
        }
    }
}

/// Sits behind the top bar. Controls above it keep their clicks; on an empty part a double-click does the title bar's action
/// and a single press drags the window (the view takes the mouse-down, so it starts the drag itself).
package struct TitlebarDoubleClick: NSViewRepresentable {
    package init() {}
    package final class DragView: NSView {
        package override var mouseDownCanMoveWindow: Bool { false }
        package override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { TitlebarAction.current.perform(on: window) }
            else { window?.performDrag(with: event) }
        }
    }
    package func makeNSView(context: Context) -> NSView { DragView() }
    package func updateNSView(_ nsView: NSView, context: Context) {}
}

/// The width of a dropdown at the trailing end of a setting row, the same on every page. A row hands it to its trailing controls
/// (`launcherRowControls()`) and LauncherDropdown takes it from there, so a choice does not resize when it changes.
/// Buttons are as wide as their label everywhere; they line up by their trailing edge.
package enum LauncherControl {
    package static let width: CGFloat = LauncherTheme.Metrics.controlWidth
    /// What the label of a button may take.
    package static let buttonLabelWidth: CGFloat = width - 2 * LauncherTheme.Space.large
    /// Buttons, dropdowns and input fields share one height, independent of label or language.
    package static let height: CGFloat = LauncherTheme.Metrics.controlHeight
    /// A label that is a little too long shrinks to this share of its size before it is cut.
    package static let minimumLabelScale: CGFloat = 0.85
    /// The room a dropdown's choice has beside its chevron and the gap to it.
    package static let choiceWidth: CGFloat = buttonLabelWidth - LauncherTheme.Space.small - 10
}

/// What one button or dropdown in a setting row measured when it was drawn: the width its label wants on a single line, the width
/// it has, and the size of the whole control. Only collected when `measuresLauncherControls` is set (LauncherControlWidthTests
/// renders the real pages in every language with it), so the check covers every control a page shows without a list of labels.
package struct LauncherControlSample: Equatable {
    package init(labelWidth: CGFloat, room: CGFloat, size: CGSize) { self.labelWidth = labelWidth; self.room = room; self.size = size }
    package var labelWidth: CGFloat
    package var room: CGFloat
    package var size: CGSize
}

package struct LauncherControlSamples: PreferenceKey {
    package static var defaultValue: [LauncherControlSample] = []
    package static func reduce(value: inout [LauncherControlSample], nextValue: () -> [LauncherControlSample]) { value += nextValue() }
}

private struct LauncherChoiceWidthKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
private struct MeasuresLauncherControlsKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    package var measuresLauncherControls: Bool {
        get { self[MeasuresLauncherControlsKey.self] }
        set { self[MeasuresLauncherControlsKey.self] = newValue }
    }
}

private struct LauncherControlMeasure<Label: View>: ViewModifier {
    let label: Label
    let room: CGFloat
    @Environment(\.measuresLauncherControls) private var measures
    @Environment(\.launcherControlWidth) private var width
    @ViewBuilder func body(content: Content) -> some View {
        if measures && width != nil {
            content.background(GeometryReader { box in
                label.fixedSize().hidden().background(GeometryReader { text in
                    Color.clear.preference(key: LauncherControlSamples.self,
                                           value: [LauncherControlSample(labelWidth: text.size.width,
                                               room: max(0, box.size.width - (LauncherControl.width - room)), size: box.size)])
                })
            })
        } else {
            content
        }
    }
}

extension View {
    /// Reports this control, when it stands in a setting row, and the width its `label` wants (see LauncherControlSample) when a test asks for it.
    package func launcherMeasured<Label: View>(label: Label, room: CGFloat) -> some View {
        modifier(LauncherControlMeasure(label: label, room: room))
    }
}

private struct LauncherControlWidthKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }

extension EnvironmentValues {
    /// Set inside a setting row: every dropdown there is exactly this wide.
    /// 这一页的下拉都用这个宽度，比整栏窄（LauncherDropdown.pageWidth 算）
    package var launcherChoiceWidth: CGFloat? {
        get { self[LauncherChoiceWidthKey.self] }
        set { self[LauncherChoiceWidthKey.self] = newValue }
    }
    package var launcherControlWidth: CGFloat? {
        get { self[LauncherControlWidthKey.self] }
        set { self[LauncherControlWidthKey.self] = newValue }
    }
}

extension View {
    /// The trailing controls of a setting row: dropdowns take LauncherControl.width.
    package func launcherRowControls() -> some View { environment(\.launcherControlWidth, LauncherControl.width) }

    /// This text as wide and as high as a button of a setting row, on one line (for a control drawn by hand, like the cream capsule).
    package func launcherRowControlFrame() -> some View { modifier(LauncherRowControlFrame()) }
}

private struct LauncherRowControlFrame: ViewModifier {
    @Environment(\.launcherControlWidth) private var width
    func body(content: Content) -> some View {
        content
            .lineLimit(1).minimumScaleFactor(width == nil ? 1 : LauncherControl.minimumLabelScale)
            .padding(.horizontal, LauncherTheme.Space.large)
            .frame(width: width, height: width == nil ? nil : LauncherControl.height)
            .launcherMeasured(label: content, room: LauncherControl.buttonLabelWidth)
    }
}

/// 清单行右边的小按钮：停止是有圆框的方块，取消和清掉是没有框的 ×，指到才有底
package struct LauncherRowEndStyle: ButtonStyle, PadRingShaped {
    /// 停止和别的红色按钮同一套：平常淡红框，滑过加红底和流光，焦点只有红框。叉是白的，因为取消会先问、清除不删文件
    let stops: Bool
    let lit: Bool
    let dim: Bool
    package init(stops: Bool, lit: Bool, dim: Bool) { self.stops = stops; self.lit = lit; self.dim = dim }
    package var padRingRadius: CGFloat { .infinity }
    package var padRingTint: Color? { stops ? LauncherPalette.danger : nil }
    package func makeBody(configuration: Configuration) -> some View {
        let danger = LauncherPalette.danger, colors = LauncherTheme.Colors.self, pressed = configuration.isPressed
        configuration.label.font(.system(size: stops ? LauncherTheme.IconSize.tiny : LauncherTheme.IconSize.small, weight: .semibold))
            .foregroundStyle(stops ? danger : colors.text.opacity(dim ? 0.45 : 1)).frame(width: 28, height: 28)
            .background(stops ? pressed ? colors.tintActive(danger) : lit ? colors.tintHover(danger) : colors.control : lit ? colors.hover : .clear, in: Circle())
            .overlay { if stops { Circle().strokeBorder(colors.tintBorder(danger)) } }
            .launcherHoverEdge(Circle(), on: stops && lit, tint: danger)
            .opacity(pressed && !stops ? 0.6 : 1).contentShape(Circle())
    }
}

package struct LauncherSecondaryButtonStyle: ButtonStyle {
    package init(accent: Color? = nil, fill: Bool = false, prominent: Bool = false, capsule: Bool = false,
                 size: LauncherTheme.ButtonSize? = nil, shape: LauncherTheme.ButtonShape? = nil) {
        self.accent = accent
        self.fill = fill
        self.size = size ?? (prominent ? .prominent : .regular)
        self.shape = shape ?? LauncherTheme.defaultShape(self.size, capsule: capsule)
    }
    /// Text and border in this colour (the build bar's Stop); plain white otherwise.
    package var accent: Color? = nil
    package var fill = false
    package var size: LauncherTheme.ButtonSize = .regular
    package var shape: LauncherTheme.ButtonShape = .rounded
    package var prominent: Bool { size == .prominent }
    package var capsule: Bool { shape == .capsule }
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    package func makeBody(configuration: Configuration) -> some View {
        let spec = LauncherTheme.buttonSpec(size, primary: false)
        let controlShape = LauncherControlShape(capsule: capsule)
        configuration.label
            .font(spec.font)
            .labelStyle(LauncherLabelStyle(iconSize: spec.iconSize, spacing: spec.iconSpacing))
            .multilineTextAlignment(.center)
            .lineLimit(1)
            .minimumScaleFactor(LauncherControl.minimumLabelScale)
            .padding(.horizontal, spec.horizontalPadding)
            .frame(height: spec.height)
            .frame(minWidth: spec.minWidth)
            .frame(maxWidth: fill ? .infinity : nil)
            .launcherGlass(configuration.isPressed ? accent.map(LauncherTheme.Colors.tintActive) ?? LauncherTheme.Colors.active
                : hovered ? accent.map(LauncherTheme.Colors.tintHover) ?? LauncherTheme.Colors.hover : LauncherTheme.Colors.control, in: controlShape)
            .overlay(controlShape.strokeBorder(accent.map(LauncherTheme.Colors.tintBorder) ?? LauncherTheme.Colors.border))
            .launcherHoverEdge(controlShape, on: hovered && enabled, tint: accent)
            .foregroundStyle(enabled ? (accent ?? LauncherTheme.Colors.text) : .gray)
            .opacity(enabled ? 1 : 0.55)
            .contentShape(controlShape)
            .onHover { hovered = $0 }
            .launcherMeasured(label: configuration.label.font(spec.font), room: LauncherControl.buttonLabelWidth)
    }
}

/// 没有框的带颜色文字钮（弹窗左下角提醒后面那颗）：滑过、按下多一层同色的淡底，焦点框也用这个颜色
package struct LauncherTintTextButtonStyle: ButtonStyle, PadRingShaped {
    private let tint: Color
    @State private var hovered = false
    package init(tint: Color) { self.tint = tint }
    package var padRingRadius: CGFloat { LauncherTheme.Radius.small }
    package var padRingOutset: CGFloat { 4 }
    package var padRingTint: Color? { tint }
    package func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Radius.small + 4, style: .continuous)
        configuration.label.foregroundStyle(tint)
            .background { shape.fill(configuration.isPressed ? LauncherTheme.Colors.tintActive(tint) : hovered ? LauncherTheme.Colors.tintHover(tint) : .clear).padding(-4) }
            .contentShape(Rectangle()).onHover { hovered = $0 }
    }
}

/// A standalone radio option: the controller focus ring wraps only the circular radio indicator, not the label.
/// 进行中的转圈：系统的小菊花在深色底上是暗灰的、改不了颜色，这里画亮色的一圈
package struct LauncherSpinner: View {
    let size: CGFloat, color: Color
    package init(size: CGFloat = 16, color: Color = LauncherTheme.Colors.progress) { self.size = size; self.color = color }
    package var body: some View {
        let line = max(1.5, size / 8)
        Circle().stroke(LauncherTheme.Colors.borderStrong, lineWidth: line)
            .padding(line / 2).frame(width: size, height: size)
            .overlay { LauncherLoop(image: Self.arc(size, line, color), motion: .spin(from: 0), period: 0.9, decorative: false) }
            .accessibilityHidden(true)
    }
    /// 会转的那一段弧。`LauncherLoop` 把图放大 1.5 倍铺，四周先留出这么多空
    @MainActor private static func arc(_ size: CGFloat, _ line: CGFloat, _ color: Color) -> CGImage? {
        let key = Arc(size: size, color: color)
        if let made = arcs[key] { return made }
        let renderer = ImageRenderer(content: Circle().trim(from: 0, to: 0.3).stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
            .padding(line / 2).frame(width: size, height: size).frame(width: size * 1.5, height: size * 1.5))
        renderer.scale = 3
        let made = renderer.cgImage
        arcs[key] = made
        return made
    }
    private struct Arc: Hashable { let size: CGFloat, color: Color }
    @MainActor private static var arcs: [Arc: CGImage] = [:]
}

/// 单选一项：标题和下面的说明都能点。滑过时圆圈变亮、外面一圈淡白；焦点框圈在圆圈外面。停用时说明照常看得清（多半是写为什么不能选）
package struct LauncherRadioRow<Label: View>: View {
    package let selected: Bool
    package let action: () -> Void
    package let label: Label
    let note: String, noteColor: Color
    let tooltip: String, tooltipShown: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    /// 圆圈占的宽，加上和标题之间的空：说明从这里开始，和标题对齐
    package static var indent: CGFloat { side + LauncherTheme.Space.small }
    private static var side: CGFloat { 16 }
    package init(selected: Bool, note: String = "", noteColor: Color? = nil, tooltip: String = "", tooltipShown: Bool = false, action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.selected = selected; self.action = action; self.label = label(); self.note = note; self.noteColor = noteColor ?? LauncherTheme.Colors.secondary; self.tooltip = tooltip; self.tooltipShown = tooltipShown
    }
    package var body: some View {
        let lit = hovered && enabled && !selected
        VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
            HStack(spacing: LauncherTheme.Space.small) {
                Button(action: action) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: LauncherTheme.IconSize.button, weight: .semibold))
                        .frame(width: Self.side, height: Self.side)
                        .foregroundStyle(selected ? LauncherPalette.cream : lit ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
                        .background { Circle().fill(LauncherTheme.Colors.hover).padding(-LauncherTheme.Focus.radioOutset).opacity(lit ? 1 : 0) }
                }
                .controllerButtonStyle(.launcherSteady)
                .controllerRingRadius(.infinity, outset: LauncherTheme.Focus.radioOutset)
                .allowsHitTesting(false)   // 鼠标由整行接；这颗按钮给手柄和键盘用
                .launcherTooltip(tooltip, placement: .above, shown: tooltipShown && !tooltip.isEmpty, delay: 0.5)
                label
                Spacer(minLength: 0)
            }
            .opacity(enabled ? 1 : 0.45)
            if !note.isEmpty { Text(note).font(LauncherTheme.TypeStyle.caption).foregroundStyle(noteColor).launcherWrap().padding(.leading, Self.indent) }
        }
        .launcherClick(outset: LauncherTheme.Focus.radioOutset, action: action)   // 圆圈外面那圈底色也点得到
        .onHover { hovered = $0 }
        .launcherControlCursor(enabled)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
    }
}

/// 勾选框的方块：没勾是空心框，勾上才填奶油色；「全选」只勾了一部分时画一横。勾选框和平台卡共用。
package struct LauncherCheckmark: View {
    let on: Bool
    let mixed: Bool
    let size: CGFloat
    package init(_ on: Bool, mixed: Bool = false, size: CGFloat = 16) { self.on = on || mixed; self.mixed = mixed; self.size = size }
    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Focus.checkboxRadius, style: .continuous)
        ZStack {
            shape.fill(on ? LauncherPalette.cream : LauncherTheme.Colors.control)
            shape.strokeBorder(on ? LauncherPalette.cream : LauncherTheme.Colors.tertiary)
            if on { Image(systemName: mixed ? "minus" : "checkmark").font(.system(size: LauncherTheme.IconSize.tiny, weight: .heavy)).foregroundStyle(LauncherPalette.background) }
        }.frame(width: size, height: size)
    }
}

/// 不接管手柄方向键的复选框（手柄由调用处的 controllerControl 登记）：样子和其他复选框一样，不用系统那种没勾时像实心灰块的
package struct LauncherCheckboxStyle: ToggleStyle {
    package init() {}
    package func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: LauncherTheme.Space.small) { LauncherCheckmark(configuration.isOn); configuration.label }.contentShape(Rectangle())
        }
        .buttonStyle(.launcherSteady).launcherHandCursor()
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox) }
    }
}

/// The launcher's switch: a cream track when on, a dim one when off.
package struct LauncherSwitchStyle: ToggleStyle {
    package init() {}
    @Environment(\.isEnabled) private var enabled
    package func makeBody(configuration: Configuration) -> some View {
        Button { withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { configuration.isOn.toggle() } } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule(style: .circular).fill(configuration.isOn ? LauncherPalette.cream : LauncherTheme.Colors.active)
                Circle().fill(configuration.isOn ? LauncherPalette.floating : LauncherTheme.Colors.text)
                    .padding(3)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            }
            .frame(width: LauncherTheme.Metrics.switchWidth, height: LauncherTheme.Metrics.switchHeight)
            .overlay { Color.clear.frame(width: LauncherTheme.Metrics.switchTapWidth, height: LauncherTheme.Metrics.switchTapHeight).contentShape(Rectangle()) }
        }
        .controllerButtonStyle(.launcherSteady)
        .controllerRingRadius(.infinity, outset: LauncherTheme.Focus.creamOutset)   // 胶囊开关：焦点框也是胶囊，画在外侧（开着时整条奶油色，贴边的框看不见）
        .opacity(enabled ? 1 : 0.45)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

/// The cream button of the library's hero (Play, Build game, Open on a device). It has one size in every state and language, so
/// the button does not change size when a game goes from not built to built. A long label shrinks, then ends in an ellipsis.
package enum LauncherHeroAction {
    package static let width: CGFloat = 200
    package static let height: CGFloat = 54
    package static let horizontalPadding: CGFloat = 24
    package static let iconSlot: CGFloat = 28
    package static let iconSpacing: CGFloat = 8
    package static let labelWidth = width - 2 * horizontalPadding - iconSlot - iconSpacing
}

package struct LauncherHeroActionLabel: View {
    package init(title: String, symbol: String) { self.title = title; self.symbol = symbol }
    package let title: String
    package let symbol: String

    package var body: some View {
        HStack(spacing: LauncherHeroAction.iconSpacing) {
            Image(systemName: symbol).frame(width: LauncherHeroAction.iconSlot)
            Text(title).lineLimit(1).fixedSize()
        }
        .font(LauncherTheme.TypeStyle.panelTitle)
        .foregroundStyle(.black)
        .padding(.horizontal, LauncherHeroAction.horizontalPadding)
        // 最小这么宽、字长就撑宽（11-14 加日 / 西 / 法：固定宽 + 缩字仍放不下，被截成「Installer sur l'iPh…」）
        .frame(minWidth: LauncherHeroAction.width, minHeight: LauncherHeroAction.height, maxHeight: LauncherHeroAction.height)
        .background(LauncherPalette.cream, in: Capsule(style: .circular))
    }
}

/// The width of a launch option's control (choices, list, slider with its value), so the controls of a card line up
/// in one column whatever their labels.
package enum LaunchControl {
    package static let width: CGFloat = LauncherTheme.Metrics.controlWidth
    /// A slider's value, in percent or in pixels: wide enough for "1920×1080" in 13 pt Manrope semibold with monospaced digits
    /// (71 pt), so every slider of the sheet is equally long and the reset arrows line up.
    package static let valueWidth: CGFloat = 72

    /// Characters the segments of one control share: a segment of 12.5 pt text, 24 pt of padding in 220 pt, takes about 10 with two
    /// choices and 6 with three.
    package static let segmentedCharacters = 20

    /// Segmented for two or three short labels, a menu otherwise. The game's language (DM_LANG) is always a menu, as on the iPhone.
    package static func isSegmented(env: String, labels: [String]) -> Bool {
        guard env != "DM_LANG", labels.count <= 3 else { return false }
        return labels.allSatisfy { $0.count <= segmentedCharacters / max(labels.count, 1) }
    }
}

/// 一行设置里从两三个值选一个；切换页面用 LauncherTabs
/// Each choice takes an equal share of the width it is given; `.fixedSize()` makes each as wide as its label.
package struct LauncherSegmented: View {
    /// `idPrefix`: gives each choice the controller and accessibility id prefix + value. `symbols`: the SF Symbol before a
    /// choice's label. `dots`: a status dot after it.
    package init(options: [(value: String, label: String)], selection: String, idPrefix: String? = nil, symbols: [String: String] = [:],
                 dots: [String: Color] = [:], capsule: Bool = false, choose: @escaping (String) -> Void) {
        self.options = options; self.selection = selection; self.idPrefix = idPrefix; self.symbols = symbols; self.dots = dots; self.choose = choose
        radius = capsule ? LauncherControl.height / 2 : LauncherTheme.Metrics.controlRadius
        curve = capsule ? .circular : .continuous
    }
    /// 胶囊形的用在标题右边换一页内容（欢迎页 Apple / Android）
    let radius: CGFloat
    /// 连续曲率的圆角做不成胶囊：两端会多出一截直线，像毛边
    private let curve: RoundedCornerStyle
    package let options: [(value: String, label: String)]
    package let selection: String
    let idPrefix: String?
    let symbols: [String: String]
    let dots: [String: Color]
    package let choose: (String) -> Void
    @State private var hovered: String?
    package var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { o in
                let on = o.value == selection
                Button { withAnimation(.easeOut(duration: 0.15)) { choose(o.value) } } label: {
                    HStack(spacing: 6) {
                        if let symbol = symbols[o.value] { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).accessibilityHidden(true) }
                        ZStack {   // the bold label always holds the width, so choosing does not move the neighbours
                            Text(o.label).font(LauncherTheme.TypeStyle.detailStrong).hidden()
                            Text(o.label).font(on ? LauncherTheme.TypeStyle.detailStrong : LauncherTheme.TypeStyle.detail)
                        }
                        .lineLimit(1).minimumScaleFactor(0.85)
                        if let dot = dots[o.value] { Circle().fill(dot).frame(width: 6, height: 6) }
                    }
                    .foregroundStyle(on || hovered == o.value ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
                        .padding(.horizontal, 12).frame(height: LauncherControl.height - 6)
                        .frame(maxWidth: .infinity)
                        .background(on ? LauncherTheme.Colors.active : .clear, in: RoundedRectangle(cornerRadius: radius - 3, style: curve))   // neutral: cream is only for the main button
                        .contentShape(RoundedRectangle(cornerRadius: radius - 3, style: curve))
                }
                .controllerButtonStyle(.launcherSteady)
                .controllerRingRadius(radius - 3)
                .modifier(SegmentID(id: idPrefix.map { $0 + o.value }))
                .accessibilityAddTraits(on ? .isSelected : [])
                .onHover { hovered = $0 ? o.value : (hovered == o.value ? nil : hovered) }
            }
        }
        .padding(4)
        .frame(height: LauncherControl.height)
        .launcherGlass(in: RoundedRectangle(cornerRadius: radius, style: curve))
        .overlay(RoundedRectangle(cornerRadius: radius, style: curve).strokeBorder(LauncherTheme.Colors.border))
    }
}

private struct SegmentID: ViewModifier {
    let id: String?
    func body(content: Content) -> some View {
        if let id { content.controllerID(id).accessibilityIdentifier(id) } else { content }
    }
}

/// A slider without tick marks: a thin track, a cream fill and a round knob; snaps to its step.
package struct LauncherSlider: View {
    package init(value: Double, range: ClosedRange<Double>, step: Double, change: @escaping (Double) -> Void) {
        self.value = value; self.range = range; self.step = step; self.change = change
    }
    package let value: Double
    package let range: ClosedRange<Double>
    package let step: Double
    package let change: (Double) -> Void
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @State private var pointerFocused = false
    package var body: some View {
        GeometryReader { g in
            let span = range.upperBound - range.lowerBound
            let fraction = span > 0 ? (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / span : 0
            let knob: CGFloat = 16, track = g.size.width - knob
            ZStack(alignment: .leading) {
                Capsule(style: .circular).fill(LauncherTheme.Colors.active).frame(height: 4).padding(.horizontal, knob / 2)
                Capsule(style: .circular).fill(LauncherPalette.cream).frame(width: track * fraction + knob / 2, height: 4).padding(.leading, knob / 2)
                Circle().fill(LauncherPalette.cream).frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .offset(x: track * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle().inset(by: -LauncherTheme.Space.small))
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard enabled else { return }
                pointerFocused = true
                let raw = range.lowerBound + Double(min(max(drag.location.x - knob / 2, 0), track) / max(track, 1)) * span
                let snapped = step > 0 ? (raw / step).rounded() * step : raw
                change(min(max(snapped, range.lowerBound), range.upperBound))
            })
        }
        .frame(height: 20)   // 选中框只圈滑杆，不碰这一行上下的线
        .focusable(enabled).focused($focused)
        .onChange(of: focused) { if !$0 { pointerFocused = false } }
        .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius, style: .continuous)
            .strokeBorder(focused && !pointerFocused ? LauncherTheme.Colors.focus : .clear, lineWidth: LauncherTheme.Focus.lineWidth).padding(-LauncherTheme.Space.xSmall).allowsHitTesting(false))
        .onMoveCommand { direction in
            pointerFocused = false
            if direction == .left { adjust(-1) } else if direction == .right { adjust(1) }
        }
        .accessibilityRepresentation {
            if step > 0 { Slider(value: Binding(get: { value }, set: change), in: range, step: step).labelsHidden() }
            else { Slider(value: Binding(get: { value }, set: change), in: range).labelsHidden() }
        }
        .controllerControl(activate: { pointerFocused = false; focused = true }, adjust: adjust, keyboardRing: false).launcherHandCursor()   // 焦点框上面自己画了
        .controllerRingRadius(LauncherTheme.Metrics.controlRadius, outset: LauncherTheme.Space.xSmall)
        .frame(height: LauncherControl.height)
    }

    private func adjust(_ direction: Int) {
        guard enabled else { return }
        let increment = step > 0 ? step : (range.upperBound - range.lowerBound) / 100
        change(min(max(value + Double(direction) * increment, range.lowerBound), range.upperBound))
    }
}

extension LauncherSecondaryButtonStyle: PadRingShaped {
    package var padRingRadius: CGFloat { capsule ? .infinity : LauncherTheme.Metrics.controlRadius }
    package var padRingTint: Color? { accent }
}

package struct LauncherButtonIcon: View {
    let systemName: String
    package init(_ systemName: String) { self.systemName = systemName }
    package var body: some View {
        // SF Symbols 的 checkmark 视觉占比大于 xmark，在按钮里缩放到 0.8 对齐邻近图标
        Image(systemName: systemName)
            .scaleEffect(systemName == "checkmark" ? 0.8 : 1)
    }
}

extension Button where Label == SwiftUI.Label<Text, LauncherButtonIcon> {
    /// 弹窗和页面里的按钮都带图标（使用者 12-28）；系统自带的同款要 macOS 14
    package init(_ title: String, icon: String, action: @escaping () -> Void) {
        self.init(action: action) { SwiftUI.Label { Text(title) } icon: { LauncherButtonIcon(icon) } }
    }
}
