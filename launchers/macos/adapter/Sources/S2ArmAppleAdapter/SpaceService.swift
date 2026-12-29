import Foundation

/// 一款里可以勾选删除的一项（spaceSurvey 作业 result.games[].parts 的一项：unpack / intermediate / shaders / mac / ipa）。
/// title、rebuild（删了会怎样）是作业层的定句（pack/jobs/library.py SPACE_PARTS），原样显示。
public struct SpacePart: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let rebuild: String
    public let bytes: Int64

    public init(id: String, title: String = "", rebuild: String = "", bytes: Int64) {
        self.id = id; self.title = title; self.rebuild = rebuild; self.bytes = bytes
    }

    init?(json p: [String: Any]) {
        guard let id = p["id"] as? String, !id.isEmpty else { return nil }
        self.init(id: id, title: p["title"] as? String ?? id, rebuild: p["rebuild"] as? String ?? "",
                  bytes: (p["bytes"] as? NSNumber)?.int64Value ?? 0)
    }
}

/// 一款的占用：parts 可勾选删除；kept（saves 存档 / logs 日志）只报大小、不给删。
public struct GameSpace: Identifiable, Equatable {
    public var id: String { gameId }
    public let gameId: String
    public let name: String
    public let parts: [SpacePart]
    public let kept: [SpacePart]
    /// 勾选组合（部件 id 排序后用「+」连）→ 删掉这几项真能腾出的字节（作业层 library.freeable：几项共用的克隆块 / 硬链接只在都勾上时算）
    public let combos: [String: Int64]
    /// 全勾比各项单删相加多出的字节（几项共用的部分）；0 = 各项互不共用
    public let sharedBytes: Int64

    public init(gameId: String, name: String, parts: [SpacePart], kept: [SpacePart], combos: [String: Int64] = [:], sharedBytes: Int64 = 0) {
        self.gameId = gameId; self.name = name; self.parts = parts; self.kept = kept; self.combos = combos; self.sharedBytes = sharedBytes
    }

    init?(json g: [String: Any]) {
        guard let id = g["gameId"] as? String, !id.isEmpty else { return nil }
        self.init(gameId: id, name: g["name"] as? String ?? id,
                  parts: (g["parts"] as? [[String: Any]] ?? []).compactMap(SpacePart.init(json:)),
                  kept: (g["kept"] as? [[String: Any]] ?? []).compactMap(SpacePart.init(json:)),
                  combos: (g["combos"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.int64Value },
                  sharedBytes: (g["sharedBytes"] as? NSNumber)?.int64Value ?? 0)
    }

    /// 勾了这些部件一共能释放多少：按作业层的组合账查（共用块不重复算、也不漏算）；没有组合账时退回各项相加。
    public func bytes(of ids: Set<String>) -> Int64 {
        if ids.isEmpty { return 0 }
        return combos[ids.sorted().joined(separator: "+")] ?? parts.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.bytes }
    }
}

/// 一次释放的结局（spaceFree 作业 result）：各部件删掉的字节与合计。
public struct SpaceFreed: Equatable {
    public let gameId: String
    public let parts: [SpacePart]
    public let freedBytes: Int64
}

/// 存储总览（storageOverview 作业，pack/jobs/sizes.py overview）：各存放位置的总量 / 剩余 / S2Arm 已用，公共件各占多少，每款大小。
public struct StorageOverview: Equatable {
    public struct Location: Identifiable, Equatable {
        public let id: String
        public let path: String
        public let volume: String
        public let connected: Bool
        public let isDefault: Bool
        /// 没连上时为 nil
        public let totalBytes: Int64?
        public var freeBytes: Int64?
        /// 没量过（第一次统计）也为 nil
        public var usedBytes: Int64?
    }
    public struct Game: Identifiable, Equatable {
        public var id: String { gameId }
        public let gameId: String
        public let name: String
        public let state: String
        public var sizes: GameSizes
        public init(gameId: String, name: String, state: String = "ok", sizes: GameSizes) { self.gameId = gameId; self.name = name; self.state = state; self.sizes = sizes }
    }
    public var locations: [Location]
    /// hosts / ipa / toolCache / temp / logs（作业层顺序）
    public var shared: [SpacePart]
    public var games: [Game]
    /// 有没有任何量过的数字（第一次统计还没量完时没有）
    public var counted: Bool { !shared.isEmpty || games.contains { $0.sizes.measured } }

    public init(locations: [Location] = [], shared: [SpacePart] = [], games: [Game] = []) { self.locations = locations; self.shared = shared; self.games = games }

    public init(json r: [String: Any]) {
        func n(_ v: Any?) -> Int64? { (v as? NSNumber)?.int64Value }
        locations = (r["locations"] as? [[String: Any]] ?? []).compactMap { l in
            guard let id = l["id"] as? String, let path = l["path"] as? String else { return nil }
            return Location(id: id, path: path, volume: l["volume"] as? String ?? "", connected: l["connected"] as? Bool ?? false,
                            isDefault: l["default"] as? Bool ?? false, totalBytes: n(l["totalBytes"]), freeBytes: n(l["freeBytes"]), usedBytes: n(l["usedBytes"]))
        }
        shared = (r["shared"] as? [[String: Any]] ?? []).compactMap(SpacePart.init(json:))
        games = (r["games"] as? [[String: Any]] ?? []).compactMap(Game.init(json:))
    }
}

extension StorageOverview.Game {
    init?(json g: [String: Any]) {
        guard let id = g["gameId"] as? String, !id.isEmpty else { return nil }
        self.init(gameId: id, name: g["name"] as? String ?? id, state: g["state"] as? String ?? "none", sizes: GameSizes(catalog: g["sizes"] as? [String: Any] ?? [:]))
    }
}

/// 统计途中的一步（storage 事件）：开头一条 last 是上次记下的公共文件与各位置合计（各款不在里面，直接用游戏清单的 sizes），之后量完一款来一条 game。
public struct StorageStep {
    public let index: Int, count: Int
    public let last: StorageOverview?
    public let game: StorageOverview.Game?
    public init?(_ e: EngineEvent) {
        guard e.ev == "storage", let index = e.fields["index"] as? Int, let count = e.fields["count"] as? Int else { return nil }
        self.index = index; self.count = count
        last = (e.fields["last"] as? [String: Any]).map(StorageOverview.init(json:))
        game = (e.fields["game"] as? [String: Any]).flatMap(StorageOverview.Game.init(json:))
    }
}

/// 释放空间途中的一步（freed 事件）：一项开始删、删完、没删完各一条。删完那条带扣过的大小：这款四类、剩下几项各多少、磁盘剩余。
public struct SpaceStep {
    public enum State: String { case deleting, done, failed }
    public let part: String, state: State
    /// 已经处理完几项 / 一共几项
    public let index: Int, count: Int
    /// 这一项多大（正在删）/ 实际腾出多少（删完）
    public let bytes: Int64
    /// 到现在一共腾出多少
    public let freedBytes: Int64
    public let location: String
    public let diskFreeBytes: Int64?
    public let sizes: GameSizes?
    public let game: GameSpace?
    public init?(_ e: EngineEvent) {
        func n(_ k: String) -> Int64? { (e.fields[k] as? NSNumber)?.int64Value }
        guard e.ev == "freed", let part = e.fields["part"] as? String, let state = (e.fields["partState"] as? String).flatMap(State.init(rawValue:)) else { return nil }
        self.part = part; self.state = state
        index = Int(n("partIndex") ?? 0); count = Int(n("partCount") ?? 0); bytes = n("bytes") ?? 0; freedBytes = n("freedBytes") ?? 0
        location = e.fields["location"] as? String ?? ""; diskFreeBytes = n("diskFreeBytes")
        sizes = (e.fields["sizes"] as? [String: Any]).map(GameSizes.init(catalog:)); game = (e.fields["game"] as? [String: Any]).flatMap(GameSpace.init(json:))
    }
}

/// 释放空间：spaceSurvey 列每款按部件的占用，spaceFree 删勾选的部件（直接删、不进废纸篓；有任务在跑作业层拒绝）。
public final class SpaceService {
    private let client: JobClient

    public init(client: JobClient) { self.client = client }

    public static let nothingChosen = "没有勾选要删除的项。"

    /// 列占用（gameId 给了只这一款，不给列全部款）。没配游戏库直接抛错，不起作业。
    public func survey(gameId: String? = nil) async throws -> [GameSpace] {
        guard !client.environment.library.isEmpty else { throw JobClientError(LibraryProvider.noLibraryMessage) }
        var extra: [String: Any] = [:]
        if let gameId { extra["gameId"] = gameId }
        let result = try await client.perform("spaceSurvey", extra: extra).result
        return (result["games"] as? [[String: Any]] ?? []).compactMap(GameSpace.init(json:))
    }

    /// 存储总览（storageOverview）。没配游戏库直接抛错，不起作业。
    public func overview(quick: Bool = false, events: EventSink = .discard) async throws -> StorageOverview {
        guard !client.environment.library.isEmpty else { throw JobClientError(LibraryProvider.noLibraryMessage) }
        return StorageOverview(json: try await client.perform("storageOverview", extra: quick ? ["quick": true] : [:], events: events).result)
    }

    /// 删这款勾选的部件。没勾 / 没配游戏库不起作业。作业层拒绝（另一个任务在用游戏库）抛 JobFailure，message 是作业层原话。
    public func free(gameId: String, parts: [String], events: EventSink = .discard) async throws -> SpaceFreed {
        guard !client.environment.library.isEmpty else { throw JobClientError(LibraryProvider.noLibraryMessage) }
        guard !parts.isEmpty else { throw JobClientError(Self.nothingChosen) }
        let r = try await client.perform("spaceFree", extra: ["gameId": gameId, "parts": parts], events: events).result
        return SpaceFreed(gameId: r["gameId"] as? String ?? gameId,
                          parts: (r["parts"] as? [[String: Any]] ?? []).compactMap(SpacePart.init(json:)),
                          freedBytes: (r["freedBytes"] as? NSNumber)?.int64Value ?? 0)
    }
}
