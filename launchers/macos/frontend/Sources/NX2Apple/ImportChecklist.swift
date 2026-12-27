// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 添加游戏、放密钥共用的逐个文件清单：检查中写到哪一个，结束后写哪些有问题、是什么问题。
import NXCore
import NXLauncher
import NXModel
import S2ArmAppleAdapter
import SwiftUI

/// 清单里的一行。大小在建行时读一次，画的时候不碰磁盘
struct ImportCheck: Identifiable, Equatable {
    enum State { case waiting, checking, ready, failed, unprocessed }
    let id: String, path: String, fileName: String, size: String
    var state: State
    var code: String?, reason = "", diagnostic = ""

    init(waiting url: URL) {
        id = url.path; path = url.path; fileName = url.lastPathComponent; size = Self.size(url); state = .waiting
    }

    init(_ source: ImportSource) {
        id = source.id; path = source.path; fileName = source.fileName; size = Self.size(URL(fileURLWithPath: source.path))
        switch source.status {
        case .imported, .duplicate: state = .ready
        case .failed: state = .failed
        case .unprocessed: state = .unprocessed
        }
        code = source.code; reason = source.reason; diagnostic = source.diagnostic
    }

    private static func size(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return [url.pathExtension.uppercased(), bytes > 0 ? ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 是哪种错误（「密钥版本不足」「游戏文件不完整」…）
    @MainActor func problem(_ loc: Localizer) -> String {
        code.flatMap { BackendText.errorTitle($0, language: loc.lang.sharedCode) }
            ?? (reason.isEmpty ? BackendText.launcherText("welcome.sheet.result.unreadable", language: loc.lang.sharedCode) : LauncherCopy.note(loc.backend(reason)))
    }
}

struct ImportChecklist: View {
    let checks: [ImportCheck]
    let checking: Bool
    /// 没读的那几款是在等密钥
    let needsKeys: Bool
    /// `full` 露出 5 行，`short` 窗口矮时缩到至少 2 行，`flat` 全部排开、由外面整段滚
    enum Fit { case full, short, flat }
    let fit: Fit
    @EnvironmentObject private var loc: Localizer
    private static let row: CGFloat = 59, most = 5

    var body: some View {
        let list = LazyVStack(spacing: 0) {
            ForEach(checks) { check in
                row(check).frame(height: Self.row - 1).id(check.id)
                if check.id != checks.last?.id { CardDivider(full: true) }
            }
        }
        if fit == .flat {
            list
        } else {
            let full = CGFloat(min(checks.count, Self.most)) * Self.row
            let least = fit == .full ? full : min(full, Self.row * 2)
            ScrollViewReader { proxy in
                LauncherScroll { list.launcherScrollContent() }.launcherScrollGutter()
                    .frame(minHeight: least, idealHeight: least, maxHeight: full)
                    .onAppear { if let id = checks.first(where: { $0.state == .checking })?.id { proxy.scrollTo(id, anchor: .center) } }
                    .onChange(of: checks.first { $0.state == .checking }?.id) { id in
                        if let id { withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
                    }
            }
        }
    }

    private func row(_ check: ImportCheck) -> some View {
        let problem = check.state == .failed ? check.problem(loc) : ""
        let reason = check.state == .failed ? LauncherCopy.note(loc.backend(check.reason)) : ""
        let detail = reason.isEmpty || reason == problem ? check.size : reason
        return HStack(spacing: LauncherTheme.Space.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text(check.fileName).font(LauncherTheme.TypeStyle.section).lineLimit(1).truncationMode(.middle).help(check.fileName)
                Text(detail).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true).help(detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                switch check.state {
                case .ready: Label(loc.t("s2arm.import.ready"), systemImage: "checkmark").foregroundStyle(LauncherPalette.ready)
                case .failed: Label(problem, systemImage: "xmark").foregroundStyle(LauncherPalette.danger)
                case .checking:
                    HStack(spacing: 6) { LauncherSpinner(size: LauncherTheme.IconSize.button); Text(loc.t("s2arm.import.checking")).launcherProcessing() }
                case .waiting, .unprocessed:
                    if !checking, needsKeys {
                        Label(loc.t("s2arm.import.needsKeys"), systemImage: "key").foregroundStyle(LauncherPalette.warning)
                    } else {
                        Text(checking ? loc.t("s2arm.import.waiting") : BackendText.launcherText("welcome.sheet.result.unprocessed", language: loc.lang.sharedCode))
                            .foregroundStyle(LauncherTheme.Colors.tertiary)
                    }
                }
            }
            .labelStyle(LauncherLabelStyle(iconSize: LauncherTheme.IconSize.button, spacing: 6))
            .font(LauncherTheme.TypeStyle.detail).lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}
