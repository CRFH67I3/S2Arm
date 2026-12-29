// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 致谢卡：顶栏「致谢名单」打开。三段名字：界面作者四位、开过 PR 的、只提过 Issue 的（段内按首次贡献时间），自己慢慢往上滚（CreditsWheel）；只展示，不能点。
//   名单随包带（tools/thanks_list.py 发版前更新），不连 GitHub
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
    @State private var showDisclaimer = false
    private let moves: Bool

    static let personPrefix = "credits.person."
    /// 界面作者：名字（nil = 用名单上的显示名）、账号
    private static let authors: [(name: String?, login: String)] = [("NX2Apple", "LNPANDY"), ("SkyRiN", "realskyrin"), (nil, "shenxianmq"), (nil, "nevenhsu")]

    /// `moves`：自动滚动；离屏截图测试关掉
    init(people: [Contributor] = Contributor.all, moves: Bool = true) {
        self.moves = moves
        _wheel = StateObject(wrappedValue: CreditsWheel(Self.sections(people)))
    }
    static func sections(_ people: [Contributor]) -> [(key: String, people: [CreditsPerson])] {
        func row(_ person: Contributor) -> CreditsPerson { CreditsPerson(id: personPrefix + person.login, name: person.name, login: person.login) }
        let authors = authors.map { author in
            CreditsPerson(id: personPrefix + "author." + author.login, name: author.name ?? people.first { $0.login == author.login }?.name ?? author.login, login: author.login)
        }
        return [("credits.interface", authors), ("credits.code", people.filter(\.pr).map(row)), ("credits.reports", people.filter { !$0.pr }.map(row))]
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            LauncherSheetRule()
            CreditsWall(wheel: wheel)
            LauncherSheetFooter {
                Button(loc.t("disclaimer.title")) { showDisclaimer = true }
                    .controllerButtonStyle(.launcherPillText).controllerID("credits.disclaimer")
                    .padding(.leading, -LauncherTheme.Space.small)   // 平时没有底色，字和上面的内容左缘对齐
                LauncherVersionLabel()
                Spacer(minLength: 0)
                Button(loc.t("action.close"), icon: "xmark") { dismiss() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerID("credits.close").controllerShortcut(.rightTrigger, .back)
            }
            .overlay(alignment: .center) { CreditsProgress(edge: wheel.edge, total: wheel.total).allowsHitTesting(false) }
        }
        .onExitCommand { dismiss() }
        .onAppear { wheel.moves = moves && !reduceMotion }.onChange(of: reduceMotion) { wheel.moves = moves && !$0 }
        .onChange(of: showDisclaimer) { wheel.covered = $0 }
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

private struct CreditsProgress: View {
    @ObservedObject var edge: CreditsEdge
    let total: Int
    var body: some View {
        if total > 0, edge.progress > 0 {
            Text("\(edge.progress) / \(total)")
                .font(LauncherTheme.TypeStyle.caption)
                .monospacedDigit()
                .foregroundStyle(LauncherTheme.Colors.tertiary)
                .accessibilityIdentifier("credits.progress")
        }
    }
}
