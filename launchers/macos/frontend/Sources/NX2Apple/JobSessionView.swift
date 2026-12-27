// S2Arm（不是上游文件）：一个作业进行中的页面（一局、准备运行、打 iPhone 包、装到 iPhone、导入、一键处理环境）。
// 显示作业的阶段与事件、进度（第几步 / 本阶段计数与进度条 / 按实测速率算的剩余时间，JobProgress）、停止；作业结束后显示结局（iPhone 包可在访达里显示），回库。
// 阶段名、日志行是作业层的中文原句，按界面语言经 loc.backend 显示（适配层 BackendText）。
// 卡片样式沿用 NXLauncher（LauncherPalette / LauncherSecondaryButtonStyle / LauncherHeroActionLabel）。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct JobSessionView: View {
    @ObservedObject var model: S2ArmLauncherModel
    let covers: CoverCache
    @EnvironmentObject var loc: Localizer
    let session: JobSession

    private var finished: JobOutcome.State? {
        if case .finished(let state) = session.phase { return state }
        return nil
    }

    /// 一局用 s2arm.play.*（同第一刀）；别的作业用 s2arm.job.*，完成那一条按作业说做成了什么。
    private var statusText: String {
        let play = session.kind == .play
        switch session.phase {
        case .running: return loc.t(play ? "s2arm.play.running" : "s2arm.job.running")
        case .stopping: return loc.t(play ? "s2arm.play.stopping" : "s2arm.job.stopping")
        case .finished(.completed): return play ? loc.t("s2arm.play.completed") : Self.text(loc, "s2arm.job.done." + session.kind.rawValue, fallback: "s2arm.job.done")
        case .finished(.cancelled): return loc.t(play ? "s2arm.play.cancelled" : "s2arm.job.cancelled")
        case .finished(.failed), .finished(.paused): return loc.t(play ? "s2arm.play.failed" : "s2arm.job.failed")   // paused：出包会话按「没全成」收尾，不会停在它
        case .finished(.interrupted): return loc.t(play ? "s2arm.play.interrupted" : "s2arm.job.interrupted")
        }
    }

    private var statusColor: Color {
        switch session.phase {
        case .running, .stopping: return LauncherTheme.Colors.progress
        case .finished(.completed): return LauncherPalette.ready
        case .finished(.cancelled): return LauncherPalette.unbuilt
        case .finished: return LauncherPalette.danger
        }
    }

    /// 文案查不到时退回通用句，不把键名上屏（11-11 截图里露出 S2ARM.JOB.DONE.INSTALLUPDATE）；各作业类型都有文案由单测守着
    static func text(_ loc: Localizer, _ key: String, fallback: String) -> String {
        let s = loc.t(key)
        return s == key ? loc.t(fallback) : s
    }

    var body: some View {
        if session.isPhoneJob { phonePage } else if session.kind == .installTV || session.kind == .exportTV { AppleTVJobPage(model: model, covers: covers, session: session) } else { generalPage }
    }

    /// 第一次装好 S2Arm：信任开发者那一步 + 接下来回游戏库点「导出…」（不然新手装完 App 不知道游戏怎么进去）
    private var shellNotes: [String] {
        guard session.kind == .installUpdate, finished == .completed, model.shellFirstInstall else { return [] }
        let lang = loc.lang.sharedCode
        let trust = model.installTrustName.isEmpty ? BackendText.launcherText("install.done.trust", language: lang)
            : model.trustNamedText(language: lang)
        return [trust, BackendText.launcherText("exportsheet.shell.next", language: lang)]
    }

    private var jobTitle: String { Self.text(loc, "s2arm.job.title." + session.kind.rawValue, fallback: "s2arm.job.running") }
    /// 对着什么做：游戏名；一键处理环境的作业是检查项名（作业层原句）。和标题一样就不再写
    private var subject: String {
        let name = [.downloadMetal, .downloadIosPlatform, .installDotnet].contains(session.kind) ? loc.backend(session.name) : session.name
        return name == jobTitle ? "" : name
    }

    /// 手机作业：统一的三态结局（PhoneJobPanel），下面一排按钮
    private var phonePage: some View {
        VStack(spacing: 0) {
            LauncherScroll {
                PhoneJobPanel(model: model, session: session, notes: shellNotes)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, LauncherTheme.Metrics.libraryInset)
                    .padding(.top, 32).padding(.bottom, 48)
            }
            Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1)
            HStack(spacing: LauncherTheme.Space.small) {
                Spacer(minLength: 0)
                if finished == nil {   // 手机作业在手机槽（出包等主槽作业可同时跑）：取消 / 返回只动手机槽
                    Button { model.stopPhone() } label: { Label(loc.t("s2arm.job.cancel"), systemImage: "stop.fill") }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true))
                        .disabled(session.phase == .stopping)
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    let back = Button { model.backFromPhone() } label: { Label(loc.t("s2arm.play.back"), systemImage: "square.grid.2x2") }
                    Group {   // 上面已有主按钮（登录 / 重试 / 继续 / 更新老款）时，返回是次要按钮
                        if finished == .cancelled || (finished == .completed && model.phoneOutcome?.legacy.isEmpty != false) { back.controllerButtonStyle(LauncherPrimaryButtonStyle(prominent: true)) }
                        else { back.controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)) }
                    }
                        .keyboardShortcut(.defaultAction)
                        .controllerShortcut(.rightTrigger, .back)
                }
            }
            .launcherPageFooter()
            .frame(maxWidth: .infinity)
        }
    }

    private var generalPage: some View {
        VStack(spacing: 0) {
            LauncherScroll {
            VStack(alignment: .leading, spacing: 24) {
                // 先写在做什么，再写做到哪：和装到 iPhone、出包同一个顺序；结束后标题前面是结果图标
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    if finished == nil { Text(jobTitle).font(LauncherTheme.TypeStyle.title).accessibilityAddTraits(.isHeader) }
                    else { SessionStatusLine(text: finished == .completed ? statusText : jobTitle + " · " + statusText, color: statusColor, finished: finished) }
                    HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.small) {
                        if finished == nil {
                            Circle().fill(statusColor).frame(width: 9, height: 9)
                            Text(statusText).font(LauncherTheme.TypeStyle.section).foregroundStyle(statusColor)
                        }
                        if !subject.isEmpty { Text((finished == nil ? "· " : "") + subject).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary) }
                    }
                    .lineLimit(1).padding(.leading, finished == nil ? 0 : ResultLayout.indent)
                    if !session.stage.isEmpty, finished == nil {   // 结束了就不再挂最后一个阶段名；阶段会换：固定一行，下面不跟着跳
                        Text(loc.backend(session.stage)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).lineLimit(1).help(loc.backend(session.stage))
                    }
                }
                if finished == nil, session.kind != .play { progress }
                if case .finished(let state) = session.phase, state == .failed || state == .interrupted {
                    CopyReportButton(model: model, gameID: session.gameID, operations: [], fallback: session.message)
                    ReportHint()
                }
                Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1).accessibilityHidden(true)
                JobDetails(session: session)
            }
            .frame(maxWidth: LauncherTheme.Metrics.pageWidth, alignment: .leading)
            .padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.top, 32).padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1)
            HStack(spacing: LauncherTheme.Space.small) {
                Spacer(minLength: 0)
                if finished == nil {
                    Button { if session.kind == .play { model.stopPlay() } else { model.stop() } } label: {   // 一局在游戏槽，停它走 stopPlay
                        Label(loc.t(session.kind == .play ? "s2arm.play.stop" : "s2arm.job.cancel"), systemImage: "stop.fill")
                    }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true))
                    .disabled(session.phase == .stopping)
                    .keyboardShortcut(".", modifiers: .command)
                } else {
                    if let reveal = session.reveal, finished == .completed {
                        Button { revealInFinder(reveal) } label: { Label(loc.t("s2arm.job.reveal"), systemImage: "folder") }
                            .controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true))
                    }
                    Button { model.backToLibrary() } label: { Label(loc.t("s2arm.play.back"), systemImage: "square.grid.2x2") }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .controllerShortcut(.rightTrigger, .back)
                }
            }
            .launcherPageFooter()
            .frame(maxWidth: .infinity)
        }
    }

    /// 第几步 · 本阶段已用 · 还剩；有总量时加进度条与计数。
    @ViewBuilder private var progress: some View {
        let p = session.progress
        VStack(alignment: .leading, spacing: 8) {
            if let fraction = p.fraction ?? p.overall {
                LauncherProgressBar(value: fraction)
            }
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let parts = [p.index.flatMap { i in p.count.flatMap { $0 > 1 ? String(format: loc.t("s2arm.job.step"), i, $0) : nil } },
                             p.fraction.map { "\(Int($0 * 100))%" }, p.countText.isEmpty ? nil : p.countText,
                             p.rateText.isEmpty ? nil : p.rateText,
                             p.clock(at: timeline.date, left: loc.t("prog.eta"))]
                Text(parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(LauncherTheme.TypeStyle.detail).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)   // 每秒变：不换行，下面不跟着跳
            }
        }
    }
}
