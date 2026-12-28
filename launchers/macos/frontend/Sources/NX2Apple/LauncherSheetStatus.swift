// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXCore
import NXModel
import NXLauncher

/// 弹窗标题右边的进度：在做什么、到第几项，加一小条进度条。还不知道一共几项时进度条来回走
struct LauncherSheetProgress: View {
    let text: String
    var value: Double?
    let id: String

    var body: some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Text(text).font(LauncherTheme.TypeStyle.detail).monospacedDigit().lineLimit(1).launcherProcessing().accessibilityIdentifier(id)
            LauncherProgressBar(value: value == 0 ? nil : value).frame(width: 120)   // 一项都还没做完：已填的那段是空的，亮光没地方走，改成来回走的那种
        }
        .fixedSize()
        .frame(height: LauncherTheme.IconSize.button)   // 不撑高标题那一行
    }
}

/// 弹窗标题那一行最右边的状态：一个短词，原因和办法收在旁边的 ⓘ 里。不占内容的高度，出现和消失都不推动下面的东西
struct LauncherSheetStatus: View {
    let text: String
    /// 原因、怎么办：作业层原句，这里翻
    var reason = "", hint = ""
    var ok = false
    let id: String
    @EnvironmentObject private var loc: Localizer

    var body: some View {
        let color = ok ? LauncherPalette.ready : LauncherPalette.danger
        HStack(spacing: LauncherTheme.Space.xSmall) {
            Label { Text(text).lineLimit(1) } icon: { Image(systemName: ok ? "checkmark" : "exclamationmark.triangle") }
                .font(LauncherTheme.TypeStyle.detail).labelStyle(LauncherLabelStyle(iconSize: LauncherTheme.IconSize.small)).foregroundStyle(color)
                .accessibilityIdentifier(id)
            if !reason.isEmpty {
                let busy = hint == S2ArmLauncherModel.libraryBusy
                let content = LauncherTipContent(title: busy ? loc.t("sheet.busy") : loc.backend(reason),
                                                 lead: busy ? loc.t("sheet.busy.hint") : hint.isEmpty ? "" : loc.backend(hint))
                LauncherInfoTip(text: content.text, id: id + ".info", content: content)
            }
        }
        .fixedSize()
        .frame(height: LauncherTheme.IconSize.button)   // 不撑高标题那一行
    }
}
