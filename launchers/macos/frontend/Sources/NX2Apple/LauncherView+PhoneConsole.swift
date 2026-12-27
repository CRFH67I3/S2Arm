// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

/// 0.6.0 iPhone 总控台的界面（通用壳开关后面；《0.6.0 极简流程》界面一节）：游戏库首位固定「S2Arm」卡 + 选中它时下方整页。
///   开关关着（model.phoneOverview == nil）这里什么都不出，首页就是 0.5.x 的样子。
///   本段接了 ① 手机与 App、② 游戏同步、⑥ 帮助；③ 自签和证书、④ 空间、⑤ 存档与快照等对应作业进 main 后接。
extension LauncherView {
    private func sx(_ key: String) -> String { BackendText.launcherText(key, language: loc.lang.sharedCode) }
    private func sx(_ key: String, _ args: CustomStringConvertible...) -> String {
        args.enumerated().reduce(sx(key)) { $0.replacingOccurrences(of: "{\($1.offset)}", with: $1.element.description) }
    }

    var consoleEnabled: Bool { model.consoleShown }

    /// 首位卡状态行（随手机实时变；流程稿表格取第一条成立的）
    func consoleStatusText(_ s: S2ArmLauncherModel.ConsoleStatus) -> String {
        if case .updating = s {} else if model.consoleShowsAndroid, let a = model.consoleAndroidPhone {   // 总控台此刻给安卓：写那台安卓手机
            return sx("console.status.android", S2ArmLauncherModel.androidPhoneName(a))
        }
        switch s {
        case .introduce: return sx("console.status.introduce")
        case .updating(let done, let total): return sx("console.status.updating", done + 1 > total ? total : done + 1, total)
        case .notConnected(let seen):   // 写这台的类型（#1962：iPad 不写 iPhone），读不到写「iPhone / iPad」
            let kind = BackendText.deviceKind(model.consolePhone?.kind)
            return seen.map { sx("console.status.notConnected", $0.formatted(.relative(presentation: .named)), kind) } ?? sx("console.status.notConnectedNever", kind)
        case .chooseApp: return sx("console.status.chooseApp")
        case .externalApp: return sx("console.status.externalApp")
        case .sameAccountApp: return sx("console.status.sameAccountApp")
        case .notInstalled: return sx("console.status.notInstalled")
        case .appOutdated: return sx("console.status.appOutdated")
        case .expired: return sx("console.status.expired")
        case .expiring(let d): return sx("console.status.expiring", d)
        case .suggested(let n): return sx("console.status.suggested", n)
        case .ok(let d): return d.map { sx("console.status.ok", $0) } ?? sx("console.status.okNoDays")
        }
    }

    /// 游戏库首位「S2Arm」卡：S2Arm 图标叠手机轮廓，下面两行（手机名 / 状态）
    func consoleCard(side: CGFloat) -> some View {
        let selected = model.consoleSelected
        let focused = navigation.visible && navigation.focusedID == "card." + S2ArmLauncherModel.consoleID
        let artworkSide = selected ? side * HomeCardGrowth.scale : side
        let status = model.consoleStatus()
        let name = model.consoleShowsAndroid ? nil : model.consolePhone?.name   // 安卓的状态句里已经有手机名
        return Button {
            // 鼠标点进总控台也现查一次连着的手机（同键盘 / 手柄把焦点移过来，LauncherView+Home 焦点变化那条；同 Windows library.select）：
            //   原先只改选中，随后的焦点变化因已选中不再查，鼠标玩家的总控台永远按设备记录显示，装着多个 S2Arm 时也出不来选择
            model.selectConsole()
            navigation.focus("card." + S2ArmLauncherModel.consoleID)
        } label: {
            HomeCardSurface(selected: selected, focused: focused, side: artworkSide) {
                ZStack {
                    Rectangle().fill(LauncherPalette.glassArt)   // 圆角由卡片裁
                    // 图标在上、字在下（#1967：原先「S2Arm」叠在轮廓正中，比手机屏宽，两边压在边框上看不清）；只挪位置不改视图结构（套 VStack 离屏渲染崩在 HomeCardSurface）
                    // 图标固定在卡片上，选中前后不换、不飞：切游戏时眼睛不被它带走
                    Image(nsImage: BrandArt.mark).resizable().interpolation(.high).scaledToFit()
                        .frame(width: artworkSide * LauncherTheme.Metrics.consoleMark, height: artworkSide * LauncherTheme.Metrics.consoleMark).offset(y: -artworkSide * 0.11)
                    Text("S2Arm").font(LauncherTheme.TypeStyle.glyph(artworkSide * 0.1)).lineLimit(1).fixedSize().foregroundStyle(.white).offset(y: artworkSide * 0.175)
                    if case .updating(let done, let total) = status {   // 更新所选 / 装 App 时：字下面一条直的进度条，图标和字不挪
                        LauncherProgressBar(value: Double(done) / Double(max(total, 1))).frame(width: artworkSide * LauncherTheme.Metrics.cardProgress).offset(y: artworkSide * 0.37)
                    }
                }
                .frame(width: artworkSide, height: artworkSide)
            } badges: { EmptyView() }
        }.controllerButtonStyle(.launcherSteady)
            .help((name ?? "S2Arm") + " · " + consoleStatusText(status))
            .accessibilityLabel("S2Arm").accessibilityValue((name ?? "") + " · " + consoleStatusText(status))
            .accessibilityAddTraits(selected ? .isSelected : []).controllerID("card." + S2ArmLauncherModel.consoleID)
    }

    /// 选中首位卡时下方整页：iPhone 总控台、安卓总控台、还没连过手机的介绍，三种都以「帮助」收尾
    @ViewBuilder func consolePanel(size: CGSize) -> some View {
        let status = model.consoleStatus()
        if model.consoleShowsAndroid, let android = model.consoleAndroidPhone {
            consolePage(id: "console.android.panel") {
                consoleHeader(android: android)
                LauncherGroups(gap: LauncherTheme.Space.section) {
                    if consoleConnectFailed { consoleConnectFailedSection }
                    consoleAndroidSection(android)
                    consoleHelpSection
                }
            }
        } else if let phone = model.consolePhone {
            consolePage(id: "console.panel") {
                consoleHeader(phone, status: status)
                if model.consoleUpdating { consoleProgressBar }
                LauncherGroups(gap: LauncherTheme.Space.section) {
                    if !model.consoleUpdating { consolePhoneSection(phone, status: status) }
                    if !phone.apps.isEmpty { consoleAppsSection(phone) }
                    consoleSyncSection(phone, status: status)
                    consoleHelpSection
                }
            }
        } else {
            consolePage(id: "console.intro") {
                LauncherGroups(gap: LauncherTheme.Space.section) {
                    consoleIntro
                    consoleHelpSection
                }.padding(.top, LauncherTheme.Space.section)
            }
        }
    }

    /// 总控台一页的外框：限宽、可滚动、上下淡出
    private func consolePage<Content: View>(id: String, @ViewBuilder _ content: () -> Content) -> some View {
        LauncherScroll {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.section) { content() }
                .frame(maxWidth: LauncherTheme.Metrics.pageWidth, alignment: .leading).padding(.bottom, LauncherTheme.Space.page).launcherScrollContent()
        }
        .launcherScrollGutter()
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
        .accessibilityIdentifier(id)
    }

    /// 从安卓总控台点「连接 iPhone」没连上：写怎么办，能再试
    private var consoleConnectFailedSection: some View {
        CardGroup("iPhone") {
            CardRow(loc.t("console.connectFailed.title"), detail: loc.t("console.connectFailed.note"), dot: LauncherPalette.warning, symbol: "exclamationmark.triangle") {
                consoleButton(id: "console.intro.start") { model.consoleIntroStart(language: loc.lang.sharedCode) } label: { Label(loc.t("console.connectFailed.retry"), systemImage: "iphone") }
            }
        }
    }

    /// 只在 Mac 上玩的人：三句介绍 +「连上 iPhone 开始」，不出空表、不出灰按钮墙
    private var consoleIntro: some View {
        let failed = consoleConnectFailed
        return VStack(alignment: .leading, spacing: LauncherTheme.Space.section) {
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
                HStack(spacing: LauncherTheme.Space.small) {
                    if failed { Image(systemName: "exclamationmark.triangle").font(.system(size: LauncherTheme.IconSize.row, weight: .semibold)).foregroundStyle(LauncherPalette.warning).accessibilityHidden(true) }
                    Text(failed ? loc.t("console.connectFailed.title") : sx("console.status.introduce")).font(LauncherTheme.TypeStyle.title)
                }
                Text(loc.t(failed ? "console.connectFailed.note" : "console.intro.short")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).lineSpacing(2).launcherWrap()
                if !failed { Text(loc.t("console.intro.needs")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.tertiary) }
            }
            Button { model.consoleIntroStart(language: loc.lang.sharedCode) } label: { Label(failed ? loc.t("console.connectFailed.retry") : sx("console.intro.start"), systemImage: "iphone") }
                .controllerButtonStyle(ConsolePlayButtonStyle()).controllerID("console.intro.start")
        }
    }

    /// 刚才那次「连接 iPhone」没找到能用的手机：原地写怎么办、给「重新连接」；别的原因（账号、空间…）照手机作业的失败页写
    private var consoleConnectFailed: Bool {
        guard let last = model.lastPhoneSession, last.kind == .installUpdate, last.phase == .finished(.failed) else { return false }
        return ["device_not_ready", "device_not_connected", "device_required", "device_locked", "device_not_visible", "device_offline_local", "device_pairing_required"].contains(last.failureCode ?? "")
    }

    /// 页顶（iPhone / iPad）：副标题写状态，都是最新时加一句
    private func consoleHeader(_ phone: PhoneOverview.Phone, status: S2ArmLauncherModel.ConsoleStatus) -> some View {
        let allLatest = phone.installed && phone.shellCurrent && !phone.games.isEmpty && phone.games.allSatisfy { $0.state == .latest }
        return consoleHeader(symbol: phone.kind == "iPad" ? "ipad" : "iphone", name: phone.name.isEmpty ? phone.device : phone.name) {
            Text(consoleStatusText(status)).foregroundStyle(LauncherTheme.Colors.secondary)
            if allLatest { consoleState(sx("console.allLatest"), symbol: "checkmark", color: LauncherPalette.ready) }
        }
    }

    /// 页顶（安卓）：名字后面带 BETA，副标题写怎么连着的
    private func consoleHeader(android phone: [String: Any]) -> some View {
        let how = !S2ArmLauncherModel.androidUsable(phone) ? "waiting" : S2ArmLauncherModel.androidWireless(phone) ? "wireless" : "usb"
        return consoleHeader(symbol: "iphone", name: S2ArmLauncherModel.androidPhoneName(phone), beta: true) {
            Text(loc.t("console.android." + how)).foregroundStyle(how == "waiting" ? LauncherPalette.warning : LauncherTheme.Colors.secondary)
        }
    }

    /// 页顶共用：手机轮廓 + 手机名（点开切换手机）+ 副标题，最右边「刷新」。只有一台时箭头也在，单子里还有「连接 iPhone」
    private func consoleHeader<Detail: View>(symbol: String, name: String, beta: Bool = false, @ViewBuilder detail: () -> Detail) -> some View {
        HStack(alignment: .center, spacing: LauncherTheme.Space.medium) {
            Image(systemName: symbol).font(.system(size: LauncherTheme.Metrics.largeIcon, weight: .light)).foregroundStyle(.white).frame(width: 42)
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {   // 名字的选中框往外让开一圈，副标题要在框外面
                LauncherDropdown(options: consoleDeviceOptions, selection: model.consoleCurrent?.key ?? "", label: loc.t("console.device.pick"), face: AnyView(
                    HStack(spacing: LauncherTheme.Space.small) {
                        Text(name).font(LauncherTheme.TypeStyle.title).lineLimit(1)
                        if beta { LauncherBadge.beta() }
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: LauncherTheme.IconSize.button, weight: .semibold)).foregroundStyle(LauncherTheme.Colors.secondary).accessibilityHidden(true)
                    }
                )) { key in
                    if let device = S2ArmLauncherModel.ConsoleDevice(key: key) { model.switchConsole(to: device) }
                    else { model.consoleIntroStart(language: loc.lang.sharedCode) }
                }
                .controllerID("console.phonePicker").accessibilityIdentifier("console.phonePicker")
                HStack(spacing: LauncherTheme.Space.small) { detail() }.font(LauncherTheme.TypeStyle.detail)
            }
            Spacer(minLength: LauncherTheme.Space.medium)
            ExportRefreshButton(title: sx("export.android.refresh"), id: "console.refresh", busy: model.consoleRefreshing) { model.refreshConsoleDevices() }
        }
    }

    /// 切换单：iPhone / iPad 在前，安卓在后；一台 iPhone 都没有时最后一项是「连接 iPhone」
    private var consoleDeviceOptions: [(value: String, label: String)] {
        let phones = (model.phoneOverview?.phones ?? []).map { (value: S2ArmLauncherModel.ConsoleDevice.iphone($0.device).key, label: $0.name.isEmpty ? $0.device : $0.name) }
        let androids = model.consoleAndroidPhones.compactMap { row -> (value: String, label: String)? in
            guard let serial = row["serial"] as? String else { return nil }
            let name = S2ArmLauncherModel.androidPhoneName(row)
            return (S2ArmLauncherModel.ConsoleDevice.android(serial).key, S2ArmLauncherModel.androidUsable(row) ? name : loc.t("export.phone.unauthorized").replacingOccurrences(of: "{0}", with: name))
        }
        return phones + androids + (phones.isEmpty ? [("__connect", sx("console.intro.start"))] : [])
    }

    /// 状态：线条图标 + 字；`symbol` 为空时是正在进行：转圈，字用进行中的流光（不套 `color`）
    private func consoleState(_ text: String, symbol: String?, color: Color) -> some View {
        let words = Text(text).multilineTextAlignment(.trailing).lineLimit(3).launcherWrap()
        return HStack(spacing: 6) {
            if let symbol {
                if !symbol.isEmpty { Image(systemName: symbol).font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).accessibilityHidden(true) }
                words
            } else {
                LauncherSpinner()
                words.launcherProcessing()
            }
        }
        .foregroundStyle(color)
    }

    /// 一款一行：封面 36，行高 64；行与行之间一条线，第一行上面也有（和「勾选要更新的游戏」那行分开）
    private func consoleRow<Content: View>(line: Bool = true, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            CardDivider(always: line)
            HStack(spacing: LauncherTheme.Space.medium) { content() }.launcherRow(interactive: false, vertical: LauncherTheme.Metrics.gameRowInset)
        }
    }

    /// 更新所选正在跑：整页宽的一条进度，写第几款、哪一款，右边「停止」
    private var consoleProgressBar: some View {
        let p = model.consoleProgress, total = max(p.total, 1)
        let current = model.consolePushing.flatMap { id in model.games.first { $0.id.uppercased() == id }?.name }
        return VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            HStack(spacing: LauncherTheme.Space.medium) {
                LauncherSpinner()
                Text(sx("console.progress", min(p.done + 1, total), total) + (current.map { " · " + $0 } ?? "")).font(LauncherTheme.TypeStyle.detailStrong).lineLimit(2).launcherProcessing()
                Spacer(minLength: LauncherTheme.Space.medium)
                Button { model.stopUpdateSelected() } label: { Label(sx("console.stop"), systemImage: "stop.fill") }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerID("console.stop").accessibilityIdentifier("console.stop")
            }
            LauncherProgressBar(value: Double(p.done) / Double(total))
        }
    }

    /// 整页只有一颗主色按钮：App 要装 / 更新 / 快到期时是它，否则是推游戏那颗
    private func consoleAppFirst(_ phone: PhoneOverview.Phone, status: S2ArmLauncherModel.ConsoleStatus) -> Bool {
        let actions = model.consoleActions(phone)
        if actions.contains(.installShell) || actions.contains(.updateShell) { return true }
        switch status { case .expired, .expiring: return actions.contains(.renewShell); default: return false }
    }

    @ViewBuilder private func consoleButton<Label: View>(primary: Bool = false, id: String, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        let button = Button(action: action, label: label).controllerID(id)
        if primary { button.controllerButtonStyle(LauncherPrimaryButtonStyle(size: .compact)) } else { button.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)) }
    }

    private var consoleOffline: Bool { if case .some(.none) = model.consolePhone?.online { return true }; return false }
    private func offlineReason(_ phone: PhoneOverview.Phone) -> some View {
        Text(sx("console.offline", phone.name.isEmpty ? BackendText.deviceKind(phone.kind) : phone.name, BackendText.deviceKind(phone.kind))).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning)
    }

    /// 对所选做的事：没勾时只写动作，勾了写几款
    private func consoleCounted(_ key: String, _ n: Int) -> String {
        n == 0 ? loc.t(key) : loc.t("console.count").replacingOccurrences(of: "{0}", with: loc.t(key)).replacingOccurrences(of: "{1}", with: "\(n)")
    }

    /// ① 手机与 App：App 状态 + 一个随状态变的按钮（启动器装的：安装 / 续签 / 更新 S2Arm；别的工具装的：导出 S2Arm.ipa）+ 签名方式
    private func consolePhoneSection(_ phone: PhoneOverview.Phone, status: S2ArmLauncherModel.ConsoleStatus) -> some View {
        let actions = model.consoleActions(phone)
        let app = actions.first { [.installShell, .updateShell, .renewShell, .exportShellIpa].contains($0) }
        let key = app == .installShell ? "install" : app == .updateShell ? "update" : app == .renewShell ? "renew" : "export"
        let external = phone.installedBy == .external
        // 签名方式只在装好后写；别的工具装的写是谁装的，细节收进 ⓘ
        let detail = external ? loc.t(phone.sameAccount ? "console.sameAccount.short" : "console.external.short")
            : phone.installed && !phone.needsChoice ? phone.signMode.map { sx("console.sign." + $0.rawValue) } ?? "" : ""
        return CardGroup(sx("console.section.phone")) {
            if phone.needsChoice || (model.consoleRechoose && phone.candidates.count > 1) {
                consoleChooser(phone)
            } else if phone.candidates.count > 1 {   // 选过了、装着不止一个：写正在用哪个 + 「换一个」
                CardRow(loc.t("console.choose.using"), detail: phone.bundleId) {
                    Button(loc.t("console.do.change")) { model.consoleChooseError = nil; model.consoleRechoose = true }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerID("console.chooseApp.change")
                }
            }
            if let app {
                CardRow(loc.t("console.row." + key), detail: detail,
                        accessory: external ? AnyView(LauncherInfoTip(text: loc.t(phone.sameAccount ? "console.sameAccount.tip" : "console.external.tip"), id: "console.app.info")) : nil) {
                    // 导出 S2Arm.ipa 不连手机，没连也能点
                    consoleButton(primary: consoleAppFirst(phone, status: status), id: "console.app") {
                        if app == .updateShell { model.requestPhoneUpdate(device: phone.device, language: loc.lang.sharedCode) }
                        else { model.runConsoleAction(app, device: phone.device, language: loc.lang.sharedCode) }
                    } label: { Label(loc.t("console.do." + key), systemImage: app == .exportShellIpa ? "square.and.arrow.up" : "iphone.and.arrow.forward") }
                    .disabled(consoleOffline && app != .exportShellIpa)
                }
            }
            if actions.contains(.handOverIdentity) { consoleIdentity(phone); consoleVersion(phone) }
            if consoleOffline, !phone.needsChoice, app != .exportShellIpa || actions.contains(.handOverIdentity) { offlineReason(phone).launcherRow(interactive: false) }
        }.accessibilityIdentifier("console.section.phone")
    }

    /// 独立 App（一 App 一游戏，0.6.4）：每款一行——封面、游戏名、签名还剩几天 / 已到期、壳有新版时提示去「更新 iPhone 上的 S2Arm」（那一下逐个重签）
    private func consoleAppsSection(_ phone: PhoneOverview.Phone) -> some View {
        CardGroup(sx("console.section.apps")) {
            ForEach(phone.apps, id: \.gameId) { app in
                let game = model.games.first { $0.id.uppercased() == app.gameId }
                consoleRow(line: app.gameId != phone.apps.first?.gameId) {
                    GameArtwork(covers: covers, cover: game?.cover).frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.small))
                        .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Radius.small).strokeBorder(LauncherTheme.Colors.border))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(game?.name ?? app.gameId).font(LauncherTheme.TypeStyle.section).lineLimit(2)
                        Text(app.bundleId).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 12)
                    let fine = app.shellCurrent && !consoleAppExpired(app)
                    consoleState(consoleAppText(app), symbol: fine ? "checkmark" : "exclamationmark.triangle", color: fine ? LauncherPalette.ready : LauncherPalette.warning).font(LauncherTheme.TypeStyle.captionStrong)
                    // 续签（0.6.4）= 这款再「推到 iPhone」一次：重签重装、资源只推变了的；打开这款的装机页看进度与结局（成功页 A / 失败页）
                    if let game {
                        Button(sx("console.app.renew")) { installFor = game.id; model.install(game, device: phone.device) }
                            .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerID("console.app.renew." + app.gameId)
                            .disabled(consoleOffline || model.phonePushing(game.id) || model.phoneQueued(game.id))
                            .accessibilityIdentifier("console.app.renew." + app.gameId)
                    }
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("console.app." + app.gameId)
            }
        }.accessibilityIdentifier("console.section.apps")
    }

    private func consoleAppExpired(_ app: PhoneOverview.App) -> Bool { app.expiresAtEstimate.map { $0 <= Date() } ?? false }
    private func consoleAppText(_ app: PhoneOverview.App) -> String {
        if consoleAppExpired(app) { return sx("console.status.expired") }
        if !app.shellCurrent { return sx("console.app.outdated") }
        guard let end = app.expiresAtEstimate else { return sx("console.status.okNoDays") }
        let days = Int((end.timeIntervalSinceNow / 86400).rounded(.up))
        return days <= 2 ? sx("console.status.expiring", days) : sx("console.status.ok", days)
    }

    /// 「选用哪个 S2Arm」：同一台手机上装着不止一个时，按作业给的顺序（包名排序）列出每一个，每个一颗按钮；只写事实（谁装的、证书导没导、团队号），不推荐。
    ///   点了跑作业 phoneChooseApp，记住后刷新总览；选过的再点「换一个」也到这里
    @ViewBuilder private func consoleChooser(_ phone: PhoneOverview.Phone) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CardRow(loc.t("console.choose.name"), detail: loc.t("console.choose.short")) { EmptyView() }
            ForEach(phone.candidates, id: \.bundleId) { c in
                let label = ((c.byThisLauncher ? [sx("console.choose.byLauncher")] : [loc.t("console.choose.byTool")]) + (c.certImported ? [loc.t("console.choose.hasCert")] : [])).joined(separator: " · ")
                Button { model.runConsoleAction(.chooseApp, device: phone.device, bundleId: c.bundleId, language: loc.lang.sharedCode) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(label).font(LauncherTheme.TypeStyle.section).launcherWrap()
                            Text((c.displayName ?? c.bundleId) + (c.team.isEmpty ? "" : " · " + sx("console.choose.team", c.team))).font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Group {   // 左边不放方块图标：看起来像没勾的勾选框
                            if model.consoleChoosing == c.bundleId { LauncherSpinner() }
                            else { Image(systemName: "chevron.right").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).foregroundStyle(LauncherTheme.Colors.tertiary) }
                        }.frame(width: 20)
                    }
                    .multilineTextAlignment(.leading).launcherRow().contentShape(Rectangle())
                    .background(alignment: .top) { CardDivider(always: true) }
                }
                .controllerButtonStyle(.launcherSteady).controllerRingRadius(LauncherTheme.Focus.rowRadius).controllerID("console.chooseApp." + c.bundleId)
                .disabled(consoleOffline || model.consoleChoosing != nil || model.phoneBusy)
                .accessibilityIdentifier("console.chooseApp." + c.bundleId)
            }
            if consoleOffline { offlineReason(phone).launcherRow(interactive: false) }
            if let why = model.consoleChooseError {
                Text(loc.backend(why)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning).launcherWrap().launcherRow(interactive: false)
            }
            if !phone.needsChoice {
                Button(sx("console.choose.cancel")) { model.consoleRechoose = false; model.consoleChooseError = nil }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerID("console.chooseApp.cancel").launcherRow(interactive: false)
            }
        }.accessibilityIdentifier("console.chooseApp")
    }

    /// 「把签名身份交给手机」（次要按钮）：AltStore / SideStore / 证书 App 装的 S2Arm 交一次签名身份，以后放进「放这里导入」就能玩。
    ///   进行中一行状态；成功一句完成提示（交好了 / 已经有了）；失败用手机作业的失败页（原因 + 下一步 + 复制错误摘要）
    @ViewBuilder private func consoleIdentity(_ phone: PhoneOverview.Phone) -> some View {
        let running = model.phoneBusy && model.phoneSession?.kind == .phoneIdentity
        VStack(alignment: .leading, spacing: 0) {
            CardRow(loc.t("console.identity.title"), detail: loc.t("console.identity.short"),
                    accessory: AnyView(LauncherInfoTip(text: loc.t("console.identity.tip"), id: "console.identity.info"))) {
                Button { model.phoneIdentity(device: phone.device) } label: { Label(loc.t("console.do.identity"), systemImage: "person.badge.key") }
                    .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerID("console.identity").disabled(consoleOffline || running)
            }
            if running {
                HStack(spacing: 8) {
                    LauncherSpinner()
                    Text(sx("phone.status.running.phoneIdentity")).font(LauncherTheme.TypeStyle.detail).launcherProcessing()
                }.launcherRow(interactive: false)
            } else if let last = model.lastPhoneSession, last.kind == .phoneIdentity {
                if last.phase == .finished(.completed), let delivered = model.identityDelivered {
                    Text(sx(delivered ? "console.identity.done" : "console.identity.already")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.ready)
                        .launcherWrap().launcherRow(interactive: false).accessibilityIdentifier("console.identity.result")
                } else if last.phase != .finished(.completed) {
                    PhoneJobPanel(model: model, session: last, showsOperation: false).launcherRow(interactive: false)
                }
            }
        }.accessibilityIdentifier("console.identity")
    }

    /// 手机上的 S2Arm 是哪一版；新版不好用时装回上一版。没有上一版时按钮也在、点不动
    private func consoleVersion(_ phone: PhoneOverview.Phone) -> some View {
        let now = S2ArmLauncherModel.versionLabel(phone.version), older = phone.previousVersion.map { restoreLabel(S2ArmLauncherModel.versionLabel($0), loc) }
        return CardRow(loc.t("console.version.title"),
                detail: [now.isEmpty ? "" : loc.t("console.version.now").replacingOccurrences(of: "{0}", with: now),
                         older.map { loc.t("console.version.older").replacingOccurrences(of: "{0}", with: $0) } ?? loc.t("console.version.none")].filter { !$0.isEmpty }.joined(separator: " · "),
                accessory: AnyView(LauncherInfoTip(text: loc.t("console.version.tip.title") + "\n" + loc.t("console.version.tip"), id: "console.version.info",
                                                   content: LauncherTipContent(title: loc.t("console.version.tip.title"), lead: loc.t("console.version.tip"))))) {
            Button(loc.t("console.version.restore")) { restoreAsk = phone.device }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).controllerID("console.version.restore")
                .disabled(older == nil || consoleOffline || model.phoneBusy)
        }
    }

    private func consolePicked(_ n: Int) -> String { loc.t("console.sync.picked").replacingOccurrences(of: "{0}", with: "\(n)") }

    /// 游戏同步第一行：左边提示，右边对所选做的事；按钮放不下时换到提示下面
    private func consoleSyncHead<Buttons: View>(_ text: String, _ buttons: Buttons) -> some View {
        let hint = Text(text).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: LauncherTheme.Space.medium) { hint.fixedSize(); Spacer(minLength: LauncherTheme.Space.medium); buttons }
            VStack(alignment: .leading, spacing: LauncherTheme.Space.small) { hint; LauncherFlowRow { buttons } }
        }
        .launcherGroupLine()
        .launcherRow(interactive: false, vertical: 0).padding(.bottom, LauncherTheme.Space.medium)
    }

    private func consoleTick(_ id: String, _ picked: Binding<Set<String>>) -> some View {
        Toggle("", isOn: Binding(get: { picked.wrappedValue.contains(id) },
                                 set: { if $0 { picked.wrappedValue.insert(id) } else { picked.wrappedValue.remove(id) } }))
            .toggleStyle(PadToggleStyle(.checkbox)).labelsHidden()
    }

    @ViewBuilder private func consoleGameTitle(_ game: GameSummary) -> some View {
        GameArtwork(covers: covers, cover: game.cover).frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.small))
            .overlay(RoundedRectangle(cornerRadius: LauncherTheme.Radius.small).strokeBorder(LauncherTheme.Colors.border))
        Text(game.name).font(LauncherTheme.TypeStyle.section).lineLimit(2).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        Spacer(minLength: 12)
    }

    /// ② 游戏同步：每款一行写这台手机上的状态，可勾选；「更新所选」一款款推，有总进度、能停
    private func consoleSyncSection(_ phone: PhoneOverview.Phone, status: S2ArmLauncherModel.ConsoleStatus) -> some View {
        let actions = model.consoleActions(phone).filter { [.updateSelected, .pushS2arm, .exportS2arm].contains($0) }
        return CardGroup(sx("console.section.sync")) {
            if !actions.isEmpty || model.consoleUpdating {   // 还没有能对所选做的事（没装 / 没选好 App）：不出这一行，也不出勾选框
                let hint = model.consoleUpdating ? consolePicked(model.consoleSelection.count) : loc.t("console.sync.hint")
                // 启动器装的：更新所选；别的工具装的：推所选到 iPhone + 导出所选 .s2arm（导出不连手机，没连也能点）
                let buttons = ForEach(model.consoleUpdating ? [.updateSelected] : actions, id: \.self) { a in
                        let push = a != .exportS2arm
                        consoleButton(id: "console." + a.rawValue) {
                            model.runConsoleAction(a, device: phone.device, language: loc.lang.sharedCode)
                        } label: { Label(consoleCounted("console.do." + a.rawValue, model.consoleSelection.count), systemImage: a == .updateSelected ? "arrow.triangle.2.circlepath" : push ? "iphone.and.arrow.forward" : "square.and.arrow.up") }
                        .disabled(model.consoleSelection.isEmpty || model.consoleUpdating || (push && consoleOffline))
                    }
                consoleSyncHead(hint, buttons)
            }
            if consoleOffline, !model.consoleUpdating { offlineReason(phone).launcherRow(interactive: false, vertical: 0).padding(.bottom, LauncherTheme.Space.medium) }
            ForEach(consoleOrdered) { game in
                let g = model.consoleGame(game)
                let id = game.id.uppercased()
                let pushing = model.consoleUpdating && model.consolePushing == id
                consoleRow(line: !actions.isEmpty || model.consoleUpdating || consoleOffline || game.id != consoleOrdered.first?.id) {
                    if !actions.isEmpty || model.consoleUpdating {   // 还没有能对所选做的事（没装 / 没选好 App）：不出勾选框
                        consoleTick(id, $model.consoleSelection).disabled(model.consoleUpdating)
                    }
                    consoleGameTitle(game)
                    if phone.apps.contains(where: { $0.gameId == id }) && g.state == .notPushed {   // 装成了独立 App（见上一节），不说「还没推」
                        Text(sx("console.game.standalone")).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).multilineTextAlignment(.trailing).lineLimit(2)
                    } else if pushing {
                        consoleState(loc.t("console.game.updating"), symbol: nil, color: LauncherTheme.Colors.text).font(LauncherTheme.TypeStyle.captionStrong)
                    } else {
                        consoleState(LauncherCopy.note(consoleGameText(g)), symbol: consoleGameSymbol(g), color: consoleGameColor(g)).font(LauncherTheme.TypeStyle.captionStrong)
                    }
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("console.game." + id)
            }
        }.accessibilityIdentifier("console.section.sync")
    }

    /// 0.5 → 0.6 升级后的老款（资源在、程序包不在）排最上面、醒目标出，直到更新完（更新完状态变了就回到游戏库顺序）
    private var consoleOrdered: [GameSummary] {
        let legacy = model.games.filter { model.consoleGame($0).isLegacy }
        return legacy + model.games.filter { !model.consoleGame($0).isLegacy }
    }

    private func consoleGameText(_ g: PhoneOverview.Game) -> String {
        if g.isLegacy { return sx("console.legacy.badge") }
        switch g.state {
        case .latest: return loc.t("console.game.new")
        case .suggested: return sx("update.hint.badge") + " · " + g.reasons.compactMap(S2ArmLauncherModel.updateReasonKey).map(sx).joined(separator: " ")
        case .notPushed:
            if g.reasons.contains("removed") { return sx("console.game.removed") }
            return sx(g.dataOnComputer == false ? "console.game.notPushedNoData" : "console.game.notPushed")
        case .needsData: return sx(g.dataOnComputer == false ? "console.game.needsDataOriginal" : "console.game.needsData")
        case .present: return sx("console.game.present")
        case .unknown: return sx("console.game.unknown")
        case .pending: return sx("console.game.pending")
        }
    }
    private func consoleGameSymbol(_ g: PhoneOverview.Game) -> String {
        if g.isLegacy { return "exclamationmark.triangle" }
        switch g.state {
        case .latest, .present: return "checkmark"
        case .suggested, .pending, .needsData: return "exclamationmark.triangle"
        case .notPushed, .unknown: return ""
        }
    }
    private func consoleGameColor(_ g: PhoneOverview.Game) -> Color {
        if g.isLegacy { return LauncherPalette.warning }
        switch g.state {
        case .latest, .present: return LauncherPalette.ready
        case .suggested, .pending: return LauncherPalette.warning
        case .notPushed, .unknown: return LauncherTheme.Colors.secondary
        case .needsData: return LauncherPalette.warning
        }
    }

    /// 安卓的游戏同步：勾的游戏逐款出安卓包、出好推到页顶这台（exportAndroidOnly，一款一单排队；没变的只推不重出），勾选和 iPhone 各管各的。
    ///   每款写它在这台手机上和游戏库一不一致（androidDevices 带 games: true）；作业层没回 → 每款不写状态，上面说一句「暂时看不到」
    private func consoleAndroidSection(_ phone: [String: Any]) -> some View {
        let usable = S2ArmLauncherModel.androidUsable(phone)
        let installed = usable ? S2ArmLauncherModel.androidInstalled(phone) : nil
        let ids = model.games.map { $0.id.uppercased() }.filter(model.consoleAndroidSelection.contains)
        return CardGroup(sx("console.section.sync"), accessory: AnyView(LauncherInfoTip(text: loc.t("console.android.tip"), id: "console.android.info"))) {
            consoleSyncHead(ids.isEmpty ? loc.t("console.sync.hint") : consolePicked(ids.count),
                consoleButton(id: "console.android.push") { model.exportAndroidOnly(ids, serial: model.consoleAndroidSerial) } label: {
                    Label(ids.isEmpty ? loc.t("console.do.android") : sx("console.android.push", ids.count), systemImage: "iphone.and.arrow.forward")
                }
                .disabled(ids.isEmpty || !usable).accessibilityIdentifier("console.android.push"))
            if usable, installed == nil {
                Text(LauncherCopy.note(sx("console.android.installedUnknown"))).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
                    .launcherRow(interactive: false, vertical: 0).padding(.bottom, LauncherTheme.Space.medium).accessibilityIdentifier("console.android.installedUnknown")
            }
            ForEach(model.games) { game in
                consoleRow {
                    consoleTick(game.id.uppercased(), $model.consoleAndroidSelection)
                    consoleGameTitle(game)
                    if let state = model.androidState(game, installed: installed) { consoleAndroidState(state).font(LauncherTheme.TypeStyle.captionStrong) }
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("console.android.game." + game.id.uppercased())
            }
        }.accessibilityIdentifier("console.section.android")
    }

    private func consoleAndroidState(_ state: S2ArmLauncherModel.AndroidGameState) -> some View {
        let look = state.look(loc)
        return consoleState(look.text, symbol: look.symbol, color: look.color)
    }

    /// ⑥ 帮助：重看第一次的引导（欢迎页）、故障报修（同顶栏那颗：全局「上传给开发者」）
    private var consoleHelpSection: some View {
        CardGroup(sx("console.section.help")) {
            LauncherFlowRow(spacing: 12, rowSpacing: 8) {
                Button(sx("console.help.guide")) { model.welcomeHome = true }.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).accessibilityIdentifier("console.help.guide")
                Button(sx("console.help.report")) { model.diagUploadFor = "" }.controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact)).accessibilityIdentifier("console.help.report")
            }.launcherGroupLine().launcherRow(interactive: false, vertical: 0)
        }
    }
}

extension PhoneOverview.Game {
    /// 0.5.x 整包装的老款：资源推过、程序包不在（作业层 host_update.phone_overview suggested + missing）
    var isLegacy: Bool { state == .suggested && reasons.contains("missing") }
}
