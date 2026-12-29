// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXLauncher
import S2ArmAppleAdapter

/// The banner is the default artwork; a cover the player customized takes precedence (the player's choice wins).
struct HomeBackdrop: View {
    let game: GameSummary?
    @ObservedObject var covers: CoverCache
    var fetching: Bool = false   // 后台正在抓图（S2ArmLauncherModel.fetchingArtwork）
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 横图还在抓：原背景（占位渐变或这款自己的封面）不变，上面有几团柔光慢慢流动
    private var awaitingBanner: Bool { fetching && game != nil && game?.banner == nil && game?.customCover != true }

    var body: some View {
        let art = Self.art(game, covers)
        ZStack {
            LauncherPalette.background
            ArtworkFade(image: art, animated: !reduceMotion)
            shade   // 一直在：换游戏时只有画面在变，四周的暗角不跟着淡出又淡入
            // 没有图：和其他页同一套深蓝柔光；本来就暗，盖住暗角。一直在、只调不透明度：拿掉再放回的话，回到有图的那款时会一下子消失
            LauncherWindowMaterial().environment(\.launcherGlowArt, nil).opacity(art == nil ? 1 : 0)
            // 放在暗角上面：压在下面就看不见了。抓横图时盖着这款自己的封面也照样放
            DriftingGlow(paused: art != nil && !awaitingBanner, loading: awaitingBanner).opacity(awaitingBanner ? 1 : art == nil ? DriftingGlow.quietOpacity : 0)
        }
        .clipped()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: art == nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: awaitingBanner)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var shade: some View {
        ZStack {
            LinearGradient(stops: [
                .init(color: .black.opacity(0.65), location: 0),
                .init(color: .black.opacity(0.28), location: 0.38),
                .init(color: .clear, location: 0.75)
            ], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [
                .init(color: .black.opacity(0.62), location: 0),
                .init(color: .black.opacity(0.32), location: 0.18),
                .init(color: .black.opacity(0.08), location: 0.42),
                .init(color: .black.opacity(0.22), location: 0.62),
                .init(color: .black.opacity(0.50), location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
        .overlay(alignment: .topTrailing) {
            // 柔和暗角衬出无底色的标题栏图标，浅色海报也能看清。
            RadialGradient(colors: [.black.opacity(0.38), .clear], center: .topTrailing,
                           startRadius: 0, endRadius: 360)
                .frame(width: 360, height: 360)
        }
    }

    /// 这款用哪张图当背景；整页和弹窗的柔光（launcherGlowArt）也取这一张
    static func art(_ game: GameSummary?, _ covers: CoverCache) -> NSImage? {
        // Try decoding each source independently: an unavailable banner must not hide a valid cover.
        // 玩家自己换过封面：大图也用玩家的封面（主线游戏库同一规则，玩家的选择优先于自带横幅）
        if let custom = game?.customCover == true ? covers.image(game?.cover) : nil { return custom }
        if let banner = covers.image(game?.banner) { return trimBannerLetterbox(banner) }
        return covers.image(game?.cover)
    }

    private static let trimmedCache: NSCache<NSImage, NSImage> = {
        let c = NSCache<NSImage, NSImage>()
        c.countLimit = 32
        return c
    }()

    /// 部分游戏自带横幅底部带有纯灰/纯黑留边（如 1920x1080 底部 80px 灰条），裁掉纯色边缘条以保证壁纸真正铺满窗口。
    static func trimBannerLetterbox(_ image: NSImage) -> NSImage {
        if let cached = trimmedCache.object(forKey: image) { return cached }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let w = cg.width, h = cg.height
        guard w >= 64, h >= 64 else { return image }
        let rep = NSBitmapImageRep(cgImage: cg)
        let maxTrim = Int(Double(h) * 0.18)
        let xs = [w / 8, w / 4, w / 2, (w * 3) / 4, (w * 7) / 8]
        func isMonochromeRow(_ y: Int) -> Bool {
            var r0: CGFloat = 0, g0: CGFloat = 0, b0: CGFloat = 0
            for (idx, x) in xs.enumerated() {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
                if abs(r - g) > 0.03 || abs(g - b) > 0.03 { return false }
                if idx == 0 { r0 = r; g0 = g; b0 = b }
                else if abs(r - r0) > 0.03 || abs(g - g0) > 0.03 || abs(b - b0) > 0.03 { return false }
            }
            return true
        }
        var trimBottom = 0
        for y in stride(from: h - 1, through: max(0, h - maxTrim), by: -1) {
            if isMonochromeRow(y) { trimBottom += 1 } else { break }
        }
        let result: NSImage
        if trimBottom > 4, trimBottom < maxTrim, let cropped = cg.cropping(to: CGRect(x: 0, y: 0, width: w, height: h - trimBottom)) {
            result = NSImage(cgImage: cropped, size: NSSize(width: w, height: h - trimBottom))
        } else {
            result = image
        }
        trimmedCache.setObject(result, forKey: image)
        return result
    }
}

/// 铺满的背景图，换图时直接从上一张化到下一张。交给系统合成器放（CATransition）：主线程忙着排新的一款时也不掉格，两张叠着时亮度不会往下掉
private struct ArtworkFade: NSViewRepresentable {
    let image: NSImage?
    let animated: Bool

    func makeNSView(context: Context) -> ArtView { ArtView() }
    func updateNSView(_ view: ArtView, context: Context) { view.show(image, animated: animated) }

    final class ArtView: NSView {
        private var shown: NSImage?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
            layer?.contentsGravity = .resizeAspectFill
            layer?.masksToBounds = true
            layer?.minificationFilter = .trilinear
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// 没有图时留着上一张：上面盖着的柔光淡入时，底下不会突然变黑
        func show(_ image: NSImage?, animated: Bool) {
            guard let image, image !== shown, let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            if animated, shown != nil {
                let fade = CATransition()
                fade.fillMode = .backwards   // 开始前那一格也停在旧图，不先闪一下新图
                fade.type = .fade; fade.duration = 0.32; fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer?.add(fade, forKey: "artwork")
            }
            shown = image
            layer?.contents = picture
        }
    }
}
