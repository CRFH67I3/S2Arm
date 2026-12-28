// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 致谢名单的滚动区：像片尾字幕一样自己慢慢往上走，到底空一段接回开头，不断循环。
//   头像墙是 CreditsRows（AppKit，整排重复使用）。名单排成很多轮的高度，只摆画面附近的几排；自己走的时候一直待在中间那一轮，滚轮往上往下都有足够的余地
import SwiftUI
import NXCore
import NXModel
import NXLauncher

/// 一排：分段标题，或最多一排的头像。`y` 从这一轮的开头算起
struct CreditsRow: Equatable {
    enum Content: Equatable { case title(key: String, count: Int), people([CreditsPerson]) }
    var y: CGFloat = 0
    let content: Content
    func holds(_ id: String) -> Bool { if case .people(let people) = content { return people.contains { $0.id == id } } else { return false } }
}

/// 名单上的一个头像：名字、头像用哪个账号的、点了去哪；`id` 是导航用的编号
struct CreditsPerson: Equatable, Identifiable {
    let id: String, name: String, login: String, link: String
}

/// 量好每一排的位置，管自动滚动：什么时候走、走多快、走到底怎么接回来
@MainActor final class CreditsWheel: ObservableObject {
    static let columns = 13, cycles = 40, home = 20
    /// 走一轮的秒数；刚打开、换到一个头像各停多久；滚动途中隔多久没动静算停手
    static let lap = 120.0, startDelay = 2.0, pauseDelay = 2.0, settle = 0.15
    private static let title: CGFloat = 33, line: CGFloat = 48, avatar = ContributorAvatar.side, sectionGap: CGFloat = 29, top: CGFloat = 20, tail: CGFloat = 40
    /// 画面上下各多摆这么高：方向键要先看得到下一排在哪
    private static let margin: CGFloat = 240

    let rows: [CreditsRow]
    let period: CGFloat
    /// 现在摆出来的几排，跨轮连着编号
    private(set) var span: Range<Int>
    /// 方向键只在这一轮里走，走到最后一排就停。nil = 摆出来的都能走到（没停在头像上时，接缝经过不用整批重建）
    private(set) var cycle: Int?
    /// 上缘淡出几成：停在开头时标题是完整的。每一格都会变，单独放，不带着整面名单重算
    let edge = CreditsEdge()

    var moves = true
    /// `typing`：键盘的焦点停在某个头像上
    var asking = false, typing = false
    /// 鼠标自己移到谁身上：停一下再走。滚动带到指针下面的不算
    var hovered: String? { didSet { if hovered != nil, hovered != oldValue { pause() } } }
    /// 滚动了，或摆出来的那几排、能走到的那一轮变了：头像墙照着重摆
    var changed: (() -> Void)?
    /// 导航停在谁身上：换人停一下再走。滚出画面、焦点自己换到旁边的不算
    var focused: String? {
        didSet {
            guard focused != oldValue else { return }
            if focused != nil, oldValue.map(shows) ?? true { pause() }
            if let focused, let index = span.first(where: { rows[$0 % rows.count].holds(focused) && (cycle == nil || $0 / rows.count == cycle) }) { cycle = index / rows.count }
            else if focused == nil { cycle = short ? Self.home : nil; update() }
            changed?()
        }
    }
    private var held: Bool { asking || typing }
    /// 一轮比画面长不了多少：同一个人会同时出现两次
    private var short: Bool { period <= 2000 }

    private weak var scroll: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private var placed = false
    private var position: CGFloat = 0
    private var resume = 0.0, previous = 0.0
    /// 手还在触控板上
    private var gripped = false

    init(_ sections: [(key: String, people: [CreditsPerson])]) {
        var rows: [CreditsRow] = [], y = Self.top
        for section in sections where !section.people.isEmpty {
            if !rows.isEmpty { y += Self.sectionGap - (Self.line - Self.avatar) }
            rows.append(CreditsRow(y: y, content: .title(key: section.key, count: section.people.count))); y += Self.title
            for start in stride(from: 0, to: section.people.count, by: Self.columns) {
                rows.append(CreditsRow(y: y, content: .people(Array(section.people[start ..< min(start + Self.columns, section.people.count)])))); y += Self.line
            }
        }
        self.rows = rows
        period = y - (Self.line - Self.avatar) + Self.tail
        span = Self.home * rows.count ..< Self.home * rows.count + min(rows.count, 16)
        if short { cycle = Self.home }
    }

    var height: CGFloat { period * CGFloat(Self.cycles) }
    func y(_ index: Int) -> CGFloat { rows.isEmpty ? 0 : CGFloat(index / rows.count) * period + (index % rows.count == 0 ? 0 : rows[index % rows.count].y) }
    /// 这一排占到下一排开头；每轮第一排连上面的空白一起算
    func slot(_ index: Int) -> CGFloat { y(index + 1) - y(index) }
    func inset(_ index: Int) -> CGFloat { index % rows.count == 0 ? Self.top : 0 }
    /// 一轮比画面长得多时用轮内的编号：挪回中间那一轮，画面上的头像还是原来那几个，不重建
    func identity(_ index: Int) -> Int { short ? index : index % rows.count }

    func attach(_ view: NSScrollView) {
        guard scroll !== view else { return }
        detach(); scroll = view; placed = false
        view.identifier = .launcherEndlessScroll
        view.contentView.postsBoundsChangedNotifications = true
        view.documentView?.postsFrameChangedNotifications = true
        for (name, object) in [(NSView.boundsDidChangeNotification, view.contentView), (NSView.frameDidChangeNotification, view.documentView)] {
            guard let object else { continue }
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in MainActor.assumeIsolated {
                // 排版途中改位置会撞上 SwiftUI 自己的更新，等这一轮排完
                if name == NSView.frameDidChangeNotification { DispatchQueue.main.async { self?.update() } } else { self?.update() }
            } })
        }
        for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification, NSScrollView.didEndLiveScrollNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.yield(name) } })
        }
        DispatchQueue.main.async { [weak self] in self?.update() }
    }
    /// 滚轮、触控板一动就让开：滚得再慢也不会被自动滚动盖掉。停手就接着走
    private func yield(_ name: Notification.Name) {
        position = scroll?.contentView.bounds.minY ?? position
        if name == NSScrollView.willStartLiveScrollNotification { gripped = true } else if name == NSScrollView.didEndLiveScrollNotification { gripped = false }
        resume = clock + Self.settle
    }
    private func pause() { resume = max(resume, clock + Self.pauseDelay) }
    /// 现在的时刻，不早于上一格报的
    private var clock: Double { max(previous, ProcessInfo.processInfo.systemUptime) }
    /// 这一轮里有头像整排看得见；给了 `id` 就只看那个人
    private func shows(_ id: String) -> Bool { visible { $0.holds(id) } }
    private func visible(_ match: (CreditsRow) -> Bool) -> Bool {
        guard let clip = scroll?.contentView.bounds else { return false }
        return span.contains { index in
            let row = rows[index % rows.count], top = y(index) + inset(index)
            guard cycle == nil || index / rows.count == cycle, case .people = row.content else { return false }
            return top >= clip.minY - 1 && top + Self.avatar <= clip.maxY + 1 && match(row)
        }
    }
    func detach() { for observer in observers { NotificationCenter.default.removeObserver(observer) }; observers = []; scroll = nil; gripped = false }

    private func move(to y: CGFloat) {
        guard let scroll else { return }
        position = y
        scroll.contentView.scroll(to: CGPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func update() {
        guard let clip = scroll?.contentView, let document = scroll?.documentView, !rows.isEmpty, document.frame.height >= height - 1, clip.bounds.height > 0 else { return }
        if !placed { placed = true; resume = ProcessInfo.processInfo.systemUptime + Self.startDelay; move(to: CGFloat(Self.home) * period) }
        let y = clip.bounds.minY, bottom = clip.bounds.maxY + Self.margin
        var first = max(0, Int((y - Self.margin) / period)) * rows.count
        while first + 1 < Self.cycles * rows.count, self.y(first + 1) <= y - Self.margin { first += 1 }
        var end = first + 1
        while end < Self.cycles * rows.count, self.y(end) < bottom { end += 1 }
        if span != first ..< end { span = first ..< end }
        // 导航停在头像上时先守着那一轮；整轮都滚出画面了才换到看得见的那一轮
        if focused == nil ? short : !visible({ _ in true }) {
            let middle = min(Self.cycles - 1, max(0, Int(clip.bounds.midY / period)))
            if cycle != middle { cycle = middle }
        }
        let into = y - (y / period).rounded(.down) * period, shown = min(1, min(into, period - into) / 40)
        if edge.fade != shown { edge.fade = shown }
        changed?()
    }

    /// 每一帧叫一次。位置不是自己上次放的，就是有人在动（右摇杆、方向键）：停手后接着走
    func tick(_ now: Double) {
        defer { previous = now }
        guard placed, let clip = scroll?.contentView else { return }
        let y = clip.bounds.minY
        if held || gripped || abs(y - position) > 0.5 { position = y; resume = max(resume, now + Self.settle) }
        guard moves, now >= resume else { return }
        var next = position + period / Self.lap * min(0.1, max(0, now - previous))
        let back = Self.home - Int((next / period).rounded(.down))
        next += CGFloat(back) * period
        if back != 0, focused != nil, let at = cycle { cycle = at + back }   // 焦点跟着挪回来
        move(to: next)
    }
}

@MainActor final class CreditsEdge: ObservableObject { @Published fileprivate(set) var fade: CGFloat = 0 }

extension NSUserInterfaceItemIdentifier {
    /// 不画滚动条、首尾相接的滚动区：手柄右摇杆照样能滚，方向键走到头就停、不带着画面滚
    static let launcherEndlessScroll = NSUserInterfaceItemIdentifier("launcher.scroll.endless")
}

/// 找到外面的滚动区交给 `CreditsWheel`，再按屏幕刷新率报时
struct CreditsWheelDriver: NSViewRepresentable {
    let wheel: CreditsWheel
    final class Probe: NSView {
        weak var wheel: CreditsWheel?
        private var stop: (() -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop?(); stop = nil
            guard window != nil else { wheel?.detach(); return }
            if let scroll = enclosingScrollView { wheel?.attach(scroll) }
            if #available(macOS 14.0, *) {   // 更旧的系统不自动走，照样能手动滚
                let link = displayLink(target: self, selector: #selector(step)); link.add(to: .main, forMode: .common); stop = { link.invalidate() }
            }
        }
        @objc private func step() { wheel?.tick(ProcessInfo.processInfo.systemUptime) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Probe { let view = Probe(); view.wheel = wheel; return view }
    func updateNSView(_ view: Probe, context: Context) {}
}

struct CreditsWall: View {
    @EnvironmentObject var loc: Localizer
    @Environment(\.padControls) private var padControls
    let wheel: CreditsWheel
    let open: (CreditsPerson) -> Void
    /// 上下缘淡出的那一段
    static let fade: CGFloat = 40

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            CreditsRows(wheel: wheel, registry: padControls, loc: loc, open: open)
                .frame(maxWidth: .infinity).frame(height: wheel.height)
                .background(CreditsWheelDriver(wheel: wheel))
        }
        .mask {
            VStack(spacing: 0) {
                CreditsEdgeFade(edge: wheel.edge).frame(height: Self.fade)
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
            }
        }
        .background {
            if let navigation = padControls as? LauncherPadNavigation {
                Color.clear.onReceive(navigation.$focusedID.combineLatest(navigation.$visible)) { id, visible in
                    wheel.focused = visible && id?.hasPrefix(CreditsSheet.personPrefix) == true ? id : nil
                }
            }
        }
    }
}

private struct CreditsEdgeFade: View {
    @ObservedObject var edge: CreditsEdge
    var body: some View { LinearGradient(colors: [.black.opacity(1 - edge.fade), .black], startPoint: .top, endPoint: .bottom) }
}

/// 圆标：名字的首字母（包里不带任何人的头像图片，名单只有 GitHub 公开的账号名和显示名）
struct ContributorAvatar: View {
    let login: String, name: String
    static func initial(_ name: String, login: String) -> String { String((name.isEmpty ? login : name).prefix(1)).uppercased() }
    static let side: CGFloat = 36
    var body: some View {
        Text(verbatim: Self.initial(name, login: login)).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.secondary)
            .frame(width: Self.side, height: Self.side).background(Circle().fill(LauncherTheme.Colors.control)).accessibilityHidden(true)
    }
}
