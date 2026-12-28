// S2Arm（不是上游文件）：出包页缺的 Apple 元件（N12）。Metal 元件缺了什么都出不了：平台卡上面一条提示；iOS 平台元件只影响 iOS：写在那张卡上。
//   都在原页下载，不跳去设置；作业做完自动重新检查，提示消失、卡片恢复可选。检查读不到（没有这一项 / 没给处理办法）时不挡。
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
        return LauncherCopy.note(loc.backend(f.1))
    }
}

/// 下载按钮；下载中换成进度（苹果的工具不报进度时只转圈），排在别的作业后面时写排队中
struct ComponentDownload: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let check: ToolCheck
    let kind: JobSession.Kind
    var compact = false

    var body: some View {
        if model.mainBusy, let session = model.session, session.kind == kind {
            HStack(spacing: LauncherTheme.Space.small) {
                LauncherSpinner()
                Text((session.progress.overall ?? session.progress.fraction).map { "\(Int($0 * 100))%" } ?? loc.t("s2arm.export.downloading")).monospacedDigit().launcherProcessing()
            }
            .font(LauncherTheme.TypeStyle.captionStrong).accessibilityIdentifier("export.component.progress")
        } else if model.repairQueue.contains(where: { $0.id == check.id }) {
            Label(loc.t("task.queued"), systemImage: "clock").font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(.secondary)
        } else {
            let again = check.action == "recheck"
            let button = Button(loc.t(again ? "s2arm.env.action.recheck" : "s2arm.env.action.downloadMetal"), icon: again ? "arrow.clockwise" : "arrow.down") { model.repair(check) }
                .controllerID("export.download." + check.id).disabled(model.checking)
            if compact { button.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)) } else { button.controllerButtonStyle(LauncherPrimaryButtonStyle()) }
        }
    }
}

struct MissingMetalRow: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer

    var body: some View {
        if let check = model.missingMetal {
            HStack(spacing: LauncherTheme.Space.medium) {
                LauncherRowIcon("puzzlepiece.extension", color: LauncherTheme.Colors.text)
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Text(loc.t("s2arm.export.need.metal")).font(LauncherTheme.TypeStyle.section).launcherWrap()
                    let failed = model.componentFailure(.downloadMetal, loc)
                    Text(failed ?? loc.t("s2arm.export.need.metal.note")).font(LauncherTheme.TypeStyle.caption)
                        .foregroundStyle(failed == nil ? LauncherTheme.Colors.secondary : LauncherPalette.danger).launcherWrap()
                }
                Spacer(minLength: LauncherTheme.Space.medium)
                ComponentDownload(model: model, check: check, kind: .downloadMetal)
            }
            .padding(LauncherTheme.Space.large).launcherTile(interactive: false)
            .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Metrics.cardRadius, style: .continuous).strokeBorder(LauncherTheme.Colors.border))
            .accessibilityElement(children: .contain).accessibilityIdentifier("export.missing.metal")
        }
    }
}
