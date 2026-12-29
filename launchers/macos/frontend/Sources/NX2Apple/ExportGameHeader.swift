// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 游戏包里有什么的小胶囊：出包页和任务页共用
struct GameChip: View {
    private let text: String, symbol: String, muted: Bool

    init(_ text: String, _ symbol: String, muted: Bool = false) { self.text = text; self.symbol = symbol; self.muted = muted }

    static func dlc(_ game: GameSummary, _ loc: Localizer) -> GameChip {
        GameChip(game.dlcCount > 0 ? String(format: loc.t("s2arm.export.dlc"), game.dlcCount) : loc.t("s2arm.export.noDlc"),
                 "puzzlepiece.extension", muted: game.dlcCount == 0)
    }

    var body: some View {
        Label(text, systemImage: symbol).font(LauncherTheme.TypeStyle.captionStrong).lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .foregroundStyle(muted ? Color.secondary : LauncherPalette.cream)
            .background((muted ? Color.white : LauncherPalette.cream).opacity(muted ? 0.06 : 0.10), in: Capsule(style: .circular))
    }
}

/// The setup and session pages share one cover, heading and package summary.
struct ExportGameHeader: View {
    @ObservedObject var model: S2ArmLauncherModel
    @ObservedObject var covers: CoverCache
    @EnvironmentObject private var loc: Localizer
    let game: GameSummary
    var editable = true

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .center, spacing: 24) {
                if editable {
                    Button { chooseCover(game) } label: { artwork.overlay(alignment: .bottomTrailing) { editBadge.padding(8) } }
                        .controllerButtonStyle(.plain).disabled(model.busy || model.customizing)
                        .launcherTooltip(loc.t("s2arm.custom.cover.help"))
                        .accessibilityLabel(loc.t("s2arm.custom.cover.help"))
                        .controllerID("export.cover")
                } else { artwork }
                VStack(alignment: .leading, spacing: 12) {
                    let version = String(format: loc.t("s2arm.export.version"), game.display.isEmpty ? (game.version("base") ?? "-") : game.display)
                    let subtitle = game.version("update") == nil && !game.id.isEmpty ? "\(version) · \(game.id)" : version
                    LauncherHeadingLine(spacing: editable ? LauncherTheme.Space.small : LauncherTheme.Space.xSmall) {
                        if editable {
                            ExportNameControl(name: game.name, custom: game.customName) { model.customize(game, name: $0) }
                                .id(game.id).disabled(model.busy || model.customizing)
                        } else {
                            Text(game.name).font(LauncherTheme.TypeStyle.hero)
                                .lineLimit(1).launcherTooltip(game.name)
                        }
                    } subtitle: {
                        Text(subtitle).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary)
                    }
                    if editable, game.customCover {
                        Button(loc.t("s2arm.custom.cover.reset")) { model.customize(game, coverPath: "") }
                            .controllerButtonStyle(.plain).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).underline()
                            .disabled(model.busy || model.customizing).accessibilityIdentifier("export.cover.reset")
                    }
                    if editable, model.customizing, let note = model.lockWaitNote {
                        Text(loc.backend(note)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
                    }
                    if editable, let failed = model.customizeError {
                        Text(loc.backend(failed)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).launcherWrap()
                    }
                    HStack(spacing: 6) {
                        if let v = game.version("base") { GameChip(String(format: loc.t("s2arm.export.base"), v), "shippingbox") }
                        if let v = game.version("update") { GameChip(String(format: loc.t("s2arm.export.update"), v), "arrow.up.doc") }
                        GameChip.dlc(game, loc)
                        if game.totalBytes > 0 {
                            GameChip(ByteCountFormatter.string(fromByteCount: game.totalBytes, countStyle: .file), "internaldrive", muted: true)
                        }
                    }
                    .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var artwork: some View {
        GameArtwork(covers: covers, cover: game.cover)
            .frame(width: 236, height: 236 / 1.8).clipShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Radius.control).strokeBorder(LauncherTheme.Colors.border))
            .launcherArtShadow()
    }

    private var editBadge: some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Radius.control, style: .continuous)
        return Image(systemName: "photo").font(.system(size: LauncherTheme.IconSize.button, weight: .medium)).foregroundStyle(LauncherPalette.cream)
            .frame(width: 28, height: 28).launcherGlass(in: shape).overlay(shape.strokeBorder(LauncherTheme.Colors.borderStrong))
    }

    private func chooseCover(_ game: GameSummary) {
        let panel = NSOpenPanel()
        panel.title = loc.t("s2arm.custom.cover.help")
        panel.allowedContentTypes = [.jpeg, .png]
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url else { return }
        model.customize(game, coverPath: url.path)
    }

}
