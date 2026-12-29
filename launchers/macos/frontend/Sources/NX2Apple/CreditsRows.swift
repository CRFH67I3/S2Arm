// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 致谢名单的名字墙。滚动时每 30 点换一排，这一格要赶上屏幕刷新：一排是一个视图、一张图，滚出去的那排挪到前面换张图接着用。
//   只展示，不能点，也不加入手柄与键盘导航（手柄右摇杆可手动滚，方向键留在底栏）。提示和旁白按位置算出是哪个名字
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher

struct CreditsRows: NSViewRepresentable {
    let wheel: CreditsWheel
    let loc: Localizer
    func makeNSView(context: Context) -> CreditsRowsView { CreditsRowsView(wheel: wheel, loc: loc) }
    func updateNSView(_ view: CreditsRowsView, context: Context) {}
    static func dismantleNSView(_ view: CreditsRowsView, coordinator: ()) { view.close() }
}

final class CreditsRowsView: NSView {
    /// 画面上的一颗：第几排（跨轮连着编号）、第几个
    private struct Spot: Hashable { let row: Int, column: Int }

    private let wheel: CreditsWheel, loc: Localizer
    private let tip = LauncherTooltipAnchor()
    private var rows: [Int: CreditsRowStrip] = [:], spare: [CreditsRowStrip] = []   // 键是 wheel.identity：挪回中间那一轮时只搬位置，不重画
    private var titles: [Int: NSView] = [:], spareTitles: [String: [NSView]] = [:]
    private var laid: (span: Range<Int>, cycle: Int?, width: CGFloat)?
    private var spoken: [Spot: CreditsSpoken] = [:]
    private var tracking: NSTrackingArea?
    private var inside = false, hovered: Spot?

    init(wheel: CreditsWheel, loc: Localizer) {
        self.wheel = wheel; self.loc = loc
        super.init(frame: .zero)
        tip.tracks = false; tip.placement = .above; tip.leading = true; addSubview(tip)
        wheel.changed = { [weak self] in self?.arrange(); self?.follow() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func close() { wheel.changed = nil; hideTip() }

    override var isFlipped: Bool { true }
    override func layout() { super.layout(); arrange() }

    // MARK: 摆放

    private func arrange() {
        guard bounds.width > 0, !wheel.rows.isEmpty else { return }
        if let laid, laid.span == wheel.span, laid.cycle == wheel.cycle, laid.width == bounds.width { return }
        let resized = laid?.width != bounds.width
        laid = (wheel.span, wheel.cycle, bounds.width)
        let shown = Set(wheel.span.map(wheel.identity))
        for (key, row) in rows where !shown.contains(key) { rows[key] = nil; row.isHidden = true; spare.append(row) }
        for (key, title) in titles where !shown.contains(key) {
            titles[key] = nil; title.isHidden = true
            if case .title(let name, _) = wheel.rows[key % wheel.rows.count].content { spareTitles[name, default: []].append(title) }
        }
        for index in wheel.span {
            let key = wheel.identity(index), y = wheel.y(index) + wheel.inset(index)
            switch wheel.rows[index % wheel.rows.count].content {
            case .title(let name, let count):
                let title = titles[key] ?? spareTitles[name]?.popLast() ?? makeTitle(name, count)
                titles[key] = title; title.isHidden = false
                title.frame = CGRect(x: LauncherTheme.Space.page, y: y, width: title.fittingSize.width, height: title.fittingSize.height)
            case .people(let people):
                let row = rows[key] ?? spare.popLast() ?? makeRow()
                rows[key] = row; row.isHidden = false
                row.frame = CGRect(x: 0, y: y, width: bounds.width, height: CreditsName.height)
                if resized || row.people != people { row.people = people }
            }
        }
        let reachable = Set(spots.map(\.0))
        spoken = spoken.filter { reachable.contains($0.key) }
        light()
    }
    /// 鼠标指着的那一格亮起来：浅底无边框，不误导成可点击按钮
    private func light() {
        for index in wheel.span {
            rows[wheel.identity(index)]?.lit = hovered.map { $0.row == index ? [$0.column] : [] } ?? []
        }
    }

    /// 旁白读得到的名字：由上到下、由左到右。同一个人在别的一轮里的不算
    private var spots: [(Spot, CreditsPerson)] {
        wheel.span.flatMap { index -> [(Spot, CreditsPerson)] in
            guard wheel.cycle.map({ $0 == index / wheel.rows.count }) ?? true, case .people(let people) = wheel.rows[index % wheel.rows.count].content else { return [] }
            return people.enumerated().map { (Spot(row: index, column: $0.offset), $0.element) }
        }
    }
    /// 一格多宽：窗口窄到排不下四格时一起收窄
    fileprivate static func cell(_ width: CGFloat) -> CGFloat {
        let columns = CGFloat(CreditsWheel.columns), room = width - 2 * (LauncherTheme.Space.page - CreditsName.inset) - (columns - 1) * CreditsName.gap
        return min(CreditsName.width, (room / columns).rounded(.down))
    }
    fileprivate static func x(_ column: Int, _ width: CGFloat) -> CGFloat { LauncherTheme.Space.page - CreditsName.inset + (cell(width) + CreditsName.gap) * CGFloat(column) }
    private func rect(_ spot: Spot) -> CGRect {
        CGRect(x: Self.x(spot.column, bounds.width), y: wheel.y(spot.row) + wheel.inset(spot.row), width: Self.cell(bounds.width), height: CreditsName.height)
    }
    private func person(_ spot: Spot) -> CreditsPerson? {
        if case .people(let people) = wheel.rows[spot.row % wheel.rows.count].content, people.indices.contains(spot.column) { people[spot.column] } else { nil }
    }
    private func spot(at point: CGPoint) -> Spot? {
        wheel.span.lazy.flatMap { row in (0 ..< CreditsWheel.columns).lazy.map { Spot(row: row, column: $0) } }.first { person($0) != nil && rect($0).contains(point) }
    }
    private func makeRow() -> CreditsRowStrip { let row = CreditsRowStrip(); addSubview(row, positioned: .below, relativeTo: tip); return row }
    private func makeTitle(_ key: String, _ count: Int) -> NSView {
        let title = NSHostingView(rootView: CreditsTitle(key: key, count: count).environmentObject(loc).environment(\.colorScheme, .dark))
        addSubview(title, positioned: .below, relativeTo: tip); return title
    }

    // MARK: 鼠标

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { inside = true; hover(spot(at: convert(event.locationInWindow, from: nil))) }
    override func mouseMoved(with event: NSEvent) { inside = true; hover(spot(at: convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { inside = false; hover(nil) }
    /// `scrolling`：指针没动，是名单滚过来的：不出名字气泡；鼠标再动一下才算指着他
    private func hover(_ spot: Spot?, scrolling: Bool = false) {
        let person = scrolling ? nil : spot.flatMap(person)?.id
        guard spot != hovered || !scrolling && person != wheel.hovered else { return }
        hovered = spot; wheel.hovered = person; light()
        if let spot, !scrolling { showTip(spot) } else { hideTip() }
    }
    /// 名单动了：刷新鼠标所在格的高亮
    private func follow() {
        if inside, let window { hover(spot(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)), scrolling: true) }
    }
    /// 悬停在名字上：显示 name 与 username（两行）；没有另设名字时只显示 username
    private func showTip(_ spot: Spot) {
        hideTip()
        guard let p = person(spot) else { return }
        let hasSeparateName = !p.login.isEmpty && p.name.caseInsensitiveCompare(p.login) != .orderedSame
        tip.text = hasSeparateName ? "\(p.name)\n\(p.login)" : (p.login.isEmpty ? p.name : p.login)
        tip.frame = rect(spot); tip.presenter?.show(for: tip)
    }
    private func hideTip() { tip.presenter?.dismiss(for: tip) }

    // MARK: 旁白

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        let heads = wheel.span.filter { wheel.cycle == nil || wheel.cycle == $0 / wheel.rows.count }.compactMap { titles[wheel.identity($0)] }
        return heads + spots.map { spot, person in
            if let known = spoken[spot] { return known }
            let made = CreditsSpoken(); spoken[spot] = made
            made.setAccessibilityParent(self); made.setAccessibilityRole(.staticText); made.setAccessibilityValue(person.name); made.setAccessibilityIdentifier(person.id)
            made.area = { [weak self] in self.flatMap { view in view.window?.convertToScreen(view.convert(view.rect(spot), to: nil)) } ?? .zero }
            return made
        }
    }
}

/// 旁白念到的一个名字
private final class CreditsSpoken: NSAccessibilityElement {
    var area: () -> CGRect = { .zero }
    override func accessibilityFrame() -> NSRect { area() }
}

private struct CreditsTitle: View {
    @EnvironmentObject var loc: Localizer
    let key: String, count: Int
    var body: some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Text(loc.t(key)).font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(LauncherTheme.Colors.secondary)
            LauncherBadge("\(count)", foreground: LauncherTheme.Colors.secondary, border: .clear, font: LauncherTheme.TypeStyle.captionStrong, horizontalPadding: 8, height: 18)
        }
        .fixedSize().frame(height: 18).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// 一排名字，画成一张图。用现成的图而不是 `draw`：自动滚动每格走不到一点，系统会因为没对齐像素每一格都叫 `draw` 重画
private final class CreditsRowStrip: NSView {
    var people: [CreditsPerson] = [] { didSet { stale() } }
    /// 亮起来的那几格
    var lit: Set<Int> = [] { didSet { if lit != oldValue { stale() } } }
    private var strip: CGImage?
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layerContentsRedrawPolicy = .onSetNeedsDisplay }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { if strip == nil { strip = compose() }; layer?.contentsScale = Self.scale; layer?.contents = strip }
    func stale() { strip = nil; needsDisplay = true }

    private static let scale: CGFloat = 2
    private static let font = Typography.manropeFont(size: 13, weight: .regular) ?? CTFontCreateUIFontForLanguage(.system, 13, nil)!
    private static let plain = NSColor(LauncherTheme.Colors.secondary).cgColor, bright = NSColor(LauncherTheme.Colors.text).cgColor
    private static let fill = NSColor(LauncherTheme.Colors.hover).cgColor
    private static func line(_ text: String, _ color: CGColor) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): color]))
    }
    /// 一格里写得下多宽的字
    private static func room(_ width: CGFloat) -> CGFloat { CreditsRowsView.cell(width) - 2 * CreditsName.inset }
    private static func fits(_ line: CTLine, _ width: CGFloat) -> Bool { CTLineGetTypographicBounds(line, nil, nil, nil) <= Double(room(width)) }
    /// 在这么宽的名单里，名字写不下、尾巴收成了省略号
    static func cuts(_ name: String, _ width: CGFloat) -> Bool { !fits(line(name, plain), width) }

    private func compose() -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let canvas = CGContext(data: nil, width: Int((bounds.width * Self.scale).rounded(.up)), height: Int(bounds.height * Self.scale), bitsPerComponent: 8, bytesPerRow: 0,
                                                                                       space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        canvas.scaleBy(x: Self.scale, y: Self.scale)
        let baseline = (bounds.height - CTFontGetAscent(Self.font) + CTFontGetDescent(Self.font)) / 2
        for (column, person) in people.enumerated() {
            let area = CGRect(x: CreditsRowsView.x(column, bounds.width), y: 0, width: CreditsRowsView.cell(bounds.width), height: bounds.height)
            let color = lit.contains(column) ? Self.bright : Self.plain
            if lit.contains(column) {
                canvas.addPath(CGPath(roundedRect: area, cornerWidth: CreditsName.radius, cornerHeight: CreditsName.radius, transform: nil)); canvas.setFillColor(Self.fill); canvas.fillPath()
            }
            let full = Self.line(person.name, color)
            let shown = Self.fits(full, bounds.width) ? full : CTLineCreateTruncatedLine(full, Double(Self.room(bounds.width)), .end, Self.line("…", color)) ?? full
            canvas.textPosition = CGPoint(x: area.minX + CreditsName.inset, y: baseline)
            CTLineDraw(shown, canvas)
        }
        return canvas.makeImage()
    }
}
