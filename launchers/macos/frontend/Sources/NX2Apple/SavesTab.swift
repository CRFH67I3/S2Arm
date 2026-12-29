// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 储存空间的「存档」分页：最上面 iCloud 同步，中间每台一列（只看、备份、删除），下面固定一区恢复。
//   只有中间的清单滚动。状态都在 SaveDesk 里，这里只画。
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct SavesTab: View {
    @ObservedObject var model: S2ArmLauncherModel
    @ObservedObject var desk: SaveDesk
    @EnvironmentObject var loc: Localizer
    @Environment(\.padControls) private var padControls
    /// 去设置里的 iCloud 同步那一列；关掉设置后回到这一页
    let openSettings: () -> Void

    @State private var open: Set<String> = [SaveDesk.mac]
    /// 展开「再显示几份」的那几台
    @State private var full: Set<String> = []
    @State private var asking: Ask?
    @State private var dropping = false

    static let backupType = UTType(exportedAs: "org.s2arm.save-backup", conformingTo: .zip)
    /// 份数多时先显示几份
    static let few = 5


    /// 清单上的一份备份，这台 Mac 的和设备的同一个样子
    struct Row: Identifiable, Equatable {
        struct ID: Hashable { let mac: Bool, backup: String }
        let id: ID
        let at: Date, bytes: Int64
        let tag: String
    }
    struct Ask: Identifiable {
        let id = UUID()
        let row: Row, place: String
        /// 删掉以后导航停在哪
        let next: String
    }

    private var game: GameSummary? { model.games.first { $0.id == desk.gameID } }
    private func t(_ id: String) -> String { BackendText.launcherText(id, language: loc.lang.sharedCode) }
    private func fill(_ key: String, _ words: String...) -> String {
        words.enumerated().reduce(loc.t(key)) { $0.replacingOccurrences(of: "{\($1.offset)}", with: $1.element) }
    }

    var body: some View {
        GeometryReader { area in
            if area.size.height > 400 {
                VStack(spacing: 0) {
                    cloud; LauncherSheetRule(); heading
                    LauncherScroll { list.padding(.horizontal, LauncherTheme.Space.page).padding(.bottom, LauncherTheme.Space.large) }
                    LauncherSheetRule(); restore
                }
            } else {   // 窗口很矮：固定的几区会把清单挤没，整页一起滚
                LauncherScroll { VStack(spacing: 0) { cloud; LauncherSheetRule(); heading; list.padding(.horizontal, LauncherTheme.Space.page); LauncherSheetRule(); restore } }
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { providers in
            LauncherView.fileURLs(providers) { urls in if let url = urls.first { desk.take(url) } }
            return true
        }
        .sheet(item: $asking) { ask in
            SaveDeleteSheet(row: ask.row, place: ask.place) { yes in
                asking = nil
                guard yes else { return }
                desk.delete(ask.row.id.backup, mac: ask.row.id.mac)
                if let pad = padControls as? LauncherPadNavigation, pad.visible { pad.focus(ask.next) }
            }
            .environmentObject(loc)
        }
        .sheet(isPresented: Binding(get: { desk.restore != nil }, set: { if !$0 { desk.finish() } })) {
            SaveRestoreSheet(desk: desk, game: game?.name ?? "", lockWait: lockWait).environmentObject(loc)
        }
        .sheet(item: $desk.choice, onDismiss: { desk.afterChoosing() }) { SaveChooseSheet(desk: desk, choice: $0).environmentObject(loc) }
        .task { await desk.open() }
        .task { await model.loadPhoneOverview(probe: true) }
        .onDisappear { desk.close() }
        .accessibilityElement(children: .contain).accessibilityIdentifier("saves.tab")
    }

    // ---- iCloud 同步 ----

    private var cloud: some View {
        HStack(spacing: 0) {
            Image(systemName: "icloud").font(.system(size: LauncherTheme.IconSize.button, weight: .medium)).frame(width: 20).padding(.trailing, LauncherTheme.Space.small).accessibilityHidden(true)
            Text(loc.t("save.cloud.title")).font(LauncherTheme.TypeStyle.section).lineLimit(1).fixedSize()
            LauncherInfoTip(text: loc.t("save.cloud.info"), id: "saves.cloud.info").padding(.leading, LauncherTheme.Space.info)
            let line = cloudLine
            Text(line.text).font(LauncherTheme.TypeStyle.caption).foregroundStyle(line.color).lineLimit(1).truncationMode(.tail).launcherTooltip(line.text)
                .padding(.leading, LauncherTheme.Space.small)
            Spacer(minLength: LauncherTheme.Space.small)
            if model.cloudFolder == nil {
                Button(loc.t("save.cloud.set"), icon: "gearshape", action: openSettings).controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerID("saves.cloud.settings")
            } else {
                Button(loc.t(line.button), icon: line.symbol) { sync() }.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).disabled(syncing || model.busy)
                    .controllerID("saves.cloud.sync")
                SaveRowIcon(symbol: "gearshape", title: loc.t("save.cloud.settings"), id: "saves.cloud.settings", action: openSettings).padding(.leading, LauncherTheme.Space.small)
            }
        }
        .padding(.horizontal, LauncherTheme.Space.page).frame(height: 48)
    }

    private var syncing: Bool { model.cloudSyncing }
    private var cloudLine: (text: String, color: Color, button: String, symbol: String) {
        let plain = LauncherTheme.Colors.secondary, sync = ("save.cloud.sync", "arrow.triangle.2.circlepath")
        guard model.cloudFolder != nil else { return (loc.t("save.cloud.off"), plain, sync.0, sync.1) }
        let r = model.cloudRecord(desk.gameID)
        if model.cloudConflict != nil || r.result == .conflict && !syncing { return (loc.t("s2arm.cloud.conflict.title"), LauncherPalette.warning, "save.cloud.choose", "record.circle") }
        if syncing, model.cloudGame == nil || model.cloudGame == desk.gameID { return (loc.t("save.cloud.running"), plain, sync.0, sync.1) }
        switch r.result {
        case .failed: return (LauncherCopy.note(r.why), LauncherPalette.danger, "fail.retry", "arrow.clockwise")
        case .unkept: return (LauncherCopy.note(r.why), LauncherPalette.danger, sync.0, sync.1)
        default: return (r.at.map { fill("save.cloud.last", loc.moment($0, inline: true)) } ?? loc.t("save.cloud.never"), plain, sync.0, sync.1)
        }
    }
    private func sync() { Task { _ = await model.cloudSyncNow(desk.gameID); await desk.load() } }

    // ---- 存档和备份 ----

    /// 这一页的存档作业（备份、恢复）正在等库锁：作业层原句；没在等 nil
    private var lockWait: String? {
        desk.backing.values.contains(where: \.live) || desk.restore?.live == true ? model.lockWaitNote : nil
    }

    /// 这些存档是谁的（本地玩家 #623 / 7b611a162d）：存档位置按玩家区分，备份与 iCloud 同步含所有玩家；悬停 / 读屏读整句
    private var playerName: String {
        let first = loc.t("s2arm.players.first")
        return S2ArmLauncherModel.playerStore(firstDefault: first).current.displayName(firstDefault: first)
    }
    private var player: some View {
        let name = playerName, note = fill("s2arm.players.saveNote", name)
        return HStack(spacing: 6) {
            Image(systemName: "person.crop.circle").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold))
            Text(name).font(LauncherTheme.TypeStyle.captionStrong).lineLimit(1).truncationMode(.tail)
        }
        .foregroundStyle(LauncherTheme.Colors.text).frame(height: 26).launcherTooltip(note)
        .accessibilityElement(children: .ignore).accessibilityLabel(note).accessibilityIdentifier("saves.player")
    }

    private var heading: some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Text(loc.t("save.list.title")).font(LauncherTheme.TypeStyle.card).lineLimit(1).fixedSize().accessibilityAddTraits(.isHeader)
            if let wait = lockWait {   // 备份 / 恢复在等库锁（51709c6d6d）：写作业层原句「在等「…」结束…」，拿到锁就收起
                Text(loc.backend(wait)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).truncationMode(.tail)
                    .padding(.leading, LauncherTheme.Space.xSmall).accessibilityIdentifier("saves.lockWait")
            } else {
                Text(loc.t("save.list.players")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).fixedSize().padding(.leading, LauncherTheme.Space.xSmall)
                let info = LauncherTipContent(title: loc.t("save.list.title"), note: loc.t("save.list.note") + "\n" + loc.t("save.phone.backup.note"))
                LauncherInfoTip(text: info.text, id: "saves.phone.backup.info", content: info, placement: .above)
            }
            Spacer(minLength: 0)
            player
        }
        .padding(.horizontal, LauncherTheme.Space.page).frame(height: 48)
    }

    private var devices: [SaveDevice] { desk.places }

    /// 有别的作业占着，或正在恢复、删除：不能动存档
    private var held: Bool { model.busy || desk.deleting || desk.restore?.live == true }

    private func rows(_ place: String) -> [Row] {
        if place == SaveDesk.mac {
            return desk.shelf?.backups.map { b in
                Row(id: .init(mac: true, backup: b.id), at: b.at, bytes: b.bytes,
                    tag: !b.readable ? loc.t("save.tag.damaged") : b.same ? loc.t("save.same") : b.before ? loc.t("save.tag.before") : b.twinAt.map(twin) ?? "")
            } ?? []
        }
        return desk.phoneBackups(place).map { b in Row(id: .init(mac: false, backup: b.id), at: b.at, bytes: b.bytes, tag: [b.before ? loc.t("save.tag.before") : b.twinAt.map(twin) ?? "", origin(b)].filter { !$0.isEmpty }.joined(separator: " · ")) }
    }
    /// 从这台上另一个 S2Arm 来的写明是哪一个
    private func origin(_ b: PhoneSaveInfo) -> String {
        guard desk.fromOther(b) else { return "" }
        let known = desk.phone(b.device)?.candidates.first { $0.bundleId.lowercased() == b.bundleId.lowercased() }?.source
        return loc.t("save.from." + (known ?? .init(bundleId: b.bundleId, mine: false)).rawValue)
    }
    /// 装着不止一个 S2Arm、选过了，或用的在 LiveContainer 里：现在用的是哪一个；别的情况为空
    private func using(_ device: String) -> String {
        guard let phone = desk.phone(device), phone.candidates.count > 1 || desk.inLiveContainer(device), !phone.needsChoice, let source = S2ArmLauncherModel.source(of: phone) else { return "" }
        return loc.t(S2ArmLauncherModel.installedKey(source, mode: S2ArmLauncherModel.signMode(phone)))
    }
    private func twin(_ at: Date) -> String { fill("save.twin", loc.moment(at, inline: true)) }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            notes
            if let why = desk.problem, desk.shelf == nil { note(LauncherCopy.note(why), LauncherPalette.danger) }
            place(SaveDesk.mac, name: loc.t("s2arm.cloud.conflict.local"), device: nil)
            ForEach(devices) { d in LauncherSheetRule(); place(d.id, name: d.name, device: d) }
        }
    }

    /// 平常没有；放进存档位置的没读进来、上次没做完的恢复、还没用上的存档
    @ViewBuilder private var notes: some View {
        if let game, let why = model.saveFolderProblem(game) { note(LauncherCopy.note(t("save.folder.problem").replacingOccurrences(of: "{0}", with: why)), LauncherPalette.danger) }
        if let game, model.saveSwapFailed(game) { note(loc.t("save.folder.noBackup"), LauncherPalette.danger) }
        if desk.recovered { note(LauncherCopy.note(t("save.recovered")), LauncherPalette.warning) }
        if !desk.recoveryFailed.isEmpty {
            HStack {
                note(LauncherCopy.note(t("save.recoveryFailed")), LauncherPalette.danger)
                Button(t("save.reveal"), icon: "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: desk.recoveryFailed)]) }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerID("saves.recovery")
            }
        }
        if desk.shelf?.current == nil, let n = desk.shelf?.pendingFiles {
            HStack {
                note(LauncherCopy.note(t("save.pending").replacingOccurrences(of: "{0}", with: "\(n)")), LauncherPalette.warning)
                Button(t("save.pendingDiscard"), icon: "trash") { desk.discardPending() }.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).disabled(held).controllerID("saves.pending")
            }
        }
        if let why = desk.deleteProblem { note(why, LauncherPalette.danger) }
    }
    private func note(_ text: String, _ color: Color) -> some View {
        Text(text).font(LauncherTheme.TypeStyle.caption).foregroundStyle(color).launcherWrap().frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, LauncherTheme.Space.xSmall)
    }

    @ViewBuilder private func place(_ id: String, name: String, device: SaveDevice?) -> some View {
        let rows = rows(id), shown = open.contains(id) && !rows.isEmpty
        SavePlaceRow(id: id, symbol: desk.symbol(id), name: name, tag: tag(device), subtitle: subtitle(id, rows), open: rows.isEmpty ? nil : shown,
                     info: desk.inLiveContainer(id) ? liveContainer(id) : device?.online == false ? fill("save.place.offline.info", desk.symbol(id) == "ipad" ? "iPad" : "iPhone") : nil,
                     toggle: { withAnimation(.easeInOut(duration: 0.18)) { if shown { open.remove(id) } else { open.insert(id) } } }) {
            actions(id, name: name, device: device)
        }
        .controllerRowLead("saves.place." + id)
        if shown {
            VStack(spacing: 0) {
                if id == SaveDesk.mac, let now = desk.shelf?.current {
                    currentRow(now)
                    Color.clear.frame(height: 6)
                }
                let visible = id != SaveDesk.mac || full.contains(id) ? rows : Array(rows.prefix(Self.few))
                ForEach(visible) { row in
                    let source: SaveSource = row.id.mac ? .mac(row.id.backup) : .phone(row.id.backup)
                    SaveBackupRow(row: row, title: loc.moment(row.at), canPick: desk.canPickBackup(source), canDelete: !held,
                                  navigation: padControls as? LauncherPadNavigation, pick: { desk.pick(source) },
                                  delete: { ask(row, in: visible, place: id, name: name) })
                }
                if visible.count < rows.count {
                    Button { _ = withAnimation(.easeInOut(duration: 0.18)) { full.insert(id) } } label: {
                        HStack(spacing: LauncherTheme.Space.small) {
                            Text(fill("save.more", "\(rows.count - visible.count)")).font(LauncherTheme.TypeStyle.detail)
                            Image(systemName: "chevron.down").font(.system(size: LauncherTheme.IconSize.tiny, weight: .semibold))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(LauncherTheme.Colors.secondary).padding(.leading, LauncherTheme.Space.section).modifier(SaveRowBox(height: SaveBackupRow.height, hoverable: true))
                    }
                    .controllerButtonStyle(.launcherSteady).controllerRingRadius(LauncherTheme.Focus.rowRadius).controllerID("saves.more")
                }
            }
            .padding(.bottom, LauncherTheme.Space.small)
        }
    }

    private func currentRow(_ now: SaveShelf.Current) -> some View {
        HStack(spacing: 0) {
            Image(systemName: "checkmark").font(.system(size: LauncherTheme.IconSize.small, weight: .bold)).foregroundStyle(LauncherPalette.ready).frame(width: 24).padding(.leading, LauncherTheme.Space.xLarge).accessibilityHidden(true)
            Text(loc.t("save.now")).font(LauncherTheme.TypeStyle.detailStrong).padding(.leading, LauncherTheme.Space.small)
            LauncherInfoTip(text: loc.t("save.folder.info.lines"), id: "saves.now.info", content: LauncherTipContent(title: loc.t("save.folder.info.title"), note: loc.t("save.folder.info.lines")))
                .padding(.leading, LauncherTheme.Space.info)
            Spacer(minLength: LauncherTheme.Space.small)
            Text(FreeSpaceView.size(now.bytes)).font(LauncherTheme.TypeStyle.caption).monospacedDigit().foregroundStyle(LauncherTheme.Colors.secondary)
        }
        .padding(.trailing, SaveBackupRow.sizeInset)
        .modifier(SaveRowBox(height: SaveBackupRow.height))
    }

    /// 用着 LiveContainer 里的：为什么不能备份，外面还有别的 S2Arm 时写去哪里换
    private func liveContainer(_ device: String) -> String {
        let other = desk.phone(device)?.candidates.contains { $0.source != .liveContainer } == true
        return loc.t("save.lc.info") + (other ? "\n" + loc.t("save.lc.other") : "")
    }

    private func tag(_ device: SaveDevice?) -> (String, Color)? {
        if let device, desk.inLiveContainer(device.id) { return (loc.t("save.lc.tag"), LauncherPalette.warning) }
        return device?.online.map { $0 ? (loc.t("save.place.online"), LauncherTheme.Colors.secondary) : (loc.t("save.place.offline"), LauncherPalette.warning) }
    }

    /// 备份进行到哪一步也写在这里
    private func subtitle(_ id: String, _ rows: [Row]) -> SaveSubtitle {
        let plain = LauncherTheme.Colors.secondary, warn = LauncherPalette.warning
        switch desk.backing[id] {
        case .running(let wait?): return SaveSubtitle(text: wait.reason == .unlock ? "save.back.wait.unlock" : "save.back.wait.reconnect", color: warn, until: wait.until)
        case .running(nil): return id == SaveDesk.mac ? SaveSubtitle(text: loc.t("save.run.backup"), color: plain, moving: true) : SaveSubtitle(text: loc.t("task.unlocked"), color: plain, symbol: "lock", moving: true)
        case .done(let added): return added ? SaveSubtitle(text: loc.t("save.original.kept"), color: LauncherPalette.ready) : SaveSubtitle(text: loc.t("save.back.same"), color: plain)
        case .some(.none): return SaveSubtitle(text: loc.t("save.empty"), color: plain)
        case .lost: return SaveSubtitle(text: loc.t("save.back.lost"), color: warn)
        case .failed(let why): return SaveSubtitle(text: why, color: LauncherPalette.danger)
        case nil: break
        }
        if let n = desk.unchosen(id) { return SaveSubtitle(text: fill("save.choose.first", "\(n)"), color: warn) }
        let using = using(id), lead = using.isEmpty ? "" : using + " · "
        guard let last = rows.first else {
            return SaveSubtitle(text: lead + loc.t(id == SaveDesk.mac && desk.shelf != nil && desk.shelf?.current == nil ? "save.empty" : "save.device.never"), color: plain)
        }
        let at = loc.moment(last.at, inline: true)
        if rows.count == 1 { return SaveSubtitle(text: lead + fill("save.place.count.one", "1", at), color: plain) }
        return SaveSubtitle(text: lead + fill(id != SaveDesk.mac && rows.count >= desk.phones.keep ? "save.place.recent" : "save.place.count", "\(rows.count)", at), color: plain)
    }

    @ViewBuilder private func actions(_ id: String, name: String, device: SaveDevice?) -> some View {
        let state = desk.backing[id], mac = id == SaveDesk.mac
        HStack(spacing: LauncherTheme.Space.small) {
            if mac || device.map(desk.reachable) == true {
                let failed: Bool = { if case .failed = state { return true }; return false }()
                Button(loc.t(state?.live == true ? "save.back.running" : failed ? "fail.retry" : "save.back"),
                       icon: state?.live == true ? "arrow.triangle.2.circlepath" : failed ? "arrow.clockwise" : "square.and.arrow.down") { desk.backUp(id) }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerID("saves.backup." + id).accessibilityLabel(loc.t("save.back") + " · " + name)
                    .modifier(LauncherFocusTooltip(text: loc.t("save.back.all"), id: "saves.backup." + id))
                    .disabled(held || state?.live == true || state == SaveDesk.Backing.none || !mac && model.phoneBusy || mac && desk.shelf?.current == nil)
            }
            SaveRowIcon(symbol: "folder", title: mac ? fill("save.reveal.mac", playerName) : loc.t("save.reveal.backups"), id: "saves.folder." + id) { reveal(id) }.disabled(mac ? game == nil : desk.phones.folder.isEmpty)
        }
    }

    private func reveal(_ id: String) {
        if id == SaveDesk.mac { if let game { model.revealSaves(game) } }
        else if !desk.phones.folder.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath: desk.phones.folder)) }
    }

    private func ask(_ row: Row, in rows: [Row], place: String, name: String) {
        guard let index = rows.firstIndex(of: row) else { return }
        let next = rows.dropFirst(index + 1).first ?? rows.prefix(index).last
        asking = Ask(row: row, place: name, next: next.map { SaveBackupRow.controlID($0.id) } ?? "saves.place." + place)
    }

    // ---- 恢复 ----

    private var restore: some View {
        HStack(alignment: .top, spacing: 0) {
            HStack(spacing: LauncherTheme.Space.info) {
                Text(loc.t("save.restore.title")).font(LauncherTheme.TypeStyle.card).lineLimit(1).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                LauncherInfoTip(text: loc.t("save.restore.info"), id: "saves.restore.info")
            }
            .frame(width: 120, height: 36, alignment: .leading)
            VStack(spacing: LauncherTheme.Space.small) {
                line("save.restore.pick") { sourceMenu }
                line("save.restore.to") { targetMenu }
                HStack(spacing: LauncherTheme.Space.medium) {
                    let hint = hint
                    Text(hint.text).font(LauncherTheme.TypeStyle.caption).foregroundStyle(hint.color).lineLimit(1).minimumScaleFactor(0.85).truncationMode(.tail).launcherTooltip(hint.text)
                        .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("saves.hint")
                    Button(loc.t("save.do.restore"), icon: "clock.arrow.circlepath") { desk.start(from: title(desk.source), to: name(desk.target)) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).fixedSize().disabled(!canRestore).controllerID("saves.restore")
                }
                .frame(height: 36)
            }
        }
        .padding(.horizontal, LauncherTheme.Space.page).padding(.vertical, LauncherTheme.Space.medium)
        .background(dropping ? LauncherTheme.Colors.hover : .clear)
    }

    private func line<Menu: View>(_ key: String, @ViewBuilder _ menu: () -> Menu) -> some View {
        HStack(spacing: LauncherTheme.Space.small) {
            Text(loc.t(key)).font(LauncherTheme.TypeStyle.section).lineLimit(1).minimumScaleFactor(0.85).frame(maxWidth: .infinity, alignment: .leading)
            menu().frame(width: 280)
        }
        .frame(height: 36)
    }

    private var canRestore: Bool {
        guard let source = desk.source, !held, !desk.checkingFile, !desk.backing.values.contains(where: \.live) else { return false }
        let device: Bool = { if case .deviceNow = source { return true }; return desk.target != SaveDesk.mac }()
        return desk.fits(source, desk.target) && !desk.pointless(source, desk.target) && !(device && model.phoneBusy)
    }

    private var hint: (text: String, color: Color) {
        let plain = LauncherTheme.Colors.secondary, warn = LauncherPalette.warning
        if let why = desk.fileProblem { return (why, LauncherPalette.danger) }
        guard let source = desk.source else { return (desk.shelf == nil || desk.hasBackups ? "" : loc.t("save.restore.empty"), plain) }
        if desk.pointless(source, desk.target) { return (loc.t("save.restore.another"), plain) }
        let c = desk.caution
        if c.version || c.older { return (loc.t(c.version && c.older ? "save.restore.both" : c.version ? "save.restore.version" : "save.restore.older"), warn) }
        if source == .file, desk.target == SaveDesk.mac, desk.file?.allPlayers == false {   // 别的工具导出的存档只有一位玩家的
            let first = loc.t("s2arm.players.first")
            return (fill("save.restore.warn.one", S2ArmLauncherModel.playerStore(firstDefault: first).current.displayName(firstDefault: first)), warn)
        }
        return (loc.t("save.restore.warn"), warn)
    }

    private func name(_ place: String) -> String { place == SaveDesk.mac ? loc.t("s2arm.cloud.conflict.local") : desk.device(place)?.name ?? desk.places.first { $0.id == place }?.name ?? "iPhone" }
    private func icon(_ place: String) -> AnyView { AnyView(Image(systemName: desk.symbol(place)).font(.system(size: LauncherTheme.IconSize.small, weight: .medium))) }

    /// 「这台 Mac　今天 13:05」：选单按钮上和恢复弹窗里都这样写
    private func title(_ source: SaveSource?) -> String {
        guard let source else { return loc.t("save.restore.placeholder") }
        let which: (String, String)
        switch source {
        case .macNow: which = (SaveDesk.mac, loc.t("save.now"))
        case .mac(let id): which = (SaveDesk.mac, desk.shelf?.backups.first { $0.id == id }.map { loc.moment($0.at) } ?? "")
        case .deviceNow(let id): which = (id, loc.t("save.now"))
        case .phone(let id):
            let b = desk.phones.backups.first { $0.id == id }
            which = (b?.device ?? "", b.map { loc.moment($0.at) } ?? "")
        case .file: return fileName
        }
        return name(which.0) + "  " + which.1
    }
    /// 自家备份不写扩展名（同访达）
    private var fileName: String { desk.file.map { $0.source.pathExtension == "s2asave" ? $0.source.deletingPathExtension().lastPathComponent : $0.source.lastPathComponent } ?? "" }

    private var sourceMenu: some View {
        var options: [(value: String, label: String)] = [], marks: [String: LauncherDropdownMark] = [:], off: Set<String> = []
        func add(_ s: SaveSource, _ label: String, _ trailing: String, place: String, disabled: Bool = false) {
            let first = marks.values.allSatisfy { $0.heading != name(place) } || !marks.keys.contains { menuPlace[$0] == place }
            options.append((s.value, label)); menuPlace[s.value] = place
            marks[s.value] = LauncherDropdownMark(heading: first ? name(place) : "", headingIcon: icon(place), trailing: trailing)
            if disabled { off.insert(s.value) }
        }
        var menuPlace: [String: String] = [:]
        if let now = desk.shelf?.current { add(.macNow, loc.t("save.now"), FreeSpaceView.size(now.bytes), place: SaveDesk.mac) }
        for b in desk.shelf?.backups ?? [] { add(.mac(b.id), loc.moment(b.at), b.readable ? FreeSpaceView.size(b.bytes) : loc.t("save.tag.damaged"), place: SaveDesk.mac, disabled: !desk.canPickBackup(.mac(b.id))) }
        for d in desk.places {
            if d.online == true, desk.reachable(d) { add(.deviceNow(d.id), loc.t("save.now"), loc.t("save.menu.read"), place: d.id) }
            for b in desk.phoneBackups(d.id) {
                let home = desk.canPickBackup(.phone(b.id))
                add(.phone(b.id), loc.moment(b.at), home ? FreeSpaceView.size(b.bytes) : loc.t("save.menu.own"), place: d.id, disabled: !home)
            }
        }
        if let file = desk.file {
            options.append((SaveSource.file.value, fileName))
            marks[SaveSource.file.value] = LauncherDropdownMark(heading: loc.t("save.menu.other"), headingIcon: AnyView(Image(systemName: "doc").font(.system(size: LauncherTheme.IconSize.small, weight: .medium))), trailing: FreeSpaceView.size(file.totalBytes))
        }
        options.append(("__file", loc.t("save.menu.other")))
        return LauncherDropdown(options: options, selection: desk.source?.value ?? "", label: loc.t("save.restore.pick"), title: title(desk.source), fill: true, disabledOptions: off, marks: marks, compact: true) { value in
            if value == "__file" { DispatchQueue.main.async { chooseFile() } } else if let s = SaveSource(value) { desk.pick(s) }
        }
        .disabled(desk.restore?.live == true).controllerID("saves.source")
    }

    private var targetMenu: some View {
        let devices = desk.devices
        var marks = [SaveDesk.mac: LauncherDropdownMark(icon: icon(SaveDesk.mac))], off: Set<String> = []
        for d in devices { marks[d.id] = LauncherDropdownMark(icon: icon(d.id), trailing: loc.t(d.online == false ? "save.place.offline" : d.hasGame ? "save.place.online" : "save.menu.noGame")) ; if !desk.reachable(d) { off.insert(d.id) } }
        for d in devices where desk.inLiveContainer(d.id) { marks[d.id]?.trailing = loc.t("save.lc.tag") }
        if let s = desk.source {   // 这份放不上去的那几台
            for id in [SaveDesk.mac] + devices.map(\.id) where !off.contains(id) && !desk.fits(s, id) { off.insert(id); marks[id]?.trailing = loc.t("save.menu.own") }
        }
        return LauncherDropdown(options: [(SaveDesk.mac, name(SaveDesk.mac))] + devices.map { ($0.id, [$0.name, using($0.id)].filter { !$0.isEmpty }.joined(separator: "  ")) }, selection: desk.target, label: loc.t("save.restore.to"), fill: true, disabledOptions: off, marks: marks, compact: true) { desk.aim($0) }
            .disabled(desk.restore?.live == true).controllerID("saves.target")
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = t("save.choosePanel")
        panel.message = fill("save.restore.accepts", "S2Arm、JKSV、Checkpoint、yuzu、Ryujinx".replacingOccurrences(of: "、", with: loc.t("s2arm.punct.list")))
        panel.allowedContentTypes = [Self.backupType, .zip, .folder]
        panel.canChooseFiles = true; panel.canChooseDirectories = true
        guard LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url else { return }
        desk.take(url)
    }
}

/// 副标的一行；`until`：文字里的 {0} 是倒数
struct SaveSubtitle: Equatable {
    var text: String, color: Color, symbol: String?, until: Date?, moving: Bool
    init(text: String, color: Color, symbol: String? = nil, until: Date? = nil, moving: Bool = false) { self.text = text; self.color = color; self.symbol = symbol; self.until = until; self.moving = moving }
}

/// 清单里一行的底：指到、停在这一行时垫一层，两边比文字宽 8
struct SaveRowBox: ViewModifier {
    let height: CGFloat
    var hoverable = false
    var lit = false
    /// 底往右多伸这么多：盖到叠在行尾的按钮后面
    var tail: CGFloat = 0
    @State private var over = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Focus.rowRadius, style: .continuous)
        content.frame(maxWidth: .infinity, alignment: .leading).frame(height: height).padding(.horizontal, LauncherTheme.Space.small)
            .background { shape.fill(lit || over && hoverable ? LauncherTheme.Colors.hover : .clear).padding(.trailing, -tail) }.contentShape(shape)
            .onHover { over = $0 }
            .padding(.horizontal, -LauncherTheme.Space.small)
    }
}

/// 行尾 24 见方的图标按钮（文件夹、设置、删除一份备份）
private struct SaveRowIcon: View {
    let symbol: String, title: String, id: String
    /// 危险色：平常淡一档，指到或导航停在上面才全亮、垫一层同色的底，框也是这个颜色
    var tint: Color? = nil
    /// false = 先不画出来，旁白和导航照样找得到
    var shown = true
    /// 导航停在上面
    @State private var focused = false
    @Environment(\.padControls) private var padControls
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.button, weight: .medium)).opacity(shown ? 1 : 0)
        }
        .controllerButtonStyle(SaveRowIconStyle(tint: tint, folder: symbol == "folder", lit: (over || focused) && enabled)).controllerID(id)
        .opacity(enabled ? 1 : 0.4).onHover { over = $0 }
        .launcherTooltip(title, placement: .above, shown: focused).accessibilityLabel(title)
        .background { if let navigation = padControls as? LauncherPadNavigation { LauncherFocusWatch(navigation: navigation, id: id, focused: $focused) } }
    }
}
private struct SaveRowIconStyle: ButtonStyle, PadRingShaped {
    let tint: Color?
    let folder: Bool
    let lit: Bool
    var padRingRadius: CGFloat { LauncherTheme.Radius.small }
    var padRingOutset: CGFloat { 2 }
    var padRingTint: Color? { tint }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(width: 24, height: 24)
            .foregroundStyle(tint.map { $0.opacity(lit ? 1 : 0.8) } ?? (lit ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary))
            .background {
                if lit, folder || tint != nil {
                    RoundedRectangle(cornerRadius: LauncherTheme.Radius.small, style: .continuous)
                        .fill(tint?.opacity(configuration.isPressed ? 0.3 : 0.18) ?? LauncherTheme.Colors.hover)
                }
            }
            .contentShape(Rectangle())
    }
}

/// 一台：整列点了展开、收合，右边的按钮叠在上面
private struct SavePlaceRow<Actions: View>: View {
    @EnvironmentObject var loc: Localizer
    let id: String, symbol: String, name: String
    let tag: (String, Color)?
    let subtitle: SaveSubtitle
    /// nil = 没有备份，不能展开
    let open: Bool?
    /// 标记后面的 ⓘ
    let info: String?
    let toggle: () -> Void
    @ViewBuilder let actions: Actions
    @State private var tail: CGFloat = 0
    private let gap = LauncherTheme.Space.small

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "chevron.right").font(.system(size: LauncherTheme.IconSize.tiny, weight: .semibold)).foregroundStyle(LauncherTheme.Colors.secondary)
                .allowsHitTesting(false).accessibilityHidden(true)
                .rotationEffect(.degrees(open == true ? 90 : 0)).opacity(open == nil ? 0 : 1).frame(width: 12).padding(.trailing, LauncherTheme.Space.small)
            Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.button, weight: .medium)).frame(width: 24).padding(.trailing, LauncherTheme.Space.small)
                .allowsHitTesting(false).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: LauncherTheme.Space.small) {
                    Text(name).font(LauncherTheme.TypeStyle.section).lineLimit(1).truncationMode(.tail).allowsHitTesting(false).accessibilityHidden(open != nil)
                    if let tag { Text(tag.0).font(LauncherTheme.TypeStyle.caption).foregroundStyle(tag.1).lineLimit(1).fixedSize().allowsHitTesting(false).accessibilityHidden(open != nil) }
                    if let info { LauncherInfoTip(text: info, id: "saves.offline." + id, placement: .above).frame(height: 20) }
                }
                line.allowsHitTesting(false).accessibilityHidden(open != nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 54)
        .background {
            if open != nil {
                Button(action: toggle) { Color.clear.modifier(SaveRowBox(height: 54, hoverable: true, tail: tail)) }
                    .controllerButtonStyle(.launcherSteady).controllerRingRadius(LauncherTheme.Focus.rowRadius)
                    .environment(\.padRingBox, PadRingBox(height: 54, leading: LauncherTheme.Space.small, trailing: LauncherTheme.Space.small + tail))
                    .controllerID("saves.place." + id).accessibilityLabel(name).accessibilityValue([tag?.0, spoken].compactMap { $0 }.joined(separator: loc.t("s2arm.punct.list")))
            }
        }
        .safeAreaInset(edge: .trailing, spacing: gap) { actions.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tail = $0 > 0 ? $0 + gap : 0 } }
    }

    @ViewBuilder private var line: some View {
        if subtitle.until != nil { TimelineView(.periodic(from: .now, by: 1)) { _ in words(spoken) } } else { words(spoken) }
    }
    private var spoken: String {
        guard let until = subtitle.until else { return subtitle.text }
        return loc.t(subtitle.text).replacingOccurrences(of: "{0}", with: TaskFigure.exact(max(0, until.timeIntervalSinceNow), loc))
    }
    private func words(_ text: String) -> some View {
        HStack(spacing: LauncherTheme.Space.xSmall) {
            if let symbol = subtitle.symbol { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.small, weight: .medium)) }
            Text(text).lineLimit(1).truncationMode(.tail).launcherProcessing(subtitle.moving, idle: subtitle.color)
        }
        .font(LauncherTheme.TypeStyle.caption).monospacedDigit().foregroundStyle(subtitle.color)
    }
}

/// 整列选为恢复来源，只有右侧的垃圾桶能删。
struct SaveBackupRow: View {
    static let height: CGFloat = 32
    static let sizeInset: CGFloat = 3
    static func controlID(_ id: SavesTab.Row.ID) -> String { "saves.row." + (id.mac ? "mac." : "phone.") + id.backup }
    @EnvironmentObject var loc: Localizer
    let row: SavesTab.Row
    let title: String
    let canPick: Bool, canDelete: Bool
    let navigation: LauncherPadNavigation?
    let pick: () -> Void, delete: () -> Void
    @State private var over = false
    @State private var focused = false
    @State private var trashFocused = false
    @FocusState private var key: Bool

    private var landed: Bool { over || focused || trashFocused || key }
    private var spoken: String { [title, row.tag].filter { !$0.isEmpty }.joined(separator: " · ") }

    var body: some View {
        let id = Self.controlID(row.id)
        Button(action: pick) { words.modifier(SaveRowBox(height: Self.height, lit: landed)) }
            .controllerButtonStyle(.launcherSteady).controllerRingRadius(LauncherTheme.Focus.rowRadius)
            .environment(\.padRingBox, PadRingBox(height: Self.height, leading: LauncherTheme.Space.small, trailing: LauncherTheme.Space.small))
            .controllerID(id).disabled(!canPick)
            .accessibilityLabel(spoken).accessibilityValue(FreeSpaceView.size(row.bytes))
            .overlay(alignment: .trailing) {
                if canDelete {
                    SaveRowIcon(symbol: "trash", title: loc.t("save.delete.short"), id: id + ".trash", tint: LauncherPalette.danger, shown: landed, action: delete)
                        .controllerRowLead(id).accessibilityLabel(loc.t("save.delete.short") + " · " + title)
                }
            }
            .focused($key).onHover { over = $0 }
            .background {
                if let navigation {
                    LauncherFocusWatch(navigation: navigation, id: id, focused: $focused)
                    LauncherFocusWatch(navigation: navigation, id: id + ".trash", focused: $trashFocused)
                }
            }
    }

    private var words: some View {
        HStack(spacing: 0) {
            Text(title).font(LauncherTheme.TypeStyle.detail).monospacedDigit().fixedSize()
            if !row.tag.isEmpty { Text(row.tag).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).truncationMode(.tail).padding(.leading, LauncherTheme.Space.medium) }
            Spacer(minLength: LauncherTheme.Space.small)
            Text(FreeSpaceView.size(row.bytes)).font(LauncherTheme.TypeStyle.caption).monospacedDigit().foregroundStyle(LauncherTheme.Colors.secondary).fixedSize()
                .opacity(landed && canDelete ? 0 : 1)
        }
        .padding(.leading, LauncherTheme.Space.page + LauncherTheme.Space.xLarge).padding(.trailing, Self.sizeInset)
    }
}

/// 删除前问一句：哪一台、哪一份、多大
struct SaveDeleteSheet: View {
    @EnvironmentObject var loc: Localizer
    let row: SavesTab.Row
    let place: String
    let done: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            Text(loc.t("save.delete.title.one")).font(LauncherTheme.TypeStyle.card).launcherWrap().accessibilityAddTraits(.isHeader)
            Text(loc.t("save.delete.about").replacingOccurrences(of: "{0}", with: place + " " + loc.moment(row.at)).replacingOccurrences(of: "{1}", with: FreeSpaceView.size(row.bytes)))
                .font(LauncherTheme.TypeStyle.detail).launcherWrap()
            Text(loc.t("s2arm.space.warn")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
            Spacer(minLength: 0)
            HStack(spacing: LauncherTheme.Space.medium) {
                Spacer()
                Button(BackendText.launcherText("save.cancel", language: loc.lang.sharedCode), icon: "xmark") { done(false) }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerID("saves.delete.cancel").controllerShortcut(.back).controllerPreferredFocus(true)
                Button(loc.t("save.delete.short"), icon: "trash") { done(true) }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger)).controllerID("saves.delete.confirm")
            }
        }
        .padding(LauncherTheme.Space.section)
        .launcherSheet(.confirm, height: nil, minHeight: 172)
        .accessibilityElement(children: .contain).accessibilityIdentifier("saves.delete.sheet")
    }
}

/// 装着不止一个 S2Arm、还没选：备份或恢复前先选一个，选好接着做
struct SaveChooseSheet: View {
    @ObservedObject var desk: SaveDesk
    let choice: SaveDesk.Choice
    @EnvironmentObject var loc: Localizer
    @State private var pick = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(loc.t("console.choose.name"), game: choice.name).launcherSheetHeader()
            LauncherSheetScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                    Text(loc.t("save.choose.note")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
                    ForEach(choice.candidates, id: \.bundleId) { app in
                        let inside = app.source == .liveContainer
                        SigningOption(selected: pick == app.bundleId, title: loc.t(S2ArmLauncherModel.installedKey(app.source, mode: S2ArmLauncherModel.signMode(desk.phone(choice.device)))),
                                      note: [S2ArmLauncherModel.gamesText(desk.choiceGames[app.bundleId.lowercased()], loc), inside ? loc.t("sign.app.noSaves") : ""].filter { !$0.isEmpty }.joined(separator: " · "),
                                      color: inside ? LauncherTheme.Colors.secondary.opacity(0.45) : nil, id: "saves.choose." + app.bundleId, strong: true) { pick = app.bundleId }
                            .disabled(inside).help(app.displayName ?? app.bundleId)
                    }
                }
                .disabled(desk.choosing)
            }
            LauncherSheetFooter {
                if let why = desk.choiceProblem { Text(why).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.danger).lineLimit(2).launcherTooltip(why) }
                Spacer(minLength: 0)
                Button(loc.t("sign.cancel"), icon: "xmark") { desk.cancelChoice() }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.back).controllerID("saves.choose.cancel").disabled(desk.choosing).fixedSize()
                go.keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger).controllerID("saves.choose.go").disabled(pick.isEmpty || desk.choosing).fixedSize()
            }
        }
        .launcherSheet(.small, height: 332)
        .interactiveDismissDisabled(desk.choosing)
        .accessibilityElement(children: .contain).accessibilityIdentifier("saves.choose.sheet")
    }

    /// 选了才变成主要按钮
    @ViewBuilder private var go: some View {
        let button = Button { desk.choose(pick) } label: {
            if desk.choosing { HStack(spacing: LauncherTheme.Space.small) { LauncherSpinner(); Text(loc.t("save.choose.saving")).launcherProcessing() } }
            else { Label(loc.t(choice.restoring ? "save.do.restore" : "save.choose.backup"), systemImage: choice.restoring ? "clock.arrow.circlepath" : "square.and.arrow.down") }
        }
        if pick.isEmpty || desk.choosing { button.controllerButtonStyle(LauncherSecondaryButtonStyle()) } else { button.controllerButtonStyle(LauncherPrimaryButtonStyle()) }
    }
}
