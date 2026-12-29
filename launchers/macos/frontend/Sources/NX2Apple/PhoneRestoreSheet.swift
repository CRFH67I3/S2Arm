// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 「v0.8.5」；读不出版本号时写「上一版」
@MainActor func restoreLabel(_ version: String, _ loc: Localizer) -> String { version.isEmpty ? loc.t("restore.older") : version }

/// 挂在主窗口上：先问一句，开始后就是任务清单里的一件。`ask` = 要装回哪台（设备号）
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
    }
}
