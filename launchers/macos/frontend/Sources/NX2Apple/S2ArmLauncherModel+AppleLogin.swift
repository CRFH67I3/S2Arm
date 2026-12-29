// S2Arm（不是上游文件）：0.6.0 Mac 的 Apple ID 登录（作业层 pack/jobs/apple_login.py：随包 plumesign 自己登录，不看 Xcode），
//   与装机前清单的动作派发（落点表唯一来源：共享规格 install_landing，作业层每项没好时带一个 action，清单按钮、控制口 /install-action 都走 performInstallAction）。
//   登录面板（AppleLoginViews.swift）只有一个：装机清单、设置「签名身份」、环境检查、欢迎页、装机失败页都打开它。
//   密码只在面板的输入框里、只经环境变量交给登录那一次作业；验证码 / 改短信经适配层写进作业在等的文件。
import Foundation
import S2ArmAppleAdapter

/// 登录面板进行到哪
enum AppleLoginPhase: Equatable {
    case idle
    case signingIn
    /// 作业在等验证码（prompt.canSms：能改用短信接收；prompt.sms：这次是短信方式）
    case needCode(AppleLoginPrompt)
    case done(AppleAccount)
    case failed(message: String, suggestion: String)
}

/// 装机清单里要离开装机窗去的地方（装机窗先关自己，再由模型打开目标）
enum InstallLeave: Equatable {
    case export(String)
    case settings(String)
}

extension S2ArmLauncherModel {
    /// 落点表里的动作（共享规格 install_landing.actions；只认表里的，别的不派发）
    static var installActions: Set<String> { Set(BackendText.installLandingActions.keys) }

    /// 当前呈现的弹窗 / 面板（控制口 GET /state 的 presented，取值同清单动作名）；什么都没开 = nil
    var presented: String? {
        if appleLoginHost != nil { return "appleLogin" }
        if let help = installHelp { return help }
        if pickDeviceFocus { return "pickDevice" }
        if showEnvironment, settingsFocus == "devCertSettings" { return "devCertSettings" }
        if exportFor != nil { return "openExport" }
        return nil
    }

    /// 收起清单动作打开的东西（控制口 /dismiss、/show 换页：同 Windows 的 presented 语义，换页 / 关提示就清空）
    func clearPresented() {
        if appleLoginHost != nil { closeAppleLogin() }
        installHelp = nil; pickDeviceFocus = false; settingsFocus = nil
    }

    // MARK: 清单动作

    /// 装机前清单一项的动作（清单按钮与控制口 /install-action 同一个入口）：要在装机窗里做的先确保这款的装机窗开着
    func performInstallAction(_ action: String, gameId: String) {
        switch action {
        case "openExport": leaveInstall(.export(gameId))
        case "devCertSettings": leaveInstall(.settings(gameId))
        case "appleLogin": showInstall(gameId); openAppleLogin(host: "install")
        case "pickDevice": showInstall(gameId); pickDeviceFocus = true
        case "trustHelp", "developerModeHelp": showInstall(gameId); installHelp = action
        default: break
        }
    }

    private func showInstall(_ gameId: String) {
        if installViewOpen != gameId { showInstallFor = gameId }
    }

    /// 离开装机窗：开着就交给它先关自己（InstallView 收到 installLeave 后 dismiss 再调 applyInstallLeave）；没开直接去
    private func leaveInstall(_ to: InstallLeave) {
        if installViewOpen != nil { installLeave = to } else { applyInstallLeave(to) }
    }

    func applyInstallLeave(_ to: InstallLeave) {
        installLeave = nil
        switch to {
        case .export(let id): showEnvironment = false; exportFor = id
        case .settings: settingsFocus = "devCertSettings"; showEnvironment = true
        }
    }

    // MARK: Apple ID 登录

    /// 读当前账号（设置、装机清单出现时）；读失败保留原值并报一次原因（剃刀 M12）
    func refreshAppleAccount() {
        Task {
            do { appleAccount = try await provider.appleAccount(); readOK("s2arm.fail.appleAccount") }
            catch { reportFailure("s2arm.fail.appleAccount", error, passive: true) }
        }
    }

    /// 打开登录面板（host：挂在哪一层弹出——install 装机窗 / settings 设置 / main 主窗口；reason：expired = 登录过期；
    ///   account：只给某一台设备登录——邮箱框先填它（空 = 换一个新的），大家共用的账号不变；then：登录成功后接着做的事）；上一次的结局清掉，重新填。顺手重读当前账号：面板邮箱框带上原来的邮箱
    func openAppleLogin(host: String, reason: String? = nil, account: String? = nil, then: (() -> Void)? = nil) {
        if appleLoginHost == nil { appleLoginThen = []; appleLoginFor = account }
        if let then { appleLoginThen.append(then) }
        if appleLoginHost != nil, then != nil { return }   // 已经开着：不打断正在填的，成功后一起接着做
        if case .needCode = appleLoginPhase {} else if appleLoginPhase != .signingIn { appleLoginPhase = .idle; appleLoginPrompt = nil }
        appleLoginReason = reason
        appleLoginHost = host
        refreshAppleAccount()
    }

    /// 装机 / 推送失败的码要落到登录面板的（失败页「登录 Apple ID」按钮）：没登录、登录过期
    static let appleLoginCodes: [String: String?] = ["apple_not_signed_in": nil, "apple_session_expired": "expired"]
    /// 重新发送、改用短信之间至少隔多久；苹果拒收后建议多久再试
    static let appleResendSeconds: TimeInterval = 30, appleRefusedSeconds: TimeInterval = 600

    /// 关面板：在登录的那一次作业一并停掉（作业层照取消收尾）
    func closeAppleLogin() {
        appleLoginTask?.cancel(); appleLoginTask = nil
        if case .done = appleLoginPhase {} else { appleLoginPhase = .idle }
        appleLoginHost = nil; appleLoginFor = nil; appleLoginReason = nil; appleLoginPrompt = nil; appleLoginResendAt = nil; appleLoginThen = []
    }

    /// 登录成功页点「换账号」：面板不关，回到输入页（邮箱框清空，填新账号）；同设置里「换一个 Apple ID」
    func switchAppleLogin() {
        appleLoginTask?.cancel(); appleLoginTask = nil
        appleLoginReason = nil; appleLoginPrompt = nil; appleLoginResendAt = nil
        appleLoginPhase = .idle
    }

    /// 登录。resend = 在验证码页按了重新发送（或验证码不对后改用短信）：停掉在等的那次，用面板里还留着的密码再起一次，页面停在验证码页
    func startAppleLogin(account: String, password: String, resend: Bool = false, sms: Bool = false) {
        appleLoginTask?.cancel()
        appleLoginPhase = .signingIn
        appleLoginWantsSms = sms; appleLoginSentSms = false
        if resend { appleLoginResendAt = Date().addingTimeInterval(Self.appleResendSeconds) } else { appleLoginPrompt = nil; appleLoginResendAt = nil }
        let sink = EventSink { [weak self] e in
            guard let prompt = AppleLoginPrompt(event: e) else { return }
            Task { @MainActor in self?.appleLoginAsked(prompt) }
        }
        let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
        appleLoginTask = Task { [weak self] in
            do {
                guard let got = try await self?.provider.appleLogin(account: trimmed, password: password, keepSelected: self?.appleLoginFor != nil, events: sink), let self else { return }
                if Task.isCancelled { return }
                if got.wait > 0 {   // 上次拒收的冷却还没过：这次没有送出，倒数完由玩家自己再按
                    self.appleLoginCool = Date().addingTimeInterval(TimeInterval(got.wait)); self.appleLoginPrompt = nil; self.appleLoginPhase = .idle
                    return
                }
                if self.appleLoginFor == nil { self.appleAccount = got; self.appleSessionExpired = false }
                self.appleLoginReason = nil; self.appleLoginRefused = nil; self.appleLoginCool = nil; self.appleLoginPrompt = nil
                self.appleLoginPhase = .done(got)
                self.afterAppleLogin()
            } catch {
                guard let self, !Task.isCancelled else { return }
                let failure = error as? JobFailure
                self.appleLoginFailed(account: trimmed, code: failure?.code, message: error.localizedDescription,
                                      suggestion: failure?.outcome.failureDiagnostic?["suggestion"] as? String ?? "")
            }
        }
    }

    /// 作业在等验证码：验证码刚送出，重新发送从这时起倒数。先按过「改用短信」的，直接改发短信，不先停一下
    func appleLoginAsked(_ prompt: AppleLoginPrompt) {
        guard case .signingIn = appleLoginPhase else { return }
        appleLoginPrompt = prompt
        appleLoginResendAt = Date().addingTimeInterval(Self.appleResendSeconds)
        appleLoginPhase = .needCode(prompt)
        if appleLoginWantsSms, prompt.canSms, !prompt.sms { appleLoginWantsSms = false; _ = submitAppleLoginCode("sms") }
    }

    func appleLoginFailed(account: String, code: String?, message: String, suggestion: String) {
        if code == "apple_session_expired" { appleLoginReason = "expired"; appleSessionExpired = true }
        if code == "apple_login_refused" { appleLoginRefused = (account.lowercased(), Date().addingTimeInterval(Self.appleRefusedSeconds)) }
        if code != "two_factor_wrong" { appleLoginPrompt = nil }   // 验证码不对：留在验证码页，按重新发送拿新的
        appleLoginResendAt = nil
        appleLoginFailureCode = code
        appleLoginPhase = .failed(message: message, suggestion: suggestion)
    }

    /// 交验证码（6 位数字）或改用短信（sms）：写进作业在等的文件；改短信等作业再要一次码
    func submitAppleLoginCode(_ code: String) -> String? {
        guard case .needCode(let prompt) = appleLoginPhase else { return nil }
        do { try provider.appleLoginCode(code, taskId: prompt.taskId) } catch { return error.localizedDescription }
        appleLoginSentSms = code == "sms"
        appleLoginPhase = .signingIn
        return nil
    }

    /// 装机、续签停在登录过期：直接开登录，成功后把停下的那件接着做（玩家按过续签才会走到这里）
    func offerAppleLogin(after session: JobSession) {
        guard session.failureCode == "apple_session_expired", [.install, .installUpdate, .pushSelected].contains(session.kind),
              let id = taskHistory.last(where: { $0.kind == session.kind && $0.state == .failed })?.id else { return }
        openAppleLogin(host: installViewOpen != nil ? "install" : "main", reason: "expired") { [weak self] in
            guard let self else { return }
            if session.kind == .pushSelected { return self.retryUpdateSelected() }
            if let task = self.taskHistory.last(where: { $0.id == id }) { self.taskRetry(task)?() }
        }
    }

    /// 登录成功：清单、环境检查里 Apple ID 那一项跟着变（不等下一轮轮询）
    private func afterAppleLogin() {
        if let id = installGameID { checkInstall(id) }
        if !checks.isEmpty { checkEnvironment() }
        let then = appleLoginThen
        guard !then.isEmpty else { return }
        closeAppleLogin()
        then.forEach { $0() }
    }
}
