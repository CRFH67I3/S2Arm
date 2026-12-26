// S2Arm（不是上游文件）：0.6.0 Mac「用 Apple ID 签名」登录面板（作业层 pack/jobs/apple_login.py，模型 S2ArmLauncherModel+AppleLogin.swift）。
//   一个面板走到底：邮箱 + 密码 →（要两步验证时）同一面板里填 6 位验证码，能改短信就给「改用短信接收」，「没收到？再发一次」= 停掉这次重起 →
//   成功写「已登录：账号（团队 名）」；失败写原因和下一步（作业层 RECOVERY）。不拦、不加确认：免费号这里不新建证书，签名时的确认照旧在装机流程里。
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

private func lx(_ loc: Localizer, _ id: String) -> String { BackendText.launcherText("install.login." + id, language: loc.lang.sharedCode) }

/// 「已登录：账号（团队 名）」
func appleAccountLine(_ loc: Localizer, _ a: AppleAccount) -> String {
    lx(loc, "done").replacingOccurrences(of: "{0}", with: a.account).replacingOccurrences(of: "{1}", with: a.teamName.isEmpty ? a.team : a.teamName)
        .trimmingCharacters(in: CharacterSet(charactersIn: " ·"))   // 团队还没读到：不留一个孤零零的点
}

struct AppleLoginSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var codeError: String?
    private enum Field { case email, password }
    @FocusState private var field: Field?

    private var working: Bool { model.appleLoginPhase == .signingIn }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(heading.title, subtitle: heading.note).launcherSheetHeader(heading.note.isEmpty ? .title : .note)
            LauncherSheetScroll {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            if let a = model.appleAccount, a.signedIn, !isDone, !isCode, !expired {
                Text(appleAccountLine(loc, a)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary)
                    .accessibilityIdentifier("appleLogin.current")
            }
            switch model.appleLoginPhase {
            case .needCode(let prompt): codeForm(prompt)
            case .done(let a):
                Label(appleAccountLine(loc, a), systemImage: "checkmark").font(LauncherTheme.TypeStyle.section)
                    .foregroundStyle(LauncherPalette.ready).accessibilityIdentifier("appleLogin.done")
            default: signInForm
            }
            }
            }
            LauncherSheetFooter {
                if working {
                    LauncherSpinner()
                    if let left = model.appleLoginWait {   // 苹果刚拒收过：作业层先等冷却再连，说清在等什么、还要多久
                        Text(lx(loc, "wait").replacingOccurrences(of: "{0}", with: "\(left)")).font(LauncherTheme.TypeStyle.detail)
                            .launcherWrap().launcherProcessing().accessibilityIdentifier("appleLogin.wait")
                    } else {
                        Text(lx(loc, "working")).font(LauncherTheme.TypeStyle.detail).launcherProcessing()
                    }
                } else if !isDone, !isCode { LauncherSheetNote(lx(loc, "privacy")) }
                Spacer()
                if isDone {   // 登录成功页发现登错了号：就地回到输入页换一个（同设置里「换一个 Apple ID」打开的是同一个面板），不用先关掉再去设置里找
                    Button(lx(loc, "switch")) { model.switchAppleLogin() }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("appleLogin.switch")
                }
                Button(isDone ? loc.t("action.close") : lx(loc, "cancel")) { model.closeAppleLogin() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.back)
                    .controllerID("appleLogin.close")
                if isCode {
                    Button(lx(loc, "confirm")) { submit(code) }
                        .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                        .disabled(code.filter(\.isNumber).count != 6).controllerID("appleLogin.confirm")
                } else if !isDone {
                    Button(lx(loc, "signIn")) { signIn() }
                        .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                        .disabled(working || email.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                        .controllerID("appleLogin.signIn")
                }
            }
        }
        .onAppear {
            if email.isEmpty { email = model.appleAccount?.account ?? "" }
            field = email.isEmpty ? .email : .password   // 打开就能直接输入
        }
        .onChange(of: model.appleAccount) { a in if email.isEmpty, let a, a.signedIn { email = a.account } }   // 重读账号回来晚于面板出现：补上原来的邮箱
        .onChange(of: model.appleLoginPhase) { phase in
            if case .done = phase { password = "" }
            if phase == .idle { email = ""; password = "" }   // 成功页点了「换一个 Apple ID」：清空重填新账号
            if case .needCode = phase { code = ""; codeError = nil }
        }
        .onDisappear { password = "" }
        .launcherSheet(.compact, height: nil)
        .preferredColorScheme(.dark)
        .tint(LauncherPalette.cream)
    }

    private var isDone: Bool { if case .done = model.appleLoginPhase { return true }; return false }
    private var isCode: Bool { if case .needCode = model.appleLoginPhase { return true }; return false }

    private var expired: Bool { model.appleLoginReason == "expired" }
    private var heading: (title: String, note: String) {
        if case .needCode(let prompt) = model.appleLoginPhase { return (loc.t("login.code.title"), loc.t(prompt.sms ? "login.code.sentSms" : "login.code.sent")) }
        return expired && !isDone ? (loc.t("login.expired.title"), loc.t("login.expired.intro")) : (loc.t("login.title"), loc.t("login.intro"))
    }

    /// 登录没成：写在密码框下面。账号密码不对写短句并把框标红，别的原因照作业层说的写，不标红
    private var failure: (text: String, next: String, credentials: Bool)? {
        guard case .failed(let message, let suggestion) = model.appleLoginPhase else { return nil }
        switch model.appleLoginFailureCode {
        case "apple_id_wrong": return (loc.t("login.wrong"), "", true)
        case "two_factor_wrong": return (loc.t("login.wrongCode"), "", false)
        default: return (loc.backend(message), suggestion.isEmpty || suggestion == message ? "" : loc.backend(suggestion), false)
        }
    }

    private func errorLine(_ text: String, _ next: String = "") -> some View {
        Label { VStack(alignment: .leading, spacing: 2) { Text(text).launcherWrap(); if !next.isEmpty { Text(next).foregroundStyle(.secondary).launcherWrap() } } } icon: { Image(systemName: "xmark") }
            .labelStyle(LauncherLabelStyle(iconSize: LauncherTheme.IconSize.small, spacing: 6))
            .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.danger).fixedSize(horizontal: false, vertical: true)
    }

    private var signInForm: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(loc.t("login.email")).launcherLabel()
                TextField("", text: $email, prompt: Text(verbatim: "name@example.com").foregroundColor(LauncherTheme.Colors.tertiary)).textFieldStyle(LauncherTextFieldStyle()).textContentType(.username).focused($field, equals: .email).onSubmit { field = .password }
                    .disabled(working).accessibilityLabel(loc.t("login.email")).controllerID("appleLogin.email")
            }
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(lx(loc, "password")).launcherLabel()
                SecureField("", text: $password, prompt: Text(loc.t("login.password.prompt")).foregroundColor(LauncherTheme.Colors.tertiary)).textFieldStyle(LauncherTextFieldStyle()).textContentType(.password).focused($field, equals: .password)
                    .disabled(working).onSubmit { signIn() }
                    .overlay { if failure?.credentials == true { RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius, style: .continuous).strokeBorder(LauncherPalette.danger).allowsHitTesting(false) } }
                    .accessibilityLabel(lx(loc, "password")).controllerID("appleLogin.password")
                if let failure { errorLine(failure.text, failure.next).accessibilityIdentifier("appleLogin.failure") }
            }
        }
    }

    private func codeForm(_ prompt: AppleLoginPrompt) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(loc.t("login.code.label")).launcherLabel()
                    .launcherWrap().accessibilityIdentifier("appleLogin.codePrompt")
                TextField("", text: $code).textFieldStyle(LauncherTextFieldStyle()).font(LauncherTheme.TypeStyle.detail).monospacedDigit().frame(width: 160)
                    .textContentType(.oneTimeCode).onSubmit { submit(code) }
                    .accessibilityLabel(loc.t("login.code.label")).controllerID("appleLogin.code")
                if let codeError { errorLine(loc.backend(codeError)) }
            }
            HStack(spacing: 8) {
                if prompt.canSms, !prompt.sms {
                    Button(lx(loc, "useSms")) { submit("sms") }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("appleLogin.sms")
                }
                Button(loc.t("login.resend")) { signIn() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("appleLogin.resend")
            }
        }
    }

    private func signIn() {
        guard !working, !email.trimmingCharacters(in: .whitespaces).isEmpty, !password.isEmpty else { return }
        model.startAppleLogin(account: email, password: password)
    }

    private func submit(_ text: String) {
        let value = text == "sms" ? text : text.filter(\.isNumber)
        codeError = model.submitAppleLoginCode(value)
    }
}

/// 登录面板挂在哪一层弹：同一时刻只有 appleLoginHost 指的那一层弹（装机窗、设置都是 sheet，从被盖住的那层弹不出来）
private struct AppleLoginSheetHost: ViewModifier {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let host: String
    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { model.appleLoginHost == host }, set: { if !$0, model.appleLoginHost == host { model.closeAppleLogin() } })) {
            AppleLoginSheet(model: model).environmentObject(loc)
        }
    }
}

extension View {
    func appleLoginSheet(_ model: S2ArmLauncherModel, host: String) -> some View { modifier(AppleLoginSheetHost(model: model, host: host)) }
}
