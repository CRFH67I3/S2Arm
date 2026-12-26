// S2Arm（不是上游文件）：mod 导入旁的「？」（11-17 维护者：玩家不知道 mod 支持什么格式、去哪找）。鼠标移上去高亮并显示提示，点一下或手柄确认展开 / 收起说明（文案 mods.help.*，分四段：
//   支持的两类 mod、认哪几种放法、什么时候生效、不收什么、去哪找；controllerID 让手柄焦点走得到）。
//   启动设置「资源 Mod」一行（LaunchSettingsSheet）与出包页 S 级优化卡片的「导入 Mod」（SGradeCard）两处都放；Windows 同款在 ModsPage.cs ModHelp
import SwiftUI
import NXLauncher
import NXModel

struct ModHelpButton: View {
    let label: String
    let id: String
    @State private var shown = false
    @State private var hovered = false
    @EnvironmentObject private var loc: Localizer

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "questionmark.circle").font(.system(size: LauncherTheme.IconSize.button, weight: .semibold))
                .foregroundStyle(hovered ? LauncherPalette.cream : .secondary)
                .contentShape(Rectangle())
        }
        .controllerButtonStyle(.plain).controllerRingRadius(.infinity, outset: LauncherTheme.Space.xSmall)
        .onHover { hovered = $0 }
        .help(label)
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            LauncherFadingScroll { ModHelpText(loc: loc) }
            .frame(width: 440).frame(maxHeight: 620).background(LauncherWindowMaterial(raised: true)).launcherText().preferredColorScheme(.dark)
            .launcherPopoverEscape { shown = false }
        }
        .accessibilityLabel(label).controllerID(id)
    }
}

struct ModHelpText: View {
    @ObservedObject var loc: Localizer
    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            Text(loc.t("mods.help.lead")).lineSpacing(3)
            ForEach(["assets", "code", "no", "where"], id: \.self) { part in
                CardDivider(full: true)
                VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                    Text(loc.t("mods.help." + part)).font(LauncherTheme.TypeStyle.detailStrong)
                    Text(loc.t("mods.help." + part + ".body")).lineSpacing(3)
                }
            }
        }
        .font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.text).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(LauncherTheme.Space.large)
    }
}
