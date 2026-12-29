// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 示例 App 的整套假数据与假后端：不起任何真的作业、不连网、不碰游戏库
import Foundation
@testable import S2ArmAppleAdapter
@testable import NX2AppleUI

/// 一个场景＝开场时的数据。之后的操作由 DemoRunner 改这份数据，画面读回来就是改过的样子
struct DemoScene {
    var games = DemoLibrary.games
    var keys = true
    /// 存档和备份：只有示例冒险有，内容用一个代号代表
    var saves = DemoSaves()
    /// iCloud 同步：nil＝没有开启、fine＝同步过、never＝还没同步、conflict＝两边不同、failed＝没下载完
    var cloud: String?
    var phones = [DemoLibrary.phone(), DemoLibrary.pad()]           // iPhone、iPad 各一台，都接着线
    var android = true
    /// Android 手机：序号、型号、装了哪些游戏（值＝和游戏库一不一致）
    var androids: [(serial: String, model: String, games: [String: Bool])] = [("A1", "Pixel 9 Pro", ["fixture": true, "fixture-2": false])]
    var tvs: [[String: Any]] = [["id": "T1", "name": "客厅的 Apple TV", "online": true, "installed": true, "version": "0.8.4", "current": false, "team": "TEAMPAID", "teamName": "Example Studio",
                                 "expiresAtEstimate": Date().addingTimeInterval(212 * 86400).timeIntervalSince1970, "backupAt": Date().addingTimeInterval(-720).timeIntervalSince1970,
                                 "games": [["gameId": "fixture", "matchesLibrary": true], ["gameId": "fixture-2", "matchesLibrary": false]]], ["id": "T2", "name": "卧室", "online": false]]
    /// 签署管理：账号的团队、问苹果时的错误、各设备套用过的设置（没套用过＝没有）、手机上的 S2Arm、要付费团队的游戏
    var teams: [[String: Any]] = [["id": "TEAMPAID", "name": "Example Studio", "free": false], ["id": "TEAMFIXA", "name": "示例团队", "free": true]]
    var signProblem = "", signing: [String: [String: Any]] = [:], needsPaid = ["fixture-2"], tvBackup = "done"
    var apps: [[String: Any]] = [["bundleId": "io.s2arm.games.teamfixa", "version": "0.8.6", "team": "TEAMFIXA", "mine": true, "using": true, "games": 3], ["bundleId": "com.altstore.s2arm", "version": "0.8.6", "team": "TEAMOTHER", "mine": false, "using": false, "games": 1]]
    var hints: [String: [String]] = ["fixture-1": ["rewriter"], "fixture-2": ["shader"]]
    var environmentReady = false
    /// 只缺 iOS 平台组件，Metal 已经有
    var iosMissing = false
    // 用户在介面上选过的，存了要记得
    var cert: String?                                              // 导入的证书：dev 开发、dist 发布、single 只给一个 App 的描述文件
    var signMode = "appleId", layout: String?, layoutGames: [String: String] = [:]
    var account = DemoLibrary.account                              // 缺省已登录 Apple ID、没有导入证书
    var settings: [String: [String: Any]] = [:]                    // 游戏 → 启动设置
    var graphics = ["ws": true, "fps": true], cheats: [String: Bool] = ["a.txt/0": true], mods = ["示例材质包": true]
    var inputs: [String: [Int: Any]] = [:], defaultInput: Any?     // 游戏 → 第几位玩家 → 按键
    /// 动作 → 错误码：这个动作跑到一半失败。键是作业名，或作业名@设备 / 游戏，如 install@D1
    var fail: [String: String] = [:]
    /// 密钥文件放进去之后：good 能用、old 版本不够（游戏读不了）
    var keysOld = false
    /// Apple 登录要不要验证码、苹果要求先等几秒
    var loginCode = true, loginWait = 0
}

enum DemoLibrary {
    static func art(_ n: String) -> String { DemoCovers.path(n) }
    static func make(_ id: String, _ name: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        var g: [String: Any] = ["id": id, "name": name, "display": "1.0.0", "ready": true, "needsPreparation": false, "missing": [String](), "iphoneReady": true, "androidReady": true, "buildable": true, "sgrade": true,
                                "playtime": ["seconds": 64800, "lastPlayed": Date().timeIntervalSince1970 - 86400],
                                "sizes": ["measured": true, "sources": 0, "categories": ["resources": 6_200_000_000, "programs": 5_800_000_000, "playerData": 12_000_000, "cache": 840_000_000]] as [String: Any]]
        g.merge(extra) { $1 }; g["iphoneExportable"] = g["iphoneReady"] as? Bool ?? false
        return g
    }
    /// 六款各代表一种状态
    static var games: [[String: Any]] { MainActor.assumeIsolated { [
        make("fixture", "示例冒险", ["iphoneInstall": ["at": Date().timeIntervalSince1970 - 86400], "iphoneRestorable": true, "appleTvReady": true, "cover": art("adventure"), "banner": art("adventure")]),                          // 全部做好
        make("fixture-1", "示例赛车", ["androidReady": false, "cover": art("race"), "banner": art("race")]),                            // 没有 Android 版
        make("fixture-2", "示例派对", ["iphoneInstall": ["at": Date().timeIntervalSince1970 - 86400], "cover": art("party"), "banner": art("party")]),                                                  // 建议更新
        make("fixture-3", "示例农场", ["cover": art("farm"), "banner": art("farm"), "ready": false, "needsPreparation": true, "iphoneReady": false, "androidReady": false, "playtime": [:] as [String: Any]]),   // 刚加入，还没导出过
        make("fixture-4", "示例海洋：失落群岛的漫长旅程与最后的守护者 完全版＋追加内容合集 数位豪华特典 十周年纪念重制版", ["cover": art("ocean"), "banner": art("ocean"), "sgrade": false, "iphoneReady": false]),           // 只有 Mac 和 Android
        make("fixture-5", "示例乐园"),                                                                           // 封面一直在下载
    ] } }
    static var account: [String: Any] { ["account": "demo@example.com", "team": "TEAMFIXA", "teamName": "示例团队", "enabled": true] }
    /// 第二台：只装过三款，其他还没传
    static func pad() -> [String: Any] {
        let on = [("fixture", "latest"), ("fixture-1", "latest"), ("fixture-2", "suggested"), ("fixture-3", "notPushed"), ("fixture-4", "notPushed"), ("fixture-5", "notPushed")]
        return phone().merging(["previousVersion": NSNull(), "device": "D2", "name": "示例 iPad", "kind": "iPad", "games": on.map { ["gameId": $0.0, "state": $0.1, "reasons": $0.1 == "suggested" ? ["rewriter"] : [], "dataOnComputer": true] as [String: Any] }]) { $1 }
    }
    static func phone(choice: Bool = false) -> [String: Any] {
        let on: [(String, String)] = [("fixture", "latest"), ("fixture-1", "suggested"), ("fixture-2", "suggested"), ("fixture-3", "notPushed"), ("fixture-4", "latest"), ("fixture-5", "needsData")]
        var p: [String: Any] = ["device": "D1", "name": "示例 iPhone", "kind": "iPhone", "installed": true, "shellCurrent": true, "bundleId": "io.s2arm.games.teamfixa", "free": true, "online": "usb", "signMode": "appleId",
                                "installedBy": "launcher", "version": "0.8.6", "previousVersion": "0.8.5", "actions": ["handOverIdentity"], "expiresAtEstimate": Date().addingTimeInterval(5 * 86400 - 60).timeIntervalSince1970,
                                "games": on.map { ["gameId": $0.0, "state": $0.1, "reasons": $0.1 == "suggested" ? ["rewriter"] : [], "dataOnComputer": $0.1 != "needsData"] as [String: Any] }]
        if choice {
            p["needsChoice"] = true
            p["candidates"] = [["bundleId": "io.s2arm.games.teamfixa", "team": "TEAMFIXA", "byThisLauncher": true, "displayName": "S2Arm"], ["bundleId": "io.s2arm.games.teamfixc", "team": "TEAMFIXC", "byThisLauncher": false], ["bundleId": "com.altstore.s2arm.TEAMFIXB", "team": "TEAMFIXB", "byThisLauncher": false, "identityTeam": "TEAMFIXB"]]
        }
        return p
    }
}

/// 有状态的假后端：会改数据的动作真的改 scene，要花时间的动作逐步送进度，可取消、可指定失败。没列到的一律当成做好了、没有内容
final class DemoRunner: JobProcessRunner, @unchecked Sendable {
    final class Handle: JobProcessHandle { var stop = false; func terminate() { stop = true } }
    /// 环境检查回什么
    var checks: [[String: Any]] = []
    var scene: DemoScene
    /// 每一步停多久，毫秒
    var tick = 120
    /// 进度走到这里先停住，让人慢慢看；nil＝不停
    var holdAt: Double?
    var holding = false
    /// 停住时同时演出的状态：unlock＝等解锁、reconnect＝等重新连接、installing＝正在装进手机、wrote＝已经传了一部分
    var holdState: String?
    @MainActor func hold(_ at: Double, _ h: Handle, _ emit: ([String: Any]) -> Void = { _ in }) async {
        while let stop = holdAt, at >= stop, !h.stop {
            if !holding {
                switch holdState {
                case "unlock", "reconnect": emit(["type": "message", "message": "", "waiting": ["reason": holdState!, "seconds": 120]])
                case "installing": emit(["type": "message", "message": "", "installing": true])
                case "wrote": emit(["type": "message", "message": "", "wrote": true])
                default: break
                }
            }
            holding = true; try? await Task.sleep(for: .milliseconds(60))
        }
        if holding, holdState == "unlock" || holdState == "reconnect" { emit(["type": "message", "message": "", "waiting": [String: Any]()]) }
        holding = false
    }
    /// 错误码 → 共用错误表的说明，和作业层写的下一步
    static let errors: [String: [String: String]] = (try? Data(contentsOf: Bundle.main.resourceURL!.appendingPathComponent("errors.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: String]] } ?? [:]
    static func diagnostic(_ code: String) -> [String: Any] {
        let e = errors[code] ?? [:]; return ["code": code, "severity": "error", "summary": e["detail"] ?? code, "message": e["detail"] ?? code, "suggestion": e["next"] ?? ""]
    }
    /// 一条作业事件。有进度的带上时刻（同作业层 advancedAt），界面才有「上次前进 N 秒前」；停在半路时不送，秒数一直涨
    static func event(_ task: Any, _ d: [String: Any]) -> [String: Any] {
        var e: [String: Any] = ["schema": 1, "taskId": task]
        if ["stage", "progress"].contains(d["type"] as? String) { e["advancedAt"] = Date().timeIntervalSince1970 }
        return e.merging(d) { $1 }
    }
    /// 苹果的下载工具有时整段不报进度：只送阶段，不送百分比
    var quietDownload = false
    init(_ scene: DemoScene) { self.scene = scene }

    /// 要跑一段时间的动作 → 各阶段（用后端真的会送的句子，介面才翻得出来）
    private var safety: (id: String, added: Bool)?   // 这次恢复前留的那份
    static let stages: [String: [String]] = [
        "build": ["提取并核对着色器", "转换并编译 Metal 着色器"], "ipa": ["提取并核对着色器", "转换并编译 Metal 着色器"], "updateGame": ["提取并核对着色器", "转换并编译 Metal 着色器"],
        "install": ["找签名账号与 iPhone", "用你的 Apple ID 签名", "装到 iPhone", "把游戏资源推进 iPhone（只推变了的文件；第一次要几分钟）"],
        "installUpdate": ["找签名账号与 iPhone", "用你的 Apple ID 签名", "装到 iPhone"], "installRestore": ["找签名账号与 iPhone", "装回上一版 S2Arm"],
        "installRemove": ["找 iPhone", "备份这款的存档", "删除手机上这款"], "pushSelected": ["找 iPhone", "把游戏资源推进 iPhone（只推变了的文件；第一次要几分钟）"],
        "tvInstall": ["找签名账号与 Apple TV", "装到 Apple TV", "把游戏资源推进 Apple TV（只推变了的文件；第一次大游戏要几分钟）"], "tvExport": ["组装 Apple TV 版 S2Arm（未签名）", "把游戏资源打进安装包（.ipa）"],
        "moveGame": ["把游戏库拷到新位置"], "delete": [""], "spaceFree": [""], "clean": [""], "appleLogin": [""], "diagnostics": [""], "downloadMetal": ["下载 Metal 编译组件"], "downloadIosPlatform": ["下载 Xcode 的 iOS 平台组件（约 8 GB）"], "phoneSaveBackup": ["备份这款的存档"], "saveInspect": ["检查备份"], "phoneSaveRestore": ["找 iPhone", "备份这款的存档"], "saveBackup": [""], "saveRestore": [""],
    ]

    func start(executable: URL, arguments: [String], environment: [String: String], onLine: @escaping (Data) -> Void,
               onStderr: @escaping (Data) -> Void, onExit: @escaping (Int32) -> Void) throws -> JobProcessHandle {
        let h = Handle()
        // updater.py / batch.py 是另一种调用法（不带请求文件）：批次记在内存里，更新的直接结束
        if let i = arguments.firstIndex(where: { $0.hasSuffix("batch.py") }) {
            Task { @MainActor in onLine(try! JSONSerialization.data(withJSONObject: self.batchScript(Array(arguments[(i + 1)...])))); onExit(0) }
            return h
        }
        guard let last = arguments.last, let raw = try? Data(contentsOf: URL(fileURLWithPath: last)), let r = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { onExit(1); return h }
        let op = r["operation"] as? String ?? "", id = r["taskId"] ?? "", game = r["gameId"] as? String ?? ""
        FileHandle.standardError.write("[demo] \(op) \(game)\n".data(using: .utf8)!)
        let began = Date()   // 作业时钟：界面按它算速度和还剩多久。下载只演几秒，时钟走快 40 倍，剩余时间才像真的有几分钟
        func send(_ d: [String: Any]) { onLine(try! JSONSerialization.data(withJSONObject: Self.event(id, d.merging(["elapsed": Date().timeIntervalSince(began) * (op.hasPrefix("download") ? 40 : 1)]) { a, _ in a }))) }
        func end(_ code: String = "", _ result: [String: Any] = [:]) {
            send(["type": "result", "state": code.isEmpty ? "succeeded" : "failed", "result": result, "message": code.isEmpty ? "" : Self.errors[code]?["detail"] ?? code, "code": code, "diagnostics": code.isEmpty ? [] : [Self.diagnostic(code)]])
            onExit(code.isEmpty ? 0 : 1)
        }
        func cancelled() { send(["type": "result", "state": "cancelled", "result": [:]]); onExit(130) }
        /// 逐阶段送进度；false＝玩家按了取消。failing：停在大约六成
        @MainActor func run(_ names: [String], failing: Bool, _ emit: ([String: Any]) -> Void) async -> Bool {
            let steps = 20, download = op.hasPrefix("download"), total = op == "downloadMetal" ? 1_000_000_000 : op == "downloadIosPlatform" ? 8_990_000_000 : 6_200_000_000
            for (k, name) in names.enumerated() {
                for i in 0...steps {
                    if h.stop { return false }
                    let overall = (Double(k) + Double(i) / Double(steps)) / Double(names.count)
                    if failing, overall >= 0.6 { return true }
                    var e: [String: Any] = ["type": i == 0 ? "stage" : "progress", "stage": name, "message": name, "stageIndex": k + 1, "stageCount": names.count, "overall": overall]
                    e["done"] = total / steps * i; e["total"] = total; e["unit"] = "B"
                    if download { e["overall"] = nil; e["stageIndex"] = nil; e["stageCount"] = nil; if self.quietDownload { e["done"] = nil; e["total"] = nil; e["unit"] = nil } }   // 真后端的下载没有步数
                    if op.hasPrefix("phoneSave") || op.hasPrefix("save") { e = ["type": "progress", "message": "", "done": i, "total": steps, "unit": "files"] }   // 存档的作业没有阶段
                    if op == "phoneSaveRestore", k == 1, i == 0 {   // 那台现在的备份好了，接着就写
                        if r["kept"] == nil { self.safety = self.scene.saves.keep(r["device"] as? String ?? "D1", before: true) }
                        send(["type": "message", "message": "", "safetyBackup": r["kept"] as? String ?? self.safety?.id ?? "", "safetyAt": Date().timeIntervalSince1970])
                    }
                    if !(download && self.quietDownload && i > 0) { emit(e) }
                    await self.hold(overall, h, emit)
                    try? await Task.sleep(for: .milliseconds(download ? self.tick * 3 : self.tick))   // 下载慢一点，看得到剩余时间
                }
            }
            return !h.stop
        }
        let work: (@escaping @MainActor () async -> Void) -> JobProcessHandle = { body in Task { @MainActor in await body() }; return h }

        // 读数据：一律从目前的 scene 产生
        switch op {
        case "catalog": return work { end(self.scene.fail[op] ?? "", ["keys": ["ready": self.scene.keys], "games": self.scene.games]) }
        case "phoneOverview": return work { end("", ["phones": self.scene.phones.map { p in p.merging(["signing": self.signingBrief(p["device"] as? String ?? "")]) { a, b in a is [String: Any] ? a : b } }]) }
        case "signingInfo":
            return work { try? await Task.sleep(for: .milliseconds(r["online"] as? Bool == true ? self.tick * 5 : 10)); end("", self.signingInfo(r)) }
        case "signingSet": return work {
            let device = r["device"] as? String ?? "", fresh = r["default"] as? Bool == true || device.isEmpty
            self.scene.signing[device] = r
            if fresh, let m = r["mode"] as? String {
                self.scene.signMode = m
                if m == "appleId", let team = r["team"] as? String, !team.isEmpty {
                    self.scene.account["team"] = team
                    if let name = r["teamName"] as? String, !name.isEmpty { self.scene.account["teamName"] = name }
                }
            }
            end("", ["pending": !fresh])
        }
        case "tvSaveBackup": return work { try? await Task.sleep(for: .milliseconds(self.tick * 10)); if self.scene.tvBackup == "done" { self.scene.tvs[0]["backupAt"] = Date().timeIntervalSince1970 }; end("", ["state": self.scene.tvBackup]) }
        case "phoneRemoveApp", "deviceForget":
            return work {
                let device = r["device"] as? String ?? "", whole = op == "deviceForget"
                func forget() { self.scene.phones.removeAll { self.same($0["device"], device) }; self.scene.tvs.removeAll { self.same($0["id"], device) } }
                if whole, r["uninstall"] as? Bool != true { forget(); return end() }
                let games = ["fixture", "fixture-1", "fixture-2"], skip = r["skipBackup"] as? [String] ?? [], count = whole ? 4 : 3
                for (k, id) in games.enumerated() where !skip.contains(id.uppercased()) {
                    for i in 0..<10 {
                        if h.stop { return cancelled() }
                        let part = (Double(k) + Double(i) / 10) / 3
                        send(["type": "progress", "stage": "备份存档到这台电脑", "message": "", "stageIndex": 2, "stageCount": count, "current": id.uppercased(), "done": k, "total": 3, "unit": "games", "overall": part * 0.7])
                        await self.hold(part, h); try? await Task.sleep(for: .milliseconds(self.tick))
                    }
                    if k == 1, let code = self.scene.fail[op] {
                        send(["type": "result", "state": "failed", "result": [:], "message": "没有备份成功", "code": code, "diagnostics": [["code": code, "severity": "error", "facts": ["gameId": id.uppercased(), "locked": true]]]]); return onExit(1)
                    }
                }
                send(["type": "stage", "stage": "删除手机上的 S2Arm", "message": "", "stageIndex": 3, "stageCount": count, "overall": 0.8, "installing": true])
                try? await Task.sleep(for: .milliseconds(self.tick * 12))
                if whole { forget() } else { self.scene.apps.removeAll { self.same($0["bundleId"], r["bundleId"] as? String ?? "") }; if !self.scene.apps.isEmpty { self.scene.apps[0]["using"] = true } }
                end()
            }
        case "androidDevices":
            return work { end("", ["enabled": true, "devices": self.scene.android ? self.scene.androids.map { d in
                ["serial": d.serial, "state": "device", "model": d.model, "games": d.games.map { ["gameId": $0.key, "matchesLibrary": $0.value] as [String: Any] }] as [String: Any] } : []]) }
        case "tvDevices": return work { end("", ["devices": self.scene.tvs]) }
        case "targetDevice":
            let on = scene.phones.map { ["id": $0["device"]!, "udid": $0["device"]!, "name": $0["name"]!, "productType": $0["kind"] as? String == "iPad" ? "iPad16,3" : "iPhone18,1", "model": $0["kind"] as? String == "iPad" ? "iPad Pro" : "iPhone 17 Pro", "os": 27, "wired": $0["kind"] as? String != "iPad"] as [String: Any] }
            return work { end("", ["connected": on, "models": [], "osChoices": []]) }
        case "sgradeScan": return work { try? await Task.sleep(for: .milliseconds(self.tick * 5)); end("", ["games": self.sgradeScan()]) }
        case "sgradeUpgradeStatus": return work { end("", self.sgradeStatus) }
        case "sgradeUpgradeStop": return work { self.sgradeRun?.stop = true; try? await Task.sleep(for: .milliseconds(200)); end("", ["stopped": true]) }
        case "sgradeUpgradeBatch": return work { await self.sgradeUpgrade(r["gameIds"] as? [String] ?? [], h, send, end, cancelled) }
        case "updateHints": return work { end("", ["games": self.scene.hints.map { ["gameId": $0.key, "reasons": $0.value] as [String: Any] }]) }
        case "locations":
            let lib = URL(fileURLWithPath: r["library"] as? String ?? "/Demo/S2Arm").path
            return work { end("", ["last": "L1", "locations": [["id": "L1", "path": lib, "default": true, "connected": true, "freeBytes": 183_000_000_000], ["id": "L2", "path": "/Volumes/Example/S2Arm", "connected": true, "freeBytes": 920_000_000_000]]]) }
        case "storageOverview":
            let games = scene.games.map { ["gameId": $0["id"]!, "name": $0["name"]!, "state": "ok", "sizes": $0["sizes"] ?? ["measured": false]] as [String: Any] }
            return work { end("", ["locations": [["id": "L1", "path": "/Demo/S2Arm", "connected": true, "default": true, "totalBytes": 494_400_000_000, "freeBytes": 183_000_000_000, "usedBytes": 62_400_000_000]],
                                   "shared": [["id": "hosts", "bytes": 1_200_000_000], ["id": "toolCache", "bytes": 4_800_000_000], ["id": "logs", "bytes": 34_000_000]], "games": games]) }
        case "spaceSurvey":
            let games = scene.games.map { ["gameId": $0["id"]!, "name": $0["name"]!, "parts": [["id": "shaders", "title": "着色器与出包缓存", "rebuild": "下次出包会重新翻译着色器（大游戏要多花较长时间）", "bytes": 840_000_000],
                                                                                          ["id": "mac", "title": "Mac 运行版本", "rebuild": "下次在 Mac 上玩之前会重新准备", "bytes": 5_800_000_000]], "kept": [["id": "saves", "bytes": 12_000_000]]] as [String: Any] }
            return work { end("", ["games": games]) }
        case "relink":   // 选择新位置：一款一款找到，找到的就不再缺原件
            return work {
                let ids = r["gameIds"] as? [String] ?? []; var found: [String] = []
                for (i, id) in ids.enumerated() {
                    await self.hold(Double(i) / Double(ids.count), h, send); if h.stop { return cancelled() }
                    try? await Task.sleep(for: .milliseconds(self.tick * 4))
                    found.append(id.uppercased()); self.edit(id, ["missingFiles": [Any]()])
                    send(["type": "message", "message": "", "relink": ["found": found]])
                }
                end("", ["found": found])
            }
        case "installMode": return work { end("", self.installMode()) }
        case "layoutSet":
            return work {
                let pick = r["layout"] as? String
                if game.isEmpty { self.scene.layout = pick } else { self.scene.layoutGames[game.uppercased()] = pick }
                end("", ["freeLimit": ""])
            }
        case "devCert":   // 导入哪种看描述文件的文件名（示例 Files 里的那几个）
            return work {
                switch r["action"] as? String {
                case "import":
                    try? await Task.sleep(for: .milliseconds(self.tick * 8))
                    let p12 = r["p12Path"] as? String ?? "", profile = r["profilePath"] as? String ?? ""
                    if p12.contains("密码错误") {
                        let why = "证书打不开：密码不对，或 .p12 文件坏了。"
                        send(["type": "result", "state": "failed", "result": [:], "message": why, "code": "devcert_password", "diagnostics": [["code": "devcert_password", "severity": "error", "message": why]]]); return onExit(1)
                    }
                    if profile.isEmpty { return end("", ["adopted": true, "message": "已改用这张证书：之后用 Apple ID 签名时，S2Arm 用它签名、用你的 Apple ID 自己申请描述文件，不新建证书，也不会撤销 SideStore / AltStore 正在用的证书。回到装机页再装一次即可。"]) }
                    self.scene.cert = profile.contains("发布") ? "dist" : profile.contains("单一") ? "single" : "dev"
                case "delete": self.scene.cert = nil
                default: break
                }
                end("", self.certStatus())
            }
        case "signModeSet": return work { self.scene.signMode = r["mode"] as? String ?? "appleId"; end("", ["signMode": self.scene.signMode]) }
        case "installCheck":
            let who = scene.account["account"] as? String ?? ""
            return work { end("", ["ready": true, "items": [["id": "appleId", "title": "Apple ID", "detail": who.isEmpty ? "还没用 Apple ID 登录" : who, "ok": !who.isEmpty, "action": "appleLogin"]]]) }
        case "phoneSaves": return work { end("", ["games": [["gameId": game, "name": "", "backups": self.same(game, "fixture") ? self.scene.saves.phoneRows : []]], "keep": 10, "folder": DemoPaths.root.path,
            "devices": self.scene.phones.filter { ($0["games"] as? [[String: Any]] ?? []).contains { self.same($0["gameId"], game) && $0["state"] as? String != "notPushed" } }.map { ["device": $0["device"] ?? "", "name": ""] }]) }
        case "saveList": return work { end("", self.same(game, "fixture") ? self.scene.saves.list : ["current": NSNull(), "backups": [[String: Any]](), "folder": "", "version": 1]) }
        case "saveStatus": return work { end("", ["hasSave": self.same(game, "fixture") && self.scene.saves.now != nil, "fileCount": 3, "totalBytes": 20_480, "savedAt": self.scene.saves.now?.at.timeIntervalSince1970 ?? 0]) }
        case "saveDelete": return work {
            let mac = r["backups"] as? [String] ?? [], phone = r["phoneBackups"] as? [String] ?? []
            self.scene.saves.mac.removeAll { mac.contains($0.id) }; self.scene.saves.phone.removeAll { phone.contains($0.id) }
            end("", ["deleted": mac.count, "phoneDeleted": phone.count, "failed": [String]()]) }
        case "saveKeep": return work { _ = self.scene.saves.keepMac("auto", content: self.scene.saves.content(r)); end("", [:]) }
        case "appleAccount": return work { end("", self.scene.account) }
        case "community", "communitySave": return work { end("", self.community(game, r)) }
        case "loadInput":
            return work {
                let mine = self.scene.inputs[game.uppercased()] ?? [:]
                end("", ["default": self.scene.defaultInput ?? NSNull(), "defaultProblem": false, "players": (1...4).map { n -> [String: Any] in
                    let own = mine[n], shown = own ?? (n == 1 ? self.scene.defaultInput : mine[1] ?? self.scene.defaultInput)
                    return ["player": n, "config": shown ?? NSNull(), "source": own != nil ? "player\(n)" : n > 1 ? "player1" : shown == nil ? "standard" : "default", "problem": false]
                }])
            }
        case "saveInput": return work { self.scene.inputs[game.uppercased(), default: [:]][r["player"] as? Int ?? 1] = r["config"]; end("", ["followsDefault": false]) }
        case "resetInput": return work { self.scene.inputs[game.uppercased()]?[r["player"] as? Int ?? 1] = nil; end() }
        case "setDefaultInput": return work { self.scene.defaultInput = r["config"]; self.scene.inputs[game.uppercased()]?[1] = nil; end() }
        case "keys": return work { try? await Task.sleep(for: .milliseconds(self.tick * 3)); let name = ((r["path"] as? String ?? "") as NSString).lastPathComponent; if let c = self.scene.fail[op] ?? (name.contains("坏掉") ? "keys_invalid" : nil) { end(c) } else { self.scene.keys = true; self.scene.keysOld = name.contains("旧版"); end() } }
        case "setup": return work { try? await Task.sleep(for: .milliseconds(self.tick * 5)); end(self.scene.fail[op] ?? ((r["library"] as? String ?? "").contains("Cloud") ? "library_in_cloud" : "library_folder_not_empty")) }
        case "forgetGame": return work { self.remove(game); end() }
        case "phoneChooseApp": return work { self.editPhone(r) { $0["needsChoice"] = nil; $0["bundleId"] = r["bundleId"]; $0["installedBy"] = r["bundleId"] as? String == "io.s2arm.games.teamfixa" ? "launcher" : "external" }; end() }
        case "import": if r["expectGameId"] == nil, let paths = r["paths"] as? [String] { return work { await self.importFiles(paths, h, send, end, cancelled) } }
        case "launch":   // 没有真的游戏可开：进度跑完停在「执行中」，按停止才结束
            return work {
                guard await run(["检查存档状态", "拉起 App"], failing: self.scene.fail[op] != nil, send) else { return cancelled() }
                if let c = self.scene.fail[op] { return end(c) }
                while !h.stop { try? await Task.sleep(for: .milliseconds(100)) }
                cancelled()
            }
        case "appleLogin":   // 整个登录都是假的：账号密码不送出去，也不记下来
            return work {
                if self.scene.loginWait > 0 { return end("", ["account": NSNull(), "enabled": true, "wait": self.scene.loginWait]) }   // 还在冷却：不等，回剩几秒
                send(["type": "progress", "stageKey": "appleLogin.signIn", "stage": "", "message": ""])
                try? await Task.sleep(for: .milliseconds(self.tick * 10)); await self.hold(0.5, h)
                if h.stop { return cancelled() }
                let code = self.scene.fail[op]
                if let code, code != "two_factor_wrong" { return end(code) }
                if self.scene.loginCode || code != nil {
                    let file = DemoPaths.run.appendingPathComponent("login/\(id).code")
                    var sms = false
                    while true {
                        send(["type": "progress", "stageKey": "appleLogin.needCode", "stage": "", "message": "", "canSms": true, "sms": sms])
                        while !h.stop, !FileManager.default.fileExists(atPath: file.path) { try? await Task.sleep(for: .milliseconds(80)) }
                        if h.stop { return cancelled() }
                        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""; try? FileManager.default.removeItem(at: file)
                        if text == "sms" { sms = true; continue }
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(self.tick * 8))
                    if h.stop { return cancelled() }
                    if let code { return end(code) }
                }
                end("", self.apply(op, game, r))
            }
        case "export": return work { await self.exportGames(r, id, h, send, end, cancelled, run) }
        default: break
        }

        // 要花时间的动作：跑进度 → 失败或改 scene
        if let names = Self.stages[op] {
            return work {
                let code = self.scene.fail[op + "@" + (r["device"] as? String ?? "")] ?? self.scene.fail[op] ?? (op == "saveInspect" && "\(r)".contains("另一款") ? "save_wrong_game" : nil)
                if op == "pushSelected" {   // 一款一款传，每款各自报结果，同真后端
                    let ids = r["gameIds"] as? [String] ?? []
                    for (k, one) in ids.enumerated() {
                        send(["type": "log", "message": "", "current": one])
                        let bad = self.scene.fail["pushSelected@" + one.lowercased()] ?? code
                        let slice: ([String: Any]) -> Void = { e in
                            var e = e; if let o = e["overall"] as? Double { e["overall"] = (Double(k) + o) / Double(ids.count) }; send(e)
                        }
                        guard await run(names, failing: bad != nil, slice) else { return cancelled() }
                        var row: [String: Any] = ["gameId": one, "ok": bad == nil]
                        if let bad { row["code"] = bad; row["message"] = Self.errors[bad]?["detail"] ?? bad; row["suggestion"] = Self.errors[bad]?["next"] ?? "" } else { self.pushed(one, r) }
                        send(["type": "log", "message": "", "pushed": row])
                    }
                    if let code { return end(code) }
                    return end("", self.apply(op, game, r.merging(["gameIds": ids.filter { self.scene.fail["pushSelected@" + $0.lowercased()] == nil }]) { $1 }))
                }
                if op == "phoneSaveRestore" { self.safety = nil; if code == "phone_app_running" { try? await Task.sleep(for: .milliseconds(self.tick * 5)); return end(code!) } }
                guard await run(names, failing: code != nil, send) else { return cancelled() }
                if let code { return end(code) }
                end("", self.apply(op, game, r))
            }
        }
        let fixed: [String: Any] = switch op {
        case "preflight": ["checks": checks]
        case "patchMatch": ["build": "ABCD", "exact": ["fps": 1, "res": 1], "others": [String](), "ownWiden": false]
        case "savePrevious": ["hasPrevious": true, "saveIds": ["0000000000000001"], "trouble": ""]
        case "saveRestorePrevious": ["restored": 1]
        case "import": ["imports": [["id": "fixture"]]]   // 指定了是哪一款的导入（补原始文件）
        default: [:]
        }
        return work { end(op == "signingProject" ? "tool_missing" : "", fixed) }
    }

    // MARK: S 级优化升级：队列规则照 pack/jobs/sgrade.py，只在内存里

    private var sgradeQueue: [(id: String, state: String, progress: Double)] = []
    /// 正在跑队列的那个作业；没在跑＝nil
    private var sgradeRun: Handle?
    /// 没有任何包的款找不到原始程序；没有 S 级的能升；其余的已经升过
    private func sgradeScan() -> [[String: Any]] {
        scene.games.map { g in
            let packed = ["ready", "iphoneReady", "androidReady"].contains { g[$0] as? Bool == true }
            return ["id": g["id"]!, "name": g["name"]!, "program": packed ? "kept" : "none", "total": 3, "patches": ["widescreen": 1, "fps": 1, "gfx": 1],
                    "iphone": g["iphoneReady"] as? Bool ?? false, "bfPending": ["mac": g["sgrade"] as? Bool != true]]
        }
    }
    private var sgradeStatus: [String: Any] {
        let ended = sgradeQueue.filter { !["queued", "running"].contains($0.state) }.count
        return ["running": sgradeRun != nil, "index": sgradeQueue.firstIndex { $0.state == "running" }.map { $0 + 1 } ?? ended, "count": sgradeQueue.count,
                "games": sgradeQueue.map { ["gameId": $0.id, "state": $0.state, "progress": $0.progress] as [String: Any] }]
    }
    @MainActor private func sgradeUpgrade(_ ids: [String], _ h: Handle, _ send: ([String: Any]) -> Void, _ end: (String, [String: Any]) -> Void, _ cancelled: () -> Void) async {
        let added = ids.map { (id: $0, state: "queued", progress: 0.0) }
        if sgradeRun != nil { sgradeQueue += added; return end("", ["joined": "demo"]) }   // 已经在跑：排到队尾，作业立刻返回
        sgradeQueue = added; sgradeRun = h
        while let i = sgradeQueue.firstIndex(where: { $0.state == "queued" }) {
            let id = sgradeQueue[i].id
            func batch(_ more: [String: Any]) { send(["type": "batch", "message": "", "gameId": id, "index": i + 1, "count": sgradeQueue.count].merging(more) { $1 }) }
            sgradeQueue[i].state = "running"; batch(["phase": "start"])
            for step in 0...100 {
                let part = Double(step) / 100
                sgradeQueue[i].progress = part
                send(["type": "progress", "message": "", "gameId": id, "index": i + 1, "count": sgradeQueue.count, "sgradeProgress": part])
                await hold(part, h); try? await Task.sleep(for: .milliseconds(tick))
                if h.stop {   // 停止：在升的那款没做完，排着的不做
                    sgradeQueue[i].state = "incomplete"; sgradeQueue.removeAll { $0.state == "queued" }; sgradeRun = nil; edit(id, ["sgradeIncomplete": true])
                    return cancelled()
                }
            }
            sgradeQueue[i].state = "done"; edit(id, ["sgrade": true, "sgradeIncomplete": false]); batch(["phase": "end", "status": "updated"])
        }
        sgradeRun = nil; end("", sgradeStatus)
    }

    // MARK: 批次：规则照 pack/jobs/batch.py，只在内存里
    private var batch: [[String: Any]] = []
    private func batchState(_ i: Int, _ p: String) -> String { ((batch[i]["results"] as? [String: [String: Any]])?[p]?["state"] as? String) ?? "pending" }
    private func markBatch(_ i: Int, _ p: String, _ outcome: [String: Any]) {
        var r = batch[i]["results"] as? [String: [String: Any]] ?? [:]; r[p] = outcome; batch[i]["results"] = r
    }
    private var nextInBatch: (Int, String)? {
        for i in batch.indices { for p in batch[i]["platforms"] as? [String] ?? [] where batchState(i, p) == "pending" { return (i, p) } }
        return nil
    }
    private func batchScript(_ args: [String]) -> [String: Any] {
        let game = args.firstIndex(of: "--game").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        func each(_ from: Set<String>, _ to: String) {
            for i in batch.indices where game == nil || same(batch[i]["gameId"], game!) {
                for p in batch[i]["platforms"] as? [String] ?? [] where from.contains(batchState(i, p)) { markBatch(i, p, ["state": to]) }
            }
        }
        switch args.first {
        case "append":
            guard let raw = args.last?.data(using: .utf8), let list = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return ["error": "批次清单组不出来"] }
            if nextInBatch == nil, !batch.contains(where: { b in (b["results"] as? [String: [String: Any]] ?? [:]).values.contains { $0["state"] as? String == "running" } }) { batch = [] }
            for var item in list["items"] as? [[String: Any]] ?? [] {
                if let i = batch.firstIndex(where: { same($0["gameId"], item["gameId"] as? String ?? "") }) {
                    let old = batch[i]["platforms"] as? [String] ?? [], new = item["platforms"] as? [String] ?? []
                    batch[i].merge(item) { $1 }; batch[i]["platforms"] = old + new.filter { !old.contains($0) }
                    for p in new where !["running", "pending"].contains(batchState(i, p)) || !old.contains(p) { markBatch(i, p, ["state": "pending"]) }
                } else {
                    item["results"] = Dictionary(uniqueKeysWithValues: (item["platforms"] as? [String] ?? []).map { ($0, ["state": "pending"]) }); batch.append(item)
                }
            }
        case "cancel": each(["pending", "running"], "cancelled")
        case "resume": each(["cancelled"], "pending")
        case "retry": each(["failed", "cancelled"], "pending")
        case "clear": batch = []
        default: break
        }
        return batchReply()
    }
    private func batchReply() -> [String: Any] {
        guard !batch.isEmpty else { return ["batch": NSNull()] }
        return ["batch": ["items": batch], "next": nextInBatch.map { ["gameId": batch[$0.0]["gameId"] ?? "", "platform": $0.1] as [String: Any] } ?? NSNull(), "summary": ["total": batch.count]]
    }

    private func same(_ a: Any?, _ b: String) -> Bool { (a as? String)?.uppercased() == b.uppercased() }
    private func edit(_ id: String, _ change: [String: Any]) { for i in scene.games.indices where same(scene.games[i]["id"], id) { scene.games[i].merge(change) { $1 } } }
    private func remove(_ id: String) { scene.games.removeAll { same($0["id"], id) }; scene.hints = scene.hints.filter { !same($0.key, id) } }
    /// 这个请求指的那台；没写就是第一台
    private func phoneIndex(_ r: [String: Any]) -> Int? { scene.phones.firstIndex { same($0["device"], r["device"] as? String ?? "") } ?? scene.phones.indices.first }
    private func editPhone(_ r: [String: Any], _ change: (inout [String: Any]) -> Void) { if let i = phoneIndex(r) { change(&scene.phones[i]) } }
    /// 那台设备上这款变成最新
    private func pushed(_ id: String, _ r: [String: Any]) {
        editPhone(r) { p in
            var games = p["games"] as? [[String: Any]] ?? []
            games.removeAll { same($0["gameId"], id) }; games.append(["gameId": id, "state": "latest", "reasons": [], "dataOnComputer": true]); p["games"] = games
        }
    }

    /// 做完之后数据怎么变，和这个动作回什么
    private func apply(_ op: String, _ game: String, _ r: [String: Any]) -> [String: Any] {
        let device: [String: Any] = ["deviceKind": phoneIndex(r).flatMap { scene.phones[$0]["kind"] } ?? "iPhone", "deviceName": phoneIndex(r).flatMap { scene.phones[$0]["name"] } ?? "示例 iPhone", "trustName": "Apple Development: demo", "packBytes": 6_200_000_000, "packFiles": 128, "signing": "appleId"]
        switch op {
        case "delete": edit(game, ["ready": false, "needsPreparation": true, "iphoneReady": false, "iphoneExportable": false, "androidReady": false, "appleTvReady": false])   // 真后端也只删做好的包，原始文件和存档都留着
        case "build": edit(game, ["ready": true, "needsPreparation": false])
        case "ipa": edit(game, ["ready": true, "needsPreparation": false, "iphoneReady": true, "iphoneExportable": true])
        case "updateGame": scene.hints = scene.hints.filter { !same($0.key, game) }; return ["reasons": []]
        case "install":
            // 没选设备：只导出到文件夹，没有装到手机
            if r["mode"] as? String == "export" { return ["exported": true, "outputPath": DemoPaths.fakePackage(), "games": [game], "exportBytes": 6_296_000_000, "fresh": [game], "reused": 0, "notes": [String]()] }
            pushed(game, r); edit(game, ["iphoneInstall": ["at": Date().timeIntervalSince1970]]); return device
        case "installUpdate": editPhone(r) { $0["shellCurrent"] = true }; return device
        case "installRestore":   // 装回之后，两个版本对调
            editPhone(r) { p in let now = p["version"]; p["version"] = p["previousVersion"]; p["previousVersion"] = now }; return device
        case "installRemove":
            editPhone(r) { p in p["games"] = (p["games"] as? [[String: Any]] ?? []).map { same($0["gameId"], game) ? $0.merging(["state": "notPushed", "reasons": []]) { $1 } : $0 } }
            _ = scene.saves.keep("D1"); edit(game, ["iphoneInstall": NSNull(), "iphoneRestorable": false])
            return ["removed": true, "saveBackup": "/Demo/S2Arm/save-backups"]
        case "saveInspect":   // 文件名含「JKSV」＝其他工具的存档（只换目前玩家）；含「另一款」＝见 start 里的失败
            let other = (r["source"] as? String ?? r["path"] as? String ?? "").contains("JKSV")
            return ["manifest": ["files": [["path": "save", "sha256": scene.saves.content(r)]], "game": ["name": "示例冒险", "version": (r["path"] as? String ?? "").contains("2026") ? 2 : 1], "createdAt": other ? NSNull() : "2026-12-24T21:05:00+08:00" as Any] as [String: Any], "archiveSha256": "0", "targetFingerprint": "0", "previewLibraryId": "0", "fileCount": 3, "totalBytes": 20_480, "allPlayers": !other]
        case "phoneSaveBackup": let kept = scene.saves.keep(r["device"] as? String ?? "D1"); return ["gameId": game, "backup": kept?.id ?? "", "added": kept?.added ?? false]
        case "phoneSaveRestore":
            let kept = r["kept"] as? String ?? safety?.id ?? ""
            scene.saves.device[r["device"] as? String ?? "D1"] = scene.saves.content(r); return ["gameId": game, "indexed": true, "safetyBackup": kept]
        case "saveBackup":
            if let path = r["path"] as? String { try? Data((scene.saves.now?.content ?? "").padding(toLength: 20_480, withPad: " ", startingAt: 0).utf8).write(to: URL(fileURLWithPath: path)); return ["outputPath": path, "fileCount": 3] }
            let kept = scene.saves.keepMac("manual"); return ["outputPath": "/Demo/save-backups/\(kept?.id ?? "").s2asave", "backup": kept?.id ?? "", "added": kept?.added ?? false]
        case "saveRestore":
            let content = scene.saves.content(r), kept = scene.saves.keepMac("restore")
            scene.saves.now = .init(id: "now", kind: "", at: Date(), bytes: 20_480, content: content); return ["hadOriginal": true, "previousBackup": "", "backup": kept?.id ?? ""]
        case "pushSelected": (r["gameIds"] as? [String] ?? []).forEach { pushed($0, r) }; return device
        case "tvInstall":
            if let i = scene.tvs.firstIndex(where: { same($0["id"], r["device"] as? String ?? "") }) ?? scene.tvs.indices.first {
                scene.tvs[i]["installed"] = true; scene.tvs[i]["current"] = true; scene.tvs[i]["version"] = "0.8.6"
                var on = (scene.tvs[i]["games"] as? [[String: Any]] ?? []).filter { !same($0["gameId"], game) }; on.append(["gameId": game, "matchesLibrary": true]); scene.tvs[i]["games"] = on
            }
            return ["deviceName": "客厅的 Apple TV", "packBytes": 6_200_000_000, "free": true]
        case "tvExport": return ["ipa": DemoPaths.fakePackage() + "/S2Arm-tvOS.ipa"]
        case "moveGame": edit(game, ["location": r["location"] ?? "L2"])
        case "spaceFree": return ["freedBytes": 840_000_000]
        case "downloadMetal", "downloadIosPlatform":
            let done = op == "downloadMetal" ? "metal" : "ios_platform"
            checks = checks.map { $0["id"] as? String == done ? $0.merging(["ok": true]) { $1 } : $0 }
        case "appleLogin": scene.account = ["account": "demo@example.com", "team": "TEAMFIXA", "teamName": "示例团队", "enabled": true]; checks = checks.map { $0["id"] as? String == "apple_team" ? $0.merging(["ok": true]) { $1 } : $0 }; return scene.account
        default: break
        }
        return [:]
    }

    private func signingBrief(_ device: String) -> [String: Any] {
        let s = scene.signing[device] ?? [:], mode = s["mode"] as? String ?? (device.isEmpty ? scene.signMode : device == "D2" && scene.cert != nil ? "devCert" : "appleId")
        return ["mode": mode, "account": s["account"] ?? scene.account["account"] ?? "", "team": s["team"] ?? "TEAMFIXA", "teamName": mode == "devCert" ? "示例开发者" : s["teamName"] ?? "示例团队", "certExpires": mode == "devCert" ? "2027-08-14" : "", "pending": !s.isEmpty]
    }
    private func signingInfo(_ r: [String: Any]) -> [String: Any] {
        let device = r["device"] as? String ?? "", s = scene.signing[device] ?? [:]
        if r["tv"] as? Bool == true {
            return ["mode": "appleId", "team": s["team"] ?? "TEAMPAID", "teamName": s["teamName"] ?? "Example Studio", "teams": scene.teams, "needsPaid": scene.needsPaid, "installed": true]
        }
        let brief = signingBrief(device), on = scene.phones.first { same($0["device"], device) }?["installed"] as? Bool != false
        let account = r["account"] as? String ?? brief["account"] as? String ?? ""
        let identity = scene.signProblem == "apple_session_expired" ? "" : (brief["mode"] as? String == "devCert" && scene.cert != nil ? "示例开发者" : account.isEmpty ? "" : (brief["teamName"] as? String ?? ""))
        return brief.merging(["account": account, "identity": identity, "teams": r["online"] as? Bool == true && scene.signProblem.isEmpty ? scene.teams : [], "problem": r["online"] as? Bool == true ? scene.signProblem : "",
                              "apps": on ? scene.apps : [], "cert": scene.cert == nil ? "" : "a", "certs": scene.cert == nil ? [] : [certStatus()["cert"]!]]) { $1 }
    }

    private func certStatus() -> [String: Any] {
        guard let kind = scene.cert else { return ["imported": false, "active": false] }
        let dist = kind == "dist"
        let cert: [String: Any] = ["entry": "a", "certSha1": "00", "teamName": "示例开发者", "teamId": "TEAMCERT", "certName": "示例证书", "certExpires": "2027-08-14", "profileName": "示例描述文件", "profileExpires": "2027-08-14",
                                   "bundleId": kind == "single" ? "org.example.s2arm" : "org.example.*", "wildcard": kind != "single", "deviceCount": 3, "deviceListed": true, "distribution": dist,
                                   "warnings": dist ? [["text": "这是分发（发布）证书的描述文件，缺下面的权限：可以照常用它装「独立 App」（一个 App 一款游戏），通用 S2Arm 里的游戏用它签了打不开。"]] : []]
        return ["imported": true, "active": scene.signMode == "devCert", "cert": cert].merging(cert) { a, _ in a }
    }
    /// 推荐哪种、警告哪句跟着签名方式走，规则同真后端（pack/jobs/install.py 的 layout_recommend、standalone_hint）
    private func installMode() -> [String: Any] {
        let dist = scene.signMode == "devCert" && scene.cert == "dist", signedIn = !(scene.account["account"] as? String ?? "").isEmpty
        let why = scene.signMode == "external" ? "external" : scene.signMode == "devCert" ? (dist ? "distribution" : "devCertDebug") : signedIn ? "appleId" : "unknown"
        var hints = ["appleId": "appleId", "none": "external"]; if let c = scene.cert { hints["devCert"] = c == "single" ? "explicit" : "wildcard" }
        return ["mode": "device", "exportAvailable": true, "signMode": scene.signMode == "devCert" ? "devcert" : "appleId", "signChoice": scene.signMode, "distribution": dist,
                "layout": scene.layout ?? (dist ? "standalone" : "shell"), "layoutChoice": ["default": scene.layout as Any? ?? NSNull(), "games": scene.layoutGames] as [String: Any],
                "recommend": why == "unknown" ? NSNull() : (dist ? "standalone" : "shell") as Any, "recommendWhy": why,
                "standaloneHint": hints[scene.signMode == "external" ? "none" : scene.signMode] as Any? ?? NSNull(), "standaloneHints": hints]
    }
    /// 启动设置：先把这次改的存起来，再回整份
    private func community(_ game: String, _ r: [String: Any]) -> [String: Any] {
        scene.settings[game, default: [:]].merge(r["settings"] as? [String: Any] ?? [:]) { $1 }
        scene.graphics.merge(r["graphics"] as? [String: Bool] ?? [:]) { $1 }
        scene.cheats.merge(r["cheats"] as? [String: Bool] ?? [:]) { $1 }
        scene.mods.merge(r["modsEnable"] as? [String: Bool] ?? [:]) { $1 }
        for name in r["modsRemove"] as? [String] ?? [] { scene.mods[name] = nil }
        var mac: [String: Any] = [:]
        // 默认值照共用设置表；虚拟环绕只有选了对应的输出设备才能开
        let base: [String: Any] = ["quality": "Bilinear", "resolutionScale": "1", "docked": "handheld", "rumbleLevel": "2", "rumble": true, "motion": true, "snapshot": true, "pauseUnfocused": true, "ldnAddress": ""]
        let device = scene.settings[game]?["audioDevice"] as? String
        for item in (try? GameSettingsSpec.macItems()) ?? [] {
            let value: Any = scene.settings[game]?[item.id] ?? base[item.id] ?? (item.type == "choice" ? (item.options.first?.value ?? "") as Any : false as Any)
            mac[item.id] = ["available": !item.id.hasPrefix("vs") || LaunchLayout.surround(device: device) == item.id, "value": value]
        }
        let names = ["无限体力", "无限金钱", "道具不减少", "经验值加倍", "跳跃高度加倍", "移动速度加倍", "全部地图解锁", "时间暂停"]
        return ["mac": mac, "graphics": [["id": "ws", "label": "全屏幕", "enabled": scene.graphics["ws"] ?? false], ["id": "fps", "label": "帧率", "enabled": scene.graphics["fps"] ?? false]],
                "cheats": ["items": names.enumerated().map { i, n in
                    ["key": "a.txt/\(i)", "name": n, "enabled": scene.cheats["a.txt/\(i)"] ?? false, "ok": i != 7, "reason": i == 7 ? "这条金手指是给别的游戏版本的" : "", "from": i < 6 ? "library" : "player", "repo": "example/cheats", "author": "Player A", "license": "MIT"] as [String: Any] }],
                "mods": scene.mods.sorted { $0.key < $1.key }.map { ["name": $0.key, "enabled": $0.value, "files": 12, "bytes": 48_000_000] as [String: Any] }]
    }

    @MainActor private func importFiles(_ paths: [String], _ h: Handle, _ send: @escaping ([String: Any]) -> Void, _ end: (String, [String: Any]) -> Void, _ cancelled: () -> Void) async {
        let ready = scene.keys
        var added: [[String: Any]] = []
        var rows: [[String: Any]] = paths.enumerated().map { i, p in
            let n = (p as NSString).lastPathComponent
            return ["id": "s\(i)-" + n, "path": p, "name": n, "fileName": n, "bytes": (try? URL(fileURLWithPath: p).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 3_100_000_000, "needsKeys": n.hasSuffix(".nsp") || n.hasSuffix(".xci"), "status": "unprocessed", "code": NSNull(), "reason": "", "diagnostic": ""]
        }
        for (k, i) in rows.indices.filter({ ready || rows[$0]["needsKeys"] as? Bool == false }).enumerated() {
            send(["type": "log", "message": "", "importSources": rows, "importAll": k == 0, "importCurrent": rows[i]["id"]!])
            await hold(Double(k + 1) / Double(max(rows.count, 1)), h)
            for _ in 0..<15 where !h.stop { try? await Task.sleep(for: .milliseconds(tick)) }
            if h.stop { break }
            let name = ((rows[i]["fileName"] as! String) as NSString).deletingPathExtension, code = DemoFiles.problem(name, needsKeys: rows[i]["needsKeys"] as? Bool == true, keysOld: scene.keysOld)
            rows[i]["status"] = code != nil ? "failed" : "imported"
            if let code { rows[i]["code"] = code; rows[i]["reason"] = Self.errors[code]?["detail"] ?? ""; rows[i]["diagnostic"] = "示例诊断 " + code; continue }
            if let old = scene.games.first(where: { $0["name"] as? String == name }) { added.append(["id": old["id"]!]); continue }   // 已经在游戏库
            let id = "import-\(scene.games.count)-\(i)"
            scene.games.append(DemoLibrary.make(id, name, ["ready": false, "needsPreparation": true, "iphoneReady": false, "androidReady": false, "sgrade": false, "playtime": [:] as [String: Any]]))
            added.append(["id": id])
        }
        if h.stop { return cancelled() }
        let missing = !ready && rows.contains { $0["needsKeys"] as? Bool == true }
        end(missing ? "keys_missing" : "", ["sources": rows, "imports": added])
    }

    /// 导出：一款一个平台一步，事件形状同 pack/jobs/export_plan.py（step → child → stepEnded）
    @MainActor private func exportGames(_ r: [String: Any], _ task: Any, _ h: Handle, _ send: @escaping ([String: Any]) -> Void, _ end: (String, [String: Any]) -> Void, _ cancelled: () -> Void,
                                        _ run: ([String], Bool, ([String: Any]) -> Void) async -> Bool) async {
        let plan = r["plan"] as? [String: Any] ?? [:]
        /// 一个平台 → 出好、没成（nil＝取消）
        func step(_ k: Int, _ count: Int, _ id: String, _ platform: String, serial: String?, keep: Bool) async -> [String: Any]? {
            let child = "\(task)-\(k + 1)", place: [String: Any] = ["gameId": id, "platform": platform, "task": child, "index": k + 1, "count": count]
            send(["type": "step", "message": "", "step": place])
            let code = scene.fail["export@" + id.lowercased()] ?? scene.fail["export"]
            let inner: ([String: Any]) -> Void = { send(["type": "child", "event": Self.event(child, $0)]) }
            guard await run(keep ? ["把游戏资源推进 iPhone（只推变了的文件；第一次要几分钟）"] : ["提取并核对着色器", "转换并编译 Metal 着色器"], code != nil, inner) else { return nil }
            var outcome: [String: Any] = ["state": "completed", "message": "", "outputPath": DemoPaths.fakePackage(), "ipaBytes": 96_000_000, "packBytes": 6_200_000_000]
            if let code {
                let why = Self.errors[code]?["detail"] ?? code
                inner(["type": "result", "state": "failed", "result": [:], "message": why, "code": code, "diagnostics": [Self.diagnostic(code)]])
                outcome = ["state": "failed", "message": why, "code": code]
            } else {
                let made: [String: [String: Any]] = ["android": ["androidReady": true, "android": ["update": [String](), "sgrade": true] as [String: Any]], "iphone": ["iphoneReady": true, "iphoneExportable": true], "appletv": ["appleTvReady": true]]
                edit(id, made[platform] ?? ["ready": true, "needsPreparation": false])
                if platform == "iphone" { scene.hints = scene.hints.filter { !same($0.key, id) } }
                if platform == "android", let serial, let i = scene.androids.firstIndex(where: { $0.serial == serial }) { scene.androids[i].games[id] = true }   // 传过去了
            }
            send(["type": "stepEnded", "step": place, "outcome": outcome])
            return outcome
        }
        if plan["source"] as? String == "batch" {
            var k = 0
            while let (i, p) = nextInBatch {
                markBatch(i, p, ["state": "running"])
                guard let done = await step(k, batch.count, batch[i]["gameId"] as? String ?? "", p, serial: batch[i]["androidSerial"] as? String, keep: batch[i]["androidPackage"] as? String == "keep") else {
                    if batch.indices.contains(i) { markBatch(i, p, ["state": "cancelled"]) }
                    return cancelled()
                }
                markBatch(i, p, ["state": done["state"] ?? "completed"]); k += 1
            }
            return end("", [:])
        }
        let steps = (plan["items"] as? [[String: Any]] ?? []).flatMap { i in (i["platforms"] as? [String] ?? []).map { (i["gameId"] as? String ?? "", $0) } }
        for (k, (id, platform)) in steps.enumerated() {
            guard await step(k, steps.count, id, platform, serial: plan["androidSerial"] as? String, keep: false) != nil else { return cancelled() }
        }
        end("", [:])
    }
}


/// 更新：更新说明是示例文字，下载是模拟的，「重新启动」只在窗口里换成更新后的样子
@MainActor final class DemoUpdateDriver: LauncherUpdateDriver {
    static let version = "0.9.0"
    private static func note(_ hans: String, _ en: String) -> [String: String] { ["zh-Hans": hans, "en": en] }
    static let notes: [String: Any] = ["highlights": [[String: String]](), "sections": [
        ["title": "新功能", "items": [note("示例：批量出包可以接着加游戏，正在做的那批不用停", "Example: add more games to a batch while it is running"),
                                   note("示例：存档页可以在 Mac 和设备之间互相恢复", "Example: restore saves between this Mac and your devices")]],
        ["title": "修正", "items": (1...8).map { note("示例修正第 \($0) 项：这一条故意写得长一点，用来看更新说明换行和滚动时的样子", "Example fix \($0): deliberately long, to check how the release notes wrap and scroll") }]] as [[String: Any]]]
    static var offer: [String: Any] { ["available": true, "version": version, "notes": notes] }
    private let sim: SimulatedUpdateDriver, model: S2ArmLauncherModel
    private var installed = false
    init(_ model: S2ArmLauncherModel) { self.model = model; sim = SimulatedUpdateDriver(model: model, defaults: .standard) }
    var downloadBytes: (received: UInt64, expected: UInt64) { sim.downloadBytes }
    var readyToInstall: Bool { sim.readyToInstall }
    func check(current: String, fresh: Bool) async -> [String: Any]? { try? await Task.sleep(for: .seconds(1)); return installed ? ["available": false, "version": Self.version] : Self.offer }
    func startDownload() { sim.startDownload() }
    func installNow() {
        installed = true; sim.reset()
        model.updatePopup = ["kind": "afterUpdate", "version": Self.version, "notes": Self.notes]
    }
}

/// 示例冒险的存档：这台 Mac、两台设备，和各自的备份
struct DemoSaves {
    struct One { var id: String, kind: String, at: Date, bytes: Int, device = "", version = 1, content: String }
    private static func ago(_ minutes: Double) -> Date { Date().addingTimeInterval(-minutes * 60) }
    var now: One? = One(id: "now", kind: "", at: ago(30), bytes: 20_480, content: "m0")
    var mac = [One(id: "m0", kind: "manual", at: ago(30), bytes: 20_480, content: "m0"), One(id: "m1", kind: "manual", at: ago(60 * 76), bytes: 18_432, content: "m1"), One(id: "m2", kind: "manual", at: ago(60 * 158), bytes: 18_432, content: "m2")]
    var phone = (0..<10).map { One(id: "p\($0)", kind: "manual", at: ago(140 + Double($0) * 1_130), bytes: 19_456 - $0 * 300, device: "D1", content: "p\($0)") }
        + (0..<2).map { One(id: "q\($0)", kind: "manual", at: ago(4_700 + Double($0) * 3_300), bytes: 18_432, device: "D2", content: "q\($0)") }
    /// 设备上目前的存档；没有＝还没有这款的存档
    var device: [String: String] = ["D1": "d1", "D2": "d2"]
    /// 目前的存档不列在这里的内容：按路径或编号找
    func content(_ r: [String: Any]) -> String {
        if r["current"] as? Bool == true { return now?.content ?? "" }
        let id = r["backup"] as? String ?? r["phoneBackup"] as? String ?? r["macBackup"] as? String ?? (((r["path"] as? String ?? r["source"] as? String ?? "") as NSString).lastPathComponent as NSString).deletingPathExtension
        if let one = (mac + phone).first(where: { $0.id == id }) { return one.content }
        if let path = r["path"] as? String, let text = try? String(contentsOfFile: path, encoding: .utf8), !text.isEmpty, text.hasPrefix("m") || text.hasPrefix("other") { return text.trimmingCharacters(in: .whitespaces) }
        return "file"
    }
    private static var made = 0
    /// 内容一样的只把时间换成现在
    private static func put(_ one: One, _ list: inout [One]) -> (id: String, added: Bool) {
        if let i = list.firstIndex(where: { $0.device == one.device && $0.content == one.content }) { var old = list.remove(at: i); old.at = Date(); if one.kind == "restore" { old.kind = "restore" }; list.insert(old, at: 0); return (old.id, false) }
        list.insert(one, at: 0); return (one.id, true)
    }
    mutating func keepMac(_ kind: String, content: String? = nil) -> (id: String, added: Bool)? {
        guard let c = content ?? now?.content else { return nil }
        Self.made += 1; return Self.put(One(id: "n\(Self.made)", kind: kind, at: Date(), bytes: 20_992, content: c), &mac)
    }
    mutating func keep(_ id: String, before: Bool = false) -> (id: String, added: Bool)? {
        guard let c = device[id] else { return nil }
        Self.made += 1; let r = Self.put(One(id: "n\(Self.made)", kind: before ? "restore" : "manual", at: Date(), bytes: 20_992, device: id, content: c), &phone)
        let mine = phone.filter { $0.device == id }; for old in mine.dropFirst(10) { phone.removeAll { $0.id == old.id } }
        return r
    }
    private func twin(_ one: One, _ list: [One]) -> Any { list.first { $0.device == one.device && $0.content == one.content && $0.at > one.at }.map { $0.at.timeIntervalSince1970 } ?? NSNull() as Any }
    var list: [String: Any] {
        ["current": now.map { ["bytes": $0.bytes, "at": $0.at.timeIntervalSince1970] as Any } ?? NSNull(), "folder": "/Demo/save-backups", "version": 1, "backups": mac.map { b in
            ["id": b.id, "path": "/Demo/save-backups/\(b.id).s2asave", "kind": b.kind, "at": b.at.timeIntervalSince1970, "bytes": b.bytes, "version": b.version, "readable": true, "same": b.content == now?.content, "twinAt": twin(b, mac)] as [String: Any] }]
    }
    var phoneRows: [[String: Any]] {
        phone.map { ["id": $0.id, "device": $0.device, "deviceName": "", "at": $0.at.timeIntervalSince1970, "files": 3, "bytes": $0.bytes, "legacy": false, "tv": false, "version": $0.version, "before": $0.kind == "restore", "indexed": true, "twinAt": twin($0, phone)] }
    }
}
