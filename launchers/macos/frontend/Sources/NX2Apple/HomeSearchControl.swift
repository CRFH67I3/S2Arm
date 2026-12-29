// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher

/// The Home search stays in the control row while its capsule expands toward the available space.
struct HomeSearchControl: View {
    @Binding var isExpanded: Bool
    @Binding var text: String
    let width: CGFloat
    /// 一直展开着（批量页）：放大镜只把光标放进框里，不收起
    var fixed = false
    let edit: (@escaping () -> Void) -> Void
    @EnvironmentObject private var loc: Localizer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.padControls) private var padControls
    @FocusState private var focused: Bool
    @State private var hovered = false
    @State private var editingWithController = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: toggleFromPointer) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: LauncherTheme.IconSize.button, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).controllerControl(id: "home.search", activate: editFromController, pointer: toggleFromPointer).controllerRingRadius(.infinity)
            .environment(\.padRingBox, isExpanded ? PadRingBox(height: 40, leading: 0, trailing: width - 40) : nil)   // 展开后和输入框共用整个胶囊那一圈
            .controllerID("home.search")
            .launcherTooltip(loc.t(isExpanded && !fixed ? "home.collapseSearch" : "home.search"), placement: .below)
            .accessibilityLabel(loc.t(isExpanded && !fixed ? "home.collapseSearch" : "home.search"))
            .accessibilityValue(text).accessibilityAddTraits(isExpanded ? .isSelected : [])
            // Keep the field mounted so focus changes target an existing native text control,
            // including while the capsule animates or the screen keyboard owns the key window.
            HStack(spacing: LauncherTheme.Space.xSmall) {
                TextField("", text: $text, prompt: Text(loc.t(fixed || width <= LauncherControl.width ? "home.search.compact" : "home.search"))
                    .foregroundColor(LauncherTheme.Colors.placeholder))
                    .textFieldStyle(.plain).font(LauncherTheme.TypeStyle.body)
                    .focused($focused)
                    .onExitCommand { focused = false; isExpanded = false }
                    .controllerControl(id: "home.search.field", activate: editFromController, keyboardRing: false)
                    // 焦点框圈整个胶囊：左边放大镜 40，右边留白 6，有清除钮再加它的位置
                    .controllerRingRadius(.infinity)
                    .environment(\.padRingBox, PadRingBox(height: 40, leading: 40, trailing: 6 + (text.isEmpty ? 0 : 28 + LauncherTheme.Space.xSmall)))
                    .accessibilityLabel(loc.t("home.search")).accessibilityIdentifier("home.search.field")
                if !text.isEmpty {
                    Button { text = ""; focused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(width: 28, height: 28).contentShape(Circle())
                    }
                    .controllerButtonStyle(.launcherGlyph).controllerID("home.search.clear")
                    .launcherTooltip(loc.t("home.clearSearch"), placement: .below).accessibilityLabel(loc.t("home.clearSearch"))
                }
            }
            .padding(.trailing, 6)   // 清除钮的圆心和右端圆弧同心
            .opacity(isExpanded ? 1 : 0).disabled(!isExpanded).allowsHitTesting(isExpanded).accessibilityHidden(!isExpanded)
        }
        // Keep the icon in the same leading slot while the outer capsule reveals the field.
        .frame(width: width, height: 40, alignment: .leading)
        .frame(width: isExpanded ? width : 40, height: 40, alignment: .leading)
        .foregroundStyle(LauncherTheme.Colors.text)
        .launcherGlass(hovered ? LauncherTheme.Colors.control : .clear, in: Capsule(style: .circular), overArt: true)
        .overlay(Capsule(style: .circular).strokeBorder(isExpanded ? LauncherTheme.Colors.borderStrong : LauncherTheme.Colors.border))
        .launcherHoverEdge(Capsule(style: .circular), on: hovered || focused)
        .clipShape(Capsule(style: .circular))
        // 焦点框画在胶囊自身上（跟展开/收合 0.24s 动画同步缩放，不会像窗口外层浮框那样收合时卡在展开左端再瞬移）
        .overlay {
            if let navigation = padControls as? LauncherPadNavigation {
                SearchCapsuleFocusRing(navigation: navigation)
            }
        }
        .contentShape(Capsule(style: .circular))
        .onHover { hovered = $0 }   // 展开前后都是整个胶囊一起亮，不只亮放大镜那一格
        .background(ClickAwayDismissal(active: isExpanded && !editingWithController) {
            guard !editingWithController else { return }
            focused = false; isExpanded = false
        })
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: isExpanded)
        .onChange(of: isExpanded) { focused = $0 && !editingWithController }
        .onChange(of: focused) { if !$0 && !editingWithController { isExpanded = false } }
        .accessibilityElement(children: .contain).accessibilityIdentifier("home.search.control")
    }

    /// 鼠标点放大镜：原位展开 / 收起（按钮动作；登记成指针动作，单测经 LauncherPadNavigation.pointerActivate 走同一个函数）
    private func toggleFromPointer() {
        if fixed { focused = true; return }
        focused = false
        isExpanded.toggle()
    }

    private func editFromController() {
        editingWithController = true
        isExpanded = true
        focused = false
        edit {
            editingWithController = false
            focused = true
        }
    }
}

/// 搜索胶囊自绘手柄焦点框：跟随胶囊宽度动画同步展开与收合；清除钮（`home.search.clear`）仍由窗口层绘制独立圆框
private struct SearchCapsuleFocusRing: View {
    @ObservedObject var navigation: LauncherPadNavigation
    @ObservedObject var presentation: PadPresentation
    init(navigation: LauncherPadNavigation) {
        self.navigation = navigation
        self.presentation = navigation.presentation
    }
    var body: some View {
        if navigation.visible, presentation.focusedToken != nil,
           navigation.focusedID == "home.search" || navigation.focusedID == "home.search.field" {
            LauncherFocusRing(radius: LauncherTheme.Radius.large)
        }
    }
}

/// Blank areas and most macOS buttons do not take text focus when clicked.
/// Observe those clicks without intercepting the action at their destination. Shared by the home search field and the notices.
struct ClickAwayDismissal: NSViewRepresentable {
    let active: Bool
    var onResign = true
    /// Which clicks count as inside. Default: the bounds of this view.
    var inside: ((NSEvent) -> Bool)? = nil
    let dismiss: () -> Void
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        view.active = active
        view.onResign = onResign
        view.inside = inside
        view.dismiss = dismiss
    }
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.stopObserving() }

    final class Host: NSView {
        var active = false, onResign = true
        var inside: ((NSEvent) -> Bool)?
        var dismiss: () -> Void = {}
        private var monitor: Any?
        private var resignation: NSObjectProtocol?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, self.active else { return event }
                if !(self.inside?(event) ?? (event.window === self.window && self.bounds.contains(self.convert(event.locationInWindow, from: nil)))) {
                    self.dismiss()
                }
                return event
            }
            resignation = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                object: window, queue: .main) { [weak self] _ in
                    guard let self, self.active, self.onResign else { return }
                    self.dismiss()
                }
        }
        func stopObserving() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let resignation { NotificationCenter.default.removeObserver(resignation) }
            monitor = nil; resignation = nil
        }
        deinit { stopObserving() }
    }
}
