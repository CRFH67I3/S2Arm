// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit

/// 示例封面：用几何图形现画，不带任何游戏素材。每张都有很亮、很暗和细节多的地方，方便看毛玻璃和压在图上的字
enum DemoCovers {
    private static let side: CGFloat = 1024
    static func path(_ name: String) -> String {
        let folder = DemoPaths.root.appendingPathComponent("covers"), file = folder.appendingPathComponent(name + ".png")
        if !FileManager.default.fileExists(atPath: file.path), let paint = paintings[name] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? render(paint)?.write(to: file)
        }
        return file.path
    }

    private static func render(_ paint: (CGContext) -> Void) -> Data? {
        guard let c = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.translateBy(x: 0, y: side); c.scaleBy(x: 1, y: -1)   // 原点放左上，往下是正
        paint(c)
        return c.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    // MARK: 画法

    private static func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    private static func sky(_ c: CGContext, _ top: Int, _ bottom: Int) {
        let g = CGGradient(colorsSpace: nil, colors: [rgb(top), rgb(bottom)] as CFArray, locations: nil)!
        c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: side), options: [])
    }
    private static func glow(_ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ hex: Int) {
        let g = CGGradient(colorsSpace: nil, colors: [rgb(hex, 0.8), rgb(hex, 0)] as CFArray, locations: nil)!
        c.drawRadialGradient(g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
    }
    private static func shape(_ c: CGContext, _ hex: Int, _ alpha: CGFloat = 1, _ points: [(CGFloat, CGFloat)]) {
        c.setFillColor(rgb(hex, alpha)); c.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) }); c.closePath(); c.fillPath()
    }
    private static func oval(_ c: CGContext, _ hex: Int, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        c.setFillColor(rgb(hex)); c.fillEllipse(in: CGRect(x: x - w, y: y - h, width: w * 2, height: h * 2))
    }
    private static func box(_ c: CGContext, _ hex: Int, _ r: CGRect, _ corner: CGFloat = 0) {
        c.setFillColor(rgb(hex)); c.addPath(CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: nil)); c.fillPath()
    }
    private static func hills(_ c: CGContext, _ hex: Int, base: CGFloat, height: CGFloat, _ phase: CGFloat) {
        let top = stride(from: CGFloat(0), through: side, by: 8).map { x in (x, base - height * (sin(x * 0.006 + phase) + sin(x * 0.017 + phase * 2) * 0.4)) }
        shape(c, hex, 1, [(0, side)] + top + [(side, side)])
    }
    /// 每次画出来都一样的随机数
    private struct Dice { var seed: UInt64; mutating func roll(_ a: CGFloat, _ b: CGFloat) -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return a + (b - a) * CGFloat(seed >> 40) / CGFloat(1 << 24) } }

    private static let paintings: [String: (CGContext) -> Void] = [
        "adventure": { c in   // 日落山谷
            sky(c, 0x26468C, 0xFFBE6E); glow(c, 700, 430, 300, 0xFFF0BE); oval(c, 0xFFF8DC, 700, 430, 90, 90)
            for (k, hex) in [0x786E96, 0x46557D, 0x1E4650, 0x0E262E].enumerated() { hills(c, hex, base: 580 + CGFloat(k) * 110, height: 70 - CGFloat(k) * 10, CGFloat(k) * 1.7 + 1) }
            var d = Dice(seed: 1)
            for _ in 0..<70 { let x = d.roll(0, side), y = d.roll(870, 1020), h = d.roll(40, 110); shape(c, 0x08201E, 1, [(x - h * 0.3, y), (x + h * 0.3, y), (x, y - h)]) }
        },
        "race": { c in   // 赛道
            sky(c, 0xFACD3C, 0xEB5F23)
            for k in stride(from: CGFloat(-2), to: 16, by: 2) { shape(c, 0xFFE178, 0.7, [(512, 430), (k * 80 - 60, 0), (k * 80 + 20, 0)]) }
            box(c, 0x287846, CGRect(x: 0, y: 430, width: side, height: side)); shape(c, 0x2C2E36, 1, [(470, 430), (554, 430), (1000, side), (24, side)])
            for k in 0..<9 {
                let a = pow(CGFloat(k) / 9, 2), b = pow((CGFloat(k) + 0.5) / 9, 2), y0 = 430 + 594 * a, y1 = 430 + 594 * b
                shape(c, 0xFFFFFF, 1, [(509 - 14 * a, y0), (515 + 14 * a, y0), (515 + 14 * b, y1), (509 - 14 * b, y1)])
                for s in [CGFloat(-1), 1] { let e = { (t: CGFloat) in 512 + s * (42 + 446 * t) }; shape(c, 0xE12823, 1, [(e(a), y0), (e(a) + s * (6 + 50 * a), y0), (e(b) + s * (6 + 50 * b), y1), (e(b), y1)]) }
            }
            box(c, 0x1478EB, CGRect(x: 372, y: 700, width: 280, height: 160), 40); box(c, 0xAAE1FF, CGRect(x: 420, y: 630, width: 184, height: 110), 36)
            for x in [CGFloat(350), 612] { box(c, 0x101014, CGRect(x: x, y: 790, width: 62, height: 110), 18) }
        },
        "party": { c in   // 气球和彩纸
            sky(c, 0x181E5A, 0x148296); var d = Dice(seed: 8); let colors = [0xFFD246, 0x50DCC8, 0x5A96FF, 0xFF823C, 0xF0F5FF, 0x78DC64]
            for k in 0..<9 { glow(c, d.roll(0, side), d.roll(0, side), d.roll(100, 230), colors[k % 6]) }
            for k in 0..<330 { let x = d.roll(0, side), y = d.roll(0, side), s = d.roll(8, 30), a = d.roll(0, 6.3); shape(c, colors[k % 6], 1, [0, 1.1, 3.14, 4.24].map { (x + s * cos(a + $0), y + s * sin(a + $0) * 0.7) }) }
            for (x, y, s, hex) in [(CGFloat(300), CGFloat(430), CGFloat(130), 0xFFD246), (700, 360, 150, 0x50DCC8), (520, 620, 170, 0xFF823C)] {
                box(c, 0xFFFFFF, CGRect(x: x - 2, y: y + s, width: 5, height: side)); oval(c, hex, x, y, s, s * 1.1); oval(c, 0xFFFFFF, x - s * 0.35, y - s * 0.5, s * 0.2, s * 0.25)
            }
        },
        "farm": { c in   // 田地和谷仓
            sky(c, 0x78C8FA, 0xEBFAFF)
            for (x, y) in [(CGFloat(180), CGFloat(170)), (690, 120), (860, 260)] { for k in 0..<4 { oval(c, 0xFFFFFF, x + CGFloat(k) * 46, y - CGFloat(k % 2) * 20, 52, 38) } }
            hills(c, 0x78BE5A, base: 530, height: 30, 2)
            for k in -14..<15 { let x = CGFloat(k); shape(c, k % 2 == 0 ? 0x96CD46 : 0x784E2A, 1, [(512 + x * 30, 560), (528 + x * 30, 560), (592 + x * 150, side), (512 + x * 150, side)]) }
            box(c, 0xC83C2D, CGRect(x: 610, y: 370, width: 220, height: 200)); shape(c, 0x5A322D, 1, [(585, 380), (855, 380), (720, 270)]); box(c, 0xFAF0DC, CGRect(x: 680, y: 450, width: 80, height: 120))
        },
        "ocean": { c in   // 海里的光和鱼
            sky(c, 0xBEF5FA, 0x06285A); var d = Dice(seed: 4); let colors = [0xFFC83C, 0xFF7832, 0xF0FAFF, 0x3CE6D2]
            for k in 0..<7 { let x = CGFloat(k) * 170; shape(c, 0xFFFFFF, 0.18, [(x - 80, 0), (x, 0), (x + 260, side), (x + 20, side)]) }
            for k in 0..<60 { let x = d.roll(0, side), y = d.roll(180, side), s = d.roll(16, 56), hex = colors[k % 4]; oval(c, hex, x, y, s, s * 0.5); shape(c, hex, 1, [(x - s * 0.8, y), (x - s * 1.6, y - s * 0.5), (x - s * 1.6, y + s * 0.5)]); oval(c, 0x0A1428, x + s * 0.6, y - s * 0.1, s * 0.1, s * 0.1) }
        },
    ]
}
