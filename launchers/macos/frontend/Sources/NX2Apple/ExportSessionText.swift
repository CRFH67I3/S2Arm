// S2Arm（不是上游文件）：出包结果用的几块：时长写法、自动配好的条数、复制错误、去哪里找人。页面在 TaskPage / TaskDetail。
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

extension ExportSessionText {
    /// 时长的写法在共享文案表 duration.*（两端同一份，跟随界面语言）：{0} {1} 是数字
    static func duration(seconds s: Int, exact: Bool, language: String) -> String {
        func f(_ id: String, _ a: Int, _ b: Int = 0) -> String {
            BackendText.launcherText("duration." + id, language: language).replacingOccurrences(of: "{0}", with: "\(a)").replacingOccurrences(of: "{1}", with: "\(b)")
        }
        if s >= 3600 { return f("hm", s / 3600, s % 3600 / 60) }
        if s >= 60 {
            let m = exact ? s / 60 : Int((Double(s) / 60).rounded(.up)), r = s % 60
            return exact ? f("ms", m, r) : f("m", m)
        }
        return f("s", s)
    }
}

/// 「S 级加强生效」仪式（11-12 维护者：补丁自动打入、都给配置好，玩家开不开是玩家的事）：金色大 S 弹出 + 光环扩散 + 扫光 + 粒子迸发，
/// 下面列出这次自动配好的条数（金手指 / 帧率 / 宽屏 / 画面），并提示在启动设置里开。条数来自作业层出包结果 boost（pack/jobs/patches.py）。
struct BoostBanner: View {
    let boost: [String: Int]
    let text: (String) -> String
    @State private var shown = false
    @State private var sweep = false
    @State private var burst = false
    /// 测试离屏渲染用：直接画动画结束时的样子（ImageRenderer 不播动画）
    init(boost: [String: Int], text: @escaping (String) -> String, settled: Bool = false) {
        self.boost = boost; self.text = text
        _shown = State(initialValue: settled); _sweep = State(initialValue: settled); _burst = State(initialValue: settled)
    }
    private let gold = LauncherPalette.goldSheen

    private var emblem: some View {
        Image(nsImage: BrandArt.sGold).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: LauncherTheme.IconSize.large, height: LauncherTheme.IconSize.large)
    }

    private var parts: [String] {
        [("cheats", "export.boost.cheats"), ("fps", "export.boost.fps"), ("widescreen", "export.boost.widescreen"), ("gfx", "export.boost.gfx")]
            .compactMap { key, id in (boost[key] ?? 0) > 0 ? text(id).replacingOccurrences(of: "{0}", with: "\(boost[key]!)") : nil }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            ZStack {
                ForEach(0..<14, id: \.self) { k in   // 粒子迸发：14 颗金色小星沿圆周飞出、淡出
                    let angle = Double(k) / 14 * 2 * .pi
                    Image(systemName: "sparkle").font(.system(size: k % 3 == 0 ? 9 : 6, weight: .bold)).foregroundStyle(gold)
                        .offset(x: burst ? cos(angle) * 44 : 0, y: burst ? sin(angle) * 44 : 0)
                        .opacity(burst ? 0 : (shown ? 1 : 0)).scaleEffect(burst ? 0.4 : 1)
                }
                Circle().strokeBorder(gold, lineWidth: 2).frame(width: 40, height: 40).scaleEffect(shown ? 1.9 : 0.8).opacity(shown ? 0 : 0.9)   // 光环扩散
                Circle().fill(LauncherPalette.gold.opacity(shown ? 0.22 : 0)).frame(width: 40, height: 40).blur(radius: 8)
                emblem
                    .overlay(   // 扫光：一道白光从左上扫到右下
                        LinearGradient(colors: [.clear, .white.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 18).rotationEffect(.degrees(20)).offset(x: sweep ? 38 : -38)
                            .mask(emblem)
                    )
                    .scaleEffect(shown ? 1 : 0.2).rotationEffect(.degrees(shown ? 0 : -25)).opacity(shown ? 1 : 0)
            }
            .frame(width: 40, height: 40)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(text("export.boost.title")).font(LauncherTheme.TypeStyle.panelTitle).foregroundStyle(gold)
                Text(parts.joined(separator: " · ")).font(LauncherTheme.TypeStyle.section)
                Text(text("export.boost.hint")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
            }
            .opacity(shown ? 1 : 0).offset(x: shown ? 0 : -16)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 16).padding(.horizontal, 24)
        .background(RoundedRectangle(cornerRadius: LauncherTheme.Radius.large).fill(LauncherPalette.gold.opacity(0.08))
            .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Radius.large).strokeBorder(LauncherPalette.gold.opacity(0.35), lineWidth: 1)))
        .accessibilityElement(children: .combine).accessibilityIdentifier("result.boost")
        .onAppear {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.55).delay(0.35)) { shown = true }
            withAnimation(.easeOut(duration: 0.9).delay(0.45)) { burst = true }
            withAnimation(.easeInOut(duration: 0.9).delay(0.8)) { sweep = true }
        }
    }
}

/// 复制错误摘要：带齐电脑和游戏信息；复制好了在按钮上说一声
struct CopyErrorButton: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    let platform: String?
    let gameID: String?
    let operation: String
    let fallback: String
    @State private var copied = false

    var body: some View {
        Button {
            Task {
                await model.copyErrorReport(platform: platform, gameID: gameID, operations: [operation], fallback: fallback)
                copied = true
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        } label: {
            Label(copied ? BackendText.launcherText("export.fail.copied", language: loc.lang.sharedCode) : loc.t("s2arm.import.copyErrors"), systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true)).controllerID("result.copyError." + operation)
    }
}

/// 找我们是最后一步，和这一页的事隔开
struct ContactLine: View {
    @EnvironmentObject var loc: Localizer
    private func x(_ id: String) -> String { BackendText.launcherText("export." + id, language: loc.lang.sharedCode) }
    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1).accessibilityHidden(true)
            LauncherFlowRow(spacing: LauncherTheme.Space.small, rowSpacing: LauncherTheme.Space.xSmall) {
                Text(x("fail.feedback")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                LauncherWebLink(x("fail.github"), url: URL(string: "https://github.com/jhaizhou-ops/S2Arm/issues")!)
                Text("·").font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                LauncherWebLink(x("fail.x"), url: URL(string: "https://x.com/happyjoejiang")!)
            }
        }
    }
}
