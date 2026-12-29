// S2Arm（不是上游文件）：游戏库还是空的时候的欢迎页，同时就是环境检查（11-08 维护者：不做卡片引导，玩家照着做就行）。
// 准备这台 Mac → 添加游戏 → 放入密钥（只有 NSP / XCI 要）；三步都做完后可一键出包，随时能进游戏库。
// 右边一块面板，标题旁选 Apple 或 Android：第 1 步按它显示（Android 版不用另外装工具），一键出包也按它勾平台。
// 每步左边是编号（做完换成勾）、标题、一句现在的状态，按钮靠右。第 1 步展开是苹果工具（AppleToolRow），第 2 步展开是这次选的游戏。
// 工具来自 preflight 作业（model.checks），文案在共享规格 launcher.items（welcome.*）。
// 回到 App 自动重查；还没装 Xcode 时每 5 秒看一眼，装好了 Metal / iOS 组件那两行自动亮起。
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct WelcomeView: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer

    private enum Step: Int { case mac, games, keys }

    /// 玩家自己点过展开 / 收合才有值；nil = 缺 Xcode、Metal 时展开，准备好就收合
    @State var toolsOpen: Bool?
    @State var gamesOpen = false

    private var language: String { loc.lang.sharedCode }
    private func w(_ id: String) -> String { BackendText.launcherText("welcome." + id, language: language) }

    /// 长介绍句里的设备名窄窗时不拆到两行（同 Windows WelcomePage.KeepTogether，两端同一张词表）：词里的空格换成不断行空格，
    ///   相邻两个非 ASCII 字之间插 U+2060（WORD JOINER，零宽、不画）——中日文本来逐字可断，「安卓手机」会断成「安卓 / 手机」
    static let deviceTerms = ["iPhone / iPad", "安卓手机", "安卓手機", "安卓", "Android スマホ", "Android phones", "Android phone",
                              "téléphones Android", "téléphone Android", "teléfonos Android", "teléfono Android"]
    static func keepTogether(_ text: String) -> String {
        deviceTerms.reduce(text) { out, term in
            var glued = ""
            for c in term {
                if c == " " { glued.append("\u{00A0}"); continue }
                if let last = glued.last, last != "\u{00A0}", !last.isASCII, !c.isASCII { glued.append("\u{2060}") }
                glued.append(c)
            }
            return out.replacingOccurrences(of: term, with: glued)
        }
    }
    private func check(_ id: String) -> ToolCheck? { model.checks.first { $0.id == id } }

    private var android: Bool { model.welcomeAndroid && model.androidEnabled }
    private var macDone: Bool { Self.macDone(model.checks, android: android) }
    /// 第 1 步打勾：这一页要的都齐了。只管显示，不挡后面的步骤
    static func macDone(_ checks: [ToolCheck], android: Bool) -> Bool {
        otherFailing(checks).isEmpty && (android || (!checks.isEmpty && !lacksBuildTools(checks)))
    }
    /// 还缺 Xcode 或 Metal
    private static func lacksBuildTools(_ checks: [ToolCheck]) -> Bool {
        AppleTool.all(checks, language: "en").contains { !$0.isOK && S2ArmLauncherModel.appleBuildTools.contains($0.id) }
    }
    private var keysReady: Bool { model.keysReady == true && !model.keysRejected }
    private var gameCount: Int { model.welcomeGames.count + model.welcomePending.count }
    /// 这次选的里面，几款要密钥才读得了
    private var lockedCount: Int { model.welcomeGames.filter(\.needsKeys).count + model.welcomePending.filter(\.needsKeys).count }
    private var keysSettled: Bool { keysReady || (gameCount > 0 && lockedCount == 0) }
    /// 第 2 步打勾：这次选了，或者库里本来就有
    private var gamesDone: Bool { gameCount > 0 || !model.games.isEmpty }
    private var current: Step { !macDone ? .mac : !gamesDone ? .games : .keys }
    private func isDone(_ s: Step) -> Bool {
        switch s { case .mac: return macDone; case .games: return gamesDone; case .keys: return keysSettled }
    }
    private var xcodeNotInstalled: Bool { check("xcode")?.action == "appStoreXcode" && check("xcode")?.ok == false }

    /// 游戏库放的位置（云盘、硬盘格式）在设置「存放位置」那一行提醒，不算这几步
    private static let elsewhere = AppleTool.checkIDs.union(["library_location", "library_disk"])
    /// 苹果工具以外还没过的项（系统版本等）：不常见，照后端原话列出，不藏。
    private var otherFailing: [ToolCheck] { Self.otherFailing(model.checks) }
    private static func otherFailing(_ checks: [ToolCheck]) -> [ToolCheck] {
        checks.filter { !$0.ok && !elsewhere.contains($0.id) && ($0.required(for: "prepare") || $0.required(for: "ipa")) }
    }

    var body: some View {
        VStack(spacing: 0) {
            page
            Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1)
            footer
        }
        .appleLoginSheet(model, host: "welcome")
        .onDisappear { if model.appleLoginHost == "welcome" { model.closeAppleLogin() } }
        .onChange(of: lacksBuildTools) { _ in toolsOpen = nil }   // 装好了自动收合
    }

    private var page: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 1000 {
                HStack(spacing: 0) {
                    LauncherFadingScroll { intro.padding(LauncherTheme.Metrics.libraryInset) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // 窗口矮时面板的边框仍然完整，内容在面板里滚
                    LauncherFadingScroll { checklist(low: false).padding(LauncherTheme.Space.page) }
                        .launcherPanel()
                        .padding(.vertical, LauncherTheme.Space.section).padding(.trailing, LauncherTheme.Metrics.libraryInset)
                        .frame(width: min(620, geometry.size.width * 0.52)).frame(maxHeight: .infinity)
                }
            } else {
                let low = geometry.size.height < 480   // 又窄又矮：标题区收紧，一打开就看得到步骤
                LauncherFadingScroll {
                    VStack(alignment: .leading, spacing: low ? LauncherTheme.Space.xLarge : LauncherTheme.Space.page) {
                        if low { lowIntro } else { intro }
                        checklist(low: low).padding(low ? LauncherTheme.Space.section : LauncherTheme.Space.page).launcherPanel()
                    }
                    .padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.bottom, LauncherTheme.Metrics.libraryInset)
                    .padding(.top, low ? LauncherTheme.Space.section : LauncherTheme.Metrics.libraryInset)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.75), value: gameCount)
        .animation(.easeOut(duration: 0.28), value: current)
        .animation(.spring(response: 0.42, dampingFraction: 0.68), value: keysReady)
        .task(id: xcodeNotInstalled) {
            guard xcodeNotInstalled else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                let found = await Task.detached { XcodeLocator.detect() != nil }.value
                if found && !Task.isCancelled { model.checkEnvironment(); return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !model.busy { model.checkEnvironment() }
        }
    }

    /// 「还没有游戏库」是新玩家的常态（放密钥时自动建），不算错误。
    private var visibleLibraryError: String? {
        model.libraryError == LibraryProvider.noLibraryMessage ? nil : model.libraryError
    }

    /// Apple / Android 两页；没开放 Android 时不出现。Beta 不写在分页上（太长），切过去后标在内容里
    @ViewBuilder private var platforms: some View {
        if model.androidEnabled {
            LauncherSegmented(options: [("apple", "Apple"), ("android", "Android")], selection: android ? "android" : "apple",
                              idPrefix: "welcome.platform.", capsule: true) { model.welcomeAndroid = $0 == "android" }
                .fixedSize()
        }
    }

    /// 面板标题：开始使用 + 平台，下面一格一步的进度条和做完几步
    private var checklistHeader: some View {
        let all: [Step] = [.mac, .games, .keys], done = all.filter(isDone).count
        return VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            HStack(spacing: LauncherTheme.Space.large) {
                Text(loc.t("s2arm.welcome.steps")).font(LauncherTheme.TypeStyle.title).lineLimit(1).accessibilityAddTraits(.isHeader)
                if android { LauncherBadge.beta() }
                Spacer(minLength: 0)
                platforms
            }
            HStack(spacing: LauncherTheme.Space.large) {
                HStack(spacing: LauncherTheme.Space.small) {
                    ForEach(all, id: \.self) { Capsule(style: .circular).fill(isDone($0) ? LauncherPalette.ready : LauncherTheme.Colors.border).frame(height: 4) }
                }
                .accessibilityHidden(true)
                Text(loc.t("s2arm.welcome.progress").replacingOccurrences(of: "{0}", with: "\(done)").replacingOccurrences(of: "{1}", with: "\(all.count)"))
                    .font(LauncherTheme.TypeStyle.detail).monospacedDigit().foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).fixedSize()
            }
        }
        .padding(.bottom, LauncherTheme.Space.xSmall)
    }

    /// `low`：又窄又矮，不放标题和进度，只留平台，先让步骤露出来
    private func checklist(low: Bool) -> some View {
        VStack(alignment: .leading, spacing: low ? LauncherTheme.Space.large : LauncherTheme.Space.section) {
            if low { HStack(spacing: LauncherTheme.Space.large) { platforms; if android { LauncherBadge.beta() } } } else { checklistHeader }
            VStack(alignment: .leading, spacing: 0) {
                step(.mac, title: macTitle, detail: macDetail, open: tools.isEmpty ? nil : showsTools, toggle: { toolsOpen = !showsTools }) {
                    if model.checks.isEmpty, !android { LauncherSpinner() }
                } below: {
                    if !otherFailing.isEmpty { rows(otherFailing) { otherRow($0) } }
                    if showsTools { toolList }
                }
                step(.games, title: gamesTitle, detail: gamesDetail, open: gameCount == 0 ? nil : gamesOpen, toggle: { gamesOpen.toggle() }) {
                    // Xcode 下载很久：不是当前步骤也能先把游戏选了
                    actionButton(w("step.games.action"), symbol: "plus", primary: current == .games, enabled: true) { model.openAddGames() }.controllerID("welcome.addGames")
                } below: {
                    if gamesOpen, gameCount > 0 { gameList }
                }
                step(.keys, title: w("step.keys.title"), detail: keysDetail, last: true) {
                    actionButton(loc.t(keysReady ? "s2arm.welcome.keysChange" : "s2arm.welcome.keysAction"), symbol: "key", primary: current == .keys && !keysSettled, enabled: !model.busy) { model.showKeys = true }
                        .controllerID("welcome.keys")
                } below: { EmptyView() }
            }
            if let error = model.actionError(for: nil) ?? model.environmentError ?? visibleLibraryError {
                Text(loc.backend(error)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger)
                    .launcherWrap().padding(.leading, Self.stepIndent)
            }
        }
    }

    // ---- 底栏：出口 ----

    private var footer: some View {
        let export = macDone && !model.welcomeGames.isEmpty && keysSettled
        return HStack(spacing: LauncherTheme.Space.small) {
            Text(loc.t("s2arm.welcome.footer"))
                .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
            Spacer(minLength: LauncherTheme.Space.section)
            // 每个状态都在：没放密钥、还没有游戏也能先进去看；三步都做完时让「一键出包」当主按钮
            let library = Button { model.openLibrary() } label: { Label(loc.t("library.enter"), systemImage: "square.grid.2x2") }
            Group {
                if export { library.controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)) }
                else { library.controllerButtonStyle(LauncherPrimaryButtonStyle(prominent: true)).keyboardShortcut(.defaultAction) }
            }
            .controllerID("welcome.library")
            if export {
                Button { model.oneClickExport() } label: { Label(w("oneclick"), systemImage: "shippingbox") }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle(prominent: true)).controllerID("welcome.oneclick")
                    .keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger).disabled(model.busy)
                    .transition(.opacity)
            }
        }
        .frame(minHeight: LauncherTheme.Metrics.prominentControlHeight)
        .launcherPageFooter()
    }

    // ---- 左：这是什么 ----

    private var intro: some View {
        VStack(alignment: .leading, spacing: 0) {
            WelcomeDevices().padding(.bottom, LauncherTheme.Space.page)
            ViewThatFits(in: .horizontal) {   // 放得下用大标题；窗口窄时小一档，照文案的断行，不折成四行
                titleLines(LauncherTheme.TypeStyle.display).fixedSize()
                titleLines(LauncherTheme.TypeStyle.hero).fixedSize()
                titleLines(LauncherTheme.TypeStyle.page).fixedSize()
                titleLines(LauncherTheme.TypeStyle.title)
            }
            lead.lineSpacing(LauncherTheme.Space.xSmall).padding(.top, LauncherTheme.Space.xLarge)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 大字按行摆，行距比字体自带的收一点
    private func titleLines(_ font: Font) -> some View {
        VStack(alignment: .leading, spacing: -LauncherTheme.Space.xSmall) {
            ForEach(Array(w("title").components(separatedBy: "\n").enumerated()), id: \.offset) { Text($0.element).font(font).launcherWrap() }
        }
        .accessibilityElement(children: .combine)
    }

    /// 两句各占一行；放不下时各自折行
    private var lead: some View {
        Text(Self.keepTogether(loc.t("s2arm.welcome.lead"))).launcherWrap().frame(maxWidth: 520, alignment: .leading)
            .font(LauncherTheme.TypeStyle.lead).foregroundStyle(LauncherTheme.Colors.secondary)
    }

    /// 最小窗口：标题小一级、不照断行，图缩小放到右边
    private var lowIntro: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            HStack(alignment: .top, spacing: LauncherTheme.Space.section) {
                Text(Self.twoLines(w("title"))).font(LauncherTheme.TypeStyle.title).launcherWrap()
                    .frame(maxWidth: .infinity, alignment: .leading)
                WelcomeDevices(width: WelcomeDevices.compactWidth)
            }
            Text(loc.t("s2arm.welcome.lead.short")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
        }
    }

    /// 只留文案里的第一处断行，后面的接成一行：前一个字是半角时补一个空格，中文、日文直接相连
    static func twoLines(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        return lines[0] + "\n" + lines.dropFirst().reduce("") { $0.isEmpty ? $1 : $0 + ($0.last?.isASCII == true ? " " : "") + $1 }
    }

    // ---- 右：三步 ----

    private static let stepIndent = LauncherTheme.Metrics.stepMark + LauncherTheme.Space.medium   // 下面的按钮和报错跟步骤标题左对齐

    /// 一步：标题 + 一句状态在左，按钮在右、和这两行字居中对齐；`open` 有值时整行可点开合，箭头在最右；below 是展开的内容
    private func step<Action: View, Below: View>(_ s: Step, title: String, detail: String, last: Bool = false, open: Bool? = nil, toggle: @escaping () -> Void = {},
                                                 @ViewBuilder action: () -> Action, @ViewBuilder below: () -> Below) -> some View {
        let done = isDone(s)
        let flip = { withAnimation(.easeInOut(duration: 0.18)) { toggle() } }
        let head = HStack(spacing: LauncherTheme.Space.large) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                HStack(spacing: LauncherTheme.Space.small) {
                    Text(title).font(LauncherTheme.TypeStyle.panelTitle)
                        .foregroundStyle(LauncherTheme.Colors.text)
                    if s == .keys { LauncherInfoTip(text: keysTip.text, id: "welcome.keys.info", content: keysTip) }
                }
                .frame(minHeight: LauncherTheme.Metrics.stepMark)
                Text(detail).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: LauncherTheme.Space.medium) {
                action()
                if let open {   // 手柄停在箭头上按 A 开合；鼠标点整行
                    Button(action: flip) { LauncherDisclosureArrow(open: open).contentShape(Rectangle()) }
                        .controllerButtonStyle(.plain).controllerRingRadius(LauncherTheme.Radius.small, outset: 6)
                        .controllerID(s == .mac ? "welcome.tools" : "welcome.games").accessibilityLabel(title)
                }
            }
        }
        return LauncherStep(s.rawValue + 1, state: done ? .done : s == current ? .current : .pending, last: last,
                            gap: s == .games && open == true ? LauncherTheme.Space.xLarge : LauncherTheme.Space.page) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                if open == nil { head } else { head.contentShape(Rectangle()).onTapGesture(perform: flip).launcherHandCursor() }
                below()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // ---- 第 1 步：苹果工具 ----

    private var macTitle: String { w(macDone ? "step.mac.done" : "step.mac.title") }

    private var macDetail: String {
        if !otherFailing.isEmpty { return loc.t("s2arm.welcome.mac.fix").replacingOccurrences(of: "{0}", with: "\(otherFailing.count)") }
        if android { return loc.t("s2arm.welcome.mac.android") }
        if model.checks.isEmpty { return w("step.mac.checking") }
        if lacksBuildTools { return loc.t(missingTools.contains { $0.id == "xcode" } ? "s2arm.welcome.mac.tools" : "s2arm.welcome.mac.metal") }
        if missingTools.isEmpty { return w("step.mac.doneDetail") }
        return loc.t(missingTools.count == 1 ? "s2arm.welcome.mac.phone.one" : "s2arm.welcome.mac.phone.many").replacingOccurrences(of: "{0}", with: "\(missingTools.count)")
    }

    /// Android 页不用装；还在检查时也没有可列的
    private var tools: [AppleTool] { android || model.checks.isEmpty ? [] : AppleTool.all(model.checks, language: language) }
    private var missingTools: [AppleTool] { tools.filter { !$0.isOK } }
    /// 缺 Xcode / Metal：Mac 版也出不了；只缺后两项时只差 iPhone
    private var lacksBuildTools: Bool { !android && !model.checks.isEmpty && Self.lacksBuildTools(model.checks) }
    private var showsTools: Bool { !tools.isEmpty && (toolsOpen ?? lacksBuildTools) }

    private var toolList: some View {
        let first = tools.first { !$0.isOK && !$0.isWaiting }?.id
        return VStack(spacing: LauncherTheme.Space.medium) {
            ForEach(tools) { tool in
                CardDivider(full: true)
                AppleToolRow(model: model, tool: tool, primary: tool.id == first)
            }
        }
    }

    // ---- 第 2 步：这次选的游戏 ----

    private struct Picked: Identifiable { let id: String, name: String, detail: String, drop: () -> Void }
    private var picked: [Picked] {
        func size(_ bytes: Int64) -> String? { bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : nil }
        func line(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " · ") }
        let needs = loc.t("s2arm.welcome.games.locked"), folder = loc.t("s2arm.welcome.games.folder")
        return model.welcomeGames.map { game in
            Picked(id: game.id, name: game.name, detail: line(game.packages.map(\.fileType).first { !$0.isEmpty } ?? folder, size(game.totalBytes), game.needsKeys && !keysReady ? needs : nil)) { model.dropWelcomeGame(game.id) }
        } + model.welcomePending.map { file in   // 读不到名字，先写文件名
            Picked(id: file.url.path, name: file.url.lastPathComponent, detail: line(file.folder ? folder : file.url.pathExtension.uppercased(), size(file.bytes), file.needsKeys ? needs : nil)) { model.dropPendingGame(file.url) }
        }
    }

    private var gamesTitle: String {
        gameCount == 0 ? w("step.games.title") : loc.t(gameCount == 1 ? "s2arm.welcome.games.one" : "s2arm.welcome.games.many").replacingOccurrences(of: "{0}", with: "\(gameCount)")
    }

    private var gamesDetail: String {
        if gameCount == 0 { return loc.t("s2arm.welcome.gamesWhat") }
        if gamesOpen { return loc.t("s2arm.welcome.games.together") }
        return picked.prefix(3).map(\.name).joined(separator: loc.t("s2arm.punct.list")) + (gameCount > 3 ? "…" : "")
    }

    private static let gameRow: CGFloat = 59
    /// 最多露出 5 款，其余在清单里滚
    private var gameList: some View {
        let list = LazyVStack(spacing: 0) {
            ForEach(picked) { game in
                CardDivider(full: true)
                HStack(spacing: LauncherTheme.Space.medium) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(game.name).font(LauncherTheme.TypeStyle.section).lineLimit(1).truncationMode(.middle).launcherTooltip(game.name)
                        Text(game.detail).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button { withAnimation(.easeInOut(duration: 0.18)) { game.drop() } } label: {
                        Image(systemName: "xmark").font(.system(size: LauncherTheme.IconSize.small, weight: .medium)).foregroundStyle(LauncherTheme.Colors.secondary)
                            .frame(width: LauncherTheme.Metrics.stepMark, height: LauncherTheme.Metrics.stepMark).contentShape(Rectangle())
                    }
                    .controllerButtonStyle(.plain).controllerRingRadius(LauncherTheme.Radius.small).controllerID("welcome.drop." + game.id)
                    .accessibilityLabel(loc.t("s2arm.welcome.games.drop").replacingOccurrences(of: "{0}", with: game.name))
                    .launcherTooltip(loc.t("s2arm.welcome.games.dropHelp")).disabled(model.busy).padding(.trailing, -6)   // 点按范围比图标大，图标贴着右缘
                }
                .frame(height: Self.gameRow - 1)
            }
        }
        return Group {
            if gameCount > 5 { LauncherScroll { list.launcherScrollContent() }.launcherScrollGutter().frame(height: 5 * Self.gameRow) } else { list }
        }
    }

    // ---- 第 3 步：密钥 ----

    private var keysDetail: String {
        if keysReady { return loc.t("s2arm.welcome.keysLocal") }
        if gameCount == 0 { return loc.t("s2arm.welcome.keysOptional") }
        if lockedCount == 0 { return loc.t("s2arm.welcome.keysSkipped") }
        return loc.t(lockedCount == 1 ? "s2arm.welcome.keysMissing.one" : "s2arm.welcome.keysMissing.many").replacingOccurrences(of: "{0}", with: "\(lockedCount)")
    }

    private var keysTip: LauncherTipContent {
        func k(_ id: String) -> String { loc.t("s2arm.welcome.keysTip." + id) }
        return LauncherTipContent(title: k("title"), foot: k("foot"), rows: ["use", "from", "kept"].map { (k($0), k($0 + ".value")) })
    }

    /// 几行之间一条细线，上下各 12；最后一行下面不留空，和面板的留白不叠加
    private func rows<Item: Identifiable, Row: View>(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        VStack(spacing: LauncherTheme.Space.medium) {
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id { Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1) }
            }
        }
    }

    @ViewBuilder private func otherRow(_ c: ToolCheck) -> some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: LauncherTheme.IconSize.row, weight: .light)).foregroundStyle(LauncherPalette.danger).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(loc.backend(c.name)).font(LauncherTheme.TypeStyle.section)
                Text(loc.backend(c.message)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
            }
            Spacer(minLength: 12)
            repairButton(c, primary: false)
        }
    }

    @ViewBuilder private func repairButton(_ c: ToolCheck, primary: Bool) -> some View {
        if let action = c.action, let title = model.repairTitle(c, loc) {
            actionButton(title, symbol: action.hasPrefix("download") || action.hasPrefix("install") ? "arrow.down.to.line" : "arrow.up.forward.app", primary: primary, enabled: model.canRepair(c)) {
                // 换游戏库要选目录，选目录面板在环境检查页
                if model.provider.environment.repairStep(for: action) == .chooseLibrary { model.showEnvironment = true } else { model.repair(c) }
            }
        }
    }

    /// 步骤右边的按钮。主色只给底栏，这里一律次要样式；primary = 当前步骤那颗，手柄提交键归它
    private func actionButton(_ title: String, symbol: String, primary: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) { Label(title, systemImage: symbol).fixedSize() }
        return Group {
            if primary {
                button.controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true, size: .compact)).controllerShortcut(.rightTrigger, focused: true)
            } else {
                button.controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true, size: .compact))
            }
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.5)
    }
}
