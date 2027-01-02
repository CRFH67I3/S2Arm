// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI

/// 诊断码、Team ID 这类从别处复制来的代码：输入框里靠右一颗「粘贴」，没有底色和边框；只用手柄也能填，换掉原来的字
package struct LauncherPasteField<Field: View>: View {
    @Binding var text: String
    let title: String, id: String
    let field: Field
    package init(_ title: String, text: Binding<String>, id: String, @ViewBuilder field: () -> Field) {
        self.title = title; _text = text; self.id = id; self.field = field()
    }
    package var body: some View {
        field.textFieldStyle(LauncherTextFieldStyle(trailingInset: LauncherTheme.Space.section))
            .overlay(alignment: .trailing) {
                Button {
                    guard let pasted = NSPasteboard.general.string(forType: .string), !pasted.isEmpty else { return }
                    text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                } label: {
                    Image(systemName: "doc.on.clipboard").font(.system(size: LauncherTheme.IconSize.button))
                        .foregroundStyle(LauncherTheme.Colors.secondary)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .controllerButtonStyle(.plain).controllerRingRadius(LauncherTheme.Radius.small).controllerID(id)
                .launcherTooltip(title).accessibilityLabel(title)
                .padding(.trailing, LauncherTheme.Space.xSmall)
            }
    }
}
