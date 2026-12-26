// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import SwiftUI

/// 几组设置排在一起：组名放左栏、设置放右栏，横线只画在组与组之间。里面放 CardGroup，组的排法由这里决定。
/// 右栏不到 520 就不要用（680 宽的弹窗右栏 494 是例外），改成组名放在上面的 CardGroup
package struct LauncherGroups<Content: View>: View {
    let label: CGFloat
    let gap: CGFloat
    let content: Content
    /// `gap`：组间那条线上下各留多少
    package init(label: CGFloat = LauncherTheme.Metrics.groupLabelWidth, gap: CGFloat = LauncherTheme.Space.medium, @ViewBuilder _ content: () -> Content) {
        self.label = label; self.gap = gap; self.content = content()
    }
    package var body: some View {
        _VariadicView.Tree(LauncherGroupsRoot(gap: gap)) { content }.environment(\.launcherGroupLabelWidth, label)
    }
}

private struct LauncherGroupsRoot: _VariadicView_MultiViewRoot {
    let gap: CGFloat
    func body(children: _VariadicView.Children) -> some View {
        let first = children.first?.id
        VStack(alignment: .leading, spacing: gap) {
            ForEach(children) { child in
                if child.id != first { Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1).accessibilityHidden(true) }
                child
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 组名和右栏第一行的行名对齐同一条中线
private enum LauncherGroupLineID: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { min(context.height, 22) / 2 }
    static func _combineExplicit(childValue: CGFloat, _ n: Int, into parentValue: inout CGFloat?) {   // 一组有好几行，只认最上面那行
        parentValue = min(parentValue ?? childValue, childValue)
    }
}

extension VerticalAlignment { static let launcherGroupLine = VerticalAlignment(LauncherGroupLineID.self) }

package extension View {
    /// 右栏第一行不是 CardRow 时，标在它的标题上：左栏的组名和它同一条中线
    func launcherGroupLine() -> some View { alignmentGuide(.launcherGroupLine) { $0[VerticalAlignment.center] - ($0[.lastTextBaseline] - $0[.firstTextBaseline]) / 2 } }   // 折成两行时认第一行
}

private struct LauncherGroupLabelWidthKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
private struct LauncherPlainRowsKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// 在 LauncherGroups 里：左栏多宽。没有左栏时是 nil
    package var launcherGroupLabelWidth: CGFloat? {
        get { self[LauncherGroupLabelWidthKey.self] }
        set { self[LauncherGroupLabelWidthKey.self] = newValue }
    }
    /// 整组的行都只有名称、没有说明：行名不加重，粗体只留给组名
    package var launcherPlainRows: Bool {
        get { self[LauncherPlainRowsKey.self] }
        set { self[LauncherPlainRowsKey.self] = newValue }
    }
}

/// 组名：全站同一级（16 Bold）
package struct LauncherGroupTitle: View {
    let text: String
    let accessory: AnyView?
    package init(_ text: String, accessory: AnyView? = nil) { self.text = text; self.accessory = accessory }
    @Environment(\.launcherGroupLabelWidth) private var column

    /// 左栏里最长的一个词放不下时缩小字号，不把一个词从中间拆开（西文的长词）
    private var font: Font {
        guard let column, let face = Typography.manropeFont(size: 16, weight: .bold) else { return LauncherTheme.TypeStyle.card }
        let room = column - (accessory == nil ? 0 : LauncherTheme.Space.section) - 1
        let longest = text.split(whereSeparator: { $0.isWhitespace }).filter { $0.allSatisfy { $0.isASCII || $0.isLetter && $0.utf8.count < 3 } }.map { word -> CGFloat in
            CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: String(word), attributes: [.font: face])), nil, nil, nil))
        }.max() ?? 0
        return longest <= room ? LauncherTheme.TypeStyle.card : longest * 14 / 16 <= room ? LauncherTheme.TypeStyle.section : LauncherTheme.TypeStyle.captionStrong
    }

    package var body: some View {
        HStack(alignment: .launcherGroupLine, spacing: LauncherTheme.Space.info) {
            Text(text).font(font).foregroundStyle(LauncherTheme.Colors.text)
                .launcherWrap(least: text.contains(" ") ? 160 : 0)   // 日文没有空格，哪里都能断：平均分行，不剩一个字
                .accessibilityAddTraits(.isHeader).launcherGroupLine()
            accessory
        }
    }
}
