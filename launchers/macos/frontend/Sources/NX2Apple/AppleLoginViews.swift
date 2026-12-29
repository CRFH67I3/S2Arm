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
    @State private var now = Date()
    private enum Field { case email, password }
    @FocusState private var field: Field?
    /// 密码页带两行失败说明的高度：输密码、验证码、成功都不矮于它，换步骤时底栏不跳
    private static let minHeight: CGFloat = 372
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var working: Bool { model.appleLoginPhase == .signingIn }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(heading.title, subtitle: heading.note).launcherSheetHeader(.note)
            LauncherSheetScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
                    if case .done(let a) = model.appleLoginPhase {
                        Label([a.account, a.teamName.isEmpty ? a.team : a.teamName].filter { !$0.isEmpty }.joined(separator: " · "), systemImage: "checkmark")
                            .font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherPalette.ready).launcherWrap().accessibilityIdentifier("appleLogin.done")
                    } else if let prompt = model.appleLoginPrompt { codeForm(prompt) } else { signInForm }
                }
            }
            LauncherSheetFooter {
                if working {
                    LauncherSpinner()
                    Text(lx(loc, "working")).font(LauncherTheme.TypeStyle.detail).launcherProcessing()
                } else if !isDone, !isCode {
                    if refusedHere, cooling == nil {
                        CopyReportButton(model: model, gameID: nil, operations: ["appleLogin"], fallback: failure?.text ?? "").launcherTooltip(loc.reportHint)
                    } else { LauncherSheetNote(lx(loc, "privacy")) }
                }
                Spacer()
                if isDone {   // 登录成功页发现登错了号：就地回到输入页换一个，不用先关掉再去设置里找
                    Button(loc.t("login.switch"), icon: "arrow.left.arrow.right") { model.switchAppleLogin() }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("appleLogin.switch")
                }
                Button(isDone ? loc.t("action.close") : lx(loc, "cancel"), icon: "xmark") { model.closeAppleLogin() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.back)
                    .controllerID("appleLogin.close")
                if isCode {
                    Button(lx(loc, "confirm"), icon: "checkmark") { submit(code) }
                        .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                        .disabled(!waitingCode || code.filter(\.isNumber).count != 6).controllerID("appleLogin.confirm")
                } else if !isDone {
                    // 倒数到了只是把数字拿掉，登录永远由玩家自己按。冷却中按了也不会送出，所以停用；被拒收后的 10 分钟只是建议，照样能按
                    Button { signIn() } label: { countdown(lx(loc, "signIn"), "person.crop.circle", cooling ?? (refusedHere ? refusedLeft : nil)) }
                        .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                        .disabled(working || cooling != nil || trimmedEmail.isEmpty || password.isEmpty)
                        .controllerID("appleLogin.signIn")
                }
            }
        }
        .onAppear {
            if email.isEmpty { email = model.appleLoginFor ?? model.appleAccount?.account ?? "" }
            field = email.isEmpty ? .email : .password   // 打开就能直接输入
        }
        .onReceive(clock) { if cooling != nil || refusedLeft != nil || resendLeft != nil { now = $0 } }
        .onChange(of: model.appleAccount) { a in if email.isEmpty, model.appleLoginFor == nil, let a, a.signedIn { email = a.account } }   // 重读账号回来晚于面板出现：补上原来的邮箱
        .onChange(of: model.appleLoginPhase) { phase in
            now = Date()
            if case .done = phase { password = ""; code = "" }
            if case .needCode = phase { code = ""; codeError = nil }
        }
        .onDisappear { password = "" }
        .launcherSheet(.compact, height: isDone ? Self.minHeight : nil, minHeight: Self.minHeight)
        .preferredColorScheme(.dark)
        .tint(LauncherPalette.cream)
    }

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespaces) }
    private var isDone: Bool { if case .done = model.appleLoginPhase { return true }; return false }
    private var isCode: Bool { !isDone && model.appleLoginPrompt != nil }
    private var waitingCode: Bool { if case .needCode = model.appleLoginPhase { return true }; return false }
    private var expired: Bool { model.appleLoginReason == "expired" }

    // ---- 倒数：都记结束时间，不是每秒减一，电脑睡醒也准 ----
    private func left(_ until: Date?) -> Int? { until.map { Int($0.timeIntervalSince(now).rounded(.up)) }.flatMap { $0 > 0 ? $0 : nil } }
    private var cooling: Int? { left(model.appleLoginCool) }
    private var refusedLeft: Int? { left(model.appleLoginRefused?.until) }
    private var resendLeft: Int? { left(model.appleLoginResendAt) }
    /// 输的是刚被拒收的那个账号；换另一个就不提
    private var refusedHere: Bool { model.appleLoginRefused?.account == trimmedEmail.lowercased() }

    @ViewBuilder private func countdown(_ title: String, _ icon: String, _ seconds: Int?) -> some View {
        Label(seconds.map { title + String(format: " %d:%02d", $0 / 60, $0 % 60) } ?? title, systemImage: icon).monospacedDigit()
    }

    private var heading: (title: String, note: String) {
        if isDone { return (loc.t("login.done.title"), loc.t("login.done.note")) }
        if let prompt = model.appleLoginPrompt { return (loc.t("login.code.title"), loc.t(prompt.sms ? "login.code.sentSms" : "login.code.sent")) }
        return (loc.t(expired ? "login.expired.title" : "login.title"), loc.t("login.intro"))
    }

    /// 密码框下面那句：哪里不对（红）和怎么办（灰）。账号密码不对才把框标红；登录过期不是错误，写黄字
    private var failure: (text: String, next: String, credentials: Bool, warning: Bool)? {
        if cooling != nil { return (loc.t("login.cooling"), loc.t("login.cooling.next"), false, false) }
        if refusedHere { return (loc.t("login.refused"), loc.t(refusedLeft == nil ? "login.refused.over" : "login.refused.next"), false, false) }
        guard case .failed(let message, let suggestion) = model.appleLoginPhase, model.appleLoginFailureCode != "apple_login_refused" else {
            return expired ? (loc.t("login.expired"), loc.t(model.appleLoginThen.isEmpty ? "login.expired.next" : "login.expired.resume"), false, true) : nil
        }
        switch model.appleLoginFailureCode {
        case "apple_id_wrong": return (loc.t("login.wrong"), "", true, false)
        case "apple_server_unreachable": return (loc.t("login.offline"), loc.t("login.offline.next"), false, false)
        default: return (LauncherCopy.note(loc.backend(message)), suggestion.isEmpty || suggestion == message ? "" : LauncherCopy.note(loc.backend(suggestion)), false, false)
        }
    }

    private func reasonLine(_ text: String, _ next: String = "", warning: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: warning ? "exclamationmark.triangle" : "xmark").font(LauncherTheme.TypeStyle.caption).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(text).launcherWrap()
                if !next.isEmpty { Text(next).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap() }
            }
        }
        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(warning ? LauncherPalette.warning : LauncherPalette.danger).fixedSize(horizontal: false, vertical: true)
    }

    private var signInForm: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(loc.t("login.email")).launcherLabel()
                TextField("", text: $email, prompt: Text(verbatim: "name@example.com").foregroundColor(LauncherTheme.Colors.placeholder)).textFieldStyle(LauncherTextFieldStyle()).textContentType(.username).focused($field, equals: .email).onSubmit { field = .password }
                    .disabled(working).accessibilityLabel(loc.t("login.email")).controllerID("appleLogin.email")
            }
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(lx(loc, "password")).launcherLabel()
                SecureField("", text: $password, prompt: Text(loc.t("login.password.prompt")).foregroundColor(LauncherTheme.Colors.placeholder)).textFieldStyle(LauncherTextFieldStyle()).textContentType(.password).focused($field, equals: .password)
                    .disabled(working).onSubmit { signIn() }
                    .overlay { if failure?.credentials == true { RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius, style: .continuous).strokeBorder(LauncherPalette.danger).allowsHitTesting(false) } }
                    .accessibilityLabel(lx(loc, "password")).controllerID("appleLogin.password")
                if !working, let failure { reasonLine(failure.text, failure.next, warning: failure.warning).accessibilityIdentifier("appleLogin.failure") }
            }
        }
    }

    /// 验证码没过：不对或过期写短句；改短信时账号绑了几个手机号选不了，照作业层说的写
    private var codeFailure: (text: String, next: String)? {
        if let codeError { return (LauncherCopy.note(loc.backend(codeError)), "") }
        guard case .failed(let message, _) = model.appleLoginPhase else { return nil }
        return model.appleLoginSentSms ? (LauncherCopy.note(loc.backend(message)), "") : (loc.t("login.wrongCode"), loc.t("login.wrongCode.next"))
    }

    private func codeForm(_ prompt: AppleLoginPrompt) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Text(loc.t("login.code.label")).launcherLabel()
                    .launcherWrap().accessibilityIdentifier("appleLogin.codePrompt")
                TextField("", text: $code).textFieldStyle(LauncherTextFieldStyle()).font(LauncherTheme.TypeStyle.detail).monospacedDigit().frame(width: 160)
                    .textContentType(.oneTimeCode).onSubmit { submit(code) }.disabled(working)
                    .accessibilityLabel(loc.t("login.code.label")).controllerID("appleLogin.code")
                if let codeFailure { reasonLine(codeFailure.text, codeFailure.next).accessibilityIdentifier("appleLogin.codeFailure") }
            }
            HStack(spacing: LauncherTheme.Space.small) {
                if prompt.canSms, !prompt.sms {
                    Button(lx(loc, "useSms"), icon: "message") { waitingCode ? submit("sms") : resend(sms: true) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(working).controllerID("appleLogin.sms")
                }
                Button { resend(sms: prompt.sms) } label: { countdown(loc.t("login.resend"), "arrow.clockwise", resendLeft) }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(working || resendLeft != nil).controllerID("appleLogin.resend")
            }
        }
    }

    private func signIn() {
        guard !working, cooling == nil, !trimmedEmail.isEmpty, !password.isEmpty else { return }
        model.startAppleLogin(account: email, password: password)
    }

    /// 重新发送：苹果那边要重新登录一次才会再发，用这个面板里还留着的密码
    private func resend(sms: Bool) {
        codeError = nil
        model.startAppleLogin(account: email, password: password, resend: true, sms: sms)
    }

    private func submit(_ text: String) {
        guard waitingCode else { return }
        codeError = model.submitAppleLoginCode(text == "sms" ? text : text.filter(\.isNumber))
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
