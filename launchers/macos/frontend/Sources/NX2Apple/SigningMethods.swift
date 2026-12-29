// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 签名方式三选一：新设备默认、一台设备的签署管理、导出弹窗第 1 步都用它。账号和团队在 Apple ID 下面的面板里，选了 Apple ID 才有。
/// Apple TV 直接选团队，不用这个
struct SigningMethods: View {
    /// Apple ID 用哪个账号、哪个团队
    struct Account {
        /// 空 = 还没登录
        var name = ""
        var team: DeviceSigning.Team?
        /// 正在向苹果问团队
        var expired = false, checking = false
        var ready: Bool { !name.isEmpty && !expired }
    }
    struct Certificate {
        var imported = false
        var note = "", color: Color?
        var importTitle = ""
    }
    let mode: PhoneOverview.SignMode, account: Account, cert: Certificate
    /// 控件号开头
    let id: String
    let pick: (PhoneOverview.SignMode) -> Void
    /// 登录、换账号同一个入口
    let login: () -> Void
    /// nil = 团队只显示，不能换
    var changeTeam: (() -> Void)?
    /// 几张证书时换一张
    var changeCert: (() -> Void)?
    let openCert: () -> Void
    @EnvironmentObject var loc: Localizer

    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            VStack(alignment: .leading, spacing: 0) {
                SigningOption(selected: mode == .appleId, title: "Apple ID", note: accountNote, id: id + ".appleId", strong: true) { pick(.appleId) }
                LauncherReveal(mode == .appleId) {
                    panel.padding(.leading, SigningOption<EmptyView>.indent).padding(.top, LauncherTheme.Space.small).padding(.bottom, LauncherTheme.Space.xSmall)
                }
            }
            SigningOption(selected: mode == .devCert, title: loc.t("s2arm.sign.cert"), note: cert.note, color: cert.color, id: id + ".devCert", strong: true) {
                if cert.imported { pick(.devCert) } else { openCert() }
            } trailing: {
                if let changeCert { button(loc.t("sign.cert.change"), "arrow.left.arrow.right", ".cert.change", action: changeCert) }
                if cert.imported { button(loc.t("s2arm.sign.details"), "info.circle", ".details", action: openCert) }
                else { button(cert.importTitle, "square.and.arrow.down", ".importCert", action: openCert) }
            }
            .controllerRowLead(id + ".devCert")
            SigningOption(selected: mode == .external, title: loc.t("exportsheet.sign.none.title"), note: loc.t(mode == .external ? "s2arm.sign.externalNote" : "exportsheet.sign.none.note"), id: id + ".external", strong: true) { pick(.external) }
        }
    }

    /// 没选它的时候写登没登录；选了照旧写它是什么，账号在下面那块
    private var accountNote: String {
        mode == .appleId || account.name.isEmpty ? loc.t("sign.appleId.note") : loc.t(account.expired ? "sign.appleId.expired" : "sign.appleId.in").replacingOccurrences(of: "{0}", with: account.name)
    }

    /// 两列不能按，只有里面的按钮会亮
    private var panel: some View {
        VStack(spacing: 0) {
            row("sign.account", button: ".account") {
                if account.name.isEmpty { Text(loc.t("s2arm.sign.noAccount")).foregroundStyle(LauncherPalette.warning) }
                else {
                    SigningName(text: account.name, mode: .middle, near: id + ".account")
                    if account.expired { Text(loc.t("login.expired")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning).fixedSize() }
                }
            } trailing: {
                button(loc.t(account.ready ? "sign.account.change" : "sign.login"), "person.crop.circle", ".account", spoken: loc.t("sign.account"), action: login)
            }
            Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1).padding(.horizontal, LauncherTheme.Space.medium).accessibilityHidden(true)
            row("sign.team", button: ".team") {
                if account.checking { LauncherSpinner(); Text(loc.t("sign.checking")).launcherProcessing() }
                else if !account.ready { Text(loc.t("sign.team.afterLogin")).foregroundStyle(LauncherTheme.Colors.secondary) }
                else if let team = account.team {
                    HStack(spacing: 0) {
                        SigningName(text: team.name, mode: .tail, near: id + ".team")
                        if let free = team.free { Text(" · " + loc.t(free ? "sign.free" : "sign.paid")).fixedSize() }
                    }
                }
            } trailing: {
                if account.ready, !account.checking, let changeTeam {
                    button(loc.t("sign.team.change"), "person.2", ".team", spoken: loc.t("sign.team"), action: changeTeam)
                }
            }
        }
        .launcherInset()
    }

    private static let rowHeight: CGFloat = 52, labelMinWidth: CGFloat = 40

    private func row<Value: View, Action: View>(_ label: String, button: String, @ViewBuilder value: () -> Value, @ViewBuilder trailing: () -> Action) -> some View {
        HStack(spacing: LauncherTheme.Space.small) {
            // 两个标签叠在一起占位：宽取当下语言里较宽的那个，下面两个值对齐
            ZStack(alignment: .leading) {
                ForEach(["sign.account", "sign.team"], id: \.self) { Text(loc.t($0)).opacity($0 == label ? 1 : 0).accessibilityHidden($0 != label) }
            }
            .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).fixedSize().frame(minWidth: Self.labelMinWidth, alignment: .leading)
            HStack(spacing: LauncherTheme.Space.small) { value() }.font(LauncherTheme.TypeStyle.detail).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, LauncherTheme.Space.medium).frame(height: Self.rowHeight)
        .accessibilityElement(children: .contain)
    }

    private func button(_ title: String, _ icon: String, _ key: String, spoken: String = "", action: @escaping () -> Void) -> some View {
        Button(title, icon: icon, action: action).controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID(id + key).fixedSize()
            .accessibilityLabel(spoken.isEmpty ? title : title + ", " + spoken)   // 外语里两颗都叫「更换」
    }
}

/// 账号、团队的名字：放不下才省略；省略了的，滑过、或导航停在同一列的按钮上，显示全文。朗读一直念全文
private struct SigningName: View {
    let text: String, mode: Text.TruncationMode
    /// 同一列那颗按钮的控件号
    let near: String
    @Environment(\.padControls) private var pad
    @State private var full: CGFloat = 0
    @State private var width: CGFloat = 0
    var body: some View {
        let line = Text(text).lineLimit(1).truncationMode(mode)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background { Text(text).lineLimit(1).fixedSize().hidden().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { full = $0 } }
            .accessibilityLabel(text)
        if full > width + 0.5 {
            if let pad = pad as? LauncherPadNavigation { SigningNameTip(text: text, near: near, pad: pad) { line } } else { line.launcherTooltip(text, note: true) }
        } else { line }
    }
}

private struct SigningNameTip<Line: View>: View {
    let text: String, near: String
    @ObservedObject var pad: LauncherPadNavigation
    @ViewBuilder let line: Line
    var body: some View { line.launcherTooltip(text, shown: pad.visible && pad.focusedID == near, note: true) }
}
