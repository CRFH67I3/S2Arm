import SwiftUI
import CoreText
import NXCore

/// The interface face, Manrope, from the binary (EmbeddedFonts.swift); the system's when it cannot be read.
/// Paths and the build log use the system's monospaced face.
package enum Typography {
    private static let manrope = descriptor(EmbeddedFonts.manrope)

    private static func descriptor(_ base64: String) -> CTFontDescriptor? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        return CTFontManagerCreateFontDescriptorFromData(data as CFData)
    }

    /// The variable font's weight axis ('wght') at the weight SwiftUI names.
    private static func axis(_ weight: Font.Weight) -> CGFloat {
        switch weight {
        case .ultraLight: return 200
        case .thin, .light: return 300
        case .medium: return 500
        case .semibold: return 600
        case .bold: return 700
        case .heavy, .black: return 800
        default: return 400
        }
    }

    private static func ctFont(_ face: CTFontDescriptor?, size: CGFloat, weight: Font.Weight) -> CTFont? {
        LauncherWork.count(.font)   // before the guard, so the count is the same where Manrope cannot be read
        guard let face else { return nil }
        let variation = CTFontDescriptorCreateCopyWithAttributes(face, [kCTFontVariationAttribute: [0x7767_6874: axis(weight)]] as CFDictionary)
        return CTFontCreateWithFontDescriptor(variation, size, nil)
    }

    /// Manrope as a CTFont, to measure how wide a label is set (nil when the face cannot be read).
    package static func manropeFont(size: CGFloat, weight: Font.Weight) -> CTFont? { manropeFace(size: size, weight: weight).ctFont }

    package static func text(_ size: CGFloat, _ weight: Font.Weight) -> Font { manropeFace(size: size, weight: weight).font }

    /// Every label asks for its font each time a page is drawn, and a page has hundreds of labels. Each size and
    /// weight is made once: one CTFont and one Font, so Core Text and SwiftUI see the same font again and reuse
    /// what they measured.
    private struct Face { let ctFont: CTFont?; let font: Font }
    private struct FaceKey: Hashable { let size: CGFloat; let weight: Font.Weight }
    private static let facesLock = NSLock()
    private static var faces: [FaceKey: Face] = [:]

    private static func manropeFace(size: CGFloat, weight: Font.Weight) -> Face {
        let key = FaceKey(size: size, weight: weight)
        facesLock.lock()
        defer { facesLock.unlock() }
        if let face = faces[key] { return face }
        let ct = ctFont(manrope, size: size, weight: weight)
        let face = Face(ctFont: ct, font: ct.map { Font($0) } ?? .system(size: size, weight: weight))
        faces[key] = face
        return face
    }
}

extension Font {
    /// Manrope, the interface's face.
    package static func manrope(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { Typography.text(size, weight) }
    /// The system's monospaced face: paths and the build log.
    package static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

/// 测试里截图时不等入场动画：带入场动画的图标直接从最终样子开始，图上不会少图标或停在一半
package enum LauncherMotion {
    nonisolated(unsafe) package static var still = NSClassFromString("XCTestCase") != nil
}

/// 有一局游戏在跑（S2ArmLauncherModel 开局、退出时改）：显卡让给游戏，启动器自己一直在动的东西都停
@MainActor package final class LauncherActivity: ObservableObject {
    package static let shared = LauncherActivity()
    @Published package var gameRunning = false
}

/// 进度条：细的一条奶油色，全站同一个高度。正在走的时候，已填的那段有一道亮光从左往右扫；没有百分比的那一步，一段柔光匀速往右走（只往一个方向，不来回弹）
package struct LauncherProgressBar: View {
    package var value: Double?
    package var tint: Color
    /// 真的在走才有亮光：在等解锁、等重新连接，或已经做完时给 false
    package var moving: Bool

    package init(value: Double?, tint: Color = LauncherTheme.Colors.progress, moving: Bool = true) { self.value = value; self.tint = tint; self.moving = moving }

    package var body: some View {
        let height = LauncherTheme.Metrics.progressHeight
        ZStack(alignment: .leading) {
            Capsule(style: .circular).fill(LauncherTheme.Colors.active)
            GeometryReader { g in
                if let value {
                    LauncherProgressFill(width: value <= 0 ? 0 : max(height, g.size.width * min(value, 1)), tint: tint, moving: moving)
                } else {
                    LauncherLoop(image: LauncherLoop.band(tint), motion: .slide(band: 0.35, rests: true), period: 1.8, decorative: false)
                }
            }
        }
        .frame(height: height)
        .clipShape(Capsule(style: .circular))
        .accessibilityElement()
        .accessibilityValue(value.map { "\(Int($0 * 100))%" } ?? "")
    }
}

/// 进度条已填的那段。和正在进行的文字同一种做法：底下暗一点、不动，一道亮光由系统的动画进程移动，主线程一格都不参与
private struct LauncherProgressFill: View {
    let width: CGFloat, tint: Color, moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let flows = moving && !reduceMotion && !LauncherMotion.still
        ZStack(alignment: .leading) {
            Capsule(style: .circular).fill(tint).opacity(flows ? 0.6 : 1).frame(width: width).animation(.easeOut(duration: 0.3), value: width)
            if flows, width > 0 {   // 宽度直接到位、不跟着上面那句渐变：不然每一格都要重排、重设一次动画
                LauncherLoop(image: LauncherLoop.band(tint), motion: .slide(band: 0.6, least: 24), period: 1.8, decorative: false)
                    .frame(width: width).clipShape(Capsule(style: .circular)).transaction { $0.animation = nil }
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}
