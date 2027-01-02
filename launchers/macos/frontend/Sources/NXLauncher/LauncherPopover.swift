// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI

private struct PopoverRoomKey: EnvironmentKey { static let defaultValue: CGFloat = .infinity }
package extension EnvironmentValues {
    /// 弹出面板在主窗口里最多能有多高：内容可能很长的面板照它限高，里面滚动
    var launcherPopoverRoom: CGFloat { get { self[PopoverRoomKey.self] } set { self[PopoverRoomKey.self] = newValue } }
}

package extension View {
    /// 启动器所有弹出面板都用它，不用系统的 `.popover`：系统的每次刷新会先套回刚打开时的高度再撑开，内容会上下跳一下，或上下被裁。
    /// `stayOpen` 为 true 时点外面不收
    func launcherPopover<Content: View>(isPresented: Binding<Bool>, stayOpen: @escaping () -> Bool = { false }, @ViewBuilder content: @escaping () -> Content) -> some View {
        modifier(LauncherPopover(isPresented: isPresented, stayOpen: stayOpen, panel: content))
    }
}

/// 弹出面板是另一个窗口，手柄导航和封面柔光传不过去，这里统一带上
private struct LauncherPopover<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let stayOpen: () -> Bool
    let panel: () -> Panel
    @Environment(\.padControls) private var padControls
    func body(content: Content) -> some View {
        content.background(AppKitPopover(isPresented: $isPresented, stayOpen: stayOpen) {
            panel().environment(\.padControls, padControls).environment(\.launcherGlowArt, LauncherGlow.current)
        })
    }
}

/// 用 AppKit NSPopover 呈现 SwiftUI 内容：开关由 isPresented 决定，内容大小跟着 SwiftUI 的理想大小走（preferredContentSize），
///   不会被 SwiftUI 在背后重新呈现、套回旧高度。点外面关（transient），关了把 isPresented 设回 false
///   开在按钮下方；主窗口里放不下就开在上方，两边都放不下按 `launcherPopoverRoom` 限高，不伸到主窗口外面
private struct AppKitPopover<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    var stayOpen: () -> Bool = { false }   // true 时点外面不收（只有 isPresented 改成 false 才收）
    let content: () -> Content

    final class Coordinator: NSObject, NSPopoverDelegate {
        var parent: AppKitPopover
        var popover: NSPopover?
        var host: NSHostingController<Root>?
        var room: CGFloat = .infinity
        var requested = false   // 这次关是 isPresented 改成 false 要的（不是点外面）
        init(_ parent: AppKitPopover) { self.parent = parent }
        func popoverShouldClose(_ popover: NSPopover) -> Bool { requested || !parent.stayOpen() }
        func popoverDidClose(_ notification: Notification) {
            requested = false
            popover = nil; host = nil
            if parent.isPresented { parent.isPresented = false }
        }
    }
    struct Root: View {
        let content: Content, room: CGFloat
        var body: some View { content.environment(\.launcherPopoverRoom, room) }
    }
    /// 箭头加上离窗口边缘的空隙
    private static var margin: CGFloat { 24 }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if isPresented {
            if let host = c.host { host.rootView = Root(content: content(), room: c.room); return }
            guard let window = view.window else { return }
            let anchor = view.convert(view.bounds, to: nil)
            let below = anchor.minY - Self.margin, above = window.frame.height - anchor.maxY - Self.margin
            c.room = max(below, above)
            let host = NSHostingController(rootView: Root(content: content(), room: c.room))
            host.sizingOptions = .preferredContentSize
            let popover = NSPopover()
            popover.contentViewController = host
            popover.behavior = .transient
            popover.appearance = NSAppearance(named: .darkAqua)
            popover.delegate = c
            c.host = host; c.popover = popover
            DispatchQueue.main.async { [weak view] in
                guard let view, view.window != nil, c.popover === popover else { return }
                LauncherWindowPresenter.current.showPopover(popover, view.bounds, view, host.view.fittingSize.height > below && above > below ? .maxY : .minY)
            }
        } else if let popover = c.popover {
            c.requested = true
            LauncherWindowPresenter.current.closePopover(popover)
        }
    }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { if let popover = coordinator.popover { LauncherWindowPresenter.current.dismissPopover(popover) } }
}
