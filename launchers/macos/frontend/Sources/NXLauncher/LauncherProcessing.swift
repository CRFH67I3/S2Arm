// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI

extension View {
    /// 正在进行的文字（正在升级 37%、第 1 款 / 共 2 款）：平常的文字颜色，一道亮光从左往右慢慢扫过；不用金色、黄色这类颜色表示「在跑」。
    /// 只用在真的在走的那一句：排队、做完、出错都不用。自己写颜色的地方先去掉 `.foregroundStyle`，不然盖不住
    package func launcherProcessing(_ active: Bool = true) -> some View { modifier(LauncherProcessing(active: active)) }
    /// 同一句字有时在走、有时不在：在走时流光，不在走时照 `idle` 上色
    @ViewBuilder package func launcherProcessing(_ active: Bool, idle: Color) -> some View {
        if active { launcherProcessing() } else { foregroundStyle(idle) }
    }
}

/// 底下一份字是暗的、不动；上面同一份字当遮罩，透出一道走动的亮光。光由系统的动画进程移动（`LauncherLoop`），
/// 字只在内容变了才重画：不能用 `TimelineView` 搬渐层，那样每一格都在主线程重算，和点按、滚动抢时间
private struct LauncherProcessing: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 和字一样宽，中间亮、两头没有
    @MainActor private static let light: CGImage? = ImageRenderer(content:
        LinearGradient(stops: [.init(color: LauncherTheme.Colors.text.opacity(0), location: 0.08), .init(color: LauncherTheme.Colors.text, location: 0.5),
                               .init(color: LauncherTheme.Colors.text.opacity(0), location: 0.92)], startPoint: .leading, endPoint: .trailing).frame(width: 512, height: 4)).cgImage

    @ViewBuilder func body(content: Content) -> some View {
        if active, !reduceMotion, !LauncherMotion.still {
            content.foregroundStyle(LauncherTheme.Colors.text).opacity(0.75)
                .overlay {
                    LauncherLoop(image: Self.light, motion: .slide(band: 1), period: 1.8, decorative: false)
                        .mask { content }
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
        } else {
            content.foregroundStyle(LauncherTheme.Colors.text)
        }
    }
}
