// S2Arm（不是上游文件）：装到 iPhone 前的清单（installCheck 作业：iPhone 版做好了没有、签名团队、连上 / 信任 / 开发者模式），
// 每几秒重查一次（玩家在手机上点信任、开开发者模式后自动打勾），iPhone 版做好就能点「开始装」，其余项只提示（install 作业，跑在作业页、可停）。
// 卡片同 NXLauncher（CardGroup / CardRow）。
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct InstallView: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    let gameID: String
    var onOpenSettings: (() -> Void)? = nil

    /// 清单还有事要做时高一点
    /// 清单查完有没有缺的都一样高：几秒查一次，不让底栏跟着跳
    private static let height: CGFloat = 550

    private var game: GameSummary? { model.games.first { $0.id == gameID } }
    private static let pollSeconds: UInt64 = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                LauncherSheetHeading(loc.t(model.installKey("s2arm.install.title")), game: game?.name ?? "")
                // 每隔几秒自动再查一次：上次没查成就一直写着，不和转圈换来换去
                if let error = model.installError { LauncherSheetStatus(text: loc.t("sheet.status.check"), reason: error, hint: model.hints[error] ?? "", id: "install.status") }
                else if model.installChecking { LauncherSpinner() }
            }
            .launcherSheetHeader()
            ScrollViewReader { proxy in
            LauncherSheetScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.section) {
                    // 装到哪台：和出包页同一行；选过的那台不在线时如实说、让玩家改选（清单只看这台、每次现查）。清单「选设备」点过来时亮边框
                    TargetDeviceRow(model: model).onChange(of: model.installDeviceID) { _ in model.pickDeviceFocus = false; model.checkInstall(gameID) }
                        .padding(model.pickDeviceFocus ? 8 : 0)
                        .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Radius.control).strokeBorder(LauncherTheme.Colors.focus, lineWidth: model.pickDeviceFocus ? 1.5 : 0))
                        .id(Self.deviceRowID)
                    // 这款推成通用 S2Arm 里的一款还是独立 App（0.6.3）：缺省跟随设置，单款可改
                    if let game {
                        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                            InstallLayoutRow(model: model, gameId: game.id)
                            if model.installMode.layout(for: game.id) == "shell" { LauncherNote(loc.t("install.container.title"), loc.t("install.container.note")) }
                        }
                    }
                    if let pending = model.installReadiness?.items.filter({ !$0.ok }), !pending.isEmpty {   // 都准备好了就不占地方，只列还差的
                        CardGroup(loc.t("s2arm.install.checklist")) {
                            ForEach(pending) { item in
                                CardRow(loc.backend(item.title), detail: loc.backend(item.detail), dot: dot(item)) {
                                    // 按钮只按作业层给的动作 / 官方网页画（落点表 install_landing），点了走同一个派发（控制口 /install-action 也走它）；
                                    //   只是去出包页 / 登录 / 看说明 / 开网页，别的作业在跑也不置灰
                                    if let action = item.action, S2ArmLauncherModel.installActions.contains(action) {
                                        Button(actionTitle(action), icon: "arrow.right.circle") { model.performInstallAction(action, gameId: gameID) }
                                            .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("install.action." + item.id)
                                    } else if let url = item.url.flatMap(URL.init(string:)) {
                                        Button(text("action.open_official"), icon: "arrow.up.right.square") { NSWorkspace.shared.open(url) }
                                            .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("install.url." + item.id)
                                    }
                                }
                                if item.id != pending.last?.id { CardDivider() }
                            }
                        }
                    }
                }
            }
            .onChange(of: model.pickDeviceFocus) { on in if on { withAnimation { proxy.scrollTo(Self.deviceRowID, anchor: .top) } } }
            .onAppear { if model.pickDeviceFocus { proxy.scrollTo(Self.deviceRowID, anchor: .top) } }
            }
            LauncherSheetFooter {
                // 已排队（手机上一个作业没完 / 这款正在出包）：说一句，出完 / 前一个装完自动接着装
                Text(queued ? text("install.queued") : loc.t("s2arm.install.note")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).lineLimit(3)
                    .accessibilityIdentifier(queued ? "install.queued" : "install.note")
                Spacer(minLength: 8)
                if let ipa = model.installReadiness?.ipaPath, !ipa.isEmpty {
                    Button(loc.t("s2arm.export.revealIpa"), icon: "folder") { model.revealIpa(ipa) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).accessibilityIdentifier("install.revealIpa").controllerShortcut(.secondary)
                }
                Button(loc.t("s2arm.job.cancel"), icon: "xmark") { dismiss() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerShortcut(.rightTrigger, .back, focused: true)
                Button(queued ? text("install.start.queued") : loc.t("s2arm.install.start"), icon: "iphone") {
                    if let game { model.clearInlineFailure(); model.install(game); dismiss(); model.openTasks(kind: .install, gameID: game.id) }
                }
                .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                // 不按清单置灰（维护者 11-11：玩家主动点装机不许前端挡）：清单可能是旧的（在外面登录好、插好线回来仍灰），
                // 真做不下去的（没出 iPhone 版、没连设备、签名失败）作业层开头自己判、回真实原因。
                // 别的作业在跑不挡（11-16 维护者「出包时也能装别的游戏」）：手机上一个作业没完 / 这款正在出包就排队，只有这款已排上时置灰
                .disabled(queued)
                .opacity(queued ? 0.45 : 1)
            }
        }
        .onExitCommand { dismiss() }
        .task {
            // 开着、且启动器在前台时每几秒问一次（玩家插手机 / 点信任后界面自己变过来）；切到别的程序就不问（剃刀 M5：原先后台也一直起作业），
            //   切回来立刻问一次（下面 didBecomeActive）；关掉页面 Task 自动取消
            while !Task.isCancelled {
                if NSApp.isActive { model.checkInstall(gameID) }
                try? await Task.sleep(nanoseconds: Self.pollSeconds * 1_000_000_000)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.checkInstall(gameID)
        }
        .onAppear {
            model.installViewOpen = gameID
        }
        .onDisappear {
            if model.installViewOpen == gameID { model.installViewOpen = nil }
            model.installHelp = nil; model.pickDeviceFocus = false
            if model.appleLoginHost == "install" { model.closeAppleLogin() }
        }
        // 清单动作要离开装机窗（去出包页 / 去设置的证书一栏）：先关自己，再去；去设置的关掉后回到这里（同原先「去设置」）
        .onChange(of: model.installLeave) { leave in
            guard let leave else { return }
            if case .settings = leave { onOpenSettings?() }
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.applyInstallLeave(leave) }
        }
        // 信任 / 开发者模式怎么做：说明就是清单这一项的那句（作业层 S_TRUST / S_DEV_MODE）
        .alert(helpItem.map { loc.backend($0.title) } ?? "", isPresented: Binding(get: { model.installHelp != nil }, set: { if !$0 { model.installHelp = nil } })) {
            Button(text("install.help.ok")) { model.installHelp = nil }.keyboardShortcut(.defaultAction)
        } message: { Text(helpItem.map { loc.backend($0.detail) } ?? "") }
        .appleLoginSheet(model, host: "install")
        .launcherSheet(.form, height: Self.height)
        .font(LauncherTheme.TypeStyle.detail)
        .preferredColorScheme(.dark)
        .tint(LauncherPalette.cream)
    }

    private var queued: Bool { model.phoneQueued(gameID) }
    private static let deviceRowID = "install.deviceRow"
    /// 说明弹窗对应的清单项（trustHelp → trusted，developerModeHelp → developerMode）
    private var helpItem: InstallItem? { model.installReadiness?.items.first { $0.action != nil && $0.action == model.installHelp } }
    /// 按钮文案：落点表给了共享文案键的用它（两端同一句）；表里写 null 的是 Mac 自画的这几个
    private func actionTitle(_ action: String) -> String {
        if let key = BackendText.installLandingActions[action] ?? nil { return text(key) }
        switch action {
        case "appleLogin": return text("install.login.open")
        case "pickDevice": return text("install.action.pickDevice")
        default: return text("install.action.howTo")   // trustHelp / developerModeHelp
        }
    }
    private func text(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }

    private func dot(_ item: InstallItem) -> Color {
        item.ok ? LauncherPalette.ready : (item.waiting ? LauncherPalette.unbuilt : LauncherPalette.warning)
    }
}
