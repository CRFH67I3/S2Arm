// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import NXLauncher

/// Native alerts and file panels keep AppKit's actions and key equivalents.
/// Add controller glyphs to those same buttons, without replacing the panel.
@MainActor final class LauncherPadNativeButtons {
    private struct Hint {
        weak var button: NSButton?
        let image: NSImage?
        let position: NSControl.ImagePosition
    }
    private var hints: [ObjectIdentifier: Hint] = [:]
    private weak var lastWindow: NSWindow?
    private var lastSymbols: [PadShortcut: String] = [:]

    private func controls(in window: NSWindow) -> [NSControl] {
        func collect(_ view: NSView) -> [NSControl] { (view as? NSControl).map { [$0] } ?? view.subviews.flatMap(collect) }
        return window.contentView.map(collect)?.filter { !$0.isHiddenOrHasHiddenAncestor } ?? []
    }
    /// 按下去就执行的按钮；勾选框和下拉选单也是 NSButton，不算
    private func isPush(_ control: NSControl) -> Bool {
        guard let button = control as? NSButton, !(button is NSPopUpButton) else { return false }
        return !button.title.isEmpty && button.frame.width > 30 && button.accessibilityRole() != .checkBox && button.accessibilityRole() != .radioButton
    }
    /// 每颗按钮固定对应手柄上的一个键：确认 A、取消 B，其余依次 X、Y。
    /// 有删除这类按钮的提示框：取消照样标 B，按 A 也是取消；删除那颗是 X，要特意去按
    func buttons(in window: NSWindow) -> [(PadShortcut, NSButton)] {
        guard let content = window.contentView else { return [] }
        let all = controls(in: window).filter(isPush).compactMap { $0 as? NSButton }, panel = window is NSSavePanel
        func place(_ button: NSButton) -> CGRect { button.convert(button.bounds, to: nil) }
        let cancel = all.first { $0.keyEquivalent == "\u{1b}" }
        // 没有默认按钮时，主要的那颗在最右边，竖排时在最上面
        let main = all.filter { $0 !== cancel }.max { a, b in
            abs(place(a).midY - place(b).midY) > 4 ? place(a).midY < place(b).midY : place(a).midX < place(b).midX
        }
        guard let primary = all.contains(where: \.hasDestructiveAction) ? cancel ?? all.first(where: { !$0.hasDestructiveAction })
            : all.first(where: { $0.keyEquivalent == "\r" || $0.cell === window.defaultButtonCell }) ?? (panel ? nil : main) else { return [] }
        var result: [(PadShortcut, NSButton)] = [(.rightTrigger, primary)]
        if let cancel { result.append((.back, cancel)) }
        let baseline = primary.convert(primary.bounds, to: content).midY
        // 访达面板里只算和确认钮同一排的；提示框的按钮可能竖着排，全部都算
        let rest = all.filter { candidate in
            !result.contains { $0.1 === candidate } && (!panel || abs(candidate.convert(candidate.bounds, to: content).midY - baseline) < 24)
        }.sorted { abs(place($0).midY - place($1).midY) > 4 ? place($0).midY > place($1).midY : place($0).minX < place($1).minX }
        for (shortcut, button) in zip([PadShortcut.secondary, .tertiary], rest) { result.append((shortcut, button)) }
        return result
    }
    /// 窗口里能操作的只有这几颗标着键的按钮
    func coversEverything(in window: NSWindow) -> Bool {
        let marked = buttons(in: window).map(\.1)
        return !marked.isEmpty && controls(in: window).allSatisfy { control in
            marked.contains { $0 === control } || control is NSImageView || control is NSScroller || (control as? NSTextField)?.isEditable == false
                || (control as? NSButton)?.title.isEmpty == true
        }
    }
    func update(in window: NSWindow, presentation: PadPresentation) {
        guard presentation.connected else { restore(); return }
        guard lastWindow !== window || lastSymbols != presentation.symbols else { return }
        let found = buttons(in: window)
        if !found.isEmpty { lastWindow = window; lastSymbols = presentation.symbols }   // 按钮还没排出来：下次再看
        hints = hints.filter { $0.value.button != nil }
        for (shortcut, button) in found {
            let key = ObjectIdentifier(button)
            if hints[key] == nil { hints[key] = Hint(button: button, image: button.image, position: button.imagePosition) }
            let symbol = presentation.symbols[shortcut.displayed] ?? shortcut.displayed.symbol   // 确认键一律显示 A（单只 Joy-Con 没有 ZR）
            let image = glyph(symbol)
            if button.image !== image {
                button.image = image
                button.imagePosition = .imageLeading
            }
        }
    }
    /// 图示的名字全程序只能登记一次，所以同一个键共用一张
    private static var glyphs: [String: NSImage] = [:]
    private func glyph(_ symbol: String) -> NSImage? {
        if let known = Self.glyphs[symbol] { return known }
        let image = PadKeyArt.image(symbol)
        image?.setName(symbol)
        Self.glyphs[symbol] = image
        return image
    }
    func restore() {
        for hint in hints.values {
            hint.button?.image = hint.image; hint.button?.imagePosition = hint.position
        }
        hints.removeAll()
        lastWindow = nil; lastSymbols = [:]
    }
}
