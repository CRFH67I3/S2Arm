// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import NXLauncher
import AppKit
import SwiftUI
import ObjectiveC

enum LauncherTooltipPlacement { case automatic, above, below }

extension View {
    /// App-owned timing and appearance, without a second system help bubble.
    /// `shown`：鼠标之外的时候也显示（手柄焦点停在上面、点了一下）；`note`：整段是说明句（ⓘ），不是「名称 + 说明」
    func launcherTooltip(_ text: String, placement: LauncherTooltipPlacement = .automatic, shown: Bool = false, note: Bool = false, content: LauncherTipContent? = nil) -> some View {
        background(LauncherTooltipTracking(text: text, placement: placement, shown: shown, note: note, content: content)).accessibilityHint(Text(text))
    }
}

/// ⓘ 里要对照着看的说明：标题（右边可带一个值）、一句用途、几列左右对照、线下一句收尾。`answers`：左问右答，答案加重、用途在线上面；否则是「名目 → 内容」两栏
struct LauncherTipContent {
    var title = "", value = "", lead = "", foot = ""
    var rows: [(String, String)] = []
    var answers = false
    /// 一题一段：题目粗体在上、说明在下，段间一条线
    var topics = false
    /// 收尾和上面的对照列之间画线
    var footRule = true
    /// 说明句前面加上标题。每行都是「名目：内容」（开着 / 关着）时排成左右两栏，折行也对得齐
    init(title: String, note: String) {
        self.title = title
        let lines = note.split(separator: "\n").map(String.init)
        let pairs = lines.compactMap { line -> (String, String)? in
            guard let cut = line.firstIndex(where: { "：:".contains($0) }), line.distance(from: line.startIndex, to: cut) <= 14 else { return nil }
            return (line[..<cut].trimmingCharacters(in: .whitespaces), line[line.index(after: cut)...].trimmingCharacters(in: .whitespaces))
        }
        if pairs.count > 1, pairs.count == lines.count { rows = pairs } else { lead = note }
    }
    init(title: String = "", value: String = "", lead: String = "", foot: String = "", rows: [(String, String)] = [], answers: Bool = false, topics: Bool = false) {
        self.title = title; self.value = value; self.lead = lead; self.foot = foot; self.rows = rows; self.answers = answers; self.topics = topics
    }
    /// 旁白读的整段
    var text: String {
        ([value.isEmpty ? title : title + " " + value, lead] + rows.map { $0.0 + " " + $0.1 } + [foot]).filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

struct LauncherTipView: View {
    let content: LauncherTipContent
    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            if !content.title.isEmpty { VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.large) {
                    Text(content.title).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.text)
                    Spacer(minLength: 0)
                    if !content.value.isEmpty { Text(content.value).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary) }
                }
                if !content.lead.isEmpty { Text(content.lead).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.text).lineSpacing(LauncherTheme.Space.xSmall) }
            } }
            if content.topics { topics } else if content.answers { rule; answers } else if !content.rows.isEmpty { fields }
            if !content.foot.isEmpty {
                if content.footRule { rule }
                Text(content.foot).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineSpacing(LauncherTheme.Space.xSmall)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
    private var rule: some View { Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1) }
    private func question(_ s: String) -> some View { Text(s).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary) }
    private func answer(_ s: String) -> some View { Text(s).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.text) }
    /// 有一题左右放不下，整组一起改成上下排
    private var answers: some View {
        ViewThatFits(in: .horizontal) {
            VStack(spacing: LauncherTheme.Space.small) {
                ForEach(content.rows.indices, id: \.self) { i in
                    HStack(spacing: LauncherTheme.Space.large) { question(content.rows[i].0).lineLimit(1).fixedSize(); Spacer(minLength: 0); answer(content.rows[i].1).lineLimit(1).fixedSize() }
                }
            }
            VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                ForEach(content.rows.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 2) { question(content.rows[i].0); answer(content.rows[i].1) }
                }
            }
        }
    }
    private var topics: some View {
        ForEach(content.rows.indices, id: \.self) { i in
            if i > 0 { rule.padding(.vertical, LauncherTheme.Space.xSmall) }
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(content.rows[i].0).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.text)
                paragraphs(content.rows[i].1)
            }
        }
    }
    /// 一行一段；「· 」开头的排成条列（折行对齐文字），条列前那句是小标
    private func paragraphs(_ text: String) -> some View {
        let lines = text.split(separator: "\n").map(String.init)
        func item(_ i: Int) -> Bool { lines.indices.contains(i) && lines[i].hasPrefix("· ") }
        return ForEach(lines.indices, id: \.self) { i in
            let heading = !item(i) && item(i + 1)
            HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.small) {
                if item(i) { Text("•") }
                Text(item(i) ? String(lines[i].dropFirst(2)) : lines[i]).lineSpacing(LauncherTheme.Space.xSmall)
            }
            .font(LauncherTheme.TypeStyle.caption)
            .foregroundStyle(heading ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
            .padding(.top, heading && i > 0 ? LauncherTheme.Space.small : 0)
        }
    }
    private var fields: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: LauncherTheme.Space.large, verticalSpacing: LauncherTheme.Space.small) {
            ForEach(content.rows.indices, id: \.self) { i in
                GridRow {
                    Text(content.rows[i].0).foregroundStyle(LauncherTheme.Colors.secondary)
                    Text(content.rows[i].1).foregroundStyle(LauncherTheme.Colors.text)
                }
            }
        }
        .font(LauncherTheme.TypeStyle.caption)
    }
}

/// 标题旁的 ⓘ（和标题的间距一律 Space.info，图标和小标题的字一样高）：补充说明平时收起来，鼠标指到、手柄焦点停上去或点一下才显示
struct LauncherInfoTip: View {
    let text: String
    let id: String
    /// 第一行是标题（推荐理由）；平常整段都是说明句
    var titled = false
    var content: LauncherTipContent?
    var placement: LauncherTooltipPlacement = .automatic
    @Environment(\.padControls) private var padControls
    @State private var hovered = false
    @State private var focused = false
    @State private var clicked = false

    var body: some View {
        Button { clicked.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold))
                .foregroundStyle(hovered || focused ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .controllerButtonStyle(.launcherInfoGlyph)   // 点按范围比图标大，框收紧一点，不贴着旁边的字
        .onHover { hovered = $0; if !$0 { clicked = false } }
        .launcherTooltip(text, placement: placement, shown: focused || clicked, note: !titled, content: content)
        .background { if let navigation = padControls as? LauncherPadNavigation { TooltipFocusWatch(navigation: navigation, id: id, focused: $focused) } }
        .accessibilityLabel(text).controllerID(id)
    }
}

private struct TooltipFocusWatch: View {
    @ObservedObject var navigation: LauncherPadNavigation
    let id: String
    @Binding var focused: Bool
    var body: some View {
        let on = navigation.visible && navigation.focusedID == id
        Color.clear.onAppear { focused = on }.onChange(of: on) { focused = $0 }
    }
}

/// 按钮的说明：鼠标停上去、手柄焦点停在 `id` 上都显示
struct LauncherFocusTooltip: ViewModifier {
    let text: String
    let id: String
    @Environment(\.padControls) private var padControls
    @State private var focused = false
    func body(content: Content) -> some View {
        content.launcherTooltip(text, placement: .above, shown: focused && !text.isEmpty)
            .background { if let navigation = padControls as? LauncherPadNavigation { TooltipFocusWatch(navigation: navigation, id: id, focused: $focused) } }
    }
}

private struct LauncherTooltipTracking: NSViewRepresentable {
    let text: String
    let placement: LauncherTooltipPlacement
    let shown: Bool
    let note: Bool
    let content: LauncherTipContent?
    func makeNSView(context: Context) -> LauncherTooltipAnchor { LauncherTooltipAnchor() }
    func updateNSView(_ view: LauncherTooltipAnchor, context: Context) {
        view.text = text; view.placement = placement; view.note = note; view.content = content
        view.presenter?.refresh(for: view)
        guard view.shown != shown else { return }
        view.shown = shown
        // 等排版和面板变高变矮走完再按它的位置画：正在变大小时弹出来会停在旧位置，盖住 ⓘ
        DispatchQueue.main.asyncAfter(deadline: .now() + (shown ? LauncherTooltipPresenter.settle : 0)) { [weak view, shown] in
            guard let view, view.shown == shown else { return }
            if shown { view.presenter?.show(for: view) } else { view.presenter?.dismiss(for: view) }
        }
    }
    static func dismantleNSView(_ view: LauncherTooltipAnchor, coordinator: ()) { view.presenter?.dismiss(for: view) }
}

/// A noninteractive background tracks the same bounds as the original SwiftUI button.
final class LauncherTooltipAnchor: NSView {
    var text = ""
    var placement = LauncherTooltipPlacement.automatic
    /// 左缘和控件对齐，不置中：一格比字宽很多时，提示才贴着字
    var leading = false
    var shown = false
    var note = false
    var content: LauncherTipContent?
    /// false = 别人决定什么时候出（一面名字墙共用一个），自己不看鼠标
    var tracks = true
    weak var presenter: LauncherTooltipPresenter?
    private var tracking: NSTrackingArea?
    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("launcher.tooltip.anchor")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func isAccessibilityElement() -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }; tracking = nil
        guard tracks else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        presenter?.dismiss(for: self)
        super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        presenter = window.map(LauncherTooltipPresenter.forWindow)
    }
    override func mouseEntered(with event: NSEvent) { presenter?.show(for: self) }
    override func mouseExited(with event: NSEvent) { presenter?.dismiss(for: self) }
}

/// Each window owns one presenter: a late exit from the old icon cannot dismiss the new tip.
final class LauncherTooltipPresenter {
    private static var associationKey: UInt8 = 0
    static func forWindow(_ window: NSWindow) -> LauncherTooltipPresenter {
        if let presenter = objc_getAssociatedObject(window, &associationKey) as? LauncherTooltipPresenter { return presenter }
        let presenter = LauncherTooltipPresenter()
        objc_setAssociatedObject(window, &associationKey, presenter, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return presenter
    }
    /// 弹出面板变高变矮的动画走完要多久
    static let settle = 0.2
    private weak var source: LauncherTooltipAnchor?
    private var panel: NSPanel?
    private var observers: [NSObjectProtocol] = []
    private var clickMonitor: Any?

    func show(for anchor: LauncherTooltipAnchor) {
        dismiss()
        guard let window = anchor.window, LauncherWindowPresenter.current.isShown(window), !anchor.isHiddenOrHasHiddenAncestor,
              !anchor.visibleRect.isEmpty, !anchor.text.isEmpty else { return }
        source = anchor
        func observe(_ name: Notification.Name, object: AnyObject) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in self?.dismiss() })
        }
        for name in [NSWindow.willCloseNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didMoveNotification] { observe(name, object: window) }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self, weak anchor] _ in
            self?.dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) {   // 焦点还停在上面：窗口定下来后按新位置再出
                if let self, let anchor, anchor.shown, self.source == nil { self.show(for: anchor) }
            }
        })
        observe(NSApplication.didResignActiveNotification, object: NSApplication.shared)
        if let clip = anchor.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            observe(NSView.boundsDidChangeNotification, object: clip)
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            self?.dismiss(); return event
        }
        present(anchor, in: window)
    }

    func refresh(for anchor: LauncherTooltipAnchor) {
        guard source === anchor else { return }
        guard let window = anchor.window, !anchor.isHiddenOrHasHiddenAncestor, !anchor.text.isEmpty else { dismiss(); return }
        present(anchor, in: window)
    }

    func dismiss(for anchor: LauncherTooltipAnchor? = nil) {
        if let anchor, source !== anchor { return }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }; clickMonitor = nil
        if let panel { if let parent = panel.parent { LauncherWindowPresenter.current.detach(panel, parent) }; LauncherWindowPresenter.current.orderOut(panel) }
        source = nil
    }

    private func present(_ anchor: LauncherTooltipAnchor, in owner: NSWindow) {
        let anchorFrame = owner.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = owner.screen?.visibleFrame ?? owner.frame
        let available = owner.frame.intersection(screen).insetBy(dx: 8, dy: 8)
        guard available.width > 32, available.height > 32 else { dismiss(); return }
        let bubble = LauncherTooltipBubble(text: anchor.text, maxWidth: min(anchor.content == nil ? 320 : 372, available.width), note: anchor.note, content: anchor.content)
        let layout = LauncherTooltipLayout(anchor: anchorFrame, size: bubble.frame.size, available: available, preferred: anchor.placement, leading: anchor.leading)
        bubble.above = layout.above; bubble.arrowX = layout.arrowX
        let tip: NSPanel
        if let panel { tip = panel }
        else {
            tip = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            tip.identifier = NSUserInterfaceItemIdentifier("launcher.tooltip")
            tip.isReleasedWhenClosed = false; tip.backgroundColor = .clear; tip.isOpaque = false
            tip.hasShadow = true; tip.ignoresMouseEvents = true; tip.hidesOnDeactivate = true
            tip.animationBehavior = .none; tip.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
            panel = tip
        }
        tip.contentView = bubble
        tip.setFrame(layout.frame, display: true)
        // 弹出面板（NSPopover）自己管窗口大小，不往它上面挂子窗口，只排在它前面
        if owner.className.contains("Popover") { tip.level = NSWindow.Level(rawValue: owner.level.rawValue + 1) }
        else if tip.parent !== owner { LauncherWindowPresenter.current.attach(tip, owner) }
        LauncherWindowPresenter.current.orderFront(tip); tip.invalidateShadow()
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        panel?.orderOut(nil)
    }
}

struct LauncherTooltipLayout {
    let frame: CGRect
    let above: Bool
    let arrowX: CGFloat
    init(anchor: CGRect, size: CGSize, available: CGRect, preferred: LauncherTooltipPlacement, leading: Bool = false) {
        let prefersAbove = preferred == .above || (preferred == .automatic && anchor.midY < available.midY)
        let aboveY = anchor.maxY + 6, belowY = anchor.minY - size.height - 6
        let aboveFits = aboveY + size.height <= available.maxY, belowFits = belowY >= available.minY
        above = prefersAbove ? (aboveFits || !belowFits) : (!belowFits && aboveFits)
        let x = max(available.minX, min(leading ? anchor.minX : anchor.midX - size.width / 2, available.maxX - size.width))
        let y = max(available.minY, min(above ? aboveY : belowY, available.maxY - size.height))
        frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        let arrowInset = min(size.width / 2, LauncherTheme.Radius.control + 10)
        arrowX = max(arrowInset, min(anchor.midX - x, size.width - arrowInset))
    }
}

/// One silhouette joins the capsule and its softly curved pointer. Frosted like the menus, with a thin rim.
final class LauncherTooltipBubble: NSView {
    var above = true { didSet { reshape(); layoutLabel() } }
    var arrowX: CGFloat = 0 { didSet { reshape() } }
    private let glass = NSVisualEffectView()
    private let rim = Rim()
    private let label: NSTextField
    private var host: NSView?
    init(text: String, maxWidth: CGFloat, note: Bool = false, content: LauncherTipContent? = nil) {
        // 名称：第一行加重，换行后面的是说明，小一号、淡一些。说明句（ⓘ）：全部同一个样子，一句一段。只有一行才居中，折行就靠左
        let parts = note ? [text] : text.split(separator: "\n", maxSplits: 1).map(String.init)
        func style(_ size: CGFloat, _ weight: NSFont.Weight, _ color: Color, _ alignment: NSTextAlignment) -> [NSAttributedString.Key: Any] {
            let lines = NSMutableParagraphStyle(); lines.lineSpacing = 3; lines.paragraphSpacing = 4; lines.alignment = alignment
            return [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor(color), .paragraphStyle: lines]
        }
        func styled(_ alignment: NSTextAlignment) -> NSAttributedString {
            let whole = NSMutableAttributedString(string: parts.first ?? "", attributes: note ? style(12, .regular, LauncherTheme.Colors.text, alignment)
                                                  : style(13, parts.count > 1 ? .semibold : .medium, LauncherTheme.Colors.text, alignment))
            if parts.count > 1 { whole.append(NSAttributedString(string: "\n" + parts[1], attributes: style(12, .regular, LauncherTheme.Colors.secondary, alignment))) }
            return whole
        }
        let label = NSTextField(labelWithString: "")
        self.label = label
        label.textColor = .white; label.attributedStringValue = styled(.left)
        label.maximumNumberOfLines = 0   // 长译文也整段显示，不截
        label.lineBreakMode = .byWordWrapping
        if let content {
            // 说明有多宽气泡就多宽，长了才在上限折行；一问一答的左右对照固定宽
            let cap = min(content.answers ? 306 : 340, maxWidth - 32)
            let ideal = content.answers ? cap : ceil(NSHostingView(rootView: LauncherTipView(content: content).fixedSize()).fittingSize.width)
            let host = NSHostingView(rootView: LauncherTipView(content: content).frame(width: min(ideal, cap)).environment(\.colorScheme, .dark))
            let inner = host.fittingSize
            super.init(frame: CGRect(x: 0, y: 0, width: ceil(inner.width) + 32, height: ceil(inner.height) + 32 + 7))
            self.host = host; addGlass(); addSubview(host); layoutLabel()
            return
        }
        // 直接问文字格子要多大：它自己带边距，按字形量会差一两点，短短两个字也折成两行
        func measure(_ width: CGFloat) -> CGSize { label.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: 10_000)) ?? .zero }
        var room = maxWidth - 24
        var measured = measure(room)
        let single = measured.height < 24
        if single {
            label.attributedStringValue = styled(.center)
            measured = measure(room); measured.width += 4   // 居中的格子要多留一点，不然最后一个字会折到下一行去
        } else if note || !text.contains("\n") {   // 说明句折成几行：收窄到行数快要变多为止，各行差不多长，最后一行不剩一个字
            while room > 120, measure(room - 8).height <= measured.height { room -= 8 }
            measured = CGSize(width: room, height: measured.height)
        }
        let size = CGSize(width: min(maxWidth, max(56, ceil(measured.width) + 24)), height: max(30, ceil(measured.height) + (single ? 16 : 20)) + 7)
        super.init(frame: CGRect(origin: .zero, size: size))
        addGlass(); addSubview(label); layoutLabel()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private func layoutLabel() {
        if let host { host.frame = CGRect(x: 16, y: (above ? 7 : 0) + 16, width: bounds.width - 32, height: bounds.height - 7 - 32); return }
        let body = bounds.height - 7, text = min(body, label.sizeThatFits(CGSize(width: bounds.width - 24, height: .greatestFiniteMagnitude)).height)
        label.frame = CGRect(x: 12, y: (above ? 7 : 0) + (body - text) / 2, width: bounds.width - 24, height: text)
    }
    /// 胶囊和尖角连成的一圈
    private var outline: CGPath {
        let body = CGRect(x: 0, y: above ? 7 : 0, width: bounds.width, height: bounds.height - 7).insetBy(dx: 0.5, dy: 0.5)
        let shape = CGMutablePath()
        shape.addRoundedRect(in: body, cornerWidth: LauncherTheme.Radius.control, cornerHeight: LauncherTheme.Radius.control)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: arrowX + x, y: above ? y : bounds.height - y) }
        let pointer = CGMutablePath()
        pointer.move(to: point(-10, 9))
        pointer.addCurve(to: point(-2, 1.5), control1: point(-6, 9), control2: point(-4, 3))
        pointer.addCurve(to: point(2, 1.5), control1: point(-0.7, 0.2), control2: point(0.7, 0.2))
        pointer.addCurve(to: point(10, 9), control1: point(4, 3), control2: point(6, 9))
        pointer.closeSubpath()
        return shape.union(pointer)
    }
    /// 提示是单独一个窗口：毛玻璃要取窗口后面的画面，形状靠遮罩裁
    private func addGlass() {
        glass.material = .hudWindow; glass.blendingMode = .behindWindow; glass.state = .active
        glass.appearance = NSAppearance(named: .darkAqua)
        for view in [glass, rim] as [NSView] { view.frame = bounds; view.autoresizingMask = [.width, .height]; addSubview(view) }
        reshape()
    }
    private func reshape() {
        let path = outline
        glass.maskImage = NSImage(size: bounds.size, flipped: false) { _ in
            guard let canvas = NSGraphicsContext.current?.cgContext else { return false }
            canvas.addPath(path); canvas.fillPath(); return true
        }
        rim.path = path
    }

    /// 毛玻璃上面压一层淡淡的底色（后面是亮的封面时字也看得清），再描一圈细边
    private final class Rim: NSView {
        var path: CGPath? { didSet { needsDisplay = true } }
        override func draw(_ dirtyRect: NSRect) {
            guard let path, let canvas = NSGraphicsContext.current?.cgContext else { return }
            canvas.addPath(path); canvas.setFillColor(NSColor(LauncherPalette.background).withAlphaComponent(0.15).cgColor); canvas.fillPath()
            canvas.addPath(path); canvas.setStrokeColor(NSColor(LauncherTheme.Colors.border).cgColor); canvas.setLineWidth(1); canvas.strokePath()
        }
    }
}
