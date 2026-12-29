// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import NXLauncher
import LauncherPadBridge

/// Controller text entry stays inside the app and writes through the same public
/// accessibility setter as native text entry. Cancel preserves the original text.
@MainActor final class LauncherPadKeyboard: NSObject, ObservableObject, NSWindowDelegate {
    @Published var value: String
    @Published var uppercase = false
    @Published var symbols = false
    static let height: CGFloat = 410
    let panel: NSPanel
    private let applyValue: (String) -> Void
    private let onClose: () -> Void
    private weak var owner: NSWindow?
    private weak var navigation: LauncherPadNavigation?
    private let previousFocus: String?
    let label: String
    let hint: String
    let secure: Bool
    private var closed = false

    convenience init(element: Any, owner: NSWindow, navigation: LauncherPadNavigation) {
        self.init(value: S2ALauncherAX.value(element) as? String ?? "", label: S2ALauncherAX.label(element) ?? "", owner: owner, navigation: navigation, protected: S2ALauncherAX.secure(element),
                  apply: { S2ALauncherAX.setValue($0, element: element) })
    }
    init(value: String, label: String, hint: String = "", owner: NSWindow, navigation: LauncherPadNavigation, protected: Bool = false, onClose: @escaping () -> Void = {}, apply: @escaping (String) -> Void) {
        self.applyValue = apply; self.owner = owner; self.navigation = navigation
        self.onClose = onClose
        previousFocus = navigation.focusedID
        self.value = value; self.label = label; self.hint = hint
        secure = protected || label.localizedCaseInsensitiveContains("password") || label.contains("密码")
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: LauncherTheme.Metrics.settingsWidth, height: Self.height), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.title = navigation.text("home.keyboard.title")
        panel.appearance = NSAppearance(named: .darkAqua)
        // 单独一个窗口，弹窗的底在这里不生效：窗口透明，毛玻璃由内容铺到标题栏下面（同关于窗口）
        panel.titlebarAppearsTransparent = true; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.contentView = NSHostingView(rootView: LauncherPadKeyboardView(keyboard: self).environment(\.padControls, navigation))
        panel.delegate = self
    }
    func t(_ id: String) -> String { navigation?.text(id) ?? id }
    func show() {
        guard let owner else { return }
        let frame = owner.frame
        panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2))
        LauncherWindowPresenter.current.attach(panel, owner)
        LauncherWindowPresenter.current.makeKeyAndOrderFront(panel)
        navigation?.focus("pad.key.q")
    }
    func close(apply: Bool) {
        guard !closed else { return }; closed = true
        if apply { applyValue(value) }
        if let owner { LauncherWindowPresenter.current.detach(panel, owner) }
        panel.delegate = nil; LauncherWindowPresenter.current.orderOut(panel); panel.contentView = nil; panel.close()
        if let owner { LauncherWindowPresenter.current.makeKeyAndOrderFront(owner) }
        let navigation = navigation
        navigation?.keyboard = nil
        if let previousFocus { navigation?.focus(previousFocus) }
        onClose()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { close(apply: false); return false }
    func handle(_ action: LauncherPadAction) -> Bool {
        switch action {
        case .back: close(apply: false); return true
        case .submit, .menu, .search: close(apply: true); return true   // 合成的一对一代拆开用时没有 ZR 也没有 SR，用 + / −
        case .pageUp: value = ""; return true
        case .filter: if !value.isEmpty { value.removeLast() }; return true
        case .details: value.append(" "); return true
        case .previousGroup, .nextGroup:   // 单只 Joy-Con 没有 ZL / ZR：SL 清空、SR 完成（合成的那对是 L / R 清空）；别的手柄按肩键不动
            switch (action, navigation?.presentation.symbols[.leftTrigger]) {
            case (.nextGroup, "sl.rectangle.roundedtop"): close(apply: true)
            case (_, "sl.rectangle.roundedtop"), (_, "l.rectangle.roundedtop"), (_, "r.rectangle.roundedtop"): value = ""
            default: return false
            }
            return true
        default: return false
        }
    }
}

private struct LauncherPadKeyboardView: View {
    @ObservedObject var keyboard: LauncherPadKeyboard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var rows: [String] {
        keyboard.symbols ? ["1234567890", "!@#$%^&*()", "-_=+[]{}<>", "/\\|:;\"'`~", ",.?"]
            : ["1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm-_", "@./:!?+=()"]
    }
    var body: some View {
        VStack(spacing: 12) {
            Text(keyboard.label.isEmpty ? keyboard.t("home.keyboard.title") : keyboard.label)
                .font(LauncherTheme.TypeStyle.section).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                // 句尾的空格换成不断行空格，光标才会跟着往右走；太长时留住正在打的那一头
                Text(keyboard.secure ? String(repeating: "•", count: keyboard.value.count) : keyboard.value.replacingOccurrences(of: " ", with: "\u{00A0}"))
                    .font(LauncherTheme.TypeStyle.panelTitle).lineLimit(1).truncationMode(.head)
                PadCaret(value: keyboard.value, still: reduceMotion).frame(width: 2, height: 20).padding(.leading, keyboard.value.isEmpty ? 0 : 2)
                if keyboard.value.isEmpty {
                    Text(keyboard.hint).font(LauncherTheme.TypeStyle.body).foregroundStyle(LauncherTheme.Colors.tertiary).lineLimit(1).padding(.leading, 4)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading).padding(12)
            .background(LauncherTheme.Colors.control, in: RoundedRectangle(cornerRadius: LauncherTheme.Radius.control)).accessibilityHidden(true)
            VStack(spacing: 8) {
                ForEach(rows, id: \.self) { row in
                    HStack(spacing: 8) {
                        ForEach(Array(row), id: \.self) { char in
                            let value = keyboard.uppercase ? String(char).uppercased() : String(char)
                            Button { keyboard.value.append(value) } label: {
                                Text(value).font(LauncherTheme.TypeStyle.section).frame(width: 50, height: 33).contentShape(Rectangle())
                                    .background(LauncherTheme.Colors.hover, in: RoundedRectangle(cornerRadius: LauncherTheme.Radius.small))
                            }.controllerButtonStyle(.plain).controllerRingRadius(LauncherTheme.Radius.small).controllerID("pad.key." + String(char))
                        }
                    }.frame(maxWidth: .infinity)
                }
            }
            HStack(spacing: 8) {
                Button(keyboard.symbols ? "abc" : "#+=") { keyboard.symbols.toggle() }.controllerID("pad.keyboard.symbols")
                Button(keyboard.uppercase ? "abc" : "ABC") { keyboard.uppercase.toggle() }
                Button(keyboard.t("home.keyboard.space")) { keyboard.value.append(" ") }.controllerShortcut(.tertiary)
                Button("⌫") { if !keyboard.value.isEmpty { keyboard.value.removeLast() } }.controllerShortcut(.secondary)
                Button(keyboard.t("home.keyboard.clear")) { keyboard.value = "" }.controllerShortcut(.leftTrigger)
                Spacer(minLength: 4)
                Button(keyboard.t("home.keyboard.cancel")) { keyboard.close(apply: false) }
                    .controllerShortcut(.back)
                Button(keyboard.t("home.keyboard.done")) { keyboard.close(apply: true) }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger).controllerShowsTrigger()   // A 在这里是打字，标 A 会以为按 A 就完成
            }.controllerButtonStyle(LauncherSecondaryButtonStyle()).fixedSize(horizontal: true, vertical: false)
        }.padding(LauncherTheme.Space.section).launcherSheet(.settings, height: LauncherPadKeyboard.height).background(LauncherSheetGlass())
    }
}

/// 会闪的输入光标。闪烁是图层动画，由系统的画面合成去跑，不重算界面，也不占主线程；
/// 每打一个字先亮着、重新数（同原生输入框）。减弱动态效果时一直亮
private struct PadCaret: NSViewRepresentable {
    let value: String, still: Bool
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        guard view.value != value || view.still != still else { return }
        view.value = value; view.still = still; view.blink()
    }
    final class Host: NSView {
        var value: String?, still = false
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor(LauncherTheme.Colors.text).cgColor; layer?.cornerRadius = 1
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); blink() }   // 离开窗口时系统会拿掉动画
        func blink() {
            layer?.removeAnimation(forKey: "blink")
            guard !still, window != nil else { return }
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.values = [1, 1, 0, 0, 1]; blink.keyTimes = [0, 0.5, 0.6, 0.9, 1]
            blink.duration = 1.1; blink.repeatCount = .infinity
            layer?.add(blink, forKey: "blink")
        }
    }
}
