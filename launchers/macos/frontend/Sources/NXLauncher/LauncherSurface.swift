// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import AppKit

// 全站的底和面都在这里：柔光背景、无框列表行、选项块、提醒条、底线分页。
// 界面代码不自己画卡片框（LauncherStyleTests 会查）。

// ---- 柔光背景 ----

private struct LauncherGlowArtKey: EnvironmentKey { static var defaultValue: NSImage? { LauncherGlow.current } }
extension EnvironmentValues {
    /// 当前这款游戏的画面，窗口最外层给一次；整页和弹窗的底都从它取柔光，没有就用默认的深蓝
    package var launcherGlowArt: NSImage? {
        get { self[LauncherGlowArtKey.self] }
        set { self[LauncherGlowArtKey.self] = newValue }
    }
}

/// 整页和弹窗共用的底：游戏画面化开成一片柔光，压到够暗，上面不用再垫卡片也看得清字
package struct LauncherWindowMaterial: View {
    private let raised: Bool
    @Environment(\.launcherGlowArt) private var art
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// `raised`：弹窗比它下面那页亮一点点，看得出浮在上面
    package init(raised: Bool = false) { self.raised = raised }
    /// 已经盖满的那一张，垫在下面；nil 是没有画面时的深蓝柔光。换画面时新的淡入、盖满了才换掉它，中间不会露出黑底
    @State private var settled: NSImage?
    @State private var ready = false
    private static let fade = 0.32

    package var body: some View {
        let glow = art.flatMap(LauncherGlow.image)
        ZStack {
            LauncherPalette.background
            light(ready ? settled : glow)
            if ready, settled !== glow { light(glow).id(glow.map(ObjectIdentifier.init)).transition(.opacity) }
            LinearGradient(colors: [LauncherPalette.background.opacity(0.15), LauncherPalette.background.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            if raised { Color.white.opacity(0.025) }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: Self.fade), value: glow.map(ObjectIdentifier.init))
        .task(id: glow.map(ObjectIdentifier.init)) {
            if ready {
                try? await Task.sleep(for: .seconds(Self.fade + 0.1))
                guard !Task.isCancelled else { return }
            }
            settled = glow; ready = true
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func light(_ glow: NSImage?) -> some View {
        if let glow {
            Color.clear.overlay { Image(nsImage: glow).resizable().interpolation(.high).aspectRatio(contentMode: .fill) }.clipped()
        } else {
            GeometryReader { g in
                let r = max(g.size.width, g.size.height)
                RadialGradient(colors: [Color(red: 0.13, green: 0.21, blue: 0.38), .clear], center: .init(x: 0.85, y: 0), startRadius: 0, endRadius: r * 0.9)
                RadialGradient(colors: [Color(red: 0.08, green: 0.13, blue: 0.26), .clear], center: .init(x: 0, y: 1), startRadius: 0, endRadius: r * 0.8)
            }
            .background(LauncherPalette.background)
        }
    }
}

/// 弹窗的底：和浮层、悬停提示同一种毛玻璃。弹窗是单独一个窗口，化开的是它后面的窗口；系统开了「降低透明度」时换回不透明的柔光底
package struct LauncherSheetGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    package init() {}
    package var body: some View {
        if opaque { LauncherWindowMaterial(raised: true) } else {
            BehindWindowGlass().overlay(LauncherPalette.floating.opacity(LauncherGlassTint.sheet)).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// 毛玻璃上面压的那层深色：亮色封面上小字也看得清
package enum LauncherGlassTint {
    package static let floating = 0.3, sheet = 0.45, covered = 0.35
}

private struct BehindWindowGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let glass = NSVisualEffectView()
        glass.material = .hudWindow; glass.blendingMode = .behindWindow; glass.state = .active; glass.appearance = NSAppearance(named: .darkAqua)
        return glass
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

package extension View {
    /// 浮在页面或弹窗上的一层（通知、下拉、忙碌提示、四键布局）：毛玻璃化开后面的画面，再压一层深色，亮色封面上也看得清字。
    /// 后面没有自己窗口内容的（单独一个透明窗口）要另外垫不透明的底
    func launcherFloatingSurface(radius: CGFloat = LauncherTheme.Metrics.cardRadius) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background { shape.fill(.ultraThinMaterial).overlay(shape.fill(LauncherPalette.floating.opacity(LauncherGlassTint.floating))) }
    }
}

package extension View {
    /// 按钮、下拉这类能点的控件的底：一层淡淡的 `tint`（平时 / 指到 / 按下），透得出底下的柔光。
    /// `overArt`：直接压在游戏画面上的控件，另外用毛玻璃化开后面的画面。只给这种用：系统材质自带中性灰，铺在柔光底上会变成灰底
    func launcherGlass<S: Shape>(_ tint: Color = LauncherTheme.Colors.control, in shape: S, overArt: Bool = false) -> some View {
        background {
            if overArt { shape.fill(.thinMaterial) }
            shape.fill(tint)
        }
    }
    /// 封面上的小角标：毛玻璃底压一层深色，再加一圈同色的边。只有毛玻璃的话，黄色封面上的黄字看不清
    func launcherCoverBadge<S: InsettableShape>(_ color: Color, in shape: S) -> some View {
        launcherGlass(LauncherPalette.background.opacity(0.62), in: shape, overArt: true).overlay(shape.strokeBorder(color))
    }
    /// 奶油色主按钮的底：奶油色的毛玻璃，鼠标指到（或手柄选中）时一团很淡的柔光飘过一次
    func launcherCreamGlass<S: Shape>(in shape: S, hovered: Bool, pressed: Bool) -> some View {
        background { LauncherCreamGlass(shape: shape, hovered: hovered, pressed: pressed) }
    }
}

private struct LauncherCreamGlass<S: Shape>: View {
    let shape: S
    let hovered: Bool
    let pressed: Bool
    @Environment(\.padControls) private var registry
    var body: some View {
        shape.fill(.thinMaterial)
            .overlay(shape.fill(LauncherPalette.cream.opacity(pressed ? 0.72 : 0.86)))
            .overlay {
                Group {
                    if let presentation = registry?.presentation { LauncherPadSheen(hovered: hovered, presentation: presentation) }
                    else { LauncherSheen(on: hovered) }
                }
                .clipShape(shape).allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

private struct LauncherPadSheen: View {
    let hovered: Bool
    @ObservedObject var presentation: PadPresentation
    @Environment(\.padToken) private var token
    var body: some View { LauncherSheen(on: hovered || (token != nil && presentation.focusedToken == token)) }
}

package extension View {
    /// 鼠标指到时的边：一段亮、其余渐渐透明的渐层，淡入淡出，沿着边慢慢绕。`outset`：奶油底按钮画在外面一圈（贴边看不见）
    func launcherHoverEdge<S: InsettableShape>(_ shape: S, on: Bool, outset: CGFloat = 0, tint: Color? = nil) -> some View {
        overlay {
            ZStack { if on { LauncherHoverEdge(shape: shape.inset(by: -outset), tint: tint).transition(.opacity) } }
                .animation(.easeOut(duration: on ? 0.28 : 0.45), value: on)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct LauncherHoverEdge<S: InsettableShape>: View {
    let shape: S
    let tint: Color?
    @State private var start = CACurrentMediaTime()   // 从左上角亮起
    var body: some View {
        LauncherEdgeLight(image: LauncherEdgeLight.image(.hover, tint), start: start, pointed: true).mask { shape.strokeBorder(lineWidth: LauncherTheme.Focus.hoverWidth) }
    }
}

/// 绕着边走的亮光：一张事先画好的圆锥渐层，外面用边框的形状当遮罩，交给系统动画转，界面不用每一格都更新。
/// 直接拿 `AngularGradient` 描边的话，每转一格整圈都由处理器重算，光这一项就占掉动画四分之一的时间
private struct LauncherEdgeLight: View {
    let image: CGImage?
    let start: Double   // 从哪个时刻开始绕
    var pointed = false
    enum Kind {
        case hover, focus, glow
        var color: Color { self == .hover ? LauncherTheme.Colors.focus : LauncherPalette.cream }
        var stops: [(opacity: Double, at: CGFloat)] {
            switch self {
            case .hover: [(1, 0), (0.42, 0.22), (0.04, 0.42), (0.04, 0.62), (0.42, 0.82), (1, 1)]
            case .focus: [(0.92, 0), (0.64, 0.2), (0.42, 0.4), (0.42, 0.62), (0.64, 0.82), (0.92, 1)]
            case .glow: [(1, 0), (0.75, 0.03), (0.25, 0.07), (0, 0.11), (0, 0.89), (0.25, 0.93), (0.75, 0.97), (1, 1)]   // 光晕只有亮点两侧一小段，往两边收到没有
            }
        }
    }
    private struct Key: Hashable { let kind: Kind, tint: Color? }
    @MainActor private static var made: [Key: CGImage] = [:]
    /// `tint`：带颜色的按钮用自己的颜色，提亮一点，在同色的边框上才看得出在走；每种颜色只画一次
    @MainActor static func image(_ kind: Kind, _ tint: Color?) -> CGImage? {
        let key = Key(kind: kind, tint: tint)
        if let done = made[key] { return done }
        let color = tint.map { Color(nsColor: NSColor($0).blended(withFraction: 0.42, of: .white) ?? NSColor($0)) } ?? kind.color
        let image = make(color, kind.stops)
        made[key] = image
        return image
    }
    var body: some View { LauncherLoop(image: image, motion: .spin(from: -150), period: 5, start: start, pointed: pointed) }
    @MainActor private static func make(_ color: Color, _ stops: [(opacity: Double, at: CGFloat)]) -> CGImage? {
        ImageRenderer(content: AngularGradient(stops: stops.map { .init(color: color.opacity($0.opacity), location: $0.at) }, center: .center).frame(width: 512, height: 512)).cgImage
    }
}

/// 手柄 / 键盘焦点停在这里：奶油色的一圈，最暗的地方也看得见；一段亮光沿着边慢慢绕，亮的那段往外微微发光，
/// 正中最宽、往两边收窄到没有。
/// 光晕只画在外面，不占版面、不照进控件里。鼠标指到的 `launcherHoverEdge` 没有光晕，两种分得开
package struct LauncherFocusRing: View {
    private let radius: CGFloat
    private let lineWidth: CGFloat
    private let tint: Color?
    package init(radius: CGFloat, lineWidth: CGFloat = LauncherTheme.Focus.lineWidth, tint: Color? = nil) { self.radius = radius; self.lineWidth = lineWidth; self.tint = tint }
    /// 光晕往外最多到这里，放它的视图要留出这么宽
    package static let reach: CGFloat = 8
    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        ZStack {   // 按时钟算角度（start 0）：焦点换到别的控件时亮光接着绕，不重来
            LauncherEdgeLight(image: LauncherEdgeLight.image(.glow, tint), start: 0).padding(-Self.reach).mask {
                ZStack {   // 贴着边的一道细光，一圈比一圈淡；只画在外面，不照进控件里
                    ForEach(Array([0.20, 0.14, 0.08, 0.04, 0.015].enumerated()), id: \.offset) { k, strength in
                        shape.inset(by: -CGFloat(k + 1)).strokeBorder(.black.opacity(strength), lineWidth: 1)
                    }
                }
            }
            LauncherEdgeLight(image: LauncherEdgeLight.image(.focus, tint), start: 0).mask { shape.strokeBorder(lineWidth: lineWidth) }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// 一张图循环地转或横着扫过。动作由系统的动画进程做，界面的主线程一格都不参与。
/// 装饰的光（缺省）：窗口不在前面、有游戏在跑时停住；`pointed`（鼠标正指着的那一个）窗口不在前面也照走，不然边亮了却不动，像卡住。`decorative: false`（「正在做」）：停住会像卡死，所以不停，有游戏在跑时降到一秒 4 格
package struct LauncherLoop: View {
    package enum Motion: Equatable { case spin(from: Double), sweep, slide(band: CGFloat, least: CGFloat = 0, rests: Bool = false) }
    // spin：从几度开始顺时针转；sweep：一道斜光从左边外面扫到右边外面；
    // slide：一段光贴着左边外面进来、从右边外面出去，宽是整条的 `band` 倍、不窄于 `least`；`rests`：开着「减弱动态效果」时停在正中，不然不画
    private let image: CGImage?, motion: Motion, period: Double, start: Double?, decorative: Bool, pointed: Bool
    @ObservedObject private var activity = LauncherActivity.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var windowState
    package init(image: CGImage?, motion: Motion, period: Double, start: Double? = 0, decorative: Bool = true, pointed: Bool = false) {
        self.image = image; self.motion = motion; self.period = period; self.start = start; self.decorative = decorative; self.pointed = pointed
    }
    package var body: some View {
        if let image {
            if reduceMotion || LauncherMotion.still || start == nil {
                if case .spin(let from) = motion {   // 正方形铺满再放大：转到哪个角度都盖得住四个角
                    Color.clear.overlay { Image(decorative: image, scale: 1).resizable().aspectRatio(1, contentMode: .fill).scaleEffect(1.5).rotationEffect(.degrees(from)) }
                } else if case .slide(let band, let least, true) = motion {
                    GeometryReader { g in Image(decorative: image, scale: 1).resizable().frame(width: max(least, g.size.width * band)).frame(maxWidth: .infinity) }
                }
            } else {
                LoopLayer(image: image, motion: motion, period: period, start: start ?? 0,
                          paused: decorative && (activity.gameRunning || windowState == .inactive && !pointed), coarse: !decorative && activity.gameRunning)
            }
        }
    }

    /// `slide` 用的一段光：中间是 `color`，两头化开到没有；`soft`：边缘化得更慢，大块底色上看不出边
    @MainActor package static func band(_ color: Color, soft: Bool = false) -> CGImage? {
        let ramp = soft ? [0, 0.04, 0.15, 0.31, 0.5, 0.69, 0.85, 0.96, 1] : [0, 1], colors = (ramp + ramp.dropLast().reversed()).map { color.opacity($0) }
        if let made = bands[colors] { return made }
        let light = LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
        let made = ImageRenderer(content: light.frame(width: 256, height: 4)).cgImage
        bands[colors] = made
        return made
    }
    @MainActor private static var bands: [[Color]: CGImage] = [:]
}
private struct LoopLayer: NSViewRepresentable {
    let image: CGImage, motion: LauncherLoop.Motion, period: Double, start: Double, paused: Bool, coarse: Bool
    func makeNSView(context: Context) -> Host { Host(self) }
    func updateNSView(_ view: Host, context: Context) { view.show(image); view.paused = paused; view.coarse = coarse }
    final class Host: NSView {
        private let spec: LoopLayer, picture = CALayer()
        private var drawn = CGSize.zero, shown: CGImage?
        var paused = false { didSet { if paused != oldValue { hold() } } }
        var coarse = false { didSet { if coarse != oldValue { picture.removeAnimation(forKey: "loop"); drawn = .zero; needsLayout = true } } }
        func show(_ image: CGImage) { if shown !== image { shown = image; picture.contents = image } }
        init(_ spec: LoopLayer) {
            self.spec = spec
            super.init(frame: .zero)
            wantsLayer = true
            show(spec.image)
            picture.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]
            layer?.addSublayer(picture)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); drawn = .zero; needsLayout = true }   // 离开窗口时系统会拿掉动画
        override func layout() {
            super.layout()
            guard bounds.size != drawn, bounds.width > 0, window != nil else { return }
            drawn = bounds.size
            let side = max(bounds.width, bounds.height)
            picture.position = CGPoint(x: bounds.midX, y: bounds.midY)
            picture.bounds.size = CGSize(width: side * 1.5, height: side * 1.5)
            switch spec.motion {
            case .spin(let from):
                if picture.animation(forKey: "loop") == nil { run("transform.rotation.z", -from * .pi / 180, -(from + 360) * .pi / 180) }   // 图层的 y 往上，负的才是顺时针
            case .sweep:
                run("position.x", bounds.midX - side * 1.3, bounds.midX + side * 1.3)
            case .slide(let band, let least, _):
                let wide = max(least, bounds.width * band), reach = (bounds.width + wide) / 2
                picture.bounds.size = CGSize(width: wide, height: bounds.height)
                run("position.x", bounds.midX - reach, bounds.midX + reach)
            }
        }
        private func run(_ key: String, _ from: Double, _ to: Double) {
            let move = CAKeyframeAnimation(keyPath: key)
            let steps = coarse ? max(1, Int((spec.period * 4).rounded())) : 1
            move.values = coarse ? (0..<steps).map { from + (to - from) * (Double($0) + 0.5) / Double(steps) } : [from, to]
            move.calculationMode = coarse ? .discrete : .linear
            move.duration = spec.period; move.repeatCount = .infinity
            move.isRemovedOnCompletion = false   // 切到别的 App 再回来也接着动
            move.timeOffset = (CACurrentMediaTime() - spec.start).truncatingRemainder(dividingBy: spec.period)
            picture.add(move, forKey: "loop")
        }
        private func hold() {
            let now = picture.convertTime(CACurrentMediaTime(), from: nil)
            if paused { picture.speed = 0; picture.timeOffset = now }
            else {
                let at = picture.timeOffset
                picture.speed = 1; picture.timeOffset = 0; picture.beginTime = 0
                picture.beginTime = picture.convertTime(CACurrentMediaTime(), from: nil) - at
            }
        }
    }
}

/// 飘过按钮的柔光：一团边缘化开的椭圆，一指到就在左侧亮起，再慢慢往右飘开（从按钮外面进来会显得迟钝，飘快了又太抢眼）。开了「减弱动态效果」时不动，只整体亮一点点
private struct LauncherSheen: View {
    let on: Bool
    @State private var progress: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var still: Bool { reduceMotion || LauncherMotion.still }
    var body: some View {
        Group {
            if still { Color.white.opacity(on ? 0.12 : 0) }
            else { Color.clear.modifier(LauncherSheenGlow(progress: progress)) }
        }
        .onChange(of: on) { inside in
            guard inside, !still else { return }
            var reset = Transaction(); reset.disablesAnimations = true
            withTransaction(reset) { progress = 0 }
            DispatchQueue.main.async { withAnimation(.linear(duration: 1.7)) { progress = 1 } }
        }
    }
}

private struct LauncherSheenGlow: ViewModifier, Animatable {
    var progress: CGFloat
    var animatableData: CGFloat { get { progress } set { progress = newValue } }
    /// 亮起和飘动分开算：0.15 秒内就在左侧亮起，位置匀缓地往右走，后半段边走边淡
    private var glow: Double {
        func smooth(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
        let t = Double(progress)
        return smooth(t / 0.09) * (1 - smooth((t - 0.4) / 0.6))
    }
    func body(content: Content) -> some View {
        content.overlay {
            GeometryReader { g in
                let width = max(g.size.height * 2.8, g.size.width * 0.6)
                EllipticalGradient(stops: [.init(color: .white.opacity(0.5), location: 0), .init(color: .white.opacity(0.26), location: 0.4),
                                           .init(color: .white.opacity(0.07), location: 0.75), .init(color: .white.opacity(0), location: 1)])
                    .frame(width: width, height: g.size.height * 2)
                    .position(x: g.size.width * (0.1 + sin(progress * .pi / 2)), y: g.size.height * 0.45)
                    .opacity(glow)
            }
        }
    }
}

private struct LauncherClick: ViewModifier {
    let outset: CGFloat
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var size = CGSize.zero
    func body(content: Content) -> some View {
        content.padding(outset).contentShape(Rectangle())
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .gesture(DragGesture(minimumDistance: 0).onEnded { if enabled, CGRect(origin: .zero, size: size).contains($0.location) { action() } })
            .padding(-outset)
    }
}

package extension View {
    /// 按钮四周也点得到，选中框照旧只圈按钮。不要用负的 `contentShape(inset)` 撑大：游标在按钮外面也变手指，按下去却不算。
    /// 后面垫的是一颗真的按钮（12-26 真窗口逐点按过：整格都算）；上面盖着的图形要 `allowsHitTesting(false)`，否则那一块按不到
    func launcherWideClick(_ side: CGFloat, vertical: CGFloat = 0, action: @escaping () -> Void) -> some View {
        background { Button(action: action) { Color.clear.contentShape(Rectangle()) }.buttonStyle(.launcherSteady).focusable(false).launcherHandCursor().padding(.horizontal, -side).padding(.vertical, -vertical).accessibilityHidden(true) }
    }
    /// 整块都能点：按下和松开都在里面就算，手抖几点也算。`onTapGesture` 移动超过三点就当成拖动，按了没反应。
    /// 里面的按钮照常自己接。`outset`：四周多点得到几点
    func launcherClick(outset: CGFloat = 0, action: @escaping () -> Void) -> some View { modifier(LauncherClick(outset: outset, action: action)) }
    /// 能点的东西鼠标移上去换成手指。`controllerButtonStyle` / `controllerControl` 已经带上，只有不经过它们的（菜单、链接、整行点按）才另外写
    @ViewBuilder func launcherHandCursor(_ on: Bool = true) -> some View {
        if #available(macOS 15.0, *) { pointerStyle(on ? .link : nil) }
        else { onHover { inside in if inside, on { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() } } }
    }
}

/// 把一张封面化成柔光：缩到很小、糊开、压到固定亮度以下。每张图只算一次，之后只是放大一张小图
package enum LauncherGlow {
    /// 当前这款的画面。独立窗口（手柄面板、悬停提示、小横幅）不在主窗口的视图树里，环境传不过去，从这里取
    package static var current: NSImage?
    /// 化开以后最亮的地方也不超过这个亮度：纯白封面上，次要文字的对比度仍够 4.5:1
    package static let peak: Float = 0.34
    private static let width = 48, height = 27
    private static let cache: NSCache<NSImage, NSImage> = { let c = NSCache<NSImage, NSImage>(); c.countLimit = 32; return c }()

    package static func image(_ source: NSImage) -> NSImage? {
        if let done = cache.object(forKey: source) { return done }
        guard let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil), let made = blurred(cg) else { return nil }
        let image = NSImage(cgImage: made, size: NSSize(width: width, height: height))
        cache.setObject(image, forKey: source)
        return image
    }

    package static func blurred(_ cg: CGImage) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!, info = CGImageAlphaInfo.noneSkipLast.rawValue
        let fit = max(CGFloat(width) / CGFloat(cg.width), CGFloat(height) / CGFloat(cg.height))
        let size = CGSize(width: CGFloat(cg.width) * fit, height: CGFloat(cg.height) * fit)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: info) else { return false }
            context.interpolationQuality = .high
            context.draw(cg, in: CGRect(x: (CGFloat(width) - size.width) / 2, y: (CGFloat(height) - size.height) / 2, width: size.width, height: size.height))
            return true
        }
        guard drawn else { return nil }
        var channels = (0..<3).map { c in (0..<width * height).map { Float(bytes[$0 * 4 + c]) / 255 } }
        for c in 0..<3 { for _ in 0..<3 { channels[c] = box(channels[c], radius: 4, step: 1, line: width, count: height, next: width); channels[c] = box(channels[c], radius: 4, step: width, line: height, count: width, next: 1) } }
        let brightest = channels.compactMap { $0.max() }.max() ?? 0
        let scale = brightest > peak ? peak / brightest : 1
        for i in 0..<width * height { for c in 0..<3 { bytes[i * 4 + c] = UInt8(min(max(channels[c][i] * scale, 0), 1) * 255) }; bytes[i * 4 + 3] = 255 }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// 沿一个方向取平均，边上重复最外那一格
    private static func box(_ v: [Float], radius: Int, step: Int, line: Int, count: Int, next: Int) -> [Float] {
        var out = v
        for l in 0..<count {
            for i in 0..<line {
                var sum: Float = 0
                for k in -radius...radius { sum += v[l * next + min(max(i + k, 0), line - 1) * step] }
                out[l * next + i * step] = sum / Float(2 * radius + 1)
            }
        }
        return out
    }
}

// ---- 列表 ----

private struct LauncherPressedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// 整行就是一颗按钮时正被按着：由 `launcherSteady` 给，行的底色加深
    var launcherPressed: Bool {
        get { self[LauncherPressedKey.self] }
        set { self[LauncherPressedKey.self] = newValue }
    }
}

/// 一行（或一个选项块）：平时没有框，指到时浮出渐层亮边加一层淡底；选中的选项块底色一直留着，不靠框来分
private struct LauncherHighlight: ViewModifier {
    let selected: Bool
    let interactive: Bool
    let radius: CGFloat
    var rest: Color = .clear
    var edge: Bool = true
    @Environment(\.isEnabled) private var enabled
    @Environment(\.launcherPressed) private var pressed
    @State private var hovered = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let hot = hovered && interactive && enabled
        content
            .background(selected || pressed && interactive ? LauncherTheme.Colors.active : hot ? LauncherTheme.Colors.hover : rest, in: shape)
            .launcherHoverEdge(shape, on: edge && hot)
            .contentShape(shape)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

package extension View {
    /// 列表里的一行：文字、分隔线和标题共用同一条左右缘，只有指到时的底色往两侧伸出去。放在 `launcherList()` 里；行与行之间放 `CardDivider()`。
    ///   选中由行里的勾选框 / 圆点表示，不垫底色：底色比分隔线宽，看起来就是没对齐
    ///   `interactive`：整行就是一个按钮（展开、勾选）时才给；右边有按钮、下拉、开关的行不给，亮框在那个控件上
    func launcherRow(interactive: Bool = false, vertical: CGFloat = LauncherTheme.Space.medium) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LauncherTheme.Metrics.rowInset).padding(.vertical, vertical)
            .modifier(LauncherHighlight(selected: false, interactive: interactive, radius: LauncherTheme.Focus.rowRadius, edge: false))
    }

    /// 不在 `launcherList()` 里的展开收合标题：上下留白是真的占位，框不会压到前后内容。展开的内容再隔 `Space.medium`。
    /// 按钮外面再套 `launcherList()`：字的左右缘不动，框（指到、选中都一样）往两侧伸
    func launcherExpandRow() -> some View { launcherRow(interactive: true, vertical: LauncherTheme.Space.small) }

    /// 装行的一列：把行左右那点留白抵回去，行里的字就和上面的标题对齐
    func launcherList() -> some View { padding(.horizontal, -LauncherTheme.Metrics.rowInset) }

    /// 下拉、按键格这类自己画底的控件：指到时和按钮一样浮出亮边
    func launcherControlHover() -> some View {
        modifier(LauncherHighlight(selected: false, interactive: true, radius: LauncherTheme.Metrics.controlRadius))
    }

    /// 并排的几个选项（安装方式、出包平台）：一层淡底，没有框；指到和选中的样子和列表行一样
    func launcherTile(selected: Bool = false, interactive: Bool = true) -> some View {
        modifier(LauncherHighlight(selected: selected, interactive: interactive, radius: LauncherTheme.Metrics.cardRadius, rest: LauncherTheme.Colors.card))
    }

    /// 整页里唯一的一块面板（欢迎页的步骤）：淡底加一圈细边。内容自己留白 24（在面板里滚动时，留白要跟着内容走）
    func launcherPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Radius.large)
        return background(shape.fill(LauncherTheme.Colors.card))
            .overlay(shape.strokeBorder(LauncherTheme.Colors.border, lineWidth: 1))
    }

    /// 弹窗里挂在某个选项下面的一小块（Apple ID 的账号和团队）：只铺一层淡白，弹窗自己已经是毛玻璃
    func launcherInset() -> some View { background(LauncherTheme.Colors.card, in: RoundedRectangle(cornerRadius: LauncherTheme.Radius.control, style: .continuous)) }

    /// 要用户看一眼或动手的话：左边一道色条。琥珀 = 要你处理，红 = 出错了；别的内容不用
    func launcherNotice(_ color: Color = LauncherPalette.warning) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, LauncherTheme.Space.large).padding(.vertical, LauncherTheme.Space.small)
            .overlay(alignment: .leading) { Capsule(style: .circular).fill(color).frame(width: 3).accessibilityHidden(true) }
    }
}

/// 一组内容：标题（右边可以放这一组的动作）、一条细线、内容。不画框
package struct LauncherSection<Actions: View, Content: View>: View {
    let title: String
    let note: String
    let actions: Actions
    let content: Content
    package init(_ title: String, note: String = "", @ViewBuilder actions: () -> Actions, @ViewBuilder content: () -> Content) {
        self.title = title; self.note = note; self.actions = actions(); self.content = content()
    }
    package var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            ViewThatFits(in: .horizontal) {   // 放不下时动作换到标题下面
                HStack(spacing: LauncherTheme.Space.large) { heading.frame(idealWidth: 280, maxWidth: .infinity, alignment: .leading); actions }
                VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) { heading; actions }
            }
            Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1).accessibilityHidden(true)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private var heading: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
            Text(title).launcherLabel()
            if !note.isEmpty { Text(LauncherCopy.note(note)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.tertiary).launcherWrap() }
        }
    }
}

package extension LauncherSection where Actions == EmptyView {
    init(_ title: String, note: String = "", @ViewBuilder content: () -> Content) { self.init(title, note: note, actions: { EmptyView() }, content: content) }
}

// ---- 分页 ----

/// 分页名下面那条线：首页的分类和弹窗里的分页同一条
package struct LauncherTabUnderline: View {
    let on: Bool
    package init(_ on: Bool) { self.on = on }
    package var body: some View {
        Capsule(style: .circular).fill(on ? LauncherTheme.Colors.text : .clear).frame(height: 2).accessibilityHidden(true)
    }
}

/// 同一个弹窗里切换几页：图标 + 字，选中的那页字变白、下面一条线。在一行设置里选一个值用 LauncherSegmented
package struct LauncherTabs: View {
    let options: [(value: String, label: String)]
    let selection: String
    let idPrefix: String
    let symbols: [String: String]
    let dots: [String: Color]
    let counts: [String: Int]
    let alerts: Set<String>
    let compact: Bool
    let choose: (String) -> Void
    @State private var hovered: String?
    /// `idPrefix` + 值 = 手柄和辅助功能用的编号；`dots`：字后面的状态点；`counts`：字后面的数量胶囊；`alerts`：数量右上加红点（这一页有失败的）；`compact`：窄窗口只留图标
    package init(options: [(value: String, label: String)], selection: String, idPrefix: String, symbols: [String: String] = [:],
                 dots: [String: Color] = [:], counts: [String: Int] = [:], alerts: Set<String> = [], compact: Bool = false, choose: @escaping (String) -> Void) {
        self.options = options; self.selection = selection; self.idPrefix = idPrefix; self.symbols = symbols; self.dots = dots
        self.counts = counts; self.alerts = alerts; self.compact = compact; self.choose = choose
    }
    package var body: some View {
        HStack(spacing: compact ? LauncherTheme.Space.xLarge : LauncherTheme.Space.section) {
            ForEach(options, id: \.value) { o in
                let on = o.value == selection
                Button { withAnimation(.easeOut(duration: 0.15)) { choose(o.value) } } label: {
                    HStack(spacing: 6) {
                        if let symbol = symbols[o.value] { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.button, weight: .semibold)).accessibilityHidden(true) }
                        if !compact {
                            ZStack {   // 加重的字一直占着宽度，换页时旁边的不挪
                                Text(o.label).font(LauncherTheme.TypeStyle.section).hidden()
                                Text(o.label).font(on ? LauncherTheme.TypeStyle.section : LauncherTheme.TypeStyle.body)
                            }
                            .lineLimit(1).minimumScaleFactor(0.85)
                            if let dot = dots[o.value] { Circle().fill(dot).frame(width: 6, height: 6) }
                            if let count = counts[o.value] {
                                LauncherCount(count).overlay(alignment: .topTrailing) {
                                    if alerts.contains(o.value) { LauncherAlertDot().offset(x: 2, y: -2) }
                                }
                            }
                        }
                    }
                    .frame(minWidth: compact ? 24 : nil)
                    .foregroundStyle(on || hovered == o.value ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
                    .transaction { $0.animation = nil }   // 换页的动画里字重会变：跟着动画走，粗细两份字会叠着淡入淡出，看起来在闪
                    .frame(height: 20)
                    .background {   // 指到时后面亮起一块圆角底，收在底线上面；手柄的框圈同一个范围
                        RoundedRectangle(cornerRadius: LauncherTheme.Focus.plainRadius, style: .continuous)
                            .fill(hovered == o.value ? LauncherTheme.Colors.hover : .clear)
                            .padding(.horizontal, -LauncherTheme.Focus.plainPaddingX).padding(.vertical, -LauncherTheme.Focus.plainPaddingY)
                    }
                    .contentShape(Rectangle())
                }
                .controllerButtonStyle(.launcherSteady)
                .controllerRingRadius(LauncherTheme.Focus.plainRadius).environment(\.padRingBox, PadRingBox(height: 20 + LauncherTheme.Focus.plainPaddingY * 2, leading: LauncherTheme.Focus.plainPaddingX, trailing: LauncherTheme.Focus.plainPaddingX))
                .padding(.top, 6).frame(height: LauncherControl.height, alignment: .top)   // 选中框只圈字，收在下划线上面，不碰标题和分隔线
                .launcherWideClick(LauncherTheme.Space.small) { withAnimation(.easeOut(duration: 0.15)) { choose(o.value) } }   // 到下划线为止整格都点得到
                .overlay(alignment: .bottom) { LauncherTabUnderline(on).allowsHitTesting(false) }
                .controllerID(idPrefix + o.value).accessibilityIdentifier(idPrefix + o.value)
                .accessibilityLabel(o.label).launcherTooltip(compact ? o.label : "")
                .accessibilityAddTraits(on ? .isSelected : [])
                .onHover { hovered = $0 ? o.value : (hovered == o.value ? nil : hovered) }
            }
        }
        .onAppear { PadTabs.selected[idPrefix] = selection }.onChange(of: selection) { PadTabs.selected[idPrefix] = $0 }
    }
}

/// 数量胶囊：分页名、「详细记录」后面跟着的那个数字，等宽，换数字时旁边不挪
package struct LauncherCount: View {
    let count: Int
    package init(_ count: Int) { self.count = count }
    package var body: some View {
        Text("\(count)").font(LauncherTheme.TypeStyle.badge).monospacedDigit().foregroundStyle(LauncherTheme.Colors.text)
            .padding(.horizontal, 6).frame(minWidth: 20).frame(height: 18)
            .background(LauncherTheme.Colors.control, in: Capsule(style: .circular))
    }
}

/// 有失败、还没看过：图标或数量右上角的红点
package struct LauncherAlertDot: View {
    package init() {}
    package var body: some View { Circle().fill(LauncherPalette.danger).frame(width: 7, height: 7).accessibilityHidden(true) }
}

/// 记录框：毛玻璃化开后面的画面，再加一层淡白，记录在框里滚动、停在最新一行
package struct LauncherLogBox<Content: View>: View {
    let content: Content
    package init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius, style: .continuous)
        ScrollView {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) { content }
                .padding(LauncherTheme.Space.large).frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchorBottom()
        .background { shape.fill(.ultraThinMaterial).overlay(shape.fill(LauncherTheme.Colors.control)) }
        .overlay(shape.strokeBorder(LauncherTheme.Colors.border)).clipShape(shape)
    }
}

private extension View {
    @ViewBuilder func defaultScrollAnchorBottom() -> some View {
        if #available(macOS 15.0, *) { defaultScrollAnchor(.bottom, for: .sizeChanges) } else { self }
    }
}

/// 选文件、选位置：整块可点的一栏。左边图标，中间上小下大两行（是什么、目前选了哪个），右边写按下去做什么
package struct LauncherPickField: View {
    let symbol: String, title: String, value: String, full: String, action: String, id: String
    let choose: () -> Void
    @Environment(\.isEnabled) private var enabled
    /// `full`：鼠标停上去看的完整路径
    package init(symbol: String, title: String, value: String, full: String = "", action: String, id: String, choose: @escaping () -> Void) {
        self.symbol = symbol; self.title = title; self.value = value; self.full = full; self.action = action; self.id = id; self.choose = choose
    }
    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius, style: .continuous)
        Button(action: choose) {
            HStack(spacing: LauncherTheme.Space.medium) {
                Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.row)).foregroundStyle(.secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(LauncherTheme.TypeStyle.sheetNote).foregroundStyle(.secondary).lineLimit(1)
                    Text(value).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.text).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: LauncherTheme.Space.small)
                HStack(spacing: 6) {
                    Text(action).font(LauncherTheme.TypeStyle.detail)
                    Image(systemName: "chevron.right").font(.system(size: LauncherTheme.IconSize.tiny, weight: .semibold))
                }.foregroundStyle(.secondary).fixedSize()
            }
            .padding(.horizontal, LauncherTheme.Space.large).frame(height: 56).frame(maxWidth: .infinity)
            .launcherControlHover().background(LauncherTheme.Colors.control, in: shape).overlay(shape.strokeBorder(LauncherTheme.Colors.border))
            .opacity(enabled ? 1 : 0.55)
        }
        .controllerButtonStyle(.launcherSteady).controllerRingRadius(LauncherTheme.Metrics.controlRadius).controllerID(id)
        .launcherTooltip(full.isEmpty ? value : full)
        .accessibilityLabel([title, value, action].joined(separator: ", ")).accessibilityIdentifier(id)
    }
}

/// 只显示、不能点的状态标签（目前玩家、游戏运行中）：淡底胶囊，图标加一两个词。名字太长时尾端省略，鼠标停上去看全名
package struct LauncherStateTag: View {
    let symbol: String?, text: String, warning: Bool
    package init(_ text: String, symbol: String? = nil, warning: Bool = false) { self.text = text; self.symbol = symbol; self.warning = warning }
    package var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)) }
            Text(text).font(LauncherTheme.TypeStyle.captionStrong).lineLimit(1).truncationMode(.tail)
        }
        .foregroundStyle(warning ? LauncherPalette.warning : LauncherTheme.Colors.text)
        .padding(.horizontal, LauncherTheme.Space.medium).frame(height: 26)
        .background(LauncherTheme.Colors.control, in: Capsule(style: .circular))
        .launcherTooltip(text).accessibilityElement(children: .combine)
    }
}

/// 要玩家看一眼的两级提醒：左边色条，一行黄色粗体说是什么事，下面次要色说怎么办
package struct LauncherWarning: View {
    let title: String, note: String
    package init(_ title: String, _ note: String) { self.title = title; self.note = note }
    package var body: some View { LauncherStrip(title: title, note: note, titleColor: LauncherPalette.warning, bar: LauncherPalette.warning) }
}

/// 不是警告、只是要知道的一件事：样子同 LauncherWarning，左线和标题用中性色
package struct LauncherNote: View {
    let title: String, note: String
    package init(_ title: String, _ note: String) { self.title = title; self.note = note }
    package var body: some View { LauncherStrip(title: title, note: note, titleColor: LauncherTheme.Colors.text, bar: LauncherTheme.Colors.text.opacity(0.5)) }
}

private struct LauncherStrip: View {
    let title: String, note: String, titleColor: Color, bar: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(titleColor).launcherWrap()
            Text(note).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
        }
        .padding(.leading, LauncherTheme.Space.medium).padding(.vertical, 2)
        .overlay(alignment: .leading) { Capsule(style: .circular).fill(bar).frame(width: 3).accessibilityHidden(true) }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
