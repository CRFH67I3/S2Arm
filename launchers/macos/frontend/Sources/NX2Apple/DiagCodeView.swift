// S2Arm（不是上游文件）：设置页「诊断码」一栏（#1449，作业层 pack/jobs/diagcode.py；同 Windows DiagCodeCard.cs）。
//   维护者在帖子里给的诊断码粘进来点「使用」：下次把那款推到 iPhone（或在这台 Mac 上开它）时生效一局，玩完自动失效。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct DiagCodeView: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @State private var code = ""
    @State private var said: String?
    @State private var failed = false
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            HStack(spacing: LauncherTheme.Space.info) {
                Text(s("settings.diagCode")).font(LauncherTheme.TypeStyle.section)
                LauncherInfoTip(text: s("settings.diagCode.tip"), id: "settings.diagCode.info", content: LauncherTipContent(title: s("settings.diagCode"), note: s("settings.diagCode.tip")))
                    .frame(height: LauncherTheme.IconSize.button)
            }
            HStack(spacing: LauncherTheme.Space.medium) {
                LauncherPasteField(loc.t("action.paste"), text: $code, id: "settings.diagCode.paste") {
                    TextField(s("settings.diagCode"), text: $code, prompt: Text(s("settings.diagCode.hint")).foregroundColor(LauncherTheme.Colors.placeholder))
                        .accessibilityLabel(s("settings.diagCode")).controllerID("settings.diagCode.input")
                }
                Button(s("settings.diagCode.use"), icon: "checkmark") { use() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(working || code.isEmpty)
                    .controllerID("settings.diagCode.use")
            }
            if let said {
                Text(said).font(LauncherTheme.TypeStyle.caption).foregroundStyle(failed ? LauncherPalette.warning : LauncherTheme.Colors.secondary)
                    .launcherWrap().accessibilityIdentifier("settings.diagCode.result")
            }
        }
    }

    private func s(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }   // 共享体验表文案（同 Windows T）

    private func use() {
        working = true
        Task {
            do { _ = try await model.provider.diagCodeSet(code); said = loc.t("s2arm.env.diag.done"); failed = false; code = "" }
            catch {   // 码不对用这一页自己的短句，别的原因照作业层说的
                said = (error as? JobFailure)?.code == "diag_code_invalid" ? loc.t("s2arm.env.diag.invalid") : LauncherCopy.note(loc.backend(error.localizedDescription)); failed = true
            }
            working = false
        }
    }
}
