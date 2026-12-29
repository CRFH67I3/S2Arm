// S2Arm（不是上游文件）：出包页缺的 Apple 元件（N12）。Metal 元件缺了什么都出不了：平台卡上面一条提示；iOS 平台元件只影响 iOS：写在那张卡上。
//   都在原页下载，不跳去设置；作业做完自动重新检查，提示和卡片写已装好，下次打开才不显示。检查读不到（没有这一项 / 没给处理办法）时不挡。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

extension S2ArmLauncherModel {
    /// 确定缺、这里就能处理的那一项；recheck = 已经下载、还没就绪，点了重新检查
    private func missing(_ id: String, _ actions: Set<String>) -> ToolCheck? {
        checks.first { $0.id == id && !$0.ok && actions.contains($0.action ?? "") }
    }
    var missingMetal: ToolCheck? { missing("metal", ["downloadMetal"]) }
    var missingIOS: ToolCheck? { missing("ios_platform", ["downloadIosPlatform", "recheck"]) }
    /// 勾着的平台里现在出得了的：缺 iOS 平台元件时先不算 iOS，勾选留着，下载好就回来
    var readyTargets: [ExportPlatform] { exportTargets.filter { $0 != .ios || missingIOS == nil } }

    /// 刚才在这页上的下载没成：一句原因
    func componentFailure(_ kind: JobSession.Kind, _ loc: Localizer) -> String? {
        guard let f = inlineFailure, f.0 == kind else { return nil }
        if let short = Self.componentReasons.first(where: { f.1.hasPrefix($0.key) }) { return loc.t(short.value) }
        return LauncherCopy.note(loc.backend(f.1))
    }
    /// 作业层的原句会重复标题（下不了 Metal 组件），或说的是出包（准备这个游戏）：这里换成一句短的
    private static let componentReasons = ["下不了 Metal 组件": "s2arm.export.failed.offline", "磁盘空间不够": "s2arm.export.failed.disk"]
    /// 正在下载这一种组件的作业
    func componentJob(_ kind: JobSession.Kind) -> JobSession? { mainBusy && session?.kind == kind ? session : nil }
}

/// 下载中的一行小字：还剩多久 · 上次前进多久前（有没有卡住看这个）。苹果的工具没报进度时没有这两个数，写大小和已经下了多久
struct ComponentProgressNote: View {
    @EnvironmentObject var loc: Localizer
    let session: JobSession
    let gigabytes: Int

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { line(at: $0.date) }
            .font(LauncherTheme.TypeStyle.caption).monospacedDigit().foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
            .accessibilityIdentifier("export.component.note")
    }

    private func line(at now: Date) -> Text {
        let p = session.progress
        guard p.fraction != nil else {
            let spent = now.timeIntervalSince(session.started)
            return TaskFigure.inline(loc.t("s2arm.export.getting.size").replacingOccurrences(of: "{1}", with: "\(gigabytes)"),
                                     TaskFigure.exact(spent < 60 ? spent : (spent / 60).rounded(.down) * 60, loc))
        }
        let left = p.stepLeft(at: now).flatMap { $0 >= 1 ? TaskFigure.inline(loc.t("prog.eta").replacingOccurrences(of: "%@", with: "{0}"), TaskFigure.about($0, loc)) : nil }
        let since = p.sinceAdvance(at: now).map { TaskFigure.inline(BackendText.launcherText("export.step.advanced", language: loc.lang.sharedCode), TaskFigure.exact(max(1, $0), loc)) }
        let parts = [left, since].compactMap { $0 }
        return parts.dropFirst().reduce(parts.first ?? Text(verbatim: " ")) { $0 + Text(verbatim: " · ") + $1 }
    }
}

/// 下载按钮；下载中换成百分比（苹果的工具不报进度时只转圈，标题已经写着正在下载），排在别的作业后面时写排队中
struct ComponentDownload: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let check: ToolCheck
    let kind: JobSession.Kind
    var compact = false

    var body: some View {
        if let session = model.componentJob(kind) {
            HStack(spacing: LauncherTheme.Space.small) {
                LauncherSpinner()
                if let part = session.progress.fraction { Text("\(Int(part * 100))%").monospacedDigit().launcherProcessing() }
            }
            .accessibilityElement(children: .combine).accessibilityLabel(loc.t("s2arm.export.downloading"))
            .font(LauncherTheme.TypeStyle.captionStrong).accessibilityIdentifier("export.component.progress")
        } else if model.repairQueue.contains(where: { $0.id == check.id }) {
            Label(loc.t("task.queued"), systemImage: "clock").font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(.secondary)
        } else {
            let again = check.action == "recheck", failed = model.componentFailure(kind, loc) != nil
            let button = Button(loc.t(again ? "s2arm.env.action.recheck" : failed ? "fail.retry" : "s2arm.env.action.downloadMetal"), icon: again || failed ? "arrow.clockwise" : "arrow.down") { model.repair(check) }
                .controllerID("export.download." + check.id).disabled(model.checking)
            if compact { button.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)) } else { button.controllerButtonStyle(LauncherPrimaryButtonStyle()) }
        }
    }
}

struct MissingMetalRow: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer

    var body: some View {
        let check = model.missingMetal
        if check != nil || model.componentsReady.contains(.downloadMetal) {
            HStack(spacing: LauncherTheme.Space.medium) {
                LauncherRowIcon(check == nil ? "checkmark" : "puzzlepiece.extension", color: check == nil ? LauncherPalette.ready : LauncherTheme.Colors.text)
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    let job = check == nil ? nil : model.componentJob(.downloadMetal), failed = check == nil ? nil : model.componentFailure(.downloadMetal, loc)
                    Text(loc.t("s2arm.export." + (check == nil ? "ready" : job != nil ? "getting" : failed != nil ? "failed" : "need") + ".metal")).font(LauncherTheme.TypeStyle.section).launcherProcessing(job != nil).launcherWrap()
                    if let job { ComponentProgressNote(session: job, gigabytes: 1) } else {
                        Text(failed ?? loc.t(check == nil && !model.readyTargets.isEmpty ? "s2arm.export.ready.metal.note" : "s2arm.export.need.metal.note")).font(LauncherTheme.TypeStyle.caption)
                            .foregroundStyle(failed == nil ? LauncherTheme.Colors.secondary : LauncherPalette.danger).launcherWrap()
                    }
                }
                Spacer(minLength: LauncherTheme.Space.medium)
                if let check { ComponentDownload(model: model, check: check, kind: .downloadMetal) }
            }
            .padding(LauncherTheme.Space.large).launcherTile(interactive: false)
            .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Metrics.cardRadius, style: .continuous).strokeBorder(LauncherTheme.Colors.border))
            .accessibilityElement(children: .contain).accessibilityIdentifier("export.missing.metal")
        }
    }
}
