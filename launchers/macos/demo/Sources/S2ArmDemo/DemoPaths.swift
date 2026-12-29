// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import Foundation

/// 用到的所有路径都在自己的文件夹里（run.sh 把位置写进 Info.plist），不碰正式版的游戏库和数据
enum DemoPaths {
    static let root = URL(fileURLWithPath: Bundle.main.object(forInfoDictionaryKey: "S2ADemoRoot") as! String)
    static let run = root.appendingPathComponent("run"), resources = root.appendingPathComponent("resources"), files = root.appendingPathComponent("示例文件")

    /// 每个场景都从干净的文件夹开始；resources 里的假入口不删，避免切场景时旧场景在途任务（如 loadLocations）撞上删目录而弹出「请选择包含 pack/jobs 的源码目录」
    static func reset() throws {
        let fm = FileManager.default
        precondition(root.lastPathComponent == "data.noindex")
        let entry = resources.appendingPathComponent("Engine/pack/jobs/main.py")
        if !fm.fileExists(atPath: entry.path) {
            try fm.createDirectory(at: entry.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: entry)
        }
        try fm.createDirectory(at: run, withIntermediateDirectories: true)
        for item in (try? fm.contentsOfDirectory(at: run, includingPropertiesForKeys: nil)) ?? [] where item.lastPathComponent != "requests" {
            try? fm.removeItem(at: item)
        }
        try fm.createDirectory(at: run.appendingPathComponent("library"), withIntermediateDirectories: true)
        try DemoFiles.make()
    }
    /// 假的 IPA：只有文件名和一行说明
    static func fakePackage() -> String {
        let d = root.appendingPathComponent("S2Arm 游戏包"); try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        for n in ["S2Arm.ipa", "示例冒险.s2arm", "S2Arm-tvOS.ipa"] { try? Data("S2Arm Demo 的假文件，不能安装\n".utf8).write(to: d.appendingPathComponent(n)) }
        return d.path
    }
}

/// 示例文件：文件名写明是哪一种，内容都是空的
enum DemoFiles {
    static let plain = ["示例森林", "示例城堡"]                       // 已解开的文件夹，不用密钥
    static let locked = ["示例星空.nsp", "示例球赛.xci"]
    static let broken = ["示例火车.nsp", "示例沙漠.xci"]      // 前一个不完整，后一个读不出来
    static let partial = "示例港湾.nsp", owned = "示例赛车.xci"
    static let many = (1...18).map { String(format: "示例短篇 %02d.", $0) + ($0 % 4 == 0 ? "xci" : "nsp") }
    static let keys = "prod.keys", oldKeys = "旧版 prod.keys", badKeys = "坏掉的 prod.keys"
    static let certs = ["示例证书.p12", "密码错误.p12"], profiles = ["开发.mobileprovision", "发布.mobileprovision", "单一App.mobileprovision"]
    static func url(_ n: String) -> URL { DemoPaths.files.appendingPathComponent(n) }

    static func make() throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url(keys).path) || !fm.fileExists(atPath: url(partial).path) else { return }
        for d in plain + ["云端文件夹", "示例游戏库"] { try fm.createDirectory(at: url(d), withIntermediateDirectories: true) }
        for (i, n) in (locked + broken + [partial, owned] + many).enumerated() {   // 大小是空壳撑出来的，不占硬盘
            try Data().write(to: url(n)); let h = try FileHandle(forWritingTo: url(n)); try h.truncate(atOffset: UInt64(1_400_000_000 + (i * 7 % 20) * 760_000_000)); try h.close()
        }
        for n in [oldKeys, badKeys] + certs + profiles + [keys] { try Data(count: 4096).write(to: url(n)) }
    }
    /// 读这个文件会出什么错；nil＝读得出来
    static func problem(_ name: String, needsKeys: Bool, keysOld: Bool) -> String? {
        if name == "示例火车" { return "content_truncated" }
        if name == "示例沙漠" { return "content_unreadable" }
        if name == "示例港湾" { return "input_base_missing" }
        return needsKeys && keysOld ? "keys_outdated" : nil
    }
}
