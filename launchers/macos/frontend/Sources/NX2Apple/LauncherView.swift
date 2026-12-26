// Derived from NX2Apple frontend/Sources/NX2Apple/LauncherView.swift (908e4e84, MIT; see ../../UPSTREAM.md).
// S2Arm changes: one page, the Library (the Builds and Settings pages, engine sync banner, artwork editor, Manage menu, console mode
// are not taken); the state is S2ArmLauncherModel (adapter services) instead of LauncherStores; while a game runs
// the library gives way to JobSessionView (the launch job's events and Stop), and Back returns to the library. Second cut: the top bar
// adds Add games (open panel, or drop files on the window → import job) and the environment check (EnvironmentView); the options
// sheet is joined by the install-to-iPhone sheet (InstallView); any job (prepare, install, import) runs in JobSessionView. Export
// (11-07): a game's Export opens ExportView in place of the library (platforms, options, start), and an export runs in
// ExportSessionView (platform queue, steps, time left, per-platform results); the free-up-space sheet (FreeSpaceView) and
// change library (JobSessionView, setup job) sit beside them.
// Switch 2 Pro: the top bar adds the controller button and popover (Switch2ProConnectionPopover), and the library starts the
//   controller connection on appear when the user enabled it (NS2LauncherController).
// Console Home: selected banners fill the window behind the titlebar; toolbar actions use compact, labeled icons.
// Headings: brand and version share a baseline, reserving the native titlebar actions' measured width.
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct LauncherView: View {
    @ObservedObject var model: S2ArmLauncherModel
    @ObservedObject var home: HomeLibraryState
    @ObservedObject var navigation: LauncherPadNavigation
    @EnvironmentObject var loc: Localizer
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @StateObject var padFocus = PadFocus()
    @StateObject var covers = CoverCache()
    @State var updatePopupIsFeature = false
    @State var installFor: String?
    /// 正在问要不要把这台手机上的 S2Arm 装回上一版（设备号）
    @State var restoreAsk: String?
    @State var spaceFor: String?
    @State var moreFor: String?
    @State var saveFor: String?
    /// 拖到卡片上的存档：随存档窗口一起打开、先检查（SaveManageSheet.source）
    @State var saveDrop: URL?
    /// 拖动经过的那张卡片（描边提示）
    @State var dropCard: String?
    @State var displayFor: String?
    @State var inputFor: String?
    @State var deleteFor: GameSummary?
    @State var clearFor: GameSummary?   // 清除缓存：先说清会连带清掉什么
    @State var removeFor: GameSummary?   // 从 iPhone 删除：先问
    /// 「找不到游戏文件」的那款（点了卡片）：重新指定文件夹 / 从游戏库移除
    @State var missingFor: GameSummary?
    @State private var showController = false
    @State private var dropTargeted = false
    @State private var showMessages = false
    @State private var noticeTucked: String?   // 自己收起的公告 id：这次打开不再弹
    @State private var noticeHovered = false
    static var noticeSeconds = 10.0
    @State private var toastSince = Date.distantPast   // 右上那叠提示上次变化的时间
    @State private var updateErrorDismissed = false   // 更新失败 toast 按 × 关掉；状态一变（重试 / 再失败）就重置
    @State private var titlebarActionsWidth: CGFloat = 0
    @State private var barWidth: CGFloat = 1440   // 顶栏多宽：决定胶囊写字还是收成圆图标
    @State var showHomeSearch = false
    @State var showHomeMore = false
    @State private var returnToInstallFromEnv: String?
    @State private var returnToDisplayFromInput: String?
    @State private var returnToEnvFromSpace = false
    let brand: String

    init(model: S2ArmLauncherModel, brand: String) {
        self.model = model; self.brand = brand
        self.home = model.home; self.navigation = model.gamepad
    }

    /// What the host's own messages use: the launch job takes zh-Hans or en.
    var uiLanguage: String { loc.lang.sharedCode }

    @State private var fullScreen = false

    /// 换游戏库的两种确认：云盘同步目录、已有别的文件的文件夹
    private var libraryConfirmKey: String { model.libraryConfirm?.code == "library_folder_not_empty" ? "s2arm.library.foreign" : "s2arm.library.cloud" }

    var body: some View {
        let art = HomeBackdrop.art(backdropGame, covers)
        LauncherGlow.current = art
        return presentedContent
            .environment(\.padControls, navigation)
            .environment(\.launcherGlowArt, art)
            .controllerButtonStyle(DefaultButtonStyle())
            .toggleStyle(PadToggleStyle(SwitchToggleStyle()))
    }

    private var presentedContent: some View {
        VStack(spacing: 0) {
            topBar
            if !homeVisible { Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1) }
            if model.batchShown {
                BatchExportView(model: model, covers: covers, install: { model.openExportSheet($0) }, freeSpace: { spaceFor = $0 }, uiLanguage: uiLanguage)
            } else if let result = model.viewingResult, let run = result.export {
                ExportSessionView(model: model, covers: covers, session: result, run: run, install: { model.openExportSheet($0) }, freeSpace: { spaceFor = $0 }, uiLanguage: uiLanguage)
            } else if let play = model.playSession, !model.playHidden {   // 一局（游戏槽）：盖在出包等主槽作业页上面，收起或关掉后露出下面那页
                PlaySessionView(model: model, covers: covers, session: play, uiLanguage: uiLanguage)
            } else if let session = model.session, let run = session.export, !model.sessionHidden {
                ExportSessionView(model: model, covers: covers, session: session, run: run, install: { model.openExportSheet($0) }, freeSpace: { spaceFor = $0 }, uiLanguage: uiLanguage)
            } else if let session = model.session, session.export == nil, !model.sessionHidden, !model.isInline(session) {
                JobSessionView(model: model, covers: covers, session: session)
            } else if let phone = model.phoneSession, phone.wholePage, !model.phoneHidden {   // 更新 iPhone 上的 S2Arm / 更新所选没走成（手机槽）：主槽没占着整页时整页显示
                JobSessionView(model: model, covers: covers, session: phone)
            } else if let id = model.exportFor, let game = model.games.first(where: { $0.id == id }) {
                ExportView(model: model, covers: covers, game: game)
            } else {
                libraryPage
                    .overlay {
                        if dropTargeted {
                            RoundedRectangle(cornerRadius: LauncherTheme.Radius.large).strokeBorder(LauncherTheme.Colors.focus, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                                .padding(16).allowsHitTesting(false)
                        }
                    }
                    .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
                        Self.fileURLs(providers) { urls in
                            // 拖进来的是 prod.keys 就当密钥放，别当游戏报错
                            if urls.count == 1, urls[0].pathExtension.lowercased() == "keys" { model.importKeys(urls[0]) } else { model.importGames(urls, partialResults: true) }
                        }
                        return true
                    }
            }
        }
        .overlay(alignment: .topTrailing) { toasts }
        .animation(.easeOut(duration: 0.2), value: model.updateState)
        .animation(.easeOut(duration: 0.2), value: model.checkError)
        .onChange(of: model.updateState) { _ in updateErrorDismissed = false }
        .onChange(of: showingPhonePage && model.dynamicFailed != nil) { if $0 { model.dynamicFailed = nil } }   // 失败页就在眼前：算看过
        .padScope("main", padFocus)
        .environmentObject(padFocus)
        .launcherDropdownHost()
        .ignoresSafeArea(.container, edges: .top)
        .background {
            if homeVisible {   // 清晰的封面只给首页；别的整页（手机作业也是）用柔光，字才看得清
                HomeBackdrop(game: homeSelected, covers: covers, fetching: model.fetchingArtwork).ignoresSafeArea()
            } else {
                LauncherWindowMaterial(); DriftingGlow.quiet.ignoresSafeArea()
            }
        }
        .background(LauncherWindowChrome())
        .background(LauncherPadHost(navigation: navigation, update: configurePadNavigation))
        .onReceive(model.controller.$deviceCount.dropFirst()) { _ in
            DispatchQueue.main.async { navigation.source.refreshPresentation() }
        }
        .launcherText()
        .preferredColorScheme(.dark)
        .tint(LauncherPalette.cream)
        .launcherSystemFocusRingHidden()
        .font(LauncherTheme.TypeStyle.detail)
        .labelStyle(LauncherLabelStyle())
        .frame(minWidth: 800, minHeight: 450)
        .onAppear { model.startup() }
        .sheet(isPresented: $model.sgradeUpgradeOpen) { SGradeUpgradeView(model: model).environmentObject(loc) }   // S 级优化升级（v0.4.0）
        .sheet(item: Binding(get: { installFor.map(OptionsTarget.init) }, set: { installFor = $0?.id })) { target in
            InstallView(model: model, gameID: target.id, onOpenSettings: { returnToInstallFromEnv = target.id }).environmentObject(loc)
        }
        .sheet(item: $model.exportSheet) { request in   // 导出确认页（签名 → 出法 → 设备多选 → 开始；开始后同一页看结果）
            ExportSheetView(model: model, request: request).environmentObject(loc)
        }
        .sheet(item: $model.deviceExport) { request in
            DeviceExportSheet(model: model, request: request).environmentObject(loc)
        }
        .onChange(of: model.spaceRequest) { id in if let id { spaceFor = id; model.spaceRequest = nil } }   // 设置页「磁盘空间」
        .onChange(of: model.displayRequest) { id in if let id { displayFor = id; model.displayRequest = nil } }   // 控制口打开启动设置
        .sheet(item: Binding(get: { spaceFor.map(OptionsTarget.init) }, set: {
            spaceFor = $0?.id
            if $0 == nil, returnToEnvFromSpace {
                returnToEnvFromSpace = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { model.showEnvironment = true }
            }
        })) { target in
            FreeSpaceView(model: model, entry: target.id).environmentObject(loc)
        }
        .sheet(item: Binding(get: { displayFor.map(OptionsTarget.init) }, set: { displayFor = $0?.id })) { target in
            LaunchSettingsSheet(model: model, gameID: target.id, openInput: {
                returnToDisplayFromInput = target.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { inputFor = target.id }
            }).environmentObject(loc)
        }
        .sheet(item: Binding(get: { saveFor.map(OptionsTarget.init) }, set: { saveFor = $0?.id; if $0 == nil { saveDrop = nil } })) { target in
            SaveManageSheet(model: model, gameID: target.id, source: saveDrop).environmentObject(loc)
        }
        .sheet(item: Binding(get: { inputFor.map(OptionsTarget.init) }, set: {
            inputFor = $0?.id
            if $0 == nil, let back = returnToDisplayFromInput {
                returnToDisplayFromInput = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { displayFor = back }
            }
        })) { target in
            InputSettingsSheet(model: model, gameID: target.id).environmentObject(loc)
        }
        .sheet(item: Binding(get: { model.diagUploadFor.map(OptionsTarget.init) }, set: { model.diagUploadFor = $0?.id })) { target in   // 上传给开发者（游戏库菜单 / 控制口）
            UploadDiagnosticsSheet(model: model, gameID: target.id.isEmpty ? nil : target.id, operations: nil, fallback: "") { model.diagUploadFor = nil }.environmentObject(loc)
        }
        .background(DownstreamPromptHost(model: model))   // 下游深度方案确认页（DownstreamConfirmSheet.swift）
        .background(CrashPromptHost(model: model))
        .background(PhoneRestoreHost(model: model, ask: $restoreAsk))   // 手机上的 S2Arm 装回上一版：确认框和进度弹窗
        .background(CloudConflictHost(model: model))   // iCloud 和这台 Mac 的存档都改过：选一份
        .background(PreviousSavePromptHost(model: model))   // 上一局读存档出事：开始前问要不要回到上一份存档；回过去后提示可以换回来       // 上次开着金手指 / 补丁时异常退出：已当场关掉，开局时通知关了哪几条
        .alert(txt("game.delete.title").replacingOccurrences(of: "{0}", with: deleteFor?.name ?? ""), isPresented: Binding(get: { deleteFor != nil }, set: { if !$0 { deleteFor = nil } })) {
            Button(txt("game.cancel"), role: .cancel) { deleteFor = nil }
            Button(txt("game.delete.confirm"), role: .destructive) { if let g = deleteFor { model.deleteGame(g) }; deleteFor = nil }
        } message: { Text(loc.t("home.delete.body") + (deleteFor?.onPhone == true ? "\n\n" + loc.t("home.delete.onPhone") : "")) }
        .alert(loc.t("home.clear.title").replacingOccurrences(of: "{0}", with: clearFor?.name ?? ""), isPresented: Binding(get: { clearFor != nil }, set: { if !$0 { clearFor = nil } }), presenting: clearFor) { game in
            Button(txt("game.cancel"), role: .cancel) {}
            Button(loc.t("home.clear.confirm"), role: .destructive) { model.clearCache(game) }
        } message: { _ in Text(loc.t("home.clear.body")) }
        .alert(txt("install.remove_title"), isPresented: Binding(get: { removeFor != nil }, set: { if !$0 { removeFor = nil } }), presenting: removeFor) { game in
            Button(txt("game.cancel"), role: .cancel) {}
            Button(txt("install.remove_confirm"), role: .destructive) { model.removeFromPhone(game) }
        } message: { _ in Text(txt("install.remove_body")) }
        .sheet(item: $missingFor) { game in
            MissingGameSheet(
                game: game,
                relink: { missingFor = nil; relinkGame(game) },
                forget: { missingFor = nil; model.forgetGame(game) },
                cancel: { missingFor = nil }
            )
            .environmentObject(loc)
        }
        // 换游戏库撞上认得出的风险（云盘同步目录 / 有别的文件的文件夹，S2ArmLauncherModel.libraryConfirmCodes）：讲清后果，玩家选「仍然继续」带上对应参数重来（v0.3.1）
        .alert(loc.t(libraryConfirmKey + ".title"), isPresented: Binding(get: { model.libraryConfirm != nil }, set: { if !$0 { model.libraryConfirm = nil } })) {
            Button(txt("install.drop_confirm")) { if let c = model.libraryConfirm { model.libraryConfirm = nil; model.changeLibrary(to: c.url, move: c.move, accept: c.accept) } }
            Button(txt("phone.drop.cancel"), role: .cancel) { model.declineLibraryConfirm() }
        } message: { Text(loc.t(libraryConfirmKey + ".body")) }
        .sheet(isPresented: $model.showAddGames) { ImportSheet(model: model, kind: .games).environmentObject(loc) }
        // 打开时最多一个更新弹窗（有新版 / 这版更新了什么），只给最新一期；关掉（含 Esc）= 这一版不再弹
        .sheet(isPresented: Binding(get: { isUpdatePopupPresented }, set: { if !$0, model.updatePopup != nil { model.closeUpdatePopup() } })) {
            if updatePopupIsFeature {   // 大版本首次打开的新功能大窗（docs/site/feature.json，updater.py feature_spotlight）
                FeatureSpotlightView(model: model, language: uiLanguage)
            } else {
                UpdatePopupView(model: model, language: uiLanguage).environmentObject(loc)
            }
        }
        // 关窗淡出时 updatePopup 已清空：沿用最后一次的种类，不在淡出时换成另一种弹窗
        .onReceive(model.$updatePopup) { if let next = $0 { updatePopupIsFeature = next["kind"] as? String == "feature" } }
        .alert(txt("update.gate.confirm.title"), isPresented: Binding(get: { model.updateGate != nil && model.updatePopup == nil }, set: { if !$0 { model.updateGate = nil } })) {
            // 认得出的风险说清后让玩家选（11-18 维护者）：默认焦点在「先不重启」，「仍然重启」照样换版
            Button(loc.t("update.gate.notNow"), role: .cancel) { model.updateGate = nil }.keyboardShortcut(.defaultAction)
            Button(txt("update.gate.confirm.restart"), role: .destructive) { model.restartToUpdate(confirmed: true) }
        } message: { Text(model.updateRestartImpactText(txt)) }
        .sheet(isPresented: Binding(get: { model.showKeys && !model.showEnvironment }, set: { model.showKeys = $0 })) {
            ImportSheet(model: model, kind: .keys).environmentObject(loc)
        }
        .sheet(item: $model.devCertChoice) { DevCertChooseSheet(model: model, choice: $0).environmentObject(loc) }   // 几张证书：这台第一次连上时问用哪张（#487）
        .sheet(isPresented: $model.showEnvironment) {
            EnvironmentView(model: model, onOpenSpace: { returnToEnvFromSpace = true }).environmentObject(loc)
        }
        .onChange(of: model.showEnvironment) { shown in
            if !shown, !returnToEnvFromSpace, let back = returnToInstallFromEnv {
                returnToInstallFromEnv = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { installFor = back }
            }
        }
    }

    /// 所有随时会出现 / 消失的提示都浮在右上、往下叠（首页让开搜索那排按钮）：不占版面，出现和收起都不挪动下面的内容（原先各占标题栏下一行，整页跟着跳，底色还漫进标题栏）
    private var toasts: some View {
        VStack(alignment: .trailing, spacing: 12) {
            announcementToast
            if showingHome { staleToast }
            if !showingPhonePage { phoneUpdateToast }
            sideJobToasts
            libraryNoticeToast
            updateErrorToast
        }
        // 能按 × 关的，点别处、按手柄 B 也关（规则只在 closeToasts 一处；公告例外：点别处不收，到时间自己收）。点别处那一下照样交给底下的按钮
        .background(ClickAwayDismissal(active: resultsClosable, onResign: false, inside: ToastRegion.holds) { closeToasts(click: true) })
        .background { if toastsClosable { Color.clear.controllerBackAction("notice.back") { closeToasts(click: false) }.controllerScope("notice") } }
        .onChange(of: toastState) { _ in toastSince = Date() }
        .padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.top, homeVisible ? 140 : 68)   // 标题栏 52；首页再加筛选那一排，和封面上缘齐平
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.82), value: toastState)
    }

    private var shownNotice: [String: Any]? {
        guard let notice = model.notice, noticeTucked == nil || notice["id"] as? String != noticeTucked else { return nil }
        return notice
    }
    private var updateFailed: Bool { if case .failed = model.updateState { return !updateErrorDismissed }; return false }
    private var noticeClosable: Bool { model.libraryNotice.map { $0.kind != .running && $0.kind != .queued } ?? false }
    private func closable(_ s: JobSession) -> Bool { if case .finished = s.phase { return !model.isInline(s) }; return false }

    /// 右上有没有能关的提示：正在做的（带进度、取消）和「显示的是上次的列表」是现状，不算
    private var toastsClosable: Bool { resultsClosable || shownNotice != nil }
    private var resultsClosable: Bool {
        noticeClosable || model.sideJobs.contains { closable($0.session) } || model.updatePopup == nil && (model.checkError != nil || updateFailed)
    }

    /// 点别处 / 手柄 B：把能关的都收起来。结果和错误是自己冒出来的，刚出现 1 秒内的点击多半不是冲它来的，不收；「在等谁」是刚点出来的，随时收。
    ///   公告点别处不收；到时间或按 B 收起只到下次打开，「消息」里仍是未读，按 × 才算看过
    private func closeToasts(click: Bool) {
        if model.libraryNotice?.kind == .waiting { model.libraryNotice = nil }
        guard !click || Date().timeIntervalSince(toastSince) > 1 else { return }
        if noticeClosable { model.libraryNotice = nil }
        for side in model.sideJobs where closable(side.session) { model.dismissSide(side.id) }
        if !click, let id = shownNotice?["id"] as? String { noticeTucked = id }
        if model.updatePopup == nil { model.checkError = nil; if updateFailed { updateErrorDismissed = true } }
    }

    /// 决定哪些卡片在场、各是什么状态的全部输入：一变就播滑入 / 滑出，其余卡片平顺让位（进度数字不算，免得一直在动）
    private var toastState: [AnyHashable] {
        var updateFailure = ""
        if case .failed(let code) = model.updateState { updateFailure = code }
        return [shownNotice == nil, showingHome, model.showingSnapshot, model.libraryError ?? "", model.phoneUpdatePercent == nil, showingPhonePage,
                model.sideJobs.map(\.id), model.libraryNotice.map { "\($0.kind)" + $0.key + $0.name } ?? "",
                model.checkError ?? "", updateFailure, updateErrorDismissed, model.updatePopup == nil]
    }

    /// 整页就是更新 iPhone 的进度（presentedContent 里排在它前面的页都没占着）：不再叠一张同样的进度卡片，免得盖住那页的「取消」
    private var showingPhonePage: Bool {
        guard let phone = model.phoneSession, phone.wholePage, !model.phoneHidden else { return false }
        let playing = model.playSession != nil && !model.playHidden
        let working = model.session.map { !model.sessionHidden && !model.isInline($0) } ?? false
        return !model.batchShown && model.viewingResult?.export == nil && !playing && !working
    }

    /// 眼前真的是首页，没有被手机作业的整页占着
    private var homeVisible: Bool { showingHome && !showingPhonePage }
    /// 顶栏要亮红点的那一单；失败页正开着就是在看，不用亮
    private var phoneFailed: JobSession? { showingPhonePage ? nil : model.dynamicFailed }

    /// 只有玩家发起更新后才显示进度。可用更新由顶栏的按钮提示。
    @ViewBuilder private var phoneUpdateToast: some View {
        if let percent = model.phoneUpdatePercent {
            HStack(spacing: 12) {
                LauncherSpinner(size: 18).frame(width: 24, height: 24)
                Text(txt("phone.update.banner.progress").replacingOccurrences(of: "{0}", with: "\(percent)"))
                    .font(LauncherTheme.TypeStyle.detailStrong).monospacedDigit()
                    .launcherWrap().launcherProcessing()
            }
            .toastCard()
            .accessibilityIdentifier("notice.phoneUpdate")
        }
    }

    /// 删除游戏 / 清除缓存的进行中与结果。
    @ViewBuilder private var libraryNoticeToast: some View {
        if let n = model.libraryNotice {
            let text = n.kind == .waiting ? waitTitle(n) : loc.t(n.key + "." + { switch n.kind { case .running: "running"; case .done: "done"; case .failed: "failed"; case .queued: "queued"; case .waiting: "title" } }())
                .replacingOccurrences(of: "{0}", with: n.name).replacingOccurrences(of: "{1}", with: loc.backend(n.detail))
            HStack(spacing: 12) {
                switch n.kind {
                case .running: LauncherSpinner(size: 18).frame(width: 24, height: 24)
                case .done: ToastIcon("checkmark", LauncherPalette.ready)
                case .failed: ToastIcon("xmark", LauncherPalette.danger)
                case .queued: ToastIcon("clock", LauncherTheme.Colors.text)
                case .waiting: ToastIcon("exclamationmark.triangle", LauncherPalette.warning)
                }
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Text(text).font(LauncherTheme.TypeStyle.detailStrong).launcherWrap().launcherProcessing(n.kind == .running)
                    if n.kind == .waiting { Text(loc.t(n.key + "." + n.action)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap() }
                }
                if n.kind == .queued {   // 排着等出完包再删：能取消（不删了）
                    Button(loc.t("s2arm.job.cancel")) { model.cancelQueuedDelete() }.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact))
                        .accessibilityIdentifier("notice.library.cancel")
                } else if n.kind != .running {
                    ToastCloseButton(label: txt("notice.close")) { model.libraryNotice = nil }
                        .accessibilityIdentifier("notice.library.close")
                }
            }
            .toastCard()
            .accessibilityIdentifier("notice.library")
            .task(id: n) {   // 提前关掉的不再清：马上又出一条一样的时会误清新的那条
                guard n.kind == .done || n.kind == .waiting, (try? await Task.sleep(for: .seconds(6))) != nil else { return }
                if model.libraryNotice == n { model.libraryNotice = nil }
            }
        }
    }

    /// 「示例赛车 正在出包」：哪一款、在做什么。换游戏库这类不带游戏名的作业只写在做什么
    private func waitTitle(_ n: S2ArmLauncherModel.LibraryNotice) -> String {
        let key = "s2arm.job.title." + n.detail, job = loc.t(key) == key ? loc.t("s2arm.job.running") : loc.t(key)
        return n.name.isEmpty ? job : loc.t(n.key + ".title").replacingOccurrences(of: "{0}", with: n.name).replacingOccurrences(of: "{1}", with: job)
    }

    /// 按款作业槽（主槽出包时同时跑的别的款的搬家；删除的进度与结果走上面那条提示）：每条一行，各自的阶段、进度、取消 / 关闭，互不覆盖
    @ViewBuilder private var sideJobToasts: some View {
        ForEach(model.sideJobs.filter { !model.isInline($0.session) }) { side in
            let s = side.session
            let running = s.phase == .running || s.phase == .stopping
            HStack(spacing: 12) {
                switch s.phase {
                case .running, .stopping: LauncherSpinner(size: 18).frame(width: 24, height: 24)
                case .finished(.completed): ToastIcon("checkmark", LauncherPalette.ready)
                case .finished: ToastIcon("xmark", LauncherPalette.danger)
                }
                Text(s.name + " · " + (running ? loc.t(s.phase == .stopping ? "s2arm.job.stopping" : s.kind == .moveGame ? "s2arm.job.running.moveGame" : s.kind == .delete ? "s2arm.job.running.delete" : "s2arm.job.running")
                                       : JobSessionView.text(loc, "s2arm.job.done." + s.kind.rawValue, fallback: "s2arm.job.done"))
                     + (s.message.isEmpty ? "" : " · " + loc.backend(s.message)))
                    .font(LauncherTheme.TypeStyle.detailStrong).lineLimit(2)
                if let f = s.progress.fraction, running { LauncherProgressBar(value: f).frame(width: 120) }
                if running {
                    Button(loc.t("s2arm.job.cancel")) { model.stopSide(side.id) }.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).disabled(s.phase == .stopping)
                } else {
                    ToastCloseButton(label: txt("notice.close")) { model.dismissSide(side.id) }
                }
            }
            .toastCard()
            .accessibilityIdentifier("side.job")
        }
    }

    static var displayVersion: String {
        let info = Bundle.main.infoDictionary
        if let shown = info?["S2ADisplayVersion"] as? String, !shown.isEmpty { return shown }
        return (info?["CFBundleShortVersionString"] as? String).map { "v" + $0 + "-dev" } ?? "dev"   // swift run 等不经 build_app 的开发构建
    }

    private var wordmark: some View {
        Image(nsImage: BrandArt.wordmark).resizable().interpolation(.high).frame(width: 108, height: 28)
    }
    // 界面作者署名；名字带作者主页链接，不加提示，当小彩蛋
    private var credit: some View {
        Text(Self.uiCredit).font(LauncherTheme.TypeStyle.micro).foregroundStyle(LauncherTheme.Colors.secondary).tint(LauncherTheme.Colors.secondary)
            .lineLimit(1).fixedSize().accessibilityIdentifier("topbar.credit")
    }
    private var version: some View {
        Text(verbatim: Self.displayVersion).font(LauncherTheme.TypeStyle.micro).monospacedDigit().foregroundStyle(.tertiary)
            .lineLimit(1).fixedSize().textSelection(.enabled).help(Self.displayVersion).accessibilityIdentifier("topbar.version")
    }
    /// 「UI by NX2Apple, SkyRiN & shenxianmq」：两位界面作者的名字各自链到主页，样式与正文一样（shenxianmq：11-17 首页 / 出包页 / 更新流程交互设计，#1498）。
    static let uiCredit: AttributedString = {
        var text = AttributedString("UI by NX2Apple, ")
        var skyrin = AttributedString("SkyRiN")
        skyrin.link = URL(string: "https://x.com/skyrin1008")
        text.append(skyrin)
        text.append(AttributedString(" & "))
        var shen = AttributedString("shenxianmq")
        shen.link = URL(string: "https://github.com/shenxianmq")
        text.append(shen)
        return text
    }()

    /// 非首页（出包页、批量出包、游玩/作业进度与结果页）的柔光取自正在处理的那款游戏；其余取首页选中的那款。
    private var backdropGame: GameSummary? {
        let id: String?
        if model.batchShown { id = model.batchSeed }
        else if let result = model.viewingResult, result.export != nil { id = result.gameID }
        else if let session = model.session, !model.sessionHidden, !model.isInline(session) { id = session.gameID }
        else if showingPhonePage { id = model.phoneSession?.gameID }
        else if let idExport = model.exportFor { id = idExport }
        else { id = nil }
        return id.flatMap { gid in model.games.first { $0.id == gid } } ?? homeSelected
    }

    private var topBar: some View {
        topBarRow.onChange(of: model.showInstallFor) { id in if let id { installFor = id; model.showInstallFor = nil } }
            .appleLoginSheet(model, host: "main")   // 主窗口上没有别的弹层时（欢迎页、手机总控台的失败页）从这里弹登录面板
    }   // 控制口 /show install（单独一层：挂在 body 长链上编译器类型检查超时）

    private static let titlebarID = "s2arm.titlebar"
    private var topBarRow: some View {
        HStack(spacing: 12) {
            // 点品牌字标回欢迎页（社区贡献者补丁 #2）
            HStack(alignment: .center, spacing: LauncherTheme.Space.medium) {
                Button { installFor = nil; model.goToLibrary(); model.welcomeHome = true } label: {
                    // 字标 957×247，左边 247×247 是 S 图标：右侧按钮太宽（法语窄窗口）时只留图标，不被挤到红绿灯上
                    ViewThatFits(in: .horizontal) {
                        wordmark
                        wordmark.frame(width: 28, alignment: .leading).clipped()
                    }
                }
                .controllerButtonStyle(.plain).controllerID("top.brand").accessibilityLabel(brand).layoutPriority(1)
                // 窄窗口先收版本号、再收署名，不压右侧按钮
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: LauncherTheme.Space.medium) { credit; version }
                    credit
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, fullScreen ? LauncherTheme.Metrics.libraryInset : LauncherTheme.Metrics.trafficLights).padding(.trailing, max(24, titlebarActionsWidth + LauncherTheme.Space.medium))
        .frame(height: 52)   // = a unified toolbar's title bar: the system centres the traffic lights in it, so they share this bar's midline
        .background(TitlebarDoubleClick())
        .background { GeometryReader { g in Color.clear.onAppear { barWidth = g.size.width }.onChange(of: g.size.width) { barWidth = $0 } } }
        // 全屏时没有红绿灯，字标回到和下面内容同一条左缘
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { if ($0.object as? NSWindow)?.toolbar?.identifier == Self.titlebarID { fullScreen = true } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { if ($0.object as? NSWindow)?.toolbar?.identifier == Self.titlebarID { fullScreen = false } }
        .background(UnifiedTitlebar(actions: topActions, actionsWidth: $titlebarActionsWidth))
    }

    /// 顶栏右侧的按钮放进标题栏本身：工具栏盖在窗口内容上，内容里的按钮收不到真实点击（11-08 维护者）。
    private var topActions: some View {
        let pills = topPills, collapsed = pillsCollapsed
        let restartIsCapsule = restartReady && !collapsed
        return HStack(spacing: 8) {
                if model.loading { LauncherSpinner() }
                ForEach(pills) { TopPillButton(pill: $0, collapsed: collapsed) }
                PhoneUpdateButton(model: model, language: uiLanguage, title: loc.t("s2arm.pill.phoneUpdate"), collapsed: collapsed)
                if restartIsCapsule { updateButton }
                if collapsed, !pills.isEmpty || PhoneUpdateButton.shows(model) { Rectangle().fill(LauncherTheme.Colors.borderStrong).frame(width: 1, height: 18).accessibilityHidden(true) }
                HStack(spacing: 4) {   // 圆图标都在这一组，排在最右；上面的胶囊一件作业一颗
                    // 手机作业没走成：手机图标 + 红点，点它看原因（原因页正开着时不出）
                    if consoleEnabled, model.dynamicJob == nil, let failed = phoneFailed {
                        let what = loc.t("s2arm.phoneFailed." + failed.kind.rawValue)
                        Button { installFor = nil; model.openPhoneFailure() } label: { Image(systemName: "iphone").modifier(StatusDot(on: true, color: LauncherPalette.danger)) }
                            .controllerButtonStyle(ConsoleIconButtonStyle(backgroundless: true)).launcherTooltip(what, placement: .below)
                            .accessibilityLabel(what).controllerID("top.library")
                    }
                    if !restartIsCapsule { updateButton }
                    PlayerToolbarButton(loc: loc)   // 标题栏另起视图树，显式传入本地化对象。
                    ControllerToolbarButton(controller: model.controller, show: $showController,
                                            lang: loc.lang.code)
                    messagesButton
                    // 就绪 / 检查中不挂角标；环境缺项时用红点和无障碍说明提示玩家。
                    Button { model.showEnvironment = true } label: {
                        Image(systemName: "gearshape").overlay(alignment: .topTrailing) {
                            if environmentNeedsAction {
                                Circle().fill(LauncherPalette.danger).frame(width: 5, height: 5).offset(x: 5, y: -3)
                            }
                        }
                    }
                    .controllerButtonStyle(ConsoleIconButtonStyle(backgroundless: true))
                    .launcherTooltip(environmentNeedsAction ? txt("nav.settings") + " · " + loc.t("settings.tab.environment") : txt("nav.settings"), placement: .below)
                    .accessibilityLabel(txt("nav.settings"))
                    .accessibilityValue(environmentNeedsAction ? loc.t("s2arm.env.missing") : "")
                    .controllerID("top.settings")
                    // 报错页的 ReportHint 指向这里：所有页面保持同一个全局入口。
                    Button { model.diagUploadFor = "" } label: {
                        Label(txt("report.button"), systemImage: "exclamationmark.bubble")
                    }
                    .controllerButtonStyle(ConsoleIconButtonStyle(backgroundless: true)).launcherTooltip(txt("report.button"), placement: .below)
                    .controllerID("top.report").accessibilityIdentifier("top.report")
                }
        }
        .padding(.trailing, 6)
        .fixedSize()   // 放在标题栏里没有宽度约束，不固定的话按钮文字会被压成省略号
        .labelStyle(.titleAndIcon)   // Popovers keep their text; icon styles are local to each toolbar button.
        .tint(LauncherPalette.cream)
        .environment(\.colorScheme, .dark)
        .environment(\.padControls, navigation)
        .controllerButtonStyle(DefaultButtonStyle())
        .toggleStyle(PadToggleStyle(SwitchToggleStyle()))
    }

    /// A unified toolbar makes the (transparent) title bar as tall as the top bar, and macOS then centres the close / minimise / zoom
    /// buttons vertically in it. The right-hand actions are its one item, so real clicks reach them.
    private struct UnifiedTitlebar<Actions: View>: NSViewRepresentable {
        let actions: Actions
        @Binding var actionsWidth: CGFloat

        final class ActionsHost: NSHostingView<Actions> {
            var didLayout: (() -> Void)?
            override func layout() { super.layout(); didLayout?() }
        }

        final class Coordinator: NSObject, NSToolbarDelegate {
            let host: ActionsHost
            @Binding private var width: CGFloat
            init(_ actions: Actions, width: Binding<CGFloat>) {
                host = ActionsHost(rootView: actions); _width = width
                super.init()
                host.didLayout = { [weak self] in self?.reportWidth() }
            }
            func update(_ actions: Actions, width: Binding<CGFloat>) {
                _width = width; host.rootView = actions
                reportWidth()
            }
            private func reportWidth() {
                guard host.bounds.width > 0, abs(host.bounds.width - width) > 0.5 else { return }
                // This hosting view lives outside the page's SwiftUI preference tree.
                // Publish its actual AppKit width after layout, using the latest value.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.host.window != nil else { return }
                    let value = self.host.bounds.width
                    if value > 0, abs(value - self.width) > 0.5 { self.width = value }
                }
            }
            func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace] }
            func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace] }
            func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? { nil }
        }

        final class Host: NSView {
            var coordinator: Coordinator?
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard let window, window.toolbar == nil else { return }
                let toolbar = NSToolbar(identifier: LauncherView.titlebarID)
                toolbar.delegate = coordinator
                toolbar.displayMode = .iconOnly
                toolbar.allowsUserCustomization = false
                window.toolbar = toolbar
                window.toolbarStyle = .unified
                window.titlebarSeparatorStyle = .none
                // 工具栏只负责标题栏高度。按钮直接放进标题栏：放进工具栏项时 macOS 26 会在整组下面再垫一层玻璃胶囊，和按钮自己的胶囊叠在一起
                guard let close = window.standardWindowButton(.closeButton), let bar = close.superview, let host = coordinator?.host else { return }
                host.translatesAutoresizingMaskIntoConstraints = false
                bar.addSubview(host)
                NSLayoutConstraint.activate([host.trailingAnchor.constraint(equalTo: bar.trailingAnchor), host.centerYAnchor.constraint(equalTo: close.centerYAnchor)])
            }
        }

        func makeCoordinator() -> Coordinator { Coordinator(actions, width: $actionsWidth) }
        func makeNSView(context: Context) -> NSView { let h = Host(); h.coordinator = context.coordinator; return h }
        func updateNSView(_ nsView: NSView, context: Context) { context.coordinator.update(actions, width: $actionsWidth) }
    }

    private struct OptionsTarget: Identifiable { let id: String }

    /// 环境缺东西、要玩家处理（顶栏设置按钮挂红点）。readyMac（Mac 上能玩、只差打 iPhone 包的项）照旧算就绪、不挂：只玩 Mac 的玩家不该一直看到提醒，缺的项在设置页单列
    private var environmentNeedsAction: Bool { model.environmentState == .missing }

    /// 顶部公告条（v0.2.3）：醒目的琥珀色底、整条宽，压在内容上方但不盖住任何按钮；× 关掉后同一条不再出现。文字取自 notice.json，代码里不写公告内容
    @ViewBuilder private var announcementToast: some View {
        if let notice = shownNotice, let text = (notice["text"] as? [String: String])?[uiLanguage] {
            HStack(spacing: 12) {
                ToastIcon("exclamationmark.triangle", LauncherPalette.warning)
                (Text(txt("notice.label") + " · ").font(LauncherTheme.TypeStyle.detailStrong) + Text(text).font(LauncherTheme.TypeStyle.detail))
                    .foregroundStyle(LauncherTheme.Colors.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let link = (notice["url"] as? String).flatMap(URL.init(string:)) {
                    Button { NSWorkspace.shared.open(link) } label: { Text(txt("notice.details")).font(LauncherTheme.TypeStyle.detailStrong).underline() }
                        .controllerButtonStyle(.plain).foregroundStyle(LauncherPalette.cream)
                }
                ToastCloseButton(label: txt("notice.close")) { model.dismissNotice() }
            }
            .toastCard()
            .onHover { noticeHovered = $0 }
            .onDisappear { noticeHovered = false }   // 指着时按 × 关掉：不影响下一条计时
            .task(id: [notice["id"] as? String ?? "", noticeHovered ? "hover" : ""]) {   // 指着的时候不计时，读完移开再收
                guard !noticeHovered, let id = notice["id"] as? String, (try? await Task.sleep(for: .seconds(Self.noticeSeconds))) != nil else { return }
                noticeTucked = id
            }
        }
    }

    @ViewBuilder private var updateButton: some View {
        switch model.updateState {
        case .working(_, let percent):
            let tip = downloadTooltip(percent: percent)
            Button { model.showUpdatePopup() } label: {
                downloadIcon(percent.map { Double($0) / 100 })
            }
            .controllerButtonStyle(ConsoleIconButtonStyle(backgroundless: true))
            .launcherTooltip(tip, placement: .below).accessibilityLabel(tip).controllerID("top.update")
        case .ready where model.showRestartUpdateButton:
            let title = txt("update.top.restart")
            Group {
                if pillsCollapsed {
                    Button { model.restartToUpdate() } label: { Image(systemName: "arrow.down.circle").modifier(StatusDot(on: true, color: LauncherPalette.cream)) }
                        .controllerButtonStyle(ConsoleIconButtonStyle(size: 36))
                } else {
                    Button { model.restartToUpdate() } label: { Text(title) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact, shape: .capsule))
                }
            }
            .launcherTooltip(title, placement: .below).accessibilityLabel(title).controllerID("top.update")
        case .ready:
            downloadIcon(1).foregroundStyle(LauncherTheme.Colors.text).frame(width: 40, height: 40)
                .accessibilityHidden(true)
        case .idle where model.availableUpdate != nil:
            let version = model.availableUpdate?["version"] as? String ?? ""
            updateIndicator(txt("update.menu.available").replacingOccurrences(of: "{0}", with: version), dot: LauncherPalette.cream)
        case .failed(let code):
            updateIndicator(txt("update.error." + code), dot: LauncherPalette.danger)
        case .idle:
            EmptyView()
        }
    }

    private func updateIndicator(_ title: String, dot: Color) -> some View {
        Button { model.showUpdatePopup() } label: {
            Image(systemName: "arrow.down.circle").overlay(alignment: .topTrailing) {
                Circle().fill(dot).frame(width: 5, height: 5).offset(x: 5, y: -3)
            }
        }
        .controllerButtonStyle(ConsoleIconButtonStyle(backgroundless: true))
        .launcherTooltip(title, placement: .below).accessibilityLabel(title).controllerID("top.update")
    }

    private func downloadTooltip(percent: Int?) -> String {
        percent.map { txt("update.menu.downloading").replacingOccurrences(of: "{0}", with: "\($0)") }
            ?? txt("update.menu.downloadingPlain")
    }

    /// 下载中：箭头下面一条直的进度条，和别处的进度条同一个样子
    private func downloadIcon(_ fraction: Double?) -> some View {
        VStack(spacing: LauncherTheme.Space.xSmall) {
            Image(systemName: "arrow.down").font(.system(size: LauncherTheme.IconSize.button, weight: .semibold))
            LauncherProgressBar(value: fraction).frame(width: LauncherTheme.IconSize.row)
        }
    }

    private var isUpdatePopupPresented: Bool {
        model.updatePopup != nil && !model.showAddGames && !model.showKeys && !model.showEnvironment
            && model.appleLoginHost == nil && model.installViewOpen == nil && model.exportSheet == nil && model.deviceExport == nil   // 别的弹层开着时等它关了再弹，不顶掉（D-6DR6）
    }

    @ViewBuilder private var updateErrorToast: some View {
        if model.updatePopup == nil {
            if let code = model.checkError {
                updateErrorToast(code: code, checkFailure: true)
            } else if case .failed(let code) = model.updateState, !updateErrorDismissed {
                updateErrorToast(code: code, checkFailure: false)
            }
        }
    }

    private func updateErrorToast(code: String, checkFailure: Bool) -> some View {
        VStack(alignment: .trailing, spacing: LauncherTheme.Space.small) {
            HStack(alignment: .top, spacing: 8) {
                ToastIcon("xmark", LauncherPalette.danger).frame(height: 18)   // 多行时对着第一行字居中
                VStack(alignment: .leading, spacing: 4) {
                    if checkFailure {
                        Text(txt("update.checkFailed.title")).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherPalette.cream)
                    }
                    Text(txt("update.error." + code)).font(checkFailure ? LauncherTheme.TypeStyle.detail : LauncherTheme.TypeStyle.detailStrong)
                        .foregroundStyle(LauncherPalette.cream).launcherWrap()
                    Text(txt("update.code").replacingOccurrences(of: "{0}", with: code)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                ToastCloseButton(label: txt("notice.close")) {
                    withAnimation(.easeOut(duration: 0.2)) {
                        if checkFailure { model.checkError = nil }
                        else { updateErrorDismissed = true }
                    }
                }.frame(height: 18)
            }
            HStack(spacing: LauncherTheme.Space.small) {
                Button {
                    if checkFailure { model.checkForUpdatesManually() }
                    else { model.downloadUpdate() }
                } label: { Label(txt("update.popup.retryNow"), systemImage: "arrow.clockwise") }
                .controllerButtonStyle(LauncherSecondaryButtonStyle())
                Button { NSWorkspace.shared.open(S2ArmLauncherModel.downloadPage) } label: { Label(txt("update.download_page"), systemImage: "arrow.up.right.square") }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle())
            }
        }
        .toastCard()
    }

    func txt(_ id: String) -> String { BackendText.launcherText(id, language: uiLanguage) }

    /// 「消息」：公告和更新说明都在这里（旧的只在这里、不弹）；未读只算最新那条公告
    private var messagesButton: some View {
        Button { showMessages = true; model.openMessages() } label: {
            Image(systemName: "bell").overlay(alignment: .topTrailing) {
                if model.unreadMessages > 0 {
                    Circle().fill(LauncherPalette.danger).frame(width: 6, height: 6).offset(x: 4, y: -3)
                }
            }
        }
        .controllerButtonStyle(ConsoleIconButtonStyle(backgroundless: true)).launcherTooltip(txt("messages.button"), placement: .below)
        .accessibilityLabel(txt("messages.button")).accessibilityValue("\(model.unreadMessages)").controllerID("top.messages")
        .popover(isPresented: $showMessages, arrowEdge: .bottom) { MessagesPanel(model: model, language: uiLanguage) }
    }

    /// 更新下载好了、等着重启：那时是写字的胶囊，和胶囊排在一起；其余状态是圆图标
    private var restartReady: Bool { model.updateState == .ready && model.showRestartUpdateButton }

    /// 顶栏的作业胶囊，从左到右；点了都回到那一件的页面
    private var topPills: [TopPill] {
        [exportPill, taskPill, playPill, batchPill, phonePill, phoneTaskPill, restorePill].compactMap { $0 }
    }

    private func pillTitle(_ key: String, _ name: String) -> String { loc.t("s2arm.pill." + key).replacingOccurrences(of: "{0}", with: TopPill.short(name)) }

    /// 放不下就全部收成圆图标
    private var pillsCollapsed: Bool {
        var widths = topPills.map { TopPill.estimatedWidth($0.title, trailing: $0.trailing) }
        if PhoneUpdateButton.shows(model) { widths.append(TopPill.estimatedWidth(loc.t("s2arm.pill.phoneUpdate"))) }
        if restartReady { widths.append(TopPill.estimatedWidth(txt("update.top.restart"))) }
        return TopPill.collapses(window: barWidth, widths: widths, icons: 6 + (phoneFailed == nil ? 0 : 1))
    }

    /// 主槽的任务收起了、或被一局的页面压着：回到它的进度页（一局收起，顶栏留它自己那颗）
    private var taskPill: TopPill? {
        guard let session = model.session, session.export == nil, !session.isPhoneJob, !model.isInline(session), model.sessionHidden || model.playVisible else { return nil }
        let title = loc.t("home.currentTask")
        return TopPill(id: "top.currentTask", look: .plain, symbol: "list.bullet.rectangle", title: title, tip: title + " · " + session.name) { model.sessionHidden = false; model.playHidden = true }
    }

    /// 收起的一局：回到它的页面（写游戏名，和主槽那颗分得清）
    private var playPill: TopPill? {
        guard let play = model.playSession, model.playHidden else { return nil }
        return TopPill(id: "top.playTask", look: .plain, symbol: "gamecontroller", title: TopPill.short(play.name), tip: loc.t("home.currentTask") + " · " + play.name, lit: true) { model.playHidden = false }
    }

    /// 手机上的作业（更新 S2Arm、推送所选…）一颗：在做写进度，做完写 ✓。有自己进度页的回到那一页（正看着就不出），其余到总控台
    private var phoneTaskPill: TopPill? {
        let page = model.phoneSession.flatMap { $0.wholePage && (phoneFailed == nil || model.phoneBusy) ? $0 : nil }   // 没走成的由红点带回去
        let job = model.dynamicJob
        guard !showingPhonePage, page != nil || job != nil || (consoleEnabled && model.dynamicDone) else { return nil }
        let whole = page?.name ?? job?.label ?? loc.t("s2arm.nav.library")
        let name = page?.kind == .installUpdate ? loc.t("s2arm.phonePill.update") : job?.label ?? page?.name ?? ""
        let fraction = job?.fraction ?? (model.phoneBusy ? page?.progress.overall : nil)
        return TopPill(id: "top.library", look: model.phoneBusy ? .running(fraction) : .done, symbol: "iphone", title: name,
                       trailing: fraction.map { "\(Int($0 * 100))%" } ?? "", tip: whole, steady: true) { installFor = nil; model.openPhoneTask() }
    }

    /// 批量出包（v0.2.4）：清单页没开着时，这批正在出 / 上次还有没出完的 → 顶部胶囊回到清单页
    private var batchPill: TopPill? {
        guard !model.batchShown, model.batchRunning || model.batchState != nil else { return nil }
        let left = model.batchUnfinished, total = model.batchItems.count, done = total - model.batchPendingIDs.count
        let title = model.batchRunning ? txt("batch.title") : left == 0 ? loc.t("batch.result") : loc.t("s2arm.pill.batchLeft").replacingOccurrences(of: "{0}", with: "\(left)")
        let count = model.batchRunning && total > 0 ? "\(done)/\(total)" : ""
        return TopPill(id: "top.batch", look: model.batchRunning ? .running(total > 0 ? Double(done) / Double(total) : nil) : left == 0 ? .done : .plain,
                       symbol: "list.bullet.rectangle", title: title, trailing: count,
                       tip: model.batchRunning || left == 0 ? title : txt("batch.unfinished").replacingOccurrences(of: "{0}", with: "\(left)")) { model.batchShown = true }
    }

    /// 收起运行页、或还有排队时：顶部这颗胶囊回到出包页。
    private var exportPill: TopPill? {
        guard let session = model.session, session.export != nil, model.sessionHidden || model.playVisible else { return nil }   // 被一局的页面压着也给入口
        let queued = model.exportQueue.count
        let tip = txt(model.mainBusy ? "export.pill.running" : "export.pill.done").replacingOccurrences(of: "{0}", with: session.name)
        return TopPill(id: "top.export", look: model.mainBusy ? .running(session.progress.overall) : .done, symbol: "shippingbox",
                       title: pillTitle(model.mainBusy ? "building" : "built", session.name), trailing: queued == 0 ? "" : "+\(queued)",
                       tip: queued == 0 ? tip : tip + " · " + txt("export.pill.queue").replacingOccurrences(of: "{0}", with: "\(queued)")) { model.sessionHidden = false; model.playHidden = true }
    }

    /// 装机弹窗关着时：手机作业在跑 → 写进度，点了回到同一个作业（弹窗显示 model.session，不新起安装）；
    /// 跑完还没回去看 → 写结果（#308，Mac 与 Windows 同一套入口）。
    private var phonePill: TopPill? {
        guard installFor == nil else { return nil }
        func whole(_ template: String, _ name: String, _ target: String) -> String {
            TopPill.sentence(template).replacingOccurrences(of: "{1}", with: target).replacingOccurrences(of: "{0}", with: name)
        }
        if let s = model.phoneSession, S2ArmLauncherModel.phoneKinds.contains(s.kind), let id = s.gameID {
            let removing = s.kind == .installRemove, exporting = model.selfSigning && s.kind == .install
            return TopPill(id: "top.phone", look: .running(s.progress.fraction), symbol: "iphone",
                           title: pillTitle(removing ? "removing" : exporting ? "exporting" : "installing", s.name),
                           trailing: s.progress.fraction.map { "\(Int($0 * 100))%" } ?? "",
                           tip: whole(removing ? loc.t("install.pill.removing") : txt(exporting ? "install.pill.exporting" : "install.pill.running"), s.name, pillTarget(id)),
                           identifier: "install.pill") { openPhoneResult(id) }
        }
        guard let r = model.phoneResult else { return nil }
        let removed = model.lastPhoneSession.map { $0.kind == .installRemove && $0.gameID == r.gameID } == true
        let exported = r.ok ? !(model.phoneOutcome?.exportFolder ?? "").isEmpty : model.selfSigning
        let title = removed ? (r.ok ? "removed" : "removeFailed") : exported ? (r.ok ? "exported" : "exportFailed") : r.ok ? "installed" : "installFailed"
        let template = removed ? loc.t(r.ok ? "install.pill.removed" : "install.pill.removeFailed")
            : txt(exported ? (r.ok ? "install.pill.exported" : "install.pill.exportFailed") : r.ok ? "install.pill.done" : "install.pill.failed")
        return TopPill(id: "top.phone", look: r.ok ? .done : .failed, symbol: "iphone", title: pillTitle(title, r.name),
                       tip: whole(template, r.name, r.ok && !removed && !model.installedTo.isEmpty ? model.installedTo : model.installTargetLabel),
                       identifier: "install.pill") { openPhoneResult(r.gameID) }
    }

    /// 装回上一版收起后的入口：在装写进度，装完写结果
    private var restorePill: TopPill? {
        guard let restore = model.phoneRestore, !restore.shown, let s = model.restoreSession else { return nil }
        let running = model.phoneSession?.kind == .installRestore, ok = s.phase == .finished(.completed), state = running ? "running" : ok ? "done" : "failed"
        return TopPill(id: "top.restore", look: running ? .running(s.progress.whole) : ok ? .done : .failed, symbol: "iphone",
                       title: loc.t("s2arm.pill.restore." + state), trailing: running ? "\(Int(s.progress.whole * 100))%" : "",
                       tip: loc.t("restore." + state).replacingOccurrences(of: "{0}", with: "S2Arm " + restoreLabel(restore.version, loc))) { model.phoneRestore?.shown = true }
    }

    /// 胶囊点了：这款是从导出确认页开始的 → 回到那一页看逐台结果；否则照旧开装机窗
    private func openPhoneResult(_ id: String) {
        if model.exportFlows[id] != nil { model.openExportSheet(id, results: true) } else { installFor = id }
    }
    /// 胶囊里正在导入的那台：导出确认页逐台导入时写那一行的设备，不写界面上选中的那台
    private func pillTarget(_ id: String) -> String {
        guard let row = model.exportFlows[id]?.rows.first(where: { $0.state == .running }) else { return model.installTargetLabel }
        return ExportSheetView.deviceLabel(kind: row.kind, name: row.name, language: uiLanguage)
    }

    /// The file URLs of a drop, delivered together on the main queue.
    static func fileURLs(_ providers: [NSItemProvider], _ done: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { lock.lock(); urls.append(url); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { done(urls) }
    }
}

private struct ControllerToolbarButton: View {
    @ObservedObject var controller: NS2LauncherController
    @StateObject private var systems = SystemControllers()   // 系统手柄（PS5 / Xbox / 一代 Joy-Con…），面板「玩家」列表一起列（#520 F）
    @Binding var show: Bool
    let lang: String   // 界面语言代码（Lang.code）
    @Environment(\.padControls) private var padControls

    private var toolbarStatus: String {
        NS2LauncherController.statusText(controller.hasSystemController ? .connected : controller.status, lang: lang, bluetoothDenied: controller.bluetoothDenied)
    }
    /// 开面板：还没问过蓝牙权限就先弹系统授权框（不开面板，免得授权框抢焦点把面板关掉），选完再开、按钮已是对应状态
    private func toggle() {
        if show { show = false; return }
        if controller.shouldAskBluetoothFirst { controller.askBluetoothPermission { show = true } } else { show = true }
    }
    var body: some View {
        Button { toggle() } label: {
            Image(systemName: "gamecontroller").overlay(alignment: .topTrailing) {
                Circle().fill(Color(nsColor: controller.buttonColor)).frame(width: 5, height: 5).offset(x: 5, y: -3)
            }
        }
        .controllerButtonStyle(ConsoleIconButtonStyle(backgroundless: true))
        .launcherTooltip(controller.title(lang: lang) + "：" + toolbarStatus, placement: .below)   // #901：顶栏提示写实际连着的手柄名（两条通道合并看）
        .accessibilityLabel(controller.title(lang: lang) + "：" + toolbarStatus)
        .controllerID("top.controller")
        // 面板用 AppKit 的 NSPopover 自己开关，不用 SwiftUI .popover：实机上 .popover 会在背后重新呈现、套回打开时记下的高度，
        //   先没连、面板里连上（多出玩家区块）后再开齿轮选单 / 改开关，面板内容上下被裁（11-16，真窗口单测重现不出来）。
        //   高度照内容自动撑（NSHostingController.sizingOptions = .preferredContentSize），不写死
        // 开着「模擬手把」面板（本地 / 自测构建的开发工具）时，点面板外面不收手柄面板，方便两个对着测；点手柄钮 / 按 B 照常收
        .background(AppKitPopover(isPresented: $show, stayOpen: { ControllerSimulatorPanel.isOpen }) {
            Switch2ProConnectionPopover(controller: controller, systems: systems, lang: lang, onClose: { show = false })
                .environment(\.padControls, padControls).environment(\.launcherGlowArt, LauncherGlow.current)
        })
        // 蓝牙手柄接上 / 断开：分配跟着整理（新连上的自动排进玩家位，#520 E）；HID 兜底手柄同样（#1151）
        .onReceive(systems.$pads.combineLatest(systems.$hidNames)) { pads, hid in controller.updateSystem(SystemControllers.assignmentKeys(pads: pads, hidNames: hid)) }
        .onReceive(controller.$assignment) { systems.applyPlayerLights($0) }
        .onAppear {   // 模拟手柄（本地 / 自测构建）：按键送进分配；Joy-Con 2 连上 / 断开要重对分配（一代走 systems 的表，上面两行已接）
            guard ControllerColorSimulator.allowed, ControllerColorSimulator.shared.controller == nil else { return }   // 只接一次（onAppear 会来好几次）
            let target = controller
            ControllerColorSimulator.shared.controller = target
            ControllerColorSimulator.shared.onChange.append { [weak target] in target?.reconcile() }
        }   // 手柄上的玩家灯跟着分配（一代 Joy-Con、系统手柄；Joy-Con 2 由连接程序写）
        .onReceive(systems.$gen1) { controller.updateGen1($0) }   // 一代 Joy-Con 按设备（D2）   // 用送来的新值（@Published 在改之前就送，读属性还是旧的）
        // 游戏打开了系统的手柄设置画面：面板自己弹出来（已进分配玩家）
        .onChange(of: controller.panelRequested) { wanted in if wanted { controller.panelRequested = false; if !show { toggle() } } }
    }
}

/// 用 AppKit NSPopover 呈现 SwiftUI 内容：开关由 isPresented 决定，内容大小跟着 SwiftUI 的理想大小走（preferredContentSize），
///   不会被 SwiftUI 在背后重新呈现、套回旧高度。点外面关（transient），关了把 isPresented 设回 false
private struct AppKitPopover<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    var stayOpen: () -> Bool = { false }   // true 时点外面不收（只有 isPresented 改成 false 才收）
    let content: () -> Content

    final class Coordinator: NSObject, NSPopoverDelegate {
        var parent: AppKitPopover
        var popover: NSPopover?
        var host: NSHostingController<Content>?
        var requested = false   // 这次关是 isPresented 改成 false 要的（不是点外面）
        init(_ parent: AppKitPopover) { self.parent = parent }
        func popoverShouldClose(_ popover: NSPopover) -> Bool { requested || !parent.stayOpen() }
        func popoverDidClose(_ notification: Notification) {
            requested = false
            popover = nil; host = nil
            if parent.isPresented { parent.isPresented = false }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if isPresented {
            if let host = c.host { host.rootView = content(); return }
            guard view.window != nil else { return }
            let host = NSHostingController(rootView: content())
            host.sizingOptions = .preferredContentSize
            let popover = NSPopover()
            popover.contentViewController = host
            popover.behavior = .transient
            popover.appearance = NSAppearance(named: .darkAqua)
            popover.delegate = c
            c.host = host; c.popover = popover
            DispatchQueue.main.async { [weak view] in
                guard let view, view.window != nil, c.popover === popover else { return }
                LauncherWindowPresenter.current.showPopover(popover, view.bounds, view, .minY)   // 按钮下方
            }
        } else if let popover = c.popover {
            c.requested = true
            LauncherWindowPresenter.current.closePopover(popover)
        }
    }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { if let popover = coordinator.popover { LauncherWindowPresenter.current.dismissPopover(popover) } }
}

/// 浮动提示卡片左边的状态图标：各种提示同一个大小；小字旁边的图标不带圆框
struct ToastIcon: View {
    let symbol: String, color: Color
    init(_ symbol: String, _ color: Color) { self.symbol = symbol; self.color = color }
    var body: some View {
        Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.row, weight: .semibold)).foregroundStyle(color)
            .frame(width: 24, height: 24).accessibilityHidden(true)
    }
}

/// 登记每张提示卡片的范围：点在任何一张上都不算「点别处」；点在弹窗、菜单这些别的窗口里也不算
struct ToastRegion: NSViewRepresentable {
    @MainActor private static let all = NSHashTable<NSView>.weakObjects()
    @MainActor static func holds(_ event: NSEvent) -> Bool {
        let cards = all.allObjects.filter { $0.window != nil && $0.window === event.window }
        return cards.isEmpty || cards.contains { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) }
    }
    final class Host: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil }; override func isAccessibilityElement() -> Bool { false } }
    func makeNSView(context: Context) -> Host { let v = Host(); Self.all.add(v); return v }
    func updateNSView(_ view: Host, context: Context) {}
}

private struct ToastCloseButton: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: LauncherTheme.IconSize.button, weight: .bold)).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .controllerButtonStyle(.plain).foregroundStyle(LauncherTheme.Colors.text).help(label).accessibilityLabel(label)
    }
}

extension View {
    /// 右上的浮动提示卡片（见 toasts）：每一张同样的底和边，提醒 / 失败 / 做好了只看图标颜色
    func toastCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Radius.card, style: .continuous)
        return padding(.horizontal, 16).padding(.vertical, 12)
            .background(LauncherTheme.Colors.divider, in: shape)
            .background(ToastRegion())
            .launcherFloatingSurface(radius: LauncherTheme.Radius.card)
            .overlay(shape.strokeBorder(LauncherTheme.Colors.borderStrong, lineWidth: 1).allowsHitTesting(false))
            .launcherFloatingShadow()
            .frame(maxWidth: 440, alignment: .trailing)   // 卡片跟内容走，最宽 440
            .transition(.move(edge: .trailing).combined(with: .opacity))
    }
}
