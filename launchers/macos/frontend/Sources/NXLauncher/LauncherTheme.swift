// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI

package enum LauncherCopy {
    /// UI descriptions omit a final full stop; log and data strings keep their original bytes.
    package static func note(_ text: String) -> String {
        // 句子中间的「。」改成换行：两句话分两行
        let value = unquoted(text).trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "。(?=[^\\n）」])", with: "\n", options: .regularExpression)
        if value.hasSuffix("。") || (value.hasSuffix(".") && !value.hasSuffix("...")) { return String(value.dropLast()) }
        return value
    }

    /// Names and buttons are shown without corner brackets. Display only: job sentences, logs and diagnostics keep their original text.
    package static func unquoted(_ text: String) -> String {
        guard text.contains("「") || text.contains("」") else { return text }
        return text.replacingOccurrences(of: "」「", with: "、")
            .replacingOccurrences(of: "(?<=[A-Za-z0-9])「|(?<=[\\p{L}\\p{N}])「(?=[A-Za-z0-9])|(?<=[A-Za-z0-9])」(?=[\\p{L}\\p{N}])|」(?=[A-Za-z0-9])", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "「", with: "").replacingOccurrences(of: "」", with: "")
    }

    /// The system transform converts characters only; these make the words match the Traditional Chinese buttons (匯出, 設定…). Longer words first.
    private static let hantWords: [(String, String)] = [
        ("啓", "啟"), ("里", "裡"), ("公裡", "公里"), ("裡程", "里程"), ("文件夾", "資料夾"), ("文件", "檔案"), ("導出", "匯出"), ("導入", "匯入"), ("導進", "匯進"),
        ("設置", "設定"), ("登錄", "登入"), ("緩存", "快取"), ("菜單", "選單"), ("圖標", "圖示"), ("主屏", "主畫面"), ("默認", "預設"), ("軟件", "軟體"),
        ("數據線", "傳輸線"), ("數據", "資料"), ("顯卡", "顯示卡"), ("手柄", "手把"),
        ("界面", "介面"), ("設備", "裝置"), ("簽名", "簽署"), ("修復", "修正"), ("補丁", "修補檔"), ("全屏", "全螢幕"), ("滿屏", "全螢幕"), ("安卓", "Android"), ("服務器", "伺服器"), ("社區", "社群"),
    ]

    /// Release content ships only as {zh-Hans, en}: Traditional Chinese is converted from the Simplified text, other languages read English.
    package static func released(_ item: [String: Any], language: String) -> String {
        let hans = item["zh-Hans"] as? String ?? ""
        switch language {
        case "zh-Hans", "zh": return hans
        case "zh-Hant":
            let hant = hans.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? hans
            return hantWords.reduce(hant) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        default: return item["en"] as? String ?? hans
        }
    }
}

/// The Home palette and typeface, with one scale for every utility page and sheet.
package enum LauncherTheme {
    /// 间距只用这几档；其他数字先归到最近一档（LauncherStyleTests 会查）
    package enum Space {
        /// 标题和旁边的 ⓘ：选中时 ⓘ 外面有一圈框，要和字隔开
        package static let info: CGFloat = 4
        package static let xSmall: CGFloat = 4
        package static let small: CGFloat = 8
        package static let medium: CGFloat = 12
        package static let large: CGFloat = 16
        package static let xLarge: CGFloat = 20
        package static let section: CGFloat = 24
        package static let page: CGFloat = 32
        package static let wide: CGFloat = 48
    }
    /// 圆角：小零件、控件、卡片、整块面板各一档；胶囊用 Capsule(style: .circular)
    package enum Radius {
        package static let small: CGFloat = 6
        package static let control: CGFloat = 10
        package static let card: CGFloat = 14
        package static let large: CGFloat = 20
    }
    /// 图标：按旁边放什么选，不按「想醒目一点」选
    package enum IconSize {
        /// 箭头、关闭、角标里的小图形
        package static let tiny: CGFloat = 10
        /// 跟着 12~13 点说明文字
        package static let small: CGFloat = 12
        /// 按钮里
        package static let button: CGFloat = 14
        /// 列表行、卡片打头
        package static let row: CGFloat = 18
        /// 结果标题前的状态图标，和标题字差不多高
        package static let status: CGFloat = 22
        /// 空状态、引导页；全站最大就到这里
        package static let large: CGFloat = 32
    }
    package enum Metrics {
        /// 详细记录框：最矮 / 不占满整页时的高度
        package static let logMinHeight: CGFloat = 96, logHeight: CGFloat = 240
        package static let settingsWidth: CGFloat = 820
        package static let formWidth: CGFloat = 680
        package static let compactWidth: CGFloat = 560
        /// 弹窗上再弹的小表单（备份、恢复存档）：宽、高都固定，换步骤不跳
        package static let smallWidth: CGFloat = 520
        /// 只问一句的确认窗
        package static let confirmWidth: CGFloat = 360
        package static let smallHeight: CGFloat = 360
        /// 整页内容（作业进度、手机总控台）的最大宽度：大窗口里进度条和说明不拉成一整条
        package static let pageWidth: CGFloat = 860
        package static let settingsHeight: CGFloat = 700
        /// 设置、导出、储存空间、启动设置、手柄与操作：一页内容多，比一般弹窗高；窗口或屏幕矮时照样压矮、内容可滚动
        package static let tallHeight: CGFloat = 894
        /// 签署管理：三种签名方式、手机上的 S2Arm 和传送身份都放得下
        package static let signingHeight: CGFloat = 709
        package static let readingPaneHeight: CGFloat = 640
        package static let readingPaneMinHeight: CGFloat = 80
        /// 更新说明只有几条时，弹窗也不缩成一小条
        package static let updateNotesHeight: CGFloat = 280
        package static let cardRadius: CGFloat = Radius.card
        /// 列表行左右的留白：指到时的亮框比文字宽出这么多
        package static let rowInset: CGFloat = Space.medium
        /// 一款一行的游戏清单：行上下各留多少（封面 36，行高 64）
        package static let gameRowInset: CGFloat = 14
        /// 手机总控台那张卡上的图标占卡片的多少（选中的大卡上是 52）
        package static let consoleMark: CGFloat = 0.26
        /// 进度条全站一样细
        package static let progressHeight: CGFloat = 4
        /// 首页卡片上的进度条占卡片宽度的多少；放在字的正下方
        package static let cardProgress: CGFloat = 0.56
        package static let controlRadius: CGFloat = Radius.control
        package static let controlHeight: CGFloat = 36
        package static let prominentControlHeight: CGFloat = 40
        /// 首页游戏下面那一排（开始游戏、导出、圆钮）：全站最大的按钮
        package static let heroControlHeight: CGFloat = 48
        package static let controlWidth: CGFloat = 220
        package static let compactChoiceWidth: CGFloat = 124
        package static let switchWidth: CGFloat = 32
        package static let switchHeight: CGFloat = 20
        /// 开关画得小，点按范围不跟着变小
        package static let switchTapWidth: CGFloat = 40
        package static let switchTapHeight: CGFloat = 24
        package static let navigationWidth: CGFloat = 300
        /// 顶栏左边让开窗口的红绿灯
        package static let trafficLights: CGFloat = 90
        /// 左栏分组（LauncherGroups）的组名宽度：820 宽的弹窗和总控台 / 680 宽的弹窗
        package static let groupLabelWidth: CGFloat = 140
        package static let groupLabelNarrow: CGFloat = 96
        /// 同一栏，中文以外的语言：组名的词长，给宽一点才不会从词中间折行
        package static let groupLabelNarrowWide: CGFloat = 148
        /// 照最长选项定宽的下拉，最窄这么宽
        package static let choiceMinWidth: CGFloat = 160
        package static let stepMark: CGFloat = 24   // 步骤的编号圆圈
        package static let libraryInset: CGFloat = 48
        package static let actionMinWidth: CGFloat = 80
        package static let icon: CGFloat = IconSize.row
        /// 结果标题前的状态图标（成功 / 失败 / 提醒）：和标题字差不多高，不抢标题
        package static let statusIcon: CGFloat = IconSize.status
        /// 结果标记的线条圆圈（占位仍是 statusIcon）
        package static let sealMark: CGFloat = 20
        /// 页顶设备图、空状态、引导页的图：全站图标最大就到这里
        package static let largeIcon: CGFloat = IconSize.large
    }
    /// 手柄焦点框的统一主题令牌：全站线宽、外扩、圆角与留白均从此处取用
    package enum Focus {
        package static let lineWidth: CGFloat = 1.5
        /// 首页的大封面：面积大，用一般的线宽看起来太细
        package static let cardWidth: CGFloat = 3
        /// 鼠标指到时的亮框，比手柄焦点框细一点
        package static let hoverWidth: CGFloat = 1.25
        package static let creamOutset: CGFloat = 3
        package static let checkboxRadius: CGFloat = 4
        package static let checkboxOutset: CGFloat = 2
        package static let radioOutset: CGFloat = 4
        package static let plainPaddingX: CGFloat = 8
        package static let plainPaddingY: CGFloat = 5
        package static let plainRadius: CGFloat = 8
        package static let rowRadius: CGFloat = 8
    }
    /// 按钮形状令牌：全站按钮与控件统一从此取用，避免同一排混用方按钮与胶囊
    package enum ButtonShape: Equatable, Sendable {
        case rounded
        case capsule
    }
    /// 按钮尺寸档位令牌：集中管理高度、字号、内边距、图标尺寸、图标间距与最小宽度
    package enum ButtonSize: Equatable, Sendable {
        case compact
        case regular
        case prominent
        case hero
    }
    package struct ButtonSpec: Sendable {
        package let height: CGFloat
        package let horizontalPadding: CGFloat
        package let font: Font
        package let iconSize: CGFloat
        package let iconSpacing: CGFloat
        package let minWidth: CGFloat
    }
    /// 页底和弹窗底的大按钮是胶囊；行里的小按钮跟旁边的下拉框、输入框同一个圆角
    package static func defaultShape(_ size: ButtonSize, capsule: Bool) -> ButtonShape {
        capsule || size == .prominent || size == .hero ? .capsule : .rounded
    }
    package static func buttonSpec(_ size: ButtonSize, primary: Bool = false) -> ButtonSpec {
        switch size {
        case .compact:
            return ButtonSpec(height: 30, horizontalPadding: Space.medium,
                              font: TypeStyle.buttonSmall, iconSize: 13, iconSpacing: 6, minWidth: 0)
        case .regular:
            return ButtonSpec(height: Metrics.controlHeight, horizontalPadding: Space.large,
                              font: TypeStyle.button, iconSize: 14, iconSpacing: Space.small, minWidth: Metrics.actionMinWidth)
        case .prominent:
            return ButtonSpec(height: Metrics.prominentControlHeight, horizontalPadding: Space.large,
                              font: TypeStyle.button, iconSize: 14, iconSpacing: Space.small, minWidth: Metrics.actionMinWidth)
        case .hero:
            return ButtonSpec(height: Metrics.heroControlHeight, horizontalPadding: primary ? 22 : 18,
                              font: primary ? TypeStyle.card : TypeStyle.buttonLarge,
                              iconSize: 16, iconSpacing: Space.small, minWidth: primary ? 92 : 0)
        }
    }
    /// 全站字体系统：按用途选，不按大小选。界面代码只能用这里的名字，不直接写字号（LauncherStyleTests 会查）。
    ///   标题最重到 bold：中文字体最粗只有 semibold，heavy 会让中英混排一粗一细。小字只有「一般 / 加重」两种粗细；同一档里再分主次，用深浅，不加新字号
    package enum TypeStyle {
        // 大字
        /// 进度百分比、宽窗口的游戏名和介绍页标题
        package static let display = Font.manrope(44, .bold)
        /// 引导页标题、窄窗口的游戏名
        package static let hero = Font.manrope(36, .bold)
        /// 就地改名的输入框：内嵌的可变字体在 AppKit 的编辑格里会往上飘，编辑时用系统字体同字号
        package static let heroField = Font.system(size: 36, weight: .bold)
        // 标题
        /// 整页的标题（批量出包、作业页、介绍页）
        package static let page = Font.manrope(28, .bold)
        /// 弹窗标题、结果标题
        package static let title = Font.manrope(22, .bold)
        /// 弹出面板标题、成果数字
        package static let panelTitle = Font.manrope(18, .bold)
        /// 卡片标题
        package static let card = Font.manrope(16, .bold)
        /// 行内小标题、列表里的名字、正在做的那一步（字号不变，步骤换行时不跳）
        package static let section = Font.manrope(14, .semibold)
        // 正文
        /// 大标题下的一句介绍
        package static let lead = Font.manrope(16)
        /// 要用户读、要用户照做的话
        package static let body = Font.manrope(14)
        /// 单独成段、要照着做的说明
        package static let detail = Font.manrope(13)
        package static let detailStrong = Font.manrope(13, .semibold)
        /// 弹窗标题下面的一句说明（比 `caption` 小一档，和 18 的标题成比例）
        package static let sheetNote = Font.manrope(11)
        /// 行名下面的说明、附注
        package static let caption = Font.manrope(12)
        package static let captionStrong = Font.manrope(12, .semibold)
        /// 日志；要抄写或念给别人听的代码
        package static let log = Font.system(size: 12, design: .monospaced)
        package static let code = Font.system(size: 22, weight: .semibold, design: .monospaced)
        // 控件与标记
        package static let button = detailStrong
        package static let buttonSmall = captionStrong
        package static let buttonLarge = Font.manrope(16, .semibold)
        /// 角标里的字（新功能）
        package static let badge = Font.manrope(11, .semibold)
        /// 封面角标里的字：四周已有一圈亮边，字用中等粗细
        package static let coverBadge = Font.manrope(11, .medium)
        /// 标题旁的 BETA：比标题小很多，只当附注
        package static let tag = Font.manrope(9, .semibold)
        /// 顶栏署名、版本号、键帽旁的小字；要用户读的内容不用这一档
        package static let micro = Font.manrope(11)
        /// 画在图形里、跟着图形缩放的字（进度圈里的百分比、卡片封面字）
        package static func glyph(_ size: CGFloat) -> Font { .manrope(size, .bold) }
    }
    package enum Colors {
        package static let text = Color.white.opacity(0.94)
        package static let secondary = Color.white.opacity(0.72)
        package static let tertiary = Color.white.opacity(0.5)
        /// 输入框里的提示字：和已经填的字一眼分得开
        package static let placeholder = Color.white.opacity(0.38)
        package static let disabled = Color.white.opacity(0.32)
        /// 奶油底、亮色底上的字
        package static let onAccent = Color.black.opacity(0.85)
        /// 卡片里的分隔线，比外框更淡
        package static let divider = Color.white.opacity(0.06)
        package static let border = Color.white.opacity(0.10)
        /// 悬停、叠在封面或背景图上的边
        package static let borderStrong = Color.white.opacity(0.20)
        package static let card = Color.white.opacity(0.045)
        package static let control = Color.white.opacity(0.065)
        package static let hover = Color.white.opacity(0.11)
        /// 按下、选中
        package static let active = Color.white.opacity(0.16)
        /// 带颜色的按钮（停止、删除、收藏）：滑过和按下的底、平常的边都用它自己的颜色
        package static func tintHover(_ tint: Color) -> Color { tint.opacity(0.14) }
        package static func tintActive(_ tint: Color) -> Color { tint.opacity(0.26) }
        package static func tintBorder(_ tint: Color) -> Color { tint.opacity(0.38) }
        /// 指到、手柄焦点、输入框正在输入：亮白框。奶油色只给主按钮、开关、勾选和进度
        package static let focus = Color.white.opacity(0.92)
        /// 正在做：进度条、转圈、运行中的状态点。琥珀色只留给要用户处理的事
        package static let progress = LauncherPalette.cream
        /// 压在封面和背景图上的深色底
        package static let scrim = Color.black.opacity(0.55)
    }
}

package enum LauncherSheetSize {
    case settings, form, compact, small, confirm
    package var width: CGFloat {
        switch self {
        case .settings: return LauncherTheme.Metrics.settingsWidth
        case .form: return LauncherTheme.Metrics.formWidth
        case .compact: return LauncherTheme.Metrics.compactWidth
        case .small: return LauncherTheme.Metrics.smallWidth
        case .confirm: return LauncherTheme.Metrics.confirmWidth
        }
    }
    /// 弹窗窗口高度上限：AppKit beginSheet 在弹窗高度 <= 父窗口高度 - 136 pt 时才会以父窗口中心垂直居中（留出顶栏 + 对称底边距），
    ///   所以有父窗口时按它裁；还不知道父窗口时按屏幕高度留 100。
    ///   弹窗上再弹的，父窗口是已经压矮的弹窗，照样减就扣了两次：最外层窗口（`root`）放得下时至少给 440，短表单不用滚
    package static func maxWindowHeight(parent: CGFloat?, root: CGFloat? = nil, screen: CGFloat) -> CGFloat {
        parent.map { max(360, $0 - 136, min((root ?? $0) - 36, 440)) } ?? (screen - 100)
    }
    package func fitted(to screen: CGSize, height: CGFloat?) -> (width: CGFloat, height: CGFloat?) {
        (min(width, screen.width - 64), height.map { min($0, screen.height - 100) })
    }
}

extension View {
    /// 窗口、弹窗、弹出面板的最外层都套这个：正文、次要、更次要三级深浅全站一样（不套时系统按所在容器推算，弹窗里比首页暗），多行说明的行距也在这里定
    package func launcherText() -> some View {
        foregroundStyle(LauncherTheme.Colors.text, LauncherTheme.Colors.secondary, LauncherTheme.Colors.tertiary).lineSpacing(3)
    }
    /// 弹窗：尺寸、柔光底、字体、颜色一次给齐；内容直接放在底上，不再垫卡片
    /// minHeight：高度跟着内容的弹窗，同一个流程里换步骤、出错误行都不矮于它，底栏按钮不上下跳
    package func launcherSheet(_ size: LauncherSheetSize = .settings, height: CGFloat? = LauncherTheme.Metrics.settingsHeight, minHeight: CGFloat? = nil) -> some View {
        modifier(LauncherSheetPresentation(size: size, height: height, minHeight: minHeight))
    }

    /// 浮在页面上的东西（提示、菜单、弹出面板）；贴在页面里的卡片不加阴影
    package func launcherFloatingShadow() -> some View { shadow(color: .black.opacity(0.45), radius: 16, y: 8) }

    /// 游戏封面、压在背景图上的字和按钮
    package func launcherArtShadow() -> some View { shadow(color: .black.opacity(0.35), radius: 10, y: 4) }
}

private struct LauncherSheetPresentation: ViewModifier {
    let size: LauncherSheetSize
    let height: CGFloat?
    let minHeight: CGFloat?
    /// 先用弹出时最前面的窗口（就是要挂上的父窗口）定高：原先为 nil，第一帧按整屏高排、挂上后才缩，打开时会跳一下（缩掉的那段内容先出现又不见）
    @State private var parentHeight: CGFloat? = NSApp.keyWindow?.frame.height
    @State private var rootHeight: CGFloat? = NSApp.keyWindow?.launcherRoot.frame.height

    func body(content: Content) -> some View {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let dimensions = size.fitted(to: screen, height: height)
        // 若只按屏幕高度裁剪，在常见 630~750 pt 外窗口上会把弹窗顶到最底边（规则见 LauncherSheetSize.maxWindowHeight）
        let maxWindowHeight = LauncherSheetSize.maxWindowHeight(parent: parentHeight, root: rootHeight, screen: screen.height)
        let fittedHeight = dimensions.height.map { min($0, maxWindowHeight) }
        let page = content
            .frame(width: dimensions.width, height: fittedHeight)
            .frame(minHeight: fittedHeight == nil ? minHeight.map { min($0, maxWindowHeight) } : nil, maxHeight: fittedHeight ?? min(screen.height - 100, maxWindowHeight))   // 定了高的弹窗底色和内容一样高，不在上下露出空带
            .background(SheetParentTracker(parentHeight: $parentHeight, rootHeight: $rootHeight))
            .font(LauncherTheme.TypeStyle.detail)
            .launcherText()
            .preferredColorScheme(.dark)
            .tint(LauncherPalette.cream)
            .launcherSystemFocusRingHidden()
            .labelStyle(LauncherLabelStyle())
            .launcherDropdownHost()
            .environment(\.launcherGroupLabelWidth, nil)
            .environment(\.launcherPlainRows, false)
        if #available(macOS 13.3, *) {
            page.presentationBackground { LauncherSheetGlass() }
        } else {   // 换不掉系统的弹窗底：沿用不透明的柔光底
            page.background(LauncherWindowMaterial(raised: true))
        }
    }
}

private extension NSWindow {
    /// 弹窗一层层往上找到的最外层窗口；不是弹窗就是自己
    var launcherRoot: NSWindow { sheetParent?.launcherRoot ?? self }
}

/// 追踪弹窗所在的父窗口高度，并在父窗口大小变化或刚挂上时让弹窗保持垂直居中、不贴底边。
private struct SheetParentTracker: NSViewRepresentable {
    @Binding var parentHeight: CGFloat?
    @Binding var rootHeight: CGFloat?

    func makeCoordinator() -> Coordinator { Coordinator(parentHeight: $parentHeight, rootHeight: $rootHeight) }
    static func dismantleNSView(_ view: Host, coordinator: Coordinator) { coordinator.detach() }
    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.onWindowChange = { [weak coordinator = context.coordinator] window in
            if window == nil { coordinator?.detach() } else { coordinator?.attach(to: window) }
        }
        return host
    }
    func updateNSView(_ view: Host, context: Context) {
        context.coordinator.parentHeight = $parentHeight
        context.coordinator.rootHeight = $rootHeight
        context.coordinator.attach(to: view.window)
    }

    final class Host: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
        }
    }

    @MainActor final class Coordinator {
        var parentHeight: Binding<CGFloat?>, rootHeight: Binding<CGFloat?>
        private weak var trackedParent: NSWindow?
        private weak var trackedSheet: NSWindow?
        private weak var shade: NSView?
        private var observers: [NSObjectProtocol] = []

        init(parentHeight: Binding<CGFloat?>, rootHeight: Binding<CGFloat?>) {
            self.parentHeight = parentHeight; self.rootHeight = rootHeight
        }

        func attach(to sheet: NSWindow?) {
            guard let sheet else { return }
            guard let parent = sheet.sheetParent, parent !== sheet else {
                // SwiftUI 的 sheet host 可能在 beginSheet 绑定 sheetParent 前先进入窗口层级，下一主线程周期再检查一次。
                DispatchQueue.main.async { [weak self, weak sheet] in
                    guard let self, let sheet, let parent = sheet.sheetParent, parent !== sheet else { return }
                    self.bind(sheet: sheet, parent: parent)
                }
                return
            }
            bind(sheet: sheet, parent: parent)
        }

        private func bind(sheet: NSWindow, parent: NSWindow) {
            trackedSheet = sheet
            dim(parent)
            if trackedParent !== parent {
                observers.forEach(NotificationCenter.default.removeObserver)
                trackedParent = parent
                // 父窗口本身是压到最矮的弹窗时高度不再变，所以最外层也要看着
                observers = Set([parent, parent.launcherRoot]).map { window in
                    NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.sync() }
                    }
                }
            }
            sync()
        }

        /// 弹窗上再弹一层：把下面那个弹窗压暗，看得出哪一层能操作
        private func dim(_ parent: NSWindow) {
            guard shade == nil, parent.sheetParent != nil, let content = parent.contentView else { return }
            let view = SheetShade(frame: content.bounds)
            content.addSubview(view, positioned: .above, relativeTo: nil)
            shade = view
        }
        func detach() { shade?.removeFromSuperview() }

        private func sync() {
            guard let parent = trackedParent else { return }
            let h = parent.frame.height, root = parent.launcherRoot.frame.height
            if abs((parentHeight.wrappedValue ?? 0) - h) > 0.5 || abs((rootHeight.wrappedValue ?? 0) - root) > 0.5 {
                DispatchQueue.main.async { [weak self] in
                    self?.parentHeight.wrappedValue = h; self?.rootHeight.wrappedValue = root
                    self?.centerSheet()
                }
            } else {
                centerSheet()
            }
        }

        private func centerSheet() {
            guard let parent = trackedParent?.launcherRoot, let sheet = trackedSheet else { return }   // 弹窗都对着最外层居中
            guard sheet.frame.height <= parent.frame.height - 20 else { return }
            let targetOrigin = NSPoint(
                x: round(parent.frame.midX - sheet.frame.width / 2),
                y: round(parent.frame.midY - sheet.frame.height / 2)
            )
            if abs(sheet.frame.origin.y - targetOrigin.y) > 1 || abs(sheet.frame.origin.x - targetOrigin.x) > 1 {
                sheet.setFrameOrigin(targetOrigin)
            }
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }

    private final class SheetShade: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true; autoresizingMask = [.width, .height]
            layer?.backgroundColor = NSColor.black.withAlphaComponent(LauncherGlassTint.covered).cgColor
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }
}

package extension View {
    /// 标签：说下面这组、这个框是什么（「手柄」「可以删除」「密码」）。小一号、淡一点，不抢眼；亮的、大的留给行名和内容
    func launcherLabel() -> some View {
        font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(LauncherTheme.Colors.secondary).accessibilityAddTraits(.isHeader)
    }
}

/// Window and page subtitles follow their title on one shared text baseline.
package struct LauncherHeadingLine<Title: View, Subtitle: View>: View {
    let title: Title
    let subtitle: Subtitle
    let spacing: CGFloat
    /// `spacing`：标题自己能点（改名字）时放宽，选中框才不贴着说明
    package init(spacing: CGFloat = LauncherTheme.Space.xSmall, @ViewBuilder title: () -> Title, @ViewBuilder subtitle: () -> Subtitle) {
        self.spacing = spacing; self.title = title(); self.subtitle = subtitle()
    }
    package var body: some View {
        VStack(alignment: .leading, spacing: spacing) {   // 说明自成一行、放不下就折行：不和标题抢宽度，也不截断
            title.lineLimit(1).truncationMode(.tail)
            subtitle.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 有多宽占多宽，最宽到 `width`（`frame(maxWidth:)` 会一直撑到最宽）
package struct LauncherCapped: Layout {
    let width: CGFloat
    package init(width: CGFloat) { self.width = width }
    private func size(_ proposal: ProposedViewSize, _ subviews: Subviews) -> CGSize {
        guard let one = subviews.first else { return .zero }
        let ideal = one.sizeThatFits(.unspecified)
        return CGSize(width: min(ideal.width, width, proposal.width ?? width), height: ideal.height)
    }
    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size(proposal, subviews) }
    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

package struct LauncherSheetHeading: View {
    let title: String
    let game: String
    let subtitle: String
    let badge: AnyView?
    let titleMax: CGFloat?
    /// `titleMax`：标题里有设备名、可能很长的，标题也只占一行，最宽这么多，其余留给游戏名
    /// `game`：这个弹窗说的是哪一款，跟在标题右边同一行，太长截尾巴。
    /// `subtitle`：真正的说明才放标题下面，最多一句；其余放到底栏左侧（LauncherSheetNote）或它说的那块内容旁边
    package init(_ title: String, game: String = "", subtitle: String = "", badge: AnyView? = nil, titleMax: CGFloat? = nil) {
        self.titleMax = titleMax
        self.title = title; self.game = game; self.subtitle = subtitle; self.badge = badge
    }
    package var body: some View {
        VStack(alignment: .leading, spacing: 2) {   // 副标题贴着标题、小得多：两行是一件事
            HStack(spacing: LauncherTheme.Space.medium) {   // 字号不同的中文按基线对会一高一低，这里上下居中
                Group {
                    if let titleMax { LauncherCapped(width: titleMax) { Text(title).lineLimit(1).truncationMode(.tail).launcherTooltip(title) } }
                    else { Text(title).launcherWrap() }
                }
                .font(LauncherTheme.TypeStyle.panelTitle).layoutPriority(1).accessibilityAddTraits(.isHeader)
                badge
                if !game.isEmpty {
                    Text(game).font(LauncherTheme.TypeStyle.body).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).launcherTooltip(game)
                }
            }
            if !subtitle.isEmpty {   // 自成一行、放不下就折行：不和标题抢宽度，也不截断
                Text(subtitle).font(LauncherTheme.TypeStyle.sheetNote).foregroundStyle(.secondary).launcherWrap()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 弹窗页头里有什么，决定上下留多少：尽量矮，高度留给内容
package enum LauncherSheetHeaderKind {
    /// 只有一行标题；标题下还有一句说明；标题下还有切换条（两行之间用 `Space.xSmall`）
    case title, note, tabs
    var top: CGFloat { self == .note ? LauncherTheme.Space.medium : LauncherTheme.Space.large }
    var bottom: CGFloat { self == .title ? LauncherTheme.Space.large : self == .note ? LauncherTheme.Space.medium : LauncherTheme.Space.small }
}

package extension View {
    /// 弹窗页头（标题、说明、切换条）：统一边距，下边一条和底栏相同的细线；固定不滚。
    /// 下面直接就是底栏时 `rule: false`，免得两条线叠成一条粗线
    func launcherSheetHeader(_ kind: LauncherSheetHeaderKind = .title, rule: Bool = true) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LauncherTheme.Space.page).padding(.top, kind.top).padding(.bottom, kind.bottom)
            .overlay(alignment: .bottom) { if rule { LauncherSheetRule() } }
    }

    /// 整页的底栏：左右和页面内容对齐；按钮之间用 `Space.small`
    func launcherPageFooter() -> some View {
        padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.vertical, LauncherTheme.Space.medium)
    }

    /// 弹窗里不滚动的内容（页头和底栏之间）
    func launcherSheetBody() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LauncherTheme.Space.page).padding(.top, LauncherTheme.Space.xLarge).padding(.bottom, LauncherTheme.Space.section)
    }
}

package struct LauncherSheetRule: View {
    package init() {}
    package var body: some View { Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1) }
}

/// 弹窗中间那段滚动内容：统一边距，边缘淡出见 `LauncherScroll`
package struct LauncherSheetScroll<Content: View>: View {
    let content: Content
    package init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    package var body: some View {
        LauncherScroll {
            content.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LauncherTheme.Space.page)
                .padding(.top, LauncherTheme.Space.xLarge).padding(.bottom, LauncherTheme.Space.section)
        }
    }
}

/// 底栏左侧的一句说明，占满按钮左边的空间
package struct LauncherSheetNote: View {
    let text: String
    package init(_ text: String) { self.text = LauncherCopy.note(text) }
    package var body: some View {
        Text(text).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
            .launcherWrap().frame(maxWidth: .infinity, alignment: .leading)
    }
}

package struct LauncherSheetFooter<Content: View>: View {
    let content: Content
    package init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    package var body: some View {
        HStack(spacing: LauncherTheme.Space.medium) { content }
            .padding(.horizontal, LauncherTheme.Space.page).padding(.vertical, LauncherTheme.Space.small)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .top) { LauncherSheetRule() }
    }
}

/// 内容贴满滚动区时，滚动条会压在右边的字上：滚动区往右多出一条空白给滚动条，内容的左右缘不变。
/// 滚动区里的内容用 `launcherScrollContent()`，滚动区（含淡出遮罩）最外面用 `launcherScrollGutter()`，两个一起用。
extension View {
    package func launcherScrollContent() -> some View { padding(.trailing, LauncherTheme.Space.large) }
    package func launcherScrollGutter() -> some View { padding(.trailing, -LauncherTheme.Space.large) }
}

/// 全站的滚动区都用这一个：哪一边还有内容，那一边就渐变淡出，不把一行或一颗按钮从中间切断；滚到头那一边恢复完整
package struct LauncherScroll<Content: View>: View {
    package static var edge: CGFloat { 40 }
    let axis: Axis
    let indicators: Bool
    let content: Content
    /// 每次滚动都会变，只拿来算两边还有没有内容，不触发重画
    private final class Extent { var frame = CGRect.zero, size = CGSize.zero }
    @State private var extent = Extent()
    @State private var space = UUID()
    @State private var before = false
    @State private var after = false

    package init(_ axis: Axis = .vertical, indicators: Bool = true, @ViewBuilder _ content: () -> Content) {
        self.axis = axis; self.indicators = indicators; self.content = content()
    }

    package var body: some View {
        ScrollView(axis == .vertical ? .vertical : .horizontal, showsIndicators: indicators) {
            content.background(GeometryReader { Color.clear.preference(key: ScrolledFrame.self, value: $0.frame(in: .named(space))) })
        }
        .coordinateSpace(name: space)
        .onPreferenceChange(ScrolledFrame.self) { extent.frame = $0; update() }
        .transformPreference(ScrolledFrame.self) { $0 = .zero }   // 外面还有一层滚动区时，不把里面的位置报给它
        .background(GeometryReader { area in
            Color.clear.onAppear { extent.size = area.size; update() }.onChange(of: area.size) { extent.size = $0; update() }
        })
        .mask {
            GeometryReader { area in
                if axis == .vertical {
                    let length = min(Self.edge, area.size.height / 4)
                    VStack(spacing: 0) { fade(before, .top, .bottom).frame(height: length); Rectangle(); fade(after, .bottom, .top).frame(height: length) }
                } else {
                    let length = min(Self.edge, area.size.width / 4)
                    HStack(spacing: 0) { fade(before, .leading, .trailing).frame(width: length); Rectangle(); fade(after, .trailing, .leading).frame(width: length) }
                }
            }
        }
    }

    private func fade(_ more: Bool, _ from: UnitPoint, _ to: UnitPoint) -> some View {
        ZStack {
            LinearGradient(colors: [.clear, .black], startPoint: from, endPoint: to)
            Rectangle().opacity(more ? 0 : 1)
        }
        .animation(.easeOut(duration: 0.15), value: more)
    }

    private func update() {
        let (frame, size) = (extent.frame, extent.size)
        let start = axis == .vertical ? frame.minY : frame.minX
        let past = axis == .vertical ? frame.maxY - size.height : frame.maxX - size.width
        if before != (start < -1) { before = start < -1 }
        if after != (past > 1) { after = past > 1 }
    }
}

/// 高度跟着内容走；放不下才在里面滚。还有内容的那一边淡出（贴边一段完全看不到字，不露半截），右边一条细滚动条；放得下时什么都不加
package struct LauncherFadingScroll<Content: View>: View {
    package static var hiddenEdge: CGFloat { LauncherTheme.Space.xLarge }
    package static var fadeEdge: CGFloat { LauncherTheme.Space.page }
    let content: Content
    @State private var space = UUID()
    @State private var frame = CGRect.zero
    package init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    package var body: some View {
        FittingScrollLayout {
            ScrollView(showsIndicators: false) {
                content.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { Color.clear.preference(key: ScrolledFrame.self, value: $0.frame(in: .named(space))) })
            }
            .coordinateSpace(name: space)
            .onPreferenceChange(ScrolledFrame.self) { frame = $0 }
        }
        .mask {
            GeometryReader { area in
                VStack(spacing: 0) {
                    edge(frame.minY < -1)
                    Rectangle()
                    edge(frame.maxY > area.size.height + 1).scaleEffect(y: -1)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            GeometryReader { area in
                if frame.height > area.size.height + 1 {
                    let track = area.size.height - LauncherTheme.Space.large * 2
                    Capsule(style: .circular).fill(LauncherTheme.Colors.active)
                        .frame(width: 4, height: track * area.size.height / frame.height)
                        .offset(x: area.size.width - 10, y: LauncherTheme.Space.large - frame.minY * track / frame.height)
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
    private func edge(_ more: Bool) -> some View {
        ZStack {
            VStack(spacing: 0) {
                Color.clear.frame(height: Self.hiddenEdge)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.fadeEdge)
            }
            Rectangle().opacity(more ? 0 : 1)
        }
        .frame(height: Self.hiddenEdge + Self.fadeEdge).animation(.easeOut(duration: 0.15), value: more)
    }
}

private struct ScrolledFrame: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { let next = nextValue(); if next != .zero { value = next } }
}

private struct FittingScrollLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let scroll = subviews.first else { return .zero }
        let natural = scroll.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? natural.width, height: min(natural.height, proposal.height ?? natural.height))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Short explanations use their natural height; long ones scroll without displacing the actions.
package struct LauncherReadingPane<Content: View>: View {
    let content: Content
    /// 内容不多时也留这么高，窗口放不下时照样缩
    let roomy: CGFloat
    package init(roomy: CGFloat = 0, @ViewBuilder _ content: () -> Content) { self.roomy = roomy; self.content = content() }
    package var body: some View {
        ReadingPaneLayout(roomy: roomy) {
            LauncherScroll {
                content.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, LauncherTheme.Space.small).launcherScrollContent()
            }
        }
        .launcherScrollGutter()
    }
}

/// 高度在排版当下就按内容定（最高 readingPaneHeight），不先撑满再缩：弹窗打开时不跳
private struct ReadingPaneLayout: Layout {
    let roomy: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let pane = subviews.first else { return .zero }
        let natural = pane.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let most = min(max(natural.height, roomy), LauncherTheme.Metrics.readingPaneHeight)
        let least = min(most, LauncherTheme.Metrics.readingPaneMinHeight)
        return CGSize(width: proposal.width ?? natural.width, height: min(most, max(least, proposal.height ?? most)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Two short actions side by side at the trailing end of a row, each as wide as its label.
package struct LauncherRowActions<Content: View>: View {
    let content: Content
    package init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    package var body: some View { HStack(spacing: LauncherTheme.Space.small) { content } }
}

/// Symbols of different intrinsic widths occupy an equal slot and share the text's visual centre.
package struct LauncherLabelStyle: LabelStyle {
    package var iconSize: CGFloat = 14
    package var spacing: CGFloat = LauncherTheme.Space.small
    /// 会折行的说明：图标对着第一行，不落在两行中间
    package var firstLine = false
    package init(iconSize: CGFloat = 14, spacing: CGFloat = LauncherTheme.Space.small, firstLine: Bool = false) {
        self.iconSize = iconSize; self.spacing = spacing; self.firstLine = firstLine
    }
    package func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: firstLine ? .firstTextBaseline : .center, spacing: spacing) {
            configuration.icon
                .font(.system(size: iconSize, weight: .semibold))
                .frame(width: iconSize + 2, height: iconSize + 2)
                .accessibilityHidden(true)
            configuration.title
        }
    }
}

/// 胶囊标签（如「有新版」「BETA」）：统一使用 .circular 胶囊，避免 .continuous 在小高度下出现左右竖线破图。
package struct LauncherBadge: View {
    package let text: String
    package var foreground: Color = LauncherTheme.Colors.text
    package var background: Color = LauncherTheme.Colors.control
    package var border: Color = LauncherTheme.Colors.borderStrong
    package var font: Font = LauncherTheme.TypeStyle.detail
    package var tracking: CGFloat = 0
    package var horizontalPadding: CGFloat = 10
    package var height: CGFloat = 24
    package init(_ text: String, foreground: Color = LauncherTheme.Colors.text, background: Color = LauncherTheme.Colors.control,
                 border: Color = LauncherTheme.Colors.borderStrong, font: Font = LauncherTheme.TypeStyle.detail,
                 tracking: CGFloat = 0, horizontalPadding: CGFloat = 10, height: CGFloat = 24) {
        self.text = text; self.foreground = foreground; self.background = background; self.border = border
        self.font = font; self.tracking = tracking; self.horizontalPadding = horizontalPadding; self.height = height
    }
    package var body: some View {
        Text(text)
            .font(font).tracking(tracking).lineLimit(1).fixedSize()
            .padding(.trailing, -tracking)   // 字距会在最后一个字母后面多留一份，抵掉它左右才一样宽
            .foregroundStyle(foreground)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(background, in: Capsule(style: .circular))
            .overlay(Capsule(style: .circular).strokeBorder(border, lineWidth: 1))
    }
}

package extension LauncherBadge {
    /// 选项标题旁的「推荐」：只写这两个字，理由放在同一张卡的 ⓘ 里；同一组最多一个
    static func recommended(_ text: String) -> LauncherBadge {
        LauncherBadge(text, foreground: LauncherPalette.cream, background: LauncherPalette.cream.opacity(0.14), border: .clear,
                      font: LauncherTheme.TypeStyle.badge, horizontalPadding: LauncherTheme.Space.small, height: 18)
    }
    /// 行名旁的小标签：这一项管所有游戏，不只这一款
    static func scope(_ text: String) -> LauncherBadge {
        LauncherBadge(text, foreground: LauncherTheme.Colors.secondary, background: .clear, font: LauncherTheme.TypeStyle.tag, horizontalPadding: 6, height: 14)
    }
    /// 标题旁的 BETA：全站同一个大小和留白，只换颜色
    static func beta(_ foreground: Color = LauncherTheme.Colors.text, background: Color = .clear, border: Color = LauncherTheme.Colors.borderStrong) -> LauncherBadge {
        LauncherBadge("BETA", foreground: foreground, background: background, border: border, font: LauncherTheme.TypeStyle.tag,
                      tracking: 0.5, horizontalPadding: 6, height: 14)
    }
}

/// 可自动换行的按钮行：多个长文案按钮并排时自动折行，杜绝超出容器挤压破图。
package struct LauncherFlowRow: Layout {
    package var spacing: CGFloat = LauncherTheme.Space.medium
    package var rowSpacing: CGFloat = LauncherTheme.Space.small
    package init(spacing: CGFloat = LauncherTheme.Space.medium, rowSpacing: CGFloat = LauncherTheme.Space.small) {
        self.spacing = spacing; self.rowSpacing = rowSpacing
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, usedW: CGFloat = 0
        for subview in subviews {
            let s = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            if x > 0 && x + s.width > maxWidth {
                y += rowH + rowSpacing
                x = 0; rowH = 0
            }
            x += (x > 0 ? spacing : 0) + s.width
            usedW = max(usedW, x)
            rowH = max(rowH, s.height)
        }
        return CGSize(width: usedW, height: y + rowH)
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for subview in subviews {
            let s = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX && x + s.width > bounds.maxX + 0.5 {
                y += rowH + rowSpacing
                x = bounds.minX; rowH = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: min(s.width, bounds.width), height: s.height))
            x += min(s.width, bounds.width) + spacing
            rowH = max(rowH, s.height)
        }
    }
}

package struct LauncherControlShape: InsettableShape {
    package let capsule: Bool
    private var insetAmount: CGFloat = 0
    package init(capsule: Bool = false) { self.capsule = capsule }
    package func inset(by amount: CGFloat) -> Self {
        var copy = self
        copy.insetAmount += amount
        return copy
    }
    package func path(in rect: CGRect) -> Path {
        if capsule {
            return Capsule(style: .circular).inset(by: insetAmount).path(in: rect)
        }
        return RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius, style: .continuous)
            .inset(by: insetAmount).path(in: rect)
    }
}

package struct LauncherPrimaryButtonStyle: ButtonStyle {
    package init(fill: Bool = false, prominent: Bool = false, capsule: Bool = false,
                 size: LauncherTheme.ButtonSize? = nil, shape: LauncherTheme.ButtonShape? = nil) {
        self.fill = fill
        self.size = size ?? (prominent ? .prominent : .regular)
        self.shape = shape ?? LauncherTheme.defaultShape(self.size, capsule: capsule)
    }
    package var fill = false
    package var size: LauncherTheme.ButtonSize = .regular
    package var shape: LauncherTheme.ButtonShape = .rounded
    package var prominent: Bool { size == .prominent }
    package var capsule: Bool { shape == .capsule }
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    package func makeBody(configuration: Configuration) -> some View {
        let spec = LauncherTheme.buttonSpec(size, primary: true)
        let controlShape = LauncherControlShape(capsule: capsule)
        configuration.label
            .font(spec.font)
            .labelStyle(LauncherLabelStyle(iconSize: spec.iconSize, spacing: spec.iconSpacing))
            .lineLimit(1)
            .minimumScaleFactor(LauncherControl.minimumLabelScale)
            .padding(.horizontal, spec.horizontalPadding)
            .frame(height: spec.height)
            .frame(minWidth: spec.minWidth)
            .frame(maxWidth: fill ? .infinity : nil)
            // 停用时退回中性底：奶油色整块降透明会变成浑浊的土黄，字看不清又最抢眼
            .foregroundStyle(enabled ? LauncherPalette.background : LauncherTheme.Colors.tertiary)
            .modifier(LauncherPrimaryBackground(shape: controlShape, enabled: enabled, hovered: hovered, pressed: configuration.isPressed))
            .overlay { if !enabled { controlShape.strokeBorder(LauncherTheme.Colors.border) } }
            .launcherHoverEdge(controlShape, on: hovered && enabled, outset: LauncherTheme.Focus.creamOutset)
            .contentShape(controlShape)
            .onHover { hovered = $0 }
    }
}

private struct LauncherPrimaryBackground<S: Shape>: ViewModifier {
    let shape: S
    let enabled: Bool
    let hovered: Bool
    let pressed: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.launcherCreamGlass(in: shape, hovered: hovered, pressed: pressed) } else { content.launcherGlass(in: shape) }
    }
}

package struct LauncherTextFieldStyle: TextFieldStyle {
    private let verticalInset: CGFloat   // 多行输入框：上下和左右留一样的边
    private let trailingInset: CGFloat   // 框里右边放了按钮（粘贴）：给它让出位置，字不压在按钮下
    package init(verticalInset: CGFloat = 0, trailingInset: CGFloat = 0) { self.verticalInset = verticalInset; self.trailingInset = trailingInset }
    package func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.textFieldStyle(.plain).padding(.vertical, verticalInset).padding(.trailing, trailingInset).modifier(LauncherFocusableField())
    }
}

package extension View {
    /// 输入框的提示字，直接接在输入框后面。系统的 prompt 会和毛玻璃底混色，弹出面板里会变成看不清的深色，所以自己画。
    /// `inset`：文字离框左边多远；没有外框的输入框传 0
    func launcherPrompt(_ text: String, shown: Bool, inset: CGFloat = LauncherTheme.Space.medium) -> some View {
        overlay(alignment: .leading) {
            if shown {
                Text(text).foregroundStyle(LauncherTheme.Colors.placeholder).lineLimit(1).padding(.horizontal, inset)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

private struct LauncherFocusableField: ViewModifier {
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.focused($focused).modifier(LauncherFieldChrome(focused: focused))
            .controllerTextField(radius: LauncherTheme.Metrics.controlRadius)
    }
}

private struct LauncherFieldChrome: ViewModifier {
    var focused = false
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, LauncherTheme.Space.medium)
            .frame(minHeight: LauncherTheme.Metrics.controlHeight)
            .background(LauncherTheme.Colors.control, in: RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius)
                .strokeBorder(focused ? LauncherTheme.Colors.focus : LauncherTheme.Colors.border, lineWidth: focused ? LauncherTheme.Focus.hoverWidth : 1))
            .opacity(enabled ? 1 : 0.55)
    }
}

package struct LauncherSearchField: View {
    let title: String
    private static let clearWidth: CGFloat = 24
    let clearTitle: String
    @Binding var text: String
    @FocusState private var focused: Bool
    package init(_ title: String, text: Binding<String>, clearTitle: String) {
        self.title = title; self._text = text; self.clearTitle = clearTitle
    }
    package var body: some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                .frame(width: LauncherTheme.Metrics.icon).accessibilityHidden(true)
            TextField("", text: $text)
                .launcherPrompt(title, shown: text.isEmpty, inset: 0)
                .textFieldStyle(.plain).focused($focused).accessibilityLabel(title).controllerTextField(radius: LauncherTheme.Metrics.controlRadius)
                // 焦点框圈整个外框：左边放大镜，右边留白，有清除钮再加它的位置
                .environment(\.padRingBox, PadRingBox(height: LauncherTheme.Metrics.controlHeight, leading: LauncherTheme.Space.medium + LauncherTheme.Metrics.icon + LauncherTheme.Space.small,
                                                      trailing: LauncherTheme.Space.medium + (text.isEmpty ? 0 : Self.clearWidth + LauncherTheme.Space.small)))
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: Self.clearWidth, height: 28).contentShape(Rectangle())
                }
                .controllerButtonStyle(.plain).controllerRingRadius(LauncherTheme.Radius.small).accessibilityLabel(clearTitle)
            }
        }
        .font(LauncherTheme.TypeStyle.detail).modifier(LauncherFieldChrome(focused: focused))
    }
}

package struct LauncherIconButtonStyle: ButtonStyle {
    package init(size: CGFloat = LauncherControl.height, cornerRadius: CGFloat = LauncherTheme.Metrics.controlRadius, lit: Bool = false) {
        self.size = size; self.cornerRadius = cornerRadius; self.lit = lit
    }
    package var size: CGFloat = LauncherControl.height
    package var cornerRadius: CGFloat = LauncherTheme.Metrics.controlRadius
    /// 它打开的浮层还开着：保持滑过的样子
    package var lit = false
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    private var hovered: Bool { over || lit }
    package func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label.font(.system(size: size < 32 ? 12 : 14, weight: .medium))
            .frame(width: size, height: size)
            .foregroundStyle(enabled ? Color.white.opacity(0.92) : .gray)
            .launcherGlass(configuration.isPressed ? LauncherTheme.Colors.active : hovered ? LauncherTheme.Colors.hover : LauncherTheme.Colors.control,
                           in: shape)
            .overlay(shape.strokeBorder(LauncherTheme.Colors.border))
            .launcherHoverEdge(shape, on: hovered && enabled)
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.45).onHover { over = $0 }
    }
}

/// 全站唯一的步骤样式：左边编号圆圈，一条细线连到下一步，右边是这一步的内容。引导页、表单、照着做的说明都用它
package struct LauncherStep<Content: View>: View {
    package enum State { case pending, current, done }
    let number: Int, state: State, last: Bool, gap: CGFloat
    let content: Content
    /// `gap`：到下一步的距离
    package init(_ number: Int, state: State = .current, last: Bool = false, gap: CGFloat = LauncherTheme.Space.xLarge, @ViewBuilder content: () -> Content) {
        self.number = number; self.state = state; self.last = last; self.gap = gap; self.content = content()
    }
    package var body: some View {
        HStack(alignment: .top, spacing: LauncherTheme.Space.medium) {
            ZStack {
                if state == .done {   // 做完的步骤，编号换成绿底的勾
                    Circle().fill(LauncherPalette.ready)
                    Image(systemName: "checkmark").font(.system(size: LauncherTheme.IconSize.small, weight: .bold)).foregroundStyle(LauncherPalette.background)
                } else {
                    Circle().fill(state == .current ? LauncherTheme.Colors.active : LauncherTheme.Colors.control)
                    Text(String(number)).font(LauncherTheme.TypeStyle.detailStrong).monospacedDigit()
                        .foregroundStyle(state == .pending ? LauncherTheme.Colors.secondary : LauncherTheme.Colors.text)
                }
            }
            .frame(width: LauncherTheme.Metrics.stepMark, height: LauncherTheme.Metrics.stepMark)
            .accessibilityHidden(true)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.bottom, last ? 0 : gap)
        .background(alignment: .topLeading) {
            if !last {
                Rectangle().fill(LauncherTheme.Colors.border).frame(width: 1).frame(maxHeight: .infinity)
                    .padding(.top, LauncherTheme.Metrics.stepMark + LauncherTheme.Space.xSmall).padding(.bottom, LauncherTheme.Space.xSmall)
                    .padding(.leading, LauncherTheme.Metrics.stepMark / 2 - 0.5)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// 一步一步往下填的表单里的一步：比选项大一级的标题，内容缩进到标题下面
package struct LauncherFormStep<Trailing: View, Content: View>: View {
    let number: Int, title: String, last: Bool
    let trailing: Trailing, content: Content
    /// title 带着编号写（「① 签名方式」「1  Signing」）：编号画成圆圈，文案不用改
    package init(_ title: String, last: Bool = false, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        number = title.first?.wholeNumberValue ?? 0
        self.title = number > 0 ? title.dropFirst().trimmingCharacters(in: .whitespaces) : title
        self.last = last; self.trailing = trailing(); self.content = content()
    }
    package var body: some View {
        LauncherStep(number, last: last) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                HStack(spacing: LauncherTheme.Space.medium) {
                    HStack(spacing: LauncherTheme.Space.info) {
                        Text(title).font(LauncherTheme.TypeStyle.card).accessibilityAddTraits(.isHeader)
                        trailing   // 标题旁的 ⓘ
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: LauncherTheme.Metrics.stepMark)
                content
            }
        }
    }
}
extension LauncherFormStep where Trailing == EmptyView {
    package init(_ title: String, last: Bool = false, @ViewBuilder content: () -> Content) { self.init(title, last: last, trailing: { EmptyView() }, content: content) }
}

/// 点开网页的文字链接。做成按钮（系统的 Link 手柄走不到、按 A 打不开），看起来还是一行带下划线的字
package struct LauncherWebLink: View {
    let title: String, url: URL, symbol: String?, font: Font
    @Environment(\.openURL) private var openURL
    package init(_ title: String, url: URL, symbol: String? = nil, font: Font = LauncherTheme.TypeStyle.captionStrong) {
        self.title = title; self.url = url; self.symbol = symbol; self.font = font
    }
    package var body: some View {
        Button { openURL(url) } label: {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.small, weight: .medium)) }
                Text(title).underline()
            }
            .font(font).contentShape(Rectangle())
        }
        .controllerButtonStyle(.plain).controllerRingRadius(LauncherTheme.Radius.small, outset: LauncherTheme.Space.xSmall).launcherHandCursor()   // 框和字隔开
        .accessibilityAddTraits(.isLink).accessibilityRemoveTraits(.isButton).launcherTooltip(url.absoluteString)
    }
}

/// 照着做的几步说明：一步一句话，折行的字对齐在圆圈右边
package struct LauncherGuideSteps: View {
    let texts: [String]
    let link: (step: Int, title: String, url: URL, id: String)?   // 某一步要点开的网页，跟着那一步写
    package init(_ texts: [String], link: (step: Int, title: String, url: URL, id: String)? = nil) { self.texts = texts; self.link = link }
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(texts.enumerated()), id: \.offset) { k, text in
                LauncherStep(k + 1, last: k == texts.count - 1, gap: LauncherTheme.Space.large) {
                    let parts = text.split(separator: "\n", maxSplits: 1).map(String.init)   // 「做什么」换行「怎么做」：第一行是标题
                    VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                        if parts.count > 1 { Text(parts[0]).font(LauncherTheme.TypeStyle.section).frame(minHeight: LauncherTheme.Metrics.stepMark) }
                        Text(parts.last ?? "").font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                            .frame(minHeight: parts.count > 1 ? 0 : LauncherTheme.Metrics.stepMark)
                        if let link, link.step == k + 1 {
                            LauncherWebLink(link.title, url: link.url, symbol: "arrow.up.right.square")
                                .padding(.top, LauncherTheme.Space.xSmall).controllerID(link.id)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// 手柄焦点框画在控件自己的边框上：各样式报自己的圆角
extension LauncherPrimaryButtonStyle: PadRingShaped {   // 奶油底：贴边的奶油框看不见，改外扩同心圆角
    package var padRingRadius: CGFloat { capsule ? .infinity : LauncherTheme.Metrics.controlRadius }
    package var padRingOutset: CGFloat { LauncherTheme.Focus.creamOutset }
}
extension LauncherIconButtonStyle: PadRingShaped { package var padRingRadius: CGFloat { cornerRadius } }
