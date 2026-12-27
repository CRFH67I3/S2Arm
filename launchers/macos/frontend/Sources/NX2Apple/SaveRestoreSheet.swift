// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter
import SaveSync

/// 「选择备份…」选好文件后弹出来：先检查这一份，写清它是什么时候的、会换掉谁的，点「覆盖并恢复」就恢复。
/// 这个弹窗自己就是确认，不再另外弹框；恢复成了自己关掉，结果写在存档弹窗的标题栏。检查中、可以恢复、用不了都一样高
struct SaveRestoreSheet: View {
    struct Source: Identifiable { let url: URL; var id: String { url.path } }

    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    let gameID: String
    let gameName: String
    /// 恢复成了；带一句要补充的话（没有为空）
    let done: (String) -> Void
    @State private var url: URL
    @State private var preview: SavePreviewInfo?
    /// 这份属于另一款游戏（作业层的错误码）
    @State private var wrongGame = false
    @StateObject private var state = SaveSheetState()

    init(model: S2ArmLauncherModel, gameID: String, gameName: String, source: Source, done: @escaping (String) -> Void) {
        self.model = model; self.gameID = gameID; self.gameName = gameName; self.done = done
        _url = State(initialValue: source.url)
    }

    private func t(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }

    /// 选一份备份；取消 → nil
    static func choose(_ loc: Localizer) -> URL? {
        let panel = NSOpenPanel()
        panel.title = BackendText.launcherText("save.choosePanel", language: loc.lang.sharedCode)
        panel.message = loc.t("save.restore.accepts").replacingOccurrences(of: "{0}", with: "S2Arm、JKSV、Checkpoint、yuzu、Ryujinx".replacingOccurrences(of: "、", with: loc.t("s2arm.punct.list")))
        panel.allowedContentTypes = [SaveManageSheet.backupType, .zip, .folder]
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        return LauncherWindowPresenter.current.runPanel(panel) == .OK ? panel.url : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                LauncherSheetHeading(loc.t("save.restore.title"), game: gameName)
                status
            }
            .launcherSheetHeader()
            LauncherSheetScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                    VStack(spacing: 0) {
                        row(loc.t("save.file")) {
                            HStack(spacing: LauncherTheme.Space.medium) {
                                value(fileName).truncationMode(.middle).help(url.lastPathComponent)
                                if !state.busy, state.failure == nil {
                                    Button(loc.t("save.file.again")) { again() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).fixedSize().controllerID("save.file.again")
                                }
                            }
                            .frame(minHeight: LauncherTheme.Metrics.controlHeight)   // 「重选…」出来前后一样高，下面不跳
                        }
                        if state.failure == nil {
                            row(loc.t("save.time")) { value(preview.map { $0.createdAt.map { loc.moment($0) } ?? loc.t("save.time.unknown") } ?? "—") }
                            row(loc.t("save.bytes")) { value(preview.map { FreeSpaceView.size($0.totalBytes) } ?? "—") }
                            row(loc.t("save.scope")) { value(preview.map(scope) ?? "—") }
                        }
                    }
                    .launcherList()
                    if let why = state.failure {
                        if wrongGame { LauncherWarning(loc.t("save.bad.game"), loc.t("save.bad.note")) }
                        else { LauncherWarning(why, loc.t("save.bad.note")) }
                    } else if let notice = preview?.notice, !notice.isEmpty {   // 版本对不上、目录结构存疑：讲清楚，照样能恢复
                        LauncherWarning(loc.backend(notice), loc.t("save.keep.both"))
                    } else {
                        LauncherNote(loc.t("save.keep.title"), loc.t("save.keep.note"))
                    }
                }
            }
            LauncherSheetFooter {
                Spacer(minLength: 0)
                Button(t("save.cancel")) { dismiss() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.rightTrigger, .back, focused: state.failure == nil && preview == nil)
                    .disabled(state.restoring)
                if state.failure == nil {
                    Button(t("save.confirm")) { restore() }
                        .controllerButtonStyle(LauncherPrimaryButtonStyle()).controllerShortcut(.rightTrigger, focused: true).controllerID("save.restore.confirm")
                        .disabled(preview == nil || state.busy || model.busy)
                } else {
                    Button(loc.t("save.file.again")) { again() }
                        .controllerButtonStyle(LauncherPrimaryButtonStyle()).controllerShortcut(.rightTrigger, focused: true).controllerID("save.file.again")
                }
            }
        }
        .onAppear { inspect() }
        .onDisappear { state.stop() }
        .interactiveDismissDisabled(state.restoring)
        .launcherSheet(.small, height: 426)
    }

    /// 标题下面的小字：这个弹窗窄，状态自成一行，游戏名才有地方写。每个状态都有这一行，换状态时下面不跳
    private var status: some View {
        HStack(spacing: LauncherTheme.Space.small) {
            if let op = state.running {
                Text(state.working(op, loc)).monospacedDigit().foregroundStyle(.secondary)
                LauncherProgressBar(value: state.progress.fraction).frame(width: 120)
            } else if state.failure != nil {
                Label(loc.t("save.restore.cannot"), systemImage: "exclamationmark.triangle").foregroundStyle(LauncherPalette.warning)
            } else {
                Label(loc.t("save.restore.can"), systemImage: "checkmark").foregroundStyle(LauncherPalette.ready).opacity(preview == nil ? 0 : 1)
            }
        }
        .font(LauncherTheme.TypeStyle.caption).lineLimit(1)
    }

    /// 自家备份不写扩展名（同访达），宽度留给名字和日期；完整文件名在悬停提示里
    private var fileName: String { url.pathExtension == "s2asave" ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent }

    private func row<Value: View>(_ title: String, @ViewBuilder _ value: () -> Value) -> some View {
        HStack(spacing: LauncherTheme.Space.section) {
            Text(title).font(LauncherTheme.TypeStyle.section).fixedSize()
            value().frame(maxWidth: .infinity, alignment: .trailing)
        }
        .launcherRow()
    }
    private func value(_ text: String) -> some View { Text(text).font(LauncherTheme.TypeStyle.detail).monospacedDigit().lineLimit(1) }

    private func scope(_ p: SavePreviewInfo) -> String {
        if p.allPlayers { return loc.t("save.scope.all") }
        let first = loc.t("s2arm.players.first")
        return loc.t("save.scope.one").replacingOccurrences(of: "{0}", with: S2ArmLauncherModel.playerStore(firstDefault: first).current.displayName(firstDefault: first))
    }

    private func again() {
        guard let picked = Self.choose(loc) else { return }
        url = picked; inspect()
    }

    private func reason(_ error: Error) -> String {
        wrongGame = (error as? JobFailure)?.code == "save_wrong_game"
        return SaveSheetState.reason(error, loc)
    }

    private func inspect() {
        preview = nil
        state.run(.inspect, failed: reason) { [model, gameID, url] events in
            preview = try await model.saveInspect(gameID, source: url, events: events)
        }
    }

    /// 覆盖前作业层自动留一份当前存档。事务记录没清完用作业层原话、按警告显示
    private func restore() {
        guard let preview else { return }
        let waiting = t("save.restoreDonePending")
        state.run(.restore, failed: reason) { [model, gameID, loc] events in
            let r = try await model.saveRestore(gameID, preview: preview, events: events)
            done(r.cleanupWarning.isEmpty ? (r.pending ? waiting : "") : loc.backend(r.cleanupWarning))   // #2066：只放进了待放区，那句说清什么时候生效
            dismiss()
        }
    }
}
