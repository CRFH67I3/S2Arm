// S2Arm（不是上游文件）：启动设置页在 Mac 上怎么分组、每一行写什么。
//   共用定义表的 group 三端都读，不改；这里只把 Mac 的行按用途重排。行名和说明写了 launch.row.<id> 的用 Mac 这份短句，没写的照定义表。
import SwiftUI
import S2ArmAppleAdapter

enum LaunchLayout {
    /// 组名 → 行，由上到下。虚拟环绕两项合成一行（surround），回到上一份存档（previousSave）不在定义表里
    static let groups: [(id: String, rows: [String])] = [
        ("picture", ["resolutionScale", "quality", "fpsLimit", "docked"]),
        ("sound", ["audioDevice", "surround", "audioLatency"]),
        ("pad", ["input", "rumble", "rumbleLevel", "motion", "motionInvertY", "motionInvertX", "padFace"]),
        ("general", ["language", "pauseUnfocused"]),
        ("saves", ["previousSave", "snapshot"]),
        ("online", ["ldnMode", "ldnHost", "ldnAddress"]),
        ("advanced", ["mods", "hud", "diagRun"]),
    ]
    /// S 级金卡：满屏、帧率解锁、帧率档位，再来金手指和社区补丁
    static let sgradeTop = ["widescreen", "widescreenMode", "fps60", "fpsPick"]
    static let sgrade = sgradeTop + ["cheats", "patches"]
    /// 改了会管到所有游戏的行，行名旁标出来
    static let shared: Set<String> = ["ldnMode", "snapshot"]

    /// 这一组有哪些行。定义表新加、这里还没排的项放进「进阶」，不会不见
    static func rows(_ group: String, all: [String]) -> [String] {
        let placed = groups.first { $0.id == group }?.rows ?? []
        guard group == "advanced" else { return placed }
        let known = Set(groups.flatMap(\.rows) + sgrade + ["vsSpeakers", "vsHeadphones"])
        return placed + all.filter { !known.contains($0) }
    }

    /// 虚拟环绕现在管的是哪一项：跟着输出设备走，别的设备用不了
    static func surround(device: String?) -> String? { ["builtin": "vsSpeakers", "headphones": "vsHeadphones"][device ?? ""] }
}
