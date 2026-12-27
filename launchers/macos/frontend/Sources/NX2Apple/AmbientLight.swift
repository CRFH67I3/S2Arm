// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import Metal
import QuartzCore
import SwiftUI
import NXLauncher

/// 没有清晰封面时的动态背景：几道绸缎一样的光慢慢翻动，远近不同的光尘飘过：对着焦的有光晕，近处的虚化成光斑，靠近光的地方被照亮。首页抓横图时用；整页用淡一些的 `quiet`，一直在。
/// `loading`（首页在抓横图）：流得快一些，一道斜斜的柔光每隔几秒扫过，扫到的光尘跟着亮起来，看得出正在等图；进出都慢慢过渡。
/// 显卡直接画（CAMetalLayer），在自己的线程上跟着屏幕刷新走，主线程忙的时候也不掉格。
/// 停住的时候：游戏在跑（显卡让给游戏）、窗口不在前面或被完全挡住、上面盖着封面。停在当下那一格，回来接着走，不跳。
/// 开着「减弱动态效果」、没有可用的显卡时是一张静止图
struct DriftingGlow: View {
    static let quietOpacity = 0.8
    static var quiet: some View { DriftingGlow().opacity(quietOpacity).allowsHitTesting(false).accessibilityHidden(true) }
    /// 逐像素比两张画面的测试把它停在固定时刻；App 里一直是 nil
    @MainActor static var frozenTime: Double?
    /// 沿着控件边缘量亮度的测试不画它，光尘不会被当成贴着框的内容；App 里一直是 false
    @MainActor static var hidden = false
    /// 盖住看不见时停住，不白画
    var paused = false
    var loading = false
    @ObservedObject private var activity = LauncherActivity.shared
    @Environment(\.controlActiveState) private var windowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if Self.hidden {
            Color.clear
        } else if reduceMotion || Self.frozenTime != nil {
            if let still = AmbientLight.still { Color.clear.overlay { Image(nsImage: still).resizable().aspectRatio(contentMode: .fill) }.clipped() }
        } else {
            AmbientLightView(paused: paused || activity.gameRunning || windowState == .inactive, loading: loading)
        }
    }
}

private struct AmbientLightView: NSViewRepresentable {
    let paused: Bool, loading: Bool
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) { view.loading = loading; view.paused = paused }
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.paused = true }

    final class Host: NSView {
        private let metal = CAMetalLayer()
        private lazy var painter = AmbientLight.shared.map { AmbientLight.Player($0, layer: metal) }
        var loading = false { didSet { if loading != oldValue { painter?.loading = loading } } }
        var paused = true { didSet { if paused != oldValue { follow() } } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            metal.device = AmbientLight.shared?.device
            metal.pixelFormat = AmbientLight.format
            metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            metal.isOpaque = false
            metal.framebufferOnly = true
            layer = metal
            wantsLayer = true
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window { NotificationCenter.default.addObserver(self, selector: #selector(follow), name: NSWindow.didChangeOcclusionStateNotification, object: window) }
            follow()
        }
        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            // 柔光本来就糊，一点画一个像素就够；很大的窗口再封顶，显卡用量不跟着窗口涨
            let scale = min(1, sqrt(2_000_000 / max(1, size.width * size.height)))
            let pixels = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
            guard metal.drawableSize != pixels else { return }
            metal.drawableSize = pixels
            painter?.drawOnce()   // 停着的时候换了大小也要补画一格
        }
        @objc private func follow() {
            guard let window else { painter?.stop(); return }
            if paused || !window.occlusionState.contains(.visible) { painter?.stop() } else { painter?.start() }
        }
    }
}

final class AmbientLight: @unchecked Sendable {
    static let shared = AmbientLight()
    static let format = MTLPixelFormat.bgra8Unorm
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    /// 着色器随源码走、第一次用时编（约几十毫秒，只编一次）：SwiftPM 命令行不编 .metal 文件
    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shader, options: nil) else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "ambientVertex"); d.fragmentFunction = library.makeFunction(name: "ambientFragment")
        d.colorAttachments[0].pixelFormat = Self.format
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: d) else { return nil }
        self.device = device; self.queue = queue; self.pipeline = pipeline
    }

    fileprivate func encode(to texture: MTLTexture, time: Double, loading: Double = 0) -> MTLCommandBuffer? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture; pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var frame = SIMD4<Float>(Float(texture.width), Float(texture.height), Float(time), Float(loading))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&frame, length: MemoryLayout.size(ofValue: frame), index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return buffer
    }

    /// 一直停着的那一张，也给截图测试用
    static let still: NSImage? = shared?.image(width: 1600, height: 960, time: Player.origin)

    func image(width: Int, height: Int, time: Double) -> NSImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget]; d.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: d), let buffer = encode(to: texture, time: time) else { return nil }
        if d.storageMode == .managed, let blit = buffer.makeBlitCommandEncoder() { blit.synchronize(resource: texture); blit.endEncoding() }
        buffer.commit(); buffer.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let data = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: width, height: height))
    }

    /// 跟着屏幕刷新画，最多一秒 60 格。时间自己累计：停多久都从停下的那一格接着走
    final class Player: @unchecked Sendable {
        static let origin = 40.0   // 从光已经铺开的时刻开始
        private let light: AmbientLight, layer: CAMetalLayer
        private let lock = NSLock()
        private var link: CVDisplayLink?
        private var time = origin, last: Double?
        private var level = 0.0, target = 0.0   // 抓图中的样子现在有几成
        var loading: Bool { get { lock.withLock { target > 0 } } set { lock.withLock { target = newValue ? 1 : 0 } } }

        init(_ light: AmbientLight, layer: CAMetalLayer) { self.light = light; self.layer = layer }
        deinit { if let link { CVDisplayLinkStop(link) } }

        func start() {
            if link == nil {
                CVDisplayLinkCreateWithActiveCGDisplays(&link)
                if let link {
                    CVDisplayLinkSetOutputHandler(link) { [weak self] _, _, _, _, _ in self?.tick(); return kCVReturnSuccess }
                }
            }
            guard let link, !CVDisplayLinkIsRunning(link) else { return }
            lock.withLock { last = nil }
            CVDisplayLinkStart(link)
        }
        func stop() {
            if let link, CVDisplayLinkIsRunning(link) { CVDisplayLinkStop(link) }
        }
        func drawOnce() { if link.map({ !CVDisplayLinkIsRunning($0) }) ?? true { let (at, level) = lock.withLock { (time, level) }; draw(at, level) } }

        private func tick() {
            let now = CACurrentMediaTime()
            let at: (Double, Double)? = lock.withLock {
                guard let since = last.map({ now - $0 }) else { last = now; return (time, level) }
                if since < 1.0 / 75 { return nil }   // 120 Hz 的屏幕隔一格画一次
                last = now
                let step = min(since, 0.1)
                level += max(-step, min(step, target - level))   // 约一秒过渡完
                time += step * (1 + 0.7 * level)
                return (time, level)
            }
            if let at { draw(at.0, at.1) }
        }
        private func draw(_ time: Double, _ level: Double) {
            autoreleasepool {
                guard let drawable = layer.nextDrawable(), let buffer = light.encode(to: drawable.texture, time: time, loading: level) else { return }
                buffer.present(drawable)
                buffer.commit()
            }
        }
    }
}

extension AmbientLight {
    static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct V { float4 position [[position]]; };
    vertex V ambientVertex(uint i [[vertex_id]]) {
        float2 p = float2((i << 1) & 2, i & 2);
        return { float4(p * 2 - 1, 0, 1) };
    }

    static float hash(float2 p) {
        float3 q = fract(float3(p.xyx) * 0.1031);
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
    }
    static float2 hash2(float2 p) {
        float3 q = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
        q += dot(q, q.yzx + 33.33);
        return fract((q.xx + q.yz) * q.zy);
    }
    static float noise(float2 p) {
        float2 i = floor(p), f = fract(p), u = f * f * (3 - 2 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), u.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), u.x), u.y);
    }

    // 一道绸缎：上缘是亮的一条，往下慢慢化开；沿着走向有的地方亮、有的地方没入暗处
    static float silk(float2 p, float t, float seed, float height, float swell, float tail) {
        float bend = noise(float2(p.x * 0.9 + seed * 7.0 - t * 0.030, t * 0.045 + seed)) - 0.5;
        float y = height + swell * (sin(p.x * 1.35 + t * 0.11 + seed * 2.4) * 0.55 + sin(p.x * 2.3 - t * 0.073 + seed * 5.1) * 0.25 + bend * 1.3);
        float d = p.y - y;
        float width = 0.010 + 0.022 * noise(float2(p.x * 1.4 - t * 0.05, seed * 3.0));
        float crest = exp(-abs(d) / width) * 0.55;
        float veil = d > 0 ? exp(-d / tail) : exp(d / 0.028);
        float fold = 0.78 + 0.22 * sin(d * 46.0 + p.x * 5.0 + bend * 9.0 + t * 0.16);   // 布面上细细的褶
        float along = smoothstep(0.18, 0.80, noise(float2(p.x * 0.85 + t * 0.040 + seed * 11.0, seed * 5.0 + t * 0.030)));
        return (crest + veil * 0.62 * fold) * along;
    }

    // 一层光尘：每格一粒，跟着一股缓流飘。每粒离镜头远近不同（`near` 是这一层的中间值）：
    // 对着焦的有清楚的亮心，少数几粒外面带一圈很淡的光晕；越靠近镜头越虚，化成大而淡的光斑，边缘略亮，像镜头拍出来的
    static float dust(float2 p, float t, float cells, float size, float near, float seed, float amount) {
        float2 drift = float2(0.012, -0.020) * t * (0.6 + near) + 0.05 * float2(sin(t * 0.07 + p.y * 2.0 + seed), cos(t * 0.05 + p.x * 1.6 + seed));
        float2 q = (p - drift) * cells + seed * 17.0, cell = floor(q), f = fract(q);
        if (hash(cell + seed * 3.1) > amount) return 0;
        float2 r = hash2(cell + seed);
        float blur = saturate(near + (hash(cell + 4.3) - 0.5) * 0.55);
        float radius = size * (0.55 + 0.9 * hash(cell + 9.7)) * (1 + 1.6 * blur);
        float2 at = 0.5 + (r - 0.5) * 0.34 + 0.07 * float2(sin(t * (0.2 + r.x * 0.3) + r.y * 6.3), cos(t * (0.16 + r.y * 0.3) + r.x * 6.3));
        float d = length(f - at), room = 1 - smoothstep(0.17, 0.26, d);   // 出格之前淡完，光晕不会被切掉一块
        float twinkle = 0.35 + 0.65 * pow(0.5 + 0.5 * sin(t * (0.35 + 0.9 * r.x) + r.y * 40.0), 2.0);
        float sharp = 1 - smoothstep(radius * 0.35, radius, d);
        float halo = r.y > 0.80 ? 0.17 * exp(-d / (radius * 2.0)) : 0;
        float disc = (1 - smoothstep(radius * (0.92 - 0.35 * blur), radius * (1.0 + 0.35 * blur), d)) * (0.70 + 0.30 * smoothstep(radius * 0.4, radius * 0.95, d));
        return mix(sharp + halo, disc * (1 - 0.72 * blur), smoothstep(0.30, 0.62, blur)) * twinkle * room;
    }

    fragment float4 ambientFragment(V in [[stage_in]], constant float4 &frame [[buffer(0)]]) {
        float2 uv = in.position.xy / frame.xy;
        float t = frame.z;
        float2 p = float2((uv.x - 0.5) * frame.x / frame.y, uv.y - 0.5);   // y 往下

        // 整片缓慢换色的雾
        float mist = noise(p * 1.3 + float2(t * 0.022, -t * 0.016)) * 0.65 + noise(p * 2.7 - float2(t * 0.030, t * 0.012)) * 0.35;
        float hue = noise(float2(p.x * 0.7 - t * 0.018, p.y * 0.7 + t * 0.013));
        float3 blue = float3(0.16, 0.40, 1.00), violet = float3(0.46, 0.34, 1.00), teal = float3(0.12, 0.72, 0.86);
        float3 tone = mix(mix(teal, blue, smoothstep(0.15, 0.50, hue)), violet, smoothstep(0.50, 0.85, hue));
        float3 light = tone * smoothstep(0.32, 0.92, mist) * 0.20;

        float2 s = p; s.y += p.x * 0.16;   // 整组从左下往右上走
        float a = silk(s, t, 1.0, 0.20, 0.17, 0.20);
        float b = silk(s, t * 1.15, 2.7, 0.05, 0.22, 0.14);
        float c = silk(s, t * 0.85, 4.3, 0.34, 0.13, 0.16);
        light += a * mix(blue, teal, 0.35) * 0.30 + b * mix(violet, blue, 0.30) * 0.24 + c * mix(blue, violet, 0.55) * 0.26;

        // 光尘四层：远的细而多，中间对着焦、带光晕，近的大而虚；靠近绸缎的更亮，有些带一点奶油色。都压得很淡，不抢字
        float sweep = fract(t / 6.5) * 3.6 - 1.8 - (p.x + p.y * 0.45);   // 抓图中：一道斜光从左扫到右
        sweep = exp(-sweep * sweep / (sweep > 0 ? 0.11 : 0.03)) * frame.w;   // 前缘清楚，后面拖得长
        light += sweep * mix(tone, float3(0.75, 0.86, 1.0), 0.35) * 0.12;
        float lit = 0.40 + 1.5 * clamp(a + b + c, 0.0, 1.0) + 1.4 * sweep;
        float3 cream = float3(1.00, 0.88, 0.66), ice = float3(0.72, 0.86, 1.00);
        light += dust(p, t, 26.0, 0.050, 0.00, 1.0, 0.42) * ice * 0.55 * lit;
        light += dust(p, t, 11.0, 0.042, 0.10, 2.0, 0.34) * mix(ice, cream, 0.75) * 0.60 * lit;
        light += dust(p, t * 1.2, 6.5, 0.046, 0.52, 3.0, 0.26) * mix(tone, cream, 0.45) * 0.28 * lit;
        light += dust(p, t * 1.5, 3.2, 0.058, 0.85, 5.0, 0.22) * mix(tone, cream, 0.30) * 0.20 * lit;

        light *= mix(0.55, 1.0, smoothstep(0.0, 0.55, uv.x));   // 左边是标题和说明，压暗一些
        light += (hash(in.position.xy + fract(t) * 61.0) - 0.5) / 255.0;   // 抖一下，暗部渐层不出一圈圈的边
        light = clamp(light, 0.0, 1.0);
        return float4(light, max(light.r, max(light.g, light.b)));
    }
    """
}
