// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 从首页开始，按画面上真的按钮，一路走完每条流程，并检查做完的结果。run.sh flows [流程…]
// 后端是示例数据；检查的是画面接不接得起来、按钮按得到、做完状态对不对
import AppKit
@testable import NXLauncher
@testable import NXModel
@testable import NX2AppleUI
@testable import S2ArmAppleAdapter

@MainActor struct Flow: @preconcurrency Identifiable { let id: String, title: String; var data: (inout DemoScene) -> Void = { _ in }; let steps: @MainActor (Stage) async throws -> Void }
struct Wrong: Error, CustomStringConvertible { let description: String }

extension Stage {
    var sheets: Int { var n = 0, w = window; while let s = w?.attachedSheet { n += 1; w = s }; return n }
    func expect(_ what: String, _ ok: Bool) throws { if !ok { throw Wrong(description: "不对：\(what)") } }
    func opened(_ n: Int = 1) async throws { try await until("第 \(n) 层弹窗") { sheets >= n }; try await pause(450) }
    func shut(_ n: Int = 0) async throws { try await until("关到剩 \(n) 层弹窗") { sheets == n }; try await pause(250) }
    /// 系统提示框：按不是取消的那一颗
    func agree() async throws {
        try await opened(); var top = window!; while let s = top.attachedSheet { top = s }
        func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
        let all = buttons(top.contentView!).filter { $0.isEnabled && !$0.isHidden && !$0.title.isEmpty }
        guard let yes = all.first(where: { $0.keyEquivalent != "\u{1b}" }) else { throw Wrong(description: "提示框没有可按的按钮") }
        yes.performClick(nil); try await pause(300)
    }
    /// 最上层弹窗里第一个这样开头的按钮（名单这种内容会变的，不写死是哪一个）
    func shown(_ prefix: String) throws -> String {
        var top = window!; while let s = top.attachedSheet { top = s }
        guard let hit = model.gamepad.targets(in: top).first(where: { $0.id.hasPrefix(prefix) }) else { throw Wrong(description: "没有 \(prefix) 开头的按钮") }
        return hit.id
    }
    func idle() async throws { try await until("任务都做完", seconds: 60) { !model.tasks.isEmpty && !model.tasks.contains { $0.state.live } }; try await pause(300) }
    func select(_ id: String) async throws { model.selectedID = id; try await pause(350) }
    /// 下拉菜单：打开，选一项
    func choose(_ menu: String, _ option: String) async throws { try await press(menu); try await pause(350); try await press(option) }
}

@MainActor enum Flows {
    private static func ready(_ d: inout DemoScene) { d.environmentReady = true }
    private static func out(_ d: inout DemoScene) { d.account = ["account": "", "enabled": true]; d.environmentReady = true }
    private static func cloud(_ s: String) -> (inout DemoScene) -> Void { { $0.cloud = s; $0.phones[1]["online"] = NSNull() } }
    private static func saves(_ s: Stage) async throws {
        try await s.press("hero.more"); try await s.press("more.saves"); try await s.opened()
        try await s.until("读存档") { s.model.saveDesk("fixture").shelf != nil }; try await s.pause(400)
    }
    private static func signing(_ s: Stage) async throws {
        try await s.press("card." + S2ArmLauncherModel.consoleID); try await s.pause(500); try await s.press("console.signing"); try await s.opened(); try await s.pause(500)
    }
    private static func signIn(_ s: Stage) async throws {
        s.tick(); try await s.pause(200); try await s.press("appleLogin.signIn")
        try await s.until("要验证码") { if case .needCode = s.model.appleLoginPhase { true } else { false } }
        try await s.pause(250); s.tick(); try await s.pause(200); try await s.press("appleLogin.confirm")
    }
    private static func restore(_ s: Stage, _ from: SaveSource, _ to: String) async throws {
        let d = s.model.saveDesk("fixture"); d.pick(from); d.aim(to); try await s.pause(250); try await s.press("saves.restore"); try await s.opened(2)
    }

    static let all: [Flow] = [
        Flow(id: "import", title: "新增游戏：选文件、缺密钥、选密钥、重新检查、完成", data: { $0.keys = false }) { s in
            let before = s.model.games.count
            try await s.press("top.import"); try await s.opened(); s.model.gamepad.handle(.submit)
            try await s.until("检查完") { !s.model.busy && s.model.importPage == .results }; try await s.pause(400)
            try s.expect("有等密钥的游戏", !s.model.pendingImport.isEmpty)
            try await s.press("import.keys.browse"); try await s.until("放好密钥再检查完") { !s.model.busy && s.model.pendingImport.isEmpty }; try await s.pause(400)
            try s.expect("坏文件留着原因", s.model.importChecks.contains { $0.state == .failed })
            try await s.press("import.copyErrors"); try await s.press("import.done"); try await s.shut()
            try s.expect("游戏库多了游戏（\(before)→\(s.model.games.count)）", s.model.games.count > before)
        },
        Flow(id: "pack", title: "出包：选平台、开始、看进度、完成、清掉记录", data: ready) { s in
            try await s.select("fixture-3"); try await s.press("hero.more"); try await s.press("more.export"); try await s.pause(400)
            for p in [ExportPlatform.ios, .android] where !s.model.exportTargets.contains(p) { try await s.press("export.platform." + p.rawValue) }
            try await s.press("export.start"); try await s.until("任务出现") { !s.model.tasks.isEmpty }; try await s.press("top.tasks"); try await s.idle()
            try s.expect("都完成", s.model.tasks.allSatisfy { $0.state == .completed })
            try await s.press("tasks.clear"); try s.expect("清单空了", s.model.tasks.isEmpty)
            try await s.press("tasks.library"); try s.expect("iPhone 版记下来了", s.game("fixture-3").iphoneReady)
        },
        Flow(id: "pack-stop", title: "出包到一半停止：先选继续，再真的停止，再重试", data: ready) { s in
            s.platforms([.ios]); s.model.exportFor = "fixture-3"; try await s.pause(400); s.hold(0.4); try await s.press("export.start")
            try await s.until("出包到一半") { s.runner.holding }; try await s.press("top.tasks")
            try await s.press("tasks.stop"); try await s.opened(); try await s.press("task.goOn"); try await s.shut(); try s.expect("还在做", s.model.tasks.contains { $0.state.live })
            try await s.press("tasks.stop"); try await s.opened(); try await s.press("task.end"); try await s.shut(); s.resume(); try await s.idle()
            try s.expect("记成取消", s.model.tasks.first?.state == .cancelled)
        },
        Flow(id: "pack-retry", title: "出包失败：任务页写原因，按重试后完成", data: { ready(&$0); $0.fail["export"] = "disk_full" }) { s in
            s.platforms([.ios]); s.model.exportFor = "fixture-3"; try await s.pause(400); try await s.press("export.start"); try await s.idle()
            try s.expect("失败", s.model.tasks.first?.state == .failed); s.runner.scene.fail = [:]
            s.model.openTasks(); try await s.press("tasks.retry"); try await s.until("重试开始") { s.model.tasks.contains { $0.state != .failed } }; try await s.idle()
            try s.expect("重试后完成", s.model.tasks.contains { $0.state == .completed })
        },
        Flow(id: "metal", title: "缺组件：在出包页下载，好了直接开始") { s in
            s.platforms([.mac]); s.model.exportFor = "fixture-3"; try await s.until("发现缺组件") { s.model.missingMetal != nil && !s.model.checking }
            try await s.press("export.download.metal"); try await s.until("装好", seconds: 30) { s.model.missingMetal == nil && !s.model.checking }
            try await s.press("export.start"); try await s.idle(); try s.expect("完成", s.model.tasks.contains { $0.kind == .export && $0.state == .completed })
        },
        Flow(id: "metal-ios", title: "两个组件都缺：一起点，iOS 排队，Metal 好了自动接着下载") { s in
            s.platforms([.ios]); s.model.exportFor = "fixture-3"; try await s.until("发现缺组件") { s.model.missingMetal != nil && s.model.missingIOS != nil && !s.model.checking }
            try await s.press("export.download.metal"); try await s.press("export.download.ios_platform")
            try s.expect("iOS 排队", s.model.repairQueue.map(\.id) == ["ios_platform"])
            try await s.until("自动接着下载 iOS", seconds: 30) { s.model.missingMetal == nil && s.model.componentJob(.downloadIosPlatform) != nil }
            try await s.until("都装好", seconds: 30) { s.model.missingIOS == nil && !s.model.checking }
        },
        Flow(id: "delete", title: "还有任务时删除游戏：选先停下，再删", data: ready) { s in
            s.platforms([.ios]); s.model.exportFor = "fixture-3"; try await s.pause(400); s.hold(0.4); try await s.press("export.start"); try await s.until("出包到一半") { s.runner.holding }
            s.model.closeTasks(); try await s.select("fixture-3"); try await s.press("hero.more"); try await s.press("more.delete"); try await s.opened()
            try await s.press("task.delete.stop"); try await s.press("delete.go"); try await s.shut(); s.resume(); try await s.idle()
            try await s.until("删好") { !s.game("fixture-3").ready }
        },
        Flow(id: "install", title: "导出并安装到两台：一台锁着，任务页重试", data: { ready(&$0); $0.fail["install@D1"] = "device_locked" }) { s in
            try await s.press("hero.exportSheet"); try await s.opened(); try await s.pause(500)
            for d in ["D1", "D2"] { try await s.press("exportsheet.device." + d) }
            try await s.press("exportsheet.start"); try await s.until("任务出现") { !s.model.tasks.isEmpty }; try await s.idle()
            try s.expect("iPhone 没成、iPad 装好", s.model.tasks.contains { $0.state == .failed && $0.device?.id == "D1" } && s.model.tasks.contains { $0.state == .completed && $0.device?.id == "D2" })
            s.runner.scene.fail = [:]; if s.model.tasks.first(where: { $0.state == .failed }) != nil { s.model.openTasks(s.model.tasks.first { $0.state == .failed }!.id) }
            try await s.pause(300); try await s.press("tasks.retry"); try await s.until("重试开始") { !s.model.tasks.contains { $0.state == .failed } }; try await s.idle()
            try s.expect("两台都好了", s.model.tasks.contains { $0.state == .completed && $0.device?.id == "D1" })
        },
        Flow(id: "login", title: "Apple 登录：验证码打错留在原页，再打一次成功", data: out) { s in
            try await s.press("top.settings"); try await s.opened(); try await s.press("settings.done"); try await s.shut()
            try await s.login(fail: "two_factor_wrong"); try await signIn(s); try await s.until("说打错了") { if case .failed = s.model.appleLoginPhase { true } else { if case .needCode(let p) = s.model.appleLoginPhase { "\(p)".contains("wrong") } else { false } } }
            try s.expect("弹窗还在", s.sheets == 1); s.runner.scene.fail = [:]; try await s.press("appleLogin.close"); try await s.shut()
            try await s.login(); try await signIn(s); try await s.until("登录成功") { if case .done = s.model.appleLoginPhase { true } else { s.sheets == 0 } }
            try s.expect("账号记下来了", (s.runner.scene.account["account"] as? String)?.isEmpty == false)
        },
        Flow(id: "console-update", title: "总控台：勾两款更新，任务页完成，状态变最新") { s in
            try await s.press("card." + S2ArmLauncherModel.consoleID); try await s.pause(600)
            s.model.updateSelected(ids: ["FIXTURE-1", "FIXTURE-2"], device: "D1"); try await s.press("console.progress.open"); try await s.idle()
            try s.expect("完成", s.model.tasks.allSatisfy { $0.state == .completed }); try await s.press("tasks.library")
        },
        Flow(id: "console-restore", title: "总控台：装回上一版，确认、进度、完成") { s in
            try await s.press("card." + S2ArmLauncherModel.consoleID); try await s.pause(600); let old = s.runner.scene.phones[0]["version"] as? String
            try await s.press("console.version.restore"); try await s.agree(); try await s.until("装回完成", seconds: 30) { s.finished(s.model.lastPhoneSession) || s.finished(s.model.phoneSession) }
            try s.expect("版本对调", s.runner.scene.phones[0]["version"] as? String != old)
        },
        Flow(id: "sign-move", title: "签署管理：换团队，确认后套用", data: { $0.cert = "dev" }) { s in
            try await signing(s); for id in ["sign.team.change", "sign.pick.TEAMPAID", "sign.choose"] { try await s.press(id); try await s.pause(450) }
            try await s.press("sign.apply"); try await s.opened(2); try await s.press("sign.move.do"); try await s.shut()
            try s.expect("记下新团队", s.runner.scene.signing["D1"]?["team"] as? String == "TEAMPAID")
        },
        Flow(id: "sign-remove", title: "签署管理：移除设备，连手机上的一起删（先备份）") { s in
            try await signing(s); try await s.press("sign.remove"); try await s.opened(2); try await s.press("sign.remove.also"); try await s.press("sign.remove.do")
            try await s.until("移除完", seconds: 30) { !s.runner.scene.phones.contains { $0["device"] as? String == "D1" } }; try await s.shut()
        },
        Flow(id: "tv", title: "Apple TV：切过去、立即备份、更新一款") { s in
            try await s.press("card." + S2ArmLauncherModel.consoleID); try await s.until("读到电视") { !s.model.appleTVs.isEmpty }; s.model.switchConsole(to: .appleTV("T1")); try await s.pause(500)
            try await s.press("console.tv.backup"); try await s.pause(1500)
            s.model.consoleTVSelection = ["FIXTURE-2"]; try await s.pause(300); try await s.press("console.tv.push"); try await s.until("任务出现") { !s.model.tasks.isEmpty }; try await s.idle()
            try s.expect("完成", s.model.tasks.allSatisfy { $0.state == .completed })
        },
        Flow(id: "sgrade", title: "S 级优化升级：全选、开始、关掉页面，主按钮写进度，全部做完", data: { Scenarios.sgradeGames(&$0) }) { s in
            try await s.press("library.sgradeUpgrade"); try await s.opened(); try await s.pause(1000)
            try await s.press("sgrade.upgrade.selectAll"); try await s.press("sgrade.upgrade.batch")
            try await s.until("第一款在升") { (s.model.sgradeProgress("fixture") ?? 0) > 0 }; try await s.press("sgrade.upgrade.close"); try await s.shut()
            try s.expect("别的款在排队", s.model.sgradeQueued("fixture-2"))
            try await s.until("全部升完", seconds: 60) { s.model.sgradeBatch == nil && s.game("fixture-2").sgrade }
            try s.expect("主按钮能按了，封面有 S", !s.model.sgradeUpgrading("fixture") && s.game().sgrade)
        },
        Flow(id: "batch", title: "批量：勾选没出过的和要装的，开始，全部做完", data: { Scenarios.batchGames(&$0) }) { s in
            try await s.press("home.more"); try await s.pause(300); try await s.press("home.batch"); try await s.until("读设备") { !s.model.batchReading }; try await s.pause(500)
            for id in ["batch.rebuild.b6", "batch.android.b7", "batch.tvos.b1", "batch.android.b1", "batch.android.b2"] { try await s.press(id) }
            try await s.press("batch.start"); try await s.until("任务出现") { s.model.tasks.count > 3 }; try await s.idle()
            try s.expect("没有失败", !s.model.tasks.contains { $0.state == .failed }); try await s.press("tasks.tab.device"); try await s.press("tasks.tab.pack")
        },
        Flow(id: "save-backup", title: "存档：备份 iPhone、备份 Mac，再备份一次不多一份", data: cloud("fine")) { s in
            try await saves(s); let d = s.model.saveDesk("fixture"), n = d.phoneBackups("D1").count
            try await s.press("saves.backup.D1"); try await s.until("备份好") { if case .done = d.backing["D1"] { true } else { false } }; try await s.pause(500)
            let once = d.phoneBackups("D1").map(\.id); try s.expect("多了新的一份（最多 10 份，原 \(n)）", once.count == min(10, n + 1))
            try await s.press("saves.backup.D1"); try await s.until("又备份好") { if case .done(added: false) = d.backing["D1"] { true } else { false } }; try await s.pause(500)
            try s.expect("内容一样，没有多一份", d.phoneBackups("D1").count == once.count)
            try await s.press("saves.backup.mac"); try await s.until("Mac 备份好") { if case .done = d.backing["mac"] { true } else { false } }
        },
        Flow(id: "save-delete", title: "存档：选一份，先取消，再删除", data: cloud("fine")) { s in
            try await saves(s); let n = s.runner.scene.saves.mac.count
            try await s.press("saves.row.mac.m1.trash")
            try await s.opened(2); try await s.press("saves.delete.cancel"); try await s.shut(1); try s.expect("取消后都还在", s.runner.scene.saves.mac.count == n)
            try await s.press("saves.row.mac.m1.trash"); try await s.opened(2); try await s.press("saves.delete.confirm"); try await s.shut(1)
            try await s.until("删掉一份") { s.runner.scene.saves.mac.count == n - 1 }
        },
        Flow(id: "save-to-phone", title: "存档：Mac 备份恢复到 iPhone，原来的先留一份", data: cloud("fine")) { s in
            try await saves(s); try await restore(s, .mac("m1"), "D1"); try await s.until("恢复好", seconds: 30) { s.model.saveDesk("fixture").restore?.live == false }
            if case .done = s.model.saveDesk("fixture").restore?.step {} else { throw Wrong(description: "恢复没有完成") }
            try s.expect("iPhone 上是选的那份", s.runner.scene.saves.device["D1"] == "m1"); try s.expect("原来的留了备份", s.runner.scene.saves.phone.contains { $0.device == "D1" && $0.content == "d1" })
            try await s.pause(300); try await s.press("saves.restore.done"); try await s.shut(1)
        },
        Flow(id: "save-to-mac", title: "存档：iPhone 目前的存档放到 Mac", data: cloud("fine")) { s in
            try await saves(s); try await restore(s, .deviceNow("D1"), "mac"); try await s.until("恢复好", seconds: 30) { s.model.saveDesk("fixture").restore?.live == false }
            if case .done = s.model.saveDesk("fixture").restore?.step {} else { throw Wrong(description: "恢复没有完成") }
            try await s.pause(300); try await s.press("saves.restore.done"); try await s.shut(1)
        },
        Flow(id: "save-stop", title: "存档：还没写入时停止，设备上的不变", data: cloud("fine")) { s in
            try await saves(s); s.hold(0.3); try await restore(s, .mac("m1"), "D1"); try await s.until("备份到一半") { s.runner.holding }
            try await s.press("saves.restore.stop"); s.resume(); try await s.until("停下") { s.model.saveDesk("fixture").restore?.live != true }
            try s.expect("iPhone 上的没动", s.runner.scene.saves.device["D1"] == "d1")
        },
        Flow(id: "save-lost", title: "存档：写到一半断线，接回来按重试完成", data: { cloud("fine")(&$0); $0.fail["phoneSaveRestore"] = "device_disconnected" }) { s in
            try await saves(s); try await restore(s, .mac("m1"), "D1"); try await s.until("断线") { if case .lost = s.model.saveDesk("fixture").restore?.step { true } else { false } }
            s.runner.scene.fail = [:]; try await s.pause(300); try await s.press("saves.restore.retry"); try await s.until("恢复好", seconds: 30) { if case .done = s.model.saveDesk("fixture").restore?.step { true } else { false } }
            try s.expect("iPhone 上是选的那份", s.runner.scene.saves.device["D1"] == "m1"); try await s.pause(300); try await s.press("saves.restore.done"); try await s.shut(1)
        },
        Flow(id: "cloud", title: "iCloud 两边不同：同步时选一份，另一份留成备份", data: cloud("conflict")) { s in
            try await saves(s); try await s.press("saves.cloud.sync"); try await s.until("选一份") { s.model.cloudConflict != nil }; try await s.opened(2)
            try await s.press("cloud.conflict.0"); try await s.press("cloud.conflict.use"); try await s.shut(1); try await s.until("不再冲突") { s.model.cloudConflict == nil }
            try await s.press("saves.cloud.settings"); try await s.pause(800); try s.expect("到了设置", s.model.showEnvironment)
        },
        Flow(id: "storage", title: "存储空间：三个分页来回切") { s in
            try await s.press("hero.more"); try await s.press("more.freeSpace"); try await s.opened()
            for id in ["space.mode.overview", "space.mode.saves", "space.mode.game"] { try await s.press(id); try await s.pause(400) }
            try await s.press("space.close"); try await s.shut()
        },
        Flow(id: "pad", title: "手柄：X 开搜索、停在游戏上按确认开始") { s in
            s.pad(.playstation); let nav = s.model.gamepad; nav.handle(.search); try await s.pause(500)
            try s.expect("搜索打开", nav.focusedID?.hasPrefix("home.search") == true || s.sheets > 0 || s.window?.childWindows?.isEmpty == false); nav.handle(.back); try await s.pause(500)
            try await s.until("停在游戏上") { nav.focus("card.fixture"); return nav.focusedID == "card.fixture" }; nav.handle(.confirm)
            try await s.until("开始游戏") { s.model.playSession != nil }; s.model.stop()
        },
        Flow(id: "credits", title: "致谢名单：顶栏打开、点名字没有动作、免责声明、关闭") { s in
            try await s.press("top.credits"); try await s.opened(); try await s.press(try s.shown("credits.person.")); try await s.pause(300); try s.expect("点名字没有动作", s.sheets == 1)
            try await s.press("credits.disclaimer"); try await s.opened(2); try await s.press("disclaimer.close"); try await s.shut(1); try await s.press("credits.close"); try await s.shut()
        },
    ]

    static func run(_ folder: String, only: [String]) async {
        let report = Report(folder)
        for (_, f) in Report.mine(all, only: only) {
            let from = Date(); Stage.shared.open(Scenario(id: "flow-" + f.id, title: f.title, data: f.data) { s in s.runner.tick = 15; try await f.steps(s) })
            repeat { try? await Task.sleep(for: .milliseconds(50)) } while Stage.shared.opening && Date().timeIntervalSince(from) < 120
            Tour.shoot(report.folder.appendingPathComponent(f.id + ".png"))
            report.add(Stage.shared.opening ? "超过 120 秒" : Stage.shared.problem, f.id, f.title, String(format: "%.1fs", Date().timeIntervalSince(from)))
        }
        exit(0)
    }
}
