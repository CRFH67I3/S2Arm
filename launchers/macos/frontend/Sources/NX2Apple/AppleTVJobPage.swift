// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 装到 Apple TV / 导出 Apple TV 安装包的作业页：进行中和装到 iPhone 一样，结果和出包结果一样。
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 这一单勾了什么、装到哪台、装好后的事实；重试照原样再来一次
struct AppleTVRun: Equatable {
    let gameID: String
    let install: Bool
    let export: Bool
    let device: String?
    var deviceName: String
    let folder: String?
    var packBytes: Int64?
    var free = false
    /// 附带说明：安装包导到哪、另一样没成的原因
    var notes: [String] = []
}

struct AppleTVJobPage: View {
    @ObservedObject var model: S2ArmLauncherModel
    @ObservedObject var covers: CoverCache
    @EnvironmentObject var loc: Localizer
    let session: JobSession

    private var run: AppleTVRun? { model.appleTVRun.flatMap { $0.gameID == session.gameID ? $0 : nil } }
    private var installs: Bool { session.kind == .installTV }
    private var finished: JobOutcome.State? { if case .finished(let s) = session.phase { return s }; return nil }
    private var failed: Bool { finished == .failed || finished == .interrupted }
    private var game: GameSummary? { model.games.first { $0.id == session.gameID } }
    /// 包不是这一版出的：重试没用，要重新出包
    private var stale: Bool { session.failureCode == "container_stale" || session.failureCode == "pack_missing" }
    private var jobTitle: String { loc.t("s2arm.job.title." + session.kind.rawValue) }

    var body: some View {
        VStack(spacing: 0) {
            LauncherScroll {
                Group {
                    if finished == nil { running } else { result }
                }
                .frame(maxWidth: LauncherTheme.Metrics.pageWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.top, LauncherTheme.Space.page).padding(.bottom, LauncherTheme.Space.wide)
            }
            Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1)
            footer
        }
        .accessibilityIdentifier("tvjob.page")
    }

    private var running: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text(jobTitle).font(LauncherTheme.TypeStyle.title).accessibilityAddTraits(.isHeader)
                Text([session.name, installs ? run?.deviceName ?? "" : ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary)
            }
            JobRunningView(session: session, status: loc.t(installs ? "tvjob.install" : "tvjob.export"))
            JobDetails(session: session)
        }
    }

    private var result: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.section) {
            if finished == .completed {
                if let game { ExportGameHeader(model: model, covers: covers, game: game, editable: false).padding(.leading, -ResultLayout.indent) }
                LauncherHeadingLine { ResultTitle(text: doneTitle) { SuccessSeal() } } subtitle: {
                    if installs { Text(loc.t("tvjob.done.note")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary) }
                }
                HStack(alignment: .top, spacing: 48) {
                    if let ended = session.ended { stat(BackendText.launcherText("phone.stat.time", language: loc.lang.sharedCode), PhoneJobPanel.duration(ended.timeIntervalSince(session.started), language: loc.lang.sharedCode)) }
                    if installs, let bytes = run?.packBytes { stat(loc.t("tvjob.sent"), ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
                }
                if installs, run?.free == true { note(loc.t("tvjob.free")) }
            } else if finished == .cancelled {
                ResultTitle(text: loc.t("s2arm.job.cancelled")) { StatusSeal(symbol: "minus", color: LauncherPalette.unbuilt) }
            } else {
                ResultTitle(text: loc.t(installs ? "tvjob.failed" : "tvjob.failed.export")) { StatusSeal(symbol: "xmark", color: LauncherPalette.danger) }
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Text(loc.backend(session.message.isEmpty ? JobOutcome.interruptedMessage : session.message)).font(LauncherTheme.TypeStyle.section).launcherWrap().textSelection(.enabled)
                    if !session.suggestion.isEmpty, session.suggestion != session.message { note(loc.backend(session.suggestion)) }
                    if installs, !stale { note(loc.t("tvjob.failed.keep")) }
                }
            }
            ForEach(run?.notes ?? [], id: \.self) { note($0) }
            if failed {
                CopyErrorButton(model: model, platform: "Apple TV", gameID: session.gameID, operation: session.kind.rawValue, fallback: loc.backend(session.message))
                ContactLine()
            }
        }
        .padding(.leading, ResultLayout.indent)
        .accessibilityIdentifier("tvjob.result")
    }
    private var doneTitle: String {
        installs ? loc.t("tvjob.done").replacingOccurrences(of: "{0}", with: run?.deviceName.isEmpty == false ? run!.deviceName : "Apple TV") : loc.t("tvjob.done.export")
    }
    private func note(_ text: String) -> some View {
        Text(LauncherCopy.note(text)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
    }
    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
            Text(value).font(LauncherTheme.TypeStyle.panelTitle).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Spacer(minLength: 0)
            if finished == nil {
                Button { model.stop() } label: { Label(loc.t("s2arm.job.cancel"), systemImage: "stop.fill") }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)).disabled(session.phase == .stopping)
                    .keyboardShortcut(".", modifiers: .command).controllerID("tvjob.cancel")
            } else {
                if let reveal = session.reveal, finished == .completed {
                    Button { revealInFinder(reveal) } label: { Label(loc.t("s2arm.job.reveal"), systemImage: "folder") }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)).controllerID("tvjob.reveal")
                }
                let back = Button { model.backToLibrary() } label: { Label(loc.t("s2arm.play.back"), systemImage: "square.grid.2x2") }.controllerID("tvjob.back")
                if failed, let game {
                    back.controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)).controllerShortcut(.back)
                    Group {
                        if stale {
                            Button { model.backToLibrary(); model.exportFor = game.id } label: { Label(BackendText.launcherText("update.repackButton", language: loc.lang.sharedCode), systemImage: "shippingbox.fill") }
                        } else {
                            Button { if let run { model.runAppleTV(game, install: run.install, export: run.export, folder: run.folder, device: run.device) } } label: {
                                Label(BackendText.launcherText("phone.retry", language: loc.lang.sharedCode), systemImage: "arrow.clockwise")
                            }
                            .disabled(run == nil || model.busy)
                        }
                    }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle(prominent: true)).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger).controllerID("tvjob.retry")
                } else {
                    back.controllerButtonStyle(LauncherPrimaryButtonStyle(prominent: true)).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger, .back)
                }
            }
        }
        .launcherPageFooter().frame(maxWidth: .infinity)
    }
}
