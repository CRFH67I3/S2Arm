// Derived from NX2Apple LauncherView+Library.swift (908e4e84, MIT; see ../../UPSTREAM.md).
// S2Arm: the Home layout lives in LauncherView+Home; this file keeps library status,
// management actions and file drops shared with that layout.
import AppKit
import Darwin
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

extension LauncherView {
    var libraryPage: some View {
        GeometryReader { geometry in
            if model.games.isEmpty && !model.libraryLoaded {
                loadingLibrary
            } else if model.showsWelcome {
                emptyLibrary
            } else {
                homeLibrary(size: geometry.size)
            }
        }
    }

    /// 第一次读游戏库还没回来：只显示「正在读取」，不先闪「还没有游戏」（11-07 界面验收）。
    var loadingLibrary: some View {
        VStack(spacing: 16) {
            LauncherSpinner(size: 32)
            Text(loc.t("s2arm.library.loading")).font(LauncherTheme.TypeStyle.body).launcherProcessing()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 游戏库还是空的：欢迎页兼环境检查（11-08 维护者），有游戏后回到游戏库。
    var emptyLibrary: some View {
        WelcomeView(model: model)
    }

    func cardTargeted(_ id: String) -> Binding<Bool> {
        Binding(get: { dropCard == id }, set: { dropCard = $0 ? id : (dropCard == id ? nil : dropCard) })
    }
    static let gameFileTypes: Set<String> = ["nsp", "xci", "nsz", "xcz", "nup"]   // 同后端 pack/jobs/library.py SOURCE_SUFFIXES（#611：漏了 Switch 2 的 .nup，拖到卡片上会被当成存档）
    func dropOnCard(_ urls: [URL], game: GameSummary) {
        guard let first = urls.first else { return }
        let ext = first.pathExtension.lowercased()
        if urls.count == 1, ext == "keys" { model.importKeys(first); return }
        if urls.contains(where: { Self.gameFileTypes.contains($0.pathExtension.lowercased()) }) { model.importGames(urls, partialResults: true); return }
        openSaves(game.id, file: first)
    }
    /// 储存空间，停在存档分页
    func openSaves(_ id: String, file: URL? = nil) { saveDrop = file; spaceTab = .saves; spaceFor = id }

    /// 显示的是上次的列表（刷新失败）：标明是上次的、说原因、给重试。后台正常刷新时只在顶栏转轻菊花，避免首屏横幅占位导致封面排下移再上跳。
    @ViewBuilder var staleToast: some View {
        if let error = model.staleLibraryError, !model.staleHidden {
            let title = loc.t("s2arm.notice.library.failed"), reason = loc.backend(error)
            ToastLayout(title: title, reason: reason, note: loc.t("s2arm.notice.library.note"),
                        close: ToastCloseButton(label: txt("notice.close"), id: "library.stale.close") { model.staleHidden = true }) {
                ToastIcon("xmark", LauncherPalette.danger)
            } below: {
                ToastCopyButton(text: title + "\n" + reason)
                Button(txt("library.stale.retry"), icon: "arrow.clockwise") { model.refresh() }.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).accessibilityIdentifier("library.stale.retry")
                if model.libraryOffline {   // 游戏库离线：直接打开选库面板（同设置里「选择游戏库」），选了就换库、照常读新库
                    Button(loc.t("s2arm.notice.library.folder"), icon: "folder") { if let url = LibraryPanel.choose(loc) { model.changeLibrary(to: url) } }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).accessibilityIdentifier("library.stale.chooseFolder")
                }
            }
            .toastCard()
        }
    }

    func moreMenu(_ game: GameSummary) -> some View {
        MoreMenu(model: model, game: game) { moreFor = nil; menuAction($0, game) }
            .controllerBackAction("home.more.close") { moreFor = nil }
            .environmentObject(loc)
    }

    /// 游戏卡片右键菜单：各项都来自 model.cardMenuRows（0.7.3，离屏核对图 CardMenuPreview 用同一份），这里只接动作
    @ViewBuilder func cardMenu(_ game: GameSummary) -> some View {
        ForEach(model.cardMenuRows(game)) { row in
            switch row.kind {
            case .item(let danger):
                Button(role: danger ? .destructive : nil) { menuAction(row.id, game) } label: { Label(row.title.text(loc), systemImage: row.symbol) }
            case .divider:
                Divider()
            }
        }
    }

    /// 右键菜单和「⋯」共用
    private func menuAction(_ id: String, _ game: GameSummary) {
        if model.menuMustWait(id, game) { return }   // 先说在等谁，不让玩家选完位置 / 确认完才知道做不了
        switch id {
        case "relink": relinkGame(game)
        case "play": model.play(game, uiLanguage: uiLanguage)
        case "export": model.exportFor = game.id
        case "launchSettings": displayFor = game.id
        case "saves": openSaves(game.id)
        case "input": inputFor = game.id
        case "results": model.openTasks(kind: .export, gameID: game.id)
        case "appleTV": model.deviceExport = DeviceExportRequest(kind: .appleTV, gameID: game.id)
        case "freeSpace": spaceTab = .game; spaceFor = game.id
        case "diag": model.diagUploadFor = game.id   // 上传给开发者；上传没成在弹窗里退回导出
        case "remove": removeFor = game
        case "reveal": model.reveal(game)
        case "move": moveGame(game)
        case "clearCache": clearFor = game
        case "delete": model.openDelete(game)
        default: break
        }
    }

    func moveGame(_ game: GameSummary) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = BackendText.launcherText("export.location.choose", language: uiLanguage)
        if LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url { model.moveGame(game, to: url) }
    }

    func relinkGame(_ game: GameSummary) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = txt("library.missing.pick")
        if LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url { model.relinkGame(game, folder: url) }
    }

    /// 卡片和大图上的可用状态。设备签名的到期时间在设备操作区显示。
    func statusLine(_ game: GameSummary) -> (text: String, color: Color) {
        if model.playHolds(game.id) { return (loc.t("s2arm.library.running"), LauncherTheme.Colors.text) }   // 「运行中」按游戏槽判
        if model.queuedDeletes[game.id] != nil { return (loc.t("s2arm.notice.delete.queued"), LauncherTheme.Colors.text) }   // 出包时点了删：等出完就删
        if model.mainJobs.contains(where: { $0.gameID == game.id }) { return (loc.t("s2arm.job.running"), LauncherTheme.Colors.text) }   // 主槽或按款作业槽在动它
        if model.exportQueued(game.id) {   // 写清楚在等哪一款；说不出名字时只写「排队中」
            guard let ahead = model.exportQueueAhead(game.id) else { return (txt("export.status.queued"), LauncherTheme.Colors.text) }
            return (loc.t("home.queue.after").replacingOccurrences(of: "{0}", with: ahead), LauncherTheme.Colors.text)
        }
        // 存放位置（游戏库结构 v3）：移动硬盘没插 → 灰色「未连接」，插回来自动恢复；文件夹没了 → 红字，点卡片重新指定或移除
        // 未连接给具体路径（同出包页下拉框）：卷名会重名（内置盘一律「系统盘」），看不出是哪个位置没连上
        if game.location.state == "offline" {
            let place = game.location.path.isEmpty ? game.location.volume : (game.location.path as NSString).abbreviatingWithTildeInPath
            return (txt("library.location.offline").replacingOccurrences(of: "{0}", with: place), LauncherPalette.unbuilt)
        }
        if game.location.state == "missing" { return (txt("library.location.missing"), LauncherPalette.danger) }
        var parts: [String] = []
        // 正在显示专门的签名状态时，那里已经写明推到了哪种设备。
        if game.iphoneInstalledAt != nil, model.freeSignDaysLeft(game) == nil {
            parts.append(txt("library.status.installedPaid").replacingOccurrences(of: "{0}", with: BackendText.deviceKind(game.iphoneInstallKind)))
        } else if game.iphoneReady, game.iphoneInstalledAt == nil {
            parts.append(txt("library.status.iphone"))
        }
        if game.playable { parts.append(loc.t("library.ready")) }
        if parts.isEmpty {
            if game.iphoneReady { return (txt("library.status.iphone"), LauncherPalette.ready) }
            if let built = Self.otherBuilds(game, loc) { return (built, LauncherPalette.ready) }
            return (loc.t("s2arm.library.notPrepared"), LauncherPalette.unbuilt)
        }
        return (parts.joined(separator: " · "), LauncherPalette.ready)
    }

    /// Mac、iPhone 版都没有、只出过 Apple TV / 安卓版：「Android 已出包」，写法同批量页；都没出过为 nil
    static func otherBuilds(_ game: GameSummary, _ loc: Localizer) -> String? {
        let built: [ExportPlatform] = (game.appleTvReady ? [.tvos] : []) + (game.androidReady ? [.android] : [])
        return built.isEmpty ? nil : loc.t("batch.packed").replacingOccurrences(of: "{0}", with: BatchExportView.names(built, loc))
    }

    /// 状态前面的线条图标；nil = 正在进行，画转圈
    private func statusSymbol(_ game: GameSummary) -> String? {
        if model.playHolds(game.id) || model.mainJobs.contains(where: { $0.gameID == game.id }) { return nil }
        if model.queuedDeletes[game.id] != nil || model.exportQueue.contains(where: { $0.game.id == game.id }) { return "clock" }
        switch game.location.state {
        case "offline": return "externaldrive"
        case "missing": return "xmark"
        default: return game.playable || game.iphoneReady || Self.otherBuilds(game, loc) != nil ? "checkmark" : "circle.dashed"
        }
    }

    func status(_ game: GameSummary, prominent: Bool = false) -> some View {
        let (text, color) = statusLine(game)
        return VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
            Group {
                if let symbol = statusSymbol(game) { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).foregroundStyle(color) } else { LauncherSpinner() }
            }
            .frame(width: LauncherTheme.IconSize.button, height: LauncherTheme.IconSize.button).accessibilityHidden(true)
            Text(prominent ? text.uppercased() : text)
                .font(prominent ? LauncherTheme.TypeStyle.captionStrong : LauncherTheme.TypeStyle.detail)
                .tracking(prominent ? 1.3 : 0)
                .launcherProcessing(statusSymbol(game) == nil && !model.playHolds(game.id), idle: color)
            if !game.display.isEmpty {
                Text("· " + game.display).font(prominent ? LauncherTheme.TypeStyle.detail : LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        // 导入时数据校验不过、照常导入的款（11-17）：选中时黄字说一句（卡片角标只有图标，手柄玩家看不到悬停说明）
        if game.integritySkipped {
            Label(loc.backend(LauncherView.integritySkippedNote), systemImage: "exclamationmark.triangle")
                .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning).launcherWrap()
        }
        // S 级优化升级没做完（上次中途退出了启动器）：一行说明，点了打开「S 级优化升级」页接着升（11-18 维护者）
        if game.sgradeIncomplete && !model.sgradeUpgrading(game.id) {
            Button { model.sgradeUpgradeOpen = true } label: {
                Label(txt("sgrade.upgrade.incomplete"), systemImage: "exclamationmark.arrow.circlepath")
                    .font(LauncherTheme.TypeStyle.caption).foregroundStyle(SGradeCardView.gold).launcherWrap()
            }
            .controllerButtonStyle(.plain).controllerID("sgrade.incomplete." + game.id)
        }
        }
        .accessibilityElement(children: .contain)
    }
}

/// A cover filling its frame (upstream ArtworkFill without the focus point: S2Arm covers have none).
struct CoverFill: View {
    let image: NSImage
    var body: some View {
        // 填满后溢出的部分 .clipped() 只裁显示、不裁点击区域：不限定的话，接近正方形的封面会把点击区域伸出框外，
        //   盖住上面的「返回游戏库」、旁边的卡片（11-09 维护者：丝之歌出包页返回点不了；AX 量到封面按钮高 236、看得见的只有 131）。
        //   用 Color.clear.overlay 代替 GeometryReader，避免卡片从小变大时 GeometryReader 尺寸一步到位跳过插值动画
        Color.clear
            .overlay {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
            }
            .clipped()
            .contentShape(Rectangle())
    }
}

/// Artwork I/O runs off the UI thread. A slow volume must not block selection or window layout.
/// Cache by path + target modification time; retry missing/invalid artwork when its file changes.
@MainActor final class CoverCache: ObservableObject {
    struct Loaded {
        let version: String
        let image: NSImage?
        var decoded = false
    }
    typealias Loader = (String, String?) -> Loaded
    private var images: [String: NSImage] = [:]
    private var versions: [String: String] = [:]
    private var pending: Set<String> = []
    private let loader: Loader
    @Published private var revision = 0

    init(loader: @escaping Loader = CoverCache.load) { self.loader = loader }

    func image(_ path: String?) -> NSImage? {
        guard let path else { return nil }
        if pending.insert(path).inserted {
            let previous = versions[path], loader = loader
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = loader(path, previous)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pending.remove(path)
                    guard self.versions[path] != result.version else { return }
                    self.versions[path] = result.version
                    self.images[path] = result.image
                    if result.decoded { LauncherWork.count(.artworkDecode) }
                    self.revision &+= 1
                }
            }
        }
        return images[path]
    }

    nonisolated private static func load(_ path: String, _ previous: String?) -> Loaded {
        // Only the target timestamp is needed, not Foundation's extra extended-attribute queries.
        var metadata = stat()
        guard path.withCString({ fstatat(AT_FDCWD, $0, &metadata, 0) }) == 0 else { return Loaded(version: "", image: nil) }
        let version = String(metadata.st_mtimespec.tv_sec) + "." + String(metadata.st_mtimespec.tv_nsec)
        guard version != previous else { return Loaded(version: version, image: nil) }
        // Read and decode here: NSImage(contentsOfFile:) defers both to main-thread drawing, which drops frames when a cover first fades in.
        let data = try? Data(contentsOf: URL(fileURLWithPath: path))
        let image = data.flatMap(Self.decoded) ?? data.flatMap(NSImage.init(data:))
        return Loaded(version: version, image: image, decoded: true)
    }
}

private extension CoverCache {
    nonisolated static func decoded(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
              let size = NSImage(data: data)?.size,
              let picture = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let image = NSImage(size: size), bitmap = NSBitmapImageRep(cgImage: picture)
        bitmap.size = size
        image.addRepresentation(bitmap)
        return image
    }
}

/// 游戏卡片的拖放落点：拖着文件经过时封面描虚线，放下交给 perform（LauncherView.dropOnCard）。
struct CardDrop: ViewModifier {
    let targeted: Binding<Bool>
    let artwork: CGFloat
    let perform: ([URL]) -> Void
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if targeted.wrappedValue {
                    RoundedRectangle(cornerRadius: LauncherTheme.Radius.large).strokeBorder(LauncherPalette.cream, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .frame(height: artwork).allowsHitTesting(false)
                }
            }
            .onDrop(of: [UTType.fileURL], isTargeted: targeted) { providers in
                LauncherView.fileURLs(providers, perform)
                return true
            }
    }
}

/// 「⋯」选单的一行（首页的和单款游戏的共用）：鼠标指到整行亮起
/// 首页「⋯」菜单：占用空间 + 这款能做的事。动作和右键菜单同一处分派（LauncherView.menuAction）
struct MoreMenu: View {
    @ObservedObject var model: S2ArmLauncherModel
    let game: GameSummary
    let act: (String) -> Void
    @EnvironmentObject var loc: Localizer
    @Environment(\.launcherPopoverRoom) private var room

    private func txt(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }

    var body: some View {
        LauncherFadingScroll { list }.frame(width: 260).frame(maxHeight: room)
            .font(LauncherTheme.TypeStyle.detail).preferredColorScheme(.dark)
    }

    @ViewBuilder private var list: some View {
        let reachable = S2ArmLauncherModel.reachable(game)
        // 出包、启动设置、移动等和右键菜单同一处定（cardMenuRows）：用不了的两边都不放
        let card = Dictionary(uniqueKeysWithValues: model.cardMenuRows(game).map { ($0.id, $0) })
        VStack(alignment: .leading, spacing: 2) {
            if game.sizes.measured {   // 没统计过就整块不放：全是「-」没有用。只写总计，明细在释放空间里
                HStack(spacing: LauncherTheme.Space.small) {
                    Text(txt("library.sizes.title")).foregroundStyle(LauncherTheme.Colors.secondary)
                    Spacer(minLength: LauncherTheme.Space.small)
                    Text(FreeSpaceView.size(GameSizesList.total(game.sizes))).monospacedDigit()
                }
                .font(LauncherTheme.TypeStyle.captionStrong).padding(.horizontal, 12).padding(.vertical, 6).accessibilityElement(children: .combine)
                menuLine
            }
            let results = model.tasks.contains { $0.kind == .export && $0.gameID == game.id }
            cardRow(card["relink"])
            if results {   // 这款上次出包 / 装机 / 导出的结果页（原首页圆钮）
                row("results", txt("library.hero.results"), "list.bullet.rectangle")
            }
            // 出包页（其它平台 / 重新出包）：首页那颗胶囊收进这里。还没出过包的款也给：主按钮被别的事占着时，这里仍能进出包页
            cardRow(card["export"])
            if game.appleTvReady, reachable {   // #1429：出好 Apple TV 包的款，游戏库里也有「装到 Apple TV」（原先只在出包页 / 出包结果页，离开就找不到）
                row("appleTV", loc.t("home.menu.appleTV"), "appletv")
            }
            if results || card["relink"] != nil || card["export"] != nil { menuLine }
            cardRow(card["launchSettings"])
            cardRow(card["saves"])
            cardRow(card["input"])
            menuLine
            cardRow(card["reveal"])
            cardRow(card["move"])
            if reachable { row("freeSpace", loc.t("s2arm.action.freeSpace"), "externaldrive") }
            cardRow(card["clearCache"])
            row("diag", txt("game.diag"), "exclamationmark.bubble")
            menuLine
            if game.iphoneInstalledAt != nil {
                row("remove", txt("install.remove"), "trash", danger: true).disabled(model.phoneQueued(game.id))
            }
            cardRow(card["delete"])
        }
        .padding(8)
    }

    @ViewBuilder private func cardRow(_ r: CardMenuRow?) -> some View {
        if let r, case .item(let danger) = r.kind { row(r.id, r.title.text(loc), r.symbol, danger: danger) }
    }

    private var menuLine: some View {
        Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1).padding(.vertical, LauncherTheme.Space.xSmall).accessibilityHidden(true)
    }

    private func row(_ id: String, _ title: String, _ symbol: String, danger: Bool = false) -> some View {
        Button { act(id) } label: { MoreMenuRowLabel(title: title, symbol: symbol, danger: danger) }
            .buttonStyle(.plain)
            .controllerControl(activate: { act(id) }).controllerID("more." + id)
            .controllerRingRadius(LauncherTheme.Focus.rowRadius)
    }
}

struct MoreMenuRowLabel: View {
    let title: String
    let symbol: String
    var danger = false
    @State private var hovered = false

    var body: some View {
        // 图标放固定宽度的框里、和文字按中线对齐：Label 的图标宽度跟着符号走，各行文字起点会错开（11-09 维护者截图）
        HStack(alignment: .center, spacing: 8) {
            Group {
                if symbol == "appletv" { AppleTVGlyph(width: 20) } else { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.button, weight: .medium)) }
            }
            .frame(width: 20, height: 20, alignment: .center)
            Text(title).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
        .background(hovered ? LauncherTheme.Colors.hover : .clear, in: RoundedRectangle(cornerRadius: LauncherTheme.Radius.small))
        .contentShape(Rectangle())
        .foregroundStyle(danger ? LauncherPalette.danger : Color.primary)
        .onHover { hovered = $0 }
    }
}

/// 写着百分比的按钮文字：数字等宽，按两位数留好位置，百分比怎么跳按钮都不伸缩
struct HeroPercentLabel: View {
    let title: String, widest: String, symbol: String
    var body: some View {
        Label {
            Text(widest).hidden().accessibilityHidden(true).overlay(alignment: .leading) { Text(title).fixedSize() }.monospacedDigit()
        } icon: { Image(systemName: symbol) }
    }
}

/// 详情区「更新」按钮（0.6.4）：没做过 iPhone 版不出；做过、没有原因 → 灰色不可点「无需更新」；有原因 → 主色「更新这款」。
///   点了不二次确认、按钮当场变进度（不只标题栏）；同款正在出包 / 推送 / 在玩时置灰（作业层同一款不并行做）
struct HeroUpdateButton: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let game: GameSummary
    private func txt(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }

    @ViewBuilder var body: some View {
        let state = model.updateButton(game)
        let run = model.gameUpdate(game)
        if state != .hidden {
            if let run, run.running {
                let p = run.progress.overall ?? run.progress.fraction, title = txt("update.hint.running")
                Button {} label: {
                    HeroPercentLabel(title: title + (p.map { " \(Int(($0 * 100).rounded(.down)))%" } ?? ""), widest: title + " 88%", symbol: "arrow.triangle.2.circlepath").launcherProcessing()
                }
                .controllerButtonStyle(ConsolePillButtonStyle()).disabled(true)
                .controllerID("hero.update").accessibilityIdentifier("hero.update.running")
            } else if model.rebuildInsteadOfUpdate(game) {   // 更新弄不完、只有整款重出有用：同一个位置换成「重新出包」，不并排放两颗
                Button { model.repackWholeGame(game) } label: { HeroFitLabel(title: txt("update.repackButton"), symbol: "shippingbox", dot: true) }
                    .controllerButtonStyle(ConsolePillButtonStyle()).layoutPriority(1).accessibilityLabel(txt("update.repackButton"))
                    .disabled(model.entryBlockKey(game) != nil)
                    .blockHint(model.entryBlockKey(game).map(txt))
                    .controllerID("hero.update").accessibilityIdentifier("update.repackButton." + game.id)
                    .modifier(LauncherFocusTooltip(text: model.entryBlockKey(game) == nil ? HeroUpdateHint.reasons(model, game, txt) : "", id: "hero.update"))
            } else if case .update = state {
                // 0.7.3：窄窗 / 长译文放不下整句收成图标（同「导出…」），不截成半句；让位优先于「导出…」（layoutPriority 1）
                Button { model.updateGame(game) } label: { HeroFitLabel(title: txt("update.hint.button.short"), symbol: "arrow.triangle.2.circlepath", dot: true) }
                    .controllerButtonStyle(ConsolePillButtonStyle()).layoutPriority(1).accessibilityLabel(txt("update.hint.button"))
                    .disabled(model.entryBlockKey(game) != nil)
                    .blockHint(model.entryBlockKey(game).map(txt))   // 0.7.3：灰时悬停说为什么（在玩 / 在出这款 / 在推这款）
                    .controllerID("hero.update").accessibilityIdentifier("hero.update")
                    .modifier(LauncherFocusTooltip(text: model.entryBlockKey(game) == nil ? txt("update.hint.button") + "\n" + HeroUpdateHint.reasons(model, game, txt) : "", id: "hero.update"))   // 按钮上是短名 / 图标，先说全名再说原因
            }   // 没有要更新的就不放按钮
        }
    }

}

/// 按钮下的几行：橙色 = 为什么建议更新（对不上几样写几行）；黄色 = 刚做完的这次没做齐的几项（作业层 update_incomplete 原句）；红色 = 没做成的原因
struct HeroUpdateLines: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let game: GameSummary
    private func txt(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }

    /// 选这款的原件（同添加游戏收的格式；文件夹 = 解包好的游戏）
    private func pickSource() {
        let panel = NSOpenPanel()
        panel.message = txt("update.relink.pick")
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        if LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url { model.relinkSource(game, source: url) }
    }

    @ViewBuilder var body: some View {
        let run = model.gameUpdate(game)
        let failure = run.flatMap { $0.running ? nil : $0.failure }
        // 更新只改电脑上这份：这款装到过设备的，做完说一句手机上那份要再导一次（不然玩家以为手机上已经是新的）
        let sendAgain = run.map { !$0.running && $0.failure == nil } == true && game.iphoneInstalledAt != nil
        let incomplete = model.updateIncompleteLines(game)
        if game.iphoneReady, !incomplete.isEmpty || failure != nil || sendAgain || run?.relinkSource == true || run?.relinked == true || run?.running == true {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                // 正在更新：当前这一段的计数、速度、还剩多久（重编着色器库一段可能几小时，只看整单百分比分不出卡没卡；11-21）
                if let run, run.running, run.progress.total != nil {
                    let p = run.progress
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        let count = p.countText.isEmpty ? nil : p.countText + (p.unit == "MB" ? " MB" : "")
                        let parts = [p.stage.isEmpty ? nil : loc.backend(p.stage), count, p.rateText.isEmpty ? nil : p.rateText, p.clock(at: timeline.date, left: loc.t("prog.eta"))]
                        Text(parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(LauncherTheme.TypeStyle.caption).monospacedDigit().foregroundStyle(LauncherTheme.Colors.text).lineLimit(1)
                    }
                    .accessibilityIdentifier("update.progress." + game.id)
                }
                ForEach(incomplete, id: \.self) { line in
                    Label(LauncherCopy.note(loc.backend(line)), systemImage: "exclamationmark.triangle")
                        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning).launcherWrap()
                }
                if let run, !run.running, run.relinked {
                    Label(LauncherCopy.note(txt("update.relink.done")), systemImage: "checkmark")
                        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                }
                // #1961：原料和原件都不在 → 就在黄字下补原件（选错了作业层拒、不改记录）；找回后给建议重新出包，不自动排
                if let run, !run.running, run.relinkSource {
                    Button(txt(run.relinking ? "update.relink.checking" : "update.relink"), icon: "folder") { pickSource() }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true)).disabled(run.relinking).padding(.top, LauncherTheme.Space.xSmall)
                        .accessibilityIdentifier("update.relink." + game.id)
                }
                if sendAgain {
                    Label(LauncherCopy.note(txt("update.hint.sendAgain")), systemImage: "iphone.and.arrow.forward")
                        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                }
                if let failure {
                    Text(txt("update.hint.failed").replacingOccurrences(of: "{0}", with: loc.backend(failure)))
                        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.danger).launcherWrap()
                }
            }
            .labelStyle(LauncherLabelStyle(iconSize: LauncherTheme.IconSize.small))
            .launcherArtShadow()
            .accessibilityElement(children: .contain).accessibilityIdentifier("update.lines." + game.id)
        }
    }
}

/// 整句放得下就带字，放不下（窄窗、法语这类长译文）只留图标，不截成半句（同游戏卡「导出…」fitLabel；说明在悬停 / 读屏里）
/// 这一排只有最前面的主按钮用奶油底；要更新的款在按钮右上角点一个橙点（updateDot），不再多一颗奶油色按钮抢主次
struct HeroFitLabel: View {
    let title: String
    var symbol: String?   // nil = 安卓机器人（系统图标里没有）
    var dot = false
    var body: some View {
        ViewThatFits(in: .horizontal) {
            Label { Text(title) } icon: { icon }.lineLimit(1).fixedSize()
            icon.heroIconOnly()
        }
    }

    private var icon: some View {
        Group {
            if let symbol { Image(systemName: symbol) } else { AndroidGlyph() }
        }
        .modifier(StatusDot(on: dot))
    }
}

/// 状态点（黄 = 有更新，红 = 没走成，绿 = 做完）：在图标右上角，图标挖空一圈让按钮的底色透出来；按钮带字 / 只剩图标时位置都一样
struct StatusDot: ViewModifier {
    let on: Bool
    var color = LauncherPalette.warning
    func body(content: Content) -> some View {
        if on {
            content
                .overlay(alignment: .topTrailing) { Circle().frame(width: 10, height: 10).offset(x: 5, y: -5).blendMode(.destinationOut) }
                .compositingGroup()
                .overlay(alignment: .topTrailing) { Circle().fill(color).frame(width: 6, height: 6).offset(x: 3, y: -3).accessibilityHidden(true) }
        } else { content }
    }
}

/// 状态行后面的短提示：不更新手机上就打不开的用黄色三角，只是有改进的用次要色 ⓘ；完整原因停上去才看
struct HeroUpdateHint: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let game: GameSummary

    /// 有几个原因写几行；要整款重出时只写那一句（重出一次，几样一起解决）
    @MainActor static func reasons(_ model: S2ArmLauncherModel, _ game: GameSummary, _ txt: (String) -> String) -> String {
        if model.rebuildInsteadOfUpdate(game) { return LauncherCopy.note(txt(model.repackNoteKey(game))) }
        let keys = model.updateReasons(game).compactMap(S2ArmLauncherModel.updateReasonKey).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }   // libGen / shaderMiss 同着色器那句：只写一次
        return keys.sorted { $0 == breaking && $1 != breaking }.map { LauncherCopy.note(txt($0)) }.joined(separator: "\n")
    }
    private static let breaking = "update.hint.reason.hostAbi"

    var body: some View {
        let rebuild = model.rebuildInsteadOfUpdate(game)
        if case .update = model.updateButton(game), model.gameUpdate(game)?.running != true {
            let must = rebuild ? model.repackNoteKey(game).hasSuffix("hostAbi") : model.updateReasons(game).contains("hostAbi")
            HStack(spacing: LauncherTheme.Space.medium) {
                Rectangle().fill(LauncherTheme.Colors.border).frame(width: 1, height: LauncherTheme.Space.medium).accessibilityHidden(true)
                Label(loc.t("home.hint." + (rebuild ? "rebuild" : "update") + (must ? ".must" : "")), systemImage: must ? "exclamationmark.triangle" : "info.circle")
                    .font(LauncherTheme.TypeStyle.detail).labelStyle(LauncherLabelStyle(iconSize: LauncherTheme.IconSize.small, spacing: 6))
                    .foregroundStyle(must ? LauncherPalette.warning : LauncherTheme.Colors.secondary)
                    .launcherTooltip(Self.reasons(model, game) { BackendText.launcherText($0, language: loc.lang.sharedCode) }, placement: .above, note: true)
            }
            .fixedSize().accessibilityElement(children: .combine).accessibilityIdentifier("hero.updateHint")
        }
    }
}

extension View {
    /// 收成图标时和旁边的圆钮同宽：胶囊两边各有留白，凑满一个正圆
    func heroIconOnly() -> some View {
        let spec = LauncherTheme.buttonSpec(.hero)
        return frame(width: spec.height - spec.horizontalPadding * 2)
    }
}

/// 安卓机器人的头：半圆 + 两根天线，眼睛镂空；颜色跟着按钮文字
struct AndroidGlyph: View {
    var body: some View {
        ZStack {
            Path { p in
                p.move(to: CGPoint(x: 1, y: 14))
                p.addArc(center: CGPoint(x: 11, y: 14), radius: 10, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                p.closeSubpath()
                for x in [6.6, 15.4] { p.addEllipse(in: CGRect(x: x - 1.15, y: 8.6, width: 2.3, height: 2.3)) }
            }.fill(style: FillStyle(eoFill: true))
            Path { p in
                for side in [-1.0, 1.0] {
                    p.move(to: CGPoint(x: 11 + side * 5, y: 5.6)); p.addLine(to: CGPoint(x: 11 + side * 7.2, y: 1.6))
                }
            }.stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
        .offset(x: -1.5, y: -1.4)   // 图形画在 x 1…21、y 0.8…14，挪回外框正中
        .frame(width: 19, height: 12)
    }
}

/// 详情区安卓那一格（0.7.3，androidEntry）：和「导出…」同一排、固定一个位置，出过包前后只换文字和状态、不跳行；放不下只留安卓图标——
///   没出过 → 「出安卓包」；出过、catalog android.update 有项 → 「Android」带橙点；空 → 「Android」；Beta 和整句状态在悬停和读屏里；
///   安卓出包关着 → 不出。点了都走 exportAndroid（点下时现读手机列表，连着唯一一台就接着推）；同款被占着时置灰，悬停说原因（entryBlockKey）
struct HeroAndroidButton: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let game: GameSummary
    private func txt(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }

    /// 三种状态都能点、都开导出弹窗：「已是最新」只说这台 Mac 上的包，手机可以再换一台传
    @ViewBuilder var body: some View {
        let android = "Android"
        switch model.androidEntry(game) {
        case .firstPack:
            entry(txt("exportgame.android.start"), tip: loc.t("home.android.tip.new"), id: "hero.androidFirstPack")
        case .update(let codes):
            entry(android, tip: S2ArmLauncherModel.androidStaleCode(codes).map { loc.t("home.android.tip." + $0) } ?? txt("update.hint.button"), dot: true, id: "hero.androidUpdate")
        case .upToDate:
            entry(android, tip: loc.t("home.android.tip.latest"), id: "hero.androidUpdate.upToDate")
        case .hidden:
            EmptyView()
        }
    }

    private func entry(_ title: String, tip state: String, dot: Bool = false, id: String) -> some View {
        let tip = "Beta · " + state   // Beta 只写在提示里，按钮留短
        let block = model.entryBlockKey(game, queue: true, androidCheck: true)
        return Button { model.deviceExport = DeviceExportRequest(kind: .android, gameID: game.id) } label: { HeroFitLabel(title: title, dot: dot) }
            .controllerButtonStyle(ConsolePillButtonStyle())
            .disabled(block != nil).blockHint(block.map(txt)).modifier(LauncherFocusTooltip(text: block == nil ? tip : "", id: "hero.android")).accessibilityLabel(title + " · " + tip)
            .controllerID("hero.android").accessibilityIdentifier(id)
    }
}
