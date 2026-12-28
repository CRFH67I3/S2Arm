// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 「导出到文件夹」：玩家可以自己选放到哪。作业层照旧把成品写进游戏库，选过文件夹时再放一份过去（同一块 APFS 盘上是克隆，不另占空间）。
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

enum ExportFolder {
    private static let key = "S2AExportFolder"
    /// 上次选的文件夹；没选过、或那个文件夹现在不在（移动硬盘拔了）= nil，照旧放在游戏库里
    static var chosen: String? {
        get {
            guard let path = UserDefaults.standard.string(forKey: key), !path.isEmpty else { return nil }
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue ? path : nil
        }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    @MainActor static func pick(from current: String?, prompt: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = prompt
        if let current { panel.directoryURL = URL(fileURLWithPath: current, isDirectory: true) }
        guard LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url else { return nil }
        chosen = url.path
        return url.path
    }

    /// 把成品放进 folder：先写临时名再换上，失败不留半个文件；本来就在那里的跳过。→ 新位置（同顺序；不存在的来源略过）
    static func deliver(_ files: [String], to folder: String) throws -> [String] {
        let fm = FileManager.default, root = URL(fileURLWithPath: folder, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return try files.filter { !$0.isEmpty && fm.fileExists(atPath: $0) }.map { path in
            let from = URL(fileURLWithPath: path), to = root.appendingPathComponent(from.lastPathComponent)
            if from.resolvingSymlinksInPath() == to.resolvingSymlinksInPath() { return to.path }
            let part = root.appendingPathComponent(".partial-" + UUID().uuidString)
            defer { try? fm.removeItem(at: part) }
            try fm.copyItem(at: from, to: part)
            if fm.fileExists(atPath: to.path) { _ = try fm.replaceItemAt(to, withItemAt: part) } else { try fm.moveItem(at: part, to: to) }
            return to.path
        }
    }

    /// 后台放过去：没选文件夹、放不进去都不算导出失败（成品还在游戏库里），放不进去时给一句说明
    static func hand(_ files: [String], to folder: String?) async -> (moved: [String]?, note: String?) {
        guard let folder, !files.isEmpty else { return (nil, nil) }
        do { return (try await Task.detached(priority: .userInitiated) { try deliver(files, to: folder) }.value, nil) }
        catch {
            NSLog("S2Arm export folder: %@", String(describing: error))
            let home = ((files[0] as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
            return (nil, Localizer().t("exportsheet.folder.copyFailed").replacingOccurrences(of: "{0}", with: error.localizedDescription).replacingOccurrences(of: "{1}", with: home))
        }
    }
}

/// 导出类弹窗里的一项：左边勾选框，名字下面一行说明，右边放这一项自己的控件。勾选框对齐名字，控件对齐整行中线
struct ExportCheckRow<Note: View, Trailing: View>: View {
    let title: String
    let on: Bool
    var enabled = true
    /// 名字右边 ⓘ 里的补充说明
    var info: String? = nil
    let id: String
    let toggle: () -> Void
    @ViewBuilder let note: Note
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: LauncherTheme.Space.medium) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: LauncherTheme.Space.medium) {
                    LauncherCheckmark(on).frame(height: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        name.padding(.trailing, info == nil ? 0 : LauncherTheme.Space.info + 24)   // 留给 ⓘ
                        note.font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .controllerButtonStyle(.launcherSteady).controllerRingOnCheckmark(line: 20)   // 整行能点，框只圈勾选框
            .disabled(!enabled)
            .controllerID(id).accessibilityIdentifier(id).accessibilityLabel(title).accessibilityAddTraits(on ? .isSelected : [])
            .overlay(alignment: .topLeading) {   // 按钮里不能再放按钮：盖在上面，用同一行名字占位，ⓘ 就跟在名字后面
                if let info {
                    HStack(alignment: .top, spacing: LauncherTheme.Space.info) {
                        name.hidden()
                        LauncherInfoTip(text: info, id: id + ".info", content: LauncherTipContent(title: title, note: info)).frame(height: 20)
                    }
                    .padding(.leading, 16 + LauncherTheme.Space.medium)
                }
            }
            trailing
        }
        .padding(.vertical, LauncherTheme.Space.medium)
    }

    private var name: some View {
        Text(title).font(LauncherTheme.TypeStyle.section).foregroundStyle(LauncherTheme.Colors.text).frame(minHeight: 20).launcherWrap()
    }
}

/// 勾选项名字下面的状态：小图标 + 一句话，同手机页每款的状态
struct ExportStatusLine: View {
    let text: String, symbol: String, color: Color
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if !symbol.isEmpty { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).accessibilityHidden(true) }
            Text(text).launcherWrap()
        }
        .font(LauncherTheme.TypeStyle.captionStrong).foregroundStyle(color)
    }
}

/// 「导出到文件夹」那一项：名字、现在的路径、「选择…」。选好就勾上并记住
struct ExportFolderRow: View {
    @EnvironmentObject var loc: Localizer
    var titleKey = "exportsheet.folder"
    let on: Bool
    @Binding var folder: String?
    /// 没选过时放哪：作业层写成品的那个文件夹
    let home: String
    var info: String? = nil
    let id: String
    let set: (Bool) -> Void

    var body: some View {
        ExportCheckRow(title: loc.t(titleKey), on: on, info: info, id: id, toggle: { set(!on) }) {
            HStack(spacing: LauncherTheme.Space.xSmall) {
                if folder != nil { Text(loc.t("exportsheet.folder.copy")).lineLimit(1).fixedSize() }   // 选过文件夹才是另外复制一份
                ShortPath(ShortPath.parts(folder ?? home, cloud: loc.t("s2arm.path.icloud")))
            }
        } trailing: {
            Button(loc.t("exportsheet.folder.choose"), icon: "folder") {
                if let path = ExportFolder.pick(from: folder ?? home, prompt: loc.t("exportsheet.folder.panel")) { folder = path; set(true) }
            }
            .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID(id + ".choose")
        }
    }
}

/// 重新读一次设备列表：只有图标，悬停和手柄停上去时说明
struct ExportRefreshButton: View {
    let title: String
    let id: String
    var busy = false   // 正在读：图标换成转圈
    let action: () -> Void
    var body: some View {
        Button(action: action) { if busy { LauncherSpinner() } else { Image(systemName: "arrow.clockwise") } }
            .controllerButtonStyle(LauncherIconButtonStyle(size: 28)).controllerID(id).accessibilityLabel(title)
            .modifier(LauncherFocusTooltip(text: title, id: id))
    }
}
