// S2Arm（不是上游文件）：mod 导入旁的 ⓘ（11-17 维护者：玩家不知道 mod 支持什么格式、去哪找）。鼠标移上去就展开（可以移进说明里选字、复制路径，移开收起），点一下或手柄确认固定展开 / 收起（文案 mods.help.*，分四段：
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
    @State private var inside = false   // 鼠标在说明里
    @State private var pinned = false   // 点开的：移开不收
    @EnvironmentObject private var loc: Localizer

    var body: some View {
        Button { if pinned { shown = false; pinned = false } else { shown = true; pinned = true } } label: {
            Image(systemName: "info.circle").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold))
                .foregroundStyle(hovered || shown ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .controllerButtonStyle(.launcherInfoGlyph)
        .onHover { hovered = $0; if $0 { shown = true } }
        // 从图标移到说明要经过一点空隙，等一下再收
        .task(id: hovered || inside) {
            guard shown, !pinned, !hovered, !inside, (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            shown = false
        }
        .onChange(of: shown) { if !$0 { pinned = false; inside = false } }
        .launcherPopover(isPresented: $shown) {
            ModHelpPanel(loc: loc).background(LauncherSheetGlass()).launcherText().preferredColorScheme(.dark)
            .onHover { inside = $0 }
            .launcherPopoverEscape { shown = false }
        }
        .accessibilityLabel(label).controllerID(id)
    }
}

private struct ModHelpPanel: View {
    let loc: Localizer
    @Environment(\.launcherPopoverRoom) private var room
    var body: some View { LauncherFadingScroll { ModHelpText(loc: loc) }.frame(width: 440).frame(maxHeight: min(620, room)) }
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
