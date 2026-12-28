// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 致谢名单的头像墙。滚动时每 48 点换一排，这一格要赶上屏幕刷新：一排是一个视图、一张图，滚出去的那排挪到前面换张图接着用。
//   提示、手指游标、点击、键盘和手柄的焦点整面墙共用一份，按位置算出是哪个头像
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher

struct CreditsRows: View {
    let wheel: CreditsWheel
    let registry: (any PadControlRegistry)?
    let loc: Localizer
    let open: (CreditsPerson) -> Void
    @StateObject private var pointer = CreditsPointer()
    var body: some View { CreditsRowsHost(wheel: wheel, registry: registry, loc: loc, pointer: pointer, open: open).modifier(CreditsCursor(pointer: pointer)) }
}

/// 鼠标是不是正指着一个头像
@MainActor private final class CreditsPointer: ObservableObject { @Published var over = false }
private struct CreditsCursor: ViewModifier {
    @ObservedObject var pointer: CreditsPointer
    func body(content: Content) -> some View { content.launcherHandCursor(pointer.over) }
}

private struct CreditsRowsHost: NSViewRepresentable {
    let wheel: CreditsWheel
    let registry: (any PadControlRegistry)?
    let loc: Localizer
    let pointer: CreditsPointer
    let open: (CreditsPerson) -> Void
    func makeNSView(context: Context) -> CreditsRowsView { CreditsRowsView(wheel: wheel, registry: registry, loc: loc) { [pointer] in if pointer.over != $0 { pointer.over = $0 } } }
    func updateNSView(_ view: CreditsRowsView, context: Context) { view.open = open }
    static func dismantleNSView(_ view: CreditsRowsView, coordinator: ()) { view.close() }
}

final class CreditsRowsView: NSView {
    /// 画面上的一颗：第几排（跨轮连着编号）、第几个
    private struct Spot: Hashable { let row: Int, column: Int }

    var open: (CreditsPerson) -> Void = { _ in }
    private let wheel: CreditsWheel, loc: Localizer, point: (Bool) -> Void
    private weak var registry: (any PadControlRegistry)?
    private let token = UUID(), faces: CreditsFaces, tip = LauncherTooltipAnchor()
    private var rows: [Int: CreditsRowStrip] = [:], spare: [CreditsRowStrip] = []   // 键是 wheel.identity：挪回中间那一轮时只搬位置，不重画
    private var titles: [Int: NSView] = [:], spareTitles: [String: [NSView]] = [:]
    private var laid: (span: Range<Int>, cycle: Int?, width: CGFloat)?
    private var controls: [PadControl] = []
    private var spoken: [Spot: CreditsSpoken] = [:]
    private var tracking: NSTrackingArea?
    private var inside = false, hovered: Spot?, pressed: Spot?, typed: Spot?, focused: String?
    private var ring: NSView?
    private var later: DispatchWorkItem?

    init(wheel: CreditsWheel, registry: (any PadControlRegistry)?, loc: Localizer, point: @escaping (Bool) -> Void) {
        self.wheel = wheel; self.registry = registry; self.loc = loc; self.point = point
        faces = CreditsFaces(wheel.rows.flatMap { row -> [CreditsPerson] in if case .people(let people) = row.content { people } else { [] } })
        super.init(frame: .zero)
        tip.tracks = false; tip.placement = .above; addSubview(tip)
        faces.arrived = { [weak self] in self?.rows.values.forEach { if $0.waiting { $0.stale() } } }
        wheel.changed = { [weak self] in self?.arrange(); self?.follow() }
        registry?.registerGroup(token) { [weak self] in self?.controls ?? [] }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func close() { wheel.changed = nil; faces.stop(); later?.cancel(); registry?.removeControl(token) }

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
                row.frame = CGRect(x: 0, y: y, width: bounds.width, height: ContributorAvatar.side)
                if resized || row.people != people { row.people = people }
            }
        }
        controls = spots.map { spot, person in
            PadControl(id: person.id, view: self, area: rect(spot), ringRadius: ContributorAvatar.side / 2 + Self.ringOutset, ringOutset: Self.ringOutset) { [weak self] in self?.open(person) }
        }
        let reachable = Set(spots.map(\.0))
        spoken = spoken.filter { reachable.contains($0.key) }
        if let typed, !reachable.contains(typed) { self.typed = nil; drawRing() }
    }
    private static let ringOutset: CGFloat = 2

    /// 导航和旁白走得到的头像：由上到下、由左到右。同一个人在别的一轮里的不算
    private var spots: [(Spot, CreditsPerson)] {
        wheel.span.flatMap { index -> [(Spot, CreditsPerson)] in
            guard wheel.cycle.map({ $0 == index / wheel.rows.count }) ?? true, case .people(let people) = wheel.rows[index % wheel.rows.count].content else { return [] }
            return people.enumerated().map { (Spot(row: index, column: $0.offset), $0.element) }
        }
    }
    fileprivate static func x(_ column: Int, _ width: CGFloat) -> CGFloat {
        let step = (width - 2 * LauncherTheme.Space.page) / CGFloat(CreditsWheel.columns)
        return ((LauncherTheme.Space.page + step * CGFloat(column) + (step - ContributorAvatar.side) / 2) * 2).rounded() / 2
    }
    private func rect(_ spot: Spot) -> CGRect {
        CGRect(x: Self.x(spot.column, bounds.width), y: wheel.y(spot.row) + wheel.inset(spot.row), width: ContributorAvatar.side, height: ContributorAvatar.side)
    }
    private func person(_ spot: Spot) -> CreditsPerson? {
        if case .people(let people) = wheel.rows[spot.row % wheel.rows.count].content, people.indices.contains(spot.column) { people[spot.column] } else { nil }
    }
    private func spot(at point: CGPoint) -> Spot? {
        for row in wheel.span where person(Spot(row: row, column: 0)) != nil {
            let top = wheel.y(row) + wheel.inset(row)
            guard point.y >= top, point.y < top + ContributorAvatar.side else { continue }
            return (0 ..< CreditsWheel.columns).map { Spot(row: row, column: $0) }.first {
                let area = rect($0); return person($0) != nil && hypot(point.x - area.midX, point.y - area.midY) <= area.width / 2
            }
        }
        return nil
    }
    private func makeRow() -> CreditsRowStrip { let row = CreditsRowStrip(faces: faces); addSubview(row, positioned: .below, relativeTo: tip); return row }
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
    override func mouseDown(with event: NSEvent) { pressed = spot(at: convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        if let pressed, spot(at: convert(event.locationInWindow, from: nil)) == pressed, let person = person(pressed) { open(person) }
    }
    /// `scrolling`：指针没动，是名单滚过来的：不停下来，也不出名字；鼠标再动一下才算指着他
    private func hover(_ spot: Spot?, scrolling: Bool = false) {
        let person = scrolling ? nil : spot.flatMap(person)?.id
        guard spot != hovered || !scrolling && person != wheel.hovered else { return }
        hovered = spot; wheel.hovered = person; point(spot != nil)
        if let spot, !scrolling { showTip(spot, after: 0) } else { hideTip() }
    }
    /// 名单动了，或导航换了位置
    private func follow() {
        if inside, let window { hover(spot(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)), scrolling: true) }
        guard wheel.focused != focused else { return }
        focused = wheel.focused
        if let focused, let spot = spots.first(where: { $0.1.id == focused })?.0 { tip.shown = true; showTip(spot, after: LauncherTooltipPresenter.settle) } else { tip.shown = false; if hovered == nil { hideTip() } }
    }
    private func showTip(_ spot: Spot, after delay: Double) {
        hideTip()
        guard let name = person(spot)?.name else { return }
        let show = DispatchWorkItem { [weak self] in guard let self else { return }; tip.text = name; tip.frame = rect(spot); tip.presenter?.show(for: tip) }
        later = show
        if delay == 0 { show.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: show) }
    }
    private func hideTip() { later?.cancel(); later = nil; tip.presenter?.dismiss(for: tip) }

    // MARK: 键盘（系统的「键盘导航」开着时按 Tab）

    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled && NSApp.currentEvent?.type == .keyDown && !spots.isEmpty }
    override func becomeFirstResponder() -> Bool {
        let visible = spots.map(\.0).filter { visibleRect.contains(rect($0)) }
        type(window?.keyViewSelectionDirection == .selectingPrevious ? visible.last : visible.first)
        return typed != nil
    }
    override func resignFirstResponder() -> Bool { type(nil); return true }
    override func keyDown(with event: NSEvent) {
        let all = spots.map(\.0)
        guard let typed, let at = all.firstIndex(of: typed) else { return super.keyDown(with: event) }
        switch event.charactersIgnoringModifiers {
        case "\t": if at + 1 < all.count { type(all[at + 1]) } else { window?.selectKeyView(following: self) }
        case "\u{19}": if at > 0 { type(all[at - 1]) } else { window?.selectKeyView(preceding: self) }
        case " ": person(typed).map(open)
        default: super.keyDown(with: event)
        }
    }
    private func type(_ spot: Spot?) {
        typed = spot; wheel.typing = spot != nil
        if let spot { scrollToVisible(rect(spot).insetBy(dx: 0, dy: -CreditsWall.fade)) }
        drawRing()
    }
    private func drawRing() {
        ring?.removeFromSuperview(); ring = nil
        guard let typed else { return }
        let reach = LauncherFocusRing.reach
        let view = NSHostingView(rootView: LauncherFocusRing(radius: ContributorAvatar.side / 2 + Self.ringOutset).padding(reach))
        view.frame = rect(typed).insetBy(dx: -Self.ringOutset - reach, dy: -Self.ringOutset - reach)
        addSubview(view); ring = view
    }

    // MARK: 旁白

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        let heads = wheel.span.filter { wheel.cycle == nil || wheel.cycle == $0 / wheel.rows.count }.compactMap { titles[wheel.identity($0)] }
        return heads + spots.map { spot, person in
            if let known = spoken[spot] { return known }
            let made = CreditsSpoken(); spoken[spot] = made
            made.setAccessibilityParent(self); made.setAccessibilityRole(.button); made.setAccessibilityLabel(person.name); made.setAccessibilityIdentifier(person.id)
            made.area = { [weak self] in self.flatMap { view in view.window?.convertToScreen(view.convert(view.rect(spot), to: nil)) } ?? .zero }
            made.press = { [weak self] in self?.open(person) }
            return made
        }
    }
}

/// 旁白念到的一个头像
private final class CreditsSpoken: NSAccessibilityElement {
    var area: () -> CGRect = { .zero }, press: () -> Void = {}
    override func accessibilityFrame() -> NSRect { area() }
    override func accessibilityPerformPress() -> Bool { press(); return true }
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

/// 一排头像，拼成一张图。用现成的图而不是 `draw`：自动滚动每格走不到一点，系统会因为没对齐像素每一格都叫 `draw` 重画
private final class CreditsRowStrip: NSView {
    var people: [CreditsPerson] = [] { didSet { stale() } }
    /// 有头像还没解好，解好了要重拼
    private(set) var waiting = false
    private let faces: CreditsFaces
    private var strip: CGImage?
    init(faces: CreditsFaces) { self.faces = faces; super.init(frame: .zero); wantsLayer = true; layerContentsRedrawPolicy = .onSetNeedsDisplay }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { if strip == nil { strip = compose() }; layer?.contentsScale = Self.scale; layer?.contents = strip }
    func stale() { strip = nil; needsDisplay = true }
    private static let scale: CGFloat = 2
    private func compose() -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let canvas = CGContext(data: nil, width: Int((bounds.width * Self.scale).rounded(.up)), height: Int(bounds.height * Self.scale), bitsPerComponent: 8, bytesPerRow: 0,
                                                                                       space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        waiting = false; canvas.scaleBy(x: Self.scale, y: Self.scale)
        for (column, person) in people.enumerated() {
            let area = CGRect(x: CreditsRowsView.x(column, bounds.width), y: 0, width: ContributorAvatar.side, height: ContributorAvatar.side)
            if let face = faces[person.login] { canvas.draw(face, in: area) }
            else { waiting = true; canvas.setFillColor(NSColor(LauncherTheme.Colors.control).cgColor); canvas.fillEllipse(in: area) }
        }
        return canvas.makeImage()
    }
}

/// 名单上所有人的圆标（首字母），先画好。开头那几排当场画，打开时不会先看到空圆；其余分批画，中间让出主线程
@MainActor final class CreditsFaces {
    var arrived: (() -> Void)?
    private var images: [String: CGImage] = [:]
    private var work: Task<Void, Never>?
    private static let first = 8 * CreditsWheel.columns, batch = 2 * CreditsWheel.columns

    init(_ people: [CreditsPerson]) {
        for person in people.prefix(Self.first) { images[person.login] = Self.letter(person) }
        let rest = Array(people.dropFirst(Self.first))
        work = Task { [weak self] in
            for start in stride(from: 0, to: rest.count, by: Self.batch) {
                guard let self, !Task.isCancelled else { return }
                for person in rest[start ..< min(start + Self.batch, rest.count)] {
                    images[person.login] = Self.letter(person)
                    await Task.yield()
                }
                arrived?()
            }
        }
    }
    func stop() { work?.cancel() }
    subscript(_ login: String) -> CGImage? { images[login] }

    /// 首字母，画法同 `ContributorAvatar`
    private static func letter(_ person: CreditsPerson) -> CGImage? {
        let renderer = ImageRenderer(content: ContributorAvatar(login: person.login, name: person.name)); renderer.scale = 2
        return renderer.cgImage
    }
}
