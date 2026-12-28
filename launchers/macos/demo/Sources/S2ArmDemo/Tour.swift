// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
@testable import NXLauncher
@testable import NX2AppleUI

/// 每个场景开一次。tour：截主窗口（含弹窗），能滚动的一段一段截到底；walk：用手柄方向键走一遍，列出走不到的控件
@MainActor enum Tour {
    static func run(_ folder: String, only: [String], walking: Bool) async {
        let report = Report(folder)
        for (i, s) in Report.mine(Scenarios.all, only: only) {
            let from = Date(); Stage.shared.open(s)
            repeat { try? await Task.sleep(for: .milliseconds(50)) } while Stage.shared.opening && Date().timeIntervalSince(from) < 40
            let ms = Int(Date().timeIntervalSince(from) * 1000), stuck = Stage.shared.opening ? "超过 40 秒" : Stage.shared.problem
            try? await Task.sleep(for: .milliseconds(1100))
            if walking {
                let missed = stuck.isEmpty ? await walk() : stuck
                report.add(missed, s.id, s.title); continue
            }
            let name = String(format: "%03d-%@", i, s.id)
            shoot(report.folder.appendingPathComponent(name + ".png"))
            var page = 2
            while page < 12, await scrollDown() { shoot(report.folder.appendingPathComponent(name + "~\(page).png")); page += 1 }
            report.add(stuck, s.id, s.title, "\(ms)ms")
        }
        exit(0)
    }
    /// 每个都走得到就回空字串
    static func walk() async -> String {
        func find(_ v: NSView) -> LauncherPadNavigation? { (v as? LauncherPadHost.Host)?.navigation ?? v.subviews.lazy.compactMap(find).first }
        guard let w = Stage.shared.window, let nav = w.contentView.flatMap(find), let top = nav.activeWindow else { return "没有导航" }
        func all() -> Set<String> {
            Set(nav.registrationReport(in: top).split(separator: "\n").filter { $0.contains(" enabled=true") && $0.contains("shortcutOnly=false") && $0.contains("hidden=false") }.compactMap { $0.components(separatedBy: " scope=").first })
        }
        nav.handle(.down); nav.handle(.up)
        // 正在写入、面板是空的：没有能按的控件，本来就没有焦点
        guard let first = nav.focusedID else { return all().isEmpty ? "" : "没有焦点" }
        var seen: Set<String> = [first], queue = [first]
        while let id = queue.popLast(), seen.count < 90 {
            for way in [LauncherPadAction.up, .down, .left, .right] {
                nav.focus(id); nav.handle(way); try? await Task.sleep(for: .milliseconds(way == .up || way == .down ? 90 : 10))
                if nav.activeWindow === top, let now = nav.focusedID, seen.insert(now).inserted { queue.append(now) }
            }
        }
        // 菜单打开时焦点只留在菜单里，后面那一页走不到是对的
        let menu = first.hasPrefix("dropdown."), want = all().filter { !menu || $0.hasPrefix("dropdown.") }
        let left = want.subtracting(seen).filter { !$0.hasPrefix("card.") && !$0.hasPrefix("credits.") }.sorted()
        return left.isEmpty ? "" : "从 \(first) 走到 \(seen.count)／\(want.count)，走不到：" + left.joined(separator: "、")
    }
    /// 最上层那一页往下滚一段（留一点重叠，才接得起来）；到底了回 false
    static func scrollDown() async -> Bool {
        guard var top = Stage.shared.window else { return false }
        while let n = top.attachedSheet { top = n }
        func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
        let found = (top.contentView.map(all) ?? []).filter { v in !v.isHiddenOrHasHiddenAncestor && v.contentView.bounds.height > 80 && (v.documentView?.frame.height ?? 0) > v.contentView.bounds.height + 8 }
        guard let v = found.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }), let doc = v.documentView else { return false }
        let clip = v.contentView, most = doc.frame.height - clip.bounds.height, now = doc.isFlipped ? clip.bounds.minY : most - clip.bounds.minY
        guard now < most - 4 else { return false }
        let next = min(most, now + clip.bounds.height * 0.75)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: doc.isFlipped ? next : most - next)); v.reflectScrolledClipView(clip)
        try? await Task.sleep(for: .milliseconds(350))
        return true
    }
    /// 只拍自己的窗口（弹窗、小浮窗照位置叠上去），不用屏幕录制权限
    static func shoot(_ url: URL, _ window: NSWindow? = nil) {
        // 窗口后面的模糊截不出来，要看毛玻璃就直接开窗口
        typealias Shot = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let w = window ?? Stage.shared.window, let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return }
        let take = unsafeBitCast(f, to: Shot.self)
        func all(_ w: NSWindow) -> [NSWindow] { [w] + (w.childWindows ?? []).flatMap(all) + (w.attachedSheet.map(all) ?? []) }
        var seen = Set<Int>(); let list = all(w).filter { $0.isVisible && seen.insert($0.windowNumber).inserted }
        let area = list.map(\.frame).reduce(w.frame) { $0.union($1) }, top = NSScreen.screens[0].frame.maxY
        var ids: [UnsafeRawPointer?] = list.reversed().map { UnsafeRawPointer(bitPattern: $0.windowNumber) }
        guard let array = CFArrayCreate(nil, &ids, ids.count, nil),
              let i = take(CGRect(x: area.minX, y: top - area.maxY, width: area.width, height: area.height), array, 1 | 8)?.takeRetainedValue() else { return }
        try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// 自动跑的结果：一行一个，OK 是过、!! 是没过，最后一栏写停在哪。边跑边写，中途崩了也看得到做到哪一个
@MainActor final class Report {
    let folder: URL
    /// 分几份同时跑：第几份 / 共几份（S2A_DEMO_PART）
    private static let part = (ProcessInfo.processInfo.environment["S2A_DEMO_PART"] ?? "0/1").split(separator: "/").compactMap { Int($0) }
    private var lines: [String] = []
    init(_ path: String) {
        folder = URL(fileURLWithPath: path); try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func add(_ problem: String, _ cells: String...) {
        lines.append(([problem.isEmpty ? "OK" : "!!"] + cells + [problem]).joined(separator: "\t"))
        try? (lines.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("part\(Self.part[0]).txt"), atomically: true, encoding: .utf8)
    }
    /// 这一份要做哪些
    static func mine<T: Identifiable>(_ all: [T], only: [String]) -> [(offset: Int, element: T)] where T.ID == String {
        Array(all.enumerated()).filter { only.isEmpty || only.contains($0.element.id) }.enumerated().filter { $0.offset % part[1] == part[0] }.map(\.element)
    }
}
