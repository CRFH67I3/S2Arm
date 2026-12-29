// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXLauncher

/// Compact controls keep the artwork visible; labels remain available to VoiceOver and on hover.
struct ConsoleIconButtonStyle: ButtonStyle {
    var size: CGFloat = 40
    var backgroundless = false   // 顶栏等只要图标的圆钮：不画底与描边，按下变淡（main）
    var accent: Color? = nil     // 强调色（收藏等）：图标、底色与描边按它着色（外部贡献 #1537）
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let hot = enabled && hovered
        let tint = accent ?? .white
        let activeTint = accent != nil
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: size > 44 ? 18 : 16, weight: .medium))
            .frame(width: size, height: size)
            .foregroundStyle((activeTint ? tint : .white).opacity(enabled ? 0.95 : 0.35))
            .opacity(backgroundless && configuration.isPressed ? 0.6 : 1)
            .background {
                if !backgroundless {
                    Color.clear.launcherGlass(tint.opacity(configuration.isPressed ? (activeTint ? 0.24 : 0.12) : (hot ? (activeTint ? 0.16 : 0.06) : (activeTint ? 0.11 : 0))), in: Circle(), overArt: true)
                }
            }
            .overlay {
                if !backgroundless { Circle().strokeBorder(tint.opacity(hot ? (activeTint ? 0.44 : 0.20) : (activeTint ? 0.30 : 0.12))) }
            }
            .launcherHoverEdge(Circle(), on: hot && !backgroundless, tint: accent)
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.14), value: hovered)
            .onHover { hovered = $0 }
    }
}

/// 首页主操作（开始游戏 / 出包 / 装到 iPhone / 查看当前任务）：奶油底胶囊，图标 + 文字（11-16 维护者：只有图标时只有 ▶ 看得懂）。
///   高度与次要操作（ConsolePillButtonStyle）、圆钮（ConsoleIconButtonStyle）同为 `heroControlHeight`，一行只差颜色不差形状
struct ConsolePlayButtonStyle: ButtonStyle {
    /// 按钮上写着正在进行的百分比：不能按，但底色不调暗，柔光在底上慢慢流动，字不动
    var working = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let hot = enabled && hovered
        let ghost = !enabled && !working
        let spec = LauncherTheme.buttonSpec(.hero, primary: true)
        configuration.label
            .labelStyle(LauncherLabelStyle(iconSize: spec.iconSize, spacing: spec.iconSpacing))
            .font(spec.font)
            .lineLimit(1)
            .padding(.horizontal, spec.horizontalPadding)
            .frame(minWidth: spec.minWidth, minHeight: spec.height, maxHeight: spec.height)
            .foregroundStyle(ghost ? LauncherPalette.cream.opacity(0.48) : LauncherTheme.Colors.onAccent)
            .background {
                if ghost {
                    Capsule(style: .circular).fill(LauncherPalette.cream.opacity(0.10))
                        .overlay(Capsule(style: .circular).strokeBorder(LauncherPalette.cream.opacity(0.22), lineWidth: 1))
                } else {
                    Color.clear.launcherCreamGlass(in: Capsule(style: .circular), hovered: hot, pressed: configuration.isPressed)
                        .overlay { if working { ConsoleWorkingLight() } }
                }
            }
            .launcherArtShadow()
            .launcherHoverEdge(Capsule(style: .circular), on: hot, outset: LauncherTheme.Focus.creamOutset)
            .scaleEffect(enabled && configuration.isPressed ? 0.985 : (hot ? 1.03 : 1))
            .contentShape(Capsule(style: .circular))
            .animation(.easeOut(duration: 0.14), value: hovered)
            .onHover { hovered = $0 }
    }
}

/// 主按钮底上的流光：一宽一窄两道白光，快慢不同，叠在一起不会一下一下很机械
private struct ConsoleWorkingLight: View {
    var body: some View {
        ZStack {
            LauncherLoop(image: LauncherLoop.band(.white.opacity(0.7), soft: true), motion: .slide(band: 1.5), period: 3.7, decorative: false)
            LauncherLoop(image: LauncherLoop.band(.white.opacity(0.95), soft: true), motion: .slide(band: 0.9), period: 2.3, decorative: false)
        }
        .clipShape(Capsule(style: .circular)).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// 首页次要操作（导出… / 无需更新 / 出包）：与主按钮同高同胶囊，深色磨砂底 + 细边（同圆钮），只是不用奶油底
struct ConsolePillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let hot = enabled && hovered
        let spec = LauncherTheme.buttonSpec(.hero, primary: false)
        configuration.label
            .labelStyle(LauncherLabelStyle(iconSize: spec.iconSize, spacing: spec.iconSpacing))
            .font(spec.font)
            .lineLimit(1)
            .padding(.horizontal, spec.horizontalPadding)
            .frame(minHeight: spec.height, maxHeight: spec.height)
            .foregroundStyle(enabled ? LauncherTheme.Colors.text : LauncherTheme.Colors.disabled)
            .launcherGlass(configuration.isPressed ? LauncherTheme.Colors.active : (hot ? LauncherTheme.Colors.control : .clear), in: Capsule(style: .circular), overArt: true)
            .overlay(Capsule(style: .circular).strokeBorder(LauncherTheme.Colors.border))
            .launcherHoverEdge(Capsule(style: .circular), on: hot)
            .contentShape(Capsule(style: .circular))
            .animation(.easeOut(duration: 0.14), value: hovered)
            .onHover { hovered = $0 }
    }
}

/// 图标 + 文字，图标比文字略大、垂直居中
struct ConsoleLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.font(.system(size: LauncherTheme.IconSize.row, weight: .semibold))
            configuration.title
        }
    }
}

// 圆钮 / 胶囊：焦点框跟着画成圆 / 胶囊
extension ConsoleIconButtonStyle: PadRingShaped { var padRingRadius: CGFloat { .infinity }; var padRingTint: Color? { accent } }
extension ConsolePillButtonStyle: PadRingShaped { var padRingRadius: CGFloat { .infinity } }
extension ConsolePlayButtonStyle: PadRingShaped {   // 白底胶囊：贴边的奶油框看不见，改外扩
    var padRingRadius: CGFloat { .infinity }
    var padRingOutset: CGFloat { LauncherTheme.Focus.creamOutset }
}
