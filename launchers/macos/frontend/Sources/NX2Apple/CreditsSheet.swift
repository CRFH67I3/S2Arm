// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 致谢卡：顶栏「致谢名单」打开。三段头像：界面作者四位、开过 PR 的、只提过 Issue 的（段内按首次贡献时间），自己慢慢往上滚（CreditsWheel）。
//   名单和头像都随包带（tools/thanks_list.py 发版前更新），不连 GitHub
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct Contributor: Decodable, Identifiable {
    let login: String
    /// GitHub 上填的显示名，没填就是账号；不宜明文显示的已打码
    let name: String
    let pr: Bool
    var id: String { login }

    private struct File: Decodable { let people: [Contributor] }
    static let all: [Contributor] = {
        var url = Bundle.main.url(forResource: "contributors", withExtension: "json")
        #if DEBUG
        url = url ?? URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../Branding/contributors.json").standardizedFileURL
        #endif
        return url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.people ?? []
    }()
}

struct CreditsSheet: View {
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.padControls) private var padControls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var wheel: CreditsWheel
    @State private var asking: CreditsPerson?
    @State private var showDisclaimer = false
    @State private var disclaimerFocused = false
    private let moves: Bool

    static let personPrefix = "credits.person."
    /// 界面作者：名字（nil = 用名单上的显示名）、头像用哪个账号的、点了去哪
    private static let authors: [(name: String?, login: String, link: String)] = [
        ("NX2Apple", "LNPANDY", "https://github.com/LNPANDY/NX2Apple"), ("SkyRiN", "realskyrin", "https://x.com/skyrin1008"),
        (nil, "shenxianmq", "https://github.com/shenxianmq"), (nil, "nevenhsu", "https://github.com/nevenhsu")]

    /// `moves`：自动滚动；离屏截图测试关掉
    init(people: [Contributor] = Contributor.all, moves: Bool = true) {
        self.moves = moves
        _wheel = StateObject(wrappedValue: CreditsWheel(Self.sections(people)))
    }
    static func sections(_ people: [Contributor]) -> [(key: String, people: [CreditsPerson])] {
        func row(_ person: Contributor) -> CreditsPerson { CreditsPerson(id: personPrefix + person.login, name: person.name, login: person.login, link: "https://github.com/" + person.login) }
        let authors = authors.map { author in
            CreditsPerson(id: personPrefix + "author." + author.login, name: author.name ?? people.first { $0.login == author.login }?.name ?? author.login, login: author.login, link: author.link)
        }
        return [("credits.interface", authors), ("credits.code", people.filter(\.pr).map(row)), ("credits.reports", people.filter { !$0.pr }.map(row))]
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            LauncherSheetRule()
            CreditsWall(wheel: wheel) { asking = $0 }
            LauncherSheetFooter {
                Button(loc.t("disclaimer.title")) { showDisclaimer = true }
                    .controllerButtonStyle(TopBarTextButtonStyle(focused: disclaimerFocused)).controllerRingRadius(TopBarTextButtonStyle.height / 2).controllerID("credits.disclaimer")
                    .background { if let navigation = padControls as? LauncherPadNavigation { LauncherFocusWatch(navigation: navigation, id: "credits.disclaimer", focused: $disclaimerFocused) } }
                    .padding(.leading, -LauncherTheme.Space.small)   // 平时没有底色，字和上面的内容左缘对齐
                LauncherVersionLabel()
                Spacer(minLength: 0)
                Button(loc.t("action.close"), icon: "xmark") { dismiss() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerID("credits.close").controllerShortcut(.rightTrigger, .back)
                    .controllerPreferredFocus(true)   // 打开时焦点先在这里
            }
        }
        .onExitCommand { dismiss() }
        .onAppear { wheel.moves = moves && !reduceMotion }.onChange(of: reduceMotion) { wheel.moves = moves && !$0 }
        .onChange(of: asking != nil || showDisclaimer) { wheel.asking = $0 }
        .sheet(item: $asking) { CreditsLinkSheet(person: $0).environmentObject(loc) }
        .sheet(isPresented: $showDisclaimer) { DisclaimerSheet().environmentObject(loc) }
        .launcherSheet(.form)
        .accessibilityIdentifier("credits.sheet")
    }

    private var header: some View {
        VStack(spacing: LauncherTheme.Space.small) {
            Image(nsImage: BrandArt.wordmark).resizable().interpolation(.high).scaledToFit().frame(height: 36).accessibilityLabel("S2Arm")
            Text(loc.t("credits.thanks")).font(LauncherTheme.TypeStyle.body).multilineTextAlignment(.center).launcherWrap()
        }
        .padding(.horizontal, LauncherTheme.Space.page).padding(.top, LauncherTheme.Space.xLarge).padding(.bottom, LauncherTheme.Space.large)
        .frame(maxWidth: .infinity)
    }
}

/// 点头像：看是谁、复制主页链接
struct CreditsLinkSheet: View {
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    let person: CreditsPerson
    @State private var copied = false
    var body: some View {
        VStack(spacing: 0) {
            LauncherSheetHeading(loc.t(person.link.hasPrefix("https://x.com/") ? "credits.ask.x" : "credits.ask.github")).launcherSheetHeader()
            HStack(spacing: LauncherTheme.Space.medium) {
                ContributorAvatar(login: person.login, name: person.name)
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Text(verbatim: person.name).font(LauncherTheme.TypeStyle.detailStrong).lineLimit(1).truncationMode(.tail)
                    Text(verbatim: person.link.replacingOccurrences(of: "https://", with: "")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .launcherSheetBody()
            LauncherSheetFooter {
                Spacer(minLength: 0)
                Button(loc.t("action.close"), icon: "xmark") { dismiss() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerID("credits.ask.close").controllerShortcut(.back)
                Button(loc.t(copied ? "diag.copied" : "credits.ask.copy"), icon: copied ? "checkmark" : "doc.on.doc") { copied = SystemClipboard().write(person.link) }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerID("credits.ask.copy").controllerShortcut(.rightTrigger)
            }
        }
        .onExitCommand { dismiss() }
        .launcherSheet(.compact, height: nil)
        .accessibilityIdentifier("credits.ask")
    }
}

/// 顶栏和详细记录标题的文字按钮：平时纯文字，滑过或导航停在上面才有底色
struct TopBarTextButtonStyle: ButtonStyle {
    static let height: CGFloat = 26
    var focused = false
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        let lit = hovering || focused
        configuration.label.font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(lit ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
            .lineLimit(1).fixedSize().padding(.horizontal, LauncherTheme.Space.small).frame(height: Self.height)
            .background(Capsule(style: .circular).fill(configuration.isPressed ? LauncherTheme.Colors.active : lit ? LauncherTheme.Colors.hover : .clear))
            .contentShape(Rectangle()).onHover { hovering = $0 }
    }
}
