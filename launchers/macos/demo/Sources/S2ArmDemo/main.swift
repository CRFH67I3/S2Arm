// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
@testable import NXCore
@testable import NXLauncher
@testable import NX2AppleUI

@MainActor final class DemoDelegate: NSObject, NSApplicationDelegate {
    var console: NSWindow!
    private var awake: NSObjectProtocol?
    func applicationDidFinishLaunching(_ n: Notification) {
        LauncherMotion.still = false
        if ["--flows", "--tour", "--walk"].contains(CommandLine.arguments.dropFirst().first) { awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "demo") }   // 窗口被盖住时系统会让它变慢
        var shown = LauncherWindowPresenter.appKit; shown.runPanel = { p in MainActor.assumeIsolated { Stage.shared.pick(p) } }; LauncherWindowPresenter.current = shown
        let c = NSWindow(contentRect: CGRect(x: 0, y: 0, width: Console.width, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        c.title = "Demo 控制台"; c.isReleasedWhenClosed = false; c.contentView = NSHostingView(rootView: Console())
        if let v = NSScreen.main?.visibleFrame { c.setFrameTopLeftPoint(NSPoint(x: v.minX + 12, y: v.maxY - 12)) }
        console = c; c.makeKeyAndOrderFront(nil)
        let t = Timer(timeInterval: 0.3, repeats: true) { _ in MainActor.assumeIsolated { Stage.shared.tick() } }; RunLoop.main.add(t, forMode: .common)
        NSApp.activate()
        let args = Array(CommandLine.arguments.dropFirst()), rest = Array(args.dropFirst(2))
        switch args.first {
        case "--flows" where args.count > 1: Task { await Flows.run(args[1], only: rest) }
        case "--tour" where args.count > 1: Task { await Tour.run(args[1], only: rest, walking: false) }
        case "--walk" where args.count > 1: Task { await Tour.run(args[1], only: rest, walking: true) }
        default: Stage.shared.open(Scenarios.all.first { args.first == "--scene" && $0.id == args.last } ?? Scenarios.all.first { $0.id == "home" }!)
        }
    }
    @objc func about() { S2ArmAboutMenu.open(name: "S2Arm", language: Lang.initial()) }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { console.makeKeyAndOrderFront(nil); if Stage.shared.window?.isVisible != true { Stage.shared.reopen() }; return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
}

// 用户文件夹换成自己的：界面里照用户文件夹找的路径（手柄顺序、iCloud 云盘等）都落到自己这份。环境变量要在程序起来之前就有，所以重开一次自己
if getenv("CFFIXED_USER_HOME") == nil {
    let home = DemoPaths.root.appendingPathComponent("home")
    for d in ["Library/Preferences", "Library/Application Support"] { try? FileManager.default.createDirectory(at: home.appendingPathComponent(d), withIntermediateDirectories: true) }
    setenv("CFFIXED_USER_HOME", home.path, 1)
    var argv = CommandLine.arguments.map { strdup($0) } + [nil]
    execv(Bundle.main.executablePath!, &argv); fatalError("重开失败：\(errno)")
}
if CommandLine.arguments.dropFirst().first == "--list" {   // 编号<Tab>标题，run.sh 用
    MainActor.assumeIsolated {
        if CommandLine.arguments.last == "flows" { for f in Flows.all { print(f.id, f.title, separator: "\t") } } else { for s in Scenarios.all { print(s.id, s.title, separator: "\t") } }
    }
    exit(0)
}
let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { DemoDelegate() }
app.delegate = delegate; app.setActivationPolicy(.regular)
let menu = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem()
appItem.submenu = NSMenu(); let aboutItem = appItem.submenu!.addItem(withTitle: "关于 S2Arm", action: #selector(DemoDelegate.about), keyEquivalent: ""); aboutItem.target = delegate; appItem.submenu!.addItem(withTitle: "结束 S2Arm Demo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
editItem.submenu = NSMenu(title: "编辑")
for (t, a, k) in [("剪切", "cut:", "x"), ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] { editItem.submenu!.addItem(withTitle: t, action: Selector((a)), keyEquivalent: k) }
menu.addItem(appItem); menu.addItem(editItem); app.mainMenu = menu
app.run()
