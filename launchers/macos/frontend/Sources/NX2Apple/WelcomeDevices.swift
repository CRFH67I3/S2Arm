// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXLauncher

/// 欢迎页标题上面的图：手柄 → 手机、电脑，手柄上的按键原样出现在屏幕里。
/// 一轮 8 秒：手柄渐亮，一道流星沿线滑到右端，手机、电脑接着渐亮，三边同时按两下，再从左到右暗下去。
/// 外框的亮光和按钮选中时一样，5 秒绕一圈，不跟着 8 秒重来。
/// 开着「减弱动态效果」时停在全亮的一帧；窗口不在前面时暂停，回来接着走
struct WelcomeDevices: View {
    static let size = CGSize(width: 324, height: 48)
    static let compactWidth: CGFloat = 178
    var width: CGFloat = size.width

    @State private var start = Date()
    @State private var pausedAt: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var windowState
    @ObservedObject private var activity = LauncherActivity.shared

    var body: some View {
        Group {
            if reduceMotion || LauncherMotion.still { WelcomeDevicesFrame() }
            else {
                TimelineView(.animation(minimumInterval: 1 / 60, paused: pausedAt != nil)) { context in
                    let time = max(0, (pausedAt ?? context.date).timeIntervalSince(start))
                    WelcomeDevicesFrame(time: time.truncatingRemainder(dividingBy: WelcomeDevicesFrame.loop), turned: time / 5)
                }
            }
        }
        .frame(width: width, height: width * Self.size.height / Self.size.width)
        .onAppear { follow(paused) }
        .onChange(of: paused, perform: follow)
        .accessibilityHidden(true)
    }

    private var paused: Bool { windowState == .inactive || activity.gameRunning }
    private func follow(_ paused: Bool) {
        if paused { pausedAt = pausedAt ?? Date() }
        else if let since = pausedAt { start += Date().timeIntervalSince(since); pausedAt = nil }
    }
}

/// 某一时刻的样子。按 324×48 画，整张等比缩放
struct WelcomeDevicesFrame: View {
    static let loop: Double = 8
    /// 不给时间就是静止图：全亮，流星刚到右端
    var time: Double?
    /// 外框的亮光绕了几圈
    var turned: Double = 0

    var body: some View {
        Canvas { context, size in
            let scale = size.width / WelcomeDevices.size.width
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: 0, y: -11)
            device(context, Self.pad, center: CGPoint(x: 33, y: 39), lit: lit(on: 0, off: 6.6), line: 1.5,
                   keys: Keys(cross: CGPoint(x: 19.6, y: 33.4), arm: 4.1, buttons: CGPoint(x: 46.4, y: 33.4), spread: 3.9, dot: 1.4, line: 1.5, ripple: 6))
            link(context)
            // 手机和电脑整组缩到 0.88，底边仍和手柄对齐；线加粗，缩完和手柄一样粗
            context.translateBy(x: 56.8, y: 6.9)
            context.scaleBy(x: 0.88, y: 0.88)
            let phone = lit(on: 2.2, off: 6.9)
            device(context, Self.phone, center: CGPoint(x: 169, y: 41.5), lit: phone, line: 1.7, screen: Self.phone,
                   keys: Keys(cross: CGPoint(x: 155, y: 41.5), arm: 3.4, buttons: CGPoint(x: 185, y: 41.5), spread: 3.4, dot: 1.1, line: 1.42, ripple: 5))
            context.stroke(Self.speaker, with: .color(LauncherTheme.Colors.text.opacity(0.5 * phone)), style: Self.round(1.7))
            device(context, Self.laptop, center: CGPoint(x: 258, y: 32), lit: lit(on: 2.8, off: 7.1), line: 1.7, screen: Self.laptopScreen,
                   keys: Keys(cross: CGPoint(x: 238, y: 29), arm: 4.2, buttons: CGPoint(x: 278, y: 29), spread: 4.2, dot: 1.1, line: 1.42, ripple: 6))
        }
    }

    // ---- 时间 ----

    /// 从 `from` 到 `to` 平滑地由 0 走到 1
    static func ease(_ time: Double, _ from: Double, _ to: Double) -> Double {
        let x = min(1, max(0, (time - from) / (to - from)))
        return x * x * (3 - 2 * x)
    }
    /// 暗着时留两成，看得出轮廓
    private func lit(on: Double, off: Double) -> Double {
        guard let time else { return 1 }
        return 0.2 + 0.8 * Self.ease(time, on, on + 1.1) * (1 - Self.ease(time, off, off + 0.9))
    }

    // ---- 画 ----

    private struct Keys {
        let cross: CGPoint, arm: CGFloat, buttons: CGPoint, spread: CGFloat, dot: CGFloat, line: CGFloat, ripple: CGFloat
    }

    private static func round(_ width: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }

    private func device(_ base: GraphicsContext, _ outline: Path, center: CGPoint, lit: Double, line: CGFloat, screen: Path? = nil, keys: Keys) {
        var context = base
        context.opacity = lit
        if let screen { context.fill(screen, with: .color(LauncherTheme.Colors.text.opacity(0.045))) }
        let light = LauncherPalette.cream
        let edge = Gradient(stops: [.init(color: light, location: 0), .init(color: light.opacity(0.66), location: 0.2),
                                    .init(color: light.opacity(0.3), location: 0.42), .init(color: light.opacity(0.3), location: 0.62),
                                    .init(color: light.opacity(0.66), location: 0.82), .init(color: light, location: 1)])
        context.stroke(outline, with: .conicGradient(edge, center: center, angle: .degrees(turned * 360 - 150)), style: Self.round(line))   // 从左上角亮起

        let time = time ?? 0
        let arm = keys.arm * (1 - 0.2 * Self.ease(time, 4.3, 4.45) * (1 - Self.ease(time, 4.45, 4.8)))
        let cross = Path { p in
            p.move(to: CGPoint(x: keys.cross.x, y: keys.cross.y - arm)); p.addLine(to: CGPoint(x: keys.cross.x, y: keys.cross.y + arm))
            p.move(to: CGPoint(x: keys.cross.x - arm, y: keys.cross.y)); p.addLine(to: CGPoint(x: keys.cross.x + arm, y: keys.cross.y))
        }
        context.stroke(cross, with: .color(light), style: Self.round(keys.line))
        for (x, y) in [(0, -1), (1, 0), (0, 1), (-1, 0)] as [(CGFloat, CGFloat)] {
            context.fill(Self.circle(CGPoint(x: keys.buttons.x + x * keys.spread, y: keys.buttons.y + y * keys.spread), keys.dot), with: .color(light))
        }
        let pressed = (time - 5.1) / 0.7
        if pressed > 0, pressed < 1 {   // 右键按下：一圈往外散开
            let radius = keys.ripple * (0.35 + 0.65 * (1 - (1 - pressed) * (1 - pressed)))
            context.stroke(Self.circle(CGPoint(x: keys.buttons.x + keys.spread, y: keys.buttons.y), radius), with: .color(light.opacity(0.8 * (1 - pressed))), lineWidth: 1)
        }
    }

    /// 一条淡线加一道流星：头先滑到右端，尾巴再从左往右慢慢收，头亮到最后
    private func link(_ base: GraphicsContext) {
        var context = base
        let faint = LauncherTheme.Colors.text.opacity(0.12), y: CGFloat = 37
        context.stroke(Path { $0.move(to: CGPoint(x: 80, y: y)); $0.addLine(to: CGPoint(x: 164, y: y)) },
                       with: .linearGradient(Gradient(stops: [.init(color: faint.opacity(0), location: 0), .init(color: faint, location: 0.2),
                                                              .init(color: faint, location: 0.8), .init(color: faint.opacity(0), location: 1)]),
                                             startPoint: CGPoint(x: 80, y: y), endPoint: CGPoint(x: 164, y: y)), lineWidth: 1)
        let time = time ?? 2.5
        context.opacity = Self.ease(time, 0.8, 1.1) * (1 - Self.ease(time, 5.5, 6.2))
        guard context.opacity > 0 else { return }
        let head = 82 + 80 * Self.ease(time, 0.8, 2.5), tail = 82 + 78 * Self.ease(time, 2.5, 5.6)
        let light = LauncherPalette.cream
        let streak = Path { p in
            p.move(to: CGPoint(x: tail, y: y)); p.addLine(to: CGPoint(x: head, y: y - 1.1))
            p.addArc(center: CGPoint(x: head, y: y), radius: 1.1, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            p.closeSubpath()
        }
        context.fill(streak, with: .linearGradient(Gradient(stops: [.init(color: light.opacity(0), location: 0), .init(color: light.opacity(0.42), location: 0.5), .init(color: light, location: 1)]),
                                                   startPoint: CGPoint(x: tail, y: y), endPoint: CGPoint(x: head, y: y)))
    }

    // ---- 形状 ----

    private static func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
    private static let pad = Path { p in
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func curve(_ a: CGPoint, _ b: CGPoint, _ end: CGPoint) { p.addCurve(to: end, control1: a, control2: b) }
        p.move(to: point(19.6, 21.5)); p.addLine(to: point(46.4, 21.5))
        curve(point(55.1, 21.5), point(59.3, 26.2), point(61.3, 34.4)); p.addLine(to: point(64.9, 48.8))
        curve(point(66.8, 56.5), point(58.2, 60.7), point(53.1, 55)); p.addLine(to: point(47.9, 49.1))
        curve(point(46.4, 47.4), point(44.8, 46.8), point(42.8, 46.8)); p.addLine(to: point(23.2, 46.8))
        curve(point(21.2, 46.8), point(19.6, 47.4), point(18.1, 49.1)); p.addLine(to: point(12.9, 55))
        curve(point(7.8, 60.7), point(-0.8, 56.5), point(1.1, 48.8)); p.addLine(to: point(4.7, 34.4))
        curve(point(6.7, 26.2), point(10.9, 21.5), point(19.6, 21.5)); p.closeSubpath()
    }
    private static let phone = Path { $0.addRoundedRect(in: CGRect(x: 140, y: 26, width: 58, height: 31), cornerSize: CGSize(width: 7, height: 7)) }
    private static let speaker = Path { $0.move(to: CGPoint(x: 144.5, y: 38.5)); $0.addLine(to: CGPoint(x: 144.5, y: 44.5)) }
    private static let laptopScreen = Path { p in
        p.move(to: CGPoint(x: 222, y: 52))
        p.addArc(tangent1End: CGPoint(x: 222, y: 6), tangent2End: CGPoint(x: 227, y: 6), radius: 5)
        p.addArc(tangent1End: CGPoint(x: 294, y: 6), tangent2End: CGPoint(x: 294, y: 11), radius: 5)
        p.addLine(to: CGPoint(x: 294, y: 52))
    }
    private static let laptop = Path { p in
        p.addPath(laptopScreen)
        p.move(to: CGPoint(x: 214, y: 52.5)); p.addLine(to: CGPoint(x: 302, y: 52.5))
        p.addCurve(to: CGPoint(x: 297, y: 57.5), control1: CGPoint(x: 302, y: 55.5), control2: CGPoint(x: 300, y: 57.5))
        p.addLine(to: CGPoint(x: 219, y: 57.5))
        p.addCurve(to: CGPoint(x: 214, y: 52.5), control1: CGPoint(x: 216, y: 57.5), control2: CGPoint(x: 214, y: 55.5)); p.closeSubpath()
    }
}
