// S2Arm（不是上游文件）：出包页「S 级优化（Beta）」（11-13 维护者：根据游戏和版本自动匹配社区补丁并展示；命中的默认打上，用户少做选择、不阻断）。
//   数据：作业层 patchMatch（pack/jobs/patches.py match）——这个版本命中的各类条数、只命中游戏的其他版本各支持什么。
//   命中的出包时自动打入（满屏 / 帧率默认开，画面类只进 Mac 包，金手指打入但默认关）；版本不对的只告知、不给勾选（核不上原字节、写不进去）。
//   没解过包的款不知道实际版本：先说「出包时自动匹配」，完成页（boost）列实际打进去的
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct PatchMatch: Equatable {
    var build = ""
    var version = ""   // 玩家这份游戏的显示版本号（解过包才有；patches.match）
    var exact: [String: Int] = [:]
    var port = false                // 满屏跨版本：这份没有同版本的满屏补丁，出包时尝试把别的版本的移植过来（patches.match）
    var portVersions: [String] = []
    var others: [(version: String, cats: [String])] = []
    var ownWiden = false            // 没有社区满屏补丁、这一版在宽屏已验证名单：出包用 S2Arm 通用满屏（作业层 feat/sgrade-state，维护者 11-15「两者合成一套」）
    static func == (a: PatchMatch, b: PatchMatch) -> Bool { a.ownWiden == b.ownWiden && a.build == b.build && a.exact == b.exact && a.port == b.port && a.others.map(\.version) == b.others.map(\.version) }
    init() {}
    init(_ raw: [String: Any]) {
        build = raw["build"] as? String ?? ""
        version = raw["version"] as? String ?? ""
        port = raw["port"] as? Bool ?? false
        portVersions = raw["portVersions"] as? [String] ?? []
        ownWiden = raw["ownWiden"] as? Bool ?? false
        exact = (raw["exact"] as? [String: Any] ?? [:]).compactMapValues { $0 as? Int }
        others = (raw["others"] as? [[String: Any]] ?? []).compactMap { o in (o["version"] as? String).map { ($0, o["cats"] as? [String] ?? []) } }
    }
    var total: Int { exact.values.reduce(0, +) }
}

struct SGradeCard: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let gameID: String
    @State private var match: PatchMatch?
    @State private var failed = false
    @State private var modNotes: [String] = []

    var body: some View {
        SGradeCardView(match: match, failed: failed, zh: loc.cjkPunctuation, on: Binding(get: { model.sgradeOn(gameID) }, set: { model.setSgrade(gameID, $0) }),
                       importMod: importMod, modNotes: modNotes,
                       modHelp: BackendText.launcherText("mods.help.label", language: loc.lang.sharedCode)) {
            $0.hasSuffix(".mac") ? loc.t("export.sgrade." + $0) : BackendText.launcherText("export.sgrade." + $0, language: loc.lang.sharedCode) }
            .task(id: gameID) { modNotes = []; await refresh() }
    }

    private func refresh() async {
        match = nil; failed = false
        if let r = try? await model.saveJob("patchMatch", gameID: gameID) { match = PatchMatch(r) } else { failed = true }
    }

    /// 导入 Mod（11-15 维护者「打包页增加 mod 导入，S 级优化又升级了」）：同启动设置「资源 Mod」那一栏（作业层 communitySave modsImport → pack/jobs/mods.py）。
    ///   资源替换（romfs）起局叠上；带代码补丁（exefs 的 pchtxt / IPS）的这次出包编进程序，跟 Mod 开关走。导入完重算卡片（mod 一类的份数）
    private func importMod() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = true; panel.canChooseFiles = true
        panel.allowedContentTypes = [.zip, .folder]
        guard LauncherWindowPresenter.current.runPanel(panel) == .OK, !panel.urls.isEmpty else { return }
        Task {
            do {
                let mods = try await model.launchSettingsFull(gameID, modsImport: panel.urls.map(\.path)).5
                modNotes = (mods.imported.isEmpty ? [] : [BackendText.launcherText("display.mods.imported", language: loc.lang.sharedCode).replacingOccurrences(of: "{0}", with: mods.imported.joined(separator: loc.t("s2arm.punct.list")))])
                    + mods.notes.map { loc.backend($0) }
            } catch { modNotes = [error.localizedDescription] }
            await refresh()
        }
    }
}

    /// 卡片本身（只看数据，离屏渲染单测 SGradeCardTests 直接喂 PatchMatch 出图）
struct SGradeCardView: View {
    let match: PatchMatch?
    let failed: Bool
    let zh: Bool
    /// 「出包时打入」勾选（v0.4.0 维护者：作为 Beta 功能出包页默认勾上，玩家可取消；取消 = 这次出包不带社区补丁与金手指）；nil = 不出勾选（单测旧图）
    var on: Binding<Bool>? = nil
    /// 打包页「导入 Mod」按钮（nil = 不出，单测旧图）与刚导入的说明（导入了哪几份、哪些没收、代码补丁几份）
    var importMod: (() -> Void)? = nil
    var modNotes: [String] = []
    /// 「导入 Mod」旁的 mod 格式说明「？」（11-17 维护者，ModHelpButton）：(说明全文, 辅助标签)；nil = 不出
    var modHelp: String? = nil
    /// export.sgrade.<键> → 当前语言的文字
    let x: (String) -> String
    /// 金色 S（缺省读 App 资源 s-gold.png；单测传仓库里的原图）
    var sImage: NSImage = SGradeCardView.sGold
    private func catName(_ c: String) -> String { x("cat." + c) }
    /// 单独当标题用时首字母大写（英文等的类名是写在句子里的小写）
    private func catTitle(_ c: String) -> String { let n = catName(c); return n.prefix(1).uppercased() + n.dropFirst() }

    // 金色（11-13 维护者：这个功能很牛，做得精致高级、显眼一点，用金色版 logo 的 S）：高光 / 主金 / 古铜三档，命中时整张卡亮起来
    //   配色跟金色 S 同一套双色：上半香槟金、下半玫瑰金（launchers/macos/Branding/make_s_gold.py），标题 / 描边 / 图标钮都从香槟金过渡到玫瑰金
    static let goldHi = LauncherPalette.goldLight, gold = LauncherPalette.gold, rose = LauncherPalette.goldDeep
    static let sGold = BrandArt.sGold
    private var lit: Bool { ((match?.total ?? 0) > 0 || match?.port == true || match?.ownWiden == true) && on?.wrappedValue != false }

    /// 卡片往下打开着：匹配完，而且没有取消打入
    private var opened: Bool { match != nil && !failed && on?.wrappedValue != false }

    /// 和启动设置那张金卡同一种排法：标题行（右边是勾选）→ 一句说明 → 金线 → 补丁和 Mod
    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            SGradeHeading(x("title"), note: summary, sImage: sImage, lit: match == nil || lit, busy: loading) {
                if let on {
                    Toggle(x("toggle"), isOn: on).toggleStyle(LauncherCheckboxStyle()).font(LauncherTheme.TypeStyle.detailStrong)
                        .controllerControl(id: "export.sgrade.toggle", activate: { on.wrappedValue.toggle() }).controllerRingOnCheckmark()
                        .accessibilityIdentifier("export.sgrade.toggle")
                }
            }
            if let m = match, opened {   // 还在匹配时，标题下那句就是「正在匹配」
                let chips = hitChips(m)
                if !chips.isEmpty || importMod != nil {
                    VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
                        SGradeLine()
                        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {   // 内容和标题的字对齐，S 单独挂在左边；金线照样画满
                            if !chips.isEmpty { patches(chips, m) }
                            if let importMod { modRow(importMod, divided: !chips.isEmpty) }
                        }
                        .padding(.leading, SGradeHeadingMetrics.indent)
                    }
                    // 外框先往下打开，内容晚一点再淡入；收起时先淡掉
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.45).delay(0.25)), removal: .opacity.animation(.easeOut(duration: 0.12))))
                }
            }
        }
        .padding(.horizontal, LauncherTheme.Space.xLarge).padding(.vertical, LauncherTheme.Space.large)
        .sgradeSurface(lit: lit)
        .shadow(color: Self.gold.opacity(lit ? 0.14 : 0), radius: 22, y: 6)
        .animation(.easeOut(duration: 0.45), value: [lit, opened])
        .accessibilityIdentifier("export.sgrade")
    }

    private static let catSymbol = ["widescreen": "arrow.up.left.and.arrow.down.right.rectangle.fill", "fps": "film.fill", "gfx": "wand.and.stars", "cheat": "gamecontroller.fill", "mod": "puzzlepiece.extension.fill"]

    /// 玩家这份游戏的版本：显示版本号优先，没有就用构建号前 16 位
    private func mine(_ m: PatchMatch) -> String { m.version.isEmpty ? m.build.prefix(16).uppercased() : m.version }

    private struct HitChip: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let status: String
        /// 只跟这一类有关的说明：收进小卡右上角的 ⓘ
        var tip: LauncherTipContent?
    }

    private func hitChips(_ m: PatchMatch) -> [HitChip] {
        var chips: [HitChip] = []
        for c in ["widescreen", "fps", "gfx", "cheat", "mod"] {
            let sym = Self.catSymbol[c] ?? "checkmark"
            let title = catTitle(c)
            if let n = m.exact[c], n > 0 {
                let status: String = switch c {
                case "widescreen", "fps": x("status.on")
                case "gfx": x("status.macOn")
                case "cheat": x("status.off")
                case "mod": x("status.builtIn")
                default: ""
                }
                chips.append(HitChip(id: c, symbol: sym, title: title, status: x("count.mac").replacingOccurrences(of: "{0}", with: "\(n)") + " · " + status))
            } else if c == "widescreen", !m.port, m.ownWiden {
                chips.append(HitChip(id: "ownWiden", symbol: sym, title: title, status: x("badge.auto") + " · " + x("status.off"), tip: tip("own")))
            } else if c == "widescreen", m.port {
                chips.append(HitChip(id: "port", symbol: sym, title: title, status: x("badge.port") + " · " + x("status.on"), tip: tip("port", m.portVersions.isEmpty ? x("port.any") : m.portVersions.prefix(3).joined(separator: zh ? "、" : ", "))))
            }
        }
        return chips
    }

    /// 移植来的补丁、S2Arm 通用满屏怎么来的
    private func tip(_ key: String, _ version: String = "") -> LauncherTipContent {
        LauncherTipContent(title: x("tip." + key + ".title.mac"), lead: x("tip." + key + ".mac").replacingOccurrences(of: "{0}", with: version))
    }

    private var loading: Bool { on?.wrappedValue != false && !failed && match == nil }

    /// 标题下那一句：现在会怎样。有命中的补丁时写崩溃兜底（同启动设置），没有时写为什么
    private var summary: String {
        if on?.wrappedValue == false { return x("off.mac") }
        if failed { return x("unknown") }
        guard let m = match else { return x("loading") }
        if !hitChips(m).isEmpty { return x("hit.note") }
        var lines = [m.build.isEmpty ? x("later.mac") : x("none").replacingOccurrences(of: "{0}", with: mine(m))]
        if !m.others.isEmpty {
            lines.append(x("others.mac") + m.others.prefix(6).map { "\($0.version) \($0.cats.map(catName).joined(separator: zh ? "、" : ", "))" }
                .joined(separator: zh ? "；" : "; "))
        }
        return lines.map(LauncherCopy.note).joined(separator: "\n")
    }

    /// 命中的几类补丁，下面写清对应哪个版本、怎么来的
    private func patches(_ chips: [HitChip], _ m: PatchMatch) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            LauncherFlowRow(spacing: 12, rowSpacing: 8) { ForEach(chips) { chip in hitChipView(chip) } }
            if m.total > 0 { note(x("only.mac").replacingOccurrences(of: "{0}", with: mine(m))) }
            else if m.build.isEmpty { note(x("later.mac")) }
        }
    }

    private func modRow(_ importMod: @escaping () -> Void, divided: Bool) -> some View {
        VStack(spacing: LauncherTheme.Space.large) {
            if divided { CardDivider(full: true) }
            SGradeTopRow(catTitle("mod"), note: ([x("mod.note")] + modNotes).map(LauncherCopy.note).joined(separator: "\n")) {
                HStack(spacing: LauncherTheme.Space.small) {
                    if let modHelp { ModHelpButton(label: modHelp, id: "export.sgrade.mod.help") }
                    Button(x("mod.import"), icon: "square.and.arrow.down", action: importMod).controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("export.sgrade.mod.import")
                }
            }
            .launcherList()
            .padding(.vertical, -LauncherTheme.Space.medium)   // 行自己的上下内距不叠在卡片的间距上
        }
    }

    private static let chipWidth: CGFloat = 156, chipHeight: CGFloat = 63
    private func hitChipView(_ chip: HitChip) -> some View {
        HStack(spacing: LauncherTheme.Space.medium) {   // 图标对着名字加状态上下居中；状态对齐名字
            Image(systemName: chip.symbol).symbolRenderingMode(.monochrome).font(.system(size: LauncherTheme.IconSize.button)).foregroundStyle(Self.gold)
                .frame(width: LauncherTheme.Space.xLarge)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(chip.title).font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherTheme.Colors.text).lineLimit(1).fixedSize()
                Text(chip.status).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).fixedSize()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LauncherTheme.Metrics.gameRowInset).padding(.trailing, chip.tip == nil ? 0 : LauncherTheme.Space.xLarge)
        .frame(minWidth: Self.chipWidth, minHeight: Self.chipHeight).fixedSize()
        .overlay(alignment: .topTrailing) {
            if let tip = chip.tip { LauncherInfoTip(text: tip.text, id: "export.sgrade.info." + chip.id, content: tip).padding(LauncherTheme.Space.xSmall) }
        }
        .background(RoundedRectangle(cornerRadius: LauncherTheme.Radius.control, style: .continuous).fill(LinearGradient(colors: [Self.gold.opacity(0.18), Self.rose.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)))
        .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Radius.control, style: .continuous).strokeBorder(LinearGradient(colors: [Self.goldHi.opacity(0.48), Self.rose.opacity(0.32)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9))
    }
    private func note(_ text: String) -> some View {
        Text(LauncherCopy.note(text)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
    }
}

/// 游戏库封面左上角的金色 S（v0.4.0 维护者：已导出的游戏自动补上 S 级优化，封面点亮金色 S；只要这个 S，不加外框和底色）：
///   一层淡投影让它在浅色封面上也看得清
struct SGradeBadge: View {
    var size: CGFloat = 28
    var sImage: NSImage = SGradeCardView.sGold
    var body: some View {
        let s = Image(nsImage: sImage).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        s.overlay(s).overlay(s)   // 毛玻璃 S 本身半透明：叠两层更实
            .brightness(0.22).saturation(1.35)   // 整体调亮（v0.4.0 维护者：叠在游戏封面上要看得清）
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.45), radius: size * 0.12, y: size * 0.04)
            .padding(8)
            .accessibilityLabel("S")
            .accessibilityIdentifier("card.sgrade")
    }
}

/// S 级的金卡底：深色卡 + 左上一层金光 + 金色细描边。出包页和启动设置用同一份；没点亮时淡一档
extension View {
    func sgradeSurface(lit: Bool = true) -> some View {
        self
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: LauncherTheme.Radius.card).fill(LauncherTheme.Colors.card)
                RoundedRectangle(cornerRadius: LauncherTheme.Radius.card).fill(RadialGradient(colors: [SGradeCardView.gold.opacity(lit ? 0.18 : 0.06), .clear], center: .topLeading, startRadius: 0, endRadius: 420))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Radius.card).strokeBorder(LinearGradient(colors: [SGradeCardView.goldHi.opacity(lit ? 0.75 : 0.30), SGradeCardView.gold.opacity(0.12), SGradeCardView.rose.opacity(lit ? 0.55 : 0.18)],
                                                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
    }
}

enum SGradeHeadingMetrics {
    static let mark: CGFloat = 32
    /// 内容缩进：S 的宽度加它和标题的间距
    static var indent: CGFloat { mark + LauncherTheme.Space.medium }
}

/// 金卡的标题：S、标题、BETA 同一行，右边可放一个控件；说明在下面、和标题的字对齐
struct SGradeHeading<Trailing: View>: View {
    let title: String, note: String
    let sImage: NSImage
    let lit: Bool
    /// 说明那句是「正在……」：后面跟一个小转圈
    let busy: Bool
    let trailing: Trailing
    init(_ title: String, note: String, sImage: NSImage = SGradeCardView.sGold, lit: Bool = true, busy: Bool = false, @ViewBuilder trailing: () -> Trailing) {
        self.title = title; self.note = note; self.sImage = sImage; self.lit = lit; self.busy = busy; self.trailing = trailing()
    }
    private typealias G = SGradeCardView
    var body: some View {
        HStack(spacing: LauncherTheme.Space.medium) {   // S 挂在左边、对着标题加说明上下居中；说明和标题的字对齐
            Image(nsImage: sImage).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: SGradeHeadingMetrics.mark, height: SGradeHeadingMetrics.mark)
                .shadow(color: G.gold.opacity(lit ? 0.5 : 0.18), radius: lit ? 10 : 4).saturation(lit ? 1 : 0.55)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                HStack(spacing: LauncherTheme.Space.small) {
                    Text(title).font(LauncherTheme.TypeStyle.panelTitle).foregroundStyle(LauncherPalette.goldSheen).lineLimit(1).layoutPriority(1)
                    LauncherBadge.beta(G.gold, border: G.gold.opacity(0.55))
                    Spacer(minLength: LauncherTheme.Space.medium)
                    trailing
                }
                .frame(height: 22)
                if !note.isEmpty {
                    HStack(spacing: LauncherTheme.Space.small) {
                        Text(LauncherCopy.note(note)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                        if busy { LauncherSpinner(size: 10, color: G.gold) }
                    }
                }
            }
        }
    }
}

/// 金卡标题下的金色细线
struct SGradeLine: View {
    private typealias G = SGradeCardView
    var body: some View {
        Rectangle().fill(LinearGradient(colors: [G.goldHi.opacity(0.7), G.gold.opacity(0.35), G.rose.opacity(0.25)], startPoint: .leading, endPoint: .trailing))
            .frame(height: 1).accessibilityHidden(true)
    }
}

/// 启动设置里的「S 级优化」一组（社区补丁 + 金手指，11-13 维护者：各界面入口与样式统一一次）：同出包页卡片一套金色——
///   金色毛玻璃 S、香槟金到玫瑰金的标题与描边、一句崩溃兜底的说明；下面的行照常（CardRow / 开关），只是放在金色描边的卡里
struct SGradeGroupCard<Content: View>: View {
    let title: String
    let note: String
    let content: Content
    /// 金色 S（缺省读 App 资源；单测传仓库里的原图）
    var sImage: NSImage = SGradeCardView.sGold
    init(_ title: String, note: String, sImage: NSImage = SGradeCardView.sGold, @ViewBuilder _ content: () -> Content) { self.title = title; self.note = note; self.sImage = sImage; self.content = content() }
    typealias G = SGradeCardView
    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            SGradeHeading(title, note: note, sImage: sImage) { EmptyView() }
            SGradeLine()
            VStack(spacing: 0) { content }.launcherList()
                .padding(.vertical, -LauncherTheme.Space.medium)   // 首尾两行自己的上下内距不叠在卡片的内边上
                .padding(.leading, SGradeHeadingMetrics.indent)
        }
        .padding(.horizontal, LauncherTheme.Space.xLarge).padding(.vertical, LauncherTheme.Space.large)
        .sgradeSurface()
        .accessibilityElement(children: .contain).accessibilityIdentifier("launch.sgrade")
    }
}

/// S 级金卡最上面的一行（满屏 / 帧率解锁，复用现有开关）：
///   副标题一句写现在用的是什么（SGradeStateText.rowNote）；右边是开关，自动关的换成「重新打开」，真用不了置灰
struct SGradeTopRow<Trailing: View>: View {
    let title: String
    let note: String
    var dim = false
    let trailing: Trailing
    init(_ title: String, note: String, dim: Bool = false, @ViewBuilder trailing: () -> Trailing) {
        self.title = title; self.note = note; self.dim = dim; self.trailing = trailing()
    }
    var body: some View {
        HStack(spacing: LauncherTheme.Space.section) {
            SGradeRowText(title: title, note: LauncherCopy.note(note))
            trailing.launcherRowControls()
        }
        .launcherRow()
        .opacity(dim ? 0.55 : 1)
    }
}

/// 金卡一行左边的字：组标题已经有 S 和金色，行里不再重复，和普通设置行同一种样子
private struct SGradeRowText: View {
    let title: String, note: String
    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
            Text(title).font(LauncherTheme.TypeStyle.section)
            if !note.isEmpty { Text(note).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// S 级优化组里的一行开关（社区补丁一份 / 金手指一条）
struct SGradeToggle: Identifiable {
    let id: String
    let label: String
    let detail: String
    let on: Bool
    var enabled = true
}

/// S 级优化组里的金手指、社区补丁两行：只写开了几条，点进去是子弹窗（LaunchCheatSheet），卡片不随条数变长
struct SGradeSettingsRows: View {
    let patchesTitle: String, patches: [SGradeToggle]
    let cheatsTitle: String, cheatsNote: String, cheats: [SGradeToggle]
    let importTitle: String
    var busy = false
    var onImport: () -> Void = {}
    var onOpen: (LaunchLayer) -> Void = { _ in }
    var summary: (Int, Int) -> String = { on, all in "已开 \(on) · 共 \(all)" }

    var body: some View {
        VStack(spacing: 0) {
            if cheats.isEmpty {   // 一条都没有：直接给「导入」
                SGradeTopRow(cheatsTitle, note: cheatsNote) {
                    Button(importTitle, icon: "square.and.arrow.down") { onImport() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("launch.cheats.import").disabled(busy)
                }
            } else { opener(cheatsTitle, cheats, .cheats) }
            if !patches.isEmpty {
                CardDivider()
                opener(patchesTitle, patches, .patches)
            }
        }
    }

    private func opener(_ title: String, _ list: [SGradeToggle], _ layer: LaunchLayer) -> some View {
        Button { onOpen(layer) } label: {
            CardRow(title, detail: summary(list.filter(\.on).count, list.count), open: false) { EmptyView() }.contentShape(Rectangle())
        }
        .controllerButtonStyle(.launcherSteady).controllerRingRadius(LauncherTheme.Focus.rowRadius, outset: -3).controllerID("launch.open." + layer.rawValue)
    }
}
