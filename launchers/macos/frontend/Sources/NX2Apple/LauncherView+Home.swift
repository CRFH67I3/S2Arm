// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import SwiftUI
import NXCore
import NXLauncher
import S2ArmAppleAdapter
import NXModel

extension LauncherView {
    var homeGames: [GameSummary] { home.games(model.games) }
    /// 选中首位「S2Arm」卡（iPhone 总控台，开关开着才有）时没有选中游戏
    var homeSelected: GameSummary? { consoleEnabled && model.consoleSelected ? nil : homeGames.first { $0.id == model.selectedID } ?? homeGames.first }

    /// 现在选着的那张卡（游戏或总控台）：手柄进首页、按 B、从别处回到卡片这一排，都落在它上面
    var homeSelectedCard: String? { consoleEnabled && model.consoleSelected ? "card." + S2ArmLauncherModel.consoleID : homeSelected.map { "card." + $0.id } }

    func homeLibrary(size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            homeControls(size: size).padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.top, size.height < 740 ? 12 : 22).padding(.bottom, 16)
            if model.games.isEmpty {
                homeNoGames
            } else if homeGames.isEmpty {
                homeEmptyPreview
            } else {
                homeCoverStrip(size: size)
                Spacer(minLength: 12)
                if consoleEnabled && model.consoleSelected {
                    consolePanel(size: size).padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.bottom, size.height < 740 ? 24 : 40)
                } else if let game = homeSelected {
                    homePreview(game, size: size).padding(.horizontal, LauncherTheme.Metrics.libraryInset).padding(.bottom, LauncherTheme.Space.wide * 2)   // 底下留出一条浮动提示的高度，提示出现时不压住按钮
                }
            }
            homeFooter
        }
        .onAppear { reconcileHomeSelection() }
        .onChange(of: home.group) { _ in reconcileHomeSelection() }
        .onChange(of: home.search) { _ in reconcileHomeSelection() }
        .onChange(of: homeGames.map(\.id)) { _ in reconcileHomeSelection() }
    }

    /// 整个库还没有游戏（从欢迎页先进来看的）：说清是空的，给「添加游戏」；游戏已选好、只差密钥时也给放密钥的入口
    private var homeNoGames: some View {
        VStack(spacing: LauncherTheme.Space.medium) {
            Image(systemName: "tray").font(.system(size: LauncherTheme.IconSize.large, weight: .light)).foregroundStyle(.tertiary)
            Text(loc.t("home.empty.all")).font(LauncherTheme.TypeStyle.panelTitle)
            Text(model.pendingImport.isEmpty ? loc.t("s2arm.welcome.gamesWhat") : loc.t("s2arm.welcome.keysWhat")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary)
                .launcherWrap().frame(maxWidth: 440)
            HStack(spacing: LauncherTheme.Space.small) {
                if !model.pendingImport.isEmpty {
                    Button { model.showKeys = true } label: { Label(loc.t("s2arm.welcome.keysAction"), systemImage: "key") }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true)).controllerID("home.addKeys").disabled(model.busy)
                }
                Button { model.openAddGames() } label: { Label(txt("welcome.step.games.action"), systemImage: "plus") }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle(capsule: true)).controllerID("home.addFirst")
            }
            .padding(.top, LauncherTheme.Space.small)
            if let error = model.actionError(for: nil) ?? (model.libraryError == LibraryProvider.noLibraryMessage ? nil : model.libraryError) {
                Text(loc.backend(error)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).launcherWrap()
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(LauncherTheme.Space.section).padding(.bottom, LauncherTheme.Space.wide)
    }

    private var homeEmptyPreview: some View {
        let searching = !home.search.isEmpty
        return VStack(spacing: LauncherTheme.Space.medium) {
            Image(systemName: home.search.isEmpty ? "tray" : "magnifyingglass")
                .font(.system(size: LauncherTheme.IconSize.large, weight: .light)).foregroundStyle(LauncherTheme.Colors.secondary)
            Text(home.search.isEmpty ? loc.t("home.empty." + home.group.rawValue) : loc.t("home.search.none").replacingOccurrences(of: "{0}", with: home.search))
                .font(LauncherTheme.TypeStyle.card).lineLimit(2).truncationMode(.middle)
            if home.group == .ready || !home.search.isEmpty {
                Text(loc.t(home.search.isEmpty ? "home.empty.ready.note" : "home.search.none.note")).font(LauncherTheme.TypeStyle.detail)
                    .foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
            }
            Button { home.search = ""; if searching { showHomeSearch = false } else { home.group = .all } } label: { Label(loc.t(searching ? "home.search.clear" : "home.showAll"), systemImage: "square.grid.2x2") }
                .controllerButtonStyle(LauncherSecondaryButtonStyle(capsule: true)).controllerID("home.showAll").padding(.top, LauncherTheme.Space.small)
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity).padding(LauncherTheme.Space.section).padding(.bottom, LauncherTheme.Space.wide)
    }

    /// 游玩时间：一行同一个字级、同一条基线，数字只用加粗和奶油色突出；「玩了多久」和「哪天」是两件事，中间一条细线。规则同 iPhone 游戏库（GamePlaytime）
    private func playtimeBadge(_ playtime: GamePlaytime) -> some View {
        let p = playtime.parts(now: Date(), calendar: .current, locale: Locale(identifier: uiLanguage), text: txt)
        let split = txt(p.template).components(separatedBy: "{0}")
        var number = AttributedString(p.number)
        number.font = LauncherTheme.TypeStyle.button; number.foregroundColor = LauncherPalette.cream
        let line = AttributedString(split.first ?? "") + number + AttributedString(split.dropFirst().joined(separator: "{0}"))
        return HStack(spacing: LauncherTheme.Space.medium) {
            HStack(spacing: LauncherTheme.Space.small) {
                Image(systemName: "clock").font(.system(size: LauncherTheme.IconSize.button, weight: .semibold))
                Text(line).monospacedDigit().lineLimit(1)
            }
            Rectangle().fill(LauncherTheme.Colors.border).frame(width: 1, height: 14).accessibilityHidden(true)
            Text(p.when).lineLimit(1)
        }
        .font(LauncherTheme.TypeStyle.body).foregroundStyle(LauncherTheme.Colors.secondary)
        .padding(.horizontal, LauncherTheme.Space.large).padding(.vertical, LauncherTheme.Space.small)
        .background(Capsule(style: .circular).fill(LauncherTheme.Colors.hover))
        .overlay(Capsule(style: .circular).strokeBorder(LauncherTheme.Colors.border, lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .combine).accessibilityIdentifier("hero.playtime")
    }

    private func homePreview(_ game: GameSummary, size: CGSize) -> some View {
        let compact = size.height < 740
        return VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
            Text(game.name).font(compact ? LauncherTheme.TypeStyle.hero : LauncherTheme.TypeStyle.display)
                .lineLimit(1).minimumScaleFactor(0.62)
                .launcherArtShadow()
                .help(game.id).padding(.bottom, LauncherTheme.Space.xSmall)
            LauncherFlowRow {
                status(game).lineLimit(2)
                HeroUpdateHint(model: model, game: game)
            }
            .launcherArtShadow()
            if let playtime = game.playtime { playtimeBadge(playtime) }
            if game.playable, game.hostUpdate == "incompatible" {
                // 新版改了宿主读产物的约定、换不了宿主：旧版本照常能玩，重新出一次 Mac 版才能用上新版修复（host_update.py；主线游戏库同一句）
                HStack(spacing: 8) {
                    Text(txt("library.hostUpdate.incompatible")).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherTheme.Colors.secondary).launcherWrap()
                    Button(txt("library.hostUpdate.prepare")) { model.exportFor = game.id }
                        .controllerButtonStyle(.link).disabled(model.mainBusy).controllerID("hero.hostUpdate")
                }
            }
            if let error = model.actionError(for: game.id) {
                Text(loc.backend(error)).font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.danger).lineLimit(2)
            }
            HStack(spacing: 12) {
                homePrimaryButton(game)
                // 0.6.4 维护者：iPhone 这一侧只有「更新」「导出」两件事。更新只在电脑上做（没做过 iPhone 版不出这颗）；导出 = 导出确认页（签名 → 出法 → 设备多选）
                HeroUpdateButton(model: model, game: game)
                if Self.homePrimaryID(game) != "hero.exportSheet" {   // 主按钮已经是「导出…」/「续签」的款不重复出
                    Button { model.openExportSheet(game.id) } label: {
                        fitLabel(txt("exportsheet.open"), "square.and.arrow.up")
                    }
                    .controllerButtonStyle(ConsolePillButtonStyle()).controllerID("hero.exportSheet")   // 只开确认页：别的作业在跑也能点，开始后排队
                    .launcherTooltip(txt("exportsheet.open") + "\n" + txt("exportsheet.open.help"), placement: .above).accessibilityLabel(txt("exportsheet.open"))
                }
                // 安卓那一格（0.7.3）：「出安卓包」/ 安卓「更新这款」/「无需更新」同一个位置；放不下时最先收成安卓图标，这一排始终一行、不叠
                HeroAndroidButton(model: model, game: game).layoutPriority(-1)
                // 出包页（Mac / Apple TV / 安卓等其它平台）不再并排放在这里：游戏页只有「更新」「导出」两件事（维护者 11-21 定），
                //   出包从「…」菜单和右键菜单进；还没准备的款主按钮「出包」照旧去出包页
                // 只留两个人人认得的圆钮（…、♡）；「查看出包结果」「启动设置」收进「…」菜单（11-16 维护者：三条横杠看不出是启动设置，一行三种形状不统一）
                Button { moreFor = game.id } label: { Image(systemName: "ellipsis") }
                    .controllerButtonStyle(ConsoleIconButtonStyle(size: LauncherTheme.Metrics.heroControlHeight)).controllerID("hero.more")
                    .launcherTooltip(loc.t("home.details"), placement: .above).accessibilityLabel(loc.t("home.details"))
                    .popover(isPresented: Binding(get: { moreFor == game.id }, set: { if !$0 { moreFor = nil } }), arrowEdge: .bottom) { moreMenu(game) }
                let favorited = home.favorites.contains(game.id)
                Button { home.toggleFavorite(game.id) } label: {
                    Image(systemName: favorited ? "heart.fill" : "heart")
                        .scaleEffect(favorited ? 1.04 : 1)
                }
                .controllerButtonStyle(ConsoleIconButtonStyle(size: LauncherTheme.Metrics.heroControlHeight, accent: favorited ? LauncherPalette.favorite : nil))
                .controllerID("hero.favorite")
                .animation(.spring(response: 0.26, dampingFraction: 0.72), value: favorited)
                .launcherTooltip(loc.t(favorited ? "home.unfavorite" : "home.favorite"), placement: .above)
                .accessibilityLabel(loc.t(favorited ? "home.unfavorite" : "home.favorite"))
                .accessibilityAddTraits(favorited ? .isSelected : [])
            }.padding(.top, LauncherTheme.Space.xSmall)
            deviceSigningStatus(game)
            HeroUpdateLines(model: model, game: game)
        }
        .frame(maxWidth: min(920, size.width - LauncherTheme.Metrics.libraryInset * 2), alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityIdentifier("home.preview")
    }

    /// 游戏卡次按钮的标签：整句放得下就带字，放不下（窄窗、法语这类长译文）只留图标，不截成半句（W1 同一原则：放不下就收成图标）；说明在 .help 里
    private func fitLabel(_ title: String, _ symbol: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Label(title, systemImage: symbol).lineLimit(1).fixedSize()
            Image(systemName: symbol).heroIconOnly()
        }
    }

    private func homeControls(size: CGSize) -> some View {
        HStack(spacing: 8) {
            homeGroups(compact: size.width < 1100)
            Rectangle().fill(LauncherTheme.Colors.active).frame(width: 1, height: 14).padding(.horizontal, LauncherTheme.Space.small).accessibilityHidden(true)   // 右边是款数，不是又一个分组
            Text(homeGames.count == model.games.count ? "\(model.games.count)" : "\(homeGames.count) / \(model.games.count)").font(LauncherTheme.TypeStyle.caption).monospacedDigit()
                .foregroundStyle(LauncherTheme.Colors.secondary).launcherArtShadow()
                .fixedSize().accessibilityIdentifier("home.count")
            Spacer(minLength: 16)
            HomeSearchControl(isExpanded: $showHomeSearch, text: $home.search,
                              width: size.width < 1000 ? min(LauncherControl.width, max(180, size.width - 520))
                                  : size.width < 1200 ? LauncherControl.width : LauncherTheme.Metrics.navigationWidth) { finished in
                navigation.focus("home.search.field")
                navigation.editText(value: home.search, label: loc.t("home.search.compact"), hint: loc.t("home.search"), onClose: finished) { home.search = $0 }
            }
            Button { model.sgradeUpgradeOpen = true } label: {
                Image(nsImage: SGradeCardView.sGold).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: 20, height: 20)
                    .brightness(0.32).saturation(1.35)   // 深色圆底上和旁边的白图标一样清楚
            }.controllerButtonStyle(ConsoleIconButtonStyle()).disabled(model.games.isEmpty)   // 有局 / 装机在跑也能打开：升级在作业层排队、玩游戏时降到 1 路，按款锁兜底（11-18 维护者「不阻断玩家干别的」）
                .controllerID("library.sgradeUpgrade")
                .launcherTooltip(txt("sgrade.upgrade.button"), placement: .below).accessibilityLabel(txt("sgrade.upgrade.button"))
            Button { model.openAddGames() } label: {
                Image(systemName: "plus")
            }
            .controllerButtonStyle(ConsoleIconButtonStyle())
            .launcherTooltip(loc.t("s2arm.action.import"), placement: .below).accessibilityLabel(loc.t("s2arm.action.import")).controllerID("top.import")
            Button { showHomeMore.toggle() } label: { Image(systemName: "ellipsis") }
                .controllerButtonStyle(ConsoleIconButtonStyle()).controllerID("home.more")
                .launcherTooltip(loc.t("home.details"), placement: .below).accessibilityLabel(loc.t("home.details"))
                .popover(isPresented: $showHomeMore, arrowEdge: .bottom) { homeMoreMenu }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: showHomeSearch)
    }

    private var homeMoreMenu: some View {
        HomeMoreMenu(model: model, loc: loc) { showHomeMore = false }
    }

    private func homeCoverStrip(size: CGSize) -> some View {
        let side = min(148, max(106, size.width * 0.105))
        let order = Dictionary(((consoleEnabled ? [S2ArmLauncherModel.consoleID] : []) + homeGames.map(\.id)).enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return ScrollViewReader { proxy in
            LauncherScroll(.horizontal, indicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    if consoleEnabled { slot(S2ArmLauncherModel.consoleID, side: side, order: order, consoleCard(side: side)) }   // 首位固定，不算进游戏数
                    ForEach(homeGames) { game in slot(game.id, side: side, order: order, homeCard(game, side: side)) }
                }.padding(.horizontal, LauncherTheme.Metrics.libraryInset - LauncherTheme.Space.xSmall).padding(.top, 6)   // 卡片自带 4 pt 外距，扣掉才和标题、按钮左对齐
                    .padding(.bottom, 20)
                    .background(HorizontalWheelScroll())
            }
            .frame(height: side * HomeCardGrowth.scale + 36, alignment: .top)
            .accessibilityIdentifier("home.covers")
            .onAppear { if let game = homeSelected { proxy.scrollTo("card." + game.id, anchor: .center) } }
            .onChange(of: model.selectedID) { id in
                guard let id else { return }
                let target = "card." + id
                if !navigation.isFullyVisible(target) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { proxy.scrollTo(target, anchor: .center) }
                }
            }
            .onChange(of: navigation.focusedID) { id in
                guard let id, id.hasPrefix("card.") else { return }
                let gameID = String(id.dropFirst(5))
                if consoleEnabled, gameID == S2ArmLauncherModel.consoleID {
                    model.selectConsole()
                    return
                }
                guard homeGames.contains(where: { $0.id == gameID }) else { return }
                if model.selectedID != gameID { model.selectedID = gameID }
                if !navigation.isFullyVisible(id) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        // A different result set owns a fresh scroll position, even when the selected game ID stays unchanged.
        .id(homeGames.map(\.id))
    }

    /// 换选中的卡时，每张的位子一次就排到最后的样子，途中只平移：让整排跟着放大的那张一格一格重排会掉格
    private func slot(_ id: String, side: CGFloat, order: [String: Int], _ card: some View) -> some View {
        let picked = model.consoleSelected ? S2ArmLauncherModel.consoleID : homeSelected?.id
        let after = picked.flatMap { order[$0] }.map { (order[id] ?? 0) > $0 } ?? false
        let shift = after ? side * (HomeCardGrowth.scale - 1) : 0
        let place = side * (picked == id ? HomeCardGrowth.scale : 1) + 8   // 卡片自带 4 pt 外距
        return card.modifier(HomeCardShift(shift: shift, target: shift))
            .animation(reduceMotion ? nil : HomeCardGrowth.spring, value: shift)
            .frame(width: place, height: place, alignment: .topLeading)
            .id("card." + id)
    }

    private func homeGroups(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 24) {
            ForEach(HomeGroup.allCases, id: \.self) { group in
                Button { home.group = group } label: {
                    Group {
                        if compact {
                            Image(systemName: group.symbol)
                                .frame(height: 40)
                        } else {
                            Label(loc.t("home.group." + group.rawValue), systemImage: group.symbol)
                                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        }
                    }
                        .font(home.group == group ? LauncherTheme.TypeStyle.section : LauncherTheme.TypeStyle.body)
                        .foregroundStyle(home.group == group ? LauncherTheme.Colors.text : LauncherTheme.Colors.secondary)
                        .padding(.vertical, compact ? 0 : 10)
                        .overlay(alignment: .bottom) { LauncherTabUnderline(home.group == group) }
                        .padding(.horizontal, compact ? LauncherTheme.Space.small : 0)   // 只有图标时点得到的范围比图标宽
                        .contentShape(Rectangle())
                }.controllerButtonStyle(.launcherSteady).controllerID("home.group." + group.rawValue)
                    .help(loc.t("home.group." + group.rawValue)).accessibilityLabel(loc.t("home.group." + group.rawValue))
                    .accessibilityAddTraits(home.group == group ? .isSelected : [])
            }
        }.padding(.leading, compact ? -LauncherTheme.Space.small : 0)   // 第一个图标和下面的封面、标题同一条左缘
    }

    /// 数据校验不过的说明（作业层原句，六种语言在对照表；同 Windows LibraryPage IntegritySkippedNote）
    static let integritySkippedNote = "这份游戏文件里有数据和原版对不上（多半是改版 / 整合版，或个别块损坏），已跳过完整性校验照常导入。"

    private func updateBadge(@ViewBuilder _ label: () -> some View) -> some View {
        label().foregroundStyle(LauncherPalette.warning).padding(.horizontal, 8).padding(.vertical, 4)
            .launcherCoverBadge(LauncherPalette.warning, in: Capsule(style: .circular))
    }

    private func homeCard(_ game: GameSummary, side: CGFloat) -> some View {
        let selected = homeSelected?.id == game.id
        let focused = navigation.visible && navigation.focusedID == "card." + game.id
        let artworkSide = selected ? side * HomeCardGrowth.scale : side
        return Button {
            model.selectedID = game.id
            navigation.focus("card." + game.id)
            if game.location.state == "missing" { missingFor = game }
        } label: {
            HomeCardSurface(selected: selected, focused: focused, side: artworkSide) {
                GameArtwork(covers: covers, cover: game.cover, fetching: model.fetchingArtwork).frame(width: artworkSide, height: artworkSide).clipped()
                    .overlay { if model.sgradeUpgrading(game.id) { SGradeUpgradeOverlay(progress: model.sgradeProgress(game.id), side: artworkSide, queuedText: model.sgradeQueued(game.id) ? txt("sgrade.upgrade.queued") : nil) } }
            } badges: {
                Color.clear
                    .overlay(alignment: .topLeading) {
                        if game.sgrade { SGradeBadge(size: max(24, artworkSide / 9)) }
                    }
                    .overlay(alignment: .topTrailing) {
                        HStack(spacing: 4) {
                            // 「建议更新」（0.6.0 通用壳开关后面）：收藏心旁边一个小角标，原因在选中后的状态行里
                            // 可点：选中这款、焦点落到详情区的「更新这款」（11-21 定稿：角标原先只是字，点了等于点卡片）
                            if !model.updateReasons(game).isEmpty {
                                // 放得下就写字，放不下（法文等长词、小卡片）只留更新图标，不盖到左上的 S
                                ViewThatFits(in: .horizontal) {
                                    updateBadge { Text(BackendText.launcherText("update.hint.badge", language: loc.lang.sharedCode)).font(LauncherTheme.TypeStyle.coverBadge).lineLimit(1).fixedSize() }
                                    updateBadge { Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)) }
                                }
                                    .help(BackendText.launcherText("update.hint.badge", language: loc.lang.sharedCode))
                                    .accessibilityLabel(BackendText.launcherText("update.hint.badge", language: loc.lang.sharedCode))
                                    .contentShape(Capsule(style: .circular))
                                    .highPriorityGesture(TapGesture().onEnded { focusUpdate(game) })
                                    .accessibilityIdentifier("card.updateHint." + game.id)
                                    .accessibilityAddTraits(.isButton).accessibilityAction { focusUpdate(game) }
                            }
                            if home.favorites.contains(game.id) {
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(LauncherPalette.favorite)
                                    .padding(6.5)
                                    .launcherCoverBadge(LauncherPalette.favorite, in: Circle())
                                    
                            }
                        }
                        .frame(maxWidth: max(0, artworkSide - LauncherTheme.Space.small * 2 - (game.sgrade ? max(24, artworkSide / 9) + LauncherTheme.Space.small : 0)), alignment: .trailing)
                        .padding(8)
                    }
                    .overlay(alignment: .bottomLeading) {   // 0.7.2：出过安卓两件套的款（catalog androidReady）左下角一个圆的安卓小图标，规格同收藏心、用就绪绿
                        if game.androidReady {
                            AndroidGlyph().scaleEffect(14.0 / 19).frame(width: 24, height: 24).foregroundStyle(LauncherPalette.ready)
                                .launcherCoverBadge(LauncherPalette.ready, in: Circle())
                                .help(loc.t("home.android.done")).accessibilityElement().accessibilityLabel(loc.t("home.android.done"))
                                .padding(LauncherTheme.Space.small).accessibilityIdentifier("card.android." + game.id)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {   // 导入时数据校验不过、照常导入的款（11-17）：黄色提示角标，悬停 / 读屏说明见卡片 help
                        if game.integritySkipped {
                            Image(systemName: "exclamationmark.triangle").font(.system(size: LauncherTheme.IconSize.small, weight: .semibold)).foregroundStyle(LauncherPalette.warning)
                                .padding(6).launcherCoverBadge(LauncherPalette.warning, in: Circle()).padding(8).accessibilityHidden(true)
                        }
                    }
            }
        }.controllerButtonStyle(.launcherSteady)
            .help(game.name + " · " + statusLine(game).text + (game.integritySkipped ? "\n" + loc.backend(Self.integritySkippedNote) : ""))
            .accessibilityLabel(game.name).accessibilityValue(statusLine(game).text + (game.integritySkipped ? "\n" + loc.backend(Self.integritySkippedNote) : ""))
            .accessibilityAddTraits(selected ? .isSelected : []).controllerID("card." + game.id)
            .contextMenu { cardMenu(game) }
            .modifier(CardDrop(targeted: cardTargeted(game.id), artwork: artworkSide + 10) { dropOnCard($0, game: game) })
    }

    /// 免费签名只影响设备上的副本。把到期提示和续签放在选中游戏的设备操作下方。
    @ViewBuilder private func deviceSigningStatus(_ game: GameSummary) -> some View {
        if let days = model.freeSignDaysLeft(game) {
            let kind = BackendText.deviceKind(game.iphoneInstallKind)
            let text = days == 0 ? kind + " · " + loc.t("home.card.expired")
                : txt("library.status.installed").replacingOccurrences(of: "{0}", with: "\(days)")
                    .replacingOccurrences(of: "{1}", with: kind)
            HStack(spacing: 8) {
                Label(text, systemImage: S2ArmLauncherModel.deviceSymbol(game.iphoneInstallKind))
                    .font(LauncherTheme.TypeStyle.caption).labelStyle(LauncherLabelStyle(iconSize: LauncherTheme.IconSize.small, spacing: 6))
                    .foregroundStyle(days == 0 ? LauncherPalette.danger : days <= 3 ? LauncherPalette.warning : .secondary)
                    .accessibilityIdentifier("hero.deviceSigningStatus")
                if days <= 1, Self.homePrimaryID(game) != "hero.renew" {
                    Button(txt("library.hero.renew"), icon: "arrow.clockwise") { openRenew(game) }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle(size: .compact))
                        .controllerID("hero.deviceRenew")
                }
            }
        }
    }

    private var homeFooter: some View {
        HStack(spacing: LauncherTheme.Space.section) {
            Spacer(minLength: 0)
            if let title = homeConfirmHint { homeHint(.primary, title) }
            homeHint(.back, loc.t("home.back"))
            homeHint(.secondary, loc.t("home.hint.search"))
            if homeSelected != nil { homeHint(.tertiary, loc.t("home.hint.menu")) }   // 总控台没有游戏菜单
        }.padding(.horizontal, LauncherTheme.Metrics.libraryInset).frame(height: 48)
            .accessibilityIdentifier("home.controller-hints").controllerConnectedOnly()
    }
    /// 停在游戏卡片上按确认等于按主按钮（下面 onAction），提示就写按下去会做的事；停在别处写「确认」。主按钮按不了时没有这条。
    ///   焦点框还没出来时，第一下按键先落回选中的卡片，同样算停在卡片上
    private var homeConfirmHint: String? {
        guard let game = homeSelected, !navigation.visible || navigation.focusedID == "card." + game.id else { return loc.t("home.hint.confirm") }
        let queued = model.exportQueued(game.id)
        if !queued, homePrimaryBlocked(game) { return nil }
        return loc.t(Self.homeConfirmHintKey(game, queued: queued, busy: homeReturnSlot(game) != nil))
    }
    /// 顺序同 homePrimaryButton、homePrimaryTitle，字更短
    static func homeConfirmHintKey(_ game: GameSummary, queued: Bool, busy: Bool) -> String {
        if queued { return "home.queue.cancel" }
        if busy { return "console.game.open" }
        if game.playable { return "library.play" }
        if game.iphoneReady { return renews(game) ? "console.do.renew" : "exportsheet.go" }
        return "home.prepare"
    }
    private func homeHint(_ shortcut: PadShortcut, _ title: String) -> some View {
        HomeControllerHint(presentation: navigation.presentation, shortcut: shortcut, title: title)
    }
    // 主按钮在这款开不了局 / 主槽有作业时变成「回到当前任务」：在玩（游戏槽）回那一局，否则回主槽的作业（出包 / 导入…）；
    //   出包在跑时别的款照样「开始游戏」（游戏槽并行），玩着时没出过 Mac 版的款照样「准备」（出包页）。手机作业在顶栏胶囊里看，不占主按钮
    private func homeReturnSlot(_ game: GameSummary) -> S2ArmLauncherModel.Slot? {
        if game.playable, model.canPlay(game.id) { return nil }
        if model.playBusy, game.playable || model.playHolds(game.id) { return .game }
        // 主槽在出 / 删 / 搬别的款：还没有 Mac 版的这款照样能准备 / 导出（出包页会排队），不把主按钮换成「查看任务」；这款自己、批次里还没轮到的款照旧回任务页
        if model.mainBusy, game.playable || !model.mainQueueable || model.mainHolds(game.id) || model.batchHolds(game.id) { return .main }
        return nil
    }
    /// 按款作业（删除 / 搬家）占着、此刻真的开不了：主按钮写它本来的动作并置灰，进度在页顶那一行。原先变成「查看任务」、点了没有反应
    private func homeSideBlocked(_ game: GameSummary) -> Bool {
        homeReturnSlot(game) == nil && model.sideBusy && (model.sideHolds(game.id) || (game.playable && !model.canPlay(game.id)))
    }
    private func homePrimaryBlocked(_ game: GameSummary) -> Bool {
        model.cloudSyncing || model.sgradeUpgrading(game.id) || homeSideBlocked(game)
    }
    /// 主按钮：排着队的款是次要样式的「取消排队」，其余是奶油色主动作
    @ViewBuilder private func homePrimaryButton(_ game: GameSummary) -> some View {
        if model.exportQueued(game.id) {
            Button { model.cancelQueuedExport(game.id) } label: { Label(loc.t("home.queue.cancel"), systemImage: "xmark") }
                .controllerButtonStyle(ConsolePillButtonStyle()).layoutPriority(2)
                .controllerID("hero.unqueue").controllerShortcut(.rightTrigger).controllerShortcutHintHidden()
        } else {
            let working = model.sgradeUpgrading(game.id) && !model.sgradeQueued(game.id)
            Button { homePrimary(game) } label: {
                if working { HeroPercentLabel(title: homePrimaryTitle(game), widest: Self.sgradeUpgradingTitle(0.88, txt), symbol: homePrimarySymbol(game)) }
                else { Label(homePrimaryTitle(game), systemImage: homePrimarySymbol(game)) }
            }
                .controllerButtonStyle(ConsolePlayButtonStyle(working: working)).layoutPriority(2)   // 0.7.3：窄窗先保主按钮整句，「更新这款」（1）其次，放不下的收成图标
                .disabled(homePrimaryBlocked(game))
                .busyHint(model, disabled: homeSideBlocked(game))
                .keyboardShortcut(.return, modifiers: [])
                .accessibilityLabel(homePrimaryTitle(game))
                .controllerID(Self.homePrimaryID(game)).controllerShortcut(.rightTrigger).controllerShortcutHintHidden()
        }
    }
    private func homePrimarySymbol(_ game: GameSummary) -> String {
        if homeReturnSlot(game) != nil { return "arrow.up.forward.app" }
        if game.playable { return model.cloudSyncing ? "arrow.triangle.2.circlepath" : "play.fill" }
        if game.iphoneReady { return "square.and.arrow.up" }
        return "shippingbox"
    }
    func homePrimaryTitle(_ game: GameSummary) -> String {
        if model.sgradeQueued(game.id) { return txt("sgrade.upgrade.queued") }   // 排在队里还没轮到：写「排队中」，不冒充在升
        if model.sgradeUpgrading(game.id) { return Self.sgradeUpgradingTitle(model.sgradeProgress(game.id), txt) }   // 这款在升 S 级优化：按钮上直接写进度，不另弹框
        if homeReturnSlot(game) != nil { return loc.t("home.currentTask") }
        if game.playable { return loc.t(model.cloudSyncing ? "s2arm.cloud.syncing" : "library.play") }
        if game.iphoneReady { return txt(Self.renews(game) ? "library.hero.renew" : "exportsheet.open") }
        return loc.t("home.prepare")
    }
    /// 主按钮的手柄 id：能玩 → 开始游戏；做过 iPhone 版 → 导出（免费账号装过的是续签）；都没有 → 出包（出包页）。
    ///   续签单独一个 id：主按钮是「续签」时旁边照样给「导出…」（续签只预勾原来那台，要装到另一台的玩家得有导出入口）
    static func homePrimaryID(_ game: GameSummary) -> String {
        game.playable ? "hero.play" : !game.iphoneReady ? "hero.export" : renews(game) ? "hero.renew" : "hero.exportSheet"
    }
    /// 免费账号装过的款：主按钮写「续签」
    static func renews(_ game: GameSummary) -> Bool { game.iphoneInstalledAt != nil && game.iphoneFree }
    /// 续签：点了就开始，重新签给当初装的那台，装机窗看进度（同总控台那颗「续签」；那台没连着时装机窗写原因、可重试）。
    ///   不知道当初是哪台、或要先重做 iPhone 版：打开导出确认页，由玩家选
    func openRenew(_ game: GameSummary) {
        guard let device = Self.renewDevice(game) else { model.openExportSheet(game.id, preselect: Self.renews(game) ? game.iphoneInstallDevice : nil); return }
        model.install(game, device: device); model.openTasks(kind: .install, gameID: game.id)
    }
    static func renewDevice(_ game: GameSummary) -> String? {
        renews(game) && game.iphoneExportable ? game.iphoneInstallDevice.flatMap { $0.isEmpty ? nil : $0 } : nil
    }
    /// 角标点了：选中这款，焦点移到「更新这款」
    func focusUpdate(_ game: GameSummary) {
        model.selectedID = game.id
        DispatchQueue.main.async { navigation.focus("hero.update") }   // 等详情区换成这款再落焦点
    }
    /// 「正在升级 xx%」；作业还没给出百分比 / 排队中写「正在升级…」
    static func sgradeUpgradingTitle(_ progress: Double?, _ txt: (String) -> String) -> String {
        guard let p = progress else { return txt("sgrade.upgrading.wait") }
        return txt("sgrade.upgrading").replacingOccurrences(of: "{0}", with: String(Int((p * 100).rounded(.down))))
    }
    func homePrimary(_ game: GameSummary) {
        if model.sgradeUpgrading(game.id) { return }   // 升级中不能开这款
        switch homeReturnSlot(game) {
        case .game?: model.playHidden = false; return
        case .main?, .phone?:
            guard let busy = model.session else { return }
            model.openTasks(kind: busy.kind, gameID: busy.gameID); return
        case .side?, nil: break
        }
        if game.location.state == "missing" { missingFor = game; return }
        if game.playable { model.play(game, uiLanguage: uiLanguage) }
        else if game.iphoneReady { openRenew(game) }
        else { model.exportFor = game.id }
    }
    func reconcileHomeSelection() {
        if consoleEnabled && model.consoleSelected { return }   // 首位卡选中着：不改
        let games = homeGames
        if !games.contains(where: { $0.id == model.selectedID }), let first = games.first { model.selectedID = first.id }
        if let id = navigation.focusedID, id.hasPrefix("card."), !games.contains(where: { "card." + $0.id == id }) {
            navigation.focus(games.first.map { "card." + $0.id } ?? "home.search")
        }
    }
    var showingHome: Bool {
        if model.showsWelcome || model.batchShown || model.tasksOpen || model.exportFor != nil { return false }
        if model.playVisible { return false }
        return true
    }
    func configurePadNavigation() {
        navigation.language = uiLanguage
        navigation.text = { loc.t($0) }
        navigation.defaultFocus = { showingHome ? homeSelectedCard ?? (model.games.isEmpty ? "home.addFirst" : nil) : nil }
        navigation.context = { showingHome ? "home" : model.showsWelcome ? "welcome" : "job.\((model.playVisible ? "play" : nil) ?? model.exportFor ?? model.session?.kind.rawValue ?? "")" }
        navigation.source.relayPath = { model.controller.phase == .ready && !model.controller.assigning ? model.controller.socketURL.path : nil }
        navigation.source.relayAllowed = { !model.playSessionActive && !model.controller.assigning }
        navigation.source.relayConnected = { model.controller.deviceCount > 0 }
        navigation.source.assignment = { model.controller.assignment }
        navigation.source.gen1Sideways = { model.controller.gen1Sideways($0) }
        navigation.source.gen1Paired = { model.controller.gen1Sideways($0, paired: true) }
        navigation.source.faceMapping = { model.controller.faceMaps.mapping(for: $0) }
        navigation.onAction = { action in
            if action == .back, !showingHome, !model.showsWelcome { model.goToLibrary(); return true }
            guard showingHome else { return false }
            switch action {
            case .previousGroup, .nextGroup:
                home.cycle(action == .previousGroup ? -1 : 1)
                navigation.focus("home.group." + home.group.rawValue)
                return true
            case .details: if let game = homeSelected { moreFor = game.id }; return true
            // 左右移动就是选中；焦点所在的卡片按 A = 主操作（同 ZR）
            case .confirm:
                if let game = homeSelected, navigation.focusedID == "card." + game.id { navigation.handle(.submit); return true }
            case .search, .filter:
                navigation.focus("home.search")
                navigation.activateFocused(); return true
            case .back:
                if showHomeSearch { showHomeSearch = false; navigation.focus("home.search") }
                else if !home.search.isEmpty { home.search = "" }
                else if let card = homeSelectedCard { navigation.focus(card) }
                return true
            default: break
            }
            if action == .up, navigation.focusedID?.hasPrefix("hero.") == true, let game = homeSelected {
                navigation.focus("card." + game.id); return true
            }
            // 左边的分页往上：正上方是品牌标志，要去的是右边那排图标里最近的一颗（右边几颗钮正上方就是图标，照位置走）
            if action == .up, navigation.focusedID?.hasPrefix("home.group.") == true, let icon = navigation.firstTopIcon {
                navigation.focus(icon); return true
            }
            if action == .down, let focused = navigation.focusedID,
               focused == "home.search" || focused == "home.refresh" || focused == "library.sgradeUpgrade" || focused.hasPrefix("home.group."),
               let card = homeSelectedCard {
                navigation.focus(card); return true
            }
            if action == .right, consoleEnabled, navigation.focusedID == "card." + S2ArmLauncherModel.consoleID, let first = homeGames.first {
                model.selectedID = first.id
                navigation.focus("card." + first.id); return true
            }
            guard let id = navigation.focusedID, id.hasPrefix("card."),
                  let index = homeGames.firstIndex(where: { "card." + $0.id == id }) else { return false }
            switch action {
            case .left, .right:
                let next = index + (action == .left ? -1 : 1)
                if homeGames.indices.contains(next) {
                    model.selectedID = homeGames[next].id
                    navigation.focus("card." + homeGames[next].id)
                } else if next < 0, consoleEnabled {   // 总控台固定在第一款左边
                    model.selectConsole()
                    navigation.focus("card." + S2ArmLauncherModel.consoleID)
                }
                return true
            case .down:
                let game = homeGames[index]
                navigation.focus(Self.homePrimaryID(game))
                return true
            case .up: navigation.focus("home.search"); return true
            default: return false
            }
        }
    }
}

private struct HomeControllerHint: View {
    @ObservedObject var presentation: PadPresentation
    let shortcut: PadShortcut
    let title: String
    var body: some View {
        HStack(spacing: 6) {
            PadGlyph(presentation.symbols[shortcut.displayed] ?? shortcut.displayed.symbol).font(.system(size: LauncherTheme.IconSize.row))
            Text(title).font(LauncherTheme.TypeStyle.caption)
        }.fixedSize()
    }
}

/// 角标里的小图标 + 字
struct ConsoleBadgeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.font(.system(size: LauncherTheme.IconSize.tiny, weight: .bold)); configuration.title }
    }
}

struct HomeCardSurface<Art: View, Badges: View>: View {
    let selected: Bool
    let focused: Bool
    let side: CGFloat
    /// 铺满卡片的画面：放大缩小时整张缩放，不重画
    @ViewBuilder let art: () -> Art
    /// 四角的小角标：大小不变，只跟着角走
    @ViewBuilder let badges: () -> Badges
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        // 选中的卡片一直有奶油色边框，焦点移走也不消失；手柄 / 键盘焦点停在它上面时才是粗的那条，看得出焦点在不在封面上
        let active = selected || focused
        let rimOpacity = selected ? 0.6 : (hovered ? 0.45 : 0.14)
        let rimColor: Color = active ? LauncherPalette.cream : .white
        Color.clear.modifier(HomeCardGrow(side: side, target: side, art: art(), frame: ZStack {
            badges()
            RoundedRectangle(cornerRadius: LauncherTheme.Radius.card)
                .strokeBorder(rimColor.opacity(rimOpacity), lineWidth: 1)
                .opacity(focused ? 0 : 1)
            if focused { LauncherFocusRing(radius: LauncherTheme.Radius.card).transition(.asymmetric(insertion: .opacity, removal: .identity)) }   // 离开时直接收掉：淡出中的视图停在原来的大小，会和缩小的卡片脱开
        }))
            .animation(reduceMotion ? nil : HomeCardGrowth.spring, value: selected)
            .scaleEffect(!reduceMotion && hovered && !active ? 1.03 : 1)
            .padding(4)
            .contentShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.large))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: focused)
            .onHover { hovered = $0 }
    }
}

enum HomeCardGrowth {
    static let scale: CGFloat = 1.36
    static let spring = Animation.spring(response: 0.30, dampingFraction: 0.84)   // 放大和旁边的平移用同一条，边才贴得住
}

/// 位子已经在终点（`target`），画面从原来的地方滑过去
private struct HomeCardShift: ViewModifier, Animatable {
    var shift: CGFloat
    let target: CGFloat
    var animatableData: CGFloat { get { shift } set { shift = newValue } }
    func body(content: Content) -> some View { content.offset(x: shift - target) }
}

/// 选中时放大、换走时缩回。只有边长这一个数在动，图、边框、焦点框、阴影、角标每一格都照当下的边长一起排：
/// 各自带动画的话快慢对不上，刚出现的焦点框还会直接画成放大后的大小，和卡片脱开。
/// 画面照放大后的大小只排一次，途中整张缩放：每一格都重排、重采样封面会掉格
private struct HomeCardGrow<Art: View, Frame: View>: ViewModifier, Animatable {
    var side: CGFloat
    let target: CGFloat
    let art: Art
    let frame: Frame
    var animatableData: CGFloat { get { side } set { side = newValue } }
    func body(content: Content) -> some View {
        content.frame(width: side, height: side)
            .background(alignment: .topLeading) { art.frame(width: target, height: target).scaleEffect(side / target, anchor: .topLeading).frame(width: side, height: side, alignment: .topLeading) }
            .clipShape(RoundedRectangle(cornerRadius: LauncherTheme.Radius.card))
            .overlay { frame }
            .background { HomeCardShadow() }
    }
}

/// 卡片四周的阴影（样子同 launcherArtShadow）：一张事先画好的图，只伸长中间那段。用 `.shadow` 的话系统每一格都要按卡片内容重算，
/// 换游戏、卡片放大缩小的途中会来不及画，阴影不见了又出现
private struct HomeCardShadow: View {
    private static let reach: CGFloat = 36, corner: CGFloat = LauncherTheme.Radius.card + 28
    private static let image: CGImage? = {
        let side = (reach + corner) * 2 + 2, scale: CGFloat = 2
        guard let context = CGContext(data: nil, width: Int(side * scale), height: Int(side * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let card = CGPath(roundedRect: rect.insetBy(dx: reach, dy: reach), cornerWidth: LauncherTheme.Radius.card, cornerHeight: LauncherTheme.Radius.card, transform: nil)
        context.addRect(rect); context.addPath(card); context.clip(using: .evenOdd)   // 中间挖空：半透明的卡片底下不会变黑
        context.setShadow(offset: CGSize(width: 0, height: -4 * scale), blur: 20 * scale, color: NSColor.black.withAlphaComponent(0.35).cgColor)   // 阴影的数值不跟着 scaleBy 放大
        context.addPath(card); context.setFillColor(.black); context.fillPath()
        return context.makeImage()
    }()
    var body: some View {
        let cap = Self.reach + Self.corner
        if let image = Self.image {
            Image(decorative: image, scale: 2).resizable(capInsets: EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap))
                .padding(-Self.reach).allowsHitTesting(false)
        }
    }
}

/// 将桌面鼠标的垂直滚轮事件转为首页封面横排的横向滚动，方便无触控板用户浏览全部游戏。
private struct HorizontalWheelScroll: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {}
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.stopObserving() }

    final class Host: NSView {
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handle(event) ?? event
            }
        }
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let scrollView = enclosingScrollView,
                  let window = scrollView.window,
                  event.window === window,
                  !scrollView.isHiddenOrHasHiddenAncestor,
                  abs(event.scrollingDeltaY) > 0.01,
                  abs(event.scrollingDeltaX) < abs(event.scrollingDeltaY) else {
                return event
            }
            let point = scrollView.convert(event.locationInWindow, from: nil)
            guard scrollView.bounds.contains(point) else { return event }
            let clipView = scrollView.contentView
            guard let documentView = scrollView.documentView else { return event }
            let maxX = max(0, documentView.frame.width - clipView.bounds.width)
            guard maxX > 0 else { return event }
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 24
            let current = clipView.bounds.origin
            let nextX = min(max(0, current.x - delta), maxX)
            guard abs(nextX - current.x) > 0.01 else { return event }
            clipView.scroll(to: NSPoint(x: nextX, y: current.y))
            scrollView.reflectScrolledClipView(clipView)
            return nil
        }
        func stopObserving() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        deinit { stopObserving() }
    }
}

/// 游戏库标题行「…」弹出的菜单（游戏库级动作）。菜单项是一张表（id / 标题 / 图标 / 动作）：界面照表画，单测直接核表里有哪几项、点了发出什么作业，
///   不用在桌面上开窗（离屏 NSHostingView 读不到无障碍树）
struct HomeMoreMenu: View {
    struct Item {
        let id: String, title: String, symbol: String
        let disabled: Bool
        let action: () -> Void
    }
    @ObservedObject var model: S2ArmLauncherModel
    let loc: Localizer
    let dismiss: () -> Void

    var items: [Item] {
        let lang = loc.lang.sharedCode
        return [
            Item(id: "home.refresh", title: loc.t("s2arm.library.refresh"), symbol: "arrow.clockwise", disabled: model.loading) { [model] in model.refresh() },
            // 不连手机、不经总控台：组不带游戏的通用 S2Arm.ipa 放进「S2Arm 游戏包」（作业 installUpdate + mode export → export_shell_ipa），
            //   给 LiveContainer / SideStore / AltStore 自签（11-21 维护者；同总控台「别的工具装的」那台手机下的同名按钮）
            Item(id: "home.batch", title: loc.t("task.batch"), symbol: "shippingbox", disabled: model.games.isEmpty) { [model] in model.openBatchSetup() },
            Item(id: "home.exportShellIpa", title: BackendText.launcherText("console.button.exportShellIpa", language: lang), symbol: "square.and.arrow.up",
                 disabled: false) { [model] in model.updatePhone(acceptStale: false, repack: [], language: lang, mode: "export") },
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items, id: \.id) { item in
                Button { dismiss(); item.action() } label: {
                    MoreMenuRowLabel(title: item.title, symbol: item.symbol)
                }
                .controllerButtonStyle(.plain).controllerRingRadius(LauncherTheme.Focus.rowRadius).controllerID(item.id).disabled(item.disabled)
            }
        }
        .padding(8).fixedSize().font(LauncherTheme.TypeStyle.body).launcherText().preferredColorScheme(.dark)
    }
}
