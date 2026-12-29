import Foundation

/// 删除窗口要的数字（deletePlan 作业，pack/jobs/game_delete.py plan）：从游戏库删掉能释放多少、原件和存档各多大。
public struct DeletePlan: Equatable {
    public let gameBytes: Int64
    public let sourcesBytes: Int64
    /// 现在找得到的原件
    public let sourcePaths: [String]
    /// 一共几个原件 / 找不到的几个
    public let sourceCount: Int, missing: Int
    /// 有原件在没接上的盘里：盘名
    public let volume: String
    /// 也在用这些原件的别款
    public let sharedWith: [String]
    public let savesBytes: Int64

    public init(json r: [String: Any]) {
        func n(_ v: Any?) -> Int64 { (v as? NSNumber)?.int64Value ?? 0 }
        let s = r["sources"] as? [String: Any] ?? [:]
        gameBytes = n(r["gameBytes"]); sourcesBytes = n(s["bytes"]); sourcePaths = s["paths"] as? [String] ?? []
        sourceCount = Int(n(s["total"])); missing = Int(n(s["missing"])); volume = s["volume"] as? String ?? ""
        sharedWith = s["sharedWith"] as? [String] ?? []; savesBytes = n((r["saves"] as? [String: Any])?["bytes"])
    }
    /// 原件全都搬走或删掉了（不是盘没接上）：没有东西可以移
    public var sourcesGone: Bool { missing == sourceCount && volume.isEmpty }
}

/// 删除游戏时可以连着删的
public struct DeleteOptions: Equatable {
    public var sources = false, saves = false
    public init(sources: Bool = false, saves: Bool = false) { self.sources = sources; self.saves = saves }
}

/// 删除途中的一步（removed 事件）：一项开始、结束各一条
public struct DeleteStep {
    public enum Item: String, CaseIterable { case library, sources, saves }
    public enum State: String { case deleting, done, failed }
    public let item: Item, state: State
    /// 已经处理完几项 / 一共几项
    public let index: Int, count: Int
    /// 删掉的：已经释放 / 挪走了、后台还在删
    public let bytes: Int64, freeing: Int64
    public let reason: DeleteReason?
    public init?(_ e: EngineEvent) {
        guard e.ev == "removed", let item = (e.fields["item"] as? String).flatMap(Item.init(rawValue:)), let state = (e.fields["itemState"] as? String).flatMap(State.init(rawValue:)) else { return nil }
        self.item = item; self.state = state
        index = (e.fields["itemIndex"] as? NSNumber)?.intValue ?? 0; count = (e.fields["itemCount"] as? NSNumber)?.intValue ?? 0
        bytes = (e.fields["freedBytes"] as? NSNumber)?.int64Value ?? 0; freeing = (e.fields["freeingBytes"] as? NSNumber)?.int64Value ?? 0; reason = DeleteReason(e.fields)
    }
}

/// 没移到废纸篓的原因：unmounted 盘没接上 / noTrash 这个盘没有废纸篓 / denied 没有权限 / failed 其他 / interrupted 上次没移完就断了
public struct DeleteReason: Equatable {
    public let kind: String, volume: String
    public init(kind: String, volume: String = "") { self.kind = kind; self.volume = volume }
    init?(_ r: [String: Any]) { guard let kind = r["reason"] as? String, !kind.isEmpty else { return nil }; self.init(kind: kind, volume: r["volume"] as? String ?? "") }
}

/// 一次删除的结局
public struct DeleteResult {
    /// 已经释放的 / 后台还在删的 / 移到废纸篓的
    public let freedBytes: Int64, freeingBytes: Int64, trashedBytes: Int64
    public let failed: [DeleteStep.Item: DeleteReason]
    init(json r: [String: Any]) {
        freedBytes = (r["freedBytes"] as? NSNumber)?.int64Value ?? 0; freeingBytes = (r["freeingBytes"] as? NSNumber)?.int64Value ?? 0; trashedBytes = (r["trashedBytes"] as? NSNumber)?.int64Value ?? 0
        failed = (r["failed"] as? [[String: Any]] ?? []).reduce(into: [:]) { out, row in
            if let item = (row["item"] as? String).flatMap(DeleteStep.Item.init(rawValue:)) { out[item] = DeleteReason(row) ?? DeleteReason(kind: "failed") }
        }
    }
}

/// 上次没移完就断电 / 被强制结束的（catalog 的 pendingDeletes，只在启动后第一次读时带）
public struct PendingDelete: Equatable {
    public let gameId: String, name: String, items: [DeleteStep.Item]
    init?(json r: [String: Any]) {
        guard let id = r["gameId"] as? String else { return nil }
        gameId = id; name = r["name"] as? String ?? id; items = (r["items"] as? [String] ?? []).compactMap(DeleteStep.Item.init(rawValue:))
    }
}
