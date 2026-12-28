// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 免责声明与技术授权来源：致谢卡底栏打开的弹窗，和菜单「关于 S2Arm」窗口，两处用同一份文字（l10n 的 disclaimer.*）
import SwiftUI
import NXCore
import NXModel
import NXLauncher

enum Disclaimer {
    static let clauses = 1 ... 10
    /// 名字不翻译；说明在 disclaimer.source.<键>
    static let sources = [("S2Arm", "s2arm"), ("NX2Apple", "nx2apple"), ("nxnative", "nxnative"), ("Ryujinx", "ryujinx"), ("D2R-Mobile", "d2r"), ("Manrope", "manrope")]
    static let fullList = URL(string: "https://github.com/jhaizhou-ops/S2Arm/blob/main/THIRD_PARTY_LICENSES.md")!

    static func heading(_ clause: Int, _ text: (String) -> String) -> String { "\(clause). " + text("disclaimer.\(clause).title") }
}

/// 十条声明，最下面是技术授权和来源
private struct DisclaimerText: View {
    @EnvironmentObject var loc: Localizer
    /// 页头没写「免责声明」的（关于窗口），标题放在内容最前面
    var titled = false
    var body: some View {
        LauncherSheetScroll {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                if titled { Text(loc.t("disclaimer.title")).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.text).accessibilityAddTraits(.isHeader) }
                ForEach(Disclaimer.clauses, id: \.self) { clause in
                    VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                        Text(verbatim: Disclaimer.heading(clause, loc.t)).font(LauncherTheme.TypeStyle.captionStrong).launcherWrap().accessibilityAddTraits(.isHeader)
                        Text(loc.t("disclaimer.\(clause).body")).fixedSize(horizontal: false, vertical: true)   // 长段落排满整行
                    }
                }
                Text(loc.t("disclaimer.sources")).font(LauncherTheme.TypeStyle.captionStrong).padding(.top, LauncherTheme.Space.medium).accessibilityAddTraits(.isHeader)
                ForEach(Disclaimer.sources, id: \.0) { name, key in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(verbatim: name).font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(LauncherTheme.Colors.text).frame(width: 108, alignment: .leading)
                        Text(loc.t("disclaimer.source." + key)).launcherWrap()
                    }
                }
            }
            .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).textSelection(.enabled)
        }
    }
}

/// 底栏左边的版本号：可以选取复制
struct LauncherVersionLabel: View {
    var body: some View {
        Text(verbatim: LauncherView.displayVersion).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.tertiary).monospacedDigit().textSelection(.enabled)
    }
}

private struct DisclaimerFooter: View {
    @EnvironmentObject var loc: Localizer
    /// 左边写版本号（关于窗口）；和致谢卡底栏同一个位置
    var version = false
    let close: () -> Void
    var body: some View {
        LauncherSheetFooter {
            if version { LauncherVersionLabel() }
            Spacer(minLength: 0)
            Button(loc.t("disclaimer.full"), icon: "arrow.up.right.square") { NSWorkspace.shared.open(Disclaimer.fullList) }
                .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("disclaimer.full")
            Button(loc.t("action.close"), icon: "xmark") { close() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction).controllerID("disclaimer.close").controllerShortcut(.rightTrigger, .back)
        }
    }
}

struct DisclaimerSheet: View {
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            LauncherSheetHeading(loc.t("disclaimer.title")).launcherSheetHeader()
            DisclaimerText()
            DisclaimerFooter { dismiss() }
        }
        .onExitCommand { dismiss() }
        .launcherSheet(.compact, height: 482)
        .accessibilityIdentifier("disclaimer.sheet")
    }
}

/// 关于窗口：图标、名字，下面是同一份声明，版本号在底栏左边。系统自带的关于窗口文字框很窄、不能调，放不下这么长的内容
struct AboutPage: View {
    @EnvironmentObject var loc: Localizer
    let name: String
    let close: () -> Void
    static let size = CGSize(width: LauncherSheetSize.compact.width, height: 620)
    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: LauncherTheme.Space.xSmall) {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 72, height: 72).accessibilityHidden(true)
                Text(verbatim: name).font(LauncherTheme.TypeStyle.panelTitle).accessibilityAddTraits(.isHeader)
                Text(loc.t("about.tagline")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary)
            }
            .frame(maxWidth: .infinity).padding(.top, LauncherTheme.Space.page).padding(.bottom, LauncherTheme.Space.large)
            LauncherSheetRule()
            DisclaimerText(titled: true)
            DisclaimerFooter(version: true, close: close)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .font(LauncherTheme.TypeStyle.detail).launcherText().tint(LauncherPalette.cream).labelStyle(LauncherLabelStyle())
        .background(LauncherSheetGlass()).preferredColorScheme(.dark)
        .accessibilityIdentifier("about.page")
    }
}

/// 应用菜单的「关于」：标题和内容跟着 App 语言；已经开着就换到最前面
public struct S2ArmAboutMenu: View {
    private let name: String
    @AppStorage("appLanguage") private var language = ""
    @MainActor private static var window: NSWindow?
    public init(name: String) { self.name = name }
    public var body: some View {
        Button(Self.title(name, Lang.find(language) ?? .device())) { Self.open(name: name, language: Lang.find(language) ?? .device()) }
    }
    static func title(_ name: String, _ lang: Lang) -> String { L10n.string("about.menu", lang).replacingOccurrences(of: "{0}", with: name) }

    @MainActor static func open(name: String, language: Lang) {
        let panel = window ?? NSWindow(contentRect: CGRect(origin: .zero, size: AboutPage.size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        if window == nil {
            panel.isReleasedWhenClosed = false; panel.titleVisibility = .hidden; panel.titlebarAppearsTransparent = true; panel.isMovableByWindowBackground = true
            panel.isOpaque = false; panel.backgroundColor = .clear; panel.appearance = NSAppearance(named: .darkAqua)
            panel.isRestorable = false; panel.isExcludedFromWindowsMenu = true
            panel.setContentSize(AboutPage.size); panel.center(); window = panel
        }
        panel.title = title(name, language)
        if !panel.isVisible {   // 每次打开都从头看，语言也用现在的
            let host = NSHostingView(rootView: AboutPage(name: name) { [weak panel] in panel?.close() }.ignoresSafeArea().environmentObject(Localizer(language)))
            host.sizingOptions = []; panel.contentView = host
        }
        panel.makeKeyAndOrderFront(nil)
    }
}
