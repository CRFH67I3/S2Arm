// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 总控台里的 Apple TV：版面同手机。电视没有「传送证书」「装回旧版」，不出那两行
extension LauncherView {
    private func offline(_ tv: [String: Any]) -> Bool { tv["online"] as? Bool == false }
    private func installed(_ tv: [String: Any]) -> Bool { tv["installed"] as? Bool == true }

    func consoleTVStatus(_ tv: [String: Any]) -> String {
        if offline(tv) { return loc.t("console.device.offline") }
        return [loc.t(installed(tv) ? "console.tv.ready" : "console.tv.none"), loc.t("console.tv.network")].joined(separator: " · ")
    }

    func consoleTVPage(_ tv: [String: Any]) -> some View {
        let device = S2ArmLauncherModel.tvDevice(tv)
        return consolePage(id: "console.tv.panel") {
            consoleHeader(symbol: "appletv", name: device.name, active: !offline(tv)) {
                if offline(tv) { Text(loc.t("console.tv.offline")).foregroundStyle(LauncherPalette.warning).launcherWrap() }
                else { Text(consoleTVStatus(tv)).foregroundStyle(installed(tv) ? LauncherTheme.Colors.secondary : LauncherPalette.warning) }
            }
            LauncherGroups(gap: LauncherTheme.Space.section) {
                tvSection(tv, device)
                tvSync(tv, device)
                consoleHelpSection
            }
        }
    }

    private func tvSection(_ tv: [String: Any], _ device: TaskDevice) -> some View {
        CardGroup(loc.t("console.tv.section")) {
            tvApp(tv, device)
            CardRow(loc.t("sign.title"), detail: [loc.t("sign.mode.xcode"), (tv["teamName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tv["team"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
                    warning: tv["pending"] as? Bool == true ? loc.t("sign.pending") : "",
                    accessory: AnyView(LauncherInfoTip(text: loc.t("sign.info"), id: "console.sign.info", content: LauncherTipContent(title: loc.t("sign.title"), lead: loc.t("sign.info"))))) {
                consoleManage(device)
            }
            if installed(tv) { tvBackup(tv, device) }
        }.accessibilityIdentifier("console.section.tv")
    }

    /// 有新版、快到期才出这一行；S2Arm 和游戏一起装，所以挑电视上已有的一款带着更新
    @ViewBuilder private func tvApp(_ tv: [String: Any], _ device: TaskDevice) -> some View {
        let until = (tv["expiresAtEstimate"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        let days = until.map { S2ArmLauncherModel.daysLeft(until: $0, now: Date()) }
        let end = until.map(consoleDaysLeft) ?? ""
        if !installed(tv) {
            CardRow(loc.t("console.tv.install"), detail: loc.t("console.tv.install.note")) { EmptyView() }
        } else {
            let old = tv["current"] as? Bool != true, game = model.tvShellGame(tv), task = game.flatMap { model.tvTask($0.id, on: device.id) }
            let versions = [S2ArmLauncherModel.versionLabel(tv["version"] as? String), LauncherView.displayVersion].filter { !$0.isEmpty }.joined(separator: " → ")
            CardRow(loc.t(old ? "console.row.update" : "console.row.renew"), detail: [old ? versions : "", end].filter { !$0.isEmpty }.joined(separator: " · "),
                    tone: S2ArmLauncherModel.signingDue(until) ? LauncherPalette.warning : .secondary, warning: game == nil ? loc.t("console.tv.update.none") : "") {
                consoleButton(primary: old || (days ?? 9) <= 2, id: "console.tv.app") { if let game { model.updateAppleTV([game.id], device: device) } } label: {
                    Label(loc.t(old ? "console.do.update" : "console.do.renew"), systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(offline(tv) || game == nil || task?.state.live == true)
            }
        }
    }

    private func tvBackup(_ tv: [String: Any], _ device: TaskDevice) -> some View {
        let running = model.tvBackingUp == device.id
        let ago = (tv["backupAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue).formatted(Date.RelativeFormatStyle(presentation: .numeric, locale: Locale(identifier: loc.lang.code))) }
        let why = model.tvBackupFailure.map { $0.hasPrefix("console.tv.") ? loc.t($0) : LauncherCopy.note(loc.backend($0)) }
        return CardRow(loc.t("console.tv.backup"), detail: why ?? ago.map { loc.t("console.tv.backup.last").replacingOccurrences(of: "{0}", with: $0) } ?? loc.t("console.tv.backup.never"),
                       tone: why == nil ? .secondary : LauncherPalette.danger,
                       accessory: AnyView(LauncherInfoTip(text: loc.t("console.tv.backup.tip"), id: "console.tv.backup.info", content: LauncherTipContent(title: loc.t("console.tv.backup"), lead: loc.t("console.tv.backup.tip"))))) {
            consoleButton(id: "console.tv.backup") { model.backupTV(device.id) } label: {
                if running { HStack(spacing: LauncherTheme.Space.small) { LauncherSpinner(); Text(loc.t("console.tv.backup.running")).launcherProcessing() } }
                else { Label(loc.t("console.tv.backup.do"), systemImage: "square.and.arrow.down") }
            }
            .disabled(offline(tv) || model.tvBackingUp != nil)
        }
    }

    private func tvSync(_ tv: [String: Any], _ device: TaskDevice) -> some View {
        let on = S2ArmLauncherModel.tvGames(tv)
        let ids = model.games.map { $0.id.uppercased() }.filter { model.consoleTVSelection.contains($0) && model.tvTask($0, on: device.id)?.state.live != true }
        return CardGroup(BackendText.launcherText("console.section.sync", language: loc.lang.sharedCode)) {
            consoleSyncHead(ids.isEmpty ? loc.t("console.sync.hint") : consolePicked(ids.count),
                consoleButton(id: "console.tv.push") { model.updateAppleTV(ids, device: device) } label: {
                    Label(consoleCounted("console.do.updateSelected", ids.count), systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(ids.isEmpty || offline(tv)))
            if let why = model.consoleTVError {
                Text(LauncherCopy.note(loc.backend(why))).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.danger).launcherWrap().launcherRow(interactive: false)
            }
            ForEach(model.games) { game in
                let id = game.id.uppercased(), state = on[id], task = model.tvTask(id, on: device.id).flatMap { $0.state == .failed && state == .latest ? nil : $0 }
                consoleRow {
                    consoleTick(id, $model.consoleTVSelection).disabled(task?.state.live == true)
                    consoleGameTitle(game)
                    if let task {
                        consolePushState(task, id: id, offline: offline(tv)) { model.updateAppleTV([id], device: device) }
                    } else {
                        HStack(spacing: 2) {
                            consoleState(loc.t(state == .latest ? "console.android.same" : state == .old ? "console.android.old" : "console.android.notSent"), symbol: state == .latest ? "checkmark" : state == .old ? "exclamationmark.triangle" : "",
                                         color: state == .latest ? LauncherPalette.ready : state == .old ? LauncherPalette.warning : LauncherTheme.Colors.secondary).font(LauncherTheme.TypeStyle.captionStrong).fixedSize()
                            if state == .old {
                                LauncherInfoTip(text: loc.t("console.tv.old"), id: "console.tv.info." + id, content: LauncherTipContent(title: loc.t("console.android.old"), lead: loc.t("console.tv.old")))
                            }
                        }
                    }
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("console.tv.game." + id)
            }
        }.accessibilityIdentifier("console.section.tvSync")
    }
}
