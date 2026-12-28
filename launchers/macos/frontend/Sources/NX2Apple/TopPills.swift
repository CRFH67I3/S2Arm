// S2Arm（不是上游文件）：顶栏的作业胶囊。一件作业一颗，胶囊上只写状态和游戏名，去哪台、百分比等完整的一句放悬停提示。
//   窄窗口同时有几颗、或放不下时，全部收成圆图标：进行中在图标下面画进度条，做完绿点，没走成红点；和右边的常驻图标隔一条细线。
import AppKit
import SwiftUI
import NXLauncher

struct TopPill: Identifiable {
    enum Look: Equatable { case plain, running(Double?), done, failed }
    /// 手柄导航的编号
    let id: String
    let look: Look
    /// 收成圆图标时的图标；`plain` 的胶囊也用它
    let symbol: String
    let title: String
    var trailing = ""
    /// 悬停提示：完整的一句
    let tip: String
    /// 进行中的胶囊画图标、不画转圈（手机整页作业）
    var steady = false
    /// 图标用奶油色（收起的一局）
    var lit = false
    var identifier: String?
    let action: () -> Void
    var moving: Bool { if case .running = look { return true }; return false }

    static let nameWidth: CGFloat = 150
    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: titleFont]).width }

    /// 胶囊在标题栏里没有宽度约束、不会自己省略：名字太长就在这里截，全名在提示里
    static func short(_ name: String) -> String {
        guard width(name) > nameWidth else { return name }
        var cut = name
        while !cut.isEmpty, width(cut + "…") > nameWidth { cut.removeLast() }
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }

    /// 一颗写字胶囊大约多宽：两侧留白 24、图标和间隔 20
    static func estimatedWidth(_ title: String, trailing: String = "") -> CGFloat { 44 + width(title) + (trailing.isEmpty ? 0 : 6 + width(trailing)) }

    /// 要不要收成圆图标：窗口不到 960 又有两颗以上，或者排不下。`widths` 是每颗的宽度，`icons` 是右边常驻图标的个数
    static func collapses(window: CGFloat, widths: [CGFloat], icons: Int) -> Bool {
        guard !widths.isEmpty else { return false }
        if window < 960, widths.count > 1 { return true }
        let room = window - LauncherTheme.Metrics.trafficLights - 28 - LauncherTheme.Space.xLarge - CGFloat(icons) * 44   // 28 = 只剩图标的字标
        return widths.reduce(CGFloat(widths.count) * 8, +) > room
    }

    /// 共用文案「正在装到 iPhone：游戏 · 查看进度」只留前面那句（占位符填进去之前拆，游戏名里有「 · 」也不受影响）
    static func sentence(_ template: String) -> String { template.components(separatedBy: " · ")[0] }
}

struct TopPillButton: View {
    let pill: TopPill
    let collapsed: Bool

    private var percent: String? { if case .running(let value?) = pill.look { return "\(Int(value * 100))%" } else { return nil } }

    var body: some View {
        let tip = [pill.tip, percent].compactMap { $0 }.joined(separator: " · ")
        Group {
            if collapsed {
                Button(action: pill.action) { circle }.controllerButtonStyle(ConsoleIconButtonStyle(size: 36))
            } else {
                Button(action: pill.action) { capsule }.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact, shape: .capsule))
            }
        }
        .launcherTooltip(tip, placement: .below)
        .accessibilityLabel(pill.tip).accessibilityValue(percent ?? "").accessibilityIdentifier(pill.identifier ?? pill.id).controllerID(pill.id)
    }

    private var capsule: some View {
        HStack(spacing: 6) {
            switch pill.look {
            case .running where !pill.steady: LauncherSpinner(size: 12)
            case .running, .plain: Image(systemName: pill.symbol)
            case .done: Image(systemName: "checkmark").foregroundStyle(LauncherPalette.ready)
            case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(LauncherPalette.danger)
            }
            Text(pill.title).lineLimit(1).launcherProcessing(pill.moving, idle: LauncherTheme.Colors.text)
            if !pill.trailing.isEmpty { Text(pill.trailing).font(LauncherTheme.TypeStyle.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1) }
        }
    }

    @ViewBuilder private var circle: some View {
        let icon = Image(systemName: pill.symbol)
        switch pill.look {
        case .running(let value):
            VStack(spacing: 3) {
                icon.font(.system(size: LauncherTheme.IconSize.button, weight: .medium))
                LauncherProgressBar(value: value).frame(width: LauncherTheme.IconSize.row)
            }
        case .done: icon.modifier(StatusDot(on: true, color: LauncherPalette.ready))
        case .failed: icon.modifier(StatusDot(on: true, color: LauncherPalette.danger))
        case .plain: icon.foregroundStyle(pill.lit ? LauncherPalette.cream : LauncherTheme.Colors.text)
        }
    }
}
