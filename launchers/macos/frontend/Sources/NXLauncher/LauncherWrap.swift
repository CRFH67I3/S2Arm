// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI

/// 会换行的字：行数不变，每行尽量一样长，不让最后一行只剩一两个字。
/// 只有一行、带明确行数上限（会省略）的字不动
private struct LauncherWrapLayout: Layout {
    let least: CGFloat
    struct Cache { var width: CGFloat = -1, size: CGSize = .zero }
    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func fit(_ proposal: ProposedViewSize, _ text: LayoutSubview, _ cache: inout Cache) -> CGSize {
        guard let width = proposal.width, width.isFinite, width > 0 else { return text.sizeThatFits(proposal) }
        if cache.width == width { return cache.size }
        func size(_ w: CGFloat) -> CGSize { text.sizeThatFits(ProposedViewSize(width: w, height: nil)) }
        var best = size(width)
        // 半宽时行数一定变多；没变多就是只有一行，或到了行数上限
        let floor = max(width * 0.45, least)   // 太窄的栏不收：长词会被从中间拆开
        if width > floor, best.height > size(.infinity).height + 1, size(width * 0.45).height > best.height + 1 {
            var low = floor, high = width
            while high - low > 4 {
                let mid = (low + high) / 2, s = size(mid)
                if s.height <= best.height + 0.5 && s.width <= mid + 0.5 { high = mid; best = s } else { low = mid }
            }
            best.width = min(high, width)
        }
        cache.width = width; cache.size = best
        return best
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        subviews.first.map { fit(proposal, $0, &cache) } ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat? {
        subviews.first.map { $0.dimensions(in: ProposedViewSize(width: bounds.width, height: bounds.height))[guide] + bounds.minY }
    }
}

package extension View {
    /// `least`：最窄收到这么宽。会换行的说明、标题都用这个，代替 `.fixedSize(horizontal: false, vertical: true)`
    func launcherWrap(least: CGFloat = 160) -> some View { LauncherWrapLayout(least: least) { self }.fixedSize(horizontal: false, vertical: true) }
}
