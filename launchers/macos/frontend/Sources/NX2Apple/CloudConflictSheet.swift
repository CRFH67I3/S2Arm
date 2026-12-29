// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import SaveSync

/// 等玩家选的一次冲突。只回一次：关窗、换下一张都算「稍后」
@MainActor final class CloudConflict: Identifiable {
    let game: String
    let choices: [SaveSyncChoice]
    private let localSavedAt: Date?
    private var reply: CheckedContinuation<SaveSyncChoice?, Never>?

    init(game: String, choices: [SaveSyncChoice], localSavedAt: Date?, reply: CheckedContinuation<SaveSyncChoice?, Never>?) {
        self.game = game; self.choices = choices; self.localSavedAt = localSavedAt; self.reply = reply
    }

    func savedAt(_ index: Int) -> Date? { choices[index].isLocal ? localSavedAt : choices[index].savedAt }
    /// 最近改过的那份；有一份读不出时间、或时间一样就不判
    var newest: Int? {
        let times = choices.indices.compactMap(savedAt)
        guard times.count == choices.count, let latest = times.max(), times.filter({ $0 == latest }).count == 1 else { return nil }
        return times.firstIndex(of: latest)
    }
    func answer(_ choice: SaveSyncChoice?) { reply?.resume(returning: choice); reply = nil }
}

/// 挂在主窗口和储存空间上，同一时间只有一边弹
struct CloudConflictHost: View {
    @ObservedObject var model: S2ArmLauncherModel
    var space = false
    @EnvironmentObject var loc: Localizer

    var body: some View {
        Color.clear.sheet(item: Binding(get: { model.cloudConflictInSpace == space ? model.cloudConflict : nil }, set: { if $0 == nil, model.cloudConflictInSpace == space { model.cloudConflict = nil } })) { conflict in
            CloudConflictSheet(conflict: conflict) { choice in
                conflict.answer(choice)
                if model.cloudConflict === conflict { model.cloudConflict = nil }
            }
            .environmentObject(loc)
        }
    }
}

/// 两边的存档不同：每份写清在哪台、什么时候、多大，选一份；另一份留在备份里
struct CloudConflictSheet: View {
    let conflict: CloudConflict
    /// nil = 稍后，两边都不动
    let done: (SaveSyncChoice?) -> Void
    @EnvironmentObject var loc: Localizer
    @State private var picked: Int

    init(conflict: CloudConflict, done: @escaping (SaveSyncChoice?) -> Void) {
        self.conflict = conflict; self.done = done
        _picked = State(initialValue: conflict.newest ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(loc.t("s2arm.cloud.conflict.title"), game: conflict.game).launcherSheetHeader()
            LauncherSheetScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                    Text(loc.t("s2arm.cloud.conflict.body")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
                    VStack(spacing: 0) { ForEach(conflict.choices.indices, id: \.self) { i in if i > 0 { CardDivider() }; row(i) } }.launcherList()
                }
            }
            LauncherSheetFooter {
                Spacer()
                Button(loc.t("s2arm.cloud.conflict.later"), icon: "xmark") { done(nil) }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerShortcut(.back)
                Button(loc.t("s2arm.cloud.conflict.use"), icon: "checkmark.circle") { done(conflict.choices[picked]) }.controllerButtonStyle(LauncherPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger).controllerID("cloud.conflict.use")
            }
        }
        .launcherSheet(.compact, height: 176 + CGFloat(min(4, conflict.choices.count)) * 68)
        .onDisappear { conflict.answer(nil) }   // 没点按钮就被关掉：同步还在等，按「稍后」回
    }

    private func row(_ i: Int) -> some View {
        let c = conflict.choices[i], on = i == picked
        return Button { picked = i } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").font(.system(size: LauncherTheme.IconSize.button, weight: .semibold)).frame(width: 16, height: 16)
                    .foregroundStyle(on ? LauncherPalette.cream : .secondary)
                Image(systemName: c.isLocal || c.platform == "mac" ? "laptopcomputer" : c.platform == "ipad" ? "ipad" : "iphone")
                    .font(.system(size: LauncherTheme.IconSize.row, weight: .medium)).frame(width: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Text(c.isLocal ? loc.t("s2arm.cloud.conflict.local") : c.deviceName).font(LauncherTheme.TypeStyle.section).lineLimit(1)
                    Text([conflict.savedAt(i).map { loc.moment($0) }, FreeSpaceView.size(c.bytes)].compactMap { $0 }.joined(separator: " · "))
                        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: LauncherTheme.Space.small)
                if conflict.newest == i { LauncherStateTag(loc.t("s2arm.cloud.conflict.newer")).fixedSize() }
            }
            .launcherRow(interactive: true)
        }
        .controllerButtonStyle(.launcherSteady).controllerRingRadius(LauncherTheme.Focus.rowRadius)
        .controllerID("cloud.conflict.\(i)").accessibilityAddTraits(on ? .isSelected : [])
    }
}
