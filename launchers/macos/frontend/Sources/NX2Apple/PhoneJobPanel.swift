// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// S2Arm（不是上游文件）：手机作业（装到 iPhone / 续签、从手机删一款、装回上一版、更新手机上的 S2Arm）的进行中与结局，一份。
// 装机页（InstallView）与通用作业页（JobSessionView，更新手机上的 S2Arm）都用它，Windows 对应 PhoneJobCard（ExportPages.cs）。
// 11-11 维护者看「更新 iPhone 上的 S2Arm」做完的页面：成功了大标题还写「正在更新」、露出机读码、原始日志堆在黑框里、只换壳也说「资源包 0.0 GB 第一次全拷」、
//   成功失败分不清。这里三态分开：进行中（只增不减的整体进度 + 第几步）、成功（结论句 + 用时 + 推送情况）、失败（原因 + 下一步 + 复制错误摘要）；
//   日志只在「详细过程」里，机读码不上屏（文案查不到时退回通用句，不显示键名）。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct PhoneJobPanel: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let session: JobSession
    /// 成功页额外的提示（装机页：第一次打开前要信任、免费 Apple ID 7 天到期……）
    var notes: [String] = []
    /// 外层已用大标题写明是什么操作（导出自签包弹层）时不再画这一行，免得「导出自签包」下面又一行「导出，自己签名安装」
    var showsOperation = true
    /// 「更新这 N 款」里玩家取消勾的老款（缺省全勾）
    @State private var legacyOff: Set<String> = []

    private var language: String { loc.lang.sharedCode }
    /// 共用体验表的文案；查不到（不该发生，单测守着）退回 fallback，不把键名上屏
    private func t(_ id: String, _ fallback: String = "") -> String {
        let s = BackendText.launcherText(id, language: language)
        return s.hasPrefix("[") && s.hasSuffix("]") ? fallback : s
    }
    /// 文案用的作业名：手机上原来没有 S2Arm、这次「更新 iPhone 上的 S2Arm」其实是第一次装 → 写「安装」（installShell），不写「更新 / 已更新到」
    private var kindKey: String { session.kind == .installUpdate && model.shellFirstInstall ? "installShell" : session.kind.rawValue }
    private var device: String {
        // 作业结果里的那台（实际装上的）优先；进行中还没有结果时用这次要装的那台。不用 installedTo（那是上一次装机的设备）
        let d = model.phoneOutcome?.device ?? ""
        return d.isEmpty ? model.installTargetLabel : d
    }

    /// 导出自签包（游戏库「导出自签包」、S 级升级页「自签导出」）：装机 / 更新作业不连手机、出到文件夹。完成后看结果，进行中看这次会话
    private var exporting: Bool {
        guard session.kind == .install || session.kind == .installUpdate else { return false }
        if case .finished(.completed) = session.phase { return !(model.phoneOutcome?.exportFolder ?? "").isEmpty || model.phoneOutcome?.app?.exported == true }
        return model.selfSigning
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ended ? LauncherTheme.Space.small : LauncherTheme.Space.section) {
            // 这是什么操作（维护者：原先只看得到「更新中 · …」一小行）：进行中它就是标题；有了结果，标题是结果，它退成一行小字
            if showsOperation, !failed {   // 没走成时标题自己就说清楚是哪件事
                Text(t(exporting ? "phone.title.export" : "phone.title." + kindKey))
                    .font(ended ? LauncherTheme.TypeStyle.detail : LauncherTheme.TypeStyle.title).foregroundStyle(ended ? .secondary : .primary)
                    .accessibilityIdentifier("phone.operation")
                if !ended, !exporting {   // 装到哪台，贴着操作名
                    Text(device).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).padding(.top, 2 - LauncherTheme.Space.section)
                }
            }
            switch session.phase {
            case .running, .stopping: running
            case .finished(.failed) where pendingConfirm != nil: dropAsk
            case .finished(.completed) where session.kind == .install && model.phoneOutcome?.app != nil: appDone(model.phoneOutcome!.app!)
            case .finished(.completed) where exporting: exported
            case .finished(.completed): success
            case .finished(.cancelled): headline(seal: AnyView(StatusSeal(symbol: "minus", color: LauncherPalette.unbuilt)), title: t("phone.cancelled", "已取消"), subtitle: "")
            case .finished: failure
            }
            details.padding(.top, ended ? LauncherTheme.Space.large : LauncherTheme.Space.small)
        }
        .padding(.leading, ended ? ResultLayout.indent : 0)
        .frame(maxWidth: LauncherTheme.Metrics.pageWidth, alignment: .leading)
    }
    /// 画的是失败页（不是停下问「仍然继续 / 先不」）
    private var failed: Bool {
        guard case .finished(let state) = session.phase else { return false }
        return state != .completed && state != .cancelled && !(state == .failed && pendingConfirm != nil)
    }
    private var ended: Bool { if case .finished = session.phase { return true }; return false }

    private var running: some View {
        JobRunningView(session: session, status: t(exporting ? "phone.status.running.export" : "phone.status.running." + kindKey))
            .accessibilityIdentifier("phone.running")
    }

    // ---- 成功：封章、大字、结论句、成果数字 ----
    private var success: some View {
        let o = model.phoneOutcome
        let sentence = t("phone.done." + kindKey, t("phone.done.install"))
            .replacingOccurrences(of: "{0}", with: device)
            .replacingOccurrences(of: "{1}", with: o?.version.isEmpty == false ? "v" + o!.version : "")
        var stats: [(String, String)] = []
        if let ended = session.ended { stats.append((t("phone.stat.time"), Self.duration(ended.timeIntervalSince(session.started), language: language))) }
        if session.kind == .install || session.kind == .installUpdate, kindKey != "installShell", let bytes = o?.packBytes, bytes > 0 {   // 没推东西时下面那句已说清；装到哪台写在标题下面，都不重复
            stats.append((t("phone.stat.games"), ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))
        }
        var lines: [String] = []
        if session.kind == .install || session.kind == .installUpdate, kindKey != "installShell", let o {
            lines.append((o.packBytes ?? 0) == 0 ? t("phone.fact.no_push")
                         : t("phone.fact.pushed").replacingOccurrences(of: "{0}", with: ByteCountFormatter.string(fromByteCount: o.packBytes ?? 0, countStyle: .file))
                            .replacingOccurrences(of: "{1}", with: "\(o.packFiles ?? 0)"))
            if !o.skipped.isEmpty { lines.append(t("phone.fact.skipped").replacingOccurrences(of: "{0}", with: o.skipped.joined(separator: "、"))) }
        }
        return VStack(alignment: .leading, spacing: 20) {
            headline(seal: AnyView(SuccessSeal()), title: t("phone.headline." + kindKey, t("phone.headline.install")), subtitle: sentence)
            HStack(alignment: .top, spacing: 48) {
                ForEach(Array(stats.enumerated()), id: \.offset) { _, s in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.0).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                        Text(s.1).font(LauncherTheme.TypeStyle.panelTitle).monospacedDigit().lineLimit(1)
                    }
                }
            }
            if !(lines + notes).isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array((lines + notes).enumerated()), id: \.offset) { _, line in
                        Text(line).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
                    }
                }
            }
            if let o { SGradeResultView(results: o.sgrade, text: { t($0) }) }   // 补进 S 级优化的各款：打上 / 没打上（11-14）
            if session.kind == .installUpdate, let o, !(o.legacy.isEmpty && o.legacyElsewhere.isEmpty) { legacySection(o) }
        }
        .accessibilityIdentifier("phone.done")
    }

    // ---- 0.5.x 老款：装好 App 的同一页接着列出、默认全勾，点「更新这 N 款」按「更新所选」逐款推（排队、有进度、可停）；别处装的只写一行 ----
    private func legacySection(_ o: PhoneOutcome) -> some View {
        let picked = o.legacy.filter { !legacyOff.contains($0.id) }
        return VStack(alignment: .leading, spacing: 12) {
            if !o.legacy.isEmpty {
                Text(t("phone.legacy.title").replacingOccurrences(of: "{0}", with: "\(o.legacy.count)")).font(LauncherTheme.TypeStyle.panelTitle).foregroundStyle(LauncherPalette.warning)
                Text(t("phone.legacy.note")).font(LauncherTheme.TypeStyle.body).foregroundStyle(.secondary).launcherWrap()
                ForEach(o.legacy) { g in
                    Toggle(isOn: Binding(get: { !legacyOff.contains(g.id) }, set: { on in if on { legacyOff.remove(g.id) } else { legacyOff.insert(g.id) } })) {
                        Text(g.name).font(LauncherTheme.TypeStyle.body)
                    }.toggleStyle(PadToggleStyle(.checkbox)).controllerID("phone.legacy." + g.id)
                }
                Button { model.updateSelected(ids: picked.map(\.id), device: o.legacyDevice.isEmpty ? nil : o.legacyDevice) } label: {
                    Label(t("phone.legacy.button").replacingOccurrences(of: "{0}", with: "\(picked.count)"), systemImage: "arrow.up.circle")
                }.controllerButtonStyle(LauncherPrimaryButtonStyle()).disabled(picked.isEmpty || model.phoneBusy).controllerID("phone.legacy.update").controllerShortcut(.rightTrigger)
            }
            if !o.legacyElsewhere.isEmpty {
                Text(t("phone.legacy.elsewhere").replacingOccurrences(of: "{0}", with: "\(o.legacyElsewhere.count)").replacingOccurrences(of: "{1}", with: o.legacyElsewhere.joined(separator: "、")))
                    .font(LauncherTheme.TypeStyle.body).foregroundStyle(.secondary).launcherWrap()
            }
        }
        .accessibilityIdentifier("phone.legacy")
    }

    // ---- 导出好了：放进哪个文件夹、几款、多大，怎么装一句话，打开文件夹（作业完成时已自动打开一次）----
    private var exported: some View {
        let o = model.phoneOutcome ?? PhoneOutcome()
        var stats: [(String, String)] = []
        if let ended = session.ended { stats.append((t("phone.stat.time"), Self.duration(ended.timeIntervalSince(session.started), language: language))) }
        stats.append((t("phone.stat.games"), "\(o.exportGames)"))
        if let b = o.exportBytes { stats.append((t("phone.stat.size"), ByteCountFormatter.string(fromByteCount: b, countStyle: .file))) }
        var lines = [t("phone.fact.export")]
        if !o.skipped.isEmpty { lines.append(t("phone.fact.export_skipped").replacingOccurrences(of: "{0}", with: o.skipped.joined(separator: "、"))) }
        // 紧凑排：勾与大字同一行、路径家目录写成 ~（装机窗 600×520，原先几款 / 多大 / 打开文件夹都被挤到第一屏下面）
        return VStack(alignment: .leading, spacing: 20) {
            LauncherHeadingLine {
                ResultTitle(text: t("phone.headline.export")) { SuccessSeal() }.accessibilityIdentifier("phone.title")
            } subtitle: {
                // 路径可点：点了在访达打开。
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: o.exportFolder)) } label: {
                    Text(t("phone.done.export").replacingOccurrences(of: "{0}", with: (o.exportFolder as NSString).abbreviatingWithTildeInPath))
                        .font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).underline()
                }
                .controllerButtonStyle(.plain).help(o.exportFolder).controllerID("phone.export.path")
            }
            if o.exportReused > 0 {
                Text(LauncherCopy.note(o.exportFresh.isEmpty ? t("phone.done.export.same")
                    : t("phone.done.export.fresh").replacingOccurrences(of: "{0}", with: o.exportFresh.joined(separator: "、")).replacingOccurrences(of: "{1}", with: "\(o.exportReused)")))
                    .font(LauncherTheme.TypeStyle.section).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("phone.export.fresh")
            }
            if !o.exportUnwritten.isEmpty {   // 只新写了点的那款：别的款这次没写 .img，说清手机上已有照常能玩、没有怎么办（Windows PhoneJobCard 同）
                Text(LauncherCopy.note(t("phone.done.export.unwritten").replacingOccurrences(of: "{0}", with: o.exportUnwritten.joined(separator: "、"))))
                    .font(LauncherTheme.TypeStyle.section).launcherWrap().accessibilityIdentifier("phone.export.unwritten")
            }
            HStack(alignment: .top, spacing: 48) {
                ForEach(Array(stats.enumerated()), id: \.offset) { _, s in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.0).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                        Text(s.1).font(LauncherTheme.TypeStyle.panelTitle).monospacedDigit().lineLimit(1)
                    }
                }
            }
            if let first = o.exportNotes.first {   // 包出好了但少了东西（没带上随包管线等，作业层原句）：主区直说（Windows PhoneJobCard 同）
                VStack(alignment: .leading, spacing: 6) {
                    Label(loc.backend(first), systemImage: "exclamationmark.triangle").font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherPalette.warning)
                    ForEach(Array(o.exportNotes.dropFirst()), id: \.self) { note in
                        Text(loc.backend(note)).font(LauncherTheme.TypeStyle.body).foregroundStyle(.secondary).launcherWrap()
                    }
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("phone.export.notes")
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
                }
            }
            HStack(spacing: 12) {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: o.exportFolder)) } label: { Label(t("phone.export.open"), systemImage: "folder") }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).accessibilityIdentifier("phone.export.open")
            }
            SGradeResultView(results: o.sgrade, text: { t($0) })   // 补进 S 级优化的各款：打上 / 没打上（11-14）
        }
        .accessibilityIdentifier("phone.done")
    }

    // ---- 独立 App（0.6.4）：A = 直接装到手机（装到哪台、手机上叫什么、哪天到期）；B = 只导出 ipa（文件夹、文件、签名、按签名方式的下一步）----
    //   两页都有「在访达中显示」（选中 ipa）；关闭在外层（装机页「关闭」）。各条分叉各自走到这里，不靠说明句指路（修流程不加提示）
    private func appDone(_ a: StandaloneApp) -> some View {
        let o = model.phoneOutcome ?? PhoneOutcome()
        let size = { (b: Int64?) in b.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "" }
        var stats: [(String, String)] = []
        var lines: [String] = []
        if !a.exported {
            stats.append((t("app.done.name"), a.name))
            if let end = a.expiresAt {
                let days = max(0, Int(ceil(end.timeIntervalSinceNow / 86400)))
                let day = end.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(Locale(identifier: language)))
                stats.append((t("app.done.expires"), t(a.expiresKnown ? "app.done.expiresValue" : "app.done.expiresEstimate")
                    .replacingOccurrences(of: "{0}", with: day).replacingOccurrences(of: "{1}", with: "\(days)")))
            }
            stats.append((t("app.done.data"), (o.packBytes ?? 0) == 0 ? t("app.done.pushedNone")
                : t("app.done.pushed").replacingOccurrences(of: "{0}", with: "\(o.packFiles ?? 0)").replacingOccurrences(of: "{1}", with: size(o.packBytes))))
            lines = notes + [t("app.done.open").replacingOccurrences(of: "{0}", with: a.name)]   // 先信任开发者（装机页给的），再打开
        } else {
            lines.append(a.signedCert.isEmpty ? t("app.export.unsigned") : t("app.export.signedCert").replacingOccurrences(of: "{0}", with: a.signedCert))
        }
        let files: [(String, String)] = a.exported
            ? [((a.ipaPath as NSString).lastPathComponent, size(a.ipaBytes)), ((a.s2armPath as NSString).lastPathComponent, size(a.s2armBytes))]
                + (a.resourceLinked && !a.resourcePath.isEmpty ? [((a.resourcePath as NSString).lastPathComponent,
                    [size(a.resourceBytes), t("app.export.noExtraSpace")].filter { !$0.isEmpty }.joined(separator: " · "))] : [])
            : []
        return VStack(alignment: .leading, spacing: 24) {
            // 大标题用短句（装机窗只有 600 宽）：装到哪台 / 哪款游戏放副标题，各项事实逐行「名称 + 值」，长值换行不截断
            headline(seal: AnyView(SuccessSeal()), title: t(a.exported ? "phone.headline.export" : "phone.headline.install"),
                     subtitle: a.exported ? t("app.export.title").replacingOccurrences(of: "{0}", with: a.name) : t("phone.done.install").replacingOccurrences(of: "{0}", with: device))
            if a.exported {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: a.ipaPath)]) } label: {
                    Text(t("app.export.folder").replacingOccurrences(of: "{0}", with: (a.gameFolder as NSString).abbreviatingWithTildeInPath))
                        .font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).underline().launcherWrap().multilineTextAlignment(.leading)
                }
                .controllerButtonStyle(.plain).help(a.gameFolder).controllerID("app.export.folder")
            }
            if !stats.isEmpty {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                    ForEach(Array(stats.enumerated()), id: \.offset) { _, s in PhoneJobFact(label: s.0, text: s.1) }
                }
            }
            if !files.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("app.export.files")).launcherLabel()
                    ForEach(Array(files.enumerated()), id: \.offset) { _, f in
                        HStack(spacing: 8) {
                            Image(systemName: "doc").foregroundStyle(.secondary)
                            Text(f.0).font(LauncherTheme.TypeStyle.body).lineLimit(1).truncationMode(.middle)
                            if !f.1.isEmpty { Text(f.1).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).monospacedDigit() }
                        }
                    }
                    if a.exported, !a.resourceLinked, !a.resourcePath.isEmpty {
                        Text(t("app.export.imgElsewhere").replacingOccurrences(of: "{0}", with: a.resourcePath)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary)
                            .launcherWrap().textSelection(.enabled)
                    }
                }
                .accessibilityIdentifier("app.export.files")
            }
            VStack(alignment: .leading, spacing: 8) {
                if !a.exported { Text(t("phone.next")).launcherLabel() }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(LauncherCopy.note(line)).font(a.exported ? LauncherTheme.TypeStyle.detail : LauncherTheme.TypeStyle.body).foregroundStyle(a.exported ? LauncherTheme.Colors.secondary : LauncherTheme.Colors.text).launcherWrap()   // 装好后要照做的用正文
                }
            }
            if a.exported, !a.nextSteps.isEmpty {   // 下一步：只给这次签名方式那一段（作业层 app_folder.next_steps，按界面语言写好）
                VStack(alignment: .leading, spacing: 12) {
                    Text(t("phone.next")).launcherLabel()
                    ForEach(Array(a.nextSteps.enumerated()), id: \.offset) { k, step in
                        HStack(alignment: .top, spacing: LauncherTheme.Space.medium) {
                            NumberMark(k + 1)
                            Text(LauncherCopy.note(step)).font(LauncherTheme.TypeStyle.body).launcherWrap()
                        }
                    }
                    if !a.readmePath.isEmpty {
                        Text(t("app.export.readme").replacingOccurrences(of: "{0}", with: (a.readmePath as NSString).lastPathComponent).trimmingCharacters(in: CharacterSet(charactersIn: "。"))).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("app.export.next")
            }
            LauncherFlowRow(spacing: 12, rowSpacing: 12) {
                let reveal = Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: a.ipaPath)]) } label: { Label(t("app.done.reveal"), systemImage: "folder") }
                Group {   // 只导出了文件：下一步就是打开它；已经装到手机上了：文件不是重点
                    if a.exported { reveal.controllerButtonStyle(LauncherPrimaryButtonStyle()) } else { reveal.controllerButtonStyle(LauncherSecondaryButtonStyle()) }
                }
                    .disabled(a.ipaPath.isEmpty).controllerID("app.reveal").accessibilityIdentifier("app.reveal")
                if a.exported, !a.readmePath.isEmpty {
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: a.readmePath)) } label: { Label(t("app.export.openReadme"), systemImage: "doc.text") }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("app.readme").accessibilityIdentifier("app.readme")
                }
            }
            SGradeResultView(results: o.sgrade, text: { t($0) })
        }
        .accessibilityIdentifier(a.exported ? "app.exported" : "app.installed")
    }

    // ---- 失败：红色标记、哪件事没成、原因、怎么办、按钮 ----
    /// 独立 App 已装上、资源没推完（作业失败结果 appInstalled）
    private var partial: Bool { session.kind == .install && model.phoneAppPartial != nil }

    private var failure: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            headline(seal: AnyView(StatusSeal(symbol: "xmark", color: LauncherPalette.danger)), title: partial ? t("app.failed.partial") : failureTitle, subtitle: "")
            failureReason
            if let choice = model.pushChoice, session.failureCode == PhoneOverview.choiceRequiredCode, session.kind == .install || session.kind == .pushSelected {
                chooser(choice)
            }
            LauncherFlowRow(spacing: 12, rowSpacing: 12) {
                // 还没用 Apple ID 登录 / 登录过期（0.6.0 Mac：S2Arm 自己登录）：就在这里登录，登录好再点一次（RECOVERY 的「登录 Apple ID」指的就是它）
                if let code = session.failureCode, let reason = S2ArmLauncherModel.appleLoginCodes[code] {
                    Button { model.openAppleLogin(host: model.installViewOpen != nil ? "install" : "main", reason: reason) } label: {
                        Label(t("install.login.open"), systemImage: "person.crop.circle")
                    }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).controllerID("phone.appleLogin").controllerShortcut(.rightTrigger)
                }
                if session.kind == .pushSelected {   // 「更新所选」有款没推成（#1756）：续推没推成的那几款
                    retryButton { model.retryUpdateSelected() }
                }
                if session.kind == .install, let retry = model.lastInstallRetry {   // 单款推到 iPhone / 导出没走成：同样的参数再来一次（0.6.4）
                    retryButton { retry() }
                }
                if session.kind == .installUpdate {
                    retryButton { model.retryPhoneUpdate() }
                }
                // 装到 iPhone / 更新没走成（没连手机、签不上…）：换另一条路——导出自签包，不连手机也能一步走完
                if !exporting, session.kind == .install || session.kind == .installUpdate {
                    Button { model.switchToSelfSign(session, language: language) } label: { Label(loc.t("s2arm.phoneFailed.selfSign"), systemImage: "signature") }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(model.phoneBusy).controllerID("phone.switchExport")
                        .launcherTooltip(t("phone.switch_export.tip"))
                }
                CopyReportButton(model: model, gameID: session.gameID, operations: [session.kind.rawValue], fallback: session.message)
            }
            ReportHint()
        }
        .accessibilityIdentifier("phone.failed")
    }

    private var failureTitle: String {
        switch session.kind {
        case .installRemove: return loc.t("install.remove.failed")
        case .installRestore: return loc.t("restore.failed.title")
        default: return loc.t("s2arm.phoneFailed." + (exporting ? "export" : kindKey))
        }
    }

    /// 常见原因 → 原因一句 + 要做的事（文案键 s2arm.phoneFailed.*；有 `.note` 的后面跟一句灰字：在哪里开、为什么）。其余错误码照作业层原句
    static let failureSteps: [String: (reason: String, steps: [String])] = [
        "device_not_connected": ("missing", ["cable", "trust", "developer"]),
        "device_not_visible": ("unseen", ["replug", "trust", "developer"]),
        "device_pairing_required": ("untrusted", ["replug", "trust"]),
        "developer_mode_required": ("developerOff", ["developer", "restarted"]),
        "device_tunnel_unavailable": ("cutOff", ["direct", "home", "restart"]),
        "device_locked": ("locked", ["unlock"]),
        "free_app_limit": ("appsFull", ["removeApp"]),
        "free_appid_limit": ("idsUsed", ["waitOrSwitch"]),
        "xcode_account_missing": ("xcodeNoAccount", ["xcodeSettings", "xcodeAdd"]),
    ]

    /// 原因 + 怎么办：两件以上编号，一件就一行
    @ViewBuilder private var failureReason: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            if !partial, let known = session.failureCode.flatMap({ Self.failureSteps[$0] }) {
                Text(failureText(known.reason)).font(LauncherTheme.TypeStyle.section).launcherWrap()
                VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                    ForEach(Array(known.steps.enumerated()), id: \.element) { k, step in
                        HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.medium) {
                            if known.steps.count > 1 { NumberMark(k + 1) }
                            LauncherFlowRow(spacing: LauncherTheme.Space.medium, rowSpacing: 2) {
                                Text(failureText(step)).font(LauncherTheme.TypeStyle.body).launcherWrap()
                                if Self.notedSteps.contains(step) { Text(failureText(step + ".note")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap() }
                            }
                        }
                    }
                }.padding(.top, known.steps.count > 1 ? LauncherTheme.Space.xSmall : 0)
            } else {
                if !session.message.isEmpty {   // 作业层的长句不加粗：几行粗体读不出重点
                    Text(loc.backend(session.message)).font(session.message.count > 24 ? LauncherTheme.TypeStyle.body : LauncherTheme.TypeStyle.section).lineSpacing(2).launcherWrap()
                }
                let next = partial ? t("app.failed.partialNext") : session.suggestion.isEmpty ? "" : loc.backend(session.suggestion)   // 资源没推完：重试只推剩下的
                if !next.isEmpty { Text(next).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).lineSpacing(2).launcherWrap() }
            }
        }
        .textSelection(.enabled).frame(maxWidth: 560, alignment: .leading)
        .padding(.bottom, LauncherTheme.Space.small)
    }
    private static let notedSteps: Set<String> = ["developer", "direct", "removeApp", "waitOrSwitch", "xcodeAdd"]
    private func failureText(_ key: String) -> String {
        loc.t("s2arm.phoneFailed." + key).replacingOccurrences(of: "{0}", with: model.deviceKind(of: model.phoneOutcome?.device ?? model.installDeviceID))
    }

    private var needsLogin: Bool { session.failureCode.map { S2ArmLauncherModel.appleLoginCodes[$0] != nil } ?? false }

    /// 重试：一页只有一颗主按钮，要先登录时主按钮是「登录」
    @ViewBuilder private func retryButton(_ action: @escaping () -> Void) -> some View {
        let button = Button(action: action) { Label(t("phone.retry"), systemImage: "arrow.clockwise") }.disabled(model.phoneBusy).controllerID("phone.retry")
        if needsLogin { button.controllerButtonStyle(LauncherSecondaryButtonStyle()) }
        else { button.controllerButtonStyle(LauncherPrimaryButtonStyle()).controllerShortcut(.rightTrigger) }
    }

    /// 推送停在「装着不止一个 S2Arm、还没选」：就在失败页列出候选（同总控台「选用哪个 S2Arm」：只写事实、不推荐），点一个记住并自动重推刚才那一次
    private func chooser(_ choice: S2ArmLauncherModel.PushChoice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("console.choose.title").replacingOccurrences(of: "{0}", with: model.deviceKind(of: choice.device))).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
            ForEach(choice.candidates, id: \.bundleId) { c in
                Button { model.chooseApp(device: choice.device, bundleId: c.bundleId) } label: {
                    HStack(spacing: 8) {
                        if model.consoleChoosing == c.bundleId { LauncherSpinner() } else { Image(systemName: "app") }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(S2ArmLauncherModel.candidateLabelKeys(c).map { t($0) }.joined(separator: " · ")).font(LauncherTheme.TypeStyle.detailStrong)
                            Text(c.bundleId + (c.team.isEmpty ? "" : " · " + t("console.choose.team").replacingOccurrences(of: "{0}", with: c.team)))
                                .font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("phone.chooseApp." + c.bundleId)
                .disabled(model.consoleChoosing != nil || model.phoneBusy)
                .accessibilityIdentifier("phone.chooseApp." + c.bundleId)
            }
            if let why = model.consoleChooseError {
                Text(loc.backend(why)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning).launcherWrap()
            }
        }.accessibilityIdentifier("phone.chooseApp")
    }

    /// 这次失败是作业层可确认继续的停装（会挤掉别处装的游戏 / 存档没能备份 / 都要按新版重出……，S2ArmLauncherModel.confirmCodes），且待确认的就是这一单
    private var pendingConfirm: S2ArmLauncherModel.DropConfirm? {
        guard let d = model.dropConfirm, d.kind == session.kind, session.failureCode == d.code else { return nil }
        return d
    }

    // ---- 认得出的风险：就在这页里问（「仍然继续」/「先不」），不弹散的对话框（维护者 11-11：玩家主动点了装机，认得出的让他确认，确认了就装）----
    //   标题取这个码在体验规格表里的 title（作业层那边写），正文是作业层的原句（说清是哪几款 / 为什么）
    private var dropAsk: some View {
        let code = pendingConfirm?.code ?? "container_would_drop"
        let title = BackendText.errorTitle(code, language: language, device: model.installTargetKind) ?? t("install.drop_title")
        return VStack(alignment: .leading, spacing: 20) {
            // 要玩家点头的事必须看得全：标题、正文都换行不省略（headline 的标题行固定一行），作业层给的办法也画出来
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                ResultTitle(text: title) { StatusSeal(symbol: "exclamationmark", color: LauncherPalette.warning) }
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("phone.title")
                Text(loc.backend(session.message)).font(LauncherTheme.TypeStyle.body).launcherWrap().textSelection(.enabled)
            }
            if !session.suggestion.isEmpty {
                PhoneJobFact(label: t("phone.next"), text: loc.backend(session.suggestion))
            }
            LauncherFlowRow(spacing: 12, rowSpacing: 12) {
                Button { if let d = model.dropConfirm { model.confirmDrop(d) } } label: { Text(t(S2ArmLauncherModel.confirmAcceptLabel(pendingConfirm?.code))) }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).controllerID("phone.drop.confirm").controllerShortcut(.rightTrigger)
                // 这个码有并列的另一条路（共享体验表 alternate，如新建证书确认的「改用已有证书」）：玩家自己选，点了不重发、去那个动作的落点
                if let d = pendingConfirm, let alt = S2ArmLauncherModel.confirmAlternates[d.code] {
                    Button(t(alt.labelKey)) { model.takeConfirmAlternate(d) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).accessibilityIdentifier("phone.drop.alternate")
                }
                Button(t("phone.drop.cancel")) { model.dropConfirm = nil; model.backFromPhone() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).accessibilityIdentifier("phone.drop.cancel")
            }
        }
        .accessibilityIdentifier("phone.drop")
    }

    private func headline(seal: AnyView, title: String, subtitle: String) -> some View {
        LauncherHeadingLine {
            ResultTitle(text: title) { seal }.accessibilityIdentifier("phone.title")
        } subtitle: {
            if !subtitle.isEmpty {
                Text(subtitle).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private var details: some View { JobDetails(session: session) }

    /// 「1 分 5 秒」「45 秒」/「1 min 5 s」
    static func duration(_ seconds: Double, language: String) -> String {
        let s = max(0, Int(seconds.rounded()))
        return ExportSessionView.duration(seconds: s, exact: true, language: language)   // 同出包页一套写法（共享文案表 duration.*）
    }
}

/// 步骤前面的编号
private struct NumberMark: View {
    let n: Int
    init(_ n: Int) { self.n = n }
    var body: some View { Text("\(n)").font(LauncherTheme.TypeStyle.badge).frame(width: 22, height: 22).background(LauncherTheme.Colors.control, in: Circle()) }
}

/// 失败 / 取消的标记：和成功的 SuccessSeal 同尺寸，线条圆圈 + 符号，不垫底色
struct StatusSeal: View {
    let symbol: String
    let color: Color
    var body: some View {
        Image(systemName: symbol + ".circle").resizable().scaledToFit().fontWeight(.medium).foregroundStyle(color)
            .frame(width: LauncherTheme.Metrics.sealMark, height: LauncherTheme.Metrics.sealMark)
            .frame(width: LauncherTheme.Metrics.statusIcon, height: LauncherTheme.Metrics.statusIcon).accessibilityHidden(true)
    }
}

/// 结果页的版式：所有文字和按钮对齐同一条左缘，状态图标单独挂在左边
enum ResultLayout {
    static let indent = LauncherTheme.Metrics.statusIcon + LauncherTheme.Space.medium
}

/// 结果页的大标题；状态图标画在标题左边的留白里，外层要留出 `ResultLayout.indent`
struct ResultTitle<Seal: View>: View {
    let text: String
    @ViewBuilder let seal: Seal
    var body: some View {
        Text(text).font(LauncherTheme.TypeStyle.title)
            .overlay(alignment: .topLeading) { seal.offset(x: -ResultLayout.indent, y: 4) }
            .accessibilityElement(children: .combine)
    }
}

/// 作业页的状态：进行中一个小圆点加一行字；结束了就是这页的标题，前面换成结果图标
struct SessionStatusLine: View {
    let text: String
    let color: Color
    let finished: JobOutcome.State?
    var moving = true   // 在做事；游戏已经开着（一开几小时）就不动
    private var symbol: String {
        switch finished {
        case .completed?: return "checkmark"
        case .cancelled?: return "minus"
        default: return "xmark"
        }
    }
    var body: some View {
        HStack(spacing: finished == nil ? LauncherTheme.Space.small : LauncherTheme.Space.medium) {
            if finished == nil { Circle().fill(color).frame(width: 9, height: 9) }
            else { StatusSeal(symbol: symbol, color: color) }   // 每个结果页同一种图标
            Text(text).font(finished == nil ? LauncherTheme.TypeStyle.section : LauncherTheme.TypeStyle.title)
                .launcherProcessing(finished == nil && moving)
        }
    }
}

/// 失败页的一条事实：灰色小标题 + 正文（「原因」「下一步」）
struct PhoneJobFact: View {
    let label: String
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
            Text(text).font(LauncherTheme.TypeStyle.body).launcherWrap().textSelection(.enabled)
        }
    }
}

/// 进度一块：左边大字（百分比，或做完的结论），右边小字（现在做到哪一步），下面一条进度条。
/// 只写一次：不再另外列步骤、不转圈——进度条自己就在说「还在做」
struct JobProgressBlock: View {
    let title: String
    let step: String
    let value: Double
    /// 做完了：标题小一号写结论，整条变绿
    var done = false

    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            HStack(alignment: .lastTextBaseline, spacing: LauncherTheme.Space.section) {
                Text(title).font(done ? LauncherTheme.TypeStyle.title : LauncherTheme.TypeStyle.hero).monospacedDigit().lineLimit(1).fixedSize()
                    .contentTransition(.numericText()).animation(.easeOut(duration: 0.5), value: title)
                Text(step).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).multilineTextAlignment(.trailing).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: 48, alignment: .bottom)   // 百分比换成结论时，进度条不上下跳
            LauncherProgressBar(value: done ? 1 : value, tint: done ? LauncherPalette.ready : LauncherTheme.Colors.progress)
        }
    }
}

/// 作业进行中（装到 iPhone、装到 Apple TV 共用）：整体进度（只增不减，作业层 overall）和现在这一步、要玩家动手的提示。
/// `status`：还没走到第一步时写的字
struct JobRunningView: View {
    @EnvironmentObject var loc: Localizer
    let session: JobSession
    let status: String

    /// 步骤名里括号的补充说明不写在进度旁边：各语言都太长，详细过程里有全文
    static func short(_ step: String) -> String {
        guard let cut = step.firstIndex(where: { "（(".contains($0) }), cut > step.startIndex else { return step }
        return step[..<cut].trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        let p = session.progress
        VStack(alignment: .leading, spacing: LauncherTheme.Space.section) {
            JobProgressBlock(title: "\(Int(p.whole * 100))%", step: session.phase == .stopping ? loc.t("s2arm.job.stopping") : session.stages.last.map { Self.short(loc.backend($0)) } ?? status, value: p.whole)
                .accessibilityElement(children: .combine)
            // 要玩家动手（钥匙串授权：作业事件 keychainPrompt）：单独一块醒目的提示
            if p.keychainPrompt { LauncherWarning(loc.t("s2arm.job.action"), loc.t("s2arm.job.keychain")).accessibilityIdentifier("phone.action") }
            if p.unit == "files", !p.countText.isEmpty { Text(p.countText).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).monospacedDigit() }
        }
    }
}

/// 详细过程：作业日志收起来，默认不展开
struct JobDetails: View {
    @EnvironmentObject var loc: Localizer
    let session: JobSession
    @State private var open = false

    var body: some View {
        if !session.log.isEmpty {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                Button { withAnimation(.easeInOut(duration: 0.18)) { open.toggle() } } label: {   // 字和上面的正文同一条左缘，箭头在最右，整列可点（同出包页的日志）
                    HStack(spacing: 6) {
                        Text(BackendText.launcherText("phone.details", language: loc.lang.sharedCode)).font(LauncherTheme.TypeStyle.detail)
                        Spacer(minLength: 0)
                        LauncherDisclosureArrow(open: open)
                    }.foregroundStyle(.secondary).launcherExpandRow()
                }.controllerButtonStyle(.launcherSteady).controllerRingRadius(LauncherTheme.Focus.rowRadius).controllerID("phone.details").launcherList()
                if open {
                    VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                        ForEach(Array(session.log.enumerated()), id: \.offset) { _, line in
                            Text(loc.backendLine(line)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .accessibilityIdentifier("phone.details")
        }
    }
}
