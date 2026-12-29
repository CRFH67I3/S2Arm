// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 找不到游戏文件夹时的弹窗：和 App 其余弹窗样式一致（替代系统 NSAlert）
struct MissingGameSheet: View {
    let game: GameSummary
    let relink: () -> Void
    let forget: () -> Void
    let cancel: () -> Void
    @EnvironmentObject var loc: Localizer

    private func txt(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(loc.t("home.missing.title"), game: game.name).launcherSheetHeader()
            LauncherSheetScroll {
                Text(txt("library.missing.body")).font(LauncherTheme.TypeStyle.section).launcherWrap()
            }
            LauncherSheetFooter {
                Button(txt("library.missing.forget"), icon: "trash") { forget() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger))
                    .controllerID("missing.forget")
                Spacer()
                Button(txt("game.cancel"), icon: "xmark") { cancel() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerShortcut(.back)
                    .controllerID("missing.cancel")
                Button(txt("library.missing.relink"), icon: "folder") { relink() }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                    .controllerID("missing.relink")
            }
        }
        .launcherSheet(.compact, height: 220)
    }
}
