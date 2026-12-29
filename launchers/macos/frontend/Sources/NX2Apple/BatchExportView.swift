// S2Arm（不是上游文件）：批量出包/安装。左边选装到哪几台，右边列出整个游戏库、每款勾平台；按开始后在任务页看进度。
// 勾选规则在 BatchPicker.swift，出包的规则在 pack/jobs/batch.py。
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

struct BatchExportView: View {
    @ObservedObject var model: S2ArmLauncherModel
    @EnvironmentObject var loc: Localizer
    @ObservedObject var covers: CoverCache
    let uiLanguage: String
    @State private var tab = Tab.all
    @State private var search = ""

    private enum Tab: String, CaseIterable { case all, unpacked, packed, updates }
    private typealias Cells = [ExportPlatform: BatchCell]
    static let sideWidth: CGFloat = 272
    static let twoColumns: CGFloat = 1100

    var body: some View {
        let cells = model.batchCells(), rows = shown(cells)
        GeometryReader { area in
            let wide = area.size.width >= Self.twoColumns, columns = Columns(area.size.width)
            VStack(spacing: 0) {
                if wide {
                    VStack(alignment: .leading, spacing: LauncherTheme.Space.page) {
                        header
                        HStack(alignment: .top, spacing: 0) {
                            LauncherScroll { side(cells).padding(.vertical, LauncherTheme.Space.xSmall).launcherScrollContent() }.launcherScrollGutter().frame(width: Self.sideWidth)
                            Rectangle().fill(LauncherTheme.Colors.divider).frame(width: 1).frame(maxHeight: .infinity)
                                .padding(.horizontal, LauncherTheme.Space.page).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                                filters(cells)
                                VStack(spacing: 0) {
                                    CardDivider(always: true)
                                    tableHead(rows, cells, columns)
                                    CardDivider(always: true)
                                    LauncherScroll { list(rows, cells, columns).padding(.bottom, LauncherTheme.Space.section).launcherScrollContent() }.launcherScrollGutter()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.top, LauncherTheme.Space.page)
                } else {
                    LauncherScroll {
                        VStack(alignment: .leading, spacing: LauncherTheme.Space.page) {
                            header
                            side(cells)
                            filters(cells)
                            VStack(spacing: 0) {
                                CardDivider(always: true)
                                tableHead(rows, cells, columns)
                                CardDivider(always: true)
                                list(rows, cells, columns)
                            }
                        }
                        .padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.vertical, LauncherTheme.Space.page)
                    }
                }
                Rectangle().fill(LauncherTheme.Colors.border).frame(height: 1)
                footer(cells)
            }
        }
        .onChange(of: cells) { _ in model.seedBatch() }
        .onAppear { model.loadLocations() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.checkOriginals() }
        .onChange(of: model.locations) { _ in model.fillBatchLocation() }
        .onExitCommand { model.leaveBatch() }
        .accessibilityElement(children: .contain).accessibilityIdentifier("batch.page")
    }

    private func t(_ key: String, _ args: String...) -> String {
        args.enumerated().reduce(loc.t("batch." + key)) { $0.replacingOccurrences(of: "{\($1.offset)}", with: $1.element) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
            HStack(spacing: 0) {
                Text(loc.t("task.batch")).font(LauncherTheme.TypeStyle.hero).fixedSize().accessibilityAddTraits(.isHeader)
                Spacer(minLength: LauncherTheme.Space.large)
                OriginalsStatus(model: model)
            }
            Text(t("lead")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
        }
    }

    // ---- 左边：装到哪几台 ----

    private func side(_ cells: [String: Cells]) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            HStack {
                Text(t("to")).font(LauncherTheme.TypeStyle.section).accessibilityAddTraits(.isHeader)
                Spacer(minLength: LauncherTheme.Space.small)
                ExportRefreshButton(title: BackendText.launcherText("export.android.refresh", language: uiLanguage), id: "batch.refresh", busy: model.batchReading) {
                    Task { await model.refreshBatchPhones() }
                }
            }
            phonePicker
            tvPicker
            if model.androidEnabled { androidPicker }
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                deviceTitle("macbook", "Mac")
                Text(t("mac.note")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
            }
            .accessibilityElement(children: .combine)
            if let slack = model.locationSlackText(model.batchLocation, language: uiLanguage) {   // 存放位置那块盘的分配单元大 / 不是 APFS
                Label(slack, systemImage: "exclamationmark.triangle").font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning)
                    .launcherWrap().accessibilityIdentifier("batch.location.slack")
            }
            Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1).accessibilityHidden(true)
            rebuildSwitch
            Rectangle().fill(LauncherTheme.Colors.divider).frame(height: 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                legend("checkmark", LauncherPalette.ready, t("legend.installed"))
                legend("arrow.clockwise", LauncherPalette.warning, t("legend.update"))
                legend("shippingbox", LauncherPalette.warning, loc.t("home.hint.rebuild"))
            }
            .accessibilityElement(children: .combine)
        }
    }

    static func rebuildTip(_ loc: Localizer) -> LauncherTipContent {
        let t = { loc.t("batch.rebuild" + $0) }
        var tip = LauncherTipContent(title: t(""), foot: t(".foot"), rows: [(t(".off"), t(".off.note")), (t(".on"), t(".on.note"))])
        tip.footRule = false
        return tip
    }

    /// 整批一个：关着只重做建议的，开着勾选的全部重做
    private var rebuildSwitch: some View {
        let tip = Self.rebuildTip(loc)
        return HStack(spacing: LauncherTheme.Space.info) {
            Text(t("rebuild")).font(LauncherTheme.TypeStyle.section).launcherWrap()
            LauncherInfoTip(text: tip.text, id: "batch.rebuild.info", content: tip)
            Spacer(minLength: LauncherTheme.Space.small)
            Toggle("", isOn: $model.batchRebuild).toggleStyle(LauncherSwitchStyle()).labelsHidden()
                .controllerID("batch.rebuild").accessibilityIdentifier("batch.rebuild").accessibilityLabel(t("rebuild"))
        }
    }

    private func legend(_ symbol: String, _ color: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.small) {
            Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).foregroundStyle(color).frame(width: LauncherTheme.IconSize.row).accessibilityHidden(true)
            Text(text).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).launcherWrap()
        }
    }

    private func deviceTitle(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: LauncherTheme.Space.small) {
            PlatformMark(symbol: symbol, size: LauncherTheme.IconSize.button).frame(width: LauncherTheme.IconSize.row).accessibilityHidden(true)
            Text(title).font(LauncherTheme.TypeStyle.detailStrong)
        }
    }

    private var phonePicker: some View {
        picker(.ios, "iphone", "iPhone / iPad",
               (model.exportPhones ?? []).map { p in (p.device, (p.online ?? nil) == nil ? t("offline", p.name) : p.name) },
               model.batchPhoneTarget?.key, hint: t("connect.iphone")) { model.batchPhoneChoice = $0 }
    }
    private var tvPicker: some View {
        picker(.tvos, "appletv", "Apple TV", model.appleTVOptions(offline: loc.t("batch.offline")), model.batchTVTarget?.id, hint: t("connect.tv")) { model.batchTVChoice = $0 }
    }
    private var androidPicker: some View {
        picker(.android, "android", "Android",
               model.androidPhones.compactMap { d in
                   guard let serial = d["serial"] as? String else { return nil }
                   let name = S2ArmLauncherModel.androidPhoneName(d)
                   return (serial, S2ArmLauncherModel.androidUsable(d) ? name : loc.t("export.phone.unauthorized").replacingOccurrences(of: "{0}", with: name))
               }, model.androidPhone, hint: t("connect.android")) { model.androidPhoneChoice = $0 }
    }

    /// 一种设备：名字在上，下面一个占满的下拉。没有能选的也留着，选单里写怎么连上
    private func picker(_ p: ExportPlatform, _ symbol: String, _ title: String, _ devices: [(value: String, label: String)], _ selection: String?, hint: String,
                        choose: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            deviceTitle(symbol, title)
            LauncherDropdown(options: devices.isEmpty ? [("__skip", t("skip")), ("hint", t("connect"))] : devices + [("__skip", t("skip"))],
                             selection: selection ?? "__skip", label: title, fill: true, disabledOptions: devices.isEmpty ? ["hint"] : [],
                             details: devices.isEmpty ? ["__skip": t("skip.note"), "hint": hint] : [:]) { value in
                choose(value == "__skip" ? "" : value)
                model.seedBatch()
            }
            .controllerID("batch.device." + p.rawValue).accessibilityIdentifier("batch.device." + p.rawValue)
        }
    }

    // ---- 分页、搜寻 ----

    private func matches(_ tab: Tab, _ cells: Cells?) -> Bool {
        let all = cells.map { Array($0.values) } ?? []
        switch tab {
        case .all: return true
        case .unpacked: return !all.contains(where: \.packed)
        case .packed: return all.contains(where: \.packed)
        case .updates: return all.contains { $0.stale || $0.look == .update }
        }
    }

    private func shown(_ cells: [String: Cells]) -> [BatchRow] {
        let query = HomeLibraryState.searchKey(search)
        return model.batchDraft.filter { row in
            matches(tab, cells[row.id]) && (query.isEmpty || HomeLibraryState.searchKey(row.name).contains(query) || row.id.localizedCaseInsensitiveContains(search))
        }
    }

    private func filters(_ cells: [String: Cells]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: LauncherTheme.Space.section) { tabs(cells); Spacer(minLength: 0); searchField(280) }
            HStack(spacing: LauncherTheme.Space.section) { tabs(cells); Spacer(minLength: 0); searchField(LauncherControl.width) }
            VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) { tabs(cells); searchField(280) }
        }
    }

    private func tabs(_ cells: [String: Cells]) -> some View {
        LauncherTabs(options: Tab.allCases.map { ($0.rawValue, $0 == .updates ? loc.t("home.hint.update") : t("tab." + $0.rawValue)) }, selection: tab.rawValue, idPrefix: "batch.tab.",
                     symbols: ["all": "square.grid.2x2", "unpacked": "shippingbox", "packed": "checkmark.circle", "updates": "arrow.clockwise"],
                     counts: Dictionary(uniqueKeysWithValues: Tab.allCases.map { tab in (tab.rawValue, model.batchDraft.filter { matches(tab, cells[$0.id]) }.count) })) { tab = Tab(rawValue: $0) ?? .all }
            .fixedSize()
    }

    private func searchField(_ width: CGFloat) -> some View {
        HomeSearchControl(isExpanded: .constant(true), text: $search, width: width, fixed: true) { finished in
            model.gamepad.focus("home.search.field")
            model.gamepad.editText(value: search, label: loc.t("home.search.compact"), hint: loc.t("home.search"), onClose: finished) { search = $0 }
        }
    }

    // ---- 清单 ----

    /// 勾选框那几栏的宽：几栏等距，最后一栏右边不用留。平台名只写在表头，下面每一格和它左缘对齐
    struct Columns {
        var platforms: [ExportPlatform: CGFloat] = [.ios: 112, .tvos: 112, .android: 112, .mac: 84]
        /// 一般大小的窗口收窄，留给游戏名和状态
        init(_ width: CGFloat) {
            if width < BatchExportView.twoColumns + 240 { platforms = [.ios: 96, .tvos: 96, .android: 96, .mac: 60] }
        }
    }

    private func tableHead(_ rows: [BatchRow], _ cells: [String: Cells], _ columns: Columns) -> some View {
        let total = model.batchDraft.count
        return HStack(spacing: 0) {
            Text(rows.count == total ? t(total == 1 ? "count.one" : "count", "\(total)") : t("count.of", "\(rows.count)", "\(total)"))
                .font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).accessibilityIdentifier("batch.count")
            Spacer(minLength: LauncherTheme.Space.medium)
            ForEach(model.batchColumns) { p in
                let open = rows.filter { row in
                    guard !model.batchLocked(row.id), let c = cells[row.id]?[p], !c.busy, !row.stopped(c) else { return false }
                    return c.look != .installed || model.batchRebuild || row.picked.contains(p)   // 全部重做：已安装的也一起勾
                }
                let ready = open.isEmpty && rows.contains { row in !model.batchLocked(row.id) && cells[row.id]?[p].map { !$0.busy && $0.look == .installed } == true }
                headBox(Self.name(p), t("all", Self.name(p)), ready ? t("all.latest") : nil, id: p.rawValue, width: columns.platforms[p] ?? 0,
                        on: open.filter { $0.picked.contains(p) }.count, of: open.count) { on in edit(open) { $0.set(p, on, $1) } }
            }
        }
        .frame(minHeight: LauncherTheme.Metrics.controlHeight).padding(.bottom, LauncherTheme.Space.xSmall)
    }

    /// 只动看得到、能选的那几款
    private func edit(_ rows: [BatchRow], _ change: (inout BatchRow, Cells) -> Void) {
        let ids = Set(rows.map(\.id)), cells = model.batchCells()
        for i in model.batchDraft.indices where ids.contains(model.batchDraft[i].id) { change(&model.batchDraft[i], cells[model.batchDraft[i].id] ?? [:]) }
    }

    /// `ready` = 都是最新的，现在没有能勾的：不变淡，滑过时说怎样才能重做
    private func headBox(_ title: String, _ spoken: String, _ ready: String?, id: String, width: CGFloat, on: Int, of total: Int, set: @escaping (Bool) -> Void) -> some View {
        BatchBox(look: on == 0 ? .empty : on == total ? .on : .mixed, id: "batch.all." + id, spoken: spoken, tip: ready ?? spoken, disabled: total == 0, steady: true, action: { set(on != total) }) {
            Text(title).font(LauncherTheme.TypeStyle.detailStrong).foregroundStyle(LauncherTheme.Colors.text).lineLimit(1)
        }
        .frame(width: width, alignment: .leading)
    }

    @ViewBuilder private func list(_ rows: [BatchRow], _ cells: [String: Cells], _ columns: Columns) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(model.batchUnrecognized) { source in unrecognized(source); CardDivider(always: true) }
            if !model.batchUnrecognized.isEmpty { ReportHint().padding(.vertical, LauncherTheme.Space.small) }
            ForEach(rows) { row in
                gameRow(row, cells[row.id] ?? [:], columns)
                CardDivider(always: true)
            }
            if rows.isEmpty { empty }
        }
    }

    private var empty: some View {
        VStack(spacing: LauncherTheme.Space.medium) {
            Image(systemName: search.isEmpty ? "tray" : "magnifyingglass").font(.system(size: LauncherTheme.IconSize.large, weight: .light)).foregroundStyle(LauncherTheme.Colors.secondary).accessibilityHidden(true)
            Text(search.isEmpty ? t("empty." + tab.rawValue) : loc.t("home.search.none").replacingOccurrences(of: "{0}", with: search)).font(LauncherTheme.TypeStyle.panelTitle).multilineTextAlignment(.center)
            if !search.isEmpty {
                Button { search = "" } label: { Label(loc.t("home.search.clear"), systemImage: "xmark") }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("batch.search.clear")
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, LauncherTheme.Space.wide)
    }

    private func unrecognized(_ source: ImportSource) -> some View {
        let check = ImportCheck(source)
        return HStack(spacing: LauncherTheme.Space.large) {
            Image(systemName: "questionmark.square.dashed").font(.system(size: LauncherTheme.IconSize.status, weight: .light)).frame(width: 70, height: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(check.fileName).font(LauncherTheme.TypeStyle.section).lineLimit(1)
                Text(check.problem(loc)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).lineLimit(2)
            }
            Spacer(minLength: LauncherTheme.Space.medium)
            CopyErrorsButton(checks: [check], id: "batch.copyErrors." + source.id, size: .compact)
            CopyReportButton(model: model, gameID: nil, operations: nil, fallback: ImportSheet.errorText([check], loc: loc), size: .compact)
        }
        .frame(minHeight: Self.rowHeight)
    }

    static let rowHeight: CGFloat = 72

    private func gameRow(_ row: BatchRow, _ cells: Cells, _ columns: Columns) -> some View {
        let locked = model.batchLocked(row.id), note = status(row, cells), missing = originals(row, cells), away = note.text == missing?.text ? missing : nil
        return HStack(spacing: 0) {
            GameArtwork(covers: covers, cover: model.games.first(where: { $0.id == row.id })?.cover)
                .frame(width: 70, height: 40).clipShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.control)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                Text(row.name).font(LauncherTheme.TypeStyle.section).lineLimit(1).launcherTooltip(row.name)
                HStack(alignment: .firstTextBaseline, spacing: LauncherTheme.Space.info) {
                    if let symbol = note.symbol { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.tiny, weight: .semibold)).accessibilityHidden(true) }
                    (Text(note.text) + Text(away?.rest ?? "").foregroundColor(LauncherTheme.Colors.secondary)).font(LauncherTheme.TypeStyle.caption).lineLimit(2)
                }
                .foregroundStyle(note.color).launcherTooltip(note.text + (away?.rest ?? ""), content: away == nil ? nil : row.originals.tip(loc))
            }
            .padding(.horizontal, LauncherTheme.Space.large).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(model.batchColumns) { p in
                box(row, p, cells[p] ?? BatchCell(), locked).frame(width: columns.platforms[p] ?? 0, alignment: .leading)
            }
        }
        .frame(height: Self.rowHeight)
        .accessibilityElement(children: .contain)
    }

    private func box(_ row: BatchRow, _ p: ExportPlatform, _ c: BatchCell, _ locked: Bool) -> some View {
        let on = row.picked.contains(p), stopped = row.stopped(c)
        return BatchBox(look: c.busy || on ? .on : c.look == .installed ? .installed : .empty, mark: c.busy ? nil : c.stale ? "shippingbox" : c.look == .update ? "arrow.clockwise" : nil,
                        id: "batch.\(p.rawValue).\(row.id)", spoken: row.name + "，" + Self.name(p), tip: stopped ? row.originals.sentence(loc) : tip(row, p, c), disabled: locked || c.busy || stopped,
                        why: stopped ? row.originals.tip(loc) : nil,
                        action: { edit([row]) { $0.set(p, !on, $1) } }) { EmptyView() }
    }

    static func name(_ p: ExportPlatform) -> String {
        switch p {
        case .ios: return "iPhone"
        case .tvos: return "Apple TV"
        case .mac: return "Mac"
        case .android: return "Android"
        default: return p.rawValue   // 没开放的平台不进批量出包
        }
    }
    static func names(_ platforms: [ExportPlatform], _ loc: Localizer) -> String {
        BatchRow.platforms.filter(platforms.contains).map(name).joined(separator: loc.t("batch.list"))
    }
    private func device(_ p: ExportPlatform) -> String? {
        switch p {
        case .ios: return model.batchPhoneTarget?.name
        case .tvos: return model.batchTVTarget?.name
        case .android: return model.androidPhone.map { model.androidTaskDevice($0).name }
        default: return nil
        }
    }

    /// 这一格整句怎么说：悬停提示和旁白共用
    private func tip(_ row: BatchRow, _ p: ExportPlatform, _ c: BatchCell) -> String {
        if c.busy { return t("busy", Self.name(p)) }
        if p == .mac { return t(c.packed ? "tip.mac.ready" : "tip.mac") }
        if c.packed, !row.lacks {   // 勾了会重做的，不说成只安装
            if model.batchRebuild { return t("rebuild.tip") }
            if c.stale, !c.current { return t("stale", Self.name(p)) }
        }
        guard let device = device(p) else { return t(c.packed ? "tip.pick" : "tip.pack", Self.name(p)) }
        switch c.look {
        case .installed: return t("tip.latest", device)
        case .update: return t(c.stale && c.current ? "tip.stale" : "tip.old", device)
        case .fresh: return t(c.packed ? "tip.install" : "tip.packInstall", device)
        }
    }

    /// 原件不在：盘没接上，或盘在、文件被挪走了。rest 是后半句（还能装到哪些平台），颜色不同
    private func originals(_ row: BatchRow, _ cells: Cells) -> (text: String, rest: String)? {
        guard !row.originals.isEmpty else { return nil }
        let lost = row.originals.drives.isEmpty, installs = BatchRow.installs(cells)
        if let old = model.relink?.step.older[row.id.uppercased()] { return (loc.t("batch.originals.away"), loc.t("relink.older").replacingOccurrences(of: "{0}", with: old)) }
        guard !installs.isEmpty else { return (loc.t(lost ? "originals.moved" : "batch.originals.away"), "") }
        return (loc.t(lost ? "batch.originals.lost" : "batch.originals.away"), t("originals.installs", Self.names(installs, loc)))
    }

    /// 名字下面那一行：只写一件最要紧的
    private func status(_ row: BatchRow, _ cells: Cells) -> (symbol: String?, text: String, color: Color) {
        let warning = LauncherPalette.warning, plain = LauncherTheme.Colors.secondary
        let having = { (hit: (BatchCell) -> Bool) in Self.names(cells.filter { hit($0.value) }.map(\.key), loc) }
        if model.deleting(row.id) { return ("trash", t("deleting"), plain) }
        if model.playHolds(row.id) { return ("gamecontroller", t("playing"), plain) }
        let busy = having(\.busy)
        if !busy.isEmpty { return ("shippingbox", t("busy", busy), plain) }
        if let r = model.relink, r.running, r.step.found.contains(row.id.uppercased()) { return ("checkmark", loc.t("relink.rowFound"), LauncherPalette.ready) }
        if let away = originals(row, cells) { return ("exclamationmark.triangle", away.text, LauncherPalette.danger) }
        if let problem = row.problem { return ("exclamationmark.triangle", problem == "keys" ? BackendText.launcherText("batch.keys", language: uiLanguage) : loc.backend(problem), warning) }
        if let phone = model.phoneSession, model.phoneBusy, phone.gameID == row.id || phone.pushes.contains(where: { $0.id.uppercased() == row.id.uppercased() }) {
            return ("clock", t("wait", phone.device?.name ?? "iPhone"), plain)
        }
        // 新一代主机的程序号是 04 开头；免费团队签不了它要的权限
        if row.picked.contains(.tvos), model.batchTVFree, row.id.hasPrefix("04") { return ("exclamationmark.triangle", t("tv.paid"), warning) }
        let stale = having(\.stale)
        if !stale.isEmpty { return ("exclamationmark.triangle", t("stale", stale), warning) }
        let old = having { $0.look == .update }
        if !old.isEmpty { return ("exclamationmark.triangle", t("old", old), warning) }
        let packed = having(\.packed)
        return packed.isEmpty ? (nil, t("unpacked"), plain) : ("shippingbox", t("packed", packed), plain)
    }

    // ---- 底栏 ----

    private func footer(_ cells: [String: Cells]) -> some View {
        let work = model.batchDraft.filter { !model.batchLocked($0.id) }.map { $0.work(cells[$0.id] ?? [:], all: model.batchRebuild) }.filter { !$0.isEmpty }
        let sum = BatchWork.Kind.allCases.compactMap { kind in let n = work.filter { $0.kind == kind }.count; return n > 0 ? t("sum." + kind.rawValue, "\(n)") : nil }.joined(separator: " · ")
        return HStack(spacing: LauncherTheme.Space.section) {
            if let why = model.batchError.map(loc.backend) {
                BatchLocationButton(model: model, language: uiLanguage).frame(maxWidth: .infinity, alignment: .leading)
                Text(why).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).lineLimit(1).launcherTooltip(why).accessibilityIdentifier("batch.error")
            } else {
                BatchLocationButton(model: model, language: uiLanguage, sum: sum).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: LauncherTheme.Space.small) {
                Button { model.leaveBatch() } label: { Label(loc.t("s2arm.play.back"), systemImage: "square.grid.2x2") }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(prominent: true)).controllerID("batch.library").controllerShortcut(.back)
                Button { model.startBatch() } label: {
                    Label(work.isEmpty ? t("go.none") : t(work.count == 1 ? "go.one" : "go", "\(work.count)"), systemImage: "shippingbox.fill")
                }
                .controllerButtonStyle(LauncherPrimaryButtonStyle(prominent: true)).disabled(work.isEmpty || model.batchStarting)
                .keyboardShortcut(.defaultAction).controllerID("batch.start").controllerShortcut(.rightTrigger).launcherTooltip(sum)
            }
            .lineLimit(1).fixedSize()
        }
        .launcherPageFooter()
    }
}

/// 清单上的一格：框只圈方块，旁边可以跟一个黄色小图标；整格都点得到
private struct BatchBox<Title: View>: View {
    enum Look { case empty, on, mixed, installed }
    let look: Look
    var mark: String?
    let id: String
    let spoken: String
    let tip: String
    let disabled: Bool
    /// 停用时也照平常的颜色（表头）
    var steady = false
    /// 原件不在而停用：悬停提示换成找不到原件那张
    var why: LauncherTipContent?
    let action: () -> Void
    @ViewBuilder let title: Title
    @Environment(\.padControls) private var padControls
    @State private var hovered = false
    @State private var focused = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: LauncherTheme.Space.small) {
                face.padding(LauncherTheme.Focus.checkboxOutset)
                    .launcherHoverEdge(RoundedRectangle(cornerRadius: LauncherTheme.Focus.checkboxRadius + LauncherTheme.Focus.checkboxOutset, style: .continuous), on: hovered && !disabled)
                    .padding(-LauncherTheme.Focus.checkboxOutset)
                if let mark { Image(systemName: mark).font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).foregroundStyle(LauncherPalette.warning) }
                title
            }
            .frame(minWidth: 32, minHeight: 32, alignment: .leading).contentShape(Rectangle())
        }
        .controllerButtonStyle(LauncherSteadyButtonStyle(disabledOpacity: 1)).controllerRingOnCheckmark()
        .disabled(disabled).opacity(!disabled || steady || (why != nil && look == .installed) ? 1 : why != nil ? 0.35 : 0.225)   // 已安装的绿勾是现状，不变淡
        .onHover { hovered = $0 }
        .launcherTooltip(tip, placement: .above, shown: focused && (!tip.isEmpty || why != nil), content: why, delay: 0.5)
        .background { if !tip.isEmpty || why != nil, let navigation = padControls as? LauncherPadNavigation { TooltipFocusWatch(navigation: navigation, id: id, focused: $focused) } }
        .controllerID(id).accessibilityIdentifier(id)
        .accessibilityLabel(spoken).accessibilityValue(tip).accessibilityAddTraits(look == .on ? .isSelected : [])
    }

    /// 已安装的平时只有绿勾，指到时才出方块，表示点得动
    @ViewBuilder private var face: some View {
        if look == .installed {
            ZStack {
                if hovered, !disabled { LauncherCheckmark(false) }
                Image(systemName: "checkmark").font(.system(size: hovered && !disabled ? LauncherTheme.IconSize.tiny : LauncherTheme.IconSize.button, weight: .bold)).foregroundStyle(LauncherPalette.ready)
            }
            .frame(width: 16, height: 16)
        } else { LauncherCheckmark(look != .empty, mixed: look == .mixed) }
    }
}

/// 登记过的存放位置做成选单：名字 · 剩余空间，最后一项「选择其他文件夹…」
@MainActor struct StorageLocationMenu {
    let model: S2ArmLauncherModel
    let language: String
    let loc: Localizer
    let selection: String
    let choose: (String) -> Void
    private static let other = "__other__"
    func x(_ key: String) -> String { BackendText.launcherText("export.location." + key, language: language) }

    var options: [(value: String, label: String)] {
        var rows: [(value: String, label: String)] = model.locations.map { l in
            let name = S2ArmLauncherModel.locationName(path: l.path, volume: l.volume)
            guard l.connected else { return (l.path, loc.t("export.location.offlineDot").replacingOccurrences(of: "{0}", with: name)) }
            guard let free = l.freeBytes else { return (l.path, name) }
            return (l.path, x("free").replacingOccurrences(of: "{0}", with: name).replacingOccurrences(of: "{1}", with: ByteCountFormatter.string(fromByteCount: free, countStyle: .file)))
        }
        if !selection.isEmpty, !rows.contains(where: { $0.value == selection }) { rows.append((selection, (selection as NSString).abbreviatingWithTildeInPath)) }
        return rows + [(Self.other, x("other"))]
    }
    func pick(_ value: String) { if value == Self.other { browse() } else if !value.isEmpty { choose(value) } }

    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = x("choose")
        if !selection.isEmpty { panel.directoryURL = URL(fileURLWithPath: selection, isDirectory: true) }
        if LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url { choose(url.path); model.loadLocations(probe: url.path) }
    }
}

/// 批量页底栏左边：存放位置（没有外框，整段可点）和各做几款。放不下时先收掉剩余空间、缩路径、收掉名称，还不够再收掉款数（开始按钮的提示里还有）
private struct BatchLocationButton: View {
    @ObservedObject var model: S2ArmLauncherModel
    let language: String
    var sum = ""
    @EnvironmentObject var loc: Localizer
    @State private var hovered = false
    private enum PathRoom { case full, short, none }
    private static let leastPath: CGFloat = 120

    private var path: String { (model.batchLocation as NSString).abbreviatingWithTildeInPath }
    private var free: String? {
        guard let l = model.locations.first(where: { $0.path == model.batchLocation }) else { return nil }
        guard l.connected else { return loc.t("batch.location.offline") }
        return l.freeBytes.map { loc.t("batch.location.free").replacingOccurrences(of: "{0}", with: ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(title: true, path: .full, free: true, sum: true)
            line(title: true, path: .full, free: false, sum: true); line(title: true, path: .short, free: false, sum: true); line(title: false, path: .short, free: false, sum: true)
            line(title: true, path: .full, free: false, sum: false); line(title: true, path: .short, free: false, sum: false); line(title: false, path: .short, free: false, sum: false)
            line(title: false, path: .none, free: true, sum: false)
        }
    }

    private func line(title: Bool, path: PathRoom, free: Bool, sum shown: Bool) -> some View {
        HStack(spacing: 0) {
            button(title: title, path: path, free: free)
            Spacer(minLength: LauncherTheme.Space.large)
            if shown, !sum.isEmpty {
                Text(sum).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize().accessibilityIdentifier("batch.sum")
            }
        }
    }

    private func button(title: Bool, path room: PathRoom, free showsFree: Bool) -> some View {
        let menu = StorageLocationMenu(model: model, language: language, loc: loc, selection: model.batchLocation) { model.batchLocation = $0 }
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Focus.plainRadius, style: .continuous)
        return LauncherDropdown(options: menu.options, selection: model.batchLocation, label: menu.x("title") + "，" + path + (free.map { "，" + $0 } ?? ""), face: AnyView(
            HStack(spacing: LauncherTheme.Space.small) {
                Image(systemName: "internaldrive").font(.system(size: LauncherTheme.IconSize.button)).foregroundStyle(LauncherTheme.Colors.secondary)
                if title { Text(menu.x("title")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).fixedSize() }
                switch room {
                case .full: Text(path).font(LauncherTheme.TypeStyle.detailStrong).fixedSize()
                case .short: Text(path).font(LauncherTheme.TypeStyle.detailStrong).lineLimit(1).truncationMode(.middle).frame(minWidth: Self.leastPath, idealWidth: Self.leastPath)
                case .none: EmptyView()
                }
                if showsFree || room == .none, let free { Text(free).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).monospacedDigit().fixedSize() }
                Image(systemName: "chevron.down").font(.system(size: LauncherTheme.IconSize.tiny, weight: .semibold)).foregroundStyle(LauncherTheme.Colors.secondary)
            }
            .frame(height: 20)
            .padding(.horizontal, LauncherTheme.Focus.plainPaddingX).padding(.vertical, LauncherTheme.Focus.plainPaddingY)
            .launcherHoverEdge(shape, on: hovered)
            .padding(.horizontal, -LauncherTheme.Focus.plainPaddingX).padding(.vertical, -LauncherTheme.Focus.plainPaddingY)
        ), choose: menu.pick)
        .onHover { hovered = $0 }.launcherTooltip(path + (free.map { " · " + $0 } ?? ""))
        .controllerID("batch.location").accessibilityIdentifier("batch.location")
    }
}

/// 存放位置一行：登记过的位置（路径 · 剩余空间）成下拉，加一项「选择其他文件夹…」
struct StorageLocationRow: View {
    @ObservedObject var model: S2ArmLauncherModel
    let language: String
    let id: String
    let selection: String
    let choose: (String) -> Void
    @EnvironmentObject var loc: Localizer
    private var menu: StorageLocationMenu { StorageLocationMenu(model: model, language: language, loc: loc, selection: selection, choose: choose) }

    var body: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            HStack(spacing: 12) {
                LauncherRowIcon("externaldrive")
                Text(menu.x("title")).font(LauncherTheme.TypeStyle.section).fixedSize()
                Spacer(minLength: 12)
                ViewThatFits(in: .horizontal) { dropdown(fill: false); dropdown(fill: true) }   // 路径太长就占满剩下的宽度、从中间省略，不挤出窗口
            }
            if let slack = model.locationSlackText(selection, language: language) {   // #444：大分配单元 / 不是 APFS
                Label(slack, systemImage: "exclamationmark.triangle").font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning)
                    .launcherWrap().accessibilityIdentifier(id + ".slack")
            }
        }
    }

    private func dropdown(fill: Bool) -> some View {
        LauncherDropdown(options: menu.options, selection: selection, label: menu.x("title"), fill: fill, choose: menu.pick)
            .truncationMode(.middle).controllerID(id).accessibilityIdentifier(id)
    }
}

/// 推到哪台安卓手机（可选）：adb 列出的手机成下拉（androidDevices 作业），加一项「不传送」（只出文件）；没连时说不连也行。
///   批量出包、单款出包页、导出确认页、总控台共用。说明放在名称下面占满整行，不挤成右边一窄栏
struct AndroidPhoneRow: View {
    @ObservedObject var model: S2ArmLauncherModel
    let language: String
    let id: String
    var games = false   // 刷新时连已装游戏一起要（只总控台）
    var required = false   // 总控台那颗按钮要选了手机才能点
    @EnvironmentObject var loc: Localizer
    private func x(_ key: String) -> String { BackendText.launcherText("export." + key, language: language) }

    var body: some View {
        let phones = model.androidPhones.compactMap { d -> (value: String, label: String)? in
            guard let serial = d["serial"] as? String else { return nil }
            let name = (d["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? serial
            return (serial, d["state"] as? String == "device" ? name : loc.t("export.phone.unauthorized").replacingOccurrences(of: "{0}", with: name))
        }
        return HStack(spacing: 12) {
            LauncherRowIcon("iphone")
            VStack(alignment: .leading, spacing: 4) {
                Text(loc.t("export.android.pick")).font(LauncherTheme.TypeStyle.section)
                if phones.isEmpty {
                    Text(x("android.none")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).launcherWrap()
                }
            }
            Spacer(minLength: 12)
            LauncherDropdown(options: phones.isEmpty ? [] : phones + [("", loc.t("batch.send.skip"))], selection: model.androidPhone ?? "", label: x("android.device"),
                             none: loc.t("dropdown.none")) { model.androidPhoneChoice = $0 }
                .controllerID(id)
            ExportRefreshButton(title: x("android.refresh"), id: id + ".refresh") { model.loadAndroidPhones(games: games) }
        }
    }
}
