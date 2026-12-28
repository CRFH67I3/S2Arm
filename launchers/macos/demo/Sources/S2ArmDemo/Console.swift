// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
@testable import NXCore
@testable import NX2AppleUI

/// 控制台：点一个场景，主窗口就直接开到那一页
struct Console: View {
    static let width: CGFloat = 320
    @ObservedObject var stage = Stage.shared
    @State private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            TextField("搜索场景", text: $search).textFieldStyle(.roundedBorder).padding(12)
            ScrollViewReader { scroll in
                List {
                    ForEach(Scenarios.groups) { g in
                        let items = g.items.filter { search.isEmpty || ($0.title + $0.id + $0.figma + g.id).localizedCaseInsensitiveContains(search) }
                        if !items.isEmpty { Section(g.id) { ForEach(items) { row($0).id($0.id) } } }
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: stage.current?.id) { _, id in if let id { withAnimation { scroll.scrollTo(id) } } }
            }
            Divider()
            controls.padding(12)
        }
        .frame(minWidth: Self.width, minHeight: 560)
    }

    private func row(_ s: Scenario) -> some View {
        let on = stage.current?.id == s.id
        return Button { stage.open(s) } label: {
            HStack {
                Text(s.title).fontWeight(on ? .semibold : .regular)
                Spacer(minLength: 8)
                Text(s.figma).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2).contentShape(Rectangle())
        }
        .buttonStyle(.plain).listRowBackground(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor.opacity(0.3) : .clear))
        .accessibilityIdentifier("demo." + s.id)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !stage.problem.isEmpty { Text(stage.problem).foregroundStyle(.orange).font(.callout) }
            HStack {
                Button("重来") { stage.reopen() }.disabled(stage.current == nil)
                Button("继续跑") { stage.resume() }.disabled(!stage.holding).keyboardShortcut("r", modifiers: [.command])
                Spacer()
                Button("模拟手柄") { ControllerSimulatorPanel.show() }
            }
            Picker("速度", selection: $stage.speed) { ForEach(Stage.Speed.allCases, id: \.self) { Text($0.title) } }.pickerStyle(.segmented)
            Picker("窗口", selection: $stage.size) { ForEach(Stage.WindowSize.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented)
            Picker("语言", selection: $stage.language) {
                ForEach(Lang.all, id: \.code) { Text($0.name).tag($0.code) }
            }
            HStack(spacing: 14) {
                device("iPhone", on: stage.runner?.scene.phones.contains { $0["device"] as? String == "D1" } ?? false) { d, on in d.phones.removeAll { $0["device"] as? String == "D1" }; if on { d.phones.insert(DemoLibrary.phone(), at: 0) } }
                device("iPad", on: stage.runner?.scene.phones.contains { $0["device"] as? String == "D2" } ?? false) { d, on in d.phones.removeAll { $0["device"] as? String == "D2" }; if on { d.phones.append(DemoLibrary.pad()) } }
                device("Android", on: stage.runner?.scene.android ?? false) { d, on in d.android = on }
            }
            Text("账号、密码、验证码和选文件都会自动带入假数据，不要输入真的。").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func device(_ name: String, on: Bool, _ set: @escaping (inout DemoScene, Bool) -> Void) -> some View {
        Toggle(name, isOn: Binding(get: { on }, set: { v in stage.change { set(&$0, v) } })).toggleStyle(.checkbox)
    }
}
