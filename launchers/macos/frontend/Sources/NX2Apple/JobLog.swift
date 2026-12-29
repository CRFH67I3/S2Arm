// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

extension JobSession {
    /// 记一行：和上一行一样就不重复记；只留最近 `limit` 行，总数照数
    mutating func note(_ line: String, limit: Int, now: Date = Date()) {
        guard log.last.map(Self.plain) != Self.plain(line) else { return }   // 阶段名后面常跟着同一句消息
        while logTimes.count < log.count { logTimes.append(now) }
        log.append(line); logTimes.append(now); logTotal = max(logTotal, log.count - 1) + 1
        if log.count > limit { logTimes.removeFirst(log.count - limit); log.removeFirst(log.count - limit) }
    }
    /// 去掉阶段行前面的记号
    static func plain(_ line: String) -> String { line.hasPrefix("▸ ") ? String(line.dropFirst(2)) : line }
}

/// 详细记录：标题带笔数和开合箭头，记录在一个毛玻璃框里、在框里滚动；没成时最后一行是红字。出包、装到装置、更新 S2Arm 共用
struct JobLog: View {
    @EnvironmentObject var loc: Localizer
    @ObservedObject var navigation: LauncherPadNavigation
    let session: JobSession
    /// 占满剩下的高度（任务页）；不占满时固定高
    var fills = false
    static let shown = 80
    /// 平时收合；点开以后每件任务都开着，重开 App 也记得
    @AppStorage("jobLogOpen") private var open = false
    @State private var focused = false

    private var failed: Bool {
        guard case .finished(let state) = session.phase else { return false }
        return state != .completed && state != .cancelled
    }
    private var total: Int { max(session.logTotal, session.log.count) }

    var body: some View {
        if !session.log.isEmpty {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                Button { withAnimation(.easeInOut(duration: 0.18)) { open.toggle() } } label: {
                    HStack(spacing: LauncherTheme.Space.small) {
                        Text(loc.t("s2arm.export.log")).font(LauncherTheme.TypeStyle.detail)
                        LauncherCount(total)
                        LauncherDisclosureArrow(open: open)
                    }
                }
                .controllerButtonStyle(TopBarTextButtonStyle(focused: focused)).controllerRingRadius(TopBarTextButtonStyle.height / 2).controllerID("job.log")
                .background { LauncherFocusWatch(navigation: navigation, id: "job.log", focused: $focused) }
                .padding(.leading, -LauncherTheme.Space.small)   // 底色往外多出来的一截，字仍对齐上下
                .accessibilityAddTraits(.isHeader).accessibilityValue(loc.t(open ? "onboarding.expanded" : "onboarding.collapsed"))
                if open {
                    LauncherLogBox {
                        if total > Self.shown {
                            Text(loc.t("s2arm.export.log.last").replacingOccurrences(of: "{0}", with: "\(Self.shown)"))
                                .font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.tertiary)
                        }
                        let skip = max(0, session.log.count - Self.shown)
                        ForEach(Array(session.log.enumerated().dropFirst(skip)), id: \.offset) { k, line in
                            row(line, at: k < session.logTimes.count ? session.logTimes[k] : nil, red: failed && k == session.log.count - 1)
                        }
                    }
                    .frame(minHeight: LauncherTheme.Metrics.logMinHeight, maxHeight: fills ? .infinity : LauncherTheme.Metrics.logHeight)
                }
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier("phone.details")
        }
    }

    private func row(_ line: String, at time: Date?, red: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.small) {
            if let time { Text(Self.clock.string(from: time)).monospacedDigit() }
            Text(loc.backendLine(JobSession.plain(line))).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(red ? LauncherPalette.danger : LauncherTheme.Colors.secondary)
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm:ss"
        return f
    }()
}
