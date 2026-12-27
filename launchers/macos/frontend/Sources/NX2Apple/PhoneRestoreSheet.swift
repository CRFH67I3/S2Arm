// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 「v0.8.5」；读不出版本号时写「上一版」
@MainActor func restoreLabel(_ version: String, _ loc: Localizer) -> String { version.isEmpty ? loc.t("restore.older") : version }

/// 挂在主窗口上：先问一句，再开进度弹窗。`ask` = 要装回哪台（设备号）
struct PhoneRestoreHost: View {
    @ObservedObject var model: S2ArmLauncherModel
    @Binding var ask: String?
    @EnvironmentObject var loc: Localizer
    private var phone: PhoneOverview.Phone? { model.phoneOverview?.phones.first { $0.device == ask } }

    var body: some View {
        let version = restoreLabel(S2ArmLauncherModel.versionLabel(phone?.previousVersion), loc)
        Color.clear
            .alert(loc.t("console.version.ask").replacingOccurrences(of: "{0}", with: version), isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } }), presenting: ask) { device in
                Button(loc.t("console.version.restore")) { model.restorePhone(device: device) }.keyboardShortcut(.defaultAction)
                Button(BackendText.launcherText("save.cancel", language: loc.lang.sharedCode), role: .cancel) {}
            } message: { _ in Text(loc.t("console.version.ask.body").replacingOccurrences(of: "{0}", with: BackendText.deviceKind(phone?.kind))) }
            .sheet(item: Binding(get: { model.phoneRestore.flatMap { $0.shown ? $0 : nil } }, set: { if $0 == nil { close() } })) { restore in
                PhoneRestoreSheet(model: model, restore: restore).environmentObject(loc)
            }
    }

    /// 弹窗关掉：还在装就收到顶栏，做完了就清掉
    private func close() {
        if model.phoneSession?.kind == .installRestore { model.phoneRestore?.shown = false } else { model.phoneRestore = nil }
    }
}

/// 把手机上的 S2Arm 装回上一版：进度和完成是同一个版面、一样高；没成才换成原因和下一步
struct PhoneRestoreSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    let restore: S2ArmLauncherModel.PhoneRestore

    private var version: String { restoreLabel(restore.version, loc) }
    private func t(_ id: String) -> String { loc.t(id).replacingOccurrences(of: "{0}", with: version) }

    var body: some View {
        let session = model.restoreSession
        let done = session?.phase == .finished(.completed), running = model.phoneSession?.kind == .installRestore, failed = !done && !running
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(t("restore.title")).launcherSheetHeader()
            LauncherSheetScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.section) {
                    phoneRow(locked: running)
                    if failed, let session {
                        PhoneFailure(model: model, title: loc.t("restore.failed.title"), session: session, host: "restore")
                    } else {
                        let value = session?.progress.whole ?? 0
                        JobProgressBlock(title: done ? t("restore.done") : "\(Int(value * 100))%",
                                         step: done ? loc.t("restore.kept") : session?.phase == .stopping ? loc.t("s2arm.job.stopping") : t("restore.running"), value: value, done: done)
                            .accessibilityElement(children: .combine).accessibilityIdentifier("restore.progress")
                        if session?.progress.keychainPrompt == true, running { LauncherWarning(loc.t("s2arm.job.action"), loc.t("s2arm.job.keychain")) }
                    }
                }
            }
            if failed, let session {
                PhoneFailedFooter(model: model, session: session, close: { dismiss() }, retry: { model.restorePhone(device: restore.device.isEmpty ? nil : restore.device) })
            } else {
            LauncherSheetFooter {
                Spacer()
                if running {
                    Button(BackendText.launcherText("install.background", language: loc.lang.sharedCode)) { dismiss() }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.rightTrigger, .back, focused: true)
                    Button(loc.t("s2arm.job.cancel")) { model.stopPhone() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                        .disabled(session?.phase == .stopping).controllerShortcut(.secondary)
                } else {
                    Button(loc.t("action.close")) { dismiss() }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.rightTrigger, .back, focused: true)
                }
            }
            }
        }
        .appleLoginSheet(model, host: "restore")
        .launcherSheet(.form, height: failed ? 340 : session?.progress.keychainPrompt == true && running ? 390 : 318)
    }

    /// 装的是哪台。做完后可以换一台：总控台跟着换过去，这个弹窗说的是刚才那台，就收起来
    private func phoneRow(locked: Bool) -> some View {
        let phones = model.phoneOverview?.phones ?? []
        let wired: Bool? = { if case .some(.some(let how)) = phones.first(where: { $0.device == restore.device })?.online { return how == "usb" }
            return model.connectedDevices.first { $0["udid"] as? String == restore.device }?["wired"] as? Bool }()
        return PhonePickerRow(symbol: restore.kind == "iPad" ? "ipad" : "iphone", name: restore.name.isEmpty ? BackendText.deviceKind(restore.kind) : restore.name,
                              status: wired.map { loc.t($0 ? "device.status.cable" : "device.status.network") } ?? BackendText.deviceKind(restore.kind),
                              options: phones.map { ($0.device, $0.name.isEmpty ? $0.device : $0.name) }, selection: restore.device,
                              locked: locked, refreshing: model.consoleRefreshing, refresh: model.refreshConsoleDevices) { device in
            guard device != restore.device else { return }
            model.switchConsole(to: .iphone(device)); dismiss()
        }
    }
}
