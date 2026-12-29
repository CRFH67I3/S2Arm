// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI

/// 选了某一项才出现的一块：从上往下展开、同时淡入，收起反着来；开着「减弱动态效果」时直接换。
/// 只有这一块在动，下面的内容跟着它的高度平顺移动，不会各走各的
package struct LauncherReveal<Content: View>: View {
    let shown: Bool
    let content: Content
    /// 收起时先留着，等高度收完再拿掉
    @State private var kept = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static var duration: Double { 0.24 }
    package init(_ shown: Bool, @ViewBuilder content: () -> Content) { self.shown = shown; self.content = content() }
    package var body: some View {
        let still = reduceMotion || LauncherMotion.still
        VStack(alignment: .leading, spacing: 0) {
            if shown || kept && !still { content.allowsHitTesting(shown).accessibilityHidden(!shown) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)   // 宽度一直是整行，只有高度在变
        .modifier(RevealModifier(shown: shown ? 1 : 0))
        .animation(still ? nil : .easeInOut(duration: Self.duration), value: shown)
        .task(id: shown) {
            if !shown { try? await Task.sleep(for: .seconds(Self.duration)) }
            if !Task.isCancelled { kept = shown }
        }
    }
}

private struct RevealModifier: ViewModifier {
    let shown: CGFloat
    func body(content: Content) -> some View {
        RevealLayout(shown: shown) { content }.clipShape(RevealClip(shown: shown)).opacity(shown)
    }
}

/// 高度占内容的几成
private struct RevealLayout: Layout {
    var shown: CGFloat
    var animatableData: CGFloat { get { shown } set { shown = newValue } }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = natural(proposal.width, subviews)
        return CGSize(width: size.width, height: size.height * min(1, max(0, shown)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: natural(bounds.width, subviews).height))
    }
    private func natural(_ width: CGFloat?, _ subviews: Subviews) -> CGSize { subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero }
}

/// 只在展开、收起的途中裁掉还没露出来的部分；停下后不裁，按钮的焦点框和提示照常伸出去
private struct RevealClip: Shape {
    var shown: CGFloat
    var animatableData: CGFloat { get { shown } set { shown = newValue } }
    func path(in rect: CGRect) -> Path { Path(shown < 1 ? rect : rect.insetBy(dx: -4000, dy: -4000)) }
}
