// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 弹窗里「哪一台手机」那一行，样子同手机总控台页顶：图标、名字（点开换一台）、连着没有、最右边重新整理。
/// `locked`：正在装，名字和重新整理变暗、点不动
struct PhonePickerRow: View {
    let symbol: String
    let name: String
    let status: String
    var warns = false
    let options: [(value: String, label: String)]
    var details: [String: String] = [:]
    let selection: String
    var locked = false
    let refreshing: Bool
    let refresh: () -> Void
    let choose: (String) -> Void
    @EnvironmentObject var loc: Localizer

    var body: some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            LauncherRowIcon(symbol, color: warns ? LauncherPalette.warning : LauncherTheme.Colors.text)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {   // 名字的选中框往外让开一圈，小字要在框外面
                if locked { face } else {
                    LauncherDropdown(options: options, selection: selection, label: loc.t("console.device.pick"), face: AnyView(face), details: details, none: loc.t("dropdown.none"), choose: choose)
                        .controllerID("export.device")
                }
                Text(status).font(LauncherTheme.TypeStyle.caption).foregroundStyle(warns ? AnyShapeStyle(LauncherPalette.warning) : AnyShapeStyle(.secondary)).launcherWrap()
                    .accessibilityIdentifier("device.status")
            }
            Spacer(minLength: LauncherTheme.Space.medium)
            ExportRefreshButton(title: BackendText.launcherText("export.android.refresh", language: loc.lang.sharedCode), id: "device.refresh", busy: refreshing, action: refresh)
                .disabled(locked)
        }
        .launcherRow(interactive: false).launcherList()
    }

    /// 正在装时只是一行字：名字照样看得清，箭头变暗，焦点不停在这里
    private var face: some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Text(name).font(LauncherTheme.TypeStyle.card).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold))
                .foregroundStyle(locked ? LauncherTheme.Colors.tertiary : LauncherTheme.Colors.secondary).accessibilityHidden(true)
        }
    }
}

/// 目标设备一行（装机窗）：连着手机就装到它；连着多台时点名字换一台，记住到下次（#272）；
/// 选过的那台不在线时如实说「它不在线」并让玩家改选连着的，不替玩家换成别的（11-11 玩家实报：续签时 iPad 被装上）。
struct TargetDeviceRow: View {
    @ObservedObject var model: S2ArmLauncherModel
    var locked = false
    @EnvironmentObject var loc: Localizer
    @State private var refreshing = false

    var body: some View {
        let device = model.selectedDevice, offline = model.chosenDeviceOffline
        let devices = model.connectedDevices.compactMap { d in (d["id"] as? String).map { ($0, d) } }
        PhonePickerRow(symbol: offline ? "iphone.slash" : model.installTargetIsPad ? "ipad" : "iphone",
                       name: device.map(name) ?? loc.t("device.connect"),
                       status: offline ? BackendText.launcherText("export.device.offline", language: loc.lang.sharedCode)
                           : device.map { loc.t($0["wired"] as? Bool == true ? "device.status.cable" : "device.status.network") }
                           ?? model.deviceProbeError.map { loc.backend($0) } ?? loc.t("device.connect.note"),   // 读不到设备列表：说原因，不说没插（玩家反馈 11-11）
                       warns: offline || (device == nil && model.deviceProbeError != nil),
                       options: devices.map { ($0.0, name($0.1)) }, details: Dictionary(devices.map { ($0.0, detail($0.1)) }) { a, _ in a },
                       selection: device?["id"] as? String ?? "", locked: locked, refreshing: refreshing,
                       refresh: { Task { refreshing = true; await model.refreshTargets(); refreshing = false } },
                       choose: { model.chosenDevice = $0 })
        // 设备列表每 5 秒问一次（插拔手机、点信任后界面自己变过来），只在启动器在前台时问；切回来立刻问一次。
        //   剃刀 M17：原先切到别的程序也一直每 5 秒起一次设备探测（devicectl 子进程），同 M5 装机清单（32d91e49）
        .task { while !Task.isCancelled { if NSApp.isActive, !locked { await model.refreshTargets() }; try? await Task.sleep(nanoseconds: 5_000_000_000) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in if !locked { Task { await model.refreshTargets() } } }
    }

    private func name(_ d: [String: Any]) -> String {
        [d["name"], d["model"]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? "iPhone"
    }
    /// 「iPhone 17 Pro · iOS 27 · 传输线」
    private func detail(_ d: [String: Any]) -> String {
        [d["model"] as? String ?? "", (d["os"] as? Int).map { "iOS \($0)" } ?? "", loc.t(d["wired"] as? Bool == true ? "device.by.cable" : "device.by.network")]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
