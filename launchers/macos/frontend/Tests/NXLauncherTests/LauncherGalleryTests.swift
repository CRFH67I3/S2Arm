// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import XCTest
import LauncherPadBridge
import TestPixels
import NXCore
import NXLauncher
import NXModel
import S2ArmAppleAdapter
@testable import SaveSync
@testable import S2ArmAppleAdapter
@testable import NX2AppleUI

/// 各画面 × 六种语言：控件都在画面里、手柄能走到的都登记上。设了 S2A_SETTINGS_SHOTS 就把每张存成 PNG，和设计稿对照用。
///   S2A_GALLERY_LANGS=zh-Hant,en 只出这几种语言；S2A_GALLERY_ONLY=R05 只出名字以它开头的画面
@MainActor final class LauncherGalleryTests: XCTestCase {
    override func setUp() async throws {
        DriftingGlow.frozenTime = 0
        DriftingGlow.hidden = ProcessInfo.processInfo.environment["S2A_SETTINGS_SHOTS"] == nil   // 存图时照样画背景
    }
    override func tearDown() async throws { DriftingGlow.frozenTime = nil; DriftingGlow.hidden = false }

    private var languages: [Lang] {
        let picked = ProcessInfo.processInfo.environment["S2A_GALLERY_LANGS"]?.split(separator: ",").map(String.init)
        return Lang.all.filter { picked?.contains($0.code) ?? true }
    }

    /// 出一张：真窗口（不上屏）、关动画、深色，等布局稳定后量控件，再存图
    private func show(_ name: String, _ fixture: SettingsFixture, size: CGSize? = nil, act: ((NSWindow) async throws -> Void)? = nil, _ page: () -> AnyView) async throws {
        if let only = ProcessInfo.processInfo.environment["S2A_GALLERY_ONLY"], !name.hasPrefix(only) { return }
        _ = NSApplication.shared
        for language in languages {
            var content = page()
            if let size { content = AnyView(content.frame(width: size.width, height: size.height)) }
            let host = NSHostingView(rootView: content.environmentObject(Localizer(language))
                .environment(\.padControls, fixture.navigation).environment(\.colorScheme, .dark)
                .transaction { $0.disablesAnimations = true; $0.animation = nil })
            host.appearance = NSAppearance(named: .darkAqua)
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: size ?? host.fittingSize),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            UIStage.show(window)
            fixture.navigation.source.controllers = { [] }
            fixture.navigation.attach(window)
            // 按状态等一次（12-26 剖析：原先 4 轮落定各加 30 ms、动作后再加 60 ms，整套图库 760 秒里落定占 399 秒）：
            //   读取都回来了、控件登记与位置连续两次一样，就量；出图逐张对照（整套 1521 张）只差临时目录名与当前时刻
            try await quiet(window, fixture)
            if let act { try await act(window); try await quiet(window, fixture) }
            let bounds = window.convertToScreen(host.bounds).insetBy(dx: -1, dy: -1)
            for target in fixture.navigation.controlTargets(in: window) + fixture.model.gamepad.controlTargets(in: window) {
                XCTAssertTrue(bounds.minX <= target.frame.minX && target.frame.maxX <= bounds.maxX, "\(name)/\(language.code)：控件横向超出画面 \(target.id) \(target.frame) vs \(bounds)")
            }
            // 每个 ⓘ 手柄都要走得到：从别的控件按一下方向键就能停上去
            let targets = fixture.navigation.controlTargets(in: window)
            for tip in targets where tip.id.hasSuffix(".info") {
                XCTAssertTrue(targets.contains { from in
                    from.id != tip.id && [LauncherPadAction.up, .down, .left, .right].contains { action in
                        LauncherPadSpatial.next(from: from.frame, targets: targets.filter { $0.id != from.id }, action: action)?.id == tip.id
                    }
                }, "\(name)/\(language.code)：手柄走不到 \(tip.id)")
            }
            // 整列带行尾按钮的控件：行尾子按钮的焦点框必须落在整列焦点框里面（防止框漏包右侧按钮）
            let byID = Dictionary(targets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for child in targets {
                if let leadID = child.rowLead, let lead = byID[leadID], lead.ringBox != nil {
                    XCTAssertTrue(lead.ringFrame.insetBy(dx: -1, dy: -1).contains(child.ringFrame),
                                  "\(name)/\(language.code)：\(child.id) 超出整列焦点框 \(leadID)（child=\(child.ringFrame) vs lead=\(lead.ringFrame)）")
                }
            }
            let crowded = name.hasPrefix("R11-08") || !DriftingGlow.hidden ? [] : Self.crowdedRings(targets + fixture.model.gamepad.controlTargets(in: window), try XCTUnwrap(TestPixels.render(host)), host, in: window)
            XCTAssertEqual(crowded, [], "\(name)/\(language.code)：选中框压到或贴着旁边的内容")   // R11-08 开着浮层，盖住了下面的控件；存图时画了背景光尘，量不准
            if let output = ProcessInfo.processInfo.environment["S2A_SETTINGS_SHOTS"] {
                let shot = name.contains("-focus") ? try XCTUnwrap(host.superview) : host, bitmap = try XCTUnwrap(TestPixels.render(shot))   // 焦点框盖在内容外面
                // 提示是另一个窗口，照位置叠上去
                if let tip = UIStage.shared.children(of: window).first(where: { $0.identifier?.rawValue == "launcher.tooltip" && UIStage.shared.isShown($0) }), let view = tip.contentView, let over = TestPixels.render(view)?.cgImage,
                   let canvas = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext {
                    let whole = window.convertToScreen(shot.convert(shot.bounds, to: nil)), scale = CGFloat(bitmap.pixelsWide) / whole.width
                    canvas.concatenate(canvas.ctm.inverted())
                    canvas.draw(over, in: CGRect(x: (tip.frame.minX - whole.minX) * scale, y: (tip.frame.minY - whole.minY) * scale, width: tip.frame.width * scale, height: tip.frame.height * scale))
                }
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent("\(name)@\(language.code).png"))
            }
            fixture.navigation.detach()
            window.close()
        }
    }

    /// 量画面前：模型这边没有在读的（游戏库、附带刷新、环境检查）、替身执行器没有没回结局的作业，再等控件落定。
    ///   12-26：原先靠 4 轮落定各加 30 ms 的固定等待碰巧够读取回来；改成一轮后，设置页头一种语言拍到了环境检查的转圈（出图逐张对照查出）
    private func quiet(_ window: NSWindow, _ fixture: SettingsFixture) async throws {
        let m = fixture.model
        //   页面的读取从 .task 发出，机器忙时可能落定之后才到替身：落定前后收到的作业数一样才算发完
        for _ in 0..<50 {
            let sent = fixture.runner.received
            try await waitForUI { !m.loading && m.backgroundReads == 0 && !m.checking && fixture.runner.idle }
            try await settledUI(window, fixture.navigation, m.gamepad)
            if fixture.runner.received == sent, fixture.runner.idle { return }
        }
        XCTFail("页面一直在发新的读取，落不定")
    }

    /// 量框只量看得见的部分（12-29）：贴着框的线在滚动区外（页头线）→ 区外取样不算、不判红；同一条线在滚动区里 → 照样判红（判据没放水）
    func testCrowdedRingsSkipOnlyWhatSpillsPastClip() throws {
        final class Lined: NSView {   // 深底、离框上沿 1.5 点处一条 1 点亮线
            override func draw(_ dirty: NSRect) {
                NSColor(white: 0.1, alpha: 1).setFill(); bounds.fill()
                NSColor.white.setFill(); NSRect(x: 0, y: 66.5, width: bounds.width, height: 1).fill()
            }
        }
        let host = Lined(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let window = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        UIStage.show(window)
        defer { window.close() }
        func screen(_ r: CGRect) -> CGRect { window.convertToScreen(host.convert(r, to: nil)) }
        let own = screen(CGRect(x: 60, y: 40, width: 80, height: 20))   // 框 = 外扩 8×5 点 → 上沿 y 65，亮线在 66.5–67.5
        func target(clipTop: CGFloat) -> LauncherPadTarget {
            LauncherPadTarget(id: "probe.row", frame: own, role: "AXButton", element: host, unclippedFrame: own, clippingFrame: screen(CGRect(x: 0, y: 0, width: 200, height: clipTop)))
        }
        let bitmap = try XCTUnwrap(TestPixels.render(host))
        XCTAssertEqual(Self.crowdedRings([target(clipTop: 100)], bitmap, host, in: window).count, 1, "线在滚动区里、贴着框：要判红")
        XCTAssertEqual(Self.crowdedRings([target(clipTop: 66)], bitmap, host, in: window), [], "线在滚动区外（区上沿 66 点、线在 66.5–67.5）：区外取样不算")
    }

    /// 指到或选中时的框（画法同 LauncherPadRing）不压到、不贴着别的内容。直接看画面：沿着框外侧 2 点那一圈取样，
    /// 背景是平滑的渐层，忽明忽暗就是压到了字、图标或别的控件
    private static func crowdedRings(_ targets: [LauncherPadTarget], _ bitmap: NSBitmapImageRep, _ host: NSView, in window: NSWindow) -> [String] {
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width, area = window.convertToScreen(host.convert(host.bounds, to: nil))
        guard let data = bitmap.bitmapData, bitmap.bitsPerSample == 8, bitmap.samplesPerPixel >= 3 else { return ["读不了画面"] }
        let step = bitmap.bitsPerPixel / 8, first = bitmap.bitmapFormat.contains(.alphaFirst) ? 1 : 0
        func light(_ x: Int, _ y: Int) -> Int? {
            guard x >= 0, y >= 0, x < bitmap.pixelsWide, y < bitmap.pixelsHigh else { return nil }
            let p = data + y * bitmap.bytesPerRow + x * step + first
            return max(Int(p[0]), Int(p[1]), Int(p[2]))
        }
        func look(_ x: Int, _ y: Int, _ clip: CGRect?) -> Int? {   // 只取裁切区里的点（clip 为像素框；nil = 不在滚动区里，全取）
            clip.map { $0.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) } == false ? nil : light(x, y)
        }
        return targets.compactMap { t in
            // 封面自己画框；按键图照实物排，键和键本来就挨着；分段开关的选项在自己的外壳里
            guard !["card.", "input.map.", "androidsheet.use.", "welcome.platform."].contains(where: t.id.hasPrefix) || t.id.hasSuffix(".info"), let own = t.unclippedFrame, t.clippingFrame.map({ $0.insetBy(dx: -1, dy: -1).contains(own) && (own.minY - $0.minY > 12 || $0.minY <= window.frame.minY + 1) }) ?? true else { return nil }   // 滚动区最下面正在淡出的不算
            // 备份那一列的垃圾桶：停上去时大小才让开，没停的时候底下是大小那行字。整列按钮照样量
            if t.id.hasPrefix("saves.row."), own.width < 40 { return nil }
            let ring = t.ringRadius == nil ? own.insetBy(dx: -LauncherTheme.Focus.plainPaddingX, dy: -LauncherTheme.Focus.plainPaddingY) : t.ringFrame.insetBy(dx: -t.ringOutset, dy: -t.ringOutset)
            // 只量看得见的部分（12-29）：滚动区里的控件，取样点落在裁切区外就不算——那是滚动区外面的页头线 / 底栏，不是这个控件挨着的内容。
            //   按比例滚动，有的语言把一行停在页头线下 2 点内（换一台 Mac 字体度量不同，R06-X31/en 必红）；整框跳过会让 1137 个框不再量，只丢区外取样点
            let clipPx = t.clippingFrame.map { c in CGRect(x: (c.minX - area.minX) * scale, y: (area.maxY - c.maxY) * scale, width: c.width * scale, height: c.height * scale) }
            // 框线本身、往里 1 点、往外 2~3 点都要干净
            var hits = 0, seen = 0
            for gap in [CGFloat(-1), 0, 2, 3] {
                let r = ring.insetBy(dx: -gap, dy: -gap)
                let box = CGRect(x: (r.minX - area.minX) * scale, y: (area.maxY - r.maxY) * scale, width: r.width * scale, height: r.height * scale)
                let corner = Int(min(t.ringRadius ?? 8, r.height / 2) * scale) + 4   // 圆角那一段不量
                var lines: [[Int]] = []
                for y in [Int(box.minY), Int(box.maxY)] { lines.append(stride(from: Int(box.minX) + corner, to: Int(box.maxX) - corner, by: 1).compactMap { look($0, y, clipPx) }) }
                for x in [Int(box.minX), Int(box.maxX)] { lines.append(stride(from: Int(box.minY) + corner, to: Int(box.maxY) - corner, by: 1).compactMap { look(x, $0, clipPx) }) }
                for line in lines where line.count > 3 {
                    seen += 1
                    let near = 3   // 相隔 3 像素亮度差很多：有东西的边缘
                    hits += (near..<line.count).filter { abs(line[$0] - line[$0 - near]) > 60 }.count
                }
            }
            // 和框平行的分隔线：每条边在四分之一、一半、四分之三处往外量，2 点内亮度突然变就是贴着线。背景上有星点，三处里要中两处才算
            let mid = CGPoint(x: (ring.midX - area.minX) * scale, y: (area.maxY - ring.midY) * scale)
            let half = CGSize(width: ring.width / 2 * scale, height: ring.height / 2 * scale)
            for (dx, dy) in [(CGFloat(1), CGFloat(0)), (-1, 0), (0, 1), (0, -1)] {
                let out = dx == 0 ? half.height : half.width, side = (dx == 0 ? half.width : half.height) / 2
                let close = [-side, 0, side].filter { shift in
                    let ray = stride(from: out + 3, through: out + 2 * scale, by: 1).compactMap { look(Int(mid.x + dx * $0 + (dx == 0 ? shift : 0)), Int(mid.y + dy * $0 + (dx == 0 ? 0 : shift)), clipPx) }
                    return (ray.max() ?? 0) - (ray.min() ?? 0) > 8
                }
                if close.count > 1 { hits += 100 }
            }
            return seen > 0 && hits > 12 ? "\(t.id) ×\(hits) @\(Int((ring.minX - area.minX) * scale)),\(Int((area.maxY - ring.maxY) * scale)),\(Int(ring.width * scale)),\(Int(ring.height * scale))" : nil
        }
    }

    /// 把画面里放不下的那个滚动区滚到这个比例
    private static func scroll(_ window: NSWindow, to part: CGFloat) {
        var queue = [window.contentView].compactMap { $0 }
        while let view = queue.popLast() {
            queue += view.subviews
            guard let scroll = view as? NSScrollView, let page = scroll.documentView else { continue }
            let hidden = page.bounds.height - scroll.contentView.bounds.height
            guard hidden > 1 else { continue }
            scroll.contentView.scroll(to: CGPoint(x: 0, y: hidden * (page.isFlipped ? part : 1 - part)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    static let cert: [String: Any] = ["entry": "a", "certSha1": "00", "teamName": "Example Studio", "teamId": "ABCDE12345", "certName": "Example", "certExpires": "2027-08-14",
        "profileName": "Example Profile", "profileExpires": "2027-08-14", "bundleId": "org.example.s2arm", "deviceCount": 3, "deviceListed": true]

    static func game(_ id: String = "fixture", _ name: String = "示例冒险", _ extra: [String: Any] = [:]) -> [String: Any] {
        ["id": id, "name": name, "display": "1.0.0", "ready": true, "needsPreparation": false, "missing": [], "iphoneReady": true, "androidReady": true, "buildable": true, "sgrade": true,
         "playtime": ["seconds": 64800, "lastPlayed": Date().timeIntervalSince1970 - 86400],
         "sizes": ["measured": true, "sources": 0, "categories": ["resources": 6_200_000_000, "programs": 5_800_000_000, "playerData": 12_000_000, "cache": 840_000_000]]].merging(extra) { $1 }
    }
    /// 游戏库换成这几款，读完再出图
    func library(_ fixture: SettingsFixture, _ games: [[String: Any]]) async throws {
        fixture.runner.overrides["catalog"] = ["keys": ["ready": true], "games": games]
        fixture.model.refresh()
        try await waitForUI { !fixture.model.loading && fixture.model.games.count == games.count }
        fixture.model.selectedID = games.first?["id"] as? String
    }

    func testHomePagesFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model, wide = CGSize(width: 1440, height: 900), narrow = CGSize(width: 800, height: 680)
        let page = { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        let four = [Self.game(), Self.game("fixture-1", "示例赛车", ["androidReady": false]), Self.game("fixture-2", "示例派对"), Self.game("fixture-3", "这是一个名字特别特别长、用来检查标题会不会挤出画面的示例游戏完整典藏版")]
        try await library(fixture, four)
        try await show("R01-01-home", fixture, size: wide, page)
        try await show("R01-07-home-narrow", fixture, size: narrow, page)
        // 安卓包已是最新（这一款出过包、没有要更新的）：按钮照样能按，按下开导出弹窗
        try await show("R01-X03-home-android", fixture, size: wide, act: { _ in
            m.gamepad.focus("hero.android"); try await waitForUI { m.gamepad.focusedID == "hero.android" }; m.gamepad.handle(.confirm)
            try await waitForUI { m.deviceExport == DeviceExportRequest(kind: .android, gameID: "fixture") }
            m.deviceExport = nil
        }, page)
        m.updateHints = ["FIXTURE": ["hostAbi", "rewriter"]]
        try await show("R01-03-home-rebuild", fixture, size: wide, page)
        try await show("R01-03-home-rebuild-narrow", fixture, size: narrow, page)
        m.updateHints = ["FIXTURE": ["rewriter"]]
        try await show("R01-03-home-update", fixture, size: wide, page)
        m.updateHints = [:]
        m.home.search = "未知游戏"
        try await show("R01-X01-home-no-match", fixture, size: wide, page)
        m.home.search = ""
        try await library(fixture, [Self.game("fixture", "示例冒险", ["ready": false, "iphoneReady": false, "androidReady": false, "needsPreparation": true])])
        m.home.group = .ready
        try await show("R01-06-home-empty-group", fixture, size: wide, page)
        m.home.group = .all
        try await library(fixture, [Self.game()])
    }

    /// 装回上一版没成、两边存档不同：六种语言都放得下
    func testRestoreFailureAndCloudConflictFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model
        var failed = JobSession(kind: .installRestore, gameID: nil, name: "S2Arm", phase: .finished(.failed), message: "S2Arm 正在 iPhone 上运行", suggestion: "先在手机上关闭 S2Arm，再点重试")
        failed.device = TaskDevice(id: "D1", name: "示例 iPhone", kind: "iPhone")
        m.recordTask(failed); m.openTasks()
        try await show("R02-X10-restore-failed", fixture, size: CGSize(width: 800, height: 630)) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        m.closeTasks()
        try await show("R12-X08-cloud-conflict", fixture) { AnyView(CloudConflictSheet(conflict: Self.conflict()) { _ in }) }
    }

    /// 首页「⋯」菜单：六种语言都不截字；没出过包、没连上、找不到文件时只留用得了的项；别款在出包时点清除缓存，首页右上说在等谁
    func testMoreMenuFitsInEveryLanguage() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model
        func menu(_ name: String, _ extra: [String: Any]) async throws {
            try await library(fixture, [Self.game("fixture", "示例冒险", extra)])
            let game = try XCTUnwrap(m.games.first)
            try await show(name, fixture) { AnyView(MoreMenu(model: m, game: game) { _ in }.background(Color(red: 0.1, green: 0.11, blue: 0.14))) }
        }
        func at(_ state: String) -> [String: Any] { ["state": state, "path": "/lib/Demo", "folder": "/lib/Demo"] }
        try await menu("R01-X31-more-unpacked", ["ready": false, "iphoneReady": false, "needsPreparation": true, "sizes": ["measured": false]])
        try await menu("R01-X33-more-offline", ["location": at("offline")])
        try await menu("R01-X34-more-missing", ["location": at("missing")])
        try await menu("R01-X30-more", ["location": at("ok"), "iphoneInstall": ["at": 1_766_000_000]])
        m.session = JobSession(kind: .export, gameID: "other", name: "示例赛车")
        let game = try XCTUnwrap(m.games.first)
        try await show("R01-X35-wait-notice", fixture, size: CGSize(width: 1440, height: 848), act: { _ in
            m.libraryNotice = nil; XCTAssertTrue(m.menuMustWait("clearCache", game))   // 提示几秒后自动收起，每种语言存图前重新点一次
        }) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
    }

    /// 首页「＋」：别款在出包时不变灰，点了右上说在等谁，不打开添加游戏
    func testAddGamesWhileBusyFitsInEveryLanguage() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model
        try await library(fixture, [Self.game("fixture", "示例冒险", [:])])
        m.session = JobSession(kind: .export, gameID: "other", name: "示例赛车")
        try await show("R01-X36-plus-busy", fixture, size: CGSize(width: 1440, height: 848), act: { window in
            XCTAssertTrue(m.gamepad.controlTargets(in: window).contains { $0.id == "top.import" }, "有作业在跑时「＋」要能点")
            m.libraryNotice = nil; m.openAddGames()
            XCTAssertEqual(m.libraryNotice?.kind, .waiting); XCTAssertFalse(m.showAddGames)
        }) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        m.session = nil; m.openAddGames()
        XCTAssertTrue(m.showAddGames, "没有作业时直接打开")
    }

    /// 顶栏的任务入口：有几件写几件，窄窗口收成图标；点了打开任务页，手柄走得到
    func testTaskEntryAndPageFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, long = "示例冒险：名字很长很长很长的测试游戏", wide = CGSize(width: 1440, height: 848), narrow = CGSize(width: 800, height: 450)
        let page = { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        try await library(fixture, [Self.game("fixture", long, [:])])
        m.openTasks()
        for (tag, size) in [("wide", wide), ("narrow", narrow)] { try await show("R31-empty-" + tag, fixture, size: size, page) }
        m.closeTasks()
        var export = JobSession(kind: .export, gameID: "fixture", name: long, log: ["09:41 准备", "09:42 出包"], progress: Self.progress(["出包"], count: 2, overall: 0.4)); export.export = ExportRun(platforms: [.mac, .ios])
        var push = JobSession(kind: .pushSelected, gameID: nil, name: ""); push.device = TaskDevice(id: "P1", name: "名字特别长的示例 iPhone 17 Pro Max", kind: "iPhone")
        push.pushes = [PushItem(id: "fixture", name: long, state: .running)]
        m.session = export; m.phoneSession = push
        for (tag, size) in [("wide", wide), ("narrow", narrow)] {
            m.closeTasks()
            try await show("R31-entry-" + tag, fixture, size: size, act: { window in
                try await waitForUI { m.gamepad.controlTargets(in: window).contains { $0.id == "top.tasks" } }
            }, page)
            XCTAssertEqual(m.liveTaskCount, 2)
            m.openTasks(kind: .export, gameID: "fixture")
            try await show("R31-pack-" + tag, fixture, size: size, page)
            m.openTasks(kind: .install)
            try await show("R31-device-" + tag, fixture, size: size, page)
        }
        m.showTaskPage(.pack)
        XCTAssertEqual(m.selectedTask(m.tasks)?.kind, .export, "换到出包，右边也换过去")
        m.showTaskPage(.device)
        XCTAssertEqual(m.selectedTask(m.tasks)?.page, .device, "换到装置，右边也换过去")
        for wait in [JobWait.Reason.unlock, .reconnect] {
            m.phoneSession?.wait = JobWait(reason: wait, until: Date().addingTimeInterval(118))
            try await show("R31-wait-\(wait.rawValue)", fixture, size: narrow, page)
        }
        m.phoneSession = nil; m.closeTasks()
        let game = try XCTUnwrap(m.games.first)
        fixture.runner.overrides["deletePlan"] = DeleteGameTests.plan()
        try await show("R13-delete-with-tasks", fixture) { AnyView(DeleteGameSheet(model: m, game: game)) }
        m.session = nil
    }

    /// 删除游戏的窗口：两个都不勾、都勾、原件别款也在用、盘没接上，删的途中、删完、有一项没移成；任务清单的同一件
    func testDeletingAGameFitsInEveryLanguage() async throws {
        typealias D = DeleteGameTests
        func open(_ name: String, plan given: [String: Any]? = nil, tick: [String] = [], run: DeleteRun? = nil, onPhone: Bool = false) async throws {
            let fixture = try SettingsFixture(), plan = given ?? D.plan(); defer { fixture.remove() }
            var row = Self.game("fixture", "示例冒险"); if onPhone { row["phones"] = [["device": "P1", "name": "我的 iPhone"]] }
            try await library(fixture, [row])
            fixture.runner.overrides["deletePlan"] = plan
            let m = fixture.model, game = try XCTUnwrap(m.games.first)
            try await show("R24-" + name, fixture, act: { window in
                if let run { m.deleteRuns[game.id] = run; try await Task.sleep(for: .milliseconds(100)); return }   // 上一种语言的窗口关掉时已经收走
                let pad = fixture.navigation
                try await waitForUI { pad.controlTargets(in: window).contains { $0.id == "delete.go" } }
                try await Task.sleep(for: .milliseconds(150))
                for id in tick { pad.focus(id); pad.handle(.confirm) }
                if !tick.isEmpty { pad.focus("delete.cancel") }
                XCTAssertEqual(pad.controlTargets(in: window).contains { $0.id == "delete.reveal" }, ((plan["sources"] as? [String: Any])?["paths"] as? [String])?.isEmpty == false)
            }) { AnyView(DeleteGameSheet(model: m, game: game)) }
        }
        try await open("01-choose"); try await open("02-both", tick: ["delete.sources", "delete.saves"])
        try await open("03-shared", plan: D.plan(shared: ["示例赛车"]), tick: ["delete.sources"])
        try await open("04-gone", plan: D.plan(missing: 2, saves: 0))
        try await open("04-unplugged", plan: D.plan(volume: "Games", missing: 1))
        let probe = try SettingsFixture(); defer { probe.remove() }
        try await library(probe, [Self.game("fixture", "示例冒险")])
        let game = try XCTUnwrap(probe.model.games.first)
        var run = DeleteRun(game: game, options: .init(sources: true, saves: true), bytes: D.gb(22.7))
        run.steps = [.library: .deleting, .sources: .deleting]; run.index = 0
        try await open("05-moving", run: run)
        run.steps = [.library: .deleting, .sources: .done, .saves: .done]; run.index = 2
        try await open("05-deleting", run: run)
        let m = probe.model   // 任务清单和详情写同一份项数，没有停止
        m.deleteRuns[game.id] = run
        m.session = JobSession(kind: .delete, gameID: game.id, name: game.name); m.openTasks(kind: .delete, gameID: game.id)
        try await show("R24-08-task", probe, size: CGSize(width: 1440, height: 900)) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        run.steps[.library] = .done; run.running = false; run.freed = D.gb(22.7); run.trashed = D.gb(15.9)
        try await open("06-done", run: run)
        run.freed = 0; run.freeing = D.gb(22.7)   // 真删交给后台：还没释放，不写已释放
        try await open("06-background", run: run)
        run.options.saves = false; run.steps = [.library: .done, .sources: .failed]; run.reasons = [.sources: .init(kind: "unmounted", volume: "Games")]; run.trashed = 0
        try await open("07-failed", run: run)
    }

    /// 「S 级优化升级」从查找到做完是同一扇窗：每个状态一样高，一打开就能关
    func testUpgradeSheetKeepsItsHeight() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        func game(_ id: String, _ name: String, _ patches: [String: Int], off: Bool = false) -> SGradeScanGame {
            SGradeScanGame(["id": id, "name": name, "program": "saved", "total": patches.values.reduce(0, +), "patches": patches])
        }
        let two = [game("alpha", "示例冒险", ["widescreen": 1, "fps": 1, "gfx": 1, "cheat": 1]), game("beta", "示例赛车", ["widescreen": 1, "fps": 1, "gfx": 1])]
        let none = [game("alpha", "示例冒险", [:]), game("beta", "示例赛车", [:])]
        var tries = 0
        func open(_ name: String, _ games: [SGradeScanGame]?, failure: String? = nil, _ states: [String: String] = [:], batch: SGradeBatch? = nil, buttons: Set<String>) async throws {
            try await show("R38-" + name, fixture, act: { window in
                XCTAssertEqual(window.contentView?.fittingSize.height ?? 0, 372, accuracy: 1, name)
                let ids = Set(fixture.navigation.controlTargets(in: window).map(\.id).filter { !$0.contains(".pick.") && !$0.contains(".row.") && !$0.hasSuffix("selectAll") })
                XCTAssertEqual(ids, buttons, name)
                if failure != nil { let before = tries; fixture.navigation.focus("sgrade.upgrade.retry"); fixture.navigation.handle(.confirm); XCTAssertEqual(tries, before + 1) }
            }) { AnyView(InLanguage { lang in SGradeUpgradeBody(games: games, failure: failure, zh: lang.hasPrefix("zh"), x: { BackendText.launcherText("sgrade.upgrade." + $0, language: lang) }, upgrade: { _ in }, close: {},
                                                                upgrading: Set(states.filter { ["running", "queued"].contains($0.value) }.keys), batch: batch, retry: { tries += 1 }, states: states, progress: ["alpha": 0.37]) }) }
        }
        try await open("1-finding", nil, buttons: ["sgrade.upgrade.ok"])
        try await open("2-found", two, buttons: ["sgrade.upgrade.close"])
        try await open("3-upgrading", two, ["alpha": "running", "beta": "queued"], batch: SGradeBatch(running: true, index: 1, count: 2), buttons: ["sgrade.upgrade.close", "sgrade.upgrade.stop"])
        try await open("4-done", two, ["alpha": "done", "beta": "done"], buttons: ["sgrade.upgrade.ok"])
        try await open("5-none", none, buttons: ["sgrade.upgrade.ok"])
        try await open("6-failed", nil, failure: "游戏库所在的磁盘没有连接", buttons: ["sgrade.upgrade.close", "sgrade.upgrade.retry"])
        try await open("7-partial", two, ["alpha": "done", "beta": "incomplete"], buttons: ["sgrade.upgrade.close"])
    }

    /// 「检查结果」：全部正常、有缺的、选错 Xcode、检查本身没跑完
    func testCheckResultsFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, all = [("macos", "macOS"), ("xcode", "Xcode"), ("metal", "Metal 编译组件"), ("python", "Python"), ("pack_tools", "S2Arm 游戏准备工具"), ("engine", "S2Arm 内置引擎"), ("library_disk", "游戏库所在位置")]
        func checks(_ missing: Set<String>) async throws {
            var list: [[String: Any]] = []
            for (id, name) in all + [("ios_platform", "iOS 平台组件")] {
                var one: [String: Any] = ["id": id, "name": name, "ok": !missing.contains(id), "group": "system", "requiredFor": ["prepare", "launch"]]
                if id == "xcode" { one["action"] = "appStoreXcode" } else if id == "ios_platform" { one["action"] = "downloadIosPlatform" }
                list.append(one)
            }
            fixture.runner.preflightChecks = list
            m.checkEnvironment()
            try await waitForUI { m.checks.count == 8 && !m.checking && Set(m.checks.filter { !$0.ok }.map(\.id)) == missing }
        }
        func page(_ name: String, open: Bool = false) async throws {
            try await show("R39-" + name, fixture, act: { _ in
                fixture.navigation.focus("settings.tab.environment"); fixture.navigation.handle(.confirm)
                if open { try await Task.sleep(for: .milliseconds(200)); fixture.navigation.focus("env.passed"); fixture.navigation.handle(.confirm); fixture.navigation.focus("settings.done") }
            }) { AnyView(EnvironmentView(model: m)) }
        }
        try await checks([]); try await page("1-all"); try await page("1-all-closed", open: true)
        // 导航停在标题列：框照整列画，没被切掉；展开的清单走不进去，再往下就是底栏
        for open in [false, true] {
            try await show(open ? "R39-6-focus-open" : "R39-6-focus-closed", fixture, act: { window in
                let nav = fixture.navigation
                @MainActor func row() -> CGRect? { nav.controlTargets(in: window).first { $0.id == "env.passed" }?.unclippedFrame }
                nav.focus("settings.tab.environment"); nav.handle(.confirm); try await waitForUI { row() != nil }
                if !open { nav.focus("env.passed"); nav.handle(.confirm) }
                try await settledUI(window, nav); nav.focus("env.passed"); try await settledUI(window, nav)
                XCTAssertEqual(try XCTUnwrap(row()).height, 42, accuracy: 1); XCTAssertTrue(nav.isFullyVisible("env.passed"))
                nav.handle(.down); let next = try XCTUnwrap(nav.controlTargets(in: window).first { $0.id == nav.focusedID })
                XCTAssertLessThan(next.frame.midY - window.frame.minY, 50, "落在底栏"); nav.focus("env.passed")
            }) { AnyView(EnvironmentView(model: m)) }
        }
        // 自己选过的（路径太长省略中间）；选错了的写原因
        let long = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/A Very Long External Disk Name/Developer Tools/Old Versions/Xcode-beta.app")
        defer { try? FileManager.default.removeItem(at: long.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()) }
        let tool = long.appendingPathComponent("Contents/Developer/usr/bin/xcodebuild")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: tool); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        try (["CFBundleIdentifier": "com.apple.dt.Xcode"] as NSDictionary).write(to: long.appendingPathComponent("Contents/Info.plist"))
        m.setXcode(long); XCTAssertNil(m.xcodeChooseError); try await checks([]); try await page("5-chosen")
        m.setXcode(long.appendingPathComponent("none.app")); XCTAssertNotNil(m.xcodeChooseError); try await page("5-refused")
        m.setXcode(nil); try await waitForUI { !m.checking }
        try await checks(["xcode", "ios_platform"]); try await page("2-missing", open: true)
        fixture.runner.overrides["preflight"] = ["failCode": "io_failed", "message": "没读到"]
        m.checkEnvironment(); try await waitForUI { !m.checking }
        XCTAssertNotNil(m.environmentError)
        try await page("4-failed")
    }

    /// 整列选为恢复来源；右键停到垃圾桶再确认才删。
    func testOnlyTheTrashDeletesABackup() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let row = SavesTab.Row(id: .init(mac: true, backup: "b0"), at: Date(), bytes: 20_480, tag: "")
        let pad = fixture.navigation, id = SaveBackupRow.controlID(row.id)
        var picked = 0, deleted = 0
        func open(_ name: String, canPick: Bool, canDelete: Bool) async throws {
            try await show("R41-" + name, fixture, size: CGSize(width: 480, height: 64), act: { window in
                try await Task.sleep(for: .milliseconds(60))
                let all = pad.controlTargets(in: window)
                XCTAssertEqual(all.contains { $0.id == id }, canPick)
                XCTAssertEqual(all.contains { $0.id == id + ".trash" }, canDelete)
                if canPick && canDelete {
                    XCTAssertGreaterThan(try XCTUnwrap(all.first { $0.id == id }).frame.width, 400)
                    XCTAssertEqual(try XCTUnwrap(all.first { $0.id == id + ".trash" }).frame.width, 24, accuracy: 0.5)
                    picked = 0; deleted = 0
                    pad.focus(id); pad.handle(.confirm)
                    XCTAssertEqual(picked, 1); XCTAssertEqual(deleted, 0)
                    pad.handle(.right); XCTAssertEqual(pad.focusedID, id + ".trash")
                    pad.handle(.confirm); XCTAssertEqual(picked, 1); XCTAssertEqual(deleted, 1)
                }
            }) { AnyView(SaveBackupRow(row: row, title: "12-24 09:12", canPick: canPick, canDelete: canDelete, navigation: pad,
                                       pick: { picked += 1 }, delete: { deleted += 1 }).padding(LauncherTheme.Space.large)) }
        }
        try await open("pick", canPick: true, canDelete: true)
        try await open("damaged", canPick: false, canDelete: true)
        try await open("held", canPick: false, canDelete: false)
    }

    /// 任务清单：确认键停在列上只看详情，停在右边那颗才会问；停止一直看得到
    func testTaskRowAndItsButtonAreApart() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, pad = m.gamepad
        try await library(fixture, [Self.game("fixture", "示例赛车"), Self.game("b", "示例冒险")])
        var run = JobSession(kind: .export, gameID: "fixture", name: "示例赛车", progress: Self.progress(["出包"], count: 2, overall: 0.5)); run.export = ExportRun(platforms: [.ios])
        m.session = run
        var old = JobSession(kind: .clearCache, gameID: "b", name: "示例冒险", phase: .finished(.completed)); old.ended = Date().addingTimeInterval(-60); m.recordTask(old)
        let live = try XCTUnwrap(m.tasks.first { $0.action == .stop }).id, done = try XCTUnwrap(m.tasks.first { !$0.state.live }).id
        for (name, id) in [("1-rest", nil), ("2-row-stop", "task." + live), ("3-stop", "task.end." + live), ("4-row-x", "task." + done), ("5-x", "task.end." + done)] as [(String, String?)] {
            m.openTasks(kind: .export, gameID: "fixture"); m.taskSelection = name.hasSuffix("x") ? live : done; m.taskConfirm = nil
            try await show("R40-" + name, fixture, size: CGSize(width: 1440, height: 500), act: { window in
                try await waitForUI { Set(["task." + live, "task.end." + live, "task." + done, "task.end." + done]).isSubset(of: pad.controlTargets(in: window).map(\.id)) }
                let at = Dictionary(uniqueKeysWithValues: pad.controlTargets(in: window).map { ($0.id, $0.frame) })
                for id in [live, done] {
                    let row = try XCTUnwrap(at["task." + id]), end = try XCTUnwrap(at["task.end." + id])
                    XCTAssertEqual(end.width, 28, accuracy: 0.5); XCTAssertEqual(end.height, 28, accuracy: 0.5)
                    XCTAssertGreaterThan(row.maxX - end.maxX, 4, "按钮右边还留着一段属于这一列"); XCTAssertTrue(row.contains(end))
                }
                guard let id else { return }
                pad.focus(id); try await Task.sleep(for: .milliseconds(120))
            }) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        }
        try await show("R40-6-press", fixture, size: CGSize(width: 1440, height: 500), act: { window in
            m.recordTask(old); m.taskConfirm = nil; m.taskSelection = live
            try await waitForUI { Set(["task." + live, "task.end." + live, "task." + done]).isSubset(of: pad.controlTargets(in: window).map(\.id)) }
            pad.focus("task." + done); pad.handle(.confirm)
            XCTAssertEqual(m.taskSelection, done); XCTAssertNil(m.taskConfirm); XCTAssertTrue(m.tasks.contains { $0.id == done }, "确认键停在列上不会清掉它")
            pad.focus("task." + live); pad.handle(.confirm)
            XCTAssertEqual(m.taskSelection, live); XCTAssertNil(m.taskConfirm, "确认键停在列上不会去停它")
            pad.focus("task.end." + live); pad.handle(.confirm)
            XCTAssertEqual(m.taskConfirm, live, "停在停止上才问"); XCTAssertNotNil(m.session)
            m.taskConfirm = nil
        }) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
    }

    /// 清单照状态分区，区内新的在上；一个平台没出成整件就在失败区；清掉一列轮到下一列
    func testTasksAreGroupedByStateNewestFirst() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, now = Date()
        func done(_ id: String, _ end: JobOutcome.State, _ ago: TimeInterval, _ platforms: [ExportPlatform: JobOutcome.State] = [:]) {
            var s = JobSession(kind: .export, gameID: id, name: id, phase: .finished(end)); s.ended = now.addingTimeInterval(-ago)
            if !platforms.isEmpty {
                s.export = ExportRun(platforms: platforms.keys.sorted { $0.rawValue < $1.rawValue })
                for (p, state) in platforms { s.export?.outcomes[p] = ExportRun.Outcome(state: state) }
            }
            m.recordTask(s)
        }
        done("a", .completed, 300); done("b", .cancelled, 200); done("c", .completed, 100)
        done("half", .completed, 50, [.ios: .completed, .android: .failed])
        var push = JobSession(kind: .pushSelected, gameID: nil, name: ""); push.device = TaskDevice(id: "P1", name: "iPhone", kind: "iPhone")
        push.pushes = [PushItem(id: "x", name: "x", state: .running), PushItem(id: "y", name: "y"), PushItem(id: "z", name: "z")]
        m.phoneSession = push
        let pack = LauncherTask.sections(m.tasks.filter { $0.page == .pack }), device = LauncherTask.sections(m.tasks.filter { $0.page == .device })
        XCTAssertEqual(pack.map(\.section), [.failed, .done, .cancelled]); XCTAssertEqual(pack.map { $0.tasks.map(\.name) }, [["half"], ["c", "a"], ["b"]])
        XCTAssertEqual(pack[0].tasks[0].state(of: .ios), .done); XCTAssertEqual(pack[0].tasks[0].state(of: .android), .failed)
        XCTAssertEqual(device.map(\.section), [.running, .queued]); XCTAssertEqual(device[1].tasks.map(\.name), ["y", "z"], "同一刻加进来的照先后")
        let added = device[1].tasks[0].added
        XCTAssertLessThan(abs(added.timeIntervalSince(now)), 10); XCTAssertEqual(m.tasks.first { $0.name == "y" }?.added, added, "加入时间不会每次重算")
        let c = pack[1].tasks[0].id
        m.taskSelection = c; m.clearTask(c); XCTAssertEqual(m.selectedTask(m.tasks)?.name, "a")
        XCTAssertEqual(m.taskAfter(pack[2].tasks[0].id), pack[1].tasks[1].id, "最后一列清掉，轮到上一列")
    }

    func testTaskTimesReadLikeAChatList() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Taipei")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 14, minute: 30))!
        func short(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ lang: String = "zh-Hant", _ hours: Locale.HourCycle = .zeroToTwentyThree) -> String {
            LauncherClock.short(cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: 5))!, now: now, locale: LauncherClock.locale(lang, hours: hours), calendar: cal)
        }
        XCTAssertEqual(short(2026, 12, 28, 14), "14:05"); XCTAssertEqual(short(2026, 12, 27, 23), "昨天"); XCTAssertEqual(short(2026, 12, 26, 9), "週六")
        XCTAssertEqual(short(2026, 12, 20, 9), "12/20"); XCTAssertEqual(short(2025, 12, 20, 9), "2025/12/20")
        XCTAssertEqual(short(2026, 12, 27, 9, "fr"), "Hier"); XCTAssertTrue(short(2026, 12, 28, 14, "en", .oneToTwelve).hasPrefix("2:05"))
    }

    /// 方向键：整列一颗，往右进右边那颗，再往上下直接换列；清掉后焦点落在下一列
    func testControllerWalksTheTaskRows() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model
func fill() { m.clearFinishedTasks(); for (i, name) in ["a", "b", "c"].enumerated() { var s = JobSession(kind: .clearCache, gameID: name, name: name, phase: .finished(.completed)); s.ended = Date().addingTimeInterval(Double(i) - 60); m.recordTask(s) } }
        fill()
        m.openTasks()
        let ids = LauncherTask.sections(m.tasks).flatMap(\.tasks).map(\.id)
        try await show("R37-walk", fixture, size: CGSize(width: 1440, height: 848), act: { window in
            let pad = m.gamepad; fill()   // 每种语言各走一遍，前一遍清掉的补回来
            try await waitForUI { Set(ids.flatMap { ["task." + $0, "task.end." + $0] }).isSubset(of: pad.controlTargets(in: window).map(\.id)) }
            try await settledUI(window, pad)
            pad.focus("task." + ids[0]); pad.handle(.right); XCTAssertEqual(pad.focusedID, "task.end." + ids[0])
            pad.handle(.down); XCTAssertTrue(["task." + ids[1], "task.end." + ids[1]].contains(pad.focusedID ?? ""), pad.focusedID ?? "-")
            pad.focus("task.end." + ids[1]); pad.handle(.left); XCTAssertEqual(pad.focusedID, "task." + ids[1])
            pad.handle(.right); pad.handle(.confirm)
            try await waitForUI { m.tasks.count == 2 }
            XCTAssertEqual(pad.focusedID, "task." + ids[2])
        }) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
    }

    /// 停在游戏卡片上，确认那条提示写的就是主按钮会做的事
    func testConfirmHintSaysWhatTheCardDoes() throws {
        func key(_ extra: [String: Any], queued: Bool = false, back: String? = nil) throws -> String {
            LauncherView.homeConfirmHintKey(try XCTUnwrap(GameSummary(catalog: Self.game("fixture", "示例冒险", extra))), queued: queued, back: back)
        }
        XCTAssertEqual(try key([:]), "library.play")
        XCTAssertEqual(try key(["ready": false]), "exportsheet.go")
        XCTAssertEqual(try key(["ready": false, "iphoneInstall": ["at": 1, "free": true]]), "console.do.renew")
        XCTAssertEqual(try key(["ready": false, "iphoneReady": false]), "home.prepare")
        XCTAssertEqual(try key([:], back: "home.returnToGame"), "home.returnToGame")
        XCTAssertEqual(try key(["ready": false], queued: true, back: "home.viewGame"), "home.queue.cancel")
        // 主按钮和提示用同一条字，写的都是出包；名字下面的状态写未出包
        let build = ["zh": "出包", "zh-Hant": "出包", "en": "Build", "ja": "ビルド", "fr": "Compiler", "es": "Compilar"]
        for language in Lang.all {
            XCTAssertEqual(Localizer(language).t("home.prepare"), build[language.code], language.code)
            XCTAssertEqual(Localizer(language).t("s2arm.library.notPrepared"), Localizer(language).t("batch.tab.unpacked"), "\(language.code)：首页状态和批量页的说法一样")
            for key in ["library.play", "exportsheet.go", "console.do.renew", "home.prepare", "console.game.open", "home.returnToGame", "home.viewGame", "home.queue.cancel"] {
                XCTAssertNotEqual(Localizer(language).t(key), key, "\(language.code) 缺 \(key)")
            }
        }
    }
    /// 只出过 Android / Apple TV 版的款，名字下面写哪个已出包，不写未出包
    func testStatusNamesAndroidAndAppleTVBuilds() async throws {
        func line(_ tv: Bool, _ android: Bool, _ language: String) throws -> String? {
            let game = try XCTUnwrap(GameSummary(catalog: Self.game("fixture", "示例冒险", ["ready": false, "iphoneReady": false, "appleTvReady": tv, "androidReady": android])))
            return LauncherView.otherBuilds(game, Localizer(try XCTUnwrap(Lang.all.first { $0.code == language })))
        }
        XCTAssertNil(try line(false, false, "zh-Hant"))
        XCTAssertEqual(try line(false, true, "zh-Hant"), "Android 已出包")
        XCTAssertEqual(try line(true, false, "zh-Hant"), "Apple TV 已出包")
        XCTAssertEqual(try line(false, true, "en"), "Built for Android")
        for language in Lang.all {
            let both = try XCTUnwrap(line(true, true, language.code))
            XCTAssertTrue(both.contains("Apple TV") && both.contains("Android") && !both.contains("{0}"), both)
        }
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, page = { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        for (name, tv, android) in [("android", false, true), ("tv", true, false), ("both", true, true)] {
            try await library(fixture, [Self.game("fixture", "示例冒险", ["ready": false, "iphoneReady": false, "appleTvReady": tv, "androidReady": android])])
            try await show("R38-" + name, fixture, size: CGSize(width: 1440, height: 848), page)
        }
    }
    /// 首页提示跟着焦点换字：停在卡片上写开始游戏 / 出包，走到下面的按钮写确认
    func testConfirmHintFollowsTheFocus() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, pad = m.gamepad, size = CGSize(width: 1440, height: 848)
        let page = { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        func on(_ id: String) -> (NSWindow) async throws -> Void {
            { window in
                pad.presentation.connected = true
                try await waitForUI { pad.controlTargets(in: window).contains { $0.id == id } }
                pad.focus(id); try await waitForUI { pad.focusedID == id }
            }
        }
        try await library(fixture, [Self.game()])
        try await show("R37-play", fixture, size: size, act: on("card.fixture"), page)
        try await show("R37-joycon-right", fixture, size: size, act: { window in   // 右手那只横握：提示画键上印的字
            pad.presentation.symbols = ControllerFaceMapping.identity.symbols(for: .nintendo, sideways: 1)
            try await on("card.fixture")(window)
            XCTAssertEqual(pad.presentation.symbols[.primary], "x.circle"); XCTAssertEqual(pad.presentation.symbols[.back], "a.circle")
        }, page)
        try await show("R37-button", fixture, size: size, act: on("hero.play"), page)
        try await library(fixture, [Self.game("fixture", "示例冒险", ["ready": false, "iphoneReady": false, "androidReady": false])])
        try await show("R37-build", fixture, size: size, act: on("card.fixture"), page)
    }

    /// 致谢名单：顶栏那颗平时纯文字，导航停上去才亮；卡片里停在一个人身上显示名字，方向键能从程序贡献走到问题回报
    func testCreditsFollowTheFocus() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, pad = m.gamepad
        try await library(fixture, [Self.game()])
        let home = { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        for (name, id) in [("rest", nil), ("focus", "top.credits")] as [(String, String?)] {
            try await show("R35-top-" + name, fixture, size: CGSize(width: 1440, height: 848), act: { window in
                guard let id else { return }
                try await waitForUI { pad.controlTargets(in: window).contains { $0.id == id } }
                pad.focus(id); try await waitForUI { pad.focusedID == id }
            }, home)
        }
        try await show("R35-top-narrow", fixture, size: CGSize(width: 760, height: 560), home)
        let people = Self.people(30, 40), nav = fixture.navigation
        let sheet = { AnyView(CreditsSheet(people: people, moves: false)) }
        try await show("R40-card", fixture, sheet)
        // 名字不加入导航，手柄焦点只留在底栏（免责声明、关闭），方便随时关闭
        try await show("R40-card-disclaimer", fixture, act: { window in
            try await waitForUI { nav.controlTargets(in: window).contains { $0.id == "credits.disclaimer" } }
            XCTAssertFalse(nav.controlTargets(in: window).contains { $0.id.hasPrefix(CreditsSheet.personPrefix) })
            nav.focus("credits.disclaimer")
        }, sheet)
        // 写不下的名字收成省略号，滑过才跳全名
        let long = "Someone With A Very Long Name", mixed = { AnyView(CreditsSheet(people: [Contributor(login: "long", name: long, pr: true)] + people, moves: false)) }
        try await show("R40-card-focus-hover", fixture, act: { window in
            let wall = try XCTUnwrap(Self.all(try XCTUnwrap(window.contentView)).lazy.compactMap { $0 as? CreditsRowsView }.first)
            try await waitForUI { (wall.accessibilityChildren()?.count ?? 0) > 5 }
            let person = try XCTUnwrap(wall.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement }.first { $0.accessibilityValue() as? String == long })
            let area = window.convertFromScreen(person.accessibilityFrame())
            wall.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: area.midX, y: area.midY), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
            XCTAssertEqual(UIStage.shared.children(of: window).filter { $0.identifier?.rawValue == "launcher.tooltip" }.count, 1)
        }, mixed)
        try await show("R40-card-real", fixture) { AnyView(CreditsSheet(moves: false)) }
        try await show("R40-about", fixture) { AnyView(AboutPage(name: "S2Arm") {}) }
        try await show("R40-disclaimer", fixture) { AnyView(DisclaimerSheet()) }
        try await show("R40-disclaimer-end", fixture, act: { window in
            try await waitForUI { nav.controlTargets(in: window).contains { $0.id == "disclaimer.close" } }
            nav.focus("disclaimer.close")
            for _ in 0 ..< 40 { nav.handle(.down) }
        }) { AnyView(DisclaimerSheet()) }
        for language in Lang.all {
            XCTAssertTrue(S2ArmAboutMenu.title("S2Arm", language).contains("S2Arm") && !S2ArmAboutMenu.title("S2Arm", language).contains("{0}"), language.code)
            for clause in Disclaimer.clauses { for part in ["title", "body"] { XCTAssertNotNil(L10n.catalogs[language.code]?["disclaimer.\(clause).\(part)"], "\(language.code) \(clause)") } }
        }
    }

    /// 每一种输入框：导航停上去，焦点框圈的是看得见的外框，不是里面那行字
    func testInputRingsFollowTheOuterFrame() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let nav = fixture.navigation, ids = ["search", "filled", "field", "secure", "note", "paste"].map { "input." + $0 }
        for id in ids {
            try await show("R43-focus-" + String(id.dropFirst(6)), fixture, act: { window in
                try await waitForUI { nav.controlTargets(in: window).contains { $0.id == id } }
                nav.focus(id); try await waitForUI { nav.focusedID == id }
                func marks(_ view: NSView) -> [InputMark.Mark] { (view as? InputMark.Mark).map { [$0] } ?? view.subviews.flatMap(marks) }
                let mark = try XCTUnwrap(window.contentView.map(marks)?.first { $0.id == id })
                let outer = window.convertToScreen(mark.convert(mark.bounds, to: nil)), ring = try XCTUnwrap(nav.controlTargets(in: window).first { $0.id == id }).ringFrame
                for (a, b) in [(outer.minX, ring.minX), (outer.maxX, ring.maxX), (outer.minY, ring.minY), (outer.maxY, ring.maxY)] { XCTAssertEqual(a, b, accuracy: 1, id) }
            }) { AnyView(InputGallery().padding(24).frame(width: 420).launcherSheet(.compact, height: nil)) }
        }
    }

    static func people(_ code: Int, _ reports: Int) -> [Contributor] {
        (0 ..< code).map { Contributor(login: "c\($0)", name: "Coder \($0)", pr: true) } + (0 ..< reports).map { Contributor(login: "r\($0)", name: "Reporter \($0)", pr: false) }
    }

    /// 随包的名单：每个人都有名字；仓库和 App 里都不带任何人的头像图片（12-28）
    func testBundledCreditsAreComplete() {
        let all = Contributor.all
        XCTAssertGreaterThan(all.filter(\.pr).count, 50); XCTAssertGreaterThan(all.filter { !$0.pr }.count, 300)
        XCTAssertTrue(all.allSatisfy { !$0.name.isEmpty })
        let branding = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../Branding").standardizedFileURL
        XCTAssertFalse(FileManager.default.fileExists(atPath: branding.appendingPathComponent("avatars").path))
        XCTAssertNil(Bundle.main.url(forResource: "avatars", withExtension: nil))
    }

    /// 自动滚动：等 1 秒才走；滚轮一动马上让开、停手就接着走；停在名字上、开着弹窗不动；走完一轮接回开头；每一格都很快，不拖慢操作
    func testCreditsWheelNeverGetsInTheWay() throws {
        _ = NSApplication.shared
        let wheel = CreditsWheel(CreditsSheet.sections(Contributor.all))
        let host = NSHostingView(rootView: CreditsWall(wheel: wheel).frame(width: 680, height: 520).environmentObject(Localizer(.en)).environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 680, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; defer { window.contentView = nil; window.close() }
        try Self.settle(wheel, in: host)
        func scrollView(_ view: NSView) -> NSScrollView? { (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scrollView).first }
        let scroll = try XCTUnwrap(scrollView(host)), clip = scroll.contentView, start = CGFloat(CreditsWheel.home) * wheel.period
        for case let probe as CreditsWheelDriver.Probe in [host].flatMap(Self.all) { probe.wheel = nil }   // 时间由测试给
        func y() -> CGFloat { clip.bounds.minY - start }
        var now = ProcessInfo.processInfo.systemUptime
        func run(_ seconds: Double) { for _ in 0 ..< Int(seconds * 60) { now += 1.0 / 60; wheel.tick(now) } }
        XCTAssertEqual(y(), 0, accuracy: 0.5); XCTAssertEqual(wheel.edge.fade, 0, "开头的标题不淡出")
        run(0.5); XCTAssertEqual(y(), 0, accuracy: 0.5, "刚打开先停 1 秒")
        run(3.5); XCTAssertGreaterThan(y(), 20)
        // 只滚了 0.2 点也算有人在滚
        let slow = clip.bounds.minY + 0.2
        clip.scroll(to: CGPoint(x: 0, y: slow)); NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        run(0.1); XCTAssertEqual(clip.bounds.minY, slow, accuracy: 0.01)
        run(1); XCTAssertGreaterThan(clip.bounds.minY, slow + 1, "停手就接着走")
        // 手还放在触控板上：不走；放开就走
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        let gripped = clip.bounds.minY; run(5); XCTAssertEqual(clip.bounds.minY, gripped, accuracy: 0.01)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        run(0.5); XCTAssertGreaterThan(clip.bounds.minY, gripped)
        // 往上滚过开头，接到上一轮的末尾；接着走时画面不跳
        clip.scroll(to: CGPoint(x: 0, y: start - 300)); XCTAssertEqual(y(), -300, accuracy: 1)
        run(0.5); XCTAssertEqual(y(), wheel.period - 300, accuracy: 20, "换回中间那一轮，内容一样")
        let someone = wheel.rows.lazy.compactMap { row -> String? in if case .people(let people) = row.content { return people[0].id } else { return nil } }.first
        wheel.covered = true; let asked = clip.bounds.minY; run(10); XCTAssertEqual(clip.bounds.minY, asked, accuracy: 0.01)
        wheel.covered = false; run(0.5); XCTAssertGreaterThan(clip.bounds.minY, asked)
        // 鼠标停在名字上：不走（名字和气泡不会从指针底下溜掉）；移开接着走
        wheel.hovered = someone; let hoverAt = clip.bounds.minY; run(5); XCTAssertEqual(clip.bounds.minY, hoverAt, accuracy: 0.01, "停在名字上就暂停")
        wheel.hovered = nil; run(0.35); let eased = clip.bounds.minY - hoverAt; run(2); let full = clip.bounds.minY; run(0.2)
        XCTAssertGreaterThan(full, hoverAt, "移开接着走"); XCTAssertLessThan(eased, (clip.bounds.minY - full) / 2, "慢慢加速，不是一下子全速")
        // 走一整轮：一直待在中间那一轮，画面上一直有东西；量每一格连排版的耗时
        var cost: [Double] = [], lowest = CGFloat.infinity, highest = -CGFloat.infinity
        for frame in 0 ..< 3000 {
            if frame == 1500 { clip.scroll(to: CGPoint(x: 0, y: start + wheel.period - 500)); now = ProcessInfo.processInfo.systemUptime + 10; wheel.tick(now); now += 4; wheel.tick(now) }   // 跳到接缝前，走过去
            now += 1.0 / 60
            let from = Self.spent()
            wheel.tick(now); RunLoop.main.run(until: Date()); host.layoutSubtreeIfNeeded()
            cost.append(Self.spent() - from)
            lowest = min(lowest, y()); highest = max(highest, y())
            XCTAssertLessThanOrEqual(wheel.y(wheel.span.lowerBound), clip.bounds.minY); XCTAssertGreaterThanOrEqual(wheel.y(wheel.span.upperBound), clip.bounds.maxY)
        }
        XCTAssertGreaterThanOrEqual(lowest, 0); XCTAssertLessThan(highest, wheel.period); XCTAssertGreaterThan(highest, wheel.period - 5)
        cost.sort()
        print("credits wheel ms: median \(cost[cost.count / 2] * 1000) p99 \(cost[cost.count * 99 / 100] * 1000) max \(cost.last! * 1000)")
        XCTAssertLessThan(cost[cost.count / 2], 0.004, "大多数格子几乎不花时间")
        // 滚轮：每次 24 点，差不多每次换一排。换排那几格也要赶得上 120 Hz（12-28：中位数看不出来，慢的都在换排）
        var turning: [Double] = [], plain: [Double] = []
        for step in 0 ..< 400 {
            let before = wheel.span, from = Self.spent()
            clip.scroll(to: CGPoint(x: 0, y: start + CGFloat(step % 100) * 24)); scroll.reflectScrolledClipView(clip)
            RunLoop.main.run(until: Date()); host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); CATransaction.flush()
            let took = Self.spent() - from
            if wheel.span == before { plain.append(took) } else { turning.append(took) }
        }
        turning.sort(); plain.sort()
        print("credits rows ms: turning \(turning.count) median \(turning[turning.count / 2] * 1000) p95 \(turning[turning.count * 95 / 100] * 1000) max \(turning.last! * 1000); plain median \(plain[plain.count / 2] * 1000)")
        XCTAssertGreaterThan(turning.count, 100); XCTAssertLessThan(turning[turning.count * 95 / 100], 0.008, "换排那一格 95% 在 8 毫秒内")
        // 系统开了减少动态效果：不自己走
        wheel.moves = false; let still = clip.bounds.minY; run(10); XCTAssertEqual(clip.bounds.minY, still, accuracy: 0.01)
    }
    /// 名字墙：滑过、旁白都按位置认得出是谁，空的地方不算；四格一排；停在谁身上都出名字和账号；不加入键盘焦点、点了没有动作
    func testCreditsWallKnowsWhoIsWhere() throws {
        _ = NSApplication.shared
        let wheel = CreditsWheel(CreditsSheet.sections([Contributor(login: "long", name: "Someone With A Very Long Name", pr: true)] + Self.people(29, 40))); wheel.moves = false
        let host = NSHostingView(rootView: CreditsWall(wheel: wheel).frame(width: 680, height: 520).environmentObject(Localizer(.en)))
        let window = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 680, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; UIStage.show(window); defer { window.contentView = nil; window.close() }
        try Self.settle(wheel, in: host)
        let wall = try XCTUnwrap(Self.all(host).lazy.compactMap { $0 as? CreditsRowsView }.first)
        let spoken = try XCTUnwrap(wall.accessibilityChildren()).compactMap { $0 as? NSAccessibilityElement }
        XCTAssertEqual(spoken.count, 74); XCTAssertEqual(spoken[5].accessibilityValue() as? String, "Coder 0")
        XCTAssertTrue(spoken.allSatisfy { $0.accessibilityRole() == .staticText })
        for start in [0, 4, 34] { XCTAssertEqual(Set(spoken[start ..< start + 4].map { $0.accessibilityFrame().midY }).count, 1); XCTAssertEqual(Set(spoken[start ..< start + 4].map { $0.accessibilityFrame().minX }).count, 4) }
        func tips() -> Int { UIStage.shared.children(of: window).filter { $0.identifier?.rawValue == "launcher.tooltip" && UIStage.shared.isShown($0) }.count }
        func mouse(_ type: NSEvent.EventType, _ at: CGPoint) throws -> NSEvent { try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)) }
        for (index, login) in [(4, "long"), (5, "c0"), (17, "c12"), (34, "r0")] {
            let area = window.convertFromScreen(spoken[index].accessibilityFrame()), middle = CGPoint(x: area.midX, y: area.midY), gap = CGPoint(x: area.maxX + 2, y: area.midY)
            wall.mouseMoved(with: try mouse(.mouseMoved, middle)); XCTAssertEqual(wheel.hovered, CreditsSheet.personPrefix + login)
            XCTAssertEqual(tips(), 1, login)   // 名字写得下也出：第二行是账号
            wall.mouseDown(with: try mouse(.leftMouseDown, middle)); wall.mouseUp(with: try mouse(.leftMouseUp, middle))
            XCTAssertNil(window.attachedSheet)
            wall.mouseMoved(with: try mouse(.mouseMoved, gap)); XCTAssertNil(wheel.hovered); XCTAssertEqual(tips(), 0)
        }
        // 不加入键盘导航
        XCTAssertFalse(wall.acceptsFirstResponder)
    }
    /// 等名单排好、停到中间那一轮的开头。机器忙的时候第一次排版不止几十毫秒，不能只等固定的时间
    private static func settle(_ wheel: CreditsWheel, in host: NSView) throws {
        let start = CGFloat(CreditsWheel.home) * wheel.period, deadline = Date().addingTimeInterval(30)
        func placed() -> Bool { all(host).contains { ($0 as? NSClipView).map { abs($0.bounds.minY - start) < 0.5 } ?? false } }
        while !placed(), Date() < deadline { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(placed(), "30 秒内没有停到中间那一轮")
    }
    /// 主线程自己花的 CPU 秒数：别的程序抢走的时间不算
    private static func spent() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
    private static func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }

    /// 首页右下的提示：接上手柄才有；X 打开搜索；开始游戏那颗不画键
    func testHomeHintsAndSearchKey() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model
        try await show("R36-home", fixture, size: CGSize(width: 1440, height: 848), act: { window in
            let pad = m.gamepad
            pad.presentation.symbols = ControllerFaceMapping.identity.symbols(for: .playstation); pad.presentation.connected = true
            try await waitForUI { pad.controlTargets(in: window).contains { $0.id == "home.search" } }
            pad.handle(.filter)
            XCTAssertEqual(pad.focusedID, "pad.key.q", "搜索打开，屏幕键盘也出来")
            try await settledUI(window, pad)
            pad.handle(.back)
            try await settledUI(window, pad)
        }) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
    }

    func testTopPillLayoutRules() {
        XCTAssertFalse(TopPill.collapses(window: 800, widths: [], icons: 6))
        XCTAssertFalse(TopPill.collapses(window: 800, widths: [200], icons: 6))
        XCTAssertTrue(TopPill.collapses(window: 800, widths: [600], icons: 6), "一颗也放不下")
        XCTAssertTrue(TopPill.collapses(window: 959, widths: [100, 100], icons: 6))
        XCTAssertFalse(TopPill.collapses(window: 1440, widths: [200, 200, 200], icons: 6))
        XCTAssertTrue(TopPill.collapses(window: 1100, widths: [250, 250, 250, 250], icons: 6), "宽窗口排不下也收")
        XCTAssertEqual(TopPill.short("Short"), "Short"); XCTAssertTrue(TopPill.short(String(repeating: "长", count: 40)).hasSuffix("…"))
        for lang in ["zh-Hans", "zh-Hant", "en", "ja", "es", "fr"] {
            let text = TopPill.sentence(BackendText.launcherText("install.pill.running", language: lang))
            XCTAssertTrue(text.contains("{0}") && text.contains("{1}") && !text.contains(" · "), "\(lang)：\(text)")
        }
    }

    /// 玩家面板：刚打开按方向键、按「添加」后原来那颗没了，焦点都不会自己跑到 ⓘ 上
    func testFocusNeverFallsOntoAnInfoTip() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        for mode in [LocalPlayersPanel.Editing.none, .adding] {
            for gone in [false, true] {
                try await show("R12-focus", fixture, act: { window in
                    let pad = fixture.navigation
                    XCTAssertTrue(pad.targets(in: window).contains { $0.id == "players.info" })
                    if gone { pad.focus("players.gone") }
                    pad.handle(.left)
                    XCTAssertNotNil(pad.focusedID); XCTAssertNotEqual(pad.focusedID, "players.info", "\(mode) \(gone)")
                }) { AnyView(InLoc { LocalPlayersPanel(loc: $0, close: {}, changed: {}, editing: mode) }) }
            }
        }
    }

    /// 玩家面板：手柄按「添加」，焦点直接进输入框；按「移除」落在取消上，确认键不会直接删；按返回收起，回到刚才那一颗，面板不关
    /// 删除、移除、停止的确认窗口：打开时停在取消，按 R2 也不执行，要移到那一颗再按确认
    func testDangerousConfirmationsLandOnCancel() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, pad = fixture.navigation
        func check(_ name: String, _ danger: String, lands: String, _ page: () -> AnyView) async throws {
            try await show("R12-danger-" + name, fixture, act: { window in
                try await waitForUI { pad.targets(in: window).contains { $0.id == danger } }
                pad.handle(.submit)   // 手柄第一下就按 R2：先落焦，没有绑 R2 的危险按钮不动
                XCTAssertEqual(pad.focusedID, lands, name)
                XCTAssertTrue(pad.targets(in: window).contains { $0.id == danger }, "\(name)：R2 不能执行")
            }, page)
        }
        try await library(fixture, [Self.game("fixture", "示例冒险")])
        let game = try XCTUnwrap(m.games.first)
        var run = JobSession(kind: .export, gameID: "fixture", name: "示例冒险", progress: Self.progress(["出包"], count: 2, overall: 0.5)); run.export = ExportRun(platforms: [.ios])
        m.session = run
        let task = try XCTUnwrap(m.tasks.first { $0.action == .stop })
        for stops in [true, false] {   // 停止正在做的、取消排着的
            var t = task; if !stops { t.state = .queued }
            try await check("task-\(stops)", "task.end", lands: "task.goOn") { AnyView(TaskConfirmSheet(model: m, task: t)) }
        }
        m.session = nil
        fixture.runner.overrides["signingInfo"] = DeviceSigningTests.phone
        let state = DeviceSigningState(model: m, target: SigningTarget(device: TaskDevice(id: "P1", name: "示例 iPhone", kind: "iPhone"), host: "main"))
        state.load(); try await waitForUI { !state.loading }
        state.ask(.app(try XCTUnwrap(state.draft?.apps.first)))
        try await check("app", "sign.remove.do", lands: "sign.step.cancel") { AnyView(DeviceRemovalSheet(model: m, state: state)) }
        fixture.runner.overrides["deletePlan"] = DeleteGameTests.plan(missing: 2, saves: 0)   // 没有能勾的
        try await check("game", "delete.go", lands: "delete.cancel") { AnyView(DeleteGameSheet(model: m, game: game)) }
        m.updatePopup = ["kind": "update", "version": "0.6.3"]; m.updateGate = "update.gate.confirm"
        try await check("restart", "update.gate.restart", lands: "update.gate.cancel") { AnyView(InLanguage { UpdatePopupView(model: m, language: $0) }) }
        m.updateGate = nil; m.updatePopup = nil
    }

    func testPlayerPanelLandsTheFocus() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let store = S2ArmLauncherModel.playerStore()
        let before = UserDefaults.standard.array(forKey: LocalPlayers.listKey), was = UserDefaults.standard.string(forKey: LocalPlayers.currentKey)
        defer { UserDefaults.standard.set(before, forKey: LocalPlayers.listKey); UserDefaults.standard.set(was, forKey: LocalPlayers.currentKey) }
        let extra = try store.add("示例玩家")
        var closed = 0
        try await show("R12-land", fixture, act: { window in
            closed = 0
            let pad = fixture.navigation
            @MainActor func land(_ id: String) async {
                for _ in 0..<40 where pad.focusedID != id { try? await Task.sleep(for: .milliseconds(25)) }
                XCTAssertEqual(pad.focusedID, id)
            }
            pad.focus("players.add"); pad.handle(.confirm); await land("players.name")
            pad.handle(.back); await land("players.add")
            pad.focus("players.remove." + extra.uid); pad.handle(.confirm); await land("players.cancel")
            pad.handle(.submit)
            XCTAssertTrue(store.all.contains { $0.uid == extra.uid }, "焦点不在移除上，确认键不能删")
            pad.handle(.confirm); await land("players.remove." + extra.uid)
            pad.focus("players.row.first"); pad.handle(.confirm)
            XCTAssertTrue(store.current.isFirst); XCTAssertEqual(closed, 0, "选了玩家，面板不关")
            pad.handle(.back); XCTAssertEqual(closed, 1)
        }) { AnyView(InLoc { LocalPlayersPanel(loc: $0, close: { closed += 1 }, changed: {}) }) }
    }

    /// 证书弹窗按扩展名收文件，别的不收；整格能用手柄停上去
    func testCertificateFieldsTakeOnlyTheirOwnFiles() async throws {
        let urls = ["/a/me.P12", "/a/dev.mobileprovision", "/a/notes.txt", "/a/p12"].map { URL(fileURLWithPath: $0) }
        XCTAssertEqual(CertDrop.sort(urls).mapValues(\.lastPathComponent), ["p12": "me.P12", "profile": "dev.mobileprovision"])
        XCTAssertEqual(CertDrop.sort([URL(fileURLWithPath: "/a/me.pfx")]).keys.first, "p12")
        XCTAssertTrue(CertDrop.sort([urls[2], urls[3]]).isEmpty)
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        try await show("R07-05-cert-fields", fixture, act: { window in
            let ids = fixture.navigation.controlTargets(in: window).map(\.id)
            XCTAssertTrue(Set(["export.sign.sheet.choose.p12", "export.sign.sheet.choose.profile", "export.sign.sheet.password"]).isSubset(of: ids), "\(ids)")
        }) { AnyView(DevCertSheet(model: fixture.model)) }
    }

    /// 顶栏那颗手机图标：从进度变成红点以后，手柄左右键照样走得到，按下打开失败页
    func testControllerWalksToThePhoneFailureDot() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model
        fixture.runner.overrides["phoneOverview"] = ["phones": [["device": "P1", "name": "我的 iPhone", "installed": true, "shellCurrent": true, "online": "usb"]]]
        try await library(fixture, [Self.game("fixture", "示例冒险", [:])])
        try await waitForUI { m.phoneOverview != nil }
        let host = NSHostingView(rootView: LauncherView(model: m, brand: "S2ARM").frame(width: 1440, height: 848).environmentObject(Localizer(.zh)).environment(\.padControls, fixture.navigation))
        let window = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 1440, height: 848), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; UIStage.show(window)
        defer { window.close() }
        m.gamepad.source.controllers = { [] }; m.gamepad.attach(window)
        func on(_ id: String) -> Bool { m.gamepad.controlTargets(in: window).contains { $0.id == id } }
        func walk(_ state: String) {   // 右端往左、左端往右、从「＋」往上再往左，都要走得到
            for (start, keys) in [("top.report", [LauncherPadAction.left]), ("top.brand", [.right]), ("top.import", [.up, .left])] {
                m.gamepad.focus(start); var path = [start]
                for key in [keys[0]] + Array(repeating: keys.last!, count: 12) where m.gamepad.focusedID != "top.tasks" { m.gamepad.handle(key); path.append(m.gamepad.focusedID ?? "-") }
                XCTAssertEqual(m.gamepad.focusedID, "top.tasks", "\(state)：走过 \(path)")
            }
        }
        var job = JobSession(kind: .pushSelected, gameID: nil, name: "S2Arm")
        m.phoneSession = job
        try await waitForUI { on("top.tasks") && on("top.report") }
        walk("进行中")
        job.phase = .finished(.failed); job.failureCode = "device_locked"; m.phoneSession = nil; m.recordTask(job)
        for _ in 0..<4 { try await settledUI(window, m.gamepad); try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(m.gamepad.focusedID, "top.tasks", "做完了入口还在，焦点留在原处")
        walk("没做成")
        // 首页那排的每一颗按上，都到标题栏右边那排图标，焦点框也要画得出来（框的视图让开标题栏的话就看不见）
        for start in m.gamepad.controlTargets(in: window).map(\.id).filter({ $0.hasPrefix("home.group.") || ["home.search", "library.sgradeUpgrade", "top.import", "home.more"].contains($0) }) {
            m.gamepad.focus(start); m.gamepad.handle(.up)
            let landed = m.gamepad.focusedID ?? "-"
            XCTAssertTrue(landed.hasPrefix("top.") && landed != "top.brand" && landed != "top.import", "\(start) 往上到了 \(landed)")
        }
        try await settledUI(window, m.gamepad)
        func hosts(_ v: NSView) -> [NSView] { (String(describing: type(of: v)) == "RingHost" ? [v] : []) + v.subviews.flatMap(hosts) }
        let ring = try XCTUnwrap(window.contentView?.superview?.subviews.first { String(describing: type(of: $0)) == "LauncherPadRing" })
        XCTAssertEqual(hosts(ring).map(\.safeAreaInsets.top), [0], "焦点框不让开标题栏")
        m.gamepad.focus("top.tasks")
        m.gamepad.handle(.confirm)
        try await waitForUI { m.tasksOpen }
    }

    /// 手机作业没走成的页面：每种写好的原因都放得下；没写的照作业层原句，长句换行
    func testPhoneFailureReasonsFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model
        try await library(fixture, [Self.game("fixture", "示例冒险", [:])])
        for code in PhoneJobPanel.failureSteps.keys.sorted() + ["other"] {
            var failed = JobSession(kind: .installUpdate, gameID: nil, name: "S2Arm", phase: .finished(.failed)); failed.failureCode = code
            failed.message = "这台 Mac 看到手机插着，但设备服务还没列出它：解锁手机，在弹出的框里点「信任」；还不行就拔掉重插一次。"
            failed.suggestion = "用数据线把这台 iPhone 连到这台 Mac，解锁后在设备上点「信任」；打开开发者模式（设置 → 隐私与安全性 → 开发者模式，开了要重启）；等 Xcode 菜单「窗口 → 设备与模拟器」里出现这台，再点一次「推到 iPhone」。"
            m.clearFinishedTasks(); m.recordTask(failed); m.openTasks()
            try await show("R04-X05-" + code, fixture, size: CGSize(width: 1440, height: 848)) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        }
    }

    /// 右上能按 × 关的提示，点别处、按手柄 B 都要关得掉；点在提示上不收；自己冒出来的刚出现时不被顺手一点收掉
    func testEveryToastCloses() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model
        try await library(fixture, [Self.game("fixture", "示例冒险", [:])])
        let host = NSHostingView(rootView: LauncherView(model: m, brand: "S2ARM").frame(width: 1440, height: 848).environmentObject(Localizer(.zh)).environment(\.padControls, fixture.navigation))
        let window = ClickCountingWindow(contentRect: CGRect(x: 80, y: 80, width: 1440, height: 848), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; UIStage.show(window)
        defer { window.close() }
        func cards() -> [CGRect] {   // 提示卡片在窗口里的位置
            func find(_ v: NSView) -> [ToastRegion.Host] { (v as? ToastRegion.Host).map { [$0] } ?? v.subviews.flatMap(find) }
            return find(host).map { $0.convert($0.bounds, to: nil) }
        }
        func click(_ at: CGPoint) async throws {
            let e = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.sendEvent(e)
            try await Task.sleep(for: .milliseconds(80))
        }
        let away = CGPoint(x: 700, y: 350)
        func side(_ phase: JobSession.Phase) { m.sideJobs = [.init(session: JobSession(kind: .moveGame, gameID: "other", name: "示例赛车", phase: phase))] }
        let toasts: [(name: String, show: () -> Void, gone: () -> Bool)] = [
            ("等别的作业", { m.libraryNotice = .init(kind: .waiting, key: "s2arm.notice.waitBusy", name: "示例赛车", detail: "export", action: "addGames") }, { m.libraryNotice == nil }),
            ("删除失败", { m.libraryNotice = .init(kind: .failed, key: "s2arm.notice.delete", name: "示例赛车") }, { m.libraryNotice == nil }),
            ("搬家做完", { side(.finished(.completed)) }, { m.sideJobs.isEmpty }),
            ("检查更新失败", { m.checkError = "network" }, { m.checkError == nil }),
        ]
        for toast in toasts {
            for pad in [false, true] {
                toast.show()
                try await waitForUI { !cards().isEmpty }
                try await settledUI(window, fixture.navigation, m.gamepad)
                let card = try XCTUnwrap(cards().first)
                try await click(CGPoint(x: card.midX, y: card.midY)); XCTAssertFalse(toast.gone(), "\(toast.name)：点在提示上不收")
                if toast.name != "等别的作业" { try await Task.sleep(for: .milliseconds(1100)) }
                if pad { m.gamepad.handle(.back) } else { try await click(away) }
                try await waitForUI { toast.gone() && cards().isEmpty }
            }
        }
        // 公告：点别处不收，手柄 B 收，不管它也会自己收
        func announce() async throws { m.notice = ["id": UUID().uuidString, "text": ["zh": "公告", "zh-Hans": "公告"]]; try await waitForUI { !cards().isEmpty } }
        try await announce(); try await Task.sleep(for: .milliseconds(1100)); try await click(away); try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(cards().isEmpty, "公告点别处不收")
        m.gamepad.handle(.back); try await waitForUI { cards().isEmpty }
        let seconds = LauncherView.noticeSeconds; defer { LauncherView.noticeSeconds = seconds }
        LauncherView.noticeSeconds = 1
        try await announce(); try await waitForUI { cards().isEmpty }; XCTAssertNotNil(m.notice, "自己收起的不算看过")
        // 点别处收提示的那一下照样往下传，不挡底下的按钮（不上屏的窗口里 SwiftUI 按钮不接合成鼠标，只看窗口有没有收到）
        toasts[0].show(); try await waitForUI { !cards().isEmpty }
        window.clicks = 0; try await click(away)
        XCTAssertNil(m.libraryNotice); XCTAssertEqual(window.clicks, 1, "点别处的那一下被提示吃掉了")
        m.checkError = "network"; try await waitForUI { !cards().isEmpty }
        try await click(away); XCTAssertNotNil(m.checkError, "刚冒出来的不被顺手一点收掉")
        m.checkError = nil
        side(.running); try await waitForUI { !cards().isEmpty }
        try await Task.sleep(for: .milliseconds(1100)); try await click(away); XCTAssertFalse(m.sideJobs.isEmpty, "正在做的不收")
    }

    private static func conflict(local: Date? = Date(), remote: Date? = Date().addingTimeInterval(-86_400)) -> CloudConflict {
        let head = SaveHead(device: "B", deviceName: "示例 MacBook", snapshot: "s", archiveSha256: "a", content: "c", clock: ["B": 1], savedAt: remote ?? .distantPast, bytes: 18_000_000, platform: "mac")
        return CloudConflict(game: "示例冒险", choices: [SaveSyncChoice(head: nil, deviceName: "示例 Mac", savedAt: nil, bytes: 20_000_000, platform: "mac"),
                                                      SaveSyncChoice(head: head, deviceName: head.deviceName, savedAt: remote, bytes: head.bytes, platform: "mac")], localSavedAt: local, reply: nil)
    }

    /// 较新的那份：时间都读得出、而且分得出先后才标
    func testCloudConflictMarksTheNewerSave() {
        let now = Date()
        XCTAssertEqual(Self.conflict(local: now, remote: now.addingTimeInterval(-60)).newest, 0)
        XCTAssertEqual(Self.conflict(local: now.addingTimeInterval(-60), remote: now).newest, 1)
        XCTAssertNil(Self.conflict(local: nil, remote: now).newest)
        XCTAssertNil(Self.conflict(local: now, remote: now).newest)
    }

    /// 问冲突：答哪份回哪份；没点按钮就关掉、又来一张，都按「稍后」回，同步不会一直等
    func testCloudConflictAlwaysAnswers() async throws {
        let fixture = try SettingsFixture(); defer { fixture.remove() }
        let m = fixture.model, choices = Self.conflict().choices
        func ask() async throws -> Task<SaveSyncChoice?, Never> {
            let before = m.cloudConflict.map(ObjectIdentifier.init)
            let task = Task { await m.askCloudConflict("fixture", choices) }
            for _ in 0..<200 where m.cloudConflict.map(ObjectIdentifier.init) == before { try await Task.sleep(nanoseconds: 5_000_000) }
            return task
        }
        let first = try await ask()
        m.cloudConflict?.answer(choices[1]); m.cloudConflict?.answer(nil)
        let picked = await first.value
        XCTAssertEqual(picked, choices[1])
        let second = try await ask(), third = try await ask()
        let dropped = await second.value
        XCTAssertNil(dropped)
        m.cloudConflict?.answer(nil)
        let later = await third.value
        XCTAssertNil(later)
    }

    /// 别的款在出包 / 在搬：这一款照样能准备、能排队，排上了能取消；从 iPhone 删除没成写在同一个弹窗里
    func testQueueAndRemoveFailureFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model, wide = CGSize(width: 1440, height: 900)
        let page = { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        func hold(_: EventSink) async throws -> String? { try await Task.sleep(for: .seconds(600)); return nil }
        let fresh: [String: Any] = ["ready": false, "iphoneReady": false, "androidReady": false, "needsPreparation": true]
        try await library(fixture, [Self.game("fixture-1", "示例赛车", fresh), Self.game()])
        let game = try XCTUnwrap(m.games.first { $0.id == "fixture-1" })
        var export = JobSession(kind: .export, gameID: "fixture", name: "示例冒险"); export.export = ExportRun(platforms: [.mac])
        m.session = export
        try await show("R01-X21-home-other-exporting", fixture, size: wide, page)
        for p in ExportPlatform.allCases where m.exportTargets.contains(p) != (p == .mac) { m.toggleExport(p) }
        m.exportFor = game.id
        XCTAssertNil(m.exportBlocker(game), "别款在出包不挡这一款")
        try await show("R03-X14-export-queue", fixture, size: wide, page)
        XCTAssertNil(m.export(game)); m.closeTasks(); XCTAssertEqual(m.exportQueueAhead(game.id), "示例冒险")
        m.selectedID = game.id
        try await show("R01-X22-home-queued", fixture, size: wide, page)
        m.cancelQueuedExport(game.id)
        XCTAssertTrue(m.exportQueue.isEmpty); XCTAssertEqual(m.session?.gameID, "fixture", "取消排队不动正在出的那款")
        m.session = nil
        m.start(JobSession(kind: .moveGame, gameID: "fixture", name: "示例冒险"), hold)
        XCTAssertNil(m.exportBlocker(game), "别款在搬不挡这一款"); XCTAssertTrue(m.mustQueue(game.id))
        try await show("R01-X23-home-other-moving", fixture, size: wide, page)
        m.session = nil
        try await library(fixture, [Self.game("fixture", "示例冒险", ["downstream": ["id": "demo", "name": "Demo", "eligible": true, "targets": ["ios"],
            "copy": ["zh": ["title": "选择运行方案", "body": "这款有专门的优化方案，包含下面这些调整", "points": ["兼容 iPhone 图形功能", "修正远处画面错误", "存档与原版方案共用"],
                            "recommend": "使用推荐方案", "original": "使用原版方案"]]]])])
        try await show("R12-X04-downstream", fixture) { AnyView(DownstreamConfirmSheet(model: m, gameID: "fixture", zh: true, originalTitle: "使用原版", recommendTitle: "使用推荐")) }
        // 别款搬完，排着的这款自动接上
        m.session = nil
        m.start(JobSession(kind: .moveGame, gameID: "fixture", name: "示例冒险")) { _ in try await Task.sleep(for: .milliseconds(200)); return nil }
        XCTAssertNil(m.export(game)); XCTAssertTrue(m.exportQueued(game.id))
        try await waitForUI { !m.exportQueued(game.id) && m.session?.kind == .export && m.session?.gameID == game.id }
    }

    func testPhoneConsoleFitsInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model, wide = CGSize(width: 1440, height: 900), narrow = CGSize(width: 800, height: 900)
        let page = { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        let ids = ["fixture", "fixture-1", "fixture-2", "fixture-3"]
        try await library(fixture, [Self.game("fixture", "示例冒险：名字很长的测试游戏"), Self.game("fixture-1", "示例赛车"), Self.game("fixture-2", "示例游戏三"), Self.game("fixture-3", "示例游戏四")])
        func phone(_ states: [PhoneOverview.GameState], candidates: [PhoneOverview.Candidate] = [], choice: Bool = false, by: PhoneOverview.InstalledBy = .launcher, actions: [String] = ["handOverIdentity"], older: String? = "0.8.5") -> PhoneOverview {
            var one = PhoneOverview.Phone(device: "D1", name: "我的 iPhone 17 Pro Max", installed: true, shellCurrent: true, bundleId: "io.s2arm.games.teamfixa", signedAt: nil, free: true,
                expiresAtEstimate: Date().addingTimeInterval(5 * 86400 - 60), online: .some("usb"), lastSeen: nil, signMode: .appleId,
                games: zip(ids, states).map { .init(gameId: $0.uppercased(), state: $1, reasons: $1 == .suggested ? ["rewriter"] : [], dataOnComputer: true) }, installedBy: by, actions: actions, needsChoice: choice, candidates: candidates)
            one.version = "0.8.6"; one.previousVersion = older
            return PhoneOverview(phones: [one])
        }
        let two: [PhoneOverview.Candidate] = [.init(bundleId: "io.s2arm.games.teamfixa", team: "TEAMFIXA", byThisLauncher: true, identityTeam: "TEAMFIXA"),
                                              .init(bundleId: "com.altstore.s2arm.TEAMFIXB", team: "TEAMFIXB", byThisLauncher: false, identityTeam: nil)]
        func console(_ name: String, _ size: CGSize, _ overview: PhoneOverview, picked: Set<String> = [], android: [[String: Any]] = [], open: Bool = false) async throws {
            try await show(name, fixture, size: size, act: { window in   // 首页一出来焦点会回到游戏卡，出来后再选总控台
                m.selectedID = S2ArmLauncherModel.consoleID
                m.gamepad.focus("card." + S2ArmLauncherModel.consoleID)
                try await waitForUI { m.gamepad.focusedID == "card." + S2ArmLauncherModel.consoleID }
                m.phoneOverview = overview; m.consoleSelection = picked; m.consoleAndroidSelection = picked; m.androidPhones = android
                XCTAssertTrue(m.consoleSelected)
                // 手柄走得到：页顶切换手机和刷新（没连过手机的介绍页没有页顶）
                try await settledUI(window, fixture.navigation, m.gamepad)
                let reach = Set(m.gamepad.controlTargets(in: window).map(\.id))
                if !overview.phones.isEmpty || !android.isEmpty { XCTAssertTrue(reach.isSuperset(of: ["console.phonePicker", "console.refresh"]), "\(name)：\(reach)") }
                if open {
                    m.gamepad.focus("console.phonePicker"); m.gamepad.handle(.confirm)
                    try await waitForUI { m.gamepad.controlTargets(in: window).contains { $0.id.hasPrefix("dropdown.") } }
                }
            }, page)
        }
        let latest = phone([.latest, .latest, .latest, .latest]), choose = phone([.suggested, .suggested, .notPushed, .needsData], candidates: two, choice: true, actions: [])
        let external = phone([.suggested, .latest, .notPushed, .needsData], by: .external, actions: ["exportShellIpa", "pushS2arm", "exportS2arm", "handOverIdentity"])
        try await console("R02-03-console-intro", wide, PhoneOverview(phones: []))
        m.lastPhoneSession = JobSession(kind: .installUpdate, gameID: nil, name: "S2Arm", phase: .finished(.failed), failureCode: "device_not_connected")
        try await console("R02-X01-console-connect-failed", wide, PhoneOverview(phones: []))
        m.lastPhoneSession = nil
        try await console("R02-01-console", wide, latest)
        var pushing = JobProgress(); pushing.ingest(EngineEvent(ev: "begin", t: 0, code: nil, severity: .info, fields: ["i": 2, "n": 4]))
        var updating = JobSession(kind: .pushSelected, gameID: nil, name: "S2Arm", progress: pushing); updating.device = TaskDevice(id: "D1", name: "我的 iPhone 17 Pro Max", kind: "iPhone")
        updating.pushes = [PushItem(id: "FIXTURE", name: "示例冒险", state: .done), PushItem(id: "FIXTURE-1", name: "示例赛车", state: .running),
                           PushItem(id: "FIXTURE-2", name: "示例游戏三", state: .failed, code: "device_locked"), PushItem(id: "FIXTURE-3", name: "示例游戏四")]
        m.phoneSession = updating; m.consolePushing = "FIXTURE-1"
        try await console("R02-04-console-updating", wide, phone([.latest, .suggested, .suggested, .suggested]), picked: ["FIXTURE", "FIXTURE-1", "FIXTURE-2", "FIXTURE-3"])
        m.phoneSession = nil; m.consolePushing = nil
        try await console("R02-05-console-narrow", narrow, latest)
        try await console("R02-X04-console-no-older", wide, phone([.latest], older: nil))
        try await console("R02-02-console-choose", wide, choose)
        try await console("R02-02-console-choose-narrow", narrow, choose)
        try await console("R02-02-console-external", wide, external, picked: ["FIXTURE", "FIXTURE-2"])
        try await console("R02-02-console-external-narrow", narrow, external, picked: ["FIXTURE", "FIXTURE-2"])
        let pixel: [String: Any] = ["serial": "A1", "state": "device", "model": "Pixel 9 Pro", "games": [["gameId": "fixture", "matchesLibrary": true], ["gameId": "fixture-1", "matchesLibrary": false]]]
        let locked: [String: Any] = ["serial": "A2", "state": "unauthorized", "model": "Galaxy S25 Ultra"], none = PhoneOverview(phones: [])
        try await console("R02-X02-console-android", wide, none, picked: ["FIXTURE", "FIXTURE-1"], android: [pixel])
        try await console("R02-X02-console-android-narrow", narrow, none, picked: ["FIXTURE", "FIXTURE-1"], android: [pixel])
        try await console("R02-X02-console-android-waiting", narrow, none, android: [locked])
        try await console("R02-X02-console-switch-android", wide, none, android: [pixel, locked], open: true)
        try await console("R02-04-console-switch", wide, latest, android: [pixel, locked], open: true)
        try await console("R02-X03-console-help", CGSize(width: 1440, height: 1200), latest)
    }

    /// N20 签署管理的每一步、N27 总控台里的 Apple TV、设置里各设备的签署
    func testSigningAndTVFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model, info = DeviceSigningTests.phone
        try await library(fixture, [Self.game("fixture", "示例冒险", ["appleTvReady": true]), Self.game("fixture-1", "示例赛车", ["appleTvReady": true]), Self.game("fixture-2", "示例游戏三"), Self.game("fixture-3", "示例游戏四")])
        fixture.runner.overrides["devCert"] = ["imported": true, "active": true, "cert": Self.cert]
        let iphone = TaskDevice(id: "P1", name: "我的 iPhone", kind: "iPhone"), tv = TaskDevice(id: "T1", name: "客厅 Apple TV", kind: "Apple TV")
        let two: [PhoneOverview.Candidate] = [.init(bundleId: "a", team: "A", byThisLauncher: true, identityTeam: nil), .init(bundleId: "b", team: "B", byThisLauncher: false, identityTeam: nil)]
        var one = Self.device("P1", "我的 iPhone", candidates: two)
        one.signing = SigningBrief(result: ["mode": "appleId", "account": "player@example.com", "team": "ABCDE12345", "teamName": "示例团队"])
        m.phoneOverview = PhoneOverview(phones: [one])
        func sheet(_ name: String, _ device: TaskDevice, _ result: [String: Any]) async throws {
            fixture.runner.overrides["signingInfo"] = result
            try await show(name, fixture) { AnyView(DeviceSigningSheet(model: m, target: SigningTarget(device: device, host: "main"))) }
        }
        try await sheet("R20-01-signing", iphone, info)
        try await sheet("R20-02-signing-one-team", iphone, info.merging(["teams": [["id": "ABCDE12345", "name": "示例团队", "free": true]]]) { $1 })
        try await sheet("R20-03-signing-expired", iphone, info.merging(["teams": [[String: Any]](), "problem": "apple_session_expired"]) { $1 })
        m.phoneOverview = PhoneOverview(phones: [Self.device("P1", "我的 iPhone", installed: false, online: nil)])
        try await sheet("R20-04-signing-new-phone", iphone, ["mode": "appleId", "teams": [[String: Any]](), "apps": [[String: Any]](), "certs": [[String: Any]]()])
        m.phoneOverview = PhoneOverview(phones: [one])
        try await sheet("R20-05-signing-tv", tv, DeviceSigningTests.tv)
        func step(_ name: String, _ device: TaskDevice = iphone, _ result: [String: Any]? = nil, prepare: (DeviceSigningState) async throws -> Void = { _ in }, _ page: (DeviceSigningState) -> AnyView) async throws {
            fixture.runner.overrides["signingInfo"] = result ?? info
            let state = DeviceSigningState(model: m, target: SigningTarget(device: device, host: "main"))
            state.load()
            try await waitForUI { !state.loading }
            try await prepare(state)
            try await show(name, fixture) { page(state) }
        }
        try await step("R20-06-teams") { AnyView(SigningPickSheet(state: $0, certs: false)) }
        try await step("R20-07-team-id", tv, DeviceSigningTests.tv) { AnyView(SigningTeamIDSheet(state: $0)) }
        try await step("R20-08-move", prepare: { $0.draft?.team = "FGHIJ67890" }) { AnyView(SigningMoveSheet(state: $0)) }
        let removal = { (s: DeviceSigningState) in AnyView(DeviceRemovalSheet(model: m, state: s)) }
        try await step("R20-09-remove-device", prepare: { $0.ask(.device) }, removal)
        try await step("R20-10-delete-app", prepare: { $0.ask(.app($0.draft!.apps[0])) }, removal)
        fixture.runner.overrides["deviceForget"] = ["stayAt": 0.4, "event": ["current": "FIXTURE-1", "stageIndex": 2, "stageCount": 4, "done": 1, "total": 3]]
        try await step("R20-11-removing", prepare: { s in s.ask(.device); s.uninstall = true; s.remove(); try await waitForUI { s.current == "FIXTURE-1" } }, removal)
        fixture.runner.overrides["deviceForget"] = ["stayAt": 0.9, "event": ["installing": true, "stageIndex": 3, "stageCount": 4]]
        try await step("R20-11-deleting", prepare: { s in
            s.ask(.device); s.uninstall = true; s.remove()
            try await waitForUI { s.locked }
            XCTAssertTrue(s.showsProgress)
        }, removal)
        fixture.runner.overrides["deviceForget"] = ["failCode": "save_backup_failed", "message": "x", "facts": ["gameId": "FIXTURE-1", "locked": true]]
        try await step("R20-12-backup-failed", prepare: { s in s.ask(.device); s.uninstall = true; s.remove(); try await waitForUI { !s.removing } }, removal)

        let row: [String: Any] = ["id": "T1", "name": "客厅 Apple TV", "online": true, "installed": true, "version": "0.8.5", "current": false, "teamName": "Example Studio", "backupAt": Date().timeIntervalSince1970 - 720,
                                  "expiresAtEstimate": Date().timeIntervalSince1970 + 200 * 86400, "games": [["gameId": "FIXTURE", "matchesLibrary": true], ["gameId": "FIXTURE-1", "matchesLibrary": false]]]
        fixture.runner.overrides["tvDevices"] = ["devices": [row]]
        fixture.runner.overrides["phoneOverview"] = ["phones": [[String: Any]]()]
        func console(_ name: String, _ size: CGSize, open: Bool = false) async throws {
            try await show(name, fixture, size: size, act: { window in
                m.selectedID = S2ArmLauncherModel.consoleID
                m.gamepad.focus("card." + S2ArmLauncherModel.consoleID)
                try await waitForUI { m.gamepad.focusedID == "card." + S2ArmLauncherModel.consoleID }
                m.phoneOverview = PhoneOverview(phones: open ? [one] : [])
                m.appleTVs = [row]; m.consoleTVSelection = ["FIXTURE-1", "FIXTURE-2"]
                m.switchConsole(to: open ? .iphone("P1") : .appleTV("T1"))
                try await settledUI(window, fixture.navigation, m.gamepad)
                if open {
                    m.gamepad.focus("console.phonePicker"); m.gamepad.handle(.confirm)
                    try await waitForUI { m.gamepad.controlTargets(in: window).contains { $0.id.hasPrefix("dropdown.") } }
                }
            }, { AnyView(LauncherView(model: m, brand: "S2ARM")) })
        }
        try await console("R20-13-console-tv", CGSize(width: 1440, height: 900))
        try await console("R20-14-console-tv-narrow", CGSize(width: 800, height: 900))
        m.phoneOverview = PhoneOverview(phones: [one])
        try await console("R20-15-console-switch", CGSize(width: 1440, height: 900), open: true)
        fixture.runner.overrides["phoneOverview"] = nil
        try await show("R20-16-settings", fixture, act: { _ in m.phoneOverview = PhoneOverview(phones: [one]); m.appleTVs = [row]; fixture.navigation.focus("settings.tab.iphone"); fixture.navigation.handle(.confirm) }) { AnyView(EnvironmentView(model: m)) }
        var heights = Set<CGFloat>()
        func fresh(_ name: String, _ result: [String: Any], act: ((NSWindow) async throws -> Void)? = nil) async throws {
            fixture.runner.overrides["signingInfo"] = DeviceSigningTests.fresh.merging(result) { $1 }
            try await show(name, fixture, act: { window in
                try await waitForUI { fixture.navigation.controlTargets(in: window).contains { $0.id == "sign.account" } }
                heights.insert(window.contentView!.fittingSize.height); try await act?(window)
            }) { AnyView(DeviceSigningSheet(model: m, target: .newDevices(host: "main"))) }
        }
        let single = [["id": "ABCDE12345", "name": "示例团队", "free": true]], none = [[String: Any]]()
        try await fresh("R20-17-default-empty", ["account": "", "team": "", "teamName": "", "teams": none, "certs": none])
        try await fresh("R20-18-default-one-team", ["teams": single])
        try await fresh("R20-19-default-teams", [:]) { _ in
            fixture.navigation.focus("sign.team"); fixture.navigation.handle(.confirm); try await Task.sleep(for: .milliseconds(100))
            fixture.navigation.focus("sign.team")
        }
        try await fresh("R20-20-default-expired", ["teams": none, "problem": "apple_session_expired"])
        try await fresh("R20-21-default-long", ["account": "example.player.with.a.very.long.account.name.that.never.ends.mail@example.com", "team": "FGHIJ67890",
                                                "teams": [["id": "FGHIJ67890", "name": "Example International Interactive Entertainment and Publishing Studio", "free": false], single[0]]])
        try await fresh("R20-22-default-long-expired", ["account": "example.player.with.a.very.long.account.name.mail@example.com", "teams": none, "problem": "apple_session_expired"])
        try await fresh("R20-23-default-focus-option", [:]) { _ in fixture.navigation.focus("sign.devCert") }
        try await fresh("R20-24-default-focus-selected", [:]) { _ in fixture.navigation.focus("sign.appleId") }
        try await fresh("R20-25-default-focus-account", [:]) { _ in fixture.navigation.focus("sign.account") }
        XCTAssertEqual(heights.count, 1, "四种状态一样高：\(heights)")
    }

    /// 导航照画面顺序走；换了选项，焦点留在刚选的那一项，收起的面板里的按钮走不到；详情在右边
    func testSigningMethodsAreWalkedInOrder() async throws {
        let f = try SettingsFixture(), pad = f.navigation; defer { f.remove() }
        f.runner.overrides["signingInfo"] = DeviceSigningTests.fresh
        try await show("R42-signing-walk", f, act: { window in
            @MainActor func ids() -> [String] { pad.controlTargets(in: window).map(\.id) }
            try await waitForUI { ids().contains("sign.team") }
            @MainActor func go(_ key: LauncherPadAction, _ want: String) async throws {
                pad.handle(key); try await settledUI(window, pad)
                XCTAssertEqual(pad.focusedID, want, "\(key)")
            }
            pad.focus("sign.appleId")
            for id in ["sign.account", "sign.team", "sign.devCert", "sign.external"] { try await go(.down, id) }
            try await go(.up, "sign.devCert"); try await go(.right, "sign.details"); try await go(.left, "sign.devCert")
            for id in ["sign.team", "sign.account", "sign.appleId"] { try await go(.up, id) }
            pad.focus("sign.external"); try await go(.confirm, "sign.external")
            try await waitForUI { !ids().contains("sign.account") }
            try await go(.up, "sign.devCert"); try await go(.up, "sign.appleId")
        }) { AnyView(DeviceSigningSheet(model: f.model, target: .newDevices(host: "main"))) }
    }

    static func device(_ id: String, _ name: String, installed: Bool = true, by: PhoneOverview.InstalledBy = .launcher, online: String? = "usb", candidates: [PhoneOverview.Candidate] = []) -> PhoneOverview.Phone {
        .init(device: id, name: name, installed: installed, shellCurrent: true, bundleId: "io.s2arm.games.teamfixa", signedAt: nil, free: true, expiresAtEstimate: nil, online: .some(online),
              lastSeen: nil, signMode: .appleId, games: [], installedBy: by, actions: [], needsChoice: false, candidates: candidates)
    }

    /// 出包页两个用例共用的起点（12-26 从一个用例拆成两个：一个用例 138 张图、单独 52 秒，门禁按用例分进程并行时一个进程独长）。
    ///   「出包时打入」勾着是缺省。别的用例会改它、几份测试同时跑时会串过来；这里只在本进程里当作勾着。返回的 done 在用例末尾调：还原、删夹具
    private func exportFixture() async throws -> (SettingsFixture, done: () -> Void) {
        let defaults = UserDefaults.standard, arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(arguments.merging(["S2ASGradeOff.fixture": false]) { $1 }, forName: UserDefaults.argumentDomain)
        let fixture = try SettingsFixture()
        let done = { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain); fixture.remove() }
        fixture.runner.overrides["patchMatch"] = ["build": "ABCD", "exact": ["fps": 1, "res": 1], "others": [], "ownWiden": false]
        do { try await library(fixture, [Self.game("fixture", "示例冒险", ["appleTvReady": true])]) } catch { done(); throw error }
        fixture.runner.overrides["androidDevices"] = ["enabled": true, "devices": [["serial": "A1", "state": "device", "model": "Pixel 9"]]]
        fixture.runner.overrides["tvDevices"] = ["devices": [["id": "T1", "name": "客厅的 Apple TV", "online": true], ["id": "T2", "name": "卧室", "online": false]]]
        return (fixture, done)
    }

    /// 出包页主体与签名方式弹窗
    func testExportPagesFitInEveryLanguage() async throws {
        let (fixture, done) = try await exportFixture()
        defer { done() }
        let m = fixture.model, wide = CGSize(width: 1440, height: 900), narrow = CGSize(width: 800, height: 680)
        let page = { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        func choose(_ ids: [String]) { for p in ExportPlatform.allCases where m.exportTargets.contains(p) != ids.contains(p.rawValue) { m.toggleExport(p) } }
        m.exportFor = "fixture"
        choose(["mac", "ios"])
        try await show("R03-01-export", fixture, size: wide, page)
        choose(["mac", "ios", "android", "tvos"])
        try await show("R03-02-export-all", fixture, size: CGSize(width: 1440, height: 1300), page)
        try await show("R03-03-export-narrow", fixture, size: narrow, page)
        choose([])
        fixture.runner.overrides["patchMatch"] = ["build": "", "exact": [:], "others": [["version": "1.1.0", "cats": ["fps", "gfx"]]], "ownWiden": false]
        try await show("R03-X07-export-none", fixture, size: wide, page)
        m.exportFor = nil

        func sheet(_ name: String, sign: String, layout: String, picked: Set<String> = []) async throws {
            try await show(name, fixture) { AnyView(ExportSheetView(model: m, request: ExportSheetRequest(gameID: "fixture"), refreshOnAppear: false, sign: sign, layout: layout, picked: picked)) }
        }
        let info: [String: Any] = ["mode": "device", "signMode": "appleId", "signChoice": "appleId", "layout": "standalone", "recommend": "standalone", "recommendWhy": "distribution",
                                   "standaloneHints": ["appleId": "appleId", "devCert": "explicit", "none": "external"]]
        m.installMode = InstallModeInfo(result: info)
        m.appleAccount = AppleAccount(account: "player@example.com", team: "ABCDE12345", teamName: "示例团队", free: true)
        m.exportPhones = [Self.device("P1", "我的 iPhone"), Self.device("P2", "iPad", installed: false)]
        try await sheet("R03-04-sheet-appleid", sign: "appleId", layout: "standalone", picked: ["P1"])
        try await sheet("R03-05-sheet-cert", sign: "devCert", layout: "standalone")
        try await sheet("R03-06-sheet-selfsign", sign: "none", layout: "shell")
        m.exportPhones = []; m.appleAccount = AppleAccount()
        try await sheet("R03-X02-sheet-nodevice", sign: "appleId", layout: "shell")
    }

    /// 安卓 / Apple TV 出包弹窗与 Apple ID 登录：接着上一个用例末尾的状态（出包页没选平台、签名信息在、没登录、没手机）
    func testDeviceExportAndLoginFitInEveryLanguage() async throws {
        let (fixture, done) = try await exportFixture()
        defer { done() }
        let m = fixture.model
        for p in ExportPlatform.allCases where m.exportTargets.contains(p) { m.toggleExport(p) }
        fixture.runner.overrides["patchMatch"] = ["build": "", "exact": [:], "others": [["version": "1.1.0", "cats": ["fps", "gfx"]]], "ownWiden": false]
        m.installMode = InstallModeInfo(result: ["mode": "device", "signMode": "appleId", "signChoice": "appleId", "layout": "standalone", "recommend": "standalone", "recommendWhy": "distribution",
                                                 "standaloneHints": ["appleId": "appleId", "devCert": "explicit", "none": "external"]])
        m.exportPhones = []; m.appleAccount = AppleAccount()
        let connect = {
            m.androidPhones = [["serial": "A1", "state": "device", "model": "Pixel 9"]]
            m.appleTVs = [["id": "T1", "name": "客厅的 Apple TV", "online": true], ["id": "T2", "name": "卧室", "online": false]]
        }
        connect()
        try await library(fixture, [Self.game("fixture", "示例冒险", ["appleTvReady": true, "androidReady": false])])
        try await show("R03-X03-android", fixture, act: { window in
            XCTAssertFalse(fixture.navigation.controlTargets(in: window).contains { $0.id == "androidsheet.package" || $0.id.hasPrefix("androidsheet.use.") },
                           "没出过包：不放打开文件夹的按钮，也没有沿用可选")
        }) { AnyView(DeviceExportSheet(model: m, request: .init(kind: .android, gameID: "fixture"), refreshOnAppear: false)) }
        try await show("R03-X05-appletv", fixture) { AnyView(DeviceExportSheet(model: m, request: .init(kind: .appleTV, gameID: "fixture"), refreshOnAppear: false)) }
        // 出过包：已是最新 / 有更新 / 没接手机又有更新
        func packed(_ update: [String]) async throws {
            try await library(fixture, [Self.game("fixture", "示例冒险", ["appleTvReady": true, "android": ["update": update]])])
            try await waitForUI { m.games.first?.androidUpdate == update }
        }
        let on: (Bool?) -> [[String: Any]] = { same in same.map { [["gameId": "FIXTURE", "matchesLibrary": $0]] } ?? [] }
        m.androidPhones = [["serial": "a1", "state": "device", "model": "Pixel Probe", "games": on(true)], ["serial": "a2", "state": "device", "model": "Galaxy S25", "games": on(nil)],
                           ["serial": "a3", "state": "device", "model": "Xperia 1", "games": on(false)]]
        let android = { AnyView(DeviceExportSheet(model: m, request: .init(kind: .android, gameID: "fixture"), refreshOnAppear: false)) }
        try await packed([])
        try await show("R03-X09-android-latest", fixture, act: { window in
            let navigation = fixture.navigation
            navigation.focus("devicesheet.cancel"); navigation.handle(.left)
            XCTAssertEqual(navigation.focusedID, "androidsheet.package", "出过包：左下角能打开游戏库里那份")
            navigation.focus("androidsheet.phone")
        }, android)
        try await show("R03-X11-android-menu", fixture, act: { window in
            fixture.navigation.focus("androidsheet.phone.pick"); fixture.navigation.handle(.confirm)
            try await waitForUI { fixture.navigation.controlTargets(in: window).contains { $0.id == "dropdown.a3" } }
        }, android)
        try await show("R03-X12-android-folder-info", fixture, act: { window in
            let navigation = fixture.navigation
            navigation.focus("androidsheet.folder"); navigation.handle(.right)
            XCTAssertEqual(navigation.focusedID, "androidsheet.folder.info", "手柄从「导出到文件夹」往右先到 ⓘ")
            func tip() -> NSWindow? { UIStage.shared.children(of: window).first { $0.identifier?.rawValue == "launcher.tooltip" && UIStage.shared.isShown($0) } }
            navigation.handle(.confirm)
            try await waitForUI { tip() != nil }
            navigation.handle(.right)
            XCTAssertEqual(navigation.focusedID, "androidsheet.folder.choose", "再往右是「选择…」")
            try await waitForUI { tip() == nil }
            navigation.focus("androidsheet.folder.info"); navigation.handle(.left)
            XCTAssertEqual(navigation.focusedID, "androidsheet.folder", "往左回到勾选")
            navigation.handle(.right); navigation.handle(.confirm)
            try await waitForUI { tip() != nil }
        }, android)
        m.androidPhoneChoice = "a3"
        try await show("R03-X09-android-differs", fixture, android)
        m.androidPhoneChoice = nil
        try await packed(["game"])
        try await show("R03-X10-android-stale", fixture, android)
        try await show("R03-X13-android-stale-keep", fixture, act: { window in
            let navigation = fixture.navigation
            navigation.focus("androidsheet.phone.pick"); navigation.handle(.up)
            XCTAssertTrue(navigation.focusedID?.hasPrefix("androidsheet.use.") == true, "手柄往上走得到「沿用现有／重新出包」：\(navigation.focusedID ?? "nil")")
            navigation.focus("androidsheet.use.keep"); navigation.handle(.confirm)
        }, android)
        m.androidPhones = []
        try await show("R03-X10-android-stale-none", fixture, android)
        try await packed([])
        m.appleTVs = []; m.appleTVsLoaded = true
        try await show("R03-X04-android-none", fixture) { AnyView(DeviceExportSheet(model: m, request: .init(kind: .android, gameID: "fixture"), refreshOnAppear: false)) }
        try await show("R03-X06-appletv-none", fixture) { AnyView(DeviceExportSheet(model: m, request: .init(kind: .appleTV, gameID: "fixture"), refreshOnAppear: false)) }
        let login = { AnyView(AppleLoginSheet(model: m)) }
        m.appleLoginPhase = .idle
        try await show("R03-08-login", fixture, login)
        m.appleLoginPhase = .signingIn; m.appleLoginAsked(AppleLoginPrompt(taskId: "t", canSms: true))
        try await show("R03-09-login-code", fixture, login)
        m.appleAccount = AppleAccount(account: "player@example.com", team: "ABCDE12345", teamName: "示例团队", free: true)
        m.appleLoginPrompt = nil; m.appleLoginReason = "expired"; m.appleLoginPhase = .idle
        try await show("R03-10-login-expired", fixture, login)
        m.appleLoginReason = nil; m.appleLoginFailureCode = "apple_id_wrong"; m.appleLoginPhase = .failed(message: "x", suggestion: "")
        try await show("R03-X01-login-wrong", fixture, login)
    }

    /// 走到第 done 步的进度：事件和作业层发的同一套字段
    static func progress(_ stages: [String], count: Int, overall: Double, keychain: Bool = false) -> JobProgress {
        var p = JobProgress()
        for (k, name) in stages.enumerated() {
            p.ingest(EngineEvent(ev: "stage", t: Double(k), code: nil, severity: .info,
                                 fields: ["stage": name, "stageIndex": k + 1, "stageCount": count, "overall": overall, "keychainPrompt": keychain && k == stages.count - 1]))
        }
        return p
    }

    func testJobPagesFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model, wide = CGSize(width: 1440, height: 900), narrow = CGSize(width: 800, height: 680)
        try await library(fixture, [Self.game("fixture", "示例冒险", ["appleTvReady": true])])
        let ended = Date(), log = ["09:41 准备", "09:42 下载"]
        func play(_ name: String, _ size: CGSize, _ s: JobSession) async throws {
            m.playSession = s
            try await show(name, fixture, size: size) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
            m.playSession = nil
        }
        func main(_ name: String, _ size: CGSize, _ s: JobSession) async throws {
            m.session = s
            if case .finished = s.phase { m.recordTask(s) }
            m.openTasks()
            try await show(name, fixture, size: size) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
            m.session = nil; m.clearFinishedTasks(); m.closeTasks()
        }
        try await play("R04-01-playing", wide, JobSession(kind: .play, gameID: "fixture", name: "示例冒险", stage: "游戏运行中", gameStarted: ended, stages: ["校验运行文件", "游戏运行中"]))
        try await play("R04-02-ended", wide, JobSession(kind: .play, gameID: "fixture", name: "示例冒险", phase: .finished(.completed), ended: ended, gameStarted: ended.addingTimeInterval(-2520), playedBefore: 60000))
        try await play("R04-02-play-failed", narrow, JobSession(kind: .play, gameID: "fixture", name: "示例冒险", phase: .finished(.failed), message: "x", failureCode: "disk_full", suggestion: "清出空间后重试"))
        // iCloud 存档：开局前同步是第一步、结束后上传写在统计下面；传的时候「再玩一次」按不了，停上去有说明
        for (name, cloud) in [("checking", .checking), ("synced", .done), ("failed", .failed(Localizer().t("save.cloud.notDownloaded"))), ("conflict", .conflict)] as [(String, JobSession.CloudSync)] {
            try await play("R04-06-cloud-start-" + name, wide, JobSession(kind: .play, gameID: "fixture", name: "示例冒险", stage: cloud == .checking ? "" : "验证运行文件", cloud: cloud))
        }
        for (name, cloud) in [("uploading", .uploading), ("done", .done), ("failed", .failed(Localizer().t("save.cloud.notDownloaded"))), ("conflict", .conflict)] as [(String, JobSession.CloudSync)] {
            m.cloudSyncing = cloud == .uploading
            m.playSession = JobSession(kind: .play, gameID: "fixture", name: "示例冒险", phase: .finished(.completed), ended: ended, gameStarted: ended.addingTimeInterval(-2520), playedBefore: 60000, cloud: cloud)
            try await show("R04-06-cloud-end-" + name, fixture, size: wide, act: { window in
                func walk(_ v: NSView) -> [LauncherTooltipAnchor] { (v as? LauncherTooltipAnchor).map { [$0] } ?? v.subviews.flatMap(walk) }
                let again = walk(window.contentView!).first { a in Lang.all.contains { Localizer($0).t("s2arm.play.again.wait") == a.text } }
                XCTAssertEqual(again != nil, cloud == .uploading, "只有上传时有说明")
                XCTAssertEqual(m.gamepad.controlTargets(in: window).contains { $0.id == "play.again" }, cloud != .uploading)
                XCTAssertTrue(m.gamepad.controlTargets(in: window).contains { $0.id == "play.back" }, "游戏库随时能回")
            }) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        }
        m.cloudSyncing = false; m.playSession = nil
        m.cloudSyncing = true
        try await show("R04-06-cloud-home", fixture, size: wide) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        m.cloudSyncing = false
        // 玩着的时候回到首页：正在玩的这款写回到游戏，换到别的款写查看游戏
        try await library(fixture, [Self.game("fixture", "示例冒险", ["appleTvReady": true]), Self.game("other", "示例远航")])
        m.playSession = JobSession(kind: .play, gameID: "fixture", name: "示例冒险", stage: "游戏运行中", gameStarted: ended); m.playHidden = true
        for (name, id) in [("own", "fixture"), ("other", "other")] {
            m.selectedID = id
            try await show("R04-07-home-playing-" + name, fixture, size: wide) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        }
        m.playSession = nil
        try await library(fixture, [Self.game("fixture", "示例冒险", ["appleTvReady": true])])
        let tools = Self.progress(["下载"], count: 2, overall: 0.5)
        try await main("R04-05-metal", wide, JobSession(kind: .downloadMetal, gameID: nil, name: "Metal 工具链", stage: "下载", log: log, progress: tools, stages: ["下载"]))
        try await main("R04-05-metal-done", wide, JobSession(kind: .downloadMetal, gameID: nil, name: "Metal 工具链", phase: .finished(.completed), log: log, ended: ended))
        try await main("R04-05-metal-failed", narrow, JobSession(kind: .downloadIosPlatform, gameID: nil, name: "iOS 平台组件", phase: .finished(.failed), message: "存放游戏库的磁盘满了", log: log, failureCode: "disk_full", suggestion: "清出空间后重试", ended: ended))

        func export(_ name: String, _ size: CGSize, _ run: ExportRun, _ phase: JobSession.Phase, _ progress: JobProgress = JobProgress(), log: [String] = []) async throws {
            try await main(name, size, JobSession(kind: .export, gameID: "fixture", name: "示例冒险", phase: phase, log: log, progress: progress, export: run, started: ended.addingTimeInterval(-728), ended: ended))
        }
        let packing = Self.progress(["一键出包：翻译程序、预编着色器"], count: 1, overall: 0.37)
        try await export("R04-04-exporting", wide, ExportRun(platforms: [.ios]), .running, packing, log: log)
        try await export("R04-04-exporting-narrow", narrow, ExportRun(platforms: [.mac, .ios, .android, .tvos]), .running, packing, log: log)
        func done(_ ps: [ExportPlatform], _ outcome: ExportRun.Outcome) -> ExportRun { var r = ExportRun(platforms: ps); for p in ps { r.outcomes[p] = outcome }; return r }
        let ok = ExportRun.Outcome(state: .completed, output: "/tmp/out", appBytes: 48_000_000, packBytes: 11_200_000_000, seconds: 90)
        try await export("R04-06-done-ios", wide, done([.ios], ok), .finished(.completed))
        try await export("R04-X01-done-tv", wide, done([.tvos], ok), .finished(.completed))
        try await export("R04-06-done-all-narrow", narrow, done([.mac, .ios, .tvos], ok), .finished(.completed))
        let full = ExportRun.Outcome(state: .failed, message: "存放游戏库的磁盘满了", code: "disk_full", suggestion: "清出空间后重试")
        try await export("R04-07-failed", wide, done([.ios], full), .finished(.failed))
        try await export("R04-07-failed-narrow", narrow, done([.ios], full), .finished(.failed))
        try await export("R04-08-cancelled", wide, ExportRun(platforms: [.ios]), .finished(.cancelled))
        var android = ok; android.s2arm = "/tmp/a/x.s2arm"; android.img = "/tmp/a/x.img"; android.folder = "/tmp/S2Arm/Android/0100AAAA00000000"; android.packBytes = nil
        try await export("R04-09-android", wide, done([.android], android), .finished(.completed))
        var unsent = android; unsent.state = .failed; unsent.code = "android_install_failed"; unsent.installReason = "app_missing"
        try await export("R04-10-android-unsent", wide, done([.android], unsent), .finished(.failed))
        try await export("R04-10-android-unsent-narrow", narrow, done([.android], unsent), .finished(.failed))

        m.exportFlows["fixture"] = ExportFlow(gameID: "fixture", sign: "appleId", rows: [.init(device: "P1", kind: "iPhone", name: "我的 iPhone", state: .running), .init(device: "P2", kind: "iPad", name: "客厅", state: .queued)])
        let results = { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        m.openTasks(kind: .install)
        try await show("R04-11-installing", fixture, size: wide, results)
        m.exportFlows["fixture"] = ExportFlow(gameID: "fixture", sign: "appleId", rows: [
            .init(device: "P1", kind: "iPhone", name: "我的 iPhone", state: .done, next: [.key("app.done.open", "示例冒险")]),
            .init(device: "P2", kind: "iPad", name: "客厅", state: .failed, message: "找不到单独安装的 S2Arm", suggestion: "装好 S2Arm 后再重试", code: "shell_install_required"),
            .init(device: "folder", kind: nil, name: "", state: .done)])
        m.openTasks(kind: .install)
        try await show("R04-12-results", fixture, size: wide, results)
        m.exportFlows["fixture"] = nil; m.closeTasks()

        m.appleTVRun = AppleTVRun(gameID: "fixture", install: true, export: false, device: "T1", deviceName: "客厅", folder: nil)
        let steps = ["找签名账号与 Apple TV", "组 Apple TV 上的 S2Arm（不带游戏）", "申请 Apple TV 开发描述文件（第一次要几十秒）"]
        try await main("R04-X02-tv-installing", wide, JobSession(kind: .installTV, gameID: "fixture", name: "示例冒险", stage: steps[2], log: log, progress: Self.progress(steps, count: 6, overall: 0.5, keychain: true), stages: steps))
        m.appleTVRun?.packBytes = 11_200_000_000; m.appleTVRun?.free = true
        try await main("R04-X03-tv-done", wide, JobSession(kind: .installTV, gameID: "fixture", name: "示例冒险", phase: .finished(.completed), started: ended.addingTimeInterval(-252), ended: ended))
        try await main("R04-X04-tv-failed", wide, JobSession(kind: .installTV, gameID: "fixture", name: "示例冒险", phase: .finished(.failed), message: "连不上「客厅」", failureCode: "device_not_connected", suggestion: "确认 Apple TV 开着，并和这台 Mac 连同一个网络", ended: ended))
        try await main("R04-X04-tv-failed-narrow", narrow, JobSession(kind: .installTV, gameID: "fixture", name: "示例冒险", phase: .finished(.failed), message: "连不上「客厅」", failureCode: "container_stale", suggestion: "确认 Apple TV 开着，并和这台 Mac 连同一个网络", ended: ended))
        m.phoneSession = JobSession(kind: .installUpdate, gameID: nil, name: "S2Arm", stage: "签名", log: log, progress: Self.progress(["准备", "签名"], count: 4, overall: 0.4, keychain: true), stages: ["准备", "签名"])
        try await show("R04-03-phone-update", fixture, size: wide) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        m.phoneSession = nil
    }

    func testGameSettingsFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model
        try await library(fixture, [Self.game("fixture", "示例冒险")])
        let names = ["无限体力", "无限金钱", "道具不减少", "经验值加倍", "跳跃高度加倍", "移动速度加倍", "全部地图解锁", "时间暂停", "一击必胜", "商店免费", "天气固定", "自动存档"]
        let cheats: [[String: Any]] = names.enumerated().map { i, n in
            ["key": "a.txt/\(i)", "name": n, "enabled": i == 0 || i == 5, "ok": i != 7, "reason": i == 7 ? "这条金手指是给别的游戏版本的" : "", "from": i < 9 ? "library" : "player",
             "repo": "example/cheats", "author": i < 3 ? "Player A" : "Player B", "license": "MIT", "fixed": i == 2, "shared": i == 5 || i == 6]
        }
        var options: [String: Any] = [:]
        for item in try GameSettingsSpec.macItems() {
            options[item.id] = ["available": true, "value": item.type == "choice" ? (item.options.first?.value ?? "") as Any : true as Any] as [String: Any]
        }
        func community(_ list: [[String: Any]]) -> [String: Any] {
            ["mac": options, "cheats": ["items": list], "graphics": [["id": "ws", "label": "全螢幕", "enabled": true], ["id": "fps", "label": "帧率", "enabled": true, "result": "这个补丁没有生效"]],
             "mods": [["name": "Texture Pack", "enabled": true, "files": 12, "bytes": 48_000_000]]]
        }
        fixture.runner.overrides["community"] = community([])
        fixture.runner.overrides["communitySave"] = ["failCode": "disk_full", "message": "磁盘空间不足"]
        try await show("R06-X11-launch-unsaved", fixture, act: { window in   // 拨一个开关，没存成
            // 开关等设置读回来才有：机器忙时读取晚到（12-26 八进程并跑时红过一次），等它出现，不按画面落定猜
            @MainActor func findToggle() -> LauncherPadTarget? { fixture.navigation.controlTargets(in: window).first { $0.frame.width < 50 && !$0.id.hasSuffix(".info") } }
            try await waitForUI { findToggle() != nil }
            let toggle = try XCTUnwrap(findToggle())
            fixture.navigation.focus(toggle.id); fixture.navigation.handle(.confirm)
            for _ in 0..<100 where m.hints["磁盘空间不足"] == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNotNil(m.hints["磁盘空间不足"], "存不成要走到失败那一步")
        }) { AnyView(LaunchSettingsSheet(model: m, gameID: "fixture")) }
        fixture.runner.overrides["communitySave"] = nil
        try await show("R06-01-launch", fixture) { AnyView(LaunchSettingsSheet(model: m, gameID: "fixture")) }
        let failing = AnyView(LaunchSettingsSheet(model: m, gameID: "fixture"))
        fixture.runner.overrides["community"] = ["failCode": "community_write_failed"]
        try await show("R06-X10-launch-unread", fixture) { failing }
        fixture.runner.overrides["community"] = community(cheats)
        try await show("R06-02-launch-cheats", fixture) { AnyView(LaunchSettingsSheet(model: m, gameID: "fixture")) }
        for (name, layer) in [("R06-X05-cheats", LaunchLayer.cheats), ("R06-X04-patches", .patches)] {
            try await show(name, fixture) { AnyView(LaunchSettingsSheet(model: m, gameID: "fixture", layer: layer)) }
        }
        m.setSgrade("fixture", true)
        for (name, match) in [("R06-03", ["build": "D95EC48FFE269B6E", "exact": ["widescreen": 1, "fps": 1, "cheat": 12]]), ("R06-04", ["build": "D9", "ownWiden": true]),
                              ("R06-05", ["build": "D9", "port": true, "portVersions": ["2.7.4"]])] as [(String, [String: Any])] {
            fixture.runner.overrides["patchMatch"] = match
            try await show(name + "-sgrade", fixture) { AnyView(SGradeCard(model: m, gameID: "fixture").padding(24).launcherSheet(height: nil)) }
        }
        try await show("R06-06-input", fixture) { AnyView(InputSettingsSheet(model: m, gameID: "fixture")) }
        for (name, part) in [("R06-06-input-middle", 0.5), ("R06-06-input-end", 1)] {   // 滚到中间：上下两边都淡出；滚到底：只剩上边
            try await show(name, fixture, act: { Self.scroll($0, to: part) }) { AnyView(InputSettingsSheet(model: m, gameID: "fixture")) }
        }
        let saves = { AnyView(FreeSpaceView(model: m, entry: "fixture", tab: .saves)) }
        try await show("R06-08-saves", fixture, saves)
        m.playSession = JobSession(kind: .play, gameID: "fixture", name: "示例冒险", stage: "游戏运行中")
        try await show("R06-X09-saves-playing", fixture, saves)
        m.playSession = nil
        try await show("R06-X06-tips", fixture) { AnyView(LauncherTipGallery().padding(24).launcherSheet(.compact, height: nil)) }
    }

    /// 存档分页（没有备份、几台、很多份、选取、各种备份和 iCloud 状态）和恢复弹窗的每一步：都用假作业，不碰真的存档
    func testSaveSheets() async throws { let f = try SettingsFixture(); defer { f.remove() }; try await saves(f) }

    private func saves(_ fixture: SettingsFixture) async throws {
        let m = fixture.model, long = "名字特别特别特别特别长的示例 iPad Pro 13 寸"
        for _ in 0..<100 where m.games.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let desk = m.saveDesk("fixture"), now = Date().timeIntervalSince1970
        let page = { AnyView(FreeSpaceView(model: m, entry: "fixture", tab: .saves)) }
        let tall = CGSize(width: 1280, height: 960)
        func set(_ op: String, _ answer: [String: Any]?) { fixture.runner.overrides[op] = answer }
        func shelf(_ n: Int, now current: Bool = true) -> [String: Any] {
            ["current": current ? ["bytes": 20_480, "at": now - 600] as Any : NSNull(), "folder": "/tmp", "version": 1, "backups": (0..<n).map { i in
                ["id": "b\(i)", "path": "/tmp/b\(i).s2asave", "kind": i == 1 ? "restore" : "manual", "at": now - 3_000 - Double(i) * 60_000, "bytes": 20_480 - i * 512, "version": i == 2 ? 2 : 1, "readable": i != 3, "same": i == 0,
                 "twinAt": i == 4 ? now - 63_000 as Any : NSNull()] as [String: Any] }]
        }
        func phones(_ n: Int) -> [String: Any] {
            ["games": [["gameId": "fixture", "backups": (0..<n).map { i in ["id": "p\(i)", "device": i % 3 == 2 ? "D2" : "D1", "deviceName": "x", "at": now - Double(i) * 47_000, "bytes": 19_000, "indexed": true] as [String: Any] }]], "keep": 10, "folder": "/tmp",
             "devices": [["device": "D1", "name": ""], ["device": "D2", "name": ""]]]
        }
        set("phoneOverview", ["phones": [["device": "D1", "name": "我的 iPhone", "installed": true, "shellCurrent": true, "online": "usb"], ["device": "D2", "name": long, "installed": true, "shellCurrent": true, "online": NSNull()]]])
        await m.loadPhoneOverview(probe: true)
        set("saveList", shelf(0)); set("phoneSaves", phones(0).merging(["devices": [["device": "D1", "name": ""]]]) { $1 })
        try await show("R06-S05-empty", fixture, size: tall, page)
        set("saveList", shelf(24)); set("phoneSaves", phones(15))
        func press(_ ids: String...) -> (NSWindow) async throws -> Void { { window in
            for id in ids {
                try await waitForUI { fixture.navigation.controlTargets(in: window).contains { $0.id == id } }
                fixture.navigation.focus(id); XCTAssertEqual(fixture.navigation.focusedID, id); fixture.navigation.activateFocused()
                try await Task.sleep(for: .milliseconds(250))
            }
        } }
        try await show("R06-S01-many", fixture, size: tall, page)
        try await show("R06-S01-short", fixture, size: CGSize(width: 900, height: 500), page)
        try await show("R06-S02-device", fixture, size: tall, act: press("saves.place.mac", "saves.place.D1"), page)
        try await show("R06-S07-trash", fixture, size: tall, act: { window in
            let pad = fixture.navigation
            try await waitForUI { pad.controlTargets(in: window).contains { $0.id == "saves.row.mac.b1" } }
            pad.focus("saves.row.mac.b0"); pad.handle(.down); XCTAssertEqual(pad.focusedID, "saves.row.mac.b1")
            pad.handle(.confirm); XCTAssertEqual(desk.source, .mac("b1")); XCTAssertNil(desk.restore)
            pad.handle(.up); XCTAssertEqual(pad.focusedID, "saves.row.mac.b0")
            pad.handle(.right); XCTAssertEqual(pad.focusedID, "saves.row.mac.b0.trash")
            pad.handle(.down); XCTAssertEqual(pad.focusedID, "saves.row.mac.b1")
            pad.handle(.right); XCTAssertEqual(pad.focusedID, "saves.row.mac.b1.trash")
            try await Task.sleep(for: .milliseconds(150))
        }, page)
        try await show("R06-S03-offline", fixture, size: tall, act: { window in
            let pad = fixture.navigation
            try await press("saves.place.mac")(window)
            pad.focus("saves.folder.D1"); pad.handle(.down); XCTAssertEqual(pad.focusedID, "saves.place.D2")
            pad.handle(.right); XCTAssertEqual(pad.focusedID, "saves.offline.D2")
            pad.handle(.right); XCTAssertEqual(pad.focusedID, "saves.folder.D2")
        }, page)
        try await show("R06-S04-source", fixture, size: tall, act: press("saves.source"), page)
        try await show("R06-S04-target", fixture, size: tall, act: press("saves.target"), page)
        // 备份：不弹窗，写在那一列
        for (name, op, answer) in [("running", "phoneSaveBackup", ["stayAt": 0.5]), ("same", "phoneSaveBackup", ["backup": "p0", "added": false]), ("none", "phoneSaveBackup", ["backup": ""]),
                                   ("wait", "phoneSaveBackup", ["stayAt": 0.0, "event": ["waiting": ["reason": "unlock", "seconds": 92]]]),
                                   ("failed", "phoneSaveBackup", ["failCode": "save_backup_failed"]), ("lost", "phoneSaveBackup", ["failCode": "device_disconnected"])] as [(String, String, [String: Any])] {
            m.saveDesks = [:]; set(op, answer)
            try await show("R06-S06-backup-" + name, fixture, size: tall, act: { _ in
                if m.saveDesk("fixture").backing["D1"]?.live != true { m.saveDesk("fixture").backUp("D1"); try await Task.sleep(for: .milliseconds(250)) }   // 每种语言各来一次；停在半路的那几种不会结束
            }, page)
            set(op, nil)
        }
        m.saveDesks = ["fixture": desk]
        // iCloud 的几种状态
        try m.setCloudFolder(URL(fileURLWithPath: "/tmp/s2a-gallery-cloud"))
        defer { try? m.setCloudFolder(nil); UserDefaults.standard.removeObject(forKey: "S2ASaveSync.last.s2a-gallery-cloud.fixture") }
        for (name, record) in [("fine", .init(result: .fine, at: Date())), ("conflict", .init(result: .conflict)), ("failed", .init(result: .failed, why: Localizer().t("save.cloud.notDownloaded")))] as [(String, S2ArmLauncherModel.CloudRecord)] {
            m.setCloudRecord(record, "fixture")
            try await show("R06-S07-cloud-" + name, fixture, size: tall, page)
        }
        // 恢复弹窗
        let sheet = { AnyView(SaveRestoreSheet(desk: desk, game: "示例冒险")) }
        await desk.load()
        for (name, source, target, op, answer) in [
            ("running", .mac("b0"), "D1", "phoneSaveRestore", ["stayAt": 0.5]), ("reading", .deviceNow("D1"), "mac", "phoneSaveBackup", ["stayAt": 0.6]),
            ("wait", .mac("b0"), "D1", "phoneSaveRestore", ["stayAt": 0.0, "event": ["waiting": ["reason": "unlock", "seconds": 92]]]),
            ("done", .mac("b0"), "D1", "phoneSaveRestore", ["indexed": true, "safetyBackup": "p1"]), ("failed", .mac("b0"), "D1", "phoneSaveRestore", ["failCode": "phone_app_running"]),
            ("lost", .mac("b0"), "D1", "phoneSaveRestore", ["failCode": "device_disconnected"]),
        ] as [(String, SaveSource, String, String, [String: Any])] {
            set(op, answer)
            desk.pick(source); desk.aim(target); desk.start(from: name == "reading" ? "我的 iPhone  目前的存档" : "这台 Mac  今天 13:05", to: target == "mac" ? "这台 Mac" : "我的 iPhone")
            try await Task.sleep(for: .milliseconds(200))
            try await show("R06-S08-restore-" + name, fixture, act: { window in
                guard ["reading", "wait"].contains(name) else { return }   // 读取中 / 等解锁：能停；停止在手柄副键上（93c0bef45c）
                for _ in 0..<100 where fixture.navigation.shortcutTargets(in: window)[.secondary]?.contains("saves.restore.stop") != true { try await Task.sleep(for: .milliseconds(20)) }
                XCTAssertTrue(fixture.navigation.shortcutTargets(in: window)[.secondary]?.contains("saves.restore.stop") == true, "恢复弹窗 \(name)：停止要在副键上")
            }, sheet)
            desk.stop(); try await Task.sleep(for: .milliseconds(100)); desk.finish()
            set(op, nil)
            if desk.restore != nil { XCTFail("恢复弹窗没有收掉：" + name) }
        }
        try await show("R06-S09-delete", fixture) { AnyView(SaveDeleteSheet(row: .init(id: .init(mac: false, backup: "p0"), at: Date(), bytes: 20_480, tag: ""), place: "我的 iPhone") { _ in }) }
        set("saveList", nil); set("phoneSaves", nil); set("phoneOverview", nil); m.phoneOverview = nil
    }

    func testUpgradeAndBatchFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model
        try await library(fixture, [Self.game("alpha", "示例冒险"), Self.game("beta", "示例赛车"), Self.game("gamma", "示例游戏三")])
        let scan = [["id": "alpha", "name": "示例冒险", "program": "saved", "total": 3, "patches": ["widescreen": 1, "fps": 1, "cheat": 2]],
                    ["id": "beta", "name": "示例赛车", "program": "saved", "total": 1, "patches": ["fps": 1]]].map(SGradeScanGame.init)
        func upgrade(_ states: [String: String] = [:], _ batch: SGradeBatch? = nil) -> AnyView {
            AnyView(InLanguage { lang in SGradeUpgradeBody(games: scan, failure: nil, zh: lang.hasPrefix("zh"), x: { BackendText.launcherText("sgrade.upgrade." + $0, language: lang) }, upgrade: { _ in }, close: {},
                                                           upgrading: Set(states.keys), batch: batch, states: states, progress: ["alpha": 0.37]) })
        }
        try await show("R09-01-upgrade", fixture) { upgrade() }
        try await show("R09-03-upgrading", fixture) { upgrade(["alpha": "running", "beta": "queued"], SGradeBatch(running: true, index: 1, count: 2)) }
        let page: () -> AnyView = { AnyView(InLanguage { BatchExportView(model: m, covers: CoverCache(), uiLanguage: $0) }) }
        let sizes = [("", CGSize(width: 1440, height: 848)), ("-narrow", CGSize(width: 900, height: 600))]
        m.androidPhones = [["serial": "a1", "model": "Pixel Probe", "state": "device"]]
        m.exportPhones = [Self.device("P1", "我的 iPhone"), Self.device("P2", "我的 iPad", online: nil)]
        m.batchUnrecognized = ImportSource.rows(in: ["sources": [["id": "bad", "path": "/x/示例损坏.nsp", "name": "示例损坏", "fileName": "示例损坏.nsp", "needsKeys": false,
                                                                  "status": "failed", "code": "source_incomplete", "reason": "", "diagnostic": ""]]])
        XCTAssertEqual(m.batchUnrecognized.count, 1)
        m.batchDraft = [BatchRow(id: "alpha", name: "示例冒险", picked: [.ios, .android]), BatchRow(id: "beta", name: "示例赛车 特别长的完整名称 年度完整收藏版", problem: "keys", picked: [.mac]),
                        BatchRow(id: "gamma", name: "示例游戏三")]
        for (tag, size) in sizes { try await show("R09-05-batch" + tag, fixture, size: size, page) }
        try await library(fixture, [Self.game("alpha", "示例冒险"), Self.game("beta", "示例赛车"), Self.game("gamma", "示例游戏三"), Self.game("delta", "示例游戏四", ["ready": false, "iphoneReady": false, "androidReady": false])])
        // 全部重新出包：关（一款建议重做）、开；最窄的窗口底栏四种款数放不下时先收剩余空间
        m.updateHints = ["ALPHA": ["settings"]]; m.batchUnrecognized = []
        m.batchDraft = [BatchRow(id: "alpha", name: "示例冒险", picked: [.ios, .android]), BatchRow(id: "beta", name: "示例赛车", picked: [.mac, .android]), BatchRow(id: "gamma", name: "示例游戏三", picked: [.android]),
                        BatchRow(id: "delta", name: "示例游戏四", picked: [.tvos, .android])]
        m.batchLocation = "/Volumes/Example 示例磁盘 很长的名字/S2Arm"; m.locations = [["id": "ext", "path": m.batchLocation, "volume": "Example 示例磁盘 很长的名字", "connected": true, "freeBytes": 183_000_000_000]].compactMap(StorageLocation.init)
        for (tag, size) in [("", sizes[0].1), ("-least", CGSize(width: 800, height: 600))] {
            m.batchRebuild = false; try await show("R09-06-rebuild-off" + tag, fixture, size: size, page)
            m.batchRebuild = true; try await show("R09-06-rebuild-on" + tag, fixture, size: size, page)
        }
        // Mac 都出好了：表头没有能勾的，但不变淡；打开全部重新出包就勾得了
        m.updateHints = [:]; m.batchRebuild = false; m.batchDraft = [BatchRow(id: "alpha", name: "示例冒险"), BatchRow(id: "beta", name: "示例赛车")]
        try await show("R09-07-latest", fixture, size: sizes[1].1.applying(.init(scaleX: 1.5, y: 1.4)), act: { window in
            @MainActor func open() -> Bool { fixture.navigation.controlTargets(in: window).contains { $0.id == "batch.all.mac" } }
            XCTAssertFalse(open())
            m.batchRebuild = true; try await waitForUI { open() }
            m.batchRebuild = false; try await waitForUI { !open() }
        }, page)
        m.androidPhones = []; m.exportPhones = []   // 没接手机：下拉照样在，选单里写怎么连上
        try await show("R09-05-nophone", fixture, size: sizes[1].1, page)
    }

    /// 原件不在：批量页（盘没接上、接回来）、出包页（停用开始）、没有 Apple TV、悬停提示
    func testMissingOriginalsFitInEveryLanguage() async throws {
        let (fixture, done) = try await exportFixture()
        defer { done() }
        let m = fixture.model, wide = CGSize(width: 1440, height: 900), narrow = CGSize(width: 900, height: 600)
        func files(_ name: String, _ mounted: Bool, _ count: Int = 1) -> [String: Any] {
            ["missing": ["x"], "missingFiles": (0..<count).map { ["name": "\(name) [0100000000001000][v\($0 * 65536)].nsp", "folder": "/Volumes/Example/\(name)", "volume": "Games", "mounted": mounted] as [String: Any] }]
        }
        let none: [String: Any] = ["iphoneReady": false, "androidReady": false]
        func games(_ away: Bool) -> [[String: Any]] {
            [Self.game("a", "示例冒险", (away ? files("示例冒险", false) : [:]).merging(none) { $1 }), Self.game("b", "示例赛车", ["ready": false]),
             Self.game("c", "示例海洋", (away ? files("示例海洋", false) : [:]).merging(["androidReady": false]) { $1 }), Self.game("d", "示例游戏三", away ? files("示例游戏三", false) : [:]),
             Self.game("e", "示例游戏四", files("示例游戏四", !away, 5).merging(none) { $1 }), Self.game("f", "示例游戏五", [:])]
        }
        m.exportPhones = [Self.device("P1", "我的 iPhone")]
        let batch: () -> AnyView = { AnyView(InLanguage { BatchExportView(model: m, covers: CoverCache(), uiLanguage: $0) }) }
        try await library(fixture, games(true)); m.openBatch(); try await waitForUI { !m.loading && !m.batchReading }
        for (tag, size) in [("", wide), ("-narrow", narrow)] { try await show("R21-01-batch-off" + tag, fixture, size: size, batch) }
        try await library(fixture, games(false))
        for (tag, size) in [("", wide), ("-narrow", narrow)] {
            m.batchDrivesBack = [BatchDrive(name: "Games", count: 3, back: true, restored: true)]
            try await show("R21-02-batch-back" + tag, fixture, size: size, batch)
        }
        // 选择新位置：核对中、还缺、停止、没有、全部找到、旧版、盘名很长、两块盘、文件被挪走；标题那一块一直一样高
        m.batchDrivesBack = []; try await library(fixture, games(true))
        let common = CGSize(width: 1100, height: 700)
        func relink(_ name: String, _ run: RelinkRun?) async throws {
            for (tag, size) in [("", wide), ("-common", common), ("-narrow", narrow)] {
                m.relink = run
                try await show("R42-" + name + tag, fixture, size: size, act: { window in
                    m.relink = run; try await Task.sleep(for: .milliseconds(80))
                    XCTAssertEqual(fixture.navigation.controlTargets(in: window).contains { $0.id == "originals.pick" }, name != "4-all", name + tag)
                }, batch)
            }
        }
        func run(_ found: [String], older: [String: String] = [:], running: Bool = false, stopped: Bool = false) -> RelinkRun {
            RelinkRun(ids: ["A", "C", "D"], export: false, step: RelinkStep(found: found, older: older), running: running, stopped: stopped)
        }
        try await relink("1-checking", run(["A"], running: true)); try await relink("2-left", run(["A", "C"])); try await relink("3-stopped", run(["A"], stopped: true))
        try await relink("4-all", run(["A", "C", "D"])); try await relink("5-nothing", run([])); try await relink("6-older", run([], older: ["A": "1.0.0"]))
        func away(_ id: String, _ volume: String, _ mounted: Bool = false) -> [String: Any] {
            Self.game(id, "示例" + id, ["missing": ["x"], "missingFiles": [["name": "a.nsp", "folder": "/Volumes/\(volume)/示例", "volume": volume, "mounted": mounted] as [String: Any]]].merging(none) { $1 })
        }
        for (name, rows) in [("7-long", [away("a", "Sauvegarde de jeux sur le disque externe"), away("b", "Sauvegarde de jeux sur le disque externe")]), ("8-two", [away("a", "Games"), away("b", "Old")]), ("9-moved", [away("a", "Games", true)])] {
            try await library(fixture, rows); m.openBatch(); try await waitForUI { !m.loading && !m.batchReading }; try await relink(name, nil)
        }
        m.leaveBatch(); m.relink = nil
        try await library(fixture, games(true))
        let page = { AnyView(LauncherView(model: m, brand: "S2ARM")) }
        func choose(_ ids: [String]) { for p in ExportPlatform.allCases where m.exportTargets.contains(p) != ids.contains(p.rawValue) { m.toggleExport(p) } }
        fixture.runner.overrides["tvDevices"] = ["devices": []]
        m.exportFor = "a"; choose(["tvos"])
        for (tag, size) in [("", wide), ("-narrow", narrow)] { try await show("R21-03-export-missing" + tag, fixture, size: size, page) }
        m.exportFor = "b"
        for (tag, size) in [("", wide), ("-narrow", narrow)] { try await show("R21-04-export-notv" + tag, fixture, size: size, page) }
        m.exportFor = nil
        for (name, file) in [("R21-05-tip-drive", m.games[0].missingFiles), ("R21-06-tip-moved", (0..<5).map { MissingFile(name: "示例游戏四 [v\($0)].nsp", folder: "/Volumes/Example/示例游戏四", volume: "Games", mounted: true) })] {
            try await show(name, fixture) { AnyView(OriginalsTipShot(files: file)) }
        }
    }

    func testUpdateAndMessagesFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model
        let item = { (zh: String, en: String) in ["zh-Hans": zh, "en": en] }
        let notes: [String: Any] = ["sections": [["title": "新功能", "items": [item("统一设置界面", "Unified settings"), item("导出改成三个步骤，一次选好签名、安装方式和设备", "Export is now three steps: pick signing, app type and device in one go")]],
                                                 ["title": "修复", "items": [item("修正部分游戏在 Mac 上的卡顿", "Fixed stutter in some games on Mac")]]],
                                    "highlights": [item("统一设置界面", "Unified settings"), item("修正部分游戏在 Mac 上的卡顿", "Fixed stutter in some games on Mac")]]
        let popup: () -> AnyView = { AnyView(InLanguage { UpdatePopupView(model: m, language: $0) }) }
        m.updatePopup = ["kind": "update", "version": "0.6.3", "notes": notes]
        try await show("R08-01-update", fixture, popup)
        m.updateState = .working("update.downloading", 42)
        try await show("R08-02-downloading", fixture, popup)
        m.updateState = .ready; m.updateGate = "update.gate.confirm"
        try await show("R08-03-gate", fixture, popup)
        m.updateGate = nil; m.updateState = .failed("update_network")
        try await show("R08-04-failed", fixture, popup)
        m.updateState = .idle
        m.updatePopup = ["kind": "afterUpdate", "version": "0.6.3", "notes": notes]
        try await show("R08-05-after", fixture, popup)
        let page: [String: Any] = ["title": item("S 级优化", "S-grade tuning"), "what": item("社区做的全屏、帧率补丁与金手指", "Community full-screen and frame rate patches and cheats"),
                                   "how": item("出包时勾「出包时打入」，对得上版本的自动打入", "Turn it on when exporting; matching versions are applied for you"), "where": item("出包页，或游戏库右上的金色 S", "The export page, or the gold S in the library")]
        let feature: [String: Any] = ["kind": "feature", "badge": item("S 级优化", "S-grade tuning"), "pages": [page, page]]
        try await show("R08-07-empty", fixture) { AnyView(InLanguage { MessagesPanel(model: m, language: $0) }) }
        m.messages = [["kind": "notice", "level": "important", "unread": true, "url": "https://example.com", "text": ["zh": "服务器维护通知。本周六凌晨诊断上传暂停两小时", "zh-Hant": "伺服器維護通知。本週六凌晨診斷上傳暫停兩小時", "zh-Hans": "服务器维护通知。本周六凌晨诊断上传暂停两小时", "en": "Server maintenance. Diagnostic uploads pause for two hours early Saturday", "ja": "サーバー保守のお知らせ。土曜未明に診断のアップロードを 2 時間停止します", "es": "Mantenimiento del servidor. Los envíos se pausan dos horas el sábado de madrugada", "fr": "Maintenance du serveur. Les envois sont suspendus deux heures samedi matin"]],
                      ["kind": "update", "version": "0.6.3", "notes": notes], feature]
        try await show("R08-06-messages", fixture) { AnyView(InLanguage { MessagesPanel(model: m, language: $0) }) }
        m.updatePopup = feature
        try await show("R08-08-feature", fixture) { AnyView(InLanguage { FeatureSpotlightView(model: m, language: $0) }) }
    }

    func testStorageFitsInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        try await library(fixture, [Self.game("fixture", "示例冒险")])
        let page = { AnyView(FreeSpaceView(model: fixture.model, entry: "fixture")) }
        try await show("R05-08-space", fixture, page)
        let m = fixture.model
        func free(_ answer: [String: Any]) async throws {   // 标题右边的结果：没删成、删好了
            fixture.runner.overrides["spaceFree"] = answer
            m.freeSpace("fixture", parts: ["shaders"])
            for _ in 0..<200 where m.spaceFreeing || m.spaceLoading { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await show("R05-X17-space-failed", fixture, act: { _ in
            try await free(["failCode": "library_busy", "message": "另一个任务正在使用游戏库", "suggestion": "等正在用游戏库的那个任务结束（或在任务列表里取消它）再重试；什么都没有改动。"])
            XCTAssertNotNil(m.spaceError, "没删成要说得出来，不能被接着的重新读取清掉")
        }, page)
        try await show("R05-X18-space-freed", fixture, act: { _ in
            try await free(["freedBytes": 3_200_000_000])
            XCTAssertEqual(m.spaceRun?.freed, 3_200_000_000)
        }, page)
        try await show("R05-10-overview", fixture, act: { window in
            let modes = fixture.navigation.controlTargets(in: window).filter { $0.id.hasPrefix("space.mode.") }.sorted { $0.frame.minX < $1.frame.minX }
            fixture.navigation.focus(try XCTUnwrap(modes.first).id); fixture.navigation.handle(.confirm)
            try await Task.sleep(for: .milliseconds(200))
        }, page)
        // 从某一款的菜单进来，也能在总览点别的款；返回回到总览，分页还在
        try await show("R05-X19-other-game", fixture, act: { window in
            let pad = fixture.navigation
            @MainActor func ids(_ prefix: String) -> [String] { pad.controlTargets(in: window).map(\.id).filter { $0.hasPrefix(prefix) } }
            pad.focus("space.mode.overview"); pad.handle(.confirm)
            try await waitForUI { m.overview != nil }
            // 窗口高 592 点：有的语言总览上半截更高，三款都在画面下面、还没登记成控件（12-26 实测），原先干等 30 秒判红。
            //   手柄往下推：下面没有控件时整页往下滚（实测推一下就滚出来），推到有一款登记为止
            for _ in 0..<10 where ids("space.game.").isEmpty { pad.handle(.down); try await settledUI(window, pad) }
            pad.focus(try XCTUnwrap(ids("space.game.").first)); pad.handle(.down)   // 第二款在画面下面，往下推一格才滚出来
            try await waitForUI { pad.focusedID == "space.game.fixture-1" }
            pad.handle(.confirm)
            try await waitForUI { ids("space.game.").isEmpty && m.space?.gameId == "fixture-1" }
            XCTAssertTrue(ids("space.mode.").isEmpty)
            pad.handle(.back)
            try await waitForUI { !ids("space.game.").isEmpty && ids("space.mode.").count == 3 && m.space?.gameId == "fixture" }
            try await waitForUI { pad.focusedID == "space.game.fixture-1" }   // 停在刚才那一款
            pad.focus("space.game.fixture-1"); pad.handle(.confirm)
            try await waitForUI { ids("space.game.").isEmpty && m.space?.gameId == "fixture-1" }
        }, page)
        // 从设置进来：不挑哪一款，没有分页；点某一款进它的释放空间，返回回到总览
        let fromSettings = { AnyView(FreeSpaceView(model: m, entry: FreeSpaceView.allGames)) }
        for (name, enters) in [("R05-10-all-games", false), ("R05-08-from-overview", true)] {
            try await show(name, fixture, act: { window in
                let pad = fixture.navigation
                @MainActor func games() -> [LauncherPadTarget] { pad.controlTargets(in: window).filter { $0.id.hasPrefix("space.game.") } }
                @MainActor func tabs() -> Bool { pad.controlTargets(in: window).contains { $0.id.hasPrefix("space.mode.") } }
                try await waitForUI { !games().isEmpty }
                XCTAssertFalse(tabs())
                guard enters, let id = games().first?.id else { return }
                pad.focus(id); pad.handle(.confirm)
                try await waitForUI { games().isEmpty && !m.spaceLoading }
                XCTAssertFalse(tabs())
                pad.handle(.back)
                try await waitForUI { !games().isEmpty }
                pad.focus(id); pad.handle(.confirm)
                try await waitForUI { games().isEmpty && !m.spaceLoading }
            }, fromSettings)
        }
    }

    /// 各款直接用游戏清单里记着的大小，一款一款换成新量的，量完才重排；没统计完保留上次的数字
    func testCountingStorageFitsInEveryLanguage() async throws {
        func gb(_ v: Double) -> Int64 { Int64(v * 1_000_000_000) }
        func sizes(_ total: Double) -> [String: Any] { ["measured": true, "sources": 0, "categories": ["resources": gb(total), "programs": 0, "playerData": 0, "cache": 0]] }
        func sized(_ id: String, _ name: String, _ total: Double?) -> [String: Any] { var g = Self.game(id, name); g["sizes"] = total.map(sizes) ?? ["measured": false]; return g }
        let last: [String: Any] = ["locations": [["id": "L1", "path": NSHomeDirectory() + "/S2Arm", "connected": true, "default": true, "totalBytes": gb(494.4), "freeBytes": gb(183), "usedBytes": gb(62.4)],
                                                 ["id": "L2", "path": "/Volumes/Example/S2Arm", "connected": false]],
                                   "shared": [["id": "hosts", "bytes": gb(1.2)], ["id": "ipa", "bytes": gb(0.11)], ["id": "toolCache", "bytes": gb(4.8)], ["id": "temp", "bytes": 0], ["id": "logs", "bytes": gb(0.034)]]]
        let begin: [String: Any] = ["type": "storage", "index": 0, "count": 3, "last": last]
        func counted(_ i: Int, _ id: String, _ total: Double) -> [String: Any] { ["type": "storage", "index": i, "count": 3, "game": ["gameId": id, "name": id, "state": "ok", "sizes": sizes(total)]] }
        let known = [sized("a", "示例冒险", 38.61), sized("b", "示例赛车", 16.1), sized("c", "示例游戏三", nil)]
        func open(_ name: String, _ games: [[String: Any]], _ answer: [String: Any], _ check: @escaping @MainActor (S2ArmLauncherModel) async throws -> Void) async throws {
            let fixture = try SettingsFixture()
            defer { fixture.remove() }
            try await library(fixture, games)
            fixture.runner.overrides["storageOverview"] = answer
            let m = fixture.model
            try await show(name, fixture, act: { _ in try await check(m) }) { AnyView(FreeSpaceView(model: m, entry: FreeSpaceView.allGames)) }
        }
        try await open("R22-01-counting", known, ["events": [begin, counted(1, "a", 12), counted(2, "b", 16.2)], "stays": true]) { m in
            try await waitForUI { m.overviewStep?.index == 2 }
            XCTAssertEqual(m.overview?.games.map { GameSizesList.total($0.sizes) }, [gb(12), gb(16.2), 0])   // 量完的当场换
            XCTAssertEqual(m.games.first?.sizes.categories?["resources"], gb(12), "游戏清单和总览是同一个数")
            XCTAssertEqual(m.overviewOrder, ["a", "b", "c"], "统计途中列不跳")
        }
        try await open("R22-02-failed-keeps", known, ["events": [begin], "failCode": "job_failed", "message": "读不到游戏库"]) { m in
            try await waitForUI { m.overviewError != nil }
            XCTAssertEqual(GameSizesList.total(try XCTUnwrap(m.overview?.games.first?.sizes)), gb(38.61))
        }
        try await open("R22-03-failed-empty", [sized("a", "示例冒险", nil)], ["failCode": "job_failed", "message": "读不到游戏库"]) { m in
            try await waitForUI { m.overviewError != nil }
            XCTAssertNil(m.overview)
        }
        // 公共文件还没回来时，各款已经有数字
        try await open("R22-04-first-time", known, ["events": [["type": "storage", "index": 0, "count": 3, "last": ["locations": [Any](), "shared": [Any]()]]], "stays": true]) { m in
            try await waitForUI { m.overviewStep != nil }
            XCTAssertEqual(GameSizesList.total(try XCTUnwrap(m.overview?.games.first?.sizes)), gb(38.61))
        }
    }

    /// 释放空间：每一项到哪了；删完一项当场扣，不重新统计；没删完的单独重试；总览跟着变
    func testFreeingSpaceFitsInEveryLanguage() async throws {
        func gb(_ v: Double) -> Int64 { Int64(v * 1_000_000_000) }
        func sizes(_ resources: Double, _ cache: Double) -> [String: Any] { ["measured": true, "sources": gb(15.9), "categories": ["resources": gb(resources), "programs": gb(1.4), "playerData": gb(0.012), "cache": gb(cache)]] }
        func row(_ shaders: Double, _ mac: Double) -> [String: Any] {
            ["gameId": "fixture", "name": "示例冒险",
             "parts": [["id": "shaders", "title": "着色器与出包缓存", "rebuild": "下次出包会重新翻译着色器（大游戏要多花较长时间）", "bytes": gb(shaders)], ["id": "mac", "title": "Mac 运行版本", "rebuild": "下次在 Mac 上玩之前会重新准备", "bytes": gb(mac)],
                       ["id": "android", "title": "已出好的安卓包", "rebuild": "游戏库 Android 文件夹里这款的两个文件：手机上已导入的不受影响；要再装到手机时重新出安卓包", "bytes": 0]],
             "kept": [["id": "saves", "bytes": 12_000_000], ["id": "logs", "bytes": 3_400_000]], "combos": ["shaders": gb(shaders), "mac": gb(mac), "mac+shaders": gb(shaders + mac)]]
        }
        let place = NSHomeDirectory() + "/S2Arm"
        func step(_ part: String, _ state: String, _ i: Int, _ bytes: Double, _ freed: Double, _ more: [String: Any] = [:]) -> [String: Any] {
            ["type": "freed", "part": part, "partState": state, "partIndex": i, "partCount": 2, "bytes": gb(bytes), "freedBytes": gb(freed), "location": place].merging(more) { $1 }
        }
        let begin = [step("shaders", "deleting", 0, 3.1, 0), step("shaders", "done", 1, 3.1, 3.1, ["sizes": sizes(18.2, 0), "game": row(0, 9.4), "diskFreeBytes": gb(186.1)]), step("mac", "deleting", 1, 9.4, 3.1)]
        let end = step("mac", "done", 2, 9.4, 12.5, ["sizes": sizes(8.8, 0), "game": row(0, 0), "diskFreeBytes": gb(195.5)])
        let overview: [String: Any] = ["locations": [["id": "L1", "path": place, "connected": true, "default": true, "totalBytes": gb(494.4), "freeBytes": gb(183), "usedBytes": gb(62.4)]], "shared": [["id": "hosts", "bytes": gb(1.2)]],
                                       "games": [["gameId": "fixture", "name": "示例冒险", "state": "ok", "sizes": sizes(18.2, 3.1)], ["gameId": "other", "name": "示例赛车", "state": "ok", "sizes": ["measured": true, "sources": gb(16.1)]]]]
        func open(_ name: String, _ answer: [String: Any], leave: Bool = false, _ check: @escaping @MainActor (S2ArmLauncherModel, SettingsFixture) async throws -> Void) async throws {
            let fixture = try SettingsFixture()
            defer { fixture.remove() }
            var game = Self.game("fixture", "示例冒险"); game["sizes"] = sizes(18.2, 3.1)
            try await library(fixture, [game, Self.game("other", "示例赛车")])
            fixture.runner.overrides["spaceSurvey"] = ["games": [row(3.1, 9.4)]]; fixture.runner.overrides["storageOverview"] = overview; fixture.runner.overrides["spaceFree"] = answer
            let m = fixture.model
            m.loadOverview(); try await waitForUI { !m.overviewLoading }
            try await show(name, fixture, act: { window in
                let pad = fixture.navigation
                try await waitForUI { pad.controlTargets(in: window).contains { $0.id == "space.game.fixture" } && !m.overviewLoading }
                pad.focus("space.game.fixture"); pad.handle(.confirm)
                try await waitForUI { m.space?.gameId == "fixture" && !m.spaceLoading }
                let before = fixture.runner.requests.count
                m.freeSpace("fixture", parts: ["mac", "shaders"])
                try await check(m, fixture)
                let after = fixture.runner.requests.dropFirst(before).compactMap { $0["operation"] as? String }
                XCTAssertFalse(after.contains("storageOverview"), "删完又整个重新统计：\(after)")
                if m.spaceRun?.failed.isEmpty != false { XCTAssertFalse(after.contains("spaceSurvey"), "删完又重读这一款：\(after)") }
                if leave { pad.handle(.back); try await waitForUI { pad.controlTargets(in: window).contains { $0.id == "space.game.fixture" } } }
            }) { AnyView(FreeSpaceView(model: m, entry: FreeSpaceView.allGames)) }
        }
        var first = true
        try await open("R23-01-deleting", ["events": begin, "stays": true]) { m, _ in
            try await waitForUI { m.spaceRun?.steps["mac"] == .deleting }
            XCTAssertEqual(m.spaceRun?.total, gb(12.5)); XCTAssertEqual(m.space?.parts.first?.bytes, 0)
            if first { XCTAssertEqual(m.overview?.locations.first?.usedBytes, gb(62.4) - gb(3.1)); first = false }   // 换一种语言重画时假作业又回一次原来的总览
            m.clearSpaceFreed(); XCTAssertNotNil(m.spaceRun, "关掉窗口不影响正在删的")
        }
        for (name, leave) in [("R23-02-done", false), ("R23-04-overview", true)] {
            try await open(name, ["events": begin + [end], "freedBytes": gb(12.5)], leave: leave) { m, _ in
                try await waitForUI { !m.spaceFreeing }
                XCTAssertEqual(m.spaceRun?.freed, gb(12.5)); XCTAssertEqual(m.space?.parts.map(\.bytes), [0, 0, 0])
                XCTAssertEqual(m.overview?.locations.first?.usedBytes, gb(62.4) - gb(12.5)); XCTAssertEqual(m.overview?.locations.first?.freeBytes, gb(195.5))
                XCTAssertEqual(m.overview?.games.first { $0.id == "fixture" }?.sizes.categories?["resources"], gb(8.8))
            }
        }
        let failed = step("mac", "failed", 2, 0, 3.1, ["sizes": sizes(18.2, 0), "reason": "删不掉"])
        try await open("R23-03-one-failed", ["events": begin + [failed], "failCode": "job_failed", "message": "删不掉「romfs」：Operation not permitted。确认这块盘没被设成只读、文件没被别的程序锁住，再删一次。"]) { m, fixture in
            try await waitForUI { !m.spaceFreeing && !m.spaceLoading }
            XCTAssertEqual(m.spaceRun?.failed, ["mac"]); XCTAssertEqual(m.spaceRun?.freed, gb(3.1)); XCTAssertNotNil(m.spaceError)
            XCTAssertNotNil(BackendText.launcherText("storage.loading", language: "en"))
        }
    }

    func testStorageListsTheLargestGameFirst() {
        let o = StorageOverview(json: ["games": [["gameId": "none", "sizes": ["measured": false]], ["gameId": "small", "sizes": ["measured": true, "sources": 5]],
                                                 ["gameId": "big", "sizes": ["measured": true, "sources": 9]], ["gameId": "none2", "sizes": ["measured": false]]]])
        XCTAssertEqual(StorageOverviewSection.largestFirst(o.games).map(\.id), ["big", "small", "none", "none2"])
    }

    func testImportInstallAndReportFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model
        var game = Self.game("fixture", "示例冒险"); game["iphoneInstall"] = ["at": 1_766_000_000]; game["iphoneRestorable"] = true
        try await library(fixture, [game])
        try await show("R07-01-games", fixture) { AnyView(ImportSheet(model: m, kind: .games)) }
        try await show("R07-02-keys", fixture) { AnyView(ImportSheet(model: m, kind: .keys)) }
        try await show("R07-X03-keys-chosen", fixture) { AnyView(ImportSheet(model: m, kind: .keys, keyFile: URL(fileURLWithPath: NSHomeDirectory() + "/Downloads/prod.keys"))) }
        // 检查清单：放密钥、添加游戏共用；几款和很多款，检查中和有问题的结果
        func sources(_ count: Int, _ status: (Int) -> (String, String?)) throws -> [[String: Any]] {
            try (0..<count).map { i in
                let name = i == 0 ? "示例冒险 特别长的完整名称 年度完整收藏版 [0100AAAA00000000][v0].nsp" : "示例游戏 \(i + 1)." + (i % 3 == 1 ? "xci" : "nsp"), (state, code) = status(i)
                let url = fixture.root.appendingPathComponent(name)
                try Data(count: 1 << 20).write(to: url)
                return ["id": name, "path": url.path, "name": name, "fileName": name, "needsKeys": true, "status": state, "code": code as Any? ?? NSNull(),
                        "reason": code == "keys_outdated" ? "现有 prod.keys 缺少读取此文件所需的密钥。" : "", "diagnostic": ""]
            }
        }
        let key = URL(fileURLWithPath: NSHomeDirectory() + "/Downloads/prod.keys")
        for (suffix, count, at) in [("", 3, 1), ("-many", 24, 11)] {
            for (name, keys) in [("R07-X05-keys-checking", true), ("R07-X08-games-checking", false)] {
                m.importFromKeys = keys
                let rows = try sources(count) { $0 < at ? ("imported", nil) : ("unprocessed", nil) }
                m.session = JobSession(kind: .importGames, gameID: nil, name: "")
                m.ingest(EngineEvent(ev: "log", t: 0, code: nil, severity: .info, fields: ["importSources": rows, "importAll": true, "importCurrent": rows[at]["id"] as Any]))
                try await show(name + suffix, fixture) { AnyView(ImportSheet(model: m, kind: keys ? .keys : .games, keyFile: key)) }
            }
            m.session = nil
            m.importPage = .results
            m.importSources = ImportSource.rows(in: ["sources": try sources(count) { $0 == 1 ? ("failed", "keys_outdated") : $0 == 2 ? ("failed", "content_truncated") : ("imported", nil) }])
            for (name, keys) in [("R07-X02-keys-problems", true), ("R07-03-games-problems", false)] {
                m.importFromKeys = keys
                try await show(name + suffix, fixture) { AnyView(ImportSheet(model: m, kind: keys ? .keys : .games, keyFile: key)) }
            }
        }
        m.importFromKeys = false; m.pendingImport = [key]   // 还没有密钥：不用密钥的检查完了，要密钥的等着
        m.importSources = ImportSource.rows(in: ["sources": try sources(3) { $0 == 0 ? ("failed", "content_invalid") : $0 == 1 ? ("imported", nil) : ("unprocessed", nil) }])
        try await show("R07-X12-games-problem-and-keys", fixture) { AnyView(ImportSheet(model: m, kind: .games)) }
        for (name, count) in [("R07-X12-games-keys", 3), ("R07-X13-games-all-need-keys", 0)] {
            m.pendingImport = [key, key.appendingPathExtension("nsp")]
            m.importSources = ImportSource.rows(in: ["sources": try sources(count == 0 ? 2 : count) { $0 == 2 ? ("imported", nil) : ("unprocessed", nil) }])
            try await show(name, fixture) { AnyView(ImportSheet(model: m, kind: .games)) }
        }
        m.pendingImport = []
        m.importFromKeys = true; m.keysRejected = true
        m.importSources = ImportSource.rows(in: ["sources": try sources(1) { _ in ("failed", "keys_outdated") }])
        try await show("R07-X02-keys-none", fixture) { AnyView(ImportSheet(model: m, kind: .keys, keyFile: key)) }
        m.importSources = ImportSource.rows(in: ["sources": try sources(2) { ("failed", $0 == 0 ? "keys_outdated" : "content_truncated") }])
        try await show("R07-X11-keys-all-failed", fixture) { AnyView(ImportSheet(model: m, kind: .keys, keyFile: key)) }
        m.importPage = nil; m.importFromKeys = false; m.keysRejected = false; m.importSources = []
        try await saves(fixture)
        let title = "示例冒险：名字很长的测试游戏"
        fixture.runner.overrides["targetDevice"] = ["connected": [["id": "D1", "udid": "D1", "name": "示例 iPhone", "model": "iPhone 17 Pro", "os": 27, "wired": true], ["id": "D2", "udid": "D2", "name": "示例 iPad", "model": "iPad Pro", "os": 27, "wired": false]]]
        m.phoneOverview = PhoneOverview(phones: [.init(device: "D1", name: "示例 iPhone", installed: true, shellCurrent: true, bundleId: "a", signedAt: nil, free: true, expiresAtEstimate: nil, online: .some("usb"), lastSeen: nil, signMode: .appleId, games: [])])
        let steps = ["找签名账号与 iPhone", "把游戏资源推进 iPhone（只推变了的文件；第一次大游戏要几分钟）"], app = CGSize(width: 1440, height: 848)
        await m.refreshTargets()
        for (name, kind) in [("R02-X06-phone-restoring", JobSession.Kind.installRestore), ("R07-X15-installing", .install), ("R07-X16-removing", .installRemove)] {
            var job = JobSession(kind: kind, gameID: kind == .installRestore ? nil : "fixture", name: title, stage: steps[1], progress: Self.progress(steps, count: 4, overall: 0.4), stages: steps)
            job.device = TaskDevice(id: "D1", name: "示例 iPhone", kind: "iPhone")
            m.phoneSession = job; m.openTasks()
            try await show(name, fixture, size: app) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
            job.phase = .finished(.completed); job.ended = Date(); m.phoneSession = nil; m.lastPhoneSession = job; m.recordTask(job); m.openTasks()
            try await show(name + "-done", fixture, size: app) { AnyView(LauncherView(model: m, brand: "S2ARM")) }
            m.lastPhoneSession = nil; m.clearFinishedTasks(); m.closeTasks()
        }
        try await show("R07-X14-install-ready", fixture) { AnyView(InstallView(model: m, gameID: "fixture")) }
        try await show("R07-04-install", fixture) { AnyView(InstallView(model: m, gameID: "fixture")) }
        try await show("R07-05-cert", fixture) { AnyView(DevCertSheet(model: m)) }
        try await show("R07-06-report", fixture) { AnyView(UploadDiagnosticsSheet(model: m, gameID: nil, operations: nil, fallback: "") {}) }
        let receipt = S2ArmLauncherModel.DiagUploadReceipt(code: "K7Q-4M2", issueURL: URL(string: "https://example.com"), repo: "example/repo")
        try await show("R07-08-report-done", fixture) { AnyView(UploadDiagnosticsSheet(model: m, gameID: nil, operations: nil, fallback: "", close: {}, phase: .done(receipt))) }
    }

    func testPlayersCertificatesAndDetailsFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model
        // 玩家表在 App 偏好里：测试进程自己的那份，用完还原
        let keys = [LocalPlayers.listKey, LocalPlayers.currentKey], saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { UserDefaults.standard.set(v, forKey: k) } }
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        let ming = try S2ArmLauncherModel.playerStore().add("小明")
        for (name, mode) in [("R12-01-players", .none), ("R12-02-add", .adding), ("R12-03-remove", .removing(ming.uid)), ("R12-X01-rename", .renaming(ming.uid))] as [(String, LocalPlayersPanel.Editing)] {
            try await show(name, fixture) { AnyView(InLoc { LocalPlayersPanel(loc: $0, close: {}, changed: {}, editing: mode) }) }
        }
        func entry(_ id: String, _ extra: [String: Any]) -> [String: Any] { Self.cert.merging(["entry": id]) { $1 }.merging(extra) { $1 } }
        let status = DevCertStatus(result: ["imported": true, "active": true, "needsChoice": true, "chosen": "b", "certs": [
            entry("a", ["installedHere": true]), entry("b", ["teamName": "Another Example Studio With A Long Name", "bundleId": "org.example.other"]), entry("c", ["deviceListed": false])]])
        try await show("R12-04-certs", fixture) { AnyView(DevCertChooseSheet(model: m, choice: DevCertChoice(udid: "u", name: "Example iPhone", status: status))) }
        let outcome = SGradeOutcome(["cheats": 5, "applied": [["cat": "fps", "name": "60 FPS"], ["cat": "gfx", "name": "1080p"]], "failed": [["cat": "gfx", "name": "Shadow quality", "why": "result.why.mismatch"]]])
        try await show("R13-04-sgrade", fixture) { AnyView(InLanguage { lang in SGradeResultView(results: [SGradeGameResult(name: "Mac", outcome: outcome)], text: { BackendText.launcherText($0, language: lang) }).frame(width: 720).padding(24) }) }
        try await show("R13-06-mods", fixture) { AnyView(InLoc { ModHelpText(loc: $0).frame(width: 440).background(LauncherWindowMaterial(raised: true)).launcherText() }) }
    }

    func testWelcomeFitsInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model
        let sizes = [("", CGSize(width: 1440, height: 848)), ("-low", CGSize(width: 1120, height: 548)), ("-narrow", CGSize(width: 800, height: 848)), ("-min", CGSize(width: 800, height: 398))]
        let android = UserDefaults.standard.object(forKey: S2ArmLauncherModel.welcomeAndroidKey)
        defer { UserDefaults.standard.set(android, forKey: S2ArmLauncherModel.welcomeAndroidKey) }
        m.welcomeAndroid = false
        func welcome(_ name: String, size: CGSize = sizes[0].1, games: Bool = false, tools: Bool? = nil) async throws {
            try await show(name, fixture, size: size) { AnyView(WelcomeView(model: m, toolsOpen: tools, gamesOpen: games).background(LauncherWindowMaterial()).launcherText()) }
        }
        func checks(_ missing: Set<String>) async throws {
            fixture.runner.preflightChecks = [("xcode", "appStoreXcode", ["prepare", "ipa"]), ("metal", "downloadMetal", ["prepare", "ipa"]), ("ios_platform", "downloadIosPlatform", ["ipa"]), ("apple_team", "appleLogin", [])].map {
                ["id": $0.0, "name": $0.0, "ok": !missing.contains($0.0), "action": $0.1, "requiredFor": $0.2]
            }
            m.checkEnvironment()
            try await waitForUI { m.checks.count == 4 && !m.checking && Set(m.checks.filter { !$0.ok }.map(\.id)) == missing }
        }
        try await welcome("R10-X07-checking")
        fixture.runner.preflightChecks = [["id": "macos", "name": "macOS", "ok": false, "message": "需要 macOS 15 或更新的版本", "action": "systemUpdate", "requiredFor": ["prepare", "launch", "ipa"]],
                                          ["id": "xcode", "name": "Xcode", "ok": false, "action": "appStoreXcode", "requiredFor": ["ipa"]]]
        m.checkEnvironment()
        try await waitForUI { m.checks.count == 2 && !m.checking }
        try await welcome("R10-X08-blocked")
        try await checks(["xcode", "metal", "ios_platform", "apple_team"])
        for (tag, size) in sizes { try await welcome("R10-01-welcome" + tag, size: size) }
        try await checks(["metal", "ios_platform", "apple_team"])
        try await welcome("R10-X09-metal")
        try await checks(["ios_platform", "apple_team"])
        try await welcome("R10-X06-phone-only")
        try await checks([])
        try await welcome("R10-X10-ready")
        try await welcome("R10-X03-tools-open", tools: true)
        m.welcomeAndroid = true
        for (tag, size) in sizes { try await welcome("R10-X13-android" + tag, size: size) }
        m.welcomeAndroid = false
        // 选了三款：两款在等密钥，一款解包好的已经认出来
        let files = ["示例冒险.nsp", "示例赛车 特别长的完整名称 年度完整收藏版 [0100AAAA00000000][v0].xci"].map { fixture.root.appendingPathComponent($0) }
        for file in files { try Data(count: 4096).write(to: file) }
        m.pendingImport = files
        try await welcome("R10-X15-locked", games: true)
        m.pendingImport = []
        let many = (0..<24).map { Self.game("g\($0)", ["示例冒险", "示例赛车", "示例农场"][$0 % 3] + " \($0 + 1)") }
        try await library(fixture, many)
        m.welcomeGameIDs = ["g0"]
        for (tag, size) in sizes { try await welcome("R10-03-done" + tag, size: size) }
        m.welcomeGameIDs = ["g0", "g1", "g2"]
        try await welcome("R10-X14-games", games: true)
        m.welcomeGameIDs = many.indices.map { "g\($0)" }
        try await welcome("R10-X16-many", games: true)
    }

    /// 手柄面板：没连、搜索、单只、失败、一对、多支、分配玩家、齿轮选单
    func testControllerPanelFitsInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let suite = "s2arm-gallery-pads-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)), token = NSObject()
        let order = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".json")
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: order) }
        func panel(_ name: String, pads: [SystemControllers.Pad] = [], act: ((NSWindow) async throws -> Void)? = nil, _ setup: (NS2LauncherController) -> Void) async throws {
            let controller = NS2LauncherController(socketURL: URL(fileURLWithPath: "/tmp/" + suite + ".sock"), store: defaults, orderFile: order,
                                                   systemControllers: { [] }, notifications: NotificationCenter())
            let systems = SystemControllers(pads: pads)
            controller.updateSystem(systems.presentKeys)
            setup(controller)
            try await show(name, fixture, act: act) { AnyView(InLanguage { Switch2ProConnectionPopover(controller: controller, systems: systems, lang: $0, maxHeight: 900) }) }
        }
        let left: [String: Any] = ["kind": 2, "id": "L1"], right: [String: Any] = ["kind": 3, "id": "R1"]
        func connect(_ controller: NS2LauncherController, _ kind: Int, _ devices: [[String: Any]]) {
            controller.apply(status: 4, ["status": 4, "kind": kind, "players": 1, "devices": devices])
        }
        let sense = SystemControllers.Pad(id: ObjectIdentifier(token), name: "DualSense Wireless Controller", family: .playstation)
        try await panel("R11-01-off") { _ in }
        try await panel("R11-02-searching") { $0.setPhaseForTesting(.scanning) }
        try await panel("R11-04-failed") { $0.setPhaseForTesting(.failed) }
        try await panel("R11-03-left") { connect($0, 2, [left]) }
        try await panel("R11-06-pair") { connect($0, 4, [left, right]) }
        try await panel("R11-05-many", pads: [sense]) { connect($0, 3, [right]) }
        var assigning: NS2LauncherController?
        try await panel("R11-07-assign", pads: [sense], act: { _ in   // 关窗会退出分配：每种语言都重新进一次
            var players = PlayerAssignment()
            players.reconcile(devices: [], mergedPair: true, system: [.init(name: sense.name, index: 0)])
            assigning?.setAssignmentForTesting(players)
        }) { assigning = $0 }
        try await panel("R11-08-settings", act: { _ in fixture.navigation.focus("controller.settings"); fixture.navigation.handle(.confirm) }) { connect($0, 4, [left, right]) }
    }

    /// 启动设置：全部项目从头滚到底，再加联机、声音的几种状态
    func testLaunchSettingsRowsFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model
        try await library(fixture, [Self.game("fixture", "示例冒险")])
        fixture.runner.previousTrouble = ""
        func launch(_ name: String, _ values: [String: Any] = [:], to part: CGFloat) async throws {
            var options: [String: Any] = [:]
            for item in try GameSettingsSpec.macItems() {
                let blank: Any = item.type == "choice" ? item.options.first?.value ?? "" : item.type == "text" ? "" as Any : false as Any
                let value = values[item.id] ?? blank
                options[item.id] = ["available": !item.id.hasPrefix("vs") || LaunchLayout.surround(device: values["audioDevice"] as? String) == item.id, "value": value]
            }
            fixture.runner.overrides["community"] = ["mac": options, "cheats": ["items": []], "graphics": [["id": "ws", "label": "全螢幕", "enabled": true]],
                                                     "mods": [["name": "Texture Pack", "enabled": true, "files": 12, "bytes": 48_000_000]]]
            try await show(name, fixture, act: { Self.scroll($0, to: part) }) { AnyView(LaunchSettingsSheet(model: m, gameID: "fixture")) }
        }
        for (i, part) in [0, 0.25, 0.5, 0.75, 1].enumerated() { try await launch("R06-X30-rows-\(i)", to: part) }
        try await launch("R06-X31-headphones", ["audioDevice": "headphones", "vsHeadphones": true], to: 0.33)
        try await launch("R06-X32-relay", ["ldnMode": "manual"], to: 0.9)
        try await launch("R06-X33-relay-host", ["ldnMode": "manual", "ldnHost": true], to: 0.9)
    }

    /// App 设置里平常看不到的状态：更新的每一步、每种缺项、自己选的 Xcode、诊断码的结果、没存成
    func testSettingsStatesFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model
        func settings(_ name: String, _ tab: String, then: ((NSWindow) async throws -> Void)? = nil) async throws {
            try await show(name, fixture, act: { window in
                fixture.navigation.focus("settings.tab." + tab); fixture.navigation.handle(.confirm)
                if let then { try await settledUI(window, fixture.navigation, m.gamepad); try await then(window) }
            }) { AnyView(EnvironmentView(model: m)) }
        }
        m.autoCheckUpdates = true
        m.upToDate = true
        try await settings("R05-X20-update-latest", "updates")
        m.upToDate = false; m.isCheckingForUpdates = true
        try await settings("R05-X21-update-checking", "updates")
        m.isCheckingForUpdates = false; m.checkError = "update_network"; m.autoCheckUpdates = false
        try await settings("R05-X22-update-failed", "updates")
        m.checkError = nil; m.autoCheckUpdates = true; m.availableUpdate = ["version": "0.8.6"]
        try await settings("R05-X23-update-found", "updates")
        m.updateState = .working("update.downloading", 45)
        try await settings("R05-X24-update-downloading", "updates")
        m.updateState = .ready
        try await settings("R05-X25-update-ready", "updates")
        m.updateState = .idle; m.availableUpdate = nil
        func use(_ answer: [String: Any], _ window: NSWindow) async throws {
            fixture.runner.overrides["diagCode"] = answer
            fixture.navigation.focus("settings.diagCode.input"); fixture.navigation.handle(.confirm)
            let keyboard = try XCTUnwrap(fixture.navigation.keyboard)
            keyboard.value = "S2A-DIAG1-TEST"; keyboard.close(apply: true)
            try await settledUI(window, fixture.navigation, m.gamepad)
            fixture.navigation.focus("settings.diagCode.use"); fixture.navigation.handle(.confirm)
            try await waitForUI { fixture.runner.requests.last?["operation"] as? String == "diagCode" }
            try await Task.sleep(for: .milliseconds(200))
        }
        try await settings("R05-X26-diag-done", "updates") { try await use(["message": "已收下诊断码"], $0) }
        try await settings("R05-X27-diag-invalid", "updates") { try await use(["failCode": "diag_code_invalid", "message": "诊断码不对"], $0) }
        func checks(_ list: [(String, String, String, String?, [String])]) async throws {
            fixture.runner.preflightChecks = list.map { ["id": $0.0, "name": $0.1, "ok": false, "group": $0.2, "message": $0.1, "action": $0.3 as Any? ?? NSNull(), "requiredFor": $0.4] }
            m.checkEnvironment()
            try await waitForUI { m.checks.count == list.count && m.checks.first?.id == list.first?.0 && !m.checking }
        }
        try await checks([("macos", "macOS", "system", "systemUpdate", ["prepare"]), ("metal", "Metal 编译组件", "system", "openXcode", ["prepare"]), ("xcode", "Xcode", "system", "appStoreXcode", ["prepare"]),
                          ("ios_platform", "iOS 平台组件", "system", "downloadIosPlatform", ["ipa"]), ("apple_team", "Apple ID 团队", "apple", "appleLogin", ["install"]),
                          ("xcode_team", "Apple TV / 独立 App 方案用的 Xcode 团队", "apple", "openXcode", ["appleTV"]), ("pack_tools", "S2Arm 游戏准备工具", "bundled", nil, ["prepare"]),
                          ("library_disk", "游戏库所在磁盘", "storage", "library", ["prepare"])])
        try await settings("R05-X28-missing-each", "environment")
        try await settings("R05-X29-missing-each-end", "environment") { Self.scroll($0, to: 1) }
        try await checks([("xcode", "Xcode", "system", "appStoreXcode", ["prepare"]), ("metal", "Metal 编译组件", "system", nil, ["prepare"])])
        try await settings("R05-X30-no-xcode", "environment")
        m.setXcode(URL(fileURLWithPath: "/tmp/NotXcode.app"))
        try await checks([("ios_platform", "iOS 平台组件", "system", "recheck", ["ipa"])])
        try await settings("R05-X31-xcode-invalid", "environment")
    }

    func testSettingsPagesFitInEveryLanguage() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.remove() }
        let m = fixture.model
        func settings(_ name: String, _ tab: String) async throws {
            try await show(name, fixture, act: { _ in fixture.navigation.focus("settings.tab." + tab); fixture.navigation.handle(.confirm) }) { AnyView(EnvironmentView(model: m)) }
        }
        fixture.runner.overrides["installMode"] = ["mode": "device"]
        for ready in [false, true] {
            fixture.runner.overrides["catalog"] = ["keys": ["ready": ready], "games": [Self.game()]]
            m.refresh()
            try await waitForUI { !m.loading && m.keysReady == ready }
            try await settings(ready ? "R05-01-general" : "R05-X02-keys-missing", "general")
        }
        try await settings("R05-02-iphone-signedout", "iphone")
        fixture.runner.overrides["installMode"] = ["mode": "device", "signChoice": "devCert", "signMode": "devCert", "recommend": "standalone", "recommendWhy": "distribution", "layout": "standalone"]
        fixture.runner.overrides["devCert"] = ["imported": true, "active": true, "cert": Self.cert]
        try m.provider.settings.setCloudSavesFolder(NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs/Saves/Shared between devices/S2Arm")
        try await settings("R05-03-iphone-cert", "iphone")
        try await show("R05-X15-cert-details", fixture) { AnyView(DevCertDetailsSheet(model: m)) }
        fixture.runner.overrides["installMode"] = ["mode": "device", "signChoice": "external", "signMode": "appleId"]
        try await settings("R05-X16-iphone-selfsign", "iphone")
        try m.provider.settings.setCloudSavesFolder(nil)
        fixture.runner.preflightChecks = [
            ["id": "macos", "name": "macOS", "ok": true, "requiredFor": ["prepare", "launch", "ipa"]], ["id": "apple_silicon", "name": "Apple Silicon", "ok": true, "requiredFor": ["prepare", "launch", "ipa"]],
            ["id": "xcode", "name": "Xcode", "ok": false, "message": "还没安装，做 iPhone 包需要", "action": "appStoreXcode", "requiredFor": ["ipa"]],
            ["id": "python", "name": "Python", "ok": true, "requiredFor": ["prepare", "launch"]],
            ["id": "library_location", "name": "游戏库所在位置", "ok": true, "requiredFor": ["prepare"]], ["id": "metal", "name": "Metal 工具链", "ok": false, "message": "还没安装，做 iPhone 包需要", "action": "downloadMetal", "requiredFor": ["ipa"]]]
        m.checkEnvironment()
        try await waitForUI { !m.checks.isEmpty && !m.checking }
        try await settings("R05-05-environment-missing", "environment")
        for (name, check) in [("R05-X12-library-cloud", ["id": "library_location", "name": "游戏库所在位置", "ok": true, "note": "library_in_cloud", "requiredFor": ["prepare"]]),
                              ("R05-X13-library-disk", ["id": "library_disk", "name": "游戏库所在磁盘", "ok": false, "message": "FAT32", "action": "library", "requiredFor": ["prepare"]])] as [(String, [String: Any])] {
            fixture.runner.preflightChecks = [check]
            m.checkEnvironment()
            try await waitForUI { m.checks.count == 1 && m.checks[0].id == check["id"] as? String && !m.checking }
            try await settings(name, "general")
        }
        fixture.runner.preflightChecks = [["id": "macos", "name": "macOS", "ok": true, "requiredFor": ["prepare", "launch", "ipa"]], ["id": "xcode", "name": "Xcode", "ok": true, "requiredFor": ["ipa"]]]
        m.checkEnvironment()
        try await waitForUI { m.checks.count == 2 && !m.checking }
        try await settings("R05-04-environment-ready", "environment")
        try await settings("R05-06-updates", "updates")
    }
}

/// 气泡里的内容直接摆在页面上出图（真气泡是另一个窗口，离屏截不到）
private struct LauncherTipGallery: View {
    @EnvironmentObject private var loc: Localizer
    var body: some View {
        let d = { (k: String) in loc.t("input.deadzone." + k) }
        VStack(spacing: 48) {
            LauncherTipView(content: LauncherTipContent(title: BackendText.launcherText("input.deadzone", language: loc.lang.sharedCode), value: d("default"), lead: d("use"),
                                                        rows: [(d("drift.q"), d("drift.a")), (d("slow.q"), d("slow.a"))], answers: true)).frame(width: 306)
            LauncherTipView(content: DevCertSheet.profileTip(loc)).frame(width: 340)
            LauncherTipView(content: InstallLayoutRow.whyTip(loc)).frame(width: 340)
            LauncherTipView(content: BatchExportView.rebuildTip(loc)).frame(width: 340)
            LauncherTipView(content: LauncherTipContent(title: loc.t("batch.all.latest"))).fixedSize()
            LauncherTipView(content: LauncherTipContent(title: loc.t("console.version.tip.title"), lead: loc.t("console.version.tip"))).frame(width: 340)
            ForEach(["port", "own"], id: \.self) { k in
                LauncherTipView(content: LauncherTipContent(title: loc.t("export.sgrade.tip.\(k).title.mac"), lead: loc.t("export.sgrade.tip.\(k).mac").replacingOccurrences(of: "{0}", with: "2.7.4"))).frame(width: 340)
            }
        }
    }
}

private struct InputGallery: View {
    var body: some View {
        VStack(spacing: 16) {
            LauncherSearchField("Search", text: .constant(""), clearTitle: "Clear").controllerID("input.search").background(InputMark(id: "input.search"))
            LauncherSearchField("Search", text: .constant("Sample"), clearTitle: "Clear").controllerID("input.filled").background(InputMark(id: "input.filled"))
            TextField("", text: .constant("Sample")).textFieldStyle(LauncherTextFieldStyle()).controllerID("input.field").background(InputMark(id: "input.field"))
            SecureField("", text: .constant("Sample")).textFieldStyle(LauncherTextFieldStyle()).controllerID("input.secure").background(InputMark(id: "input.secure"))
            TextField("", text: .constant("Sample"), axis: .vertical).lineLimit(3, reservesSpace: true)
                .textFieldStyle(LauncherTextFieldStyle(verticalInset: LauncherTheme.Space.medium)).controllerID("input.note").background(InputMark(id: "input.note"))
            LauncherPasteField("Paste", text: .constant("Sample"), id: "input.paste.button") { TextField("", text: .constant("Sample")).controllerID("input.paste") }
                .background(InputMark(id: "input.paste"))
        }
    }
}
/// 量外框在哪
private struct InputMark: NSViewRepresentable {
    final class Mark: NSView { var id = "" }
    let id: String
    func makeNSView(context: Context) -> Mark { let view = Mark(); view.id = id; return view }
    func updateNSView(_ view: Mark, context: Context) {}
}

private struct InLoc<Page: View>: View {
    @EnvironmentObject private var loc: Localizer
    @ViewBuilder let page: (Localizer) -> Page
    var body: some View { page(loc) }
}

/// 只收语言代码的页面：跟着出图的语言走
private struct OriginalsTipShot: View {
    let files: [MissingFile]
    @EnvironmentObject private var loc: Localizer
    var body: some View { LauncherTipView(content: files.tip(loc)).frame(width: 392) }
}

private struct InLanguage<Page: View>: View {
    @EnvironmentObject private var loc: Localizer
    @ViewBuilder let page: (String) -> Page
    var body: some View { page(loc.lang.sharedCode) }
}

private final class ClickCountingWindow: NSWindow {
    var clicks = 0
    override func sendEvent(_ event: NSEvent) { if event.type == .leftMouseDown { clicks += 1 }; super.sendEvent(event) }
}
