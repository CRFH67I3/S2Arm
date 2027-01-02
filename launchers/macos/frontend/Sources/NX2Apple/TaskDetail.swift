// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 任务页右边：一件任务的进度、结果和详细记录。一次只写一种状态；记录填满剩下的高度。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct TaskDetail: View {
    @ObservedObject var model: S2ArmLauncherModel
    @ObservedObject var covers: CoverCache
    @EnvironmentObject var loc: Localizer
    let task: LauncherTask
    let install: (String) -> Void
    let freeSpace: (String) -> Void
    let uiLanguage: String

    private var text: TaskText { TaskText(loc: loc) }
    private func x(_ id: String) -> String { BackendText.launcherText("export." + id, language: uiLanguage) }

    var body: some View {
        GeometryReader { area in
            LauncherScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
                    title
                    content
                    if let session = task.session { JobLog(navigation: model.gamepad, session: session, fills: true) }
                }
                .frame(minHeight: area.size.height, alignment: .top).padding(.horizontal, LauncherTheme.Space.small)
            }
            .padding(.horizontal, -LauncherTheme.Space.small)   // 「详细记录」的底色往左多出一截：留在滚动区里，不然导航当它被滚出去、把焦点换到「停止」
        }
        .accessibilityIdentifier("tasks.detail")
    }

    /// 封面、名字、做什么；游戏再加版本和 DLC。只给看，换封面和改名在出包页
    private var title: some View {
        let game = task.game(in: model.games)
        return HStack(alignment: .center, spacing: LauncherTheme.Space.xLarge) {
            TaskArtwork(covers: covers, game: game).frame(width: 164, height: 164 / 1.8).clipShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Radius.control).strokeBorder(LauncherTheme.Colors.border)).launcherArtShadow().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(text.name(task)).font(LauncherTheme.TypeStyle.page).lineLimit(2).launcherTooltip(text.name(task))
                Text(text.sub(task)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
                if let game {
                    HStack(spacing: LauncherTheme.Space.small) {
                        Text(String(format: loc.t("s2arm.export.version"), game.display.isEmpty ? (game.version("base") ?? "-") : game.display))
                            .font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1)
                        GameChip.dlc(game, loc)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var content: some View {
        switch task.state {
        case .running, .stopping, .waiting:
            TimelineView(.periodic(from: .now, by: 1)) { working(at: $0.date) }
        case .queued:
            Text(text.status(task)).font(LauncherTheme.TypeStyle.title)
            if task.note == "task.batch.paused" { batchPaused }
        case .cancelled:
            headline("minus", LauncherPalette.unbuilt, text.status(task))
        case .completed, .failed:
            if let own = ownPanel { own }
            else if task.state == .completed { completed } else { failed }
        }
    }

    private func headline(_ symbol: String, _ color: Color, _ title: String) -> some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            StatusSeal(symbol: symbol, color: color)
            Text(title).font(LauncherTheme.TypeStyle.title).launcherWrap()
        }
        .accessibilityElement(children: .combine).accessibilityIdentifier("tasks.result")
    }

    // ---- 进行中 ----

    @ViewBuilder private func working(at now: Date) -> some View {
        let s = task.session, fraction = task.fraction
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            Group {
                if case .waiting(let w) = task.state { Text(loc.t("task.wait." + w.reason.rawValue)).foregroundStyle(LauncherPalette.warning) }
                else if task.state == .stopping { Text(loc.t("task.stopping")).launcherProcessing() }
                else if let items = text.items(task) { Text(items).monospacedDigit().launcherProcessing(task.moving) }
                else if let fraction { Text("\(Int(fraction * 100))%").monospacedDigit().contentTransition(.numericText()).animation(.easeOut(duration: 0.5), value: Int(fraction * 100)).launcherProcessing(task.moving) }
                else { HStack(spacing: LauncherTheme.Space.medium) { LauncherSpinner(); Text(text.about("task.doing", task)).launcherProcessing() } }
            }
            .font(LauncherTheme.TypeStyle.title)
            if let fraction { LauncherProgressBar(value: fraction, moving: !task.state.waits) }
            if let s {
                HStack(alignment: .top, spacing: LauncherTheme.Space.wide) {
                    TaskFigure(loc.t("s2arm.export.elapsed"), TaskFigure.exact(now.timeIntervalSince(s.started), loc))
                    if case .waiting(let w) = task.state {
                        TaskFigure(loc.t("task.wait.left"), TaskFigure.exact(max(0, w.until.timeIntervalSince(now)), loc))
                    } else if task.push == nil, let left = s.progress.estimate(at: now).remaining ?? s.progress.estimate(at: now).stepRemainingByRate {
                        TaskFigure(loc.t("s2arm.export.remaining"), TaskFigure.about(left, loc))
                    }
                }
            }
            if let run = s?.export { VStack(alignment: .leading, spacing: LauncherTheme.Space.small) { ForEach(run.platforms, id: \.self) { platform($0, run) } } }
            if let s, s.export == nil || task.device != nil, let stage = s.stages.last { Text(JobRunningView.short(loc.backend(stage))).font(LauncherTheme.TypeStyle.detailStrong).lineLimit(1).launcherProcessing(task.moving) }
            // 上次前进 N 秒前（#1770 / 8ac5f62d56）：计数停着、这个数一直涨 = 真卡住；隔几秒就归零 = 后台在走
            if let s, task.state == .running, let since = s.progress.sinceAdvance(at: now) {
                TaskFigure.inline(x("step.advanced"), TaskFigure.exact(max(1, since), loc))
                    .font(LauncherTheme.TypeStyle.detail).monospacedDigit().foregroundStyle(.secondary).accessibilityIdentifier("tasks.advanced")
            }
            if s?.progress.keychainPrompt == true { LauncherWarning(loc.t("s2arm.job.action"), loc.t("s2arm.job.keychain")) }
            keepUnlocked
        }
    }

    /// 装置要保持解锁；停下来等的时候同一行改成怎么接上
    @ViewBuilder private var keepUnlocked: some View {
        if case .waiting(let w) = task.state {
            Label(loc.t("task.wait.\(w.reason.rawValue).next").replacingOccurrences(of: "{0}", with: task.device.map(text.deviceName) ?? ""), systemImage: w.reason == .unlock ? "lock" : "cable.connector")
                .font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.warning).launcherWrap()
        } else if task.device?.locks == true, task.state != .stopping { KeepUnlocked() }
    }

    /// 一个平台一行：出好了多大、正在做什么、排着、没成
    private func platform(_ p: ExportPlatform, _ run: ExportRun) -> some View {
        let o = run.outcomes[p]
        let line: (String, Color) = {
            switch o?.state {
            case .completed?:
                let bytes = o?.packBytes.map { $0 + (p == .android ? 0 : o?.appBytes ?? 0) } ?? o?.appBytes
                return ([loc.t("task.platform.done"), bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }].compactMap { $0 }.joined(separator: " · "), LauncherPalette.ready)
            case .cancelled?: return (loc.t("task.cancelled"), LauncherTheme.Colors.secondary)
            case .some:
                return (FailureCopy(code: o?.code, message: o?.message ?? "", suggestion: "", loc: loc, tv: p == .tvos).reason, LauncherPalette.danger)
            case nil:
                guard task.state.live else { return (loc.t("s2arm.export.notStarted"), LauncherTheme.Colors.secondary) }
                let stage = task.session?.stage ?? ""
                return (p == run.current ? (stage.isEmpty ? loc.t("s2arm.export.waiting") : JobRunningView.short(loc.backend(stage))) : loc.t("task.queued"), LauncherTheme.Colors.secondary)
            }
        }()
        return HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.small) {
            PlatformMark(symbol: p.mark).frame(width: LauncherTheme.IconSize.row).accessibilityHidden(true)
            Text(p.title(loc)).font(LauncherTheme.TypeStyle.detailStrong)
            Text(line.0).font(LauncherTheme.TypeStyle.detail).launcherWrap().launcherProcessing(o == nil && p == run.current && task.moving, idle: line.1)
        }
        .accessibilityElement(children: .combine).accessibilityIdentifier("tasks.platform." + p.rawValue)
    }

    /// 批次停在磁盘满或上次没出完：从这里接着出
    @ViewBuilder private var batchPaused: some View {
        if let why = model.batchError ?? (model.batchPaused.map { _ in x("space.title") }) { Text(loc.backend(why)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).launcherWrap() }
        Button { model.batchPaused == nil ? model.resumeBatch() : model.retryBatch() } label: { Label(loc.t("task.batch.resume"), systemImage: "play.fill") }
            .controllerButtonStyle(LauncherPrimaryButtonStyle(capsule: true)).disabled(model.mainBusy).controllerID("tasks.batch.resume")
    }

    // ---- 结束 ----

    /// 「去首位 S2Arm 卡」按钮按失败码分：没装 →「先装 S2Arm」，不是本版 →「先更新 S2Arm」；别的码不给
    static func shellLinkKey(_ code: String?) -> String? {
        switch code {
        case "shell_install_required": return "exportsheet.link.installShell"
        case "shell_update_required": return "exportsheet.link.updateShell"
        default: return nil
        }
    }

    /// 有自己一套内容的结果：要玩家点头的风险、选用哪个 S2Arm、导出成品、装好后要跟着更新的老款。只有最近那一单的资料还在
    private var ownPanel: PhoneJobPanel? {
        guard let s = task.session, s.isPhoneJob, [model.phoneSession, model.lastPhoneSession].contains(where: { $0?.started == s.started }) else { return nil }
        let asks = model.dropConfirm.map { $0.kind == s.kind && $0.code == s.failureCode } == true
        let picks = model.pushChoice != nil && s.failureCode == PhoneOverview.choiceRequiredCode
        let o = model.phoneOutcome
        let files = task.state == .completed && (o?.app?.exported == true || o?.exportFolder.isEmpty == false)
        let legacy = task.state == .completed && s.kind == .installUpdate && o.map { !($0.legacy.isEmpty && $0.legacyElsewhere.isEmpty) } == true
        guard asks || picks || files || legacy else { return nil }
        return PhoneJobPanel(model: model, session: s, showsOperation: false, embedded: true)
    }

    @ViewBuilder private var completed: some View {
        let s = task.session
        headline("checkmark", LauncherPalette.ready, text.about("task.done.verb", task))
        if let s, let ended = s.ended { TaskFigure(loc.t("task.time"), TaskFigure.exact(ended.timeIntervalSince(s.started), loc)) }
        if let run = s?.export, task.device == nil {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) { ForEach(run.platforms, id: \.self) { platform($0, run) } }
            if run.platforms == [.android], let o = run.outcomes[.android] { androidNext(o) }
            if run.outcomes[.ios]?.state == .completed, let s, let key = Self.afterBuildKey(s, afterPack: model.exportAfterPack[s.gameID ?? ""], flow: model.exportFlows[s.gameID ?? ""]) {
                note(loc.t(key)).accessibilityIdentifier("tasks.afterBuild")
            }
            boosts(run)
        } else if let steps = s.map({ $0.next.filter(\.trusts) + $0.next.filter { !$0.trusts } }).map({ $0.compactMap(guide) }), !steps.isEmpty {   // 没信任开发者之前打不开 App
            LauncherGuideSteps(steps).accessibilityIdentifier("tasks.steps")
        }
        if let o = s?.outcome {
            if !o.skipped.isEmpty { note(BackendText.launcherText("phone.fact.skipped", language: uiLanguage).replacingOccurrences(of: "{0}", with: o.skipped.joined(separator: loc.t("task.and")))) }
            SGradeResultView(results: o.sgrade, text: { BackendText.launcherText($0, language: uiLanguage) })
        }
        if task.kind == .install, let id = task.gameID, model.exportFlows[id]?.layout == "standalone" { note(BackendText.launcherText("export.done.standaloneSaveCarry", language: uiLanguage)) }
        if let tv = tvRun, task.kind == .installTV {   // 装到电视之后（#3553 的 Apple TV 结果页）：怎么打开、传了多少、免费签名几天要重装
            note(loc.t("tvjob.done.note")).accessibilityIdentifier("tasks.tv.open")
            if let bytes = tv.packBytes { TaskFigure(loc.t("tvjob.sent"), ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
            if tv.free { note(loc.t("tvjob.free")).accessibilityIdentifier("tasks.tv.free") }
        }
        if let tv = tvRun { ForEach(tv.notes, id: \.self) { note($0) } }
        if let run = s?.export, task.device == nil { exportActions(run) }
        if let reveal = s?.reveal {
            Button { revealInFinder(reveal) } label: { Label(loc.t("task.reveal"), systemImage: "folder") }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true)).controllerID("tasks.reveal")
        }
    }
    private func tvStale(_ code: String?) -> Bool { [.installTV, .exportTV].contains(task.kind) && (code == "container_stale" || code == "pack_missing") }
    private var tvRun: AppleTVRun? { [.installTV, .exportTV].contains(task.kind) ? model.appleTVRun.flatMap { $0.gameID == task.gameID ? $0 : nil } : nil }

    /// 自动配好的金手指、补丁，和补丁打上没打上
    @ViewBuilder private func boosts(_ run: ExportRun) -> some View {
        let done = run.platforms.filter { run.outcomes[$0]?.state == .completed }
        if let boost = done.compactMap({ run.outcomes[$0]?.boost }).first(where: { $0.values.contains { $0 > 0 } }) {
            BoostBanner(boost: boost, text: { BackendText.launcherText($0, language: uiLanguage) })
        }
        SGradeResultView(results: done.compactMap { p in run.outcomes[p].map { o in var r = o.sgrade; r.cheats = 0; return SGradeGameResult(name: p.title(loc), outcome: r) } },
                         text: { BackendText.launcherText($0, language: uiLanguage) })
        ForEach(Array(Set(done.flatMap { run.outcomes[$0]?.notes ?? [] })).sorted(), id: \.self) { note(loc.backend($0)) }
    }
    private func note(_ s: String) -> some View { Text(LauncherCopy.note(s)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap() }

    /// 装好后在手机上还要做的一步
    private func guide(_ step: ExportFlow.Step) -> String? { Self.guideText(step) { loc.t($0) } }
    /// 知道证书名时写到要点哪一项、在哪台设备上点（8cb6359699 / 8e7f50ad42：手机拒绝打开时玩家照着点）
    static func guideText(_ step: ExportFlow.Step, _ t: (String) -> String) -> String? {
        guard case .key(let key, let a, let b) = step else { return nil }
        switch key {
        case "install.done.trustNamed" where !a.isEmpty:
            return t("task.step.trustNamed").replacingOccurrences(of: "{0}", with: a).replacingOccurrences(of: "{1}", with: b.isEmpty ? BackendText.deviceKind(nil) : b)
        case "install.done.trustNamed", "install.done.trust": return t("task.step.trust")
        case "exportsheet.phone.openApp": return t("task.step.openApp").replacingOccurrences(of: "{0}", with: a)
        case "install.done.open": return t("task.step.openToFinish")
        case "exportsheet.shell.next": return t("task.step.shellNext")
        case "exportsheet.phone.openShell": return t("task.step.open")
        default: return nil
        }
    }

    /// 出好 iPhone 版后下一步（a8024e2054）：单独出的包告诉玩家点页底的「导出」选签名和设备。导出确认页要接着装 / 导出的不写——
    ///   接着做的那一单在任务里自己一件（旧版「进度在右上角」那两句指的是已经没有的胶囊）
    static func afterBuildKey(_ session: JobSession, afterPack: ExportPlan?, flow: ExportFlow?) -> String? {
        afterPack == nil && flow.map({ $0.started >= session.started }) != true ? "task.afterBuild" : nil
    }

    /// 安卓成功后（abd8474860）：写清拿到的两个文件；推到手机了只说打开 S2Arm 自动导入，没推列「怎么装到手机」三步
    @ViewBuilder private func androidNext(_ o: ExportRun.Outcome) -> some View {
        if let names = AndroidResult.fileNames(s2arm: o.s2arm, img: o.img) {
            Text(x("done.android.files").replacingOccurrences(of: "{0}", with: names.s2arm).replacingOccurrences(of: "{1}", with: names.img))
                .font(LauncherTheme.TypeStyle.section).launcherWrap().textSelection(.enabled).accessibilityIdentifier("result.android.files")
        }
        if let serial = o.installedSerial, !serial.isEmpty {
            note(x("done.android.pushedNext")).accessibilityIdentifier("result.android.pushedNext")
        } else {
            androidSteps
        }
    }

    /// 出好的东西在哪（f7e0b6fd74）：iPhone 版「显示 IPA」与「打开游戏文件夹」分开（IPA 整个游戏库共用一份，游戏文件夹可能在另选的存放位置）；
    ///   安卓的两个文件不在游戏文件夹里，单给一个打开它们所在文件夹的。找不到时 model 里说明原因
    @ViewBuilder private func exportActions(_ run: ExportRun) -> some View {
        let done = run.platforms.filter { run.outcomes[$0]?.state == .completed }
        let game = task.gameID.flatMap { id in model.games.first { $0.id == id } }
        let ipa = done.contains(.ios) ? run.outcomes[.ios]?.ipa.flatMap { $0.isEmpty ? nil : $0 } : nil
        let android = done.contains(.android) ? AndroidResult.folder(folder: run.outcomes[.android]?.folder, s2arm: run.outcomes[.android]?.s2arm) : nil
        let folder = done.contains { $0 != .android } ? game : nil
        if ipa != nil || android != nil || folder != nil {
            LauncherFlowRow(spacing: LauncherTheme.Space.small, rowSpacing: LauncherTheme.Space.small) {
                if let ipa {
                    Button { model.revealIpa(ipa) } label: { Label(loc.t("s2arm.export.revealIpa"), systemImage: "folder") }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true)).controllerID("tasks.revealIpa")
                }
                if let folder {
                    Button { model.reveal(folder) } label: { Label(loc.t("s2arm.export.openGameFolder"), systemImage: "folder") }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true)).controllerID("tasks.openGameFolder")
                }
                if let android {
                    Button { model.revealAndroidFiles(android) } label: { Label(x("done.android.reveal"), systemImage: "folder") }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true)).controllerID("tasks.android.reveal")
                }
            }
        }
    }

    private var androidSteps: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            Text(loc.t("androidjob.howto")).launcherLabel()
            LauncherGuideSteps((1...3).map { loc.t("androidjob.howto.\($0)") },
                               link: (step: 1, title: x("done.android.download"), url: AndroidResult.downloadPage, id: "result.android.download")).textSelection(.enabled)
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("result.android.howto")
    }

    @ViewBuilder private var failed: some View {
        let s = task.session, outcome = s?.export.flatMap { run in run.failed.first.flatMap { run.outcomes[$0] } }
        let code = task.push?.code ?? outcome?.code ?? s?.failureCode
        let message = [task.push?.message, outcome?.message, s?.message].compactMap { $0 }.first { !$0.isEmpty } ?? JobOutcome.interruptedMessage
        let copy = FailureCopy(code: code, message: message, suggestion: task.push?.suggestion ?? outcome?.suggestion ?? s?.suggestion ?? "", loc: loc, tv: [.installTV, .exportTV].contains(task.kind))
        let pushOnly = task.device?.android == true || (outcome?.code == AndroidResult.pushFailedCode && s?.export?.platforms == [.android])
        headline("xmark", LauncherPalette.danger, text.about("task.failed", task))
        if let run = s?.export, run.platforms.count > 1 {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) { ForEach(run.platforms, id: \.self) { platform($0, run) } }
        }
        VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
            if pushOnly {   // 没传到安卓手机：按原因说下一步，包已经出好
                let why = outcome?.installReason == "app_missing" ? loc.t("androidjob.noApp") : LauncherCopy.note(x(AndroidResult.reasonKey(outcome?.installReason)))
                let lines = why.replacingOccurrences(of: ". ", with: "\n").split(separator: "\n", maxSplits: 1).map(String.init)
                Text(lines.first ?? "").font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherPalette.danger).launcherWrap()
                if lines.count > 1 { note(lines[1]) }
            } else if s?.export.map({ $0.platforms.count == 1 }) ?? true { Text(copy.reason).font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherPalette.danger).launcherWrap() }
            if s?.wrote == true, [.install, .pushSelected].contains(task.kind) { note(loc.t("task.failed.half")) }
            if task.kind == .installTV, !tvStale(code) { note(loc.t("tvjob.failed.keep")).accessibilityIdentifier("tasks.tv.keep") }   // 电视上已有的不重传、App 和存档都在
            if let v = s?.phoneVersion { note(v.isEmpty ? loc.t("task.failed.version.unknown") : loc.t("task.failed.version").replacingOccurrences(of: "{0}", with: restoreLabel(v, loc))) }
            if !pushOnly, !copy.next.isEmpty { note(copy.next) }
        }
        .textSelection(.enabled).accessibilityIdentifier("tasks.reason")
        // 这台装着不止一个 S2Arm、还没选（#1966 / ca28d9e214）：就在这里列候选，选好自动接着推这一台；没选之前重试必然再失败，不给重试
        let choice = code == PhoneOverview.choiceRequiredCode ? model.pushChoice.flatMap { c in c.device == (task.device ?? s?.device)?.id ? c : nil } : nil
        if let choice { PushChoiceList(model: model, choice: choice, title: BackendText.launcherText("console.choose.title", language: uiLanguage)) }
        LauncherFlowRow(spacing: LauncherTheme.Space.small, rowSpacing: LauncherTheme.Space.small) {
            let login = code.flatMap { S2ArmLauncherModel.appleLoginCodes[$0] }
            if code == "disk_full", let id = task.gameID {
                Button { freeSpace(id) } label: { Label(x("fix.space"), systemImage: "internaldrive") }.controllerButtonStyle(LauncherPrimaryButtonStyle(capsule: true)).controllerID("tasks.space")
            } else if let login {
                Button { model.openAppleLogin(host: "main", reason: login, then: model.taskRetry(task)) } label: { Label(BackendText.launcherText("install.login.open", language: uiLanguage), systemImage: "person.crop.circle") }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle(capsule: true)).controllerID("tasks.login")
            }
            if tvStale(code), let id = task.gameID {   // 电视那份包过期 / 没了：照原样重试必然再失败，先重新出包
                Button { model.closeTasks(); model.exportFor = id } label: { Label(BackendText.launcherText("update.repackButton", language: uiLanguage), systemImage: "shippingbox.fill") }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle(capsule: true)).controllerShortcut(.rightTrigger).controllerID("tasks.repack")
            } else if choice == nil, let retry = model.taskRetry(task) {
                let accept = code.flatMap { S2ArmLauncherModel.confirmCodes[$0] } != nil   // 认得出、能接着做的停法：按下去就是仍然继续
                let title = accept ? BackendText.launcherText(S2ArmLauncherModel.confirmAcceptLabel(code), language: uiLanguage) : x(pushOnly && task.device == nil ? "fail.android.repush" : "fail.retry")
                let button = Button { retry(); model.taskSelection = task.id } label: { Label(title, systemImage: accept ? "checkmark" : "arrow.clockwise") }.controllerID("tasks.retry")
                if code == "disk_full" || login != nil { button.controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true)) }
                else { button.controllerButtonStyle(LauncherPrimaryButtonStyle(capsule: true)).controllerShortcut(.rightTrigger) }
            }
            if let key = Self.shellLinkKey(code), let device = task.device {
                Button { model.consoleDevice = device.id; model.closeTasks(); model.openConsoleFromTopBar() } label: { Label(BackendText.launcherText(key, language: uiLanguage), systemImage: "iphone") }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true)).controllerID("tasks.shell")
            }
            if pushOnly, let folder = AndroidResult.folder(folder: outcome?.folder, s2arm: outcome?.s2arm) {
                Button { model.revealAndroidFiles(folder) } label: { Label(loc.t("task.reveal"), systemImage: "folder") }.controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true))
            }
            if let code, S2ArmLauncherModel.environmentCodes.contains(code) {
                Button { model.showEnvironment = true } label: { Label(loc.t("s2arm.env.title"), systemImage: "gearshape") }.controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true))
            }
            let operation = s?.export?.failed.first.map(ExportSessionText.reportOperation) ?? task.kind.rawValue
            CopyErrorButton(model: model, platform: s?.export?.failed.first?.title(loc) ?? task.device?.kind, gameID: task.gameID, operation: operation,
                            fallback: S2ArmLauncherModel.reportUnavailable(loc.backend(message), code: code))
            CopyReportButton(model: model, gameID: task.gameID, operations: [operation], fallback: loc.backend(message), capsule: true).launcherTooltip(loc.reportHint)
        }
        if pushOnly, task.device == nil { androidSteps }
    }
}

/// 装 iPhone、iPad 的事进行中都写这一句；是建议，锁着也不拦
struct KeepUnlocked: View {
    /// 只是读设备的那一步换一句
    var text = "task.unlocked"
    @EnvironmentObject var loc: Localizer
    var body: some View {
        Label(loc.t(text), systemImage: "lock").labelStyle(LauncherLabelStyle(iconSize: LauncherTheme.IconSize.small))
            .font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
    }
}

/// 小字标题 + 一个数
struct TaskFigure: View {
    let label: String, value: String
    init(_ label: String, _ value: String) { self.label = label; self.value = value }
    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
            Text(label).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
            Text(value).font(LauncherTheme.TypeStyle.section).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
    /// 句子里的 {0} 换成时长：时长用主文字色，前后的字跟着外层的次要色
    static func inline(_ sentence: String, _ time: String) -> Text {
        let parts = sentence.components(separatedBy: "{0}")
        return Text(parts[0]) + Text(time).foregroundColor(.primary) + Text(parts.dropFirst().joined())
    }
    @MainActor static func exact(_ seconds: Double, _ loc: Localizer) -> String { ExportSessionText.duration(seconds: max(0, Int(seconds.rounded())), exact: true, language: loc.lang.sharedCode) }
    /// 一分钟以上只写到分：倒数时不跳秒
    @MainActor static func about(_ seconds: Double, _ loc: Localizer) -> String { ExportSessionText.duration(seconds: max(0, Int(seconds.rounded())), exact: false, language: loc.lang.sharedCode) }
}

private extension ExportFlow.Step {
    var trusts: Bool { if case .key(let key, _, _) = self { return key.hasPrefix("install.done.trust") }; return false }
}
