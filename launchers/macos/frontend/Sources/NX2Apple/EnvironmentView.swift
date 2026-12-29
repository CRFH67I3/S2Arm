// S2Arm（不是上游文件）：环境检查页（preflight 作业的清单）。没过的在前、按组放进 NXLauncher 的卡片（CardGroup / CardRow），
// 每项给一键处理：缺 Xcode → 去 App Store 安装；装了没打开过 → 打开 Xcode；缺 Metal 组件 → 一键下载（downloadMetal 作业）；缺 iOS 平台组件 → 一键下载（downloadIosPlatform 作业，约 8 GB）；
// 缺 .NET SDK → 一键安装（installDotnet 作业）；游戏库在云盘同步目录 / 不支持的盘格式上 → 换游戏库（选目录 → setup 作业）。
// 作业跑在作业页，做完自动重新检查。通过的折起来。
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

private enum SettingsTab: String, CaseIterable {
    case general, iphone, environment, updates

    var symbol: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .iphone: return "iphone"
        case .environment: return "checkmark.shield"
        case .updates: return "arrow.triangle.2.circlepath"
        }
    }

    var titleKey: String { "settings.tab." + rawValue }
}

struct EnvironmentView: View {
    @ObservedObject var model: S2ArmLauncherModel
    @Environment(\.padControls) private var padControls
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    var onOpenSpace: (() -> Void)? = nil
    @State private var selectedTab: SettingsTab = .general
    @State private var showPassed: Bool? = nil

    private static let installModeID = "env.installMode"
    /// 组的顺序同旧启动器 ToolChecks。
    private static let groups = ["system", "apple", "engine", "bundled", "storage"]

    /// 从这一页开过登录：底栏左边先写登录的状态
    @State private var loginNote = false

    var body: some View {
        // iOS 平台组件只有出 iOS 包才要，不算「缺」：装没装都在工具链那一组里有自己的一行
        let failing = model.checks.filter { !$0.ok && $0.id != "ios_platform" }
        let passed = model.checks.filter { $0.ok && $0.id != "ios_platform" }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
            HStack(alignment: .center, spacing: LauncherTheme.Space.large) {
                LauncherSheetHeading(s("nav.settings"))
                if model.checking { LauncherSpinner() }
                else if let error = model.environmentError { LauncherSheetStatus(text: loc.t("sheet.status.check"), reason: error, hint: model.hints[error] ?? "", id: "env.status") }
                else if let failed = model.inlineFailure, failed.kind == .keys { LauncherSheetStatus(text: loc.t("sheet.status.import"), reason: failed.message, hint: failed.suggestion, id: "env.status") }
            }
            tabBar(failing: failing)
            }
            .launcherSheetHeader(.tabs)
            ScrollViewReader { proxy in
            LauncherSheetScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                    switch selectedTab {
                    case .general:
                        LauncherGroups { generalTabContent }
                    case .iphone:
                        LauncherGroups { iphoneTabContent }
                    case .environment:
                        environmentTabContent(failing: failing, passed: passed)
                    case .updates:
                        updatesTabContent
                    }
                }
                .id(selectedTab)
            }
            // 装机清单「去设置」（证书一栏，devCertSettings）点过来：滚到签名身份那张卡、亮边框
            // 签名身份那张卡在「iPhone」标签：先切过去再滚，停在别的标签时卡片没渲染、滚不到
            // 存档页的「iCloud 同步设置」（cloudFocus）：滚到 iCloud 那张卡，导航停在开关上
            .onAppear { if let f = model.settingsFocus { selectedTab = .iphone; DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { land(f, proxy) } } }   // 弹窗刚开，等这一页排好才滚得动
            .onChange(of: model.settingsFocus) { f in if let f { selectedTab = .iphone; DispatchQueue.main.async { withAnimation { land(f, proxy) } } } }
            }
            LauncherSheetFooter {
                if showsLogin {
                    loginStatus.frame(maxWidth: .infinity, alignment: .leading)
                } else if selectedTab == .environment {
                    environmentStatus(fine: failing.isEmpty && model.environmentState != .unknown)
                } else {
                    Spacer()
                }
                if selectedTab == .environment {
                    Button(loc.t("s2arm.env.recheck"), icon: "arrow.clockwise") { model.checkEnvironment() }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(model.checking || model.busy).controllerShortcut(.secondary)
                }
                Button(loc.t("action.close"), icon: "xmark") { dismiss() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .controllerID("settings.done").controllerShortcut(.rightTrigger, .back)
            }
        }
        .onAppear { if model.checks.isEmpty { model.checkEnvironment() } }
        .appleLoginSheet(model, host: "settings")
        .task(id: model.appleLoginHost) {
            if model.appleLoginHost == "settings" { loginNote = true; return }
            guard loginNote else { return }
            if loginDone { try? await Task.sleep(for: .seconds(Self.loginNoteSeconds)) }
            if !Task.isCancelled { loginNote = false }
        }
        .onDisappear {
            model.settingsFocus = nil
            if model.appleLoginHost == "settings" { model.closeAppleLogin() }
            if model.inlineFailure?.kind == .keys { model.clearInlineFailure() }
            if model.showKeys { model.showKeys = false }
        }
        .launcherSheet(height: LauncherTheme.Metrics.tallHeight)
        .onExitCommand { dismiss() }
    }

    static let cloudFocus = "cloudSaves"
    private func land(_ focus: String, _ proxy: ScrollViewProxy) {
        guard focus == Self.cloudFocus else { proxy.scrollTo(Self.installModeID, anchor: .top); return }
        proxy.scrollTo(Self.cloudFocus, anchor: .bottom)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { if let pad = padControls as? LauncherPadNavigation, pad.visible { pad.focus("env.cloud.sync") } }
    }

    private func tabBar(failing: [ToolCheck]) -> some View {
        LauncherTabs(options: SettingsTab.allCases.map { ($0.rawValue, loc.t($0.titleKey)) }, selection: selectedTab.rawValue, idPrefix: "settings.tab.",
                          symbols: Dictionary(uniqueKeysWithValues: SettingsTab.allCases.map { ($0.rawValue, $0.symbol) }),
                          dots: failing.isEmpty ? [:] : [SettingsTab.environment.rawValue: model.environmentState == .missing ? LauncherPalette.danger : LauncherPalette.warning]) {
            if let tab = SettingsTab(rawValue: $0) { selectedTab = tab }
        }
    }

    @ViewBuilder private var generalTabContent: some View {
        // 界面语言（原在顶栏，入口整理收进设置）：一键切到另一种，当场生效、记住选择
        CardGroup(loc.t("s2arm.env.group.display")) {
            // 跟随系统 / 简体中文 / English：选了某种就记住（以后不再跟系统），选「跟随系统」回到按系统首选语言（11-13）
            CardRow(s("settings.language"), detail: Lang.saved == nil ? loc.lang.name : "") {
                LauncherDropdown(options: [("", loc.t("settings.language.system"))] + Lang.all.map { ($0.code, $0.name) },
                                 selection: Lang.saved?.code ?? "", label: s("settings.language")) { loc.choose($0) }
                    .controllerID("settings.language")
            }
            CardDivider()
            // 启动游戏时自动全屏（#575）：对所有游戏生效，单款在 env.txt 显式写过 S2A_FULLSCREEN 的照单款
            savedRow(loc.t("s2arm.env.fullscreen.title"), "s2arm.env.fullscreen.detail", failed: model.launchFullscreenError != nil,
                     accessory: tip(loc.t("s2arm.env.fullscreen.title"), "s2arm.env.fullscreen.info", "env.launchFullscreen.info")) {
                Toggle("", isOn: Binding(get: { model.launchFullscreen }, set: { model.setLaunchFullscreen($0) }))
                    .toggleStyle(LauncherSwitchStyle()).labelsHidden()
                    .accessibilityLabel(loc.t("s2arm.env.fullscreen.title"))
                    .controllerID("env.launchFullscreen")
            }
        }
        // 存放位置（社区贡献者补丁 #10）：游戏库、iPhone 包、磁盘空间集中在这一处；单款游戏放在哪看出包页的「存放位置」
        CardGroup(s("settings.locations")) {
            let library = model.provider.client.environment.library
            CardRow(s("settings.locations.library"), detail2: (library as NSString).abbreviatingWithTildeInPath, warning: libraryWarning, accessory: tip(s("settings.locations.library"), "s2arm.env.library.info", "settings.library.info")) {
                LauncherRowActions {
                    Button(s("settings.open"), icon: "folder") { NSWorkspace.shared.open(URL(fileURLWithPath: library)) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(library.isEmpty)
                        .controllerID("settings.library.open")
                    Button(loc.t("s2arm.env.library.change"), icon: "pencil") { chooseLibrary() }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(model.busy)
                        .controllerID("settings.library.change")
                }
            }
            CardDivider()
            let ipa = (library as NSString).appendingPathComponent("S2Arm.ipa")   // 出 iPhone 包时组在游戏库根
            let ipaReady = !library.isEmpty && FileManager.default.fileExists(atPath: ipa)
            CardRow(s("settings.locations.ipa"), detail: ipaReady ? "" : s("settings.locations.ipa_none"), detail2: ipaReady ? (ipa as NSString).abbreviatingWithTildeInPath : "") {
                if ipaReady {
                    Button(loc.t("s2arm.export.revealIpa"), icon: "folder") { model.revealIpa(ipa) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle())
                        .controllerID("settings.ipa.reveal")
                }
            }
            CardDivider()
            // 安卓两件套的交付文件夹 <游戏库>/Android/（pack/jobs/android_export.py：每款一个 <程序号> 子文件夹）
            let android = (library as NSString).appendingPathComponent("Android")
            let androidReady = !library.isEmpty && FileManager.default.fileExists(atPath: android)
            CardRow(s("settings.locations.android"), detail: androidReady ? "" : loc.t("s2arm.env.android.none"), detail2: androidReady ? (android as NSString).abbreviatingWithTildeInPath : "") {
                if androidReady {
                    Button(s("settings.open"), icon: "folder") { model.revealAndroidFiles(android) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle())
                        .controllerID("settings.android.open")
                }
            }
            CardDivider()
            CardRow(s("settings.locations.space")) {
                Button(s("storage.open"), icon: "internaldrive") {
                    onOpenSpace?()
                    model.showEnvironment = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.spaceRequest = FreeSpaceView.allGames }   // 不替玩家挑一款
                }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(model.games.isEmpty)
                    .controllerID("settings.storage.open")
            }
        }
        // 密钥：状态 + 导入（同 Windows 设置页；11-14：原先密钥就绪后 Mac 上没有地方换一份）
        CardGroup(s("settings.keys")) {
            CardRow(loc.t("s2arm.env.keys.title"), detail: model.keysReady.map { loc.t($0 ? "s2arm.env.keys.done" : "s2arm.env.keys.missing") } ?? "",
                    dot: model.keysReady == false ? LauncherPalette.warning : nil, symbol: model.keysReady == false ? "exclamationmark.triangle" : nil) {
                Button { chooseKeys() } label: { Label(loc.t(model.keysReady == true ? "s2arm.keys.change" : "s2arm.env.keys.import"), systemImage: "key") }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(model.busy)
                    .controllerID("settings.keys.import")
            }
        }
    }

    @ViewBuilder private var iphoneTabContent: some View {
        InstallModeCard(model: model)   // 装到 iPhone 的方式（v0.3.0：签名 / 安装入口收在这一处）
            .id(Self.installModeID)
            .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Metrics.cardRadius).strokeBorder(LauncherPalette.cream, lineWidth: model.settingsFocus == "devCertSettings" ? 1.5 : 0)
                .padding(-LauncherTheme.Space.xSmall))
        CardGroup(loc.t("s2arm.env.layout.group")) {
            InstallLayoutRow(model: model).launcherRow()
            CardDivider()
            // 主屏小组件（11-16）：装到 iPhone / 更新 / 导出时带不带 iPhone 桌面的游戏机小组件；缺省开，关掉后请求里带 widget: false
            savedRow(loc.t("s2arm.env.widget.title"), "s2arm.env.widget.detail", failed: model.homeWidgetError != nil,
                     accessory: tip(loc.t("s2arm.env.widget.title"), "s2arm.env.widget.info", "env.homeWidget.info")) {
                Toggle("", isOn: Binding(get: { model.homeWidget }, set: { model.setHomeWidget($0) }))
                    .toggleStyle(LauncherSwitchStyle()).labelsHidden()
                    .accessibilityLabel(loc.t("s2arm.env.widget.title"))
                    .controllerID("env.homeWidget")
            }
        }
        // iCloud 存档同步（S2ArmLauncherModel+CloudSaves）：选 iCloud 云盘里的文件夹，iPhone / iPad 上选同一个
        CardGroup(loc.t("s2arm.env.cloud.group")) {
            CardRow(loc.t("s2arm.env.cloud.title"), detail: model.cloudFolder == nil ? loc.t("s2arm.env.cloud.off") : "", path: model.cloudFolder.map { ShortPath.parts($0.path, cloud: loc.t("s2arm.path.icloud")) },
                    accessory: tip(loc.t("s2arm.env.cloud.title"), "s2arm.env.cloud.info", "env.cloud.info"), toggles: model.cloudFolder == nil) {
                HStack(spacing: LauncherTheme.Space.medium) {
                    if model.cloudFolder != nil {
                        Button(loc.t("s2arm.env.library.change"), icon: "pencil") { chooseCloudFolder() }
                            .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("env.cloud.choose")
                    }
                    // 第一次打开直接选文件夹，选好才算开；取消就还是关着。以前选过的沿用，文件夹不在了才重新选
                    Toggle("", isOn: Binding(get: { model.cloudFolder != nil }, set: { on in
                        if !on { applyCloud(nil) } else if let last = model.lastCloudFolder { applyCloud(last) } else { chooseCloudFolder() }
                    }))
                    .toggleStyle(LauncherSwitchStyle()).labelsHidden().accessibilityLabel(loc.t("s2arm.env.cloud.title")).controllerID("env.cloud.sync")
                }
            }
        }
        .id(Self.cloudFocus)
    }

    /// 一个开关一行；没存成时说明换成黄字
    private func savedRow<Control: View>(_ title: String, _ detail: String, failed: Bool, accessory: AnyView?, @ViewBuilder control: () -> Control) -> some View {
        CardRow(title, detail: loc.t(failed ? "s2arm.env.unsaved" : detail), tone: failed ? LauncherPalette.warning : .secondary, accessory: accessory, toggles: true, trailing: control)
    }

    /// 登录成功、面板关掉以后，左下角那句再留多久
    private static let loginNoteSeconds: Double = 5
    private var loginDone: Bool { if case .done = model.appleLoginPhase { return true }; return false }
    /// 按了登录才算；停在验证码那一页（在等、输错了要重发）也算。还在填账号密码、被退回重填都不算
    private var loginRunning: Bool { model.appleLoginPhase == .signingIn || model.appleLoginPrompt != nil }
    private var showsLogin: Bool { model.appleLoginHost == "settings" ? loginRunning || loginDone : loginNote && loginDone }
    /// 左下角先写登录：登录面板比设置窄，盖在上面时这里露得出来。登录中流光；成功后留几秒，再换回这一页自己的状态；取消就马上换回
    @ViewBuilder private var loginStatus: some View {
        Group {
            if loginDone { Label(loc.t("login.done.title"), systemImage: "checkmark").font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.ready) }
            else { HStack(spacing: LauncherTheme.Space.small) { LauncherSpinner(); Text(loc.t("login.running")).font(LauncherTheme.TypeStyle.detail).launcherProcessing() } }
        }
        .accessibilityElement(children: .combine).accessibilityIdentifier("settings.login.status")
    }

    /// 运行环境现在怎样：放在这一页底栏左边，滚到哪里都看得到
    private func environmentStatus(fine: Bool) -> some View {
        let unknown = model.environmentState == .unknown
        return Label(LauncherCopy.note(summary), systemImage: unknown ? "clock" : fine ? "checkmark" : "exclamationmark.triangle")
            .font(LauncherTheme.TypeStyle.detail).foregroundStyle(unknown ? LauncherTheme.Colors.secondary : fine ? LauncherPalette.ready : LauncherPalette.warning)
            .launcherWrap().frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("env.status")
    }

    @ViewBuilder private func environmentTabContent(failing: [ToolCheck], passed: [ToolCheck]) -> some View {
        LauncherGroups {
        // 缺的按组排，Apple 工具链那一组还带着「使用的 Xcode」
        ForEach(Self.groups.filter { g in g == "apple" || failing.contains { groupOf($0) == g } }, id: \.self) { group in
            let items = shownFailing(failing).filter { groupOf($0) == group }
            CardGroup(groupName(group)) {
                if group == "apple", !xcodeMissing(failing) {
                    xcodeRow
                    if !items.isEmpty { CardDivider() }
                }
                ForEach(items) { check in
                    row(check)
                    if check.id != items.last?.id { CardDivider() }
                }
                if group == "apple", let metal = passed.first(where: { $0.id == "metal" }) {
                    if !items.isEmpty || !xcodeMissing(failing) { CardDivider() }
                    row(metal)
                }
                if group == "apple", let check = model.checks.first(where: { $0.id == "ios_platform" }) {
                    if !items.isEmpty || !xcodeMissing(failing) || passed.contains(where: { $0.id == "metal" }) { CardDivider() }
                    iosPlatformRow(check)
                }
            }
        }
        let refused = model.xcodeChooseError != nil
        // 上面已经写着的不在清单里再数一次：Apple 工具链里的 Metal、选错了的 Xcode
        let listed = passed.filter { $0.id != "metal" && !(refused && $0.id == "xcode") }
        if model.environmentError != nil, !model.checking {   // 检查本身没跑完：没有清单可以展开
            CardGroup(loc.t("s2arm.env.passedGroup")) {
                state(loc.t("s2arm.env.checkFailed"), LauncherPalette.danger, id: "env.checkFailed").launcherGroupLine().launcherRow()
            }
        } else if !listed.isEmpty {
            let passedOpen = showPassed ?? failing.isEmpty
            CardGroup(loc.t("s2arm.env.passedGroup")) {
                Button { withAnimation(.easeInOut(duration: 0.18)) { showPassed = !passedOpen } } label: {
                    HStack(spacing: LauncherTheme.Space.large) {
                        state(String(format: loc.t("s2arm.env.passed"), listed.count), LauncherPalette.ready, id: "env.passed.count")
                        Spacer(minLength: 0)
                        LauncherDisclosureArrow(open: passedOpen)
                    }
                    .foregroundStyle(LauncherTheme.Colors.secondary).launcherGroupLine().launcherRow(interactive: true)
                }
                .controllerButtonStyle(.launcherRow).controllerID("env.passed")
                if passedOpen {
                    VStack(spacing: LauncherTheme.Space.small) { ForEach(listed) { passedRow($0) } }
                        .padding(.horizontal, LauncherTheme.Metrics.rowInset).padding(.vertical, LauncherTheme.Space.medium)   // 离标题那一行的亮框远一点
                }
            }
        }
        }
    }

    /// 一份 Xcode 都没有：「使用的 Xcode」和「还没安装」并成一行，两颗按钮放一起
    private func xcodeMissing(_ failing: [ToolCheck]) -> Bool { model.chosenXcode == nil && !needsXcodeSetup(failing) && failing.contains { $0.id == "xcode" } }
    /// 装了但没打开过（许可没同意）：Metal 那项会给「打开 Xcode」，这时只说首次设置，不再另说没装
    private func needsXcodeSetup(_ failing: [ToolCheck]) -> Bool { failing.contains { $0.id == "metal" && $0.action == "openXcode" } }
    private func shownFailing(_ failing: [ToolCheck]) -> [ToolCheck] { needsXcodeSetup(failing) ? failing.filter { $0.id != "xcode" } : failing }

    /// 现在用的是哪一份 Xcode，可自己选（装在扩展硬盘等自动找不到的位置）；选过的优先用，可改回自动查找
    private var xcodeRow: some View {
        let ready = !model.checking && model.checks.contains { $0.id == "xcode" && $0.ok }   // 还在查、没查过，都不写找到了
        return CardRow(loc.t("s2arm.env.xcode.title"), detail: xcodeDetail,
                       status: model.xcodeChooseError != nil ? status("s2arm.env.state.unusable", false, "xcode") : ready ? status(model.chosenXcode != nil ? "s2arm.env.xcode.chosen" : "s2arm.env.xcode.found", true, "xcode") : nil,
                       oneLine: model.xcodeChooseError == nil && !xcodeApp.isEmpty) {
            LauncherRowActions {
                if model.chosenXcode != nil {
                    Button(loc.t("s2arm.env.xcode.auto"), icon: "arrow.uturn.backward") { model.setXcode(nil) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(model.busy || model.checking)
                        .controllerID("env.xcode.auto")
                }
                xcodeChooseButton
            }
        }
    }

    @ViewBuilder private var updatesTabContent: some View {
        LauncherGroups {
        // 软件更新（自动检查 + 自动下载 + 手动检查按钮，与顶栏手动更新入口对照）
        updateSettingsCard
        CardGroup(loc.t("s2arm.env.group.advanced")) {
            // 允许 AI 操作 S2Arm（本机控制口，S2ArmControl）：玩家用自己的 AI 照 App 自带的操作手册做导入 → 出包 → 装机（维护者 10-23）
            CardRow(loc.t("s2arm.env.ai.title"), detail: model.aiControlError.map(loc.backend) ?? loc.t("s2arm.env.ai.detail"), tone: model.aiControlError == nil ? .secondary : LauncherPalette.warning,
                    accessory: tip(loc.t("s2arm.env.ai.title"), "s2arm.env.ai.info", "env.aiControl.info"), toggles: true) {
                Toggle("", isOn: Binding(get: { model.aiControl }, set: { model.setAIControl($0) }))
                    .toggleStyle(LauncherSwitchStyle()).labelsHidden().disabled(ControlPort.forced)
                    .accessibilityLabel(loc.t("s2arm.env.ai.title"))
                    .controllerID("env.aiControl")
            }
            CardDivider()
            DiagCodeView(model: model).launcherRow()   // 诊断码（#1449）：帖子里给的码粘这里，下次推那款生效一局；在 Mac 上开游戏也有效，所以放在这一页
        }
        }
    }

    /// 顶部口径要说清是哪一种「齐了」：只差打 iPhone 包的项时不能写「都齐了」（11-08：iOS 平台组件红着、顶部却全绿）。
    private var summary: String {
        switch model.environmentState {
        case .unknown: return loc.t("s2arm.env.checking")
        case .ready: return loc.t("s2arm.env.ready")
        case .readyMac:
            let left = model.checks.filter { !$0.ok && $0.id != "ios_platform" && $0.required(for: "ipa") }.count
            if left == 0 { return loc.t("s2arm.env.ready") }
            return String(format: loc.t(left == 1 ? "s2arm.env.readyMacOne" : "s2arm.env.readyMac"), left)
        case .missing: return loc.t("s2arm.env.missing")
        }
    }

    /// 已通过的一项只占一行：勾、名字，右边写它用在哪（出包 / 玩游戏 / 做 iPhone 包）
    private func passedRow(_ check: ToolCheck) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.small) {
            Image(systemName: "checkmark").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).foregroundStyle(LauncherPalette.ready)
                .frame(width: LauncherTheme.IconSize.button).accessibilityHidden(true)
            Text(checkName(check)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.text)
                .launcherWrap()
            Spacer(minLength: LauncherTheme.Space.large)
            Text(check.requiredFor.filter { ["prepare", "launch", "ipa", "install", "appleTV"].contains($0) }.map { loc.t("s2arm.env.use." + $0) }.joined(separator: loc.t("s2arm.punct.list")))
                .font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    /// 游戏库放的位置会出事：云盘同步目录（玩家确认过照用也一直写着）、硬盘格式不能用。只提醒，右边就是「更改」
    private var libraryWarning: String {
        func hit(_ id: String) -> Bool { model.checks.contains { $0.id == id && (!$0.ok || $0.note != nil) } }
        return hit("library_disk") ? loc.t("s2arm.env.library.disk") : hit("library_location") ? loc.t("s2arm.env.library.cloud") : ""
    }

    /// 作业层把 Xcode、Metal 和 iOS 平台组件也记在「Mac 与图形」，这里归到 Apple 工具链
    private func groupOf(_ check: ToolCheck) -> String {
        if ["xcode", "metal", "ios_platform", "apple_team", "xcode_team"].contains(check.id) { return "apple" }
        return Self.groups.contains(check.group) ? check.group : "system"
    }
    private func groupName(_ group: String) -> String { loc.t("s2arm.env.group." + group) }

    /// 换游戏库：选一个本机、不同步的文件夹（作业层 setup 再拦一遍云盘 / 不支持的盘格式），交给 model.changeLibrary。
    private func chooseCloudFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let drive = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: drive.path) { panel.directoryURL = drive }
        guard LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url else { return }
        applyCloud(url)
    }

    private func applyCloud(_ url: URL?) {
        do { try model.setCloudFolder(url) } catch { model.reportFailure("s2arm.fail.cloudFolder", error) }   // 剃刀 M13：失败报原因，不再停在旧值像没反应
    }

    private func chooseKeys() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "keys") ?? .data]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url else { return }
        model.importKeys(url)
    }

    private func tip(_ title: String, _ key: String, _ id: String) -> AnyView { AnyView(LauncherInfoTip(text: loc.t(key), id: id, content: LauncherTipContent(title: title, note: loc.t(key)))) }

    private func s(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }

    @ViewBuilder private var updateSettingsCard: some View {
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-"
        let foundVersion = model.availableUpdate?["version"] as? String
        let isWorking: Bool = { if case .working = model.updateState { return true }; return false }()
        let failed = model.checkError != nil && foundVersion == nil && !model.isCheckingForUpdates
        let statusDetail: String = {
            if model.updateState == .ready, let v = foundVersion {
                return loc.t("s2arm.env.update.ready").replacingOccurrences(of: "{0}", with: v)
            }
            if case .working(let id, let percent) = model.updateState {
                if id == "update.downloading", percent == nil { return s("update.menu.downloadingPlain") }
                return s(id).replacingOccurrences(of: "{0}", with: percent.map(String.init) ?? "")
            }
            if model.isCheckingForUpdates { return s("update.settings.checking") }
            if let v = foundVersion { return s("update.settings.found").replacingOccurrences(of: "{0}", with: v) }
            if failed { return loc.t("s2arm.env.update.failed") }
            return model.upToDate ? loc.t("s2arm.env.update.latest") : ""   // 还没查过就不写，不冒充已经是最新
        }()
        let manualButtonTitle: String = {
            if model.updateState == .ready { return loc.t("s2arm.env.update.restart") }
            if isWorking { return s("update.settings.btn.downloading") }
            if model.isCheckingForUpdates { return s("update.settings.btn.checking") }
            if foundVersion != nil { return s("update.settings.btn.view") }
            return s("update.settings.btn.check")
        }()

        CardGroup(s("update.settings.group")) {
            // 版本号（三端同号：Windows 启动器、iPhone 上的 S2Arm 显示同一个，装机时写进 iPhone 那份）
            CardRow("S2Arm " + current, detail: statusDetail, dot: failed ? LauncherPalette.warning : nil, symbol: "exclamationmark.triangle") {
                Button(manualButtonTitle, icon: foundVersion != nil && !isWorking && model.updateState != .ready && !model.isCheckingForUpdates ? "arrow.down.circle" : "arrow.clockwise") {
                    if model.updateState == .ready {
                        model.showEnvironment = false
                        model.restartToUpdate()
                    } else if model.availableUpdate != nil {
                        model.showUpdatePopup()
                        model.showEnvironment = false
                    } else {
                        model.checkForUpdatesManually()
                    }
                }
                .controllerButtonStyle(LauncherSecondaryButtonStyle())
                .disabled(isWorking || model.isCheckingForUpdates)
                .controllerID("settings.updates.check")
            }
            CardDivider()
            CardRow(s("update.settings.autoCheck"), detail: s("update.settings.autoCheck.detail"), toggles: true) {
                Toggle("", isOn: $model.autoCheckUpdates)
                    .toggleStyle(LauncherSwitchStyle()).labelsHidden()
                    .accessibilityLabel(s("update.settings.autoCheck"))
                    .controllerID("settings.updates.autoCheck")
            }
            CardDivider()
            CardRow(s("update.settings.autoDownload"), detail: loc.t("s2arm.env.autoDownload.detail"), accessory: tip(s("update.settings.autoDownload"), "s2arm.env.autoDownload.info", "settings.updates.autoDownload.info"), toggles: true) {
                Toggle("", isOn: $model.autoDownloadUpdates)
                    .toggleStyle(LauncherSwitchStyle()).labelsHidden()
                    .disabled(!model.autoCheckUpdates)
                    .accessibilityLabel(s("update.settings.autoDownload"))
                    .controllerID("settings.updates.autoDownload")
            }
            .opacity(model.autoCheckUpdates ? 1 : 0.55)
        }
    }

    private var xcodeChooseButton: some View {
        Button(loc.t("s2arm.env.xcode.choose"), icon: "folder") { chooseXcode() }
            .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(model.busy || model.checking)
            .accessibilityIdentifier("env.xcode.choose")
    }

    private var xcodeDetail: String {
        if let error = model.xcodeChooseError { return error.hasPrefix("s2arm.") ? loc.t(error) : loc.backend(error) }
        return xcodeApp.isEmpty ? loc.t("s2arm.env.xcode.none") : xcodeApp
    }
    private var xcodeApp: String {
        let dev = model.activeDeveloperDir
        return dev.hasSuffix("/Contents/Developer") ? String(dev.dropLast("/Contents/Developer".count)) : dev
    }

    private func chooseXcode() {
        let panel = NSOpenPanel()
        panel.title = loc.t("s2arm.env.xcode.panel")
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        guard LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url else { return }
        model.setXcode(url)
    }

    private func chooseLibrary() {
        guard let url = LibraryPanel.choose(loc) else { return }
        // 有游戏、选的是空文件夹才问；已有游戏库或含旧产物的文件夹由作业层直接打开 / 认领
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        // 系统自动生成的文件不算数：同作业层 layout.OS_JUNK / OS_JUNK_PREFIX（三端一份，tests/os_junk_sync_test.sh 核一致）
        let osJunk: Set<String> = [".DS_Store", "desktop.ini", "Thumbs.db"]
        guard !model.games.isEmpty, contents.allSatisfy({ osJunk.contains($0) || $0.hasPrefix("._") }) else { model.changeLibrary(to: url); return }
        let alert = NSAlert()
        alert.messageText = loc.t("s2arm.library.moveTitle")
        let place = FileManager.default.componentsToDisplay(forPath: url.path) ?? [url.path]   // 外接盘只有盘名和文件夹；内置盘层数多，只写末三层
        alert.informativeText = place.suffix(3).joined(separator: " › ") + "\n\n" + loc.t("s2arm.library.moveBody")
        alert.addButton(withTitle: loc.t("s2arm.library.moveConfirm"))
        alert.addButton(withTitle: loc.t("s2arm.library.moveEmpty"))
        alert.addButton(withTitle: loc.t("fail.confirm.cancel"))
        switch LauncherWindowPresenter.current.runAlert(alert) {
        case .alertFirstButtonReturn: model.changeLibrary(to: url, move: true)
        case .alertSecondButtonReturn: model.changeLibrary(to: url)
        default: break
        }
    }

    /// 检查项的名字与说明是作业层的定句（中文），按界面语言显示（loc.backend）；这一页有自己短句的（按检查项 id）用短句
    private func own(_ key: String) -> String? { let text = loc.t(key); return text == key ? nil : text }
    private func checkName(_ check: ToolCheck) -> String { own("s2arm.env.check." + check.id) ?? loc.backend(check.name) }
    private func fix(_ check: ToolCheck) -> String {
        let need = check.id + (check.required(for: "prepare") ? ".prepare" : ".ipa")   // Xcode、Metal：挡的是出包还是只挡 iPhone 包，照作业层说的写
        let short = check.id == "library_location" ? loc.t("s2arm.env.library.cloud")
            : check.action == "recheck" ? own("s2arm.env.fix." + check.id + ".recheck")
            : check.code == "xcode_team_pending" ? own("s2arm.env.fix.xcode_team.pending")
            : own("s2arm.env.fix." + need) ?? own("s2arm.env.fix." + check.id)
        return short ?? (groupOf(check) == "bundled" ? loc.t("s2arm.env.fix.bundled") : loc.backend(check.message))
    }

    @ViewBuilder private func row(_ check: ToolCheck) -> some View {
        let setup = check.id == "metal" && check.action == "openXcode"
        let word = check.ok ? "s2arm.env.action.downloaded" : check.id == "xcode" ? "s2arm.env.state.notInstalled" : check.id == "metal" && !setup ? "s2arm.env.state.notDownloaded"
            : check.id == "apple_team" ? "s2arm.sign.noAccount" : "s2arm.env.state.unusable"
        CardRow(setup ? "Xcode" : checkName(check), detail: setup ? loc.t("s2arm.env.fix.xcode.setup") : check.ok ? loc.t(check.required(for: "prepare") ? "s2arm.env.fix.xcode.prepare" : "s2arm.env.fix.xcode.ipa") : fix(check),
                status: status(word, check.ok, check.id)) {
            LauncherRowActions {
                if check.id == "xcode", model.chosenXcode == nil { xcodeChooseButton }
                if !check.ok { fixButton(check) }
            }
        }
    }
    /// 一列的状态，写在说明前面：不看按钮就知道现在怎样
    private func status(_ key: String, _ ok: Bool, _ id: String) -> CardRowStatus { CardRowStatus(loc.t(key), ok: ok, id: "env.state." + id) }
    /// 检查结果标题列上的一段状态
    private func state(_ text: String, _ color: Color, id: String) -> some View {
        Label(text, systemImage: color == LauncherPalette.ready ? "checkmark" : "exclamationmark.triangle").labelStyle(LauncherLabelStyle(iconSize: LauncherTheme.IconSize.small, spacing: 6))
            .font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(color).lineLimit(1).fixedSize().accessibilityIdentifier(id)
    }

    /// 出 iOS 包才要的平台组件
    private func iosPlatformRow(_ check: ToolCheck) -> some View {
        CardRow(checkName(check), detail: check.ok ? loc.t("s2arm.env.fix.ios_platform") : fix(check),
                status: status(check.ok ? "s2arm.env.action.downloaded" : check.action == "recheck" ? "s2arm.env.state.unusable" : "s2arm.env.state.notDownloaded", check.ok, "ios_platform")) {
            if !check.ok { fixButton(check) }
        }
    }

    private static let fixIcons = ["appleLogin": "person.crop.circle", "appStoreXcode": "arrow.up.right.square", "openXcode": "arrow.up.right.square", "library": "pencil", "recheck": "arrow.clockwise",
                                    "reinstall": "arrow.clockwise", "systemUpdate": "arrow.triangle.2.circlepath"]

    /// 缺的这一项怎么处理。内建组件坏了作业层不给按钮，这里给重新下载；Metal 要等 Xcode 装好才能下载，先置灰
    @ViewBuilder private func fixButton(_ check: ToolCheck) -> some View {
        let action = check.action ?? (check.id == "metal" ? "downloadMetal" : groupOf(check) == "bundled" ? "reinstall" : nil)
        if let action, let title = own("s2arm.env.action." + action) {
            Button(title, icon: Self.fixIcons[action] ?? "arrow.down.circle") {
                if action == "appleLogin" { model.openAppleLogin(host: "settings") }   // 0.6.0 Mac 推到 iPhone 的 Apple ID：S2Arm 自己的登录面板
                else if model.provider.environment.repairStep(for: action) == .chooseLibrary { chooseLibrary() }
                else { model.repair(ToolCheck(id: check.id, name: check.name, ok: false, message: check.message, action: action, group: check.group, requiredFor: check.requiredFor, code: check.code)) }
            }
            .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("env.fix." + check.id)
            .disabled(model.busy || model.checking || check.id == "metal" && check.action == nil)
        }
    }
}

/// 选游戏库的目录面板：设置里「选择游戏库」和游戏库离线横幅上的「换一个文件夹」共用这一个
enum LibraryPanel {
    @MainActor static func choose(_ loc: Localizer) -> URL? {
        let panel = NSOpenPanel()
        panel.title = loc.t("s2arm.library.choosePanel")
        panel.prompt = loc.t("s2arm.library.choosePrompt")
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard LauncherWindowPresenter.current.runPanel(panel) == .OK else { return nil }
        return panel.url
    }
}
