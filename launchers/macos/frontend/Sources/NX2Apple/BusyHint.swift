// S2Arm（不是上游文件）：因为「有任务在跑」而置灰的按钮，悬停说明在等哪个任务、为什么要等（维护者 11-11：同一时间只跑一个任务是单壳方案的特点，
//   不改；但玩家看不出按钮为什么是灰的）。一条模板：「正在＜作业＞《游戏名》。所有游戏都装在同一个 S2Arm App 里……」，作业名取 s2arm.job.title.<种类>。
// 置灰的按钮自己收不到悬停，所以忙时在它上面盖一层透明的悬停区挂说明（只在忙时盖，不忙时什么都不加、不挡点击）。
import SwiftUI
import NXModel
import S2ArmAppleAdapter

extension S2ArmLauncherModel {
    /// 有任务在跑时的说明；不忙为 nil
    func busyHint(_ loc: Localizer) -> String? {
        guard let s = busySession else { return nil }   // 主槽优先，其次一局、手机作业
        let key = "s2arm.job.title." + s.kind.rawValue
        let action = loc.t(key) == key ? loc.t("s2arm.job.running") : loc.t(key)
        let name = s.gameID == nil ? "" : loc.t("s2arm.busy.game").replacingOccurrences(of: "{0}", with: s.name)
        return loc.t("s2arm.busy.hint").replacingOccurrences(of: "{0}", with: action).replacingOccurrences(of: "{1}", with: name)
    }
}

extension S2ArmLauncherModel {
    /// 游戏页这款的按钮为什么灰（0.7.3）：共享文案键 entry.blocked.*，nil = 不灰。按钮的置灰判据就是它（不另写一份），说的一定是真原因。
    ///   基础项（iPhone「更新这款」原判据 mainHolds || phoneHolds）：这款在玩 / 主槽在出这款或做别的事 / 手机槽在推这款；
    ///   queue：排在出包队列里也算；androidCheck：点了安卓按钮、正在现读手机列表也算（安卓两颗按钮原判据）
    func entryBlockKey(_ game: GameSummary, queue: Bool = false, androidCheck: Bool = false) -> String? {
        let id = game.id
        if playHolds(id) { return "entry.blocked.playing" }
        if let job = mainJobs.first(where: { $0.gameID == id }) {
            return Self.packKinds.contains(job.kind) ? "entry.blocked.packing" : "entry.blocked.busy"
        }
        if phoneHolds(id) { return "entry.blocked.phone" }
        if queue, exportQueue.contains(where: { $0.game.id == id }) { return "entry.blocked.queued" }
        if androidCheck, androidUpdating.contains(id) { return "entry.blocked.androidCheck" }
        return nil
    }

    /// 右键「出包」「启动设置」等为什么灰：存放位置没连上 / 找不到游戏文件（原判据 location.state 是 offline / missing），nil = 不灰
    static func locationBlockKey(_ game: GameSummary) -> String? {
        switch game.location.state {
        case "offline": return "entry.blocked.offline"
        case "missing": return "entry.blocked.missing"
        default: return nil
        }
    }
}

private struct BlockHintModifier: ViewModifier {
    let hint: String?
    func body(content: Content) -> some View {
        content.overlay {
            if let hint {   // 只在置灰时盖（hint 非空 = 置灰），不挡可点时的点击
                Color.clear.contentShape(Rectangle()).help(hint)
                    .accessibilityElement().accessibilityLabel(hint).accessibilityIdentifier("block.hint")
            }
        }
    }
}

private struct BusyHintModifier: ViewModifier {
    @ObservedObject var model: S2ArmLauncherModel
    let disabled: Bool
    @EnvironmentObject var loc: Localizer
    func body(content: Content) -> some View {
        content.overlay {
            if disabled, let hint = model.busyHint(loc) {   // 忙时仍能点的按钮（如出包排队）不盖，免得挡住点击
                Color.clear.contentShape(Rectangle()).help(hint)
                    .accessibilityElement().accessibilityLabel(hint).accessibilityIdentifier("busy.hint")
            }
        }
    }
}

extension View {
    /// 放在 .disabled(…) 之后：忙时悬停说明在等谁、为什么。disabled = 这个按钮此刻是否被禁用（缺省 = 只要忙就禁用的按钮）
    func busyHint(_ model: S2ArmLauncherModel, disabled: Bool = true) -> some View { modifier(BusyHintModifier(model: model, disabled: disabled)) }
    /// 放在 .disabled(…) 之后：hint = 这颗为什么灰（entryBlockKey 的译文），nil = 不灰、什么都不加
    func blockHint(_ hint: String?) -> some View { modifier(BlockHintModifier(hint: hint)) }
}
