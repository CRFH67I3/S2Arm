// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI

/// 按钮前面的手柄键图示：淡色底 + 加粗的字母或形状，没有外框线。
/// 系统符号的外圈和里面一样粗，PlayStation 的 ○ 键会变成两个一样的圈，认不出是哪个键
package struct PadGlyph: View {
    let symbol: String
    package init(_ symbol: String) { self.symbol = symbol }
    package var body: some View {
        if let key = PadKeyArt(symbol: symbol) {
            // 系统符号只用来占位：大小和基线照旧
            Image(systemName: PadKeyArt.system(symbol)).opacity(0).overlay {
                ZStack {
                    PadKeyShape { key.plate(in: $0) }.fill().opacity(PadKeyArt.plateOpacity)
                    PadKeyShape { key.dots(in: $0) }.fill().opacity(PadKeyArt.dotOpacity)
                    PadKeyShape { key.mark(in: $0) }.fill()
                }
            }
        } else { Image(systemName: symbol) }
    }
}
private struct PadKeyShape: Shape {
    let draw: @Sendable (CGRect) -> CGPath
    func path(in rect: CGRect) -> Path { Path(draw(rect)) }
}

/// 由系统符号名认出是哪个键：`a.circle`、`circle.circle`、`l2.rectangle.roundedtop`。y 一律往下
/// 左手那只 Joy-Con 横握、认不出的通用手柄没有对得上的字母，用位置：`position.right` 等（系统没有这几个符号）
package struct PadKeyArt: Sendable {
    static let plateOpacity = 0.18, dotOpacity = 0.5
    private enum Mark { case cross, circle, square, triangle, minus, plus, text(String), position(CGFloat, CGFloat) }
    private let mark: Mark, trigger: Bool

    package init?(symbol: String) {
        if symbol.hasSuffix(".rectangle.roundedtop") {
            trigger = true; mark = .text(symbol.prefix { $0 != "." }.uppercased()); return
        }
        trigger = false
        switch symbol {
        case "xmark.circle": mark = .cross
        case "circle.circle": mark = .circle
        case "square.circle": mark = .square
        case "triangle.circle": mark = .triangle
        case "a.circle", "b.circle", "x.circle", "y.circle": mark = .text(symbol.prefix(1).uppercased())
        case "minus.circle": mark = .minus
        case "plus.circle": mark = .plus
        case "position.right": mark = .position(1, 0)
        case "position.down": mark = .position(0, 1)
        case "position.up": mark = .position(0, -1)
        case "position.left": mark = .position(-1, 0)
        default: return nil
        }
    }
    /// 占位、取大小用的系统符号
    static func system(_ symbol: String) -> String {
        if symbol.hasPrefix("position.") { return "a.circle" }
        return ["sl.", "sr.", "l.", "r."].contains { symbol.hasPrefix($0) } ? "zl.rectangle.roundedtop" : symbol   // 系统没有这几个
    }
    private func box(in rect: CGRect) -> CGRect {
        let d = min(rect.width, rect.height) * 0.96, size = trigger ? CGSize(width: rect.width * 0.96, height: rect.height * 0.92) : CGSize(width: d, height: d)
        return CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }
    func plate(in rect: CGRect) -> CGPath {
        let b = box(in: rect)
        guard trigger else { return CGPath(ellipseIn: b, transform: nil) }
        // 扳机：上面两角圆、下面两角小
        let top = b.height * 0.42, bottom = b.height * 0.2, path = CGMutablePath()
        path.move(to: CGPoint(x: b.minX, y: b.midY))
        path.addArc(tangent1End: CGPoint(x: b.minX, y: b.minY), tangent2End: CGPoint(x: b.midX, y: b.minY), radius: top)
        path.addArc(tangent1End: CGPoint(x: b.maxX, y: b.minY), tangent2End: CGPoint(x: b.maxX, y: b.midY), radius: top)
        path.addArc(tangent1End: CGPoint(x: b.maxX, y: b.maxY), tangent2End: CGPoint(x: b.midX, y: b.maxY), radius: bottom)
        path.addArc(tangent1End: CGPoint(x: b.minX, y: b.maxY), tangent2End: CGPoint(x: b.minX, y: b.midY), radius: bottom)
        path.closeSubpath()
        return path
    }
    /// 位置图示里没轮到的那三颗，淡一点的小点
    func dots(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        guard case .position(let x, let y) = mark else { return path }
        for (dx, dy) in [(1, 0), (0, 1), (0, -1), (-1, 0)] as [(CGFloat, CGFloat)] where (dx, dy) != (x, y) { path.addPath(Self.dot(box(in: rect), dx, dy, 0.055)) }
        return path
    }
    private static func dot(_ b: CGRect, _ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> CGPath {
        let d = b.height
        return CGPath(ellipseIn: CGRect(x: b.midX + (x * 0.26 - radius) * d, y: b.midY + (y * 0.26 - radius) * d, width: 2 * radius * d, height: 2 * radius * d), transform: nil)
    }
    func mark(in rect: CGRect) -> CGPath {
        let b = box(in: rect), d = b.height, path = CGMutablePath()
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: b.midX + x * d, y: b.midY + y * d) }
        switch mark {
        case .position(let x, let y): return Self.dot(b, x, y, 0.15)
        case .text(let text): return Self.letters(text, height: d * (trigger ? 0.44 : 0.5), center: CGPoint(x: b.midX, y: b.midY))
        case .cross:
            path.move(to: p(-0.2, -0.2)); path.addLine(to: p(0.2, 0.2)); path.move(to: p(0.2, -0.2)); path.addLine(to: p(-0.2, 0.2))
        case .minus: path.move(to: p(-0.24, 0)); path.addLine(to: p(0.24, 0))
        case .plus: path.move(to: p(-0.24, 0)); path.addLine(to: p(0.24, 0)); path.move(to: p(0, -0.24)); path.addLine(to: p(0, 0.24))
        case .circle: path.addEllipse(in: CGRect(origin: p(-0.235, -0.235), size: CGSize(width: 0.47 * d, height: 0.47 * d)))
        case .square: path.addRect(CGRect(origin: p(-0.205, -0.205), size: CGSize(width: 0.41 * d, height: 0.41 * d)))
        case .triangle:   // 重心放在圆心上，看起来才居中
            path.move(to: p(0, -0.265)); path.addLine(to: p(0.245, 0.16)); path.addLine(to: p(-0.245, 0.16)); path.closeSubpath()
        }
        return path.copy(strokingWithWidth: 0.1 * d, lineCap: .round, lineJoin: .round, miterLimit: 1)
    }
    /// 大写字母和数字，照字形的外框居中，`height` 是大写字高
    private static func letters(_ text: String, height: CGFloat, center: CGPoint) -> CGPath {
        let base = NSFont.systemFont(ofSize: 100, weight: .bold), path = CGMutablePath()
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: base]))
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run), font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            var glyphs = [CGGlyph](repeating: 0, count: count), at = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &at)
            for i in 0..<count { if let g = CTFontCreatePathForGlyph(font, glyphs[i], nil) { path.addPath(g, transform: CGAffineTransform(translationX: at[i].x, y: at[i].y)) } }
        }
        let bounds = path.boundingBoxOfPath, scale = height / base.capHeight
        var place = CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: scale, y: -scale).translatedBy(x: -bounds.midX, y: -base.capHeight / 2)
        return path.copy(using: &place) ?? path
    }
    /// 系统提示框的按钮只收 NSImage；模板图，颜色跟着按钮走
    package static func image(_ symbol: String) -> NSImage? {
        let system = NSImage(systemSymbolName: system(symbol), accessibilityDescription: nil)
        guard let key = PadKeyArt(symbol: symbol), let system else { return system }
        let image = NSImage(size: system.size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(CGColor(gray: 0, alpha: plateOpacity)); context.addPath(key.plate(in: rect)); context.fillPath()
            context.setFillColor(CGColor(gray: 0, alpha: dotOpacity)); context.addPath(key.dots(in: rect)); context.fillPath()
            context.setFillColor(CGColor(gray: 0, alpha: 1)); context.addPath(key.mark(in: rect)); context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }
}
