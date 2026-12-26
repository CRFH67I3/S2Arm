// S2Arm（不是上游文件）：苹果官方工具（Xcode、Metal 组件、iOS 平台组件、Apple ID）。收在欢迎页第 1 步里，一项一行，装好的也列着；
// 不自动弹出、不挡步骤。检查和安装用的是设置「运行环境」同一套（model.checks / model.repair）。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

@MainActor struct AppleTool: Identifiable {
    enum State { case ok, needs(ToolCheck), waiting }
    let id: String, symbol: String, name: String, what: String, state: State
    /// Xcode 已经装了、只是还没打开过一次
    let xcodeInstalled: Bool
    var isOK: Bool { if case .ok = state { return true }; return false }
    var isWaiting: Bool { if case .waiting = state { return true }; return false }

    static let checkIDs: Set<String> = ["xcode", "metal", "ios_platform", "apple_team"]   // 检查项稳定 id（剃刀 M11）

    /// Xcode 还没走完首次设置时，后端把「打开 Xcode」挂在 Metal 这一项上；对玩家这是 Xcode 的事。
    static func all(_ checks: [ToolCheck], language: String) -> [AppleTool] {
        func w(_ id: String) -> String { BackendText.launcherText("welcome.tool." + id, language: language) }
        func check(_ id: String) -> ToolCheck? { checks.first { $0.id == id } }
        let xcode = check("xcode"), metal = check("metal")
        let firstLaunch = metal?.action == "openXcode"
        let ready = xcode?.ok == true && !firstLaunch
        func after(_ c: ToolCheck?, absent: State = .waiting) -> State { !ready ? .waiting : c.map { $0.ok ? .ok : .needs($0) } ?? absent }
        return [
            AppleTool(id: "xcode", symbol: "hammer", name: w("xcode.name"), what: w(firstLaunch ? "xcode.open" : "xcode.what"),
                      state: firstLaunch ? .needs(metal!) : xcode.map { $0.ok ? .ok : .needs($0) } ?? .waiting, xcodeInstalled: firstLaunch),
            AppleTool(id: "metal", symbol: "square.stack.3d.up", name: w("metal.name"), what: w("metal.what"), state: after(metal), xcodeInstalled: firstLaunch),
            AppleTool(id: "ios", symbol: "iphone", name: w("ios.name"), what: w("ios.what"), state: after(check("ios_platform")), xcodeInstalled: firstLaunch),
            // 用自己的开发者证书时作业层不出 apple_team（推到 iPhone 不用 Apple ID）：查过了却没有这一项 = 不用做
            AppleTool(id: "apple", symbol: "person.crop.circle", name: w("apple.name"), what: w("apple.what"),
                      state: after(check("apple_team"), absent: checks.isEmpty ? .waiting : .ok), xcodeInstalled: firstLaunch),
        ]
    }
}

/// 欢迎页第 1 步展开后的一项：图标、名字、用途，右边是它的按钮；装好了打勾
struct AppleToolRow: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let tool: AppleTool
    /// 手柄提交键归它（还没做完的第一项）
    let primary: Bool

    private func w(_ id: String) -> String { BackendText.launcherText("welcome.tool." + id, language: loc.lang.sharedCode) }
    private var style: LauncherSecondaryButtonStyle { LauncherSecondaryButtonStyle(capsule: true, size: .compact) }

    /// 用途；还没装的把下载大小接在后面
    private var what: String {
        guard !tool.isOK, let size = ["metal": "1", "ios": "8"][tool.id] else { return tool.what }
        return tool.what + " · " + loc.t("s2arm.welcome.tools.size").replacingOccurrences(of: "{0}", with: size)
    }

    var body: some View {
        HStack(alignment: .top, spacing: LauncherTheme.Space.medium) {   // 图标和名字同一行；按钮对整行居中
            Image(systemName: tool.symbol).font(.system(size: LauncherTheme.IconSize.row, weight: .light)).foregroundStyle(LauncherTheme.Colors.secondary)
                .frame(width: LauncherTheme.Metrics.stepMark, height: LauncherTheme.Metrics.stepMark)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.medium) {
                    Text(tool.name).font(LauncherTheme.TypeStyle.card).foregroundStyle(tool.isWaiting ? LauncherTheme.Colors.secondary : LauncherTheme.Colors.text)
                    if tool.isWaiting, tool.id != "xcode" {   // 等前一项的，写在名字右边，不另占一行
                        Spacer(minLength: 0)
                        Text(tool.xcodeInstalled ? loc.t("s2arm.welcome.tools.openFirst") : w("waiting")).font(LauncherTheme.TypeStyle.micro).foregroundStyle(LauncherTheme.Colors.tertiary)
                    }
                }
                Text(what).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
                if let job = downloading { InlineProgress(session: job).padding(.top, LauncherTheme.Space.small) }
                if let failed = failure {
                    Text(loc.backend(failed)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).launcherWrap().padding(.top, LauncherTheme.Space.xSmall)
                    ReportHint()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            action.frame(maxHeight: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var action: some View {
        switch tool.state {
        case .waiting: EmptyView()
        case .ok:   // 小字旁边的勾：不带圆框，和别处的行内勾一样大
            Image(systemName: "checkmark").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).foregroundStyle(LauncherPalette.ready).accessibilityHidden(true)
        case .needs(let check):
            if downloading != nil {
                Button(w("cancel")) { model.stop() }
                    .controllerButtonStyle(style).controllerID("tools.stop").disabled(model.session?.phase == .stopping)
            } else if tool.id == "apple" {   // 在 S2Arm 里登录，不讲 Xcode 步骤
                Button(loc.t("s2arm.welcome.tools.signIn")) { model.openAppleLogin(host: "welcome") }
                    .controllerButtonStyle(style).controllerID("tools.appleLogin").controllerShortcuts(primary ? [.rightTrigger] : [], focused: true)
            } else if model.repairQueue.contains(check) {
                Text(w("queued")).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.secondary)
            } else if let title = model.repairTitle(check, loc) {
                Button(title) { model.repair(check) }
                    .controllerButtonStyle(style).controllerID("tools." + tool.id).controllerShortcuts(primary ? [.rightTrigger] : [], focused: true).disabled(!model.canRepair(check))
            }
        }
    }

    private var downloading: JobSession? {
        guard case .needs(let c) = tool.state, let s = model.session, s.kind.rawValue == c.action else { return nil }
        return s
    }

    private var failure: String? {
        guard case .needs(let c) = tool.state, let f = model.inlineFailure, f.kind.rawValue == c.action else { return nil }
        return f.message
    }
}

extension S2ArmLauncherModel {
    /// 一项检查右边那颗按钮的字；没有能替玩家做的就没有按钮
    func repairTitle(_ check: ToolCheck, _ loc: Localizer) -> String? {
        guard let action = check.action, case let key = "s2arm.env.action." + action, case let title = loc.t(key), title != key else { return nil }
        return title
    }

    /// 已有一个下载在跑时，另一个下载可以点（排队）；别的作业在跑时不能点
    func canRepair(_ check: ToolCheck) -> Bool {
        guard let action = check.action, !checking else { return false }
        if !busy { return true }
        guard case .job = provider.environment.repairStep(for: action), let session else { return false }
        return isInline(session) && ![.keys, .importGames].contains(session.kind)
    }
}
