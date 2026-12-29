// S2Arm（不是上游文件）：批量出包/安装的勾选规则。只算「这一格现在什么样、点下去变什么、按开始要做什么」，不碰作业，单测直接核。
import S2ArmAppleAdapter

/// 一款游戏在一个平台上：包出过没有、选的那台设备上是哪一份
struct BatchCell: Equatable {
    enum Look { case fresh, update, installed }
    /// 游戏库里有出好的包
    var packed = false
    /// 那个包建议重做
    var stale = false
    /// 设备上就是现有的这个包（Mac：包在就能玩）
    var current = false
    /// 设备上装着更旧的
    var old = false
    /// 出好有地方装：选了设备。Mac 没有安装这一步，一直是 false
    var device = false
    /// 正在出 / 排着要出
    var busy = false
    var mac = false

    var look: Look { !packed ? .fresh : old || (current && stale) ? .update : current ? .installed : .fresh }
    /// 设备上已经是这个包：不重做就没有新东西可传
    var needsRebuild: Bool { packed && current && (stale || mac) }
}

/// 按开始后，这一款要做的
struct BatchWork: Equatable {
    enum Kind: String, CaseIterable { case pack, rebuild, install, update }
    var pack: [ExportPlatform] = []
    var install: [ExportPlatform] = []
    var kind = Kind.install
    var isEmpty: Bool { pack.isEmpty && install.isEmpty }
}

struct BatchRow: Identifiable, Equatable {
    static let platforms: [ExportPlatform] = [.ios, .tvos, .android, .mac]
    let id: String
    let name: String
    /// 缺密钥、缺文件：只写原因，照样能勾
    var problem: String?
    /// 刚加入的：先勾好这几个平台
    var wanted: Set<ExportPlatform> = []
    var picked: Set<ExportPlatform> = []
    /// 玩家动过这一款：读到新的设备状态也不改它的勾
    var touched = false
    /// 不在的原件：这一款暂时不能出包，已出好的照样能装
    private(set) var originals: [MissingFile] = []
    /// 正在重新核对、核对不出来：拿不准就不停用，交给作业核实
    var checking = false
    /// 确定原件不在，不能出包
    var lacks: Bool { !originals.isEmpty && !checking }
    /// 原件不在时取消掉的勾，回来了还原
    private var held: Set<ExportPlatform>?

    static func == (a: BatchRow, b: BatchRow) -> Bool {
        a.id == b.id && a.name == b.name && a.problem == b.problem && a.wanted == b.wanted && a.picked == b.picked
            && a.touched == b.touched && a.originals == b.originals && a.checking == b.checking
    }

    init(id: String, name: String, problem: String? = nil, wanted: Set<ExportPlatform> = [], picked: Set<ExportPlatform> = [], originals: [MissingFile] = []) {
        self.id = id; self.name = name; self.problem = problem; self.wanted = wanted; self.picked = picked; self.originals = originals
    }

    /// 刚核对出来的原件状态：不在了先收起要出包才做得到的勾，回来了还原
    mutating func setOriginals(_ files: [MissingFile], _ cells: [ExportPlatform: BatchCell]) {
        originals = files; checking = false
        if !files.isEmpty {
            let packs = picked.filter { p in cells[p].map { Self.needsPack($0, all: false) } ?? true }
            held = packs.union(held ?? [])
            picked.subtract(packs)
        } else if let h = held {
            picked.formUnion(h); held = nil
        }
    }

    /// 这一格要重新出包才做得到、原件又不在：停用。已出好的照样能勾来安装或更新
    func stopped(_ c: BatchCell) -> Bool { lacks && (!c.packed || c.needsRebuild) }

    /// 原件不在时还能勾来安装或更新的平台：和没停用的格子同一个判断；已经是最新的、Mac（不用安装）不算
    static func installs(_ cells: [ExportPlatform: BatchCell]) -> [ExportPlatform] {
        platforms.filter { p in cells[p].map { $0.packed && !$0.needsRebuild && !$0.mac && !$0.busy && $0.look != .installed } ?? false }
    }

    /// 勾着的这个平台要出包：没出过的、建议重做的、Mac 再出一次；`all` = 开着「全部重新出包」
    private static func needsPack(_ c: BatchCell, all: Bool) -> Bool { !c.packed || c.stale || c.needsRebuild || all }

    /// 还没动过的，按现在的状态先勾好：可更新的、刚加入的
    mutating func seed(_ cells: [ExportPlatform: BatchCell]) {
        guard !touched else { return }
        guard !lacks else { picked = []; return }
        picked = Set(cells.filter { p, c in !c.busy && (c.look == .update || (wanted.contains(p) && c.look != .installed)) }.keys)
    }

    mutating func set(_ p: ExportPlatform, _ on: Bool, _ cells: [ExportPlatform: BatchCell]) {
        guard let c = cells[p], !c.busy, picked.contains(p) != on, !(on && stopped(c)) else { return }
        touched = true
        if on { picked.insert(p) } else { picked.remove(p) }
    }

    /// `all` = 这一批开着「全部重新出包」：勾着的都重做。原件不在的不重做，照样装现有的包
    func work(_ cells: [ExportPlatform: BatchCell], all: Bool = false) -> BatchWork {
        var out = BatchWork()
        for p in Self.platforms where picked.contains(p) {
            guard let c = cells[p], !c.busy, !stopped(c) else { continue }
            if !lacks, Self.needsPack(c, all: all) { out.pack.append(p) }
            if c.device { out.install.append(p) }
        }
        // 一款只算一种：有没出过的 → 出包；有重做的 → 重新出包；有第一次装的 → 安装；其余是更新
        if out.pack.contains(where: { !cells[$0]!.packed }) { out.kind = .pack }
        else if !out.pack.isEmpty { out.kind = .rebuild }
        else if !out.install.isEmpty, out.install.allSatisfy({ cells[$0]!.look == .update }) { out.kind = .update }
        return out
    }
}

/// 交给共用后端（pack/jobs/batch.py）的一款
struct BatchItem {
    let id: String, name: String
    var platforms: [String]
    /// 先只补 iPhone 包里变了的部分，补不齐再整款重出
    var update = false
    /// keep = 沿用现有的 Android 包，rebuild = 重出，nil = 没变就沿用
    var androidPackage: String?
    /// Android 包出好传到哪台；"" = 不传
    var androidSerial = ""
}
