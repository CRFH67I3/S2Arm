// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 恢复存档：每一步同一个大小的窗口。写进去以后不能停、不能关；还在读设备时可以停。
import SwiftUI
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct SaveRestoreSheet: View {
    @ObservedObject var desk: SaveDesk
    let game: String
    /// 在等库锁时作业层的原句（51709c6d6d）：替掉「还没动」那句；拿到锁 nil
    var lockWait: String? = nil
    @EnvironmentObject var loc: Localizer
    /// 关窗淡出时 desk.restore 已经清空：沿用最后一次的内容
    @State private var last: SaveDesk.Restore?
    private func fill(_ key: String, _ word: String) -> String { loc.t(key).replacingOccurrences(of: "{0}", with: word) }

    var body: some View {
        let r = desk.restore ?? last
        VStack(alignment: .leading, spacing: 0) {
            if let r {
                LauncherSheetHeading(fill("save.restore.to.name", r.to), game: game, titleMax: 300).launcherSheetHeader()
                TimelineView(.periodic(from: .now, by: r.wait == nil ? 3600 : 1)) { now in content(r, now.date) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, LauncherTheme.Space.page).padding(.vertical, LauncherTheme.Space.medium)
                LauncherSheetFooter { footer(r) }
            }
        }
        .launcherSheet(.small, height: 252)
        .interactiveDismissDisabled(r?.live == true)
        .onAppear { last = desk.restore }.onChange(of: desk.restore) { if let now = $0 { last = now } }
        .accessibilityElement(children: .contain).accessibilityIdentifier("saves.restore.sheet")
    }

    @ViewBuilder private func content(_ r: SaveDesk.Restore, _ now: Date) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            switch r.step {
            case .reading, .working:
                if let wait = r.wait {
                    headline(wait.reason == .unlock ? "lock" : "cable.connector", LauncherPalette.warning, loc.t("task.wait." + wait.reason.rawValue))
                    note(wait.reason == .unlock ? fill("task.wait.unlock.next", device(r)) : loc.t("task.wait.reconnect.next"))
                    pair(loc.t("task.wait.left"), TaskFigure.exact(max(0, wait.until.timeIntervalSince(now)), loc))
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(loc.t("save.run.restore")).font(LauncherTheme.TypeStyle.detail).launcherProcessing()
                        Spacer(minLength: LauncherTheme.Space.small)
                        Text("\(Int(r.fraction * 100))%").font(LauncherTheme.TypeStyle.card).monospacedDigit().launcherProcessing()
                    }
                    LauncherProgressBar(value: r.fraction)
                    if r.touchesDevice { KeepUnlocked(text: r.step == .reading ? "save.run.readUnlocked" : "task.unlocked") }
                    pair(loc.t("save.from"), r.from)
                }
            case .done(let more):
                headline("checkmark.circle", LauncherPalette.ready, loc.t("save.end.restore"))
                if !more.isEmpty { note(more, LauncherPalette.warning) }
                pair(loc.t("save.from"), r.from)
                if more.isEmpty { original(r) }
            case .failed(let why):
                headline("xmark.circle", LauncherPalette.danger, loc.t("save.end.restoreFailed"))
                note(why.reason, LauncherPalette.danger)
                if !why.next.isEmpty { note(why.next) }
            case .lost(let partial):
                headline("exclamationmark.triangle", LauncherPalette.warning, loc.t("task.wait.lost"))
                note((partial ? loc.t("save.lost.partial") + "\n" : "") + loc.t("save.lost.next"))
                if r.safetyAt != nil { original(r) }
            }
        }
    }

    /// 等的是哪一台：读的那台，或要写的那台
    private func device(_ r: SaveDesk.Restore) -> String {
        if r.step == .reading, case .deviceNow(let id) = r.source { return desk.device(id)?.name ?? "iPhone" }
        return r.to
    }

    private func original(_ r: SaveDesk.Restore) -> some View {
        pair(loc.t("save.original"), r.safetyAt.map { fill("save.original.at", loc.moment($0, inline: true)) } ?? loc.t("save.original.none"))
    }
    private func headline(_ symbol: String, _ color: Color, _ title: String) -> some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.status, weight: .medium)).foregroundStyle(color).frame(width: 26, height: 28).accessibilityHidden(true)
            Text(title).font(LauncherTheme.TypeStyle.title).foregroundStyle(color == LauncherPalette.warning ? color : LauncherTheme.Colors.text).lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }
    private func note(_ text: String, _ color: Color = LauncherTheme.Colors.secondary) -> some View {
        Text(text).font(LauncherTheme.TypeStyle.caption).foregroundStyle(color).lineLimit(3).minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
    }
    private func pair(_ label: String, _ value: String) -> some View {
        HStack(spacing: LauncherTheme.Space.large) {
            Text(label).font(LauncherTheme.TypeStyle.captionStrong).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            Text(value).font(LauncherTheme.TypeStyle.caption).monospacedDigit().lineLimit(1).truncationMode(.middle)
        }
        .padding(.vertical, LauncherTheme.Space.xSmall).accessibilityElement(children: .combine)
    }

    @ViewBuilder private func footer(_ r: SaveDesk.Restore) -> some View {
        switch r.step {
        case .reading, .working:
            if r.writing && r.wait == nil {
                LauncherSheetNote(loc.t("save.run.noStop")).frame(height: LauncherTheme.Metrics.controlHeight)
            } else if r.wait != nil {
                Spacer()
                Button(BackendText.launcherText("save.cancel", language: loc.lang.sharedCode), icon: "xmark") { desk.stop() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).disabled(r.stopping || r.writing).controllerID("saves.restore.stop").controllerShortcut(.secondary)   // 93c0bef45c：停止 = 手柄副键（主键 / 返回留给完成、关掉）
            } else {
                LauncherSheetNote(lockWait.map { loc.backend($0) } ?? fill("save.run.untouched", r.to)).accessibilityIdentifier(lockWait == nil ? "saves.restore.untouched" : "saves.lockWait")
                Button(loc.t("task.stop"), icon: "stop.fill") { desk.stop() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger)).disabled(r.stopping).controllerID("saves.restore.stop").controllerShortcut(.secondary)
            }
        case .done:
            Spacer()
            Button(BackendText.launcherText("save.done", language: loc.lang.sharedCode), icon: "checkmark.circle") { desk.finish() }
                .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerID("saves.restore.done").controllerShortcut(.rightTrigger, .back)
        case .failed, .lost:
            Spacer()
            Button(loc.t("action.close"), icon: "xmark") { desk.finish() }
                .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerID("saves.restore.close").controllerShortcut(.back)
            Button(loc.t("fail.retry"), icon: "arrow.clockwise") { desk.retry() }
                .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerID("saves.restore.retry").controllerShortcut(.rightTrigger)
        }
    }
}
