// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import NXCore
import NXModel
import NXLauncher

/// 有自己短句的失败：按错误码换掉作业层的长句（作业层原句是翻译的键，不改；原话照旧进复制错误和日志）
struct FailureCopy: Equatable {
    /// 红字：什么事没成
    let reason: String
    /// 灰字：怎么办，一件一行
    let next: String

    private static let own: [String: (reason: String, next: String)] = [
        "out_of_memory": ("s2arm.fail.memory.title", "s2arm.fail.memory.next"),
        "free_app_limit": ("s2arm.fail.freeApps.title", "s2arm.fail.freeApps.next"),
        "device_locked": ("s2arm.fail.locked.title", "s2arm.fail.locked.next"),
        "device_not_connected": ("s2arm.fail.noDevice.title", "s2arm.fail.noDevice.next"),
        "device_disconnected": ("task.wait.lost", "s2arm.fail.lost.next"),
        "disk_full": ("s2arm.fail.disk.title", "s2arm.fail.disk.next"),
    ]

    init(reason: String, next: String) { self.reason = reason; self.next = next }

    /// tv：Apple TV 的作业。设备类的码（device_*）不套上表：那几句是手机的（插数据线、解锁），电视要照作业层原句（「连不上「客厅」」「确认 Apple TV 开着…」）
    @MainActor init(code: String?, message: String, suggestion: String, loc: Localizer, tv: Bool = false) {
        let next = suggestion.isEmpty || suggestion == message ? "" : LauncherCopy.note(loc.backend(suggestion))
        guard let code, let own = Self.own[code], !(tv && code.hasPrefix("device_")) else {
            self.init(reason: LauncherCopy.note(loc.backend(message)), next: next)
            return
        }
        self.init(reason: loc.t(own.reason), next: loc.t(own.next))
    }
}
