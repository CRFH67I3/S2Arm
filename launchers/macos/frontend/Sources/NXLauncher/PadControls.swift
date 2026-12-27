// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI

/// Buttons register their actual action and view, including when SwiftUI has not
/// materialized its out-of-process accessibility tree. Native panels use AppKit.
@MainActor package protocol PadControlRegistry: AnyObject {
    var presentation: PadPresentation { get }
    func register(_ control: PadControl)
    func removeControl(_ token: UUID)
}
package struct PadControl {
    /// Identity of this native registration, independent of the semantic control ID.
    package let token: UUID
    package let id: String
    package let scope: String
    package let view: NSView
    package let enabled: Bool
    package let activate: () -> Void
    package let adjust: ((Int) -> Void)?
    package let preferred: Bool
    package var shortcuts: [PadShortcut] = []
    package var shortcutsRequireFocus = false
    /// Corner radius of the control's own edge; the focus ring is drawn on that edge with this radius (nil = theme control radius).
    package var ringRadius: CGFloat? = nil
    /// How far outside the edge the ring sits (0 = on the edge). A cream-filled control uses an outset, concentric ring: cream on cream is invisible.
    package var ringOutset: CGFloat = 0
    /// 整行能点的勾选项：框只圈左边那个勾选框（见 `PadRingBox`）；nil = 圈整个控件
    package var ringBox: PadRingBox? = nil
    /// Only answers its shortcuts (e.g. B closes a nested menu); never a focus target, never hides AX controls under it.
    package var shortcutOnly = false
    /// 鼠标点它执行的动作，只有与 activate（手柄 A）不同时才给（如首页搜索钮：鼠标原位展开、A 开屏幕键盘）；nil = 同 activate。
    ///   单测不上屏、不接合成鼠标事件，「鼠标点了它」经这里走（LauncherPadNavigation.pointerActivate），与按钮自己的动作是同一个函数
    package var pointer: (() -> Void)? = nil
    /// 输入框：按 A 打开屏幕键盘，改的是这块区域里的那个原生输入框
    package var editsText = false
    /// 画这个控件的 SwiftUI 视图（环境值 `padToken`）；原生视图会重建，`token` 跟着换，这个不换
    package var owner: UUID? = nil
}
/// 框圈在控件左边的那个勾选框上，不圈整行：`size` 是勾选框边长，`line` 是它所在那一行的高（nil = 整个控件上下居中）
package struct PadRingBox: Equatable {
    package let size: CGFloat
    package let line: CGFloat?
    /// 输入框嵌在更大的胶囊里：框往左右伸到胶囊两端，高 `size`、上下居中。nil = 上面那种勾选框
    private var reach: [CGFloat]? = nil
    package init(size: CGFloat, line: CGFloat?) { self.size = size; self.line = line }
    package init(height: CGFloat, leading: CGFloat, trailing: CGFloat) { size = height; line = nil; reach = [leading, trailing] }
    /// `flipped`：y 往下加（SwiftUI）；屏幕坐标是往上加
    package func rect(in frame: CGRect, flipped: Bool) -> CGRect {
        if let reach { return CGRect(x: frame.minX - reach[0], y: frame.midY - size / 2, width: frame.width + reach[0] + reach[1], height: size) }
        let inset = ((line ?? frame.height) - size) / 2
        return CGRect(x: frame.minX, y: flipped ? frame.minY + inset : frame.maxY - inset - size, width: size, height: size)
    }
}
/// Identifiers of controls the controller navigation skips, including its accessibility fallback.
@MainActor package enum PadExclusion { package static var ids: Set<String> = [] }
/// 分页标签（LauncherTabs）的编号前缀和现在选中的那一页：手柄 L / R 换页用
@MainActor package enum PadTabs { package static var selected: [String: String] = [:] }
/// A button style that tells the focus ring its shape, so the ring sits exactly on the control's border.
/// Circles and capsules return `.infinity` (clamped to half the height).
package protocol PadRingShaped { var padRingRadius: CGFloat { get }; var padRingOutset: CGFloat { get } }
extension PadRingShaped { package var padRingOutset: CGFloat { 0 } }
private struct PadRingRadiusKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
private struct PadRingOutsetKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
private struct PadRingBoxKey: EnvironmentKey { static let defaultValue: PadRingBox? = nil }
/// A operates the focused control; the right trigger submits the current page.
/// Hints follow the primary player's controller family and face-button mapping.
package enum PadShortcut: String, CaseIterable {
    case primary, back, secondary, tertiary, leftTrigger, rightTrigger
    /// 界面上显示的键：确认键（rightTrigger）一律显示 A——单只 Joy-Con 没有 ZR（11-16）。ZR / R2 / RT 照样能按，只是不画出来
    package var displayed: PadShortcut { self == .rightTrigger ? .primary : self }
    package var symbol: String {
        switch self {
        case .primary: return "a.circle"
        case .back: return "b.circle"
        case .secondary: return "x.circle"
        case .tertiary: return "y.circle"
        case .leftTrigger: return "lt.rectangle.roundedtop"
        case .rightTrigger: return "rt.rectangle.roundedtop"
        }
    }
}
@MainActor package final class PadPresentation: ObservableObject {
    @Published package var connected = false
    @Published package var symbols: [PadShortcut: String] = [:]
    /// 手柄焦点框现在画在哪个控件上（`PadControl.owner`）；没用手柄时是 nil
    @Published package var focusedToken: UUID?
    package init() {}
}
private struct PadShortcutsKey: EnvironmentKey { static let defaultValue: [PadShortcut] = [] }
private struct PadShortcutsRequireFocusKey: EnvironmentKey { static let defaultValue = false }
private struct PadRegistryKey: EnvironmentKey { static let defaultValue: (any PadControlRegistry)? = nil }
private struct PadTokenKey: EnvironmentKey { static let defaultValue: UUID? = nil }
private struct PadControlIDKey: EnvironmentKey { static let defaultValue: String? = nil }
private struct PadControlScopeKey: EnvironmentKey { static let defaultValue = "page" }
private struct PadPreferredKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    package var padControls: (any PadControlRegistry)? { get { self[PadRegistryKey.self] } set { self[PadRegistryKey.self] = newValue } }
    package var padToken: UUID? { get { self[PadTokenKey.self] } set { self[PadTokenKey.self] = newValue } }
    package var padControlID: String? { get { self[PadControlIDKey.self] } set { self[PadControlIDKey.self] = newValue } }
    package var padRingRadius: CGFloat? { get { self[PadRingRadiusKey.self] } set { self[PadRingRadiusKey.self] = newValue } }
    package var padRingOutset: CGFloat? { get { self[PadRingOutsetKey.self] } set { self[PadRingOutsetKey.self] = newValue } }
    package var padRingBox: PadRingBox? { get { self[PadRingBoxKey.self] } set { self[PadRingBoxKey.self] = newValue } }
    package var padControlScope: String { get { self[PadControlScopeKey.self] } set { self[PadControlScopeKey.self] = newValue } }
    package var padPreferred: Bool { get { self[PadPreferredKey.self] } set { self[PadPreferredKey.self] = newValue } }
    package var padShortcuts: [PadShortcut] { get { self[PadShortcutsKey.self] } set { self[PadShortcutsKey.self] = newValue } }
    package var padShortcutsRequireFocus: Bool { get { self[PadShortcutsRequireFocusKey.self] } set { self[PadShortcutsRequireFocusKey.self] = newValue } }
}
extension View {
    package func controllerID(_ id: String) -> some View { environment(\.padControlID, id).accessibilityIdentifier(id) }
    /// A control the controller must never reach (no focus, no A): mouse only. Keeps the accessibility identifier.
    package func controllerExcluded(_ id: String) -> some View {
        accessibilityIdentifier(id).onAppear { PadExclusion.ids.insert(id) }
    }
    /// The focus ring's corner radius for a hand-drawn control (`.plain` buttons); styled buttons take it from their style.
    package func controllerRingRadius(_ radius: CGFloat, outset: CGFloat = 0) -> some View {
        environment(\.padRingRadius, radius).environment(\.padRingOutset, outset)
    }
    /// 整行能点的勾选项：手柄和键盘的框都只圈左边的 `LauncherCheckmark`。`line` 是勾选框所在那一行的高，不给就是整行居中
    package func controllerRingOnCheckmark(size: CGFloat = 16, line: CGFloat? = nil) -> some View {
        controllerRingRadius(LauncherTheme.Focus.checkboxRadius, outset: LauncherTheme.Focus.checkboxOutset)
            .environment(\.padRingBox, PadRingBox(size: size, line: line))
    }
    /// B on the controller runs `action` while this view is in the active window (closes a nested menu only, not its parent popover).
    package func controllerBackAction(_ id: String, _ action: @escaping () -> Void) -> some View {
        background(Color.clear.modifier(PadControlModifier(explicitID: id, activate: action, forcedShortcuts: [.back], shortcutOnly: true)))
    }
    package func controllerScope(_ scope: String) -> some View { environment(\.padControlScope, scope) }
    package func controllerPreferredFocus(_ preferred: Bool) -> some View { environment(\.padPreferred, preferred) }
    /// Secondary submit actions in a page with multiple tasks require focus, so
    /// R2 cannot start an unrelated row or replace the page's default action.
    /// Back and other aliases remain available regardless of focus.
    package func controllerShortcut(_ shortcuts: PadShortcut..., focused: Bool = false) -> some View { controllerShortcuts(shortcuts, focused: focused) }
    /// 有时有、有时没有快捷键的按钮：没有时给空的
    package func controllerShortcuts(_ shortcuts: [PadShortcut], focused: Bool = false) -> some View {
        environment(\.padShortcuts, shortcuts).environment(\.padShortcutsRequireFocus, focused)
    }
    package func controllerConnectedOnly() -> some View { modifier(PadConnectedOnlyModifier()) }
    package func controllerButtonStyle<S: ButtonStyle>(_ style: S) -> some View { buttonStyle(PadVisualButtonStyle(style: style)) }
    package func controllerButtonStyle<S: PrimitiveButtonStyle>(_ style: S) -> some View { buttonStyle(PadPrimitiveButtonStyle(style: style)) }
    /// 输入框向手柄登记：在滚动区里也走得到，按 A 打开屏幕键盘。共用输入框样式已经带上，各页不用另写
    package func controllerTextField(radius: CGFloat) -> some View {
        modifier(PadControlModifier(activate: {}, styleRadius: radius, editsText: true))
    }
    package func controllerControl(id: String? = nil, activate: @escaping () -> Void, adjust: ((Int) -> Void)? = nil, pointer: (() -> Void)? = nil,
                                   keyboardRing: Bool = true) -> some View {
        modifier(PadControlModifier(explicitID: id, activate: activate, adjust: adjust, pointer: pointer, keyboardRing: keyboardRing))
    }
    /// 关掉 macOS 自带的蓝色焦点框（方角，和主题对不上）。焦点一律由启动器自己画 `focus` 色的框
    @ViewBuilder package func launcherSystemFocusRingHidden() -> some View {
        if #available(macOS 14.0, *) { focusEffectDisabled() } else { self }
    }
    /// 键盘焦点（系统「键盘导航」开着时按 Tab）：和手柄焦点框同色、同形状。`controllerButtonStyle` / `controllerControl` 已经带上
    package func launcherKeyboardFocus(radius: CGFloat?, outset: CGFloat = 0, box: PadRingBox? = nil) -> some View {
        modifier(LauncherKeyboardFocus(radius: radius, outset: outset, box: box))
    }
}
private struct LauncherKeyboardFocus: ViewModifier {
    /// 同 PadControl.ringRadius：nil = 没有边框的文字钮，框往外让开
    let radius: CGFloat?
    let outset: CGFloat
    let box: PadRingBox?
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.focused($focused).overlay { if focused { ring.allowsHitTesting(false).accessibilityHidden(true) } }
            .launcherSystemFocusRingHidden()
    }
    private var ring: some View {
        GeometryReader { g in
            let area = CGRect(origin: .zero, size: g.size), edge = box?.rect(in: area, flipped: true) ?? area
            let r = radius.map { min($0, edge.height / 2, edge.width / 2) + outset } ?? LauncherTheme.Focus.plainRadius
            LauncherFocusRing(radius: r)
                .padding(.horizontal, radius == nil ? -LauncherTheme.Focus.plainPaddingX : -outset)
                .padding(.vertical, radius == nil ? -LauncherTheme.Focus.plainPaddingY : -outset)
                .frame(width: edge.width, height: edge.height).offset(x: edge.minX, y: edge.minY)
        }
    }
}
/// 选项卡片、分页、开关、勾选行、封面：按下时样子不变，点了直接换成选中的样子。
/// 系统的 `.plain` 按下会把整块调暗、放开再变回来，大块的控件看起来像闪了一下
package struct LauncherSteadyButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    package init() {}
    package func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(enabled ? 1 : 0.5) }
}
extension ButtonStyle where Self == LauncherSteadyButtonStyle {
    package static var launcherSteady: LauncherSteadyButtonStyle { LauncherSteadyButtonStyle() }
}
private struct PadVisualButtonStyle<Style: ButtonStyle>: PrimitiveButtonStyle {
    let style: Style
    func makeBody(configuration: Configuration) -> some View {
        Button(action: configuration.trigger) { PadButtonLabel(label: configuration.label) }
            .buttonStyle(style).modifier(PadControlModifier(activate: configuration.trigger, styleRadius: (style as? any PadRingShaped)?.padRingRadius,
                                                   styleOutset: (style as? any PadRingShaped)?.padRingOutset ?? 0))
    }
}
private struct PadPrimitiveButtonStyle<Style: PrimitiveButtonStyle>: PrimitiveButtonStyle {
    let style: Style
    func makeBody(configuration: Configuration) -> some View {
        Button(action: configuration.trigger) { PadButtonLabel(label: configuration.label) }
            .buttonStyle(style).modifier(PadControlModifier(activate: configuration.trigger))
    }
}
private struct PadButtonLabel<Label: View>: View {
    let label: Label
    @Environment(\.padShortcuts) private var shortcuts
    @Environment(\.padShortcutsRequireFocus) private var requireFocus
    @Environment(\.padControls) private var registry
    /// 要有焦点才响应确认键的按钮，焦点框已经说明了，不再画 A：一排里只有主按钮带 A，不会两颗按钮都写 A
    private var hint: PadShortcut? { requireFocus ? shortcuts.first { $0.displayed != .primary } : shortcuts.first }
    @ViewBuilder var body: some View {
        if let shortcut = hint, let presentation = registry?.presentation {
            PadConnectedButtonLabel(label: label, shortcut: shortcut, presentation: presentation)
        } else { label }
    }
}
private struct PadConnectedButtonLabel<Label: View>: View {
    let label: Label
    let shortcut: PadShortcut
    @ObservedObject var presentation: PadPresentation
    @ViewBuilder var body: some View {
        if presentation.connected {
            HStack(spacing: 6) {
                PadGlyph(presentation.symbols[shortcut.displayed] ?? shortcut.displayed.symbol)
                    .font(.system(size: LauncherTheme.IconSize.row, weight: .medium)).accessibilityHidden(true)
                label
            }
        } else { label }
    }
}
private struct PadConnectedOnlyModifier: ViewModifier {
    @Environment(\.padControls) private var registry
    @ViewBuilder func body(content: Content) -> some View {
        if let presentation = registry?.presentation {
            PadConnectedContent(content: content, presentation: presentation)
        }
    }
}
private struct PadConnectedContent<Content: View>: View {
    let content: Content
    @ObservedObject var presentation: PadPresentation
    @ViewBuilder var body: some View {
        if presentation.connected { content }
    }
}
private struct PadControlModifier: ViewModifier {
    var explicitID: String?
    let activate: () -> Void
    var adjust: ((Int) -> Void)?
    var pointer: (() -> Void)? = nil
    var styleRadius: CGFloat? = nil
    var styleOutset: CGFloat = 0
    var forcedShortcuts: [PadShortcut]? = nil
    var shortcutOnly = false
    var editsText = false
    /// false = 控件自己画焦点（输入框、滑杆），这里只关掉系统的蓝框
    var keyboardRing = true
    @Environment(\.padRingOutset) private var ringOutsetOverride
    @Environment(\.padRingBox) private var ringBox
    @State private var token = UUID()
    @Environment(\.padRingRadius) private var ringRadius
    @Environment(\.padControls) private var registry
    @Environment(\.padControlID) private var identifier
    @Environment(\.padControlScope) private var scope
    @Environment(\.isEnabled) private var enabled
    @Environment(\.padPreferred) private var preferred
    @Environment(\.padShortcuts) private var shortcuts
    @Environment(\.padShortcutsRequireFocus) private var shortcutsRequireFocus
    private var radius: CGFloat? { ringRadius ?? styleRadius }
    private var outset: CGFloat { ringRadius == nil ? styleOutset : (ringOutsetOverride ?? 0) }
    @ViewBuilder private func focusStyled(_ content: Content) -> some View {
        if keyboardRing, !editsText, !shortcutOnly {
            content.launcherKeyboardFocus(radius: radius, outset: outset, box: ringBox)
        } else {
            content.launcherSystemFocusRingHidden()
        }
    }
    /// 输入框由 CursorArea 换，滑杆自己换
    @ViewBuilder private func cursor<V: View>(_ view: V) -> some View {
        if keyboardRing, !editsText, !shortcutOnly { view.launcherHandCursor(enabled) } else { view }
    }
    func body(content: Content) -> some View {
        cursor(focusStyled(content).environment(\.padToken, token)).background { if !enabled, !shortcutOnly { CursorArea(cursor: .operationNotAllowed) } else if editsText { CursorArea(cursor: .pointingHand) } }.background {
            if registry != nil {
                PadControlFrame(registry: registry, id: explicitID ?? identifier ?? "control." + token.uuidString,
                    scope: scope, enabled: enabled, activate: activate, adjust: adjust, preferred: preferred && !shortcutOnly, shortcuts: forcedShortcuts ?? shortcuts,
                    shortcutsRequireFocus: shortcutsRequireFocus, ringRadius: radius,
                    ringOutset: outset, ringBox: ringBox, shortcutOnly: shortcutOnly, pointer: pointer, editsText: editsText, owner: token)
            }
        }
    }
}
/// 系统不会替我们换的两种游标：置灰的控件换成「禁止」；输入框和按钮一样换成手指，点进去打字时还给系统的文字游标。
/// 移开就还原。所有按钮、下拉、开关、输入框都经过 PadControlModifier，各页不用另写
private struct CursorArea: NSViewRepresentable {
    let cursor: NSCursor
    final class Host: NSView {
        var cursor = NSCursor.arrow
        private var inside = false
        /// 正在这个输入框里打字：要看得到光标插在哪两个字中间。右边的「粘贴」不算，照样是手指
        private var typing: Bool {
            guard let window, let editor = window.firstResponder as? NSTextView else { return false }
            let area = convert(editor.visibleRect, from: editor)
            return bounds.intersects(area) && convert(window.mouseLocationOutsideOfEventStream, from: nil).x <= area.maxX
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self))
        }
        private func show() { inside = true; (typing ? .iBeam : cursor).set() }
        private func restore() { if inside { inside = false; NSCursor.arrow.set() } }
        override func cursorUpdate(with event: NSEvent) { show() }
        override func mouseEntered(with event: NSEvent) { show() }
        override func mouseMoved(with event: NSEvent) { show() }
        override func mouseExited(with event: NSEvent) { restore() }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { restore() }
            super.viewWillMove(toWindow: newWindow)
        }
    }
    func makeNSView(context: Context) -> Host { let host = Host(); host.cursor = cursor; return host }
    func updateNSView(_ view: Host, context: Context) { view.cursor = cursor }
}
private struct PadControlFrame: NSViewRepresentable {
    let registry: (any PadControlRegistry)?
    let id: String
    let scope: String
    let enabled: Bool
    let activate: () -> Void
    let adjust: ((Int) -> Void)?
    let preferred: Bool
    let shortcuts: [PadShortcut]
    let shortcutsRequireFocus: Bool
    let ringRadius: CGFloat?
    let ringOutset: CGFloat
    let ringBox: PadRingBox?
    let shortcutOnly: Bool
    var pointer: (() -> Void)? = nil
    var editsText = false
    var owner: UUID? = nil
    final class Host: NSView {
        weak var registry: (any PadControlRegistry)?
        // SwiftUI can overlap old and new hosts during a button-style update.
        // Each host must remove only its own registration when dismantled.
        let token = UUID()
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        if let previous = view.registry, previous !== registry { previous.removeControl(view.token) }
        view.registry = registry
        registry?.register(PadControl(token: view.token, id: id, scope: scope, view: view, enabled: enabled, activate: activate, adjust: adjust, preferred: preferred, shortcuts: shortcuts, shortcutsRequireFocus: shortcutsRequireFocus, ringRadius: ringRadius, ringOutset: ringOutset, ringBox: ringBox, shortcutOnly: shortcutOnly, pointer: pointer, editsText: editsText, owner: owner))
    }
    static func dismantleNSView(_ view: Host, coordinator: ()) {
        view.registry?.removeControl(view.token)
    }
}

/// Preserve the requested system switch/checkbox appearance and expose its value
/// action directly; it must not depend on the macOS Full Keyboard Access setting.
package struct PadToggleStyle<Style: ToggleStyle>: ToggleStyle {
    let style: Style
    package init(_ style: Style) { self.style = style }
    @ViewBuilder package func makeBody(configuration: Configuration) -> some View {
        if #available(macOS 15.0, *), style is CheckboxToggleStyle {
            PadCheckboxToggleBody(style: style, configuration: configuration)
        } else {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(style)
                .modifier(PadControlModifier(activate: { configuration.isOn.toggle() }, adjust: { configuration.isOn = $0 > 0 },
                                             styleRadius: (style as? any PadRingShaped)?.padRingRadius))
        }
    }
}

@available(macOS 15.0, *)
private struct PadCheckboxToggleBody<Style: ToggleStyle>: View {
    let style: Style
    let configuration: ToggleStyleConfiguration
    @Environment(\.labelsVisibility) private var labelsVisibility
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        HStack(spacing: labelsVisibility == .hidden ? 0 : 6) {
            Button { configuration.isOn.toggle() } label: { LauncherCheckmark(configuration.isOn, mixed: configuration.isMixed).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .modifier(PadControlModifier(activate: { configuration.isOn.toggle() }, adjust: { configuration.isOn = $0 > 0 },
                                             styleRadius: LauncherTheme.Focus.checkboxRadius, styleOutset: LauncherTheme.Focus.checkboxOutset))
            if labelsVisibility != .hidden {
                configuration.label
                    .contentShape(Rectangle())
                    .onTapGesture { configuration.isOn.toggle() }.launcherHandCursor(enabled)
            }
        }
        .opacity(enabled ? 1 : 0.45)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(style)
        }
    }
}
