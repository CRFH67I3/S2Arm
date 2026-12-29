// S2Arm（不是上游文件）：添加游戏 / 放密钥弹窗（11-08 维护者）。拖进来或点按钮选；密钥选好后按「导入密钥」才导入；添加的游戏缺密钥时，在清单下面选好就直接导入并重新检查。作业的进度和失败原因都留在弹窗里，成了自动关。
// 游戏能不能不要密钥由作业层判（解包好的游戏不要，NSP / XCI 要，keys_missing），这里不判格式。
// InlineProgress 是欢迎页下载行和这里共用的进度条。
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct ImportSheet: View {
    enum Kind { case games, keys }

    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let kind: Kind
    @State private var targeted = false
    @State private var dropHint: String?
    /// 放密钥弹窗里选好的文件，按「导入密钥」才导入
    @State var keyFile: URL?
    /// 点「查看」捲到的那一款；`tick` 让同一款也能再亮一次
    @State private var spot: (id: String, tick: Int)?
    @State private var lit: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var page: S2ArmLauncherModel.ImportPage { model.importPage ?? (kind == .games ? .selection : .keys) }
    private var language: String { loc.lang.sharedCode }

    private func w(_ id: String) -> String {
        BackendText.launcherText("welcome.sheet." + (page == .selection ? "games." : "keys.") + id, language: language)
    }
    private func common(_ id: String) -> String { BackendText.launcherText("welcome.sheet." + id, language: loc.lang.sharedCode) }

    private var job: JobSession? {
        guard let s = model.session, [.keys, .importGames].contains(s.kind) else { return nil }
        return s
    }
    private var failure: String? {
        guard let f = model.inlineFailure, [.keys, .importGames].contains(f.kind) else { return nil }
        return f.message
    }

    /// 正在逐个检查，或检查完有问题：同一页换内容，不另开弹窗。
    /// 还没有密钥时添加的 NSP / XCI 不会读，只记下来等密钥：等作业层真的读到某一个才列清单
    var checking: Bool {
        job != nil && !model.importChecks.isEmpty && (kind == .keys || model.importFromKeys || job?.kind == .keys || model.keysReady == true || model.importChecks.contains { $0.state != .waiting })
    }
    private var showsList: Bool { checking || page == .results }
    /// 添加的游戏缺密钥：清单下面直接选，不另开弹窗
    var needsKeys: Bool { kind == .games && !checking && page == .results && !model.importFromKeys && !model.pendingImport.isEmpty }
    /// 清单下面露出放密钥的那一行：还没有密钥，或现有的读不了
    var showsKeyPicker: Bool { !checking && page == .results && (needsKeys || model.importKeyProblem) }
    /// 每一款都在等密钥，还没有东西检查过
    private var nothingChecked: Bool { needsKeys && !model.importChecks.contains { $0.state == .ready || $0.state == .failed } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsList {
                checklist
            } else {
                picker
                Spacer(minLength: LauncherTheme.Space.section)
            }
            footer
                .layoutPriority(1)
        }
        .launcherSheet(.form, height: nil, minHeight: 404)   // 选文件、检查、结果是同一页换内容：不矮于第一步
        .onExitCommand { cancel() }
    }

    private func resultText(_ id: String, count: Int? = nil) -> String {
        let text = common("result." + id)
        return count.map { text.replacingOccurrences(of: "{0}", with: String($0)) } ?? text
    }

    private func counted(_ id: String, _ values: Int...) -> String {
        values.enumerated().reduce(loc.t(id)) { $0.replacingOccurrences(of: "{\($1.offset)}", with: "\($1.element)") }
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(BackendText.launcherText(kind == .keys ? "welcome.sheet.keys.title" : "welcome.sheet.games.title", language: language)).launcherSheetHeader()
            // 窗口放不下时先缩清单，还不够就整段滚：标题和底栏的按钮一直完整
            ScrollViewReader { proxy in
                ViewThatFits(in: .vertical) {
                    ForEach((5...10).reversed(), id: \.self) { checklistBody(.rows($0)) }
                    checklistBody(.short)
                    LauncherScroll { checklistBody(.flat) }
                }
                .onAppear { if let id = current?.id { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: current?.id) { id in scroll(proxy, to: id, .center) }
                .onChange(of: checking) { on in if !on { scroll(proxy, to: model.importChecks.first?.id, .top) } }   // 有问题的排最前面
                .onChange(of: spot?.tick) { _ in scroll(proxy, to: spot?.id, .center) }
            }
            .task(id: spot?.tick) {
                guard let id = spot?.id else { return }
                lit = id
                try? await Task.sleep(for: .seconds(0.6))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { lit = nil }
            }
        }
    }

    private var current: ImportCheck? { model.importChecks.first { $0.state == .checking } }

    private func scroll(_ proxy: ScrollViewProxy, to id: String?, _ anchor: UnitPoint) {
        guard let id else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: anchor) }
    }

    /// 下一款要处理的，到底了回第一款
    private func showNextProblem() {
        let ids = attention.map(\.id)
        guard !ids.isEmpty else { return }
        let next = spot.flatMap { ids.firstIndex(of: $0.id) }.map { ($0 + 1) % ids.count } ?? 0
        spot = (ids[next], (spot?.tick ?? 0) + 1)
    }

    private func checklistBody(_ fit: ImportChecklist.Fit) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            if checking { checkingHead } else { resultHead }
            ImportChecklist(checks: model.importChecks, checking: checking, needsKeys: needsKeys, fit: fit, lit: lit)
            if showsKeyPicker { keyPicker.padding(.top, LauncherTheme.Space.small) }
        }
        .padding(.horizontal, LauncherTheme.Space.page).padding(.top, LauncherTheme.Space.xLarge).padding(.bottom, LauncherTheme.Space.section)
    }

    private var checkingHead: some View {
        let total = model.importChecks.count
        // 全部读完、结果还没出来的那一下没有「正在检查」的：算到最后一个，不退回第 1 个
        let done = model.importChecks.filter { $0.state == .ready || $0.state == .failed }.count
        let current = model.importChecks.firstIndex { $0.state == .checking } ?? min(done, total)
        return VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            HStack(spacing: LauncherTheme.Space.small) {
                Text(loc.t("s2arm.import.checkingGames")).font(LauncherTheme.TypeStyle.section).launcherProcessing()
                Spacer(minLength: 0)
                if total > 1 {
                    (Text("\(min(current + 1, total))").foregroundColor(LauncherTheme.Colors.text) + Text(" / \(total)").foregroundColor(LauncherTheme.Colors.secondary))
                        .font(LauncherTheme.TypeStyle.detail).monospacedDigit().accessibilityIdentifier("import.position")
                }
            }
            // 只有一个文件时没有「第几个」可算，用这个文件自己的读取进度
            LauncherProgressBar(value: total > 1 ? Double(current) / Double(total) : job?.progress.fraction)
        }
    }

    private var resultHead: some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text(loc.t(nothingChecked ? "s2arm.import.unchecked" : "s2arm.import.checked")).font(LauncherTheme.TypeStyle.section)
                Text(resultSummary).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).truncationMode(.middle).launcherTooltip(resultSummary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !problems.isEmpty { CopyErrorsButton(checks: problems, id: "import.copyErrors") }
            if !needsKeys {
                Button { model.retryImport() } label: { Label(resultText("retry"), systemImage: "arrow.clockwise") }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("import.retry")
            }
        }
    }

    /// 选密钥的一行：拖进来或按按钮，选好就直接导入，接着检查等着的游戏
    private var keyPicker: some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Radius.card)
        return HStack(spacing: LauncherTheme.Space.medium) {
            Image(systemName: "key").font(.system(size: LauncherTheme.IconSize.status)).foregroundStyle(targeted ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(needsKeys ? common("keys.drop") : loc.t("s2arm.keys.drop")).font(LauncherTheme.TypeStyle.section).launcherWrap()
                Text(loc.t(needsKeys ? "s2arm.import.keysFirst" : "s2arm.keys.recheck")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { accept(pick(title: common("keys.browse"), folders: false)) } label: {
                Label(needsKeys ? common("keys.browse") : loc.t("s2arm.keys.change"), systemImage: needsKeys ? "folder" : "key")
            }
            .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("import.keys.browse").disabled(model.busy)
        }
        .padding(.leading, LauncherTheme.Space.large).padding(.trailing, LauncherTheme.Space.small).padding(.vertical, LauncherTheme.Space.small)
        .background(targeted ? LauncherTheme.Colors.hover : LauncherTheme.Colors.card, in: shape)
        .overlay(shape.strokeBorder(targeted ? LauncherTheme.Colors.focus : LauncherTheme.Colors.borderStrong, style: StrokeStyle(lineWidth: targeted ? 1.5 : 1, dash: [7, 5])))
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
            LauncherView.fileURLs(providers) { accept($0) }
            return true
        }
    }

    private var problems: [ImportCheck] { model.importChecks.filter { $0.state == .failed } }

    /// 「查看」一款一款走过去的：有问题的，和还在等密钥的
    private var attention: [ImportCheck] { model.importChecks.filter { $0.state == .failed || (needsKeys && $0.state == .unprocessed) } }

    private var resultSummary: String {
        let total = model.importChecks.count, done = model.importedSourceCount, bad = problems.count
        if nothingChecked { return counted(total == 1 ? "s2arm.import.pickedOne" : "s2arm.import.pickedMany", total) }
        let parts = [counted(done == 1 ? "s2arm.import.doneOne" : "s2arm.import.doneMany", done)]
            + (bad == 0 ? [] : [counted(bad == 1 ? "s2arm.import.badOne" : "s2arm.import.badMany", bad)])
        return parts.joined(separator: " · ")
    }

    private func folder(_ file: URL) -> String { (file.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }

    /// 回报用：每个有问题的文件写文件名、错误名称和代码、诊断原文
    static func copyErrors(_ checks: [ImportCheck], loc: Localizer = Localizer(), to clipboard: ClipboardWriting = SystemClipboard()) -> Bool {
        clipboard.write(errorText(checks, loc: loc))
    }
    static func errorText(_ checks: [ImportCheck], loc: Localizer) -> String {
        checks.map { check in
            [check.fileName, check.problem(loc) + (check.code.map { " · " + $0 } ?? ""), check.diagnostic].filter { !$0.isEmpty }.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    private var footer: some View {
        LauncherSheetFooter {
            if let notice {   // 整个弹窗的提醒放左下角，按钮在右边
                Text(notice.text).font(LauncherTheme.TypeStyle.detail).foregroundStyle(notice.failed ? LauncherPalette.danger : LauncherPalette.warning).lineLimit(3).launcherWrap()
                    .accessibilityIdentifier("import.notice")
                if !notice.failed, attention.count < model.importChecks.count {
                    Button { showNextProblem() } label: { Text(loc.t("s2arm.import.show")).font(LauncherTheme.TypeStyle.detail).underline() }
                        .controllerButtonStyle(LauncherTintTextButtonStyle(tint: LauncherPalette.warning))
                        .launcherHandCursor().controllerID("import.show")
                }
            }
            Spacer(minLength: 0)
            if let notice, notice.failed {
                CopyReportButton(model: model, gameID: nil, operations: ["import", "keys", "setup"], fallback: notice.text).fixedSize().launcherTooltip(loc.reportHint)
            }
            if !checking, page == .results {   // 读得了的已经收进游戏库，没有东西可以取消；缺密钥的留着，之后放好密钥接着检查
                Button(loc.t("free.done"), icon: "checkmark") { model.finishImport() }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).controllerID("import.done").controllerShortcut(.rightTrigger, .back)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(common("cancel"), icon: "xmark") { cancel() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerShortcut(.back)
                    .disabled(job?.phase == .stopping)
                if !checking, page == .keys {
                    Button(loc.t("s2arm.welcome.keysAction"), icon: "key") { importKey() }
                        .controllerButtonStyle(LauncherPrimaryButtonStyle()).controllerID("import.keys.submit").controllerShortcut(.rightTrigger)
                        .keyboardShortcut(.defaultAction).disabled(keyFile == nil || model.busy || failure != nil)
                }
            }
        }
    }

    /// 后端说明太长、底栏放不下的两句，换成一句短的
    private static let shortReasons = ["选的是游戏文件，不是密钥：这里要的是 prod.keys 文本文件（通常几十 KB）；游戏请从「添加游戏」导入。": "s2arm.keys.isGame",
                                       "选的密钥文件找不到了（可能被移动、删除，或还在 iCloud 里没下载到本机）：请重新选择 prod.keys。": "s2arm.keys.gone"]

    private var notice: (text: String, failed: Bool)? {
        guard job == nil else { return nil }
        // 密钥没放成：原有的不变，原因写在这里，放密钥的地方留着
        let refused = dropHint ?? (page == .keys || model.inlineFailure?.kind == .keys ? failure.map { Self.shortReasons[$0].map(loc.t) ?? LauncherCopy.note(loc.backend($0)) } : nil)
        if page != .selection, let refused { return (refused, true) }
        guard page == .results else { return nil }
        if let message = model.importBatchFailure { return (LauncherCopy.note(loc.backend(message)), true) }
        let waiting = model.pendingImport.count, bad = problems.count
        if needsKeys { return (counted(waiting == 1 ? "s2arm.import.keysMissingOne" : "s2arm.import.keysMissingMany", waiting), false) }
        return bad == 0 ? nil : (counted(bad == 1 ? "s2arm.import.problemOne" : "s2arm.import.problemMany", bad), false)
    }

    private func importKey() {
        guard let keyFile, !model.busy else { return }
        model.importKeys(keyFile)
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(w("title")).launcherSheetHeader()
            VStack(alignment: .leading, spacing: 0) {
            Group {
                if let job {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(job.name).font(LauncherTheme.TypeStyle.card).lineLimit(1)
                        InlineProgress(session: job)
                        if !job.message.isEmpty, job.message != job.stage, job.message != "操作完成" {
                            Text(loc.backend(job.message)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    dropZone
                }
            }
            .frame(minHeight: 96, maxHeight: .infinity)   // 占满标题和底栏之间，跟着弹窗高度伸缩；整页不滚
            .padding(.top, 20)
            .animation(.easeOut(duration: 0.2), value: job == nil)
            if hasMessages {   // 投放区先让出高度；不够时报错和按钮并成一行；还放不下才让这一段滚，滚到底栏那条线为止
                ViewThatFits(in: .vertical) {
                    messages(compact: false)
                    messages(compact: true)
                    LauncherScroll { messages(compact: true).padding(.bottom, LauncherTheme.Space.section).launcherScrollContent() }
                        .launcherScrollGutter().padding(.bottom, -LauncherTheme.Space.section)
                }.layoutPriority(1)
            }
            }
            .padding(.horizontal, LauncherTheme.Space.page)
        }
    }

    private var hasMessages: Bool {
        page == .selection && (failure != nil || (job == nil && (dropHint != nil || !model.importNoBase.isEmpty)))
    }

    private func messages(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if page == .selection, job == nil, !model.importNoBase.isEmpty {   // #797：刚添加的款缺本体
                Text(model.importNoBase.map { BackendText.launcherText("import.noBase", language: loc.lang.sharedCode).replacingOccurrences(of: "{0}", with: $0) }.joined(separator: "\n"))
                    .font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.warning)
                    .launcherWrap().padding(.top, 12).accessibilityIdentifier("import.noBase")
            }
            if page == .selection, let dropHint, job == nil {
                Text(dropHint).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger)
                    .launcherWrap().padding(.top, 12)
            }
            if let failure {
                let text = Text(loc.backend(failure)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
                let report = CopyReportButton(model: model, gameID: nil, operations: ["import", "keys", "setup"], fallback: failure)
                if compact {
                    HStack(spacing: 12) { text; Spacer(minLength: 0); report }.padding(.top, 12)
                } else {
                    text.padding(.top, 12)
                    report.padding(.top, 8)
                    ReportHint().padding(.top, 4)
                }
            }
        }
    }

    private var dropZone: some View {
        let icon = Image(systemName: page == .selection ? "square.and.arrow.down" : "key").foregroundStyle(targeted ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
        let file = page == .keys ? keyFile : nil   // 选好了：写文件名和它在哪个文件夹
        let title = Text(file?.lastPathComponent ?? w("drop")).font(LauncherTheme.TypeStyle.panelTitle).lineLimit(file == nil ? nil : 1).truncationMode(.middle)
        let browseButton = Button { browse() } label: { Label(file == nil ? w("browse") : loc.t("s2arm.keys.change"), systemImage: file == nil ? "folder" : "key") }
        let button = Group {   // 放密钥的主按钮在底栏，这里是次要的
            if page == .keys { browseButton.controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("import.keys.browse") }
            else { browseButton.controllerButtonStyle(LauncherPrimaryButtonStyle()).controllerShortcut(.rightTrigger) }
        }
        .disabled(model.busy)
        let what = Text(file.map(folder) ?? w("what"))
            .font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(file == nil ? nil : 1).truncationMode(.middle).launcherWrap()
        return ViewThatFits(in: .vertical) {
            VStack(spacing: LauncherTheme.Space.large) {
                icon.font(.system(size: LauncherTheme.IconSize.large, weight: .light)).frame(width: 40, height: 40)
                VStack(spacing: 6) { title; what }
                button
            }.padding(LauncherTheme.Space.large)
            VStack(spacing: LauncherTheme.Space.small) {   // 弹窗矮：图标和标题并成一行
                HStack(spacing: LauncherTheme.Space.small) { icon.font(.system(size: LauncherTheme.IconSize.status)); title }
                what
                button
            }.padding(.horizontal, LauncherTheme.Space.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(targeted ? LauncherTheme.Colors.hover : LauncherTheme.Colors.card, in: RoundedRectangle(cornerRadius: LauncherTheme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Radius.card).strokeBorder(targeted ? LauncherTheme.Colors.focus : LauncherTheme.Colors.borderStrong, style: StrokeStyle(lineWidth: targeted ? 1.5 : 1, dash: [7, 5])))
        .animation(.easeOut(duration: 0.15), value: targeted)
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
            LauncherView.fileURLs(providers) { accept($0) }
            return true
        }
    }

    private static let gameSuffixes: Set<String> = ["nsp", "nsz", "xci", "xcz", "nup"]

    private func accept(_ urls: [URL]) {
        guard !(showsKeyPicker && urls.isEmpty) else { return }
        if page != .selection { model.clearInlineFailure() }
        // 把游戏当成密钥选进来：不用送去读就知道
        let game = page != .selection && urls.first.map { Self.gameSuffixes.contains($0.pathExtension.lowercased()) } == true
        dropHint = game ? loc.t("s2arm.keys.isGame") : urls.isEmpty ? common("dropUnreadable") : model.busy ? common("dropBusy") : nil
        guard dropHint == nil else { return }
        if page == .selection { model.importGames(urls, partialResults: true) }
        else if showsKeyPicker { model.importKeys(urls[0]) }   // 读不了的密钥在左下角说，可以再选
        else { keyFile = urls[0] }
    }

    private func browse() {
        let urls = pick(title: w("browse"), folders: page == .selection)
        if !urls.isEmpty { accept(urls) }
    }

    private func pick(title: String, folders: Bool) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = true
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = folders
        return LauncherWindowPresenter.current.runPanel(panel) == .OK ? panel.urls : []
    }

    private func cancel() {
        if job != nil { model.stop(); return }
        dropHint = nil
        if needsKeys { model.finishImport(); return }   // 同「完成」：缺密钥的留着
        model.cancelImport()
    }
}

/// 进度条 + 「百分比 · 已下 / 总量 · 速度 · 已用 · 还剩」，每秒走一次倒计时。没有读数时显示作业当前阶段。
struct InlineProgress: View {
    let session: JobSession
    @EnvironmentObject var loc: Localizer

    var body: some View {
        let p = session.progress
        VStack(alignment: .leading, spacing: 6) {
            LauncherProgressBar(value: p.fraction)
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let parts = [p.fraction.map { "\(Int($0 * 100))%" }, p.unit == "%" ? "" : p.countText, p.unit == "B" ? p.rateText : "",
                             p.fraction == nil ? loc.backend(session.stage) : p.clock(at: timeline.date, left: loc.t("prog.eta"))]
                Text(parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(LauncherTheme.TypeStyle.detail).monospacedDigit().lineLimit(1).launcherProcessing()
            }
        }
    }
}

/// 「复制错误」：复制好了变成打勾的「已复制」，一秒半后变回来
struct CopyErrorsButton: View {
    @EnvironmentObject var loc: Localizer
    let checks: [ImportCheck]
    let id: String
    var size: LauncherTheme.ButtonSize = .regular
    @State private var feedback: UUID?

    var body: some View {
        Button { if ImportSheet.copyErrors(checks, loc: loc) { feedback = UUID() } } label: {
            Label(feedback == nil ? loc.t("s2arm.import.copyErrors") : BackendText.launcherText("welcome.sheet.result.copied", language: loc.lang.sharedCode),
                  systemImage: feedback == nil ? "doc.on.doc" : "checkmark")
        }
        .controllerButtonStyle(LauncherSecondaryButtonStyle(size: size)).controllerID(id)
        .task(id: feedback) {
            guard feedback != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            feedback = nil
        }
    }
}

/// 「上传给开发者」（11-13 诊断一键上传，取代原来的「复制错误摘要 / 导出诊断包」两个入口）：点了先说清传什么、不传什么，玩家确认才传。
///   作业层打一份和「导出诊断包」相同的脱敏包，带上这次失败的错误摘要（operations 为 nil = 没有作业记录的失败，如环境检查，带 fallback 正文），
///   传完只给一个短码、只复制码。上传没成（服务没开通 / 没网 / 被拒收）就说明原因、退回「导出诊断包」，玩家照旧手动发
/// 报错页统一的一句指引（11-13 全局「故障报修」）：凡有「上传给开发者」/ 失败下一步的地方都挂它（tests/report_hint_test.py 核）
struct ReportHint: View {
    @EnvironmentObject var loc: Localizer
    var body: some View {
        Text(loc.reportHint).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
            .accessibilityIdentifier("report.hint")
    }
}

struct CopyReportButton: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let gameID: String?
    let operations: [String]?
    let fallback: String
    var size: LauncherTheme.ButtonSize = .regular
    var capsule = false
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: { Label(loc.t("s2arm.diagUpload.button"), systemImage: "exclamationmark.bubble") }
            .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: capsule, size: size)).accessibilityIdentifier("diag.upload")
            .sheet(isPresented: $showing) {
                UploadDiagnosticsSheet(model: model, gameID: gameID, operations: operations, fallback: fallback) { showing = false }
                    .environmentObject(loc)
            }
    }
}

struct UploadDiagnosticsSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let gameID: String?
    let operations: [String]?
    let fallback: String
    let close: () -> Void
    enum Phase: Equatable { case confirm, uploading, done(S2ArmLauncherModel.DiagUploadReceipt), failed(String) }
    @State private var phase: Phase
    @State private var copied = false
    @State private var formHeight: CGFloat = 0
    /// 玩家写的一句「发生了什么」（选填，11-13 维护者）：随包进 manifest.json 的 note，取件放在定位卡最上面；不填照样能传
    @State private var note = ""
    /// 正在打包 / 上传的那一次：「取消」把它停掉（外层 Task 取消 = 请作业停，JobClient.perform），退回导出
    @State private var work: Task<Void, Never>?

    init(model: S2ArmLauncherModel, gameID: String?, operations: [String]?, fallback: String, close: @escaping () -> Void, phase: Phase = .confirm) {
        self.model = model; self.gameID = gameID; self.operations = operations; self.fallback = fallback; self.close = close; _phase = State(initialValue: phase)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(loc.t("s2arm.diagUpload.title")).launcherSheetHeader()
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xLarge) {
            switch phase {
            case .confirm:
                VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(loc.t("s2arm.diagUpload.note.title")).font(LauncherTheme.TypeStyle.section)
                        Spacer(minLength: LauncherTheme.Space.medium)
                        Text(loc.t("s2arm.diagUpload.note.required")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                    }
                    TextField("", text: $note, axis: .vertical)
                        .lineLimit(3, reservesSpace: true).textFieldStyle(LauncherTextFieldStyle(verticalInset: LauncherTheme.Space.medium)).font(LauncherTheme.TypeStyle.detail)
                        .accessibilityLabel(loc.t("s2arm.diagUpload.note.title"))
                        .controllerID("diag.upload.note")
                        .overlay(alignment: .topLeading) {   // 自己画提示字：多行输入框的 prompt 会被外层的文字颜色盖成和正文一样亮
                            if note.isEmpty { Text(loc.t("s2arm.diagUpload.note.example")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.placeholder).padding(LauncherTheme.Space.medium).allowsHitTesting(false).accessibilityHidden(true) }
                        }
                }
                Grid(alignment: .topLeading, horizontalSpacing: LauncherTheme.Space.large, verticalSpacing: LauncherTheme.Space.small) {
                    ForEach(["sent", "kept", "days"], id: \.self) { row in
                        GridRow {
                            Text(loc.t("s2arm.diagUpload.\(row).label")).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                            Text(loc.t("s2arm.diagUpload.\(row)")).foregroundStyle(LauncherTheme.Colors.text).launcherWrap().frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .font(LauncherTheme.TypeStyle.caption)
            case .uploading:
                HStack(spacing: 8) { LauncherSpinner(); Text(loc.t("s2arm.diagUpload.sending")).font(LauncherTheme.TypeStyle.detail).launcherProcessing() }
                // 11-13：卡在这一步（网慢 / 代理半通）原先没有任何出口；作业层另有 90 秒总时限兜底
            case .done(let receipt):
                Text(loc.t("s2arm.diagUpload.done")).font(LauncherTheme.TypeStyle.detail).launcherWrap()
                HStack(spacing: LauncherTheme.Space.medium) {
                    Text(receipt.code).font(LauncherTheme.TypeStyle.code).textSelection(.enabled).accessibilityIdentifier("diag.upload.code")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(copied ? loc.t("diag.copied") : loc.t("s2arm.diagUpload.copy"), icon: "doc.on.doc") { copy(receipt.code) }.controllerButtonStyle(LauncherSecondaryButtonStyle()).accessibilityIdentifier("diag.upload.copy").controllerShortcut(.secondary)
                }
                .padding(.horizontal, LauncherTheme.Space.xLarge).padding(.vertical, LauncherTheme.Space.large).launcherTile()
                if receipt.issueURL == nil { Text(loc.t("s2arm.diagUpload.repo").replacingOccurrences(of: "{0}", with: receipt.repo)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).textSelection(.enabled) }
            case .failed(let why):
                Label(why, systemImage: "exclamationmark.triangle").font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).launcherWrap()
                    .accessibilityIdentifier("diag.upload.failed")
            }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if phase == .confirm { formHeight = $0 } }
            .frame(minHeight: phase == .confirm ? 0 : formHeight, alignment: .top)   // 传的时候、传完都和填写时一样高
            .launcherSheetBody()
            LauncherSheetFooter {
                Spacer()
                switch phase {
                case .confirm:
                    Button(loc.t("s2arm.diagUpload.cancel"), icon: "xmark") { close() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.back)
                    Button(loc.t("s2arm.diagUpload.send"), icon: "paperplane") { send() }.controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                        .disabled(!noteWritten)   // 故障描述必填（11-19 维护者定：写清哪款游戏、做了什么、看到了什么，才能快速定位）
                        .accessibilityIdentifier("diag.upload.send")
                case .uploading:
                    Button(loc.t("s2arm.diagUpload.cancel"), icon: "xmark") { cancelUpload() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.back)
                        .accessibilityIdentifier("diag.upload.cancelSending")
                case .done(let receipt):
                    Button(loc.t("action.close"), icon: "xmark") { close() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.back)
                    if let url = receipt.issueURL {   // 主按钮：系统浏览器打开预填好诊断码 / 版本 / 平台的新帖页
                        Button(loc.t("s2arm.diagUpload.github"), icon: "arrow.up.right.square") { NSWorkspace.shared.open(url) }.controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                            .accessibilityIdentifier("diag.upload.github")
                    }
                case .failed:
                    Button(loc.t("action.close"), icon: "xmark") { close() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.back)
                    Button(loc.t("s2arm.play.diagnostics"), icon: "square.and.arrow.up") { exportInstead() }.controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                        .accessibilityIdentifier("diag.upload.export")
                }
            }
        }
        .launcherSheet(.compact, height: nil)
        .onReceive(model.$diagUploadCommand) { command in   // 控制口替玩家点（只认当前这一步有的按钮）
            guard let command else { return }
            model.diagUploadCommand = nil
            switch (command.action, phase) {
            case ("send", .confirm): if noteWritten { send() }
            case ("copy", .done(let receipt)): copy(receipt.code)
            case ("cancel", .uploading): cancelUpload()
            case ("close", _): close()
            default: break
            }
        }
    }

    private var noteWritten: Bool { !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func copy(_ code: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code, forType: .string); copied = true }

    private func send() {
        phase = .uploading
        work = Task {
            do {
                let receipt = try await model.uploadDiagnostics(gameID: gameID, operations: operations, fallback: fallback, note: note)
                if !Task.isCancelled { phase = .done(receipt) }
            } catch {
                if !Task.isCancelled { phase = .failed(error.localizedDescription) }
            }
        }
    }

    /// 停掉正在进行的打包 / 上传（作业收到停止请求就收尾，临时包随之删掉），给玩家导出这条路
    private func cancelUpload() {
        work?.cancel(); work = nil
        phase = .failed(loc.t("s2arm.diagUpload.cancelled"))
    }

    /// 退回导出：同游戏库「更多」里的导出（文件名、脱敏规则一样）
    private func exportInstead() {
        let panel = NSSavePanel()
        let stamp = DateFormatter(); stamp.locale = Locale(identifier: "en_US_POSIX"); stamp.dateFormat = "MMdd-HHmm"
        panel.nameFieldStringValue = "S2Arm-\(BackendText.launcherText("diag.fileWord", language: loc.lang.sharedCode))-\(stamp.string(from: Date())).zip"
        if LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url { close(); model.diagnostics(exportTo: url) }
    }
}

/// 剪贴板写入口（12-11）：界面用系统剪贴板；单测注入内存实现——门禁机经 ssh 跑、没有图形会话时连 NSPasteboard.withUniqueName() 都拿不到剪贴板服务，
///   有图形会话的机器上写系统剪贴板又会盖掉使用者自己的剪贴板。被测的「复制的内容完整」只看写进去的文字，不需要真剪贴板
protocol ClipboardWriting {
    @discardableResult func write(_ text: String) -> Bool
}

struct SystemClipboard: ClipboardWriting {
    @discardableResult func write(_ text: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }
}
