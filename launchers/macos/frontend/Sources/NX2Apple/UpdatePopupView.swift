// S2Arm（不是上游文件）：更新流程（11-13 维护者定稿草图）。打开时最多一个弹窗，只给最新一期：
//   ① 有新版：版本 + 这版的更新说明（签名清单 notes 的 sections），在同一张弹窗查看更新状态与操作；
//   ② 更新后第一次打开：「已更新到 vX」+ 这版的亮点（notes.highlights），「知道了」。
// 「消息」面板：公告（最新在前）和更新说明都在这里，旧的只在这里看、不弹不算未读。判定全在 pack/jobs/updater.py inbox，这里只显示。
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

enum UpdateNoteCopy {
    private static let englishHeadings = [
        "这一版的重点": "Highlights",
        "新功能": "New Features",
        "改进": "Improvements",
        "修复": "Fixes",
        "从 0.5 升级": "Upgrading from 0.5",
        "系统要求": "System Requirements",
        "已知问题": "Known Issues",
        "数字": "By the Numbers",
        "升级须知": "Before You Upgrade",
        "新增": "New Features",
        "已知事项": "Known Issues",
        "已知变化": "Known Changes",
        "注意": "Please Note",
        "更正": "Corrections",
        "性能与能耗": "Performance and Energy Use",
        "启动器": "Launcher",
        "安卓": "Android",
        "入口在哪": "Where to Find It",
        "怎么验证的": "How It Was Tested",
        "各安装包取自哪个提交": "Source Commits for Each Package",
        "致谢": "Acknowledgements",
        "其他": "Other Changes",
    ]

    static func text(_ item: [String: Any], language: String) -> String {
        LauncherCopy.note(LauncherCopy.released(item, language: language))
    }

    static func heading(_ title: String, language: String) -> String {
        LauncherCopy.released(["zh-Hans": title, "en": englishHeadings[title] ?? title], language: language)
    }
}

private func releasePage(_ version: String) -> URL? { URL(string: "https://github.com/jhaizhou-ops/S2Arm/releases/tag/v" + version) }

struct UpdatePopupView: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject private var loc: Localizer
    let language: String

    /// 关窗时 model.updatePopup 先清空、弹窗还在淡出：留住最后一份内容，免得淡出那一下闪成「有新版」的版面
    @State private var shown: [String: Any] = [:]

    private func t(_ id: String) -> String { BackendText.launcherText(id, language: language) }
    private var popup: [String: Any] { model.updatePopup ?? shown }
    private var version: String { popup["version"] as? String ?? "" }
    private var notes: [String: Any] { popup["notes"] as? [String: Any] ?? [:] }
    private var highlights: [[String: Any]] { notes["highlights"] as? [[String: Any]] ?? [] }
    private var sections: [[String: Any]] { notes["sections"] as? [[String: Any]] ?? [] }
    private var hasNotes: Bool { !sections.isEmpty || !highlights.isEmpty }
    private var kind: String? { popup["kind"] as? String }

    var body: some View {
        Group {
            switch kind {
            case "afterUpdate":
                confirmationBody(title: t("update.after.title").replacingOccurrences(of: "{0}", with: version), subtitle: t("update.popup.meta"), showsNotes: hasNotes)
                    .accessibilityIdentifier("update.after")
            case "upToDate":
                confirmationBody(title: t("update.upToDate.title"), subtitle: version.isEmpty ? "" : "v" + version)
                    .accessibilityIdentifier("update.upToDate")
            default:
                updateBody.accessibilityIdentifier("update.popup")
            }
        }
        .launcherSheet(.form, height: nil)
        .onReceive(model.$updatePopup) { if let next = $0 { shown = next } }
    }

    @State private var notesHeight: CGFloat = 0
    private var updateBody: some View {
        VStack(spacing: 0) {
            header("S2Arm v" + version, subtitle: t("update.popup.meta"), link: !failed) { LauncherBadge(t("update.popup.kicker")) }
            Group {
                if case .failed(let code) = model.updateState { downloadError(code) }   // 没下成时只说哪里不对，说明等重试再看
                else {
                    VStack(alignment: .leading, spacing: LauncherTheme.Space.xLarge) {
                        releaseNotes
                        if model.updateGate != nil { restartNotice }
                    }
                    .padding(.leading, Self.indent)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !failed { notesHeight = $0 } }
            .frame(minHeight: failed ? notesHeight : 0, alignment: .top)   // 没下成时弹窗不缩，底栏不跳
            .launcherSheetBody()
            updateStatus
            if model.updateGate != nil { gateFooter } else { updateFooter }
        }
    }

    private static let iconSide: CGFloat = 40
    /// 标题、说明、提醒和报错共用的左缘：图标右边
    private static let indent = iconSide + LauncherTheme.Space.large

    /// 每种状态同一个页头：应用图标、标题（右边跟状态）、一句说明，完整日志在右上
    private func header(_ title: String, subtitle: String, link: Bool = true, rule: Bool = true, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: LauncherTheme.Space.large) {
            Image(nsImage: BrandArt.mark).resizable().interpolation(.high).scaledToFit().frame(width: Self.iconSide, height: Self.iconSide).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: LauncherTheme.Space.medium) {
                    Text(title).font(LauncherTheme.TypeStyle.panelTitle).launcherWrap().accessibilityAddTraits(.isHeader)
                    mark()
                    Spacer(minLength: 0)
                    if link { fullLogLink.fixedSize() }
                }
                if !subtitle.isEmpty { Text(subtitle).font(LauncherTheme.TypeStyle.sheetNote).foregroundStyle(.secondary).launcherWrap() }
            }
        }
        .launcherSheetHeader(.note, rule: rule)
    }

    private var restartNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("update.gate.confirm.title")).font(LauncherTheme.TypeStyle.section)
            let impact = LauncherCopy.note(model.updateRestartImpactText(t))
            if !impact.isEmpty { Text(impact).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap() }
        }
        .launcherNotice()
        .accessibilityIdentifier("update.gate")
    }

    private var failed: Bool { if case .failed = model.updateState { return true }; return false }

    @ViewBuilder private var releaseNotes: some View {
        if sections.isEmpty, highlights.isEmpty {   // 只有一句话，不套框
            Text(t("update.popup.noNotes")).font(LauncherTheme.TypeStyle.body).foregroundStyle(.secondary).launcherWrap()
        } else {
            LauncherReadingPane(roomy: LauncherTheme.Metrics.updateNotesHeight) {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
                    if sections.isEmpty { bullets(highlights) }   // 没有分类说明才写摘要
                    ForEach(Array(sections.enumerated()), id: \.offset) { k, section in
                        if k > 0 { rule }
                        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                            Text(UpdateNoteCopy.heading(section["title"] as? String ?? "", language: language))
                                .font(LauncherTheme.TypeStyle.section)
                            bullets(section["items"] as? [[String: Any]] ?? [])
                        }
                    }
                }
            }
        }
    }

    private var rule: some View { Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1).accessibilityHidden(true) }

    @ViewBuilder private var updateStatus: some View {
        switch model.updateState {
        case .idle, .failed:
            EmptyView()
        case .working(let id, let percent):
            let downloading = id == "update.downloading"
            let title = t(downloading ? "update.menu.downloadingPlain" : id)
            updateProgress(title, detail: progressDetail(downloading: downloading, percent: percent), percent: percent, tint: LauncherTheme.Colors.progress)
        case .ready:
            let title = t("update.settings.ready").replacingOccurrences(of: "{0}", with: version)
            updateProgress(title, detail: "100%", percent: 100, tint: LauncherPalette.ready)
        }
    }

    private func progressDetail(downloading: Bool, percent: Int?) -> String {
        var parts: [String] = []
        if downloading {
            let (received, expected) = model.updateDownloadBytes
            if received > 0 || expected > 0 {
                let formatter = ByteCountFormatter()
                formatter.countStyle = .file
                let receivedText = formatter.string(fromByteCount: Int64(clamping: received))
                if expected > 0 {
                    parts.append(receivedText + " / " + formatter.string(fromByteCount: Int64(clamping: expected)))
                } else {
                    parts.append(receivedText)
                }
            }
        }
        if let percent { parts.append("\(percent)%") }
        return parts.joined(separator: " · ")
    }

    private func updateProgress(_ title: String, detail: String, percent: Int?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(LauncherTheme.TypeStyle.detailStrong).launcherWrap().launcherProcessing(model.updateState != .ready)
                Spacer(minLength: LauncherTheme.Space.small)
                if !detail.isEmpty {
                    Text(detail).font(LauncherTheme.TypeStyle.detail).monospacedDigit().launcherProcessing(model.updateState != .ready, idle: LauncherTheme.Colors.secondary)
                }
            }
            LauncherProgressBar(value: percent.map { Double($0) / 100 }, tint: tint, moving: model.updateState != .ready)
                .accessibilityLabel(title)
        }
        .padding(.horizontal, LauncherTheme.Space.page).padding(.top, LauncherTheme.Space.large).padding(.bottom, LauncherTheme.Space.xLarge)
        .overlay(alignment: .top) { rule }   // 独立一区，在底栏上面
    }

    private func downloadError(_ code: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.large) {   // 图标在应用图标正下方，文字和标题同一条左缘
            Image(systemName: "exclamationmark.triangle").font(.system(size: LauncherTheme.IconSize.button)).frame(width: Self.iconSide).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(LauncherCopy.note(t("update.error." + code))).font(LauncherTheme.TypeStyle.detail).launcherWrap()
                Text(t("update.code").replacingOccurrences(of: "{0}", with: code)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary)
            }
        }
        .foregroundStyle(LauncherPalette.danger)
        .textSelection(.enabled)
        .accessibilityElement(children: .combine)
    }

    /// 重启确认时底栏换成这两颗，不和「稍后 / 立即更新」叠成两排
    private var gateFooter: some View {
        LauncherSheetFooter {
            Spacer()
            Button(t("update.gate.confirm.restart"), icon: "arrow.clockwise") { model.restartToUpdate(confirmed: true) }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger))   // 会退出正在玩的游戏：和「先不重启」分得开
                .accessibilityIdentifier("update.gate.restart").controllerID("update.gate.restart")
            Button(loc.t("update.gate.notNow"), icon: "clock") { model.updateGate = nil }
                .controllerButtonStyle(LauncherPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("update.gate.cancel").controllerID("update.gate.cancel").controllerShortcut(.back).controllerPreferredFocus(true)
        }
    }

    private var updateFooter: some View {
        let actions = model.updateState.popupActions
        return LauncherSheetFooter {   // 选项在左、动作在右，同一行
            if actions.showsAutoRestart, !failed {
                HStack(spacing: LauncherTheme.Space.xSmall) {
                    Toggle(t("update.popup.autoRestart"), isOn: $model.autoRestartWhenReady)
                        .toggleStyle(PadToggleStyle(.checkbox)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary)
                        .controllerID("update.popup.autoRestart")
                    LauncherInfoTip(text: t("update.popup.autoRestart.tip"), id: "update.popup.autoRestart.info")
                }
            }
            if failed {   // 自动下不下来时的另一条路
                Button(t("update.download_page"), icon: "arrow.up.right.square") { NSWorkspace.shared.open(S2ArmLauncherModel.downloadPage) }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("update.popup.page").controllerShortcut(.secondary)
            }
            Spacer(minLength: LauncherTheme.Space.medium)
            Button(t(actions.secondary), icon: "clock") { model.closeUpdatePopup() }
                .controllerButtonStyle(LauncherSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction).controllerID("update.popup.later").controllerShortcut(.back)
            Button {
                if model.updateState == .ready { model.restartToUpdate() }
                else { model.downloadUpdate() }
            } label: {
                HStack(spacing: LauncherTheme.Space.small) {
                    if !actions.primaryEnabled {
                        LauncherSpinner().accessibilityHidden(true)
                    } else {
                        Image(systemName: model.updateState == .ready ? "arrow.clockwise" : "arrow.down").accessibilityHidden(true)
                    }
                    Text(t(actions.primary))
                }
            }
            .controllerButtonStyle(LauncherPrimaryButtonStyle()).disabled(!actions.primaryEnabled)
            .controllerID("update.popup.now").controllerPreferredFocus(true).controllerShortcut(.rightTrigger)
        }
    }

    @ViewBuilder private var fullLogLink: some View {
        if !version.isEmpty, let link = releasePage(version) {
            LauncherWebLink(t("update.popup.fullLog"), url: link).controllerShortcut(.secondary)
        }
    }

    private func confirmationBody(title: String, subtitle: String, showsNotes: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(title, subtitle: subtitle, rule: showsNotes) {
                Image(systemName: "checkmark").font(.system(size: LauncherTheme.IconSize.row, weight: .semibold)).foregroundStyle(LauncherPalette.ready).accessibilityHidden(true)
            }
            if showsNotes { releaseNotes.padding(.leading, Self.indent).launcherSheetBody() }
            LauncherSheetFooter {
                Spacer()
                Button(t("update.after.ok"), icon: "checkmark") { model.closeUpdatePopup() }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .controllerID("update.after.ok").controllerPreferredFocus(true).controllerShortcut(.rightTrigger, .back)
            }
        }
    }

    private func bullets(_ items: [[String: Any]]) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").foregroundStyle(.secondary)
                    Text(UpdateNoteCopy.text(item, language: language)).font(LauncherTheme.TypeStyle.body).launcherWrap().textSelection(.enabled)
                }
            }
        }
    }
}

/// 「消息」面板：公告（最新在前）+ 更新说明。打开即看过最新那条公告（model.openMessages）
struct MessagesPanel: View {
    @ObservedObject var model: S2ArmLauncherModel
    let language: String
    var close: () -> Void = {}

    private func t(_ id: String) -> String { BackendText.launcherText(id, language: language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("messages.title")).font(LauncherTheme.TypeStyle.panelTitle).padding(.horizontal, LauncherTheme.Metrics.rowInset)   // 和下面每条消息的文字同一条左缘
            Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1).padding(.horizontal, -LauncherTheme.Space.small).padding(.top, LauncherTheme.Space.xSmall)
            if model.messages.isEmpty {
                Text(t("messages.empty")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, LauncherTheme.Space.xLarge)
            }
            LauncherScroll {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(model.messages.enumerated()), id: \.offset) { i, message in
                        if i > 0 { CardDivider(always: true) }
                        row(message)
                    }
                }
            }
            .frame(maxHeight: 420)
        }
        .padding(.horizontal, LauncherTheme.Space.small).padding(.top, LauncherTheme.Space.xLarge).padding(.bottom, LauncherTheme.Space.small).frame(width: 440)
        .launcherText().background(LauncherSheetGlass())
        .environment(\.colorScheme, .dark)
        .controllerBackAction("messages.close") { close() }
        .accessibilityIdentifier("messages.panel")
    }

    /// 每条三层：哪一类、一句标题、说明；能点开的放右边
    private func row(_ m: [String: Any]) -> some View {
        let unread = m["unread"] as? Bool == true
        let kind: String, title: String, detail: String
        switch m["kind"] as? String {
        case "feature":   // 新功能大窗看过后留在这里：点了再看一遍（11-19 维护者定）
            kind = t("messages.kind.feature")
            let pages = (m["pages"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? [String: Any] }.map { LauncherCopy.released($0, language: language) }
            title = LauncherCopy.released(m["badge"] as? [String: Any] ?? [:], language: language)
            detail = pages.filter { $0 != title }.prefix(3).joined(separator: " · ")
        case "update":
            let version = m["version"] as? String ?? "", notes = m["notes"] as? [String: Any] ?? [:]
            kind = t("messages.kind.update").replacingOccurrences(of: "{0}", with: version)
            let items = ((notes["highlights"] as? [[String: Any]]).flatMap { $0.isEmpty ? nil : $0 }
                ?? (notes["sections"] as? [[String: Any]] ?? []).flatMap { $0["items"] as? [[String: Any]] ?? [] }).prefix(3).map { UpdateNoteCopy.text($0, language: language) }
            let state = t(m["installed"] as? Bool == true ? "messages.installed" : "messages.available")
            title = items.first ?? state
            detail = (items.dropFirst() + (items.isEmpty ? [] : [state])).joined(separator: "\n")
        default:
            kind = t(m["level"] as? String == "important" ? "messages.kind.important" : "messages.kind.notice")
            let lines = LauncherCopy.note((m["text"] as? [String: String])?[language] ?? "").split(separator: "\n", maxSplits: 1).map(String.init)
            title = lines.first ?? ""; detail = lines.count > 1 ? lines[1] : ""
        }
        return VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
            HStack(spacing: LauncherTheme.Space.small) {
                if unread { Circle().fill(LauncherPalette.danger).frame(width: 7, height: 7) }
                Text(kind).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                Spacer(minLength: LauncherTheme.Space.small)
                if m["kind"] as? String == "feature" {
                    Button { close(); model.reopenFeature(m) } label: { Text(t("feature.reopen")).font(LauncherTheme.TypeStyle.captionStrong).underline() }
                        .controllerButtonStyle(.plain).controllerRingRadius(LauncherTheme.Radius.small, outset: LauncherTheme.Space.xSmall).foregroundStyle(LauncherTheme.Colors.text).accessibilityIdentifier("messages.feature.reopen")
                }
            }
            Text(title).font(LauncherTheme.TypeStyle.section).launcherWrap().textSelection(.enabled)
            if !detail.isEmpty { Text(detail).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap().textSelection(.enabled) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .launcherRow()
    }
}
