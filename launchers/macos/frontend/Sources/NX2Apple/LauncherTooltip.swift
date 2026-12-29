// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import NXLauncher
import SwiftUI

typealias LauncherTooltipPlacement = NXLauncher.LauncherTooltipPlacement
typealias LauncherTipContent = NXLauncher.LauncherTipContent
typealias LauncherTipView = NXLauncher.LauncherTipView
typealias LauncherTooltipAnchor = NXLauncher.LauncherTooltipAnchor
typealias LauncherTooltipPresenter = NXLauncher.LauncherTooltipPresenter
typealias LauncherTooltipLayout = NXLauncher.LauncherTooltipLayout
typealias LauncherTooltipBubble = NXLauncher.LauncherTooltipBubble

/// 标题旁的 ⓘ（和标题的间距一律 Space.info，图标和小标题的字一样高）：补充说明平时收起来，鼠标指到自动显示；手柄停上去不自动展开，按确认打开，再按一次确认或移开焦点关闭
struct LauncherInfoTip: View {
    let text: String
    let id: String
    /// 第一行是标题（推荐理由）；平常整段都是说明句
    var titled = false
    var content: LauncherTipContent?
    var placement: LauncherTooltipPlacement = .automatic
    @Environment(\.padControls) private var padControls
    @State private var hovered = false
    @State private var focused = false
    @State private var clicked = false

    var body: some View {
        Button { clicked.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold))
                .foregroundStyle(hovered || focused ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .controllerButtonStyle(.launcherInfoGlyph)   // 点按范围比图标大，框收紧一点，不贴着旁边的字
        .onHover { hovered = $0; if !$0 { clicked = false } }
        .onChange(of: focused) { if !$0 { clicked = false } }
        .launcherTooltip(text, placement: placement, shown: clicked, note: !titled, content: content)
        .background { if let navigation = padControls as? LauncherPadNavigation { TooltipFocusWatch(navigation: navigation, id: id, focused: $focused) } }
        .accessibilityLabel(text).controllerID(id)
    }
}

struct TooltipFocusWatch: View {
    @ObservedObject var navigation: LauncherPadNavigation
    let id: String
    @Binding var focused: Bool
    var body: some View {
        let on = navigation.visible && navigation.focusedID == id
        Color.clear.onAppear { focused = on }.onChange(of: on) { focused = $0 }
    }
}

/// 按钮的说明：鼠标停上去或手柄焦点停在 `id` 上慢半秒（0.5s）后显示，滑过不闪出
struct LauncherFocusTooltip: ViewModifier {
    let text: String
    let id: String
    @Environment(\.padControls) private var padControls
    @State private var focused = false
    func body(content: Content) -> some View {
        content.launcherTooltip(text, placement: .above, shown: focused && !text.isEmpty, delay: 0.5)
            .background { if let navigation = padControls as? LauncherPadNavigation { TooltipFocusWatch(navigation: navigation, id: id, focused: $focused) } }
    }
}
