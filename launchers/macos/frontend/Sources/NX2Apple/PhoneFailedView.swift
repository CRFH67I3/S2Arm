// S2Arm（不是上游文件）：「从 iPhone 删除」「装回上一版」没成时的整页。原先失败结果下面接着装机清单和「推到 iPhone」主按钮，
//   看着像要重新装；这里只说为什么没成、下一步做什么，主按钮是重试。
//   认得出、能继续的停法（存档没能备份……）仍由 PhoneJobPanel 问「仍然继续 / 先不」，这里只管真失败。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

extension S2ArmLauncherModel {
    /// 这款最近一次「从 iPhone 删除」没成（失败 / 中断）：装机窗只画删除的结果，不接装机清单
    func removeFailure(_ gameID: String) -> JobSession? {
        guard inlineFailure?.kind == .installRemove, let last = lastPhoneSession, last.kind == .installRemove, last.gameID == gameID else { return nil }
        return last
    }
    /// 停在「仍然继续 / 先不」，还没回答
    func removeAsking(_ session: JobSession) -> Bool { dropConfirm?.kind == .installRemove && dropConfirm?.code == session.failureCode }
}

/// 结论、原因、下一步；要先登录 Apple ID 才做得下去的，就在这里登录
struct PhoneFailure: View {
    @ObservedObject var model: S2ArmLauncherModel
    let title: String
    let session: JobSession
    /// 登录弹窗挂在哪个窗上（openAppleLogin）
    let host: String
    @EnvironmentObject var loc: Localizer

    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.section) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(title).font(LauncherTheme.TypeStyle.title).foregroundStyle(LauncherPalette.danger).accessibilityIdentifier("phone.failed.title")
                ForEach([session.message, session.suggestion].filter { !$0.isEmpty }, id: \.self) { line in
                    Text(loc.backend(line)).font(LauncherTheme.TypeStyle.body).foregroundStyle(.secondary).launcherWrap().textSelection(.enabled)
                }
            }
            if let reason = session.failureCode.flatMap({ S2ArmLauncherModel.appleLoginCodes[$0] ?? nil }) {
                Button { model.openAppleLogin(host: host, reason: reason) } label: {
                    Label(BackendText.launcherText("install.login.open", language: loc.lang.sharedCode), systemImage: "person.crop.circle")
                }
                .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("phone.failed.appleLogin")
            }
            ReportHint()
        }
    }
}

/// 故障报修 · 关闭 · 重试。`retry` 为空时不给重试（正在问「仍然继续 / 先不」，报修也收起）
struct PhoneFailedFooter: View {
    @ObservedObject var model: S2ArmLauncherModel
    let session: JobSession
    let close: () -> Void
    let retry: (() -> Void)?
    @EnvironmentObject var loc: Localizer

    var body: some View {
        LauncherSheetFooter {
            if retry != nil { CopyReportButton(model: model, gameID: session.gameID, operations: [session.kind.rawValue], fallback: session.message) }
            Spacer()
            Button(loc.t("action.close"), action: close).controllerButtonStyle(LauncherSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction).controllerShortcut(.back).controllerID("phone.failed.close")
            if let retry {
                Button(BackendText.launcherText("phone.retry", language: loc.lang.sharedCode), action: retry)
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .controllerShortcut(.rightTrigger).disabled(model.phoneBusy).controllerID("phone.failed.retry")
            }
        }
    }
}
