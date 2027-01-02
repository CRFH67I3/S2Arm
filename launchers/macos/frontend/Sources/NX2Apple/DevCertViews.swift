// S2Arm（不是上游文件）：导入开发者证书弹窗和证书详情（v0.2.4，作业层 pack/jobs/devcert.py）。签名方式三选一在 SigningMethods。
//   弹窗：拖进或选 .p12 与 .mobileprovision，输密码，点导入；失败原因留在弹窗里，成了自动关。
//   选证书窗（#487）：一台设备第一次连上、几张证书里没给它选过时，问这台用哪张；也可当场导入一张新的给它。
//   描述文件缺权限（分发证书的 devcert_distribution 拒导入；只缺内核两项的 devcert_entitlements 照常导入）：逐条列缺项，同一页直接给
//   「复制给证书发放人的话」（作业层 requestText）和「改用 Apple ID 登录」（切到 Apple ID 签名并打开登录面板），不让玩家自己去找。
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NXCore
import NXModel
import NXLauncher
import S2ArmAppleAdapter

private func sx(_ loc: Localizer, _ id: String) -> String { BackendText.launcherText("export.sign." + id, language: loc.lang.sharedCode) }

/// 「我的证书」详情：团队、包名、到期、设备，换 / 加 / 删都在这里
struct DevCertDetailsSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    var onAppleLogin: () -> Void = {}
    @EnvironmentObject var loc: Localizer
    @Environment(\.dismiss) private var dismiss
    private enum Panel: Identifiable {
        case add, replace, choose(DevCertChoice)
        var id: String { switch self { case .add: "add"; case .replace: "replace"; case .choose(let c): c.id } }
    }
    @State private var panel: Panel?
    @State private var confirmDelete = false
    @State private var loginAfter = false
    /// 几张证书时「删除证书」只删这台在用的那张
    private var many: Bool { (model.devCert?.certs.count ?? 0) > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(loc.t("s2arm.sign.cert")).launcherSheetHeader()
            LauncherSheetScroll { if let cert = model.devCert?.cert { details(cert) } }
            LauncherSheetFooter {
                // 这台还没选证书（几张里挑不出）：上面显示的是缺省那张，不在这里换 / 删它，免得动到别的设备在用的
                if model.devCert?.needsChoice != true {
                    Button(sx(loc, "delete"), icon: "trash") { confirmDelete = true }.controllerButtonStyle(LauncherSecondaryButtonStyle(accent: LauncherPalette.danger))
                        .controllerID("export.sign.delete")
                }
                Spacer()
                Button(loc.t("action.close"), icon: "xmark") { dismiss() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerShortcut(.back).controllerID("export.sign.close")
            }
        }
        .launcherSheet(.form, height: nil)
        .sheet(item: $panel, onDismiss: { if loginAfter { loginAfter = false; onAppleLogin(); dismiss() } }) { p in
            Group {
                switch p {
                case .add: DevCertSheet(model: model, add: true, onAppleLogin: { loginAfter = true })
                case .replace: DevCertSheet(model: model, onAppleLogin: { loginAfter = true })
                case .choose(let choice): DevCertChooseSheet(model: model, choice: choice, close: { panel = nil })
                }
            }
            .environmentObject(loc)
        }
        .alert(loc.t("s2arm.cert.delete.title").replacingOccurrences(of: "{0}", with: model.devCert?.cert.map { $0.teamName.isEmpty ? $0.teamId : $0.teamName } ?? ""), isPresented: $confirmDelete) {
            Button(loc.t("s2arm.cert.delete.action"), role: .destructive) { model.deleteDevCert(entry: many ? model.devCert?.cert?.entry : nil) }
            Button(sx(loc, "sheet.cancel"), role: .cancel) {}
        } message: { Text(loc.t(many ? "s2arm.cert.delete.noteOne" : "s2arm.cert.delete.note")) }
        .onChange(of: model.devCert?.imported) { if $0 != true { dismiss() } }   // 删光了：没有东西可看
    }

    private func details(_ c: DevCertInfo) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            // 超过四项的只读信息排两栏：标签在上、值在下；相关的两项并排
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: LauncherTheme.Space.medium, alignment: .topLeading)], alignment: .leading, spacing: LauncherTheme.Space.large) {
                line(sx(loc, "team"), [c.teamName, c.teamId].filter { !$0.isEmpty }.joined(separator: " · "))
                line(sx(loc, "bundle"), c.bundleId)
                line(sx(loc, "certExpires"), c.certExpires)
                line(sx(loc, "profileExpires"), c.profileExpires)
            }
            line(sx(loc, "devices"), devices(c), wraps: true)
            ForEach(c.blocking, id: \.self) { t in
                Label(loc.backend(t), systemImage: "xmark.octagon").font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.danger).launcherWrap()
            }
            ForEach(c.warnings, id: \.self) { t in
                Label(loc.backend(t), systemImage: "exclamationmark.triangle").font(LauncherTheme.TypeStyle.caption).foregroundStyle(LauncherPalette.warning).launcherWrap()
            }
            if !c.requestText.isEmpty || c.distribution {
                DevCertFixActions(request: c.requestText, idPrefix: "export.sign") { onAppleLogin(); dismiss() }
            }
            certActions
        }
        .accessibilityIdentifier("export.sign.details")
    }

    /// 三件事各一行：给这台改用别的 / 换成新文件 / 再加一张。原先三颗按钮并排，其中两颗都叫「更换证书…」
    private var certActions: some View {
        let device = model.selectedDevice, here = device?["udid"] as? String != nil, unchosen = model.devCert?.needsChoice == true
        let name = device?["name"] as? String ?? ""
        return CardGroup("") {
            CardDivider(always: true)
            if many || here {
                CardRow(here && !name.isEmpty ? name : "iPhone", detail: loc.t(!here ? "s2arm.cert.use.offline" : unchosen ? "s2arm.cert.use.unchosen" : "s2arm.cert.use.note")) {
                    action("s2arm.cert.use.action", id: "change") { chooseForDevice() }.disabled(!here)
                }
                CardDivider(always: true)
            }
            if !unchosen {
                CardRow(loc.t("s2arm.cert.replace.title"), detail: loc.t("s2arm.cert.replace.note")) {
                    action("s2arm.cert.replace.action", id: "replace") { panel = .replace }
                }
                CardDivider(always: true)
            }
            CardRow(loc.t("s2arm.cert.add.title"), detail: loc.t("s2arm.cert.add.note")) {
                action("s2arm.cert.add.action", id: "add") { panel = .add }
            }
        }
    }

    /// 三颗同宽（取最长的那句）
    private func action(_ key: String, id: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            ZStack {
                ForEach(["s2arm.cert.use.action", "s2arm.cert.replace.action", "s2arm.cert.add.action"], id: \.self) { Label(loc.t($0), systemImage: $0 == "s2arm.cert.use.action" ? "checkmark" : $0 == "s2arm.cert.add.action" ? "plus" : "arrow.left.arrow.right").opacity($0 == key ? 1 : 0).accessibilityHidden($0 != key) }
            }
        }
        .controllerButtonStyle(LauncherSecondaryButtonStyle()).controllerID("export.sign." + id).accessibilityLabel(loc.t(key))
    }

    private func chooseForDevice() {
        Task { if let choice = await model.devCertChoiceForSelected() { panel = .choose(choice) } }
    }

    private func devices(_ c: DevCertInfo) -> String {
        if c.allDevices { return sx(loc, "devices.all") }
        let key = c.deviceListed == nil ? "devices.unknown" : c.deviceListed == true ? "devices.listed" : "devices.missing"
        return sx(loc, key).replacingOccurrences(of: "{0}", with: String(c.deviceCount))
    }

    private func line(_ k: String, _ v: String, wraps: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(LauncherTheme.TypeStyle.detail).foregroundStyle(.secondary)
            Text(v.isEmpty ? "-" : v).font(LauncherTheme.TypeStyle.detailStrong).textSelection(.enabled)
                .lineLimit(wraps ? nil : 1).truncationMode(.middle).launcherWrap().launcherTooltip(v)
        }
    }
}

struct DevCertSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    /// true = 加一张（不顶掉在用的）；device 给了 = 导入后给这台选它（选证书窗里导入）
    var add = false
    var device: String? = nil
    @EnvironmentObject var loc: Localizer
    /// 失败是分发证书描述文件时「改用 Apple ID 登录」：告诉外层收起后开登录面板
    var onAppleLogin: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var p12 = ""
    @State private var profile = ""
    @State private var password = ""
    @State private var working = false
    @State private var failure: String?
    @State private var failureCode: String?
    @State private var failureRequest = ""
    @State private var adopted: String?
    /// 正拖着的文件会放进哪几格（p12 / profile）
    @State private var dropping: Set<String> = []

    var body: some View {
        // 标题、按钮固定，中间可滚：失败说明很长、窗口又矮时才会滚
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(sx(loc, "sheet.title")).launcherSheetHeader()
            ScrollViewReader { proxy in
                LauncherSheetScroll { fields.id("fields") }
                    // 结果（成功 / 失败）写在表单最下面：矮窗口里滚过去，不让人以为没反应
                    .onChange(of: (adopted ?? "") + (failure ?? "")) { _ in withAnimation { proxy.scrollTo("fields", anchor: .bottom) } }
            }
            LauncherSheetFooter {
                if working {
                    LauncherSpinner()
                    Text(sx(loc, "sheet.working")).font(LauncherTheme.TypeStyle.detail).launcherProcessing()
                }
                Spacer()
                if adopted != nil {   // 已交给 Apple ID 签名、证书已存好：只留「完成」，免得「取消」看着像撤销、「导入」灰着不知道还要干嘛
                    Button(loc.t("action.close"), icon: "xmark") { dismiss() }
                        .controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.rightTrigger, .back)
                        .accessibilityIdentifier("export.sign.sheet.done")
                } else {
                    Button(sx(loc, "sheet.cancel"), icon: "xmark") { dismiss() }.controllerButtonStyle(LauncherSecondaryButtonStyle()).keyboardShortcut(.cancelAction).controllerShortcut(.back)
                    Button(sx(loc, "sheet.import"), icon: "square.and.arrow.down") { start() }
                        .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                        .disabled(working || p12.isEmpty)
                        .accessibilityIdentifier("export.sign.sheet.import")
                }
            }
        }
        .launcherSheet(.compact, height: nil)
        // 拖到弹窗哪里都行，两个文件一起拖也行：按扩展名放进对的那一格，别的文件不收
        .onDrop(of: [.fileURL], delegate: CertDrop(targets: $dropping, enabled: !working) { take($0) })
    }

    private func take(_ urls: [URL]) {
        let found = CertDrop.sort(urls)
        if let url = found["p12"] { p12 = url.path }
        if let url = found["profile"] { profile = url.path }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.large) {
            pick(loc.t("s2arm.cert.p12"), path: $p12, id: "p12")
            pick(loc.t("s2arm.cert.profile"), tip: Self.profileTip(loc), path: $profile, id: "profile")   // #2015：只选 .p12 也能导入
            row(sx(loc, "sheet.password"), info: sx(loc, "sheet.passwordNote"), id: "password") {
                SecureField("", text: $password).textFieldStyle(LauncherTextFieldStyle())
                    .accessibilityLabel(sx(loc, "sheet.password")).controllerID("export.sign.sheet.password")
            }
            if let adopted {   // 只选 .p12、交给 Apple ID 签名成了：留在弹窗里说清（不切签名方式）
                Text(loc.backend(adopted)).font(LauncherTheme.TypeStyle.detail).launcherWrap()
                    .accessibilityIdentifier("export.sign.sheet.adopted")
            }
            if let failure {
                Text(loc.backend(failure)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).launcherWrap()
                    .accessibilityIdentifier("export.sign.sheet.failure")
                if failureCode == "devcert_distribution" || !failureRequest.isEmpty {
                    DevCertFixActions(request: failureRequest, idPrefix: "export.sign.sheet") { password = ""; onAppleLogin(); dismiss() }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func start() {
        working = true; failure = nil; failureCode = nil; failureRequest = ""; adopted = nil
        Task {
            let why = await model.importDevCert(p12: p12, profile: profile, password: password, add: add, device: device)
            working = false
            if let why, why.adopted { adopted = why.text; password = "" }
            else if let why { failure = why.text; failureCode = why.code; failureRequest = why.request } else { password = ""; dismiss() }
        }
    }

    /// 描述文件：做什么用、什么时候可以不选（作业层 devcert.adopt）、什么时候要选、去哪里拿
    static func profileTip(_ loc: Localizer) -> LauncherTipContent {
        func k(_ id: String) -> String { loc.t("s2arm.cert.profileTip." + id) }
        return LauncherTipContent(title: loc.t("s2arm.cert.profile"), foot: k("foot"), rows: ["use", "skip", "need", "from"].map { (k($0), k($0 + ".value")) })
    }

    /// 名字在上（说明收在 ⓘ 里），要填的在下占满整行：名字多长都不挤
    private func row<Field: View>(_ title: String, info: String, tip: LauncherTipContent? = nil, id: String, @ViewBuilder field: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: LauncherTheme.Space.small) {
            HStack(spacing: LauncherTheme.Space.info) {
                Text(title).launcherLabel()
                if !info.isEmpty {
                    LauncherInfoTip(text: info, id: "export.sign.sheet." + id + ".info", content: tip ?? LauncherTipContent(title: title, note: info))
                        .frame(height: LauncherTheme.IconSize.button)
                }
            }
            HStack(spacing: LauncherTheme.Space.medium) { field() }
        }
    }

    /// 整格是一颗按钮：拖文件进来，或点它（手柄、键盘停在上面按确认也行）打开文件面板；选好了写文件名
    private func pick(_ title: String, tip: LauncherTipContent? = nil, path: Binding<String>, id: String) -> some View {
        row(title, info: tip?.text ?? "", tip: tip, id: id) {
            let empty = path.wrappedValue.isEmpty, types = CertDrop.types[id] ?? [], name = (path.wrappedValue as NSString).lastPathComponent
            Button {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
                panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
                if LauncherWindowPresenter.current.runPanel(panel) == .OK, let url = panel.url, CertDrop.sort([url])[id] != nil { path.wrappedValue = url.path }
            } label: {
                HStack(spacing: LauncherTheme.Space.medium) {
                    Image(systemName: empty ? "square.and.arrow.down" : "doc").font(.system(size: LauncherTheme.IconSize.row, weight: .medium))
                        .foregroundStyle(empty ? LauncherTheme.Colors.secondary : LauncherTheme.Colors.text).frame(width: 20)
                    Text(empty ? loc.t("s2arm.cert.drop").replacingOccurrences(of: "{0}", with: "." + types[0]) : name)
                        .foregroundStyle(empty ? LauncherTheme.Colors.secondary : LauncherTheme.Colors.text).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !empty { Text(loc.t("s2arm.cert.change")).foregroundStyle(LauncherTheme.Colors.secondary).lineLimit(1).fixedSize() }
                }
                .font(LauncherTheme.TypeStyle.detail)
            }
            .controllerButtonStyle(CertFileStyle(targeted: dropping.contains(id), empty: empty)).disabled(working)
            .launcherTooltip(path.wrappedValue)
            .accessibilityLabel(title).accessibilityValue(name)
            .controllerID("export.sign.sheet.choose." + id).accessibilityIdentifier("export.sign.sheet.choose." + id)
        }
    }
}

/// 证书弹窗收哪些文件。拖着还没放下就先看扩展名：不是 .p12 / .pfx / .mobileprovision 的不亮框，松手也不收
struct CertDrop: DropDelegate {
    static let types = ["p12": ["p12", "pfx"], "profile": ["mobileprovision"]]
    @Binding var targets: Set<String>
    let enabled: Bool
    let take: ([URL]) -> Void

    /// 每格放哪个文件；认不得的扩展名不在里面
    static func sort(_ urls: [URL]) -> [String: URL] {
        var found: [String: URL] = [:]
        for url in urls { if let id = types.first(where: { $0.value.contains(url.pathExtension.lowercased()) })?.key { found[id] = url } }
        return found
    }
    private var dragged: Set<String> {
        let urls = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return Set(Self.sort(urls).keys)
    }
    func validateDrop(info: DropInfo) -> Bool { enabled && !dragged.isEmpty }
    func dropEntered(info: DropInfo) { targets = dragged }
    func dropExited(info: DropInfo) { targets = [] }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
    func performDrop(info: DropInfo) -> Bool {
        targets = []
        LauncherView.fileURLs(info.itemProviders(for: [.fileURL]), take)
        return true
    }
}

/// 放文件的一格：没选时虚线框，文件拖过来时变亮；选好了换成实线
private struct CertFileStyle: ButtonStyle, PadRingShaped {
    let targeted: Bool, empty: Bool
    var padRingRadius: CGFloat { LauncherTheme.Metrics.controlRadius }
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: LauncherTheme.Metrics.controlRadius, style: .continuous), hot = hovered && enabled
        configuration.label
            .padding(.horizontal, LauncherTheme.Space.large)
            .frame(maxWidth: .infinity, minHeight: 52, maxHeight: 52)
            .background(targeted || configuration.isPressed ? LauncherTheme.Colors.active : hot ? LauncherTheme.Colors.hover : LauncherTheme.Colors.card, in: shape)
            .overlay(shape.strokeBorder(targeted ? LauncherTheme.Colors.focus : empty ? LauncherTheme.Colors.borderStrong : LauncherTheme.Colors.border,
                                        style: StrokeStyle(lineWidth: targeted ? 1.5 : 1, dash: empty ? [7, 5] : [])))
            .launcherHoverEdge(shape, on: hot && !targeted)
            .opacity(enabled ? 1 : 0.55)
            .contentShape(shape)
            .animation(.easeOut(duration: 0.15), value: targeted)
            .onHover { hovered = $0 }
    }
}

/// 「这台用哪张证书」（#487）：每张一行（团队 · 描述文件名、到期日），右边标「正在使用」或「不含这台设备」；这台现装的 App 是哪张签的就预选哪张。
///   选的那张包名和这台现装的不同 → 写明会另装一个 S2Arm；选了不管这台的 → 再确认一次（装不上）。也可当场导入一张新的给这台。
struct DevCertChooseSheet: View {
    @ObservedObject var model: S2ArmLauncherModel
    let choice: DevCertChoice
    /// 从证书详情里打开时由那一层收起；缺省是首页自动弹的那个
    var close: (() -> Void)?
    @EnvironmentObject var loc: Localizer
    @State private var picked: String?
    @State private var working = false
    @State private var failure: String?
    @State private var confirmUnlisted = false
    @State private var importing = false

    private var certs: [DevCertEntry] { choice.status.certs }
    private var current: DevCertEntry? { certs.first { $0.entry == picked } }
    private var installedBundle: String? { certs.first { $0.installedHere }?.bundleId }
    /// 选的这张包名和这台现装的不同：会另装一个
    private var differs: Bool { installedBundle.map { installed in current.map { $0.bundleId != installed } ?? false } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LauncherSheetHeading(loc.t("s2arm.cert.choose.title"), subtitle: choice.name.isEmpty ? "iPhone / iPad" : choice.name).launcherSheetHeader()
            LauncherSheetScroll {
                VStack(alignment: .leading, spacing: LauncherTheme.Space.medium) {
                    HStack(spacing: LauncherTheme.Space.medium) {
                        Text(loc.t("s2arm.cert.imported")).font(LauncherTheme.TypeStyle.card)
                        Spacer(minLength: 0)
                        Button(loc.t("s2arm.cert.import"), icon: "square.and.arrow.down") { importing = true }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                            .accessibilityIdentifier("export.sign.choose.import")
                    }
                    VStack(spacing: 0) { ForEach(certs) { c in if c.id != certs.first?.id { CardDivider() }; row(c) } }.launcherList()
                    if differs {
                        LauncherWarning(loc.t("s2arm.cert.newApp"), sx(loc, "choose.newApp")).accessibilityIdentifier("export.sign.choose.newApp")
                    }
                    if let failure {
                        Text(loc.backend(failure)).font(LauncherTheme.TypeStyle.detail).foregroundStyle(LauncherPalette.danger).launcherWrap()
                    }
                }
            }
            LauncherSheetFooter {
                Spacer()
                Button(sx(loc, "choose.later"), icon: "clock") { finish() }.controllerButtonStyle(LauncherSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction).controllerShortcut(.back)
                Button(sx(loc, "choose.use"), icon: "checkmark") { if current?.deviceListed == false { confirmUnlisted = true } else { use() } }
                    .controllerButtonStyle(LauncherPrimaryButtonStyle()).keyboardShortcut(.defaultAction).controllerShortcut(.rightTrigger)
                    .disabled(working || current == nil)
                    .accessibilityIdentifier("export.sign.choose.use")
            }
        }
        .launcherSheet(.compact, height: 223 + CGFloat(max(1, certs.count)) * 68 + (differs ? 58 : 0) + 40)   // 几张证书就几行；多到放不下时表单内滚
        .onAppear { picked = picked ?? choice.status.chosen ?? (certs.first { $0.installedHere } ?? certs.first { $0.deviceListed == true } ?? certs.first)?.entry }
        .onChange(of: model.connectedDevices.contains { $0["udid"] as? String == choice.udid }) { here in if !here { finish() } }   // 这台拔走了：不再问
        .alert(sx(loc, "choose.notListed"), isPresented: $confirmUnlisted) {
            Button(sx(loc, "choose.anyway"), role: .destructive) { use() }
            Button(sx(loc, "sheet.cancel"), role: .cancel) {}
        }
        .sheet(isPresented: $importing) { DevCertSheet(model: model, add: true, device: choice.udid).environmentObject(loc) }
    }

    private func finish() { if let close { close() } else { model.devCertChoice = nil } }

    private func use() {
        guard let entry = picked else { return }
        working = true; failure = nil
        Task {
            failure = await model.chooseDevCert(entry, for: choice.udid)
            if failure == nil { finish() }
            working = false
        }
    }

    private func row(_ c: DevCertEntry) -> some View {
        DevCertChoiceRow(entry: c, on: c.entry == picked) { picked = c.entry }
    }
}

private struct DevCertChoiceRow: View {
    let entry: DevCertEntry
    let on: Bool
    let select: () -> Void
    @EnvironmentObject var loc: Localizer
    @Environment(\.padControls) private var padControls
    @State private var focused = false

    var body: some View {
        let id = "export.sign.choose.row." + entry.entry
        Button(action: select) {
            HStack(spacing: 12) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").font(.system(size: LauncherTheme.IconSize.button, weight: .semibold)).frame(width: 16, height: 16)
                    .foregroundStyle(on ? LauncherPalette.cream : .secondary)
                    .launcherTooltip(entry.bundleId, placement: .above, shown: focused && !entry.bundleId.isEmpty, delay: 0.5)
                VStack(alignment: .leading, spacing: LauncherTheme.Space.xSmall) {
                    Text([entry.teamName.isEmpty ? entry.teamId : entry.teamName, entry.profileName].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(LauncherTheme.TypeStyle.section).lineLimit(1)
                    Text(entry.profileExpires.isEmpty ? entry.bundleId : loc.t("s2arm.cert.expires").replacingOccurrences(of: "{0}", with: entry.profileExpires))
                        .font(LauncherTheme.TypeStyle.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: LauncherTheme.Space.small)
                if entry.deviceListed == false && !entry.allDevices {
                    LauncherStateTag(loc.t("s2arm.cert.notListed"), warning: true).fixedSize()
                } else if entry.installedHere {
                    LauncherStateTag(sx(loc, "choose.installed")).fixedSize()
                }
            }
            .launcherRow(interactive: true)
        }
        .controllerButtonStyle(.launcherRow)
        .controllerID(id)
        .background { if !entry.bundleId.isEmpty, let navigation = padControls as? LauncherPadNavigation { TooltipFocusWatch(navigation: navigation, id: id, focused: $focused) } }
    }
}

/// 描述文件缺权限的两条出路（导入失败页、证书详情共用）：复制给证书发放人的话（按界面语言翻好再复制）/ 改用 Apple ID 登录
struct DevCertFixActions: View {
    let request: String
    let idPrefix: String
    let onAppleLogin: () -> Void
    @EnvironmentObject var loc: Localizer
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            if !request.isEmpty {
                Button(sx(loc, copied ? "copied" : "copyRequest"), icon: "doc.on.doc") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(loc.backend(request), forType: .string); copied = true
                }
                .controllerButtonStyle(LauncherSecondaryButtonStyle())
                .accessibilityIdentifier(idPrefix + ".copyRequest")
            }
            Button(sx(loc, "useAppleId"), icon: "person.crop.circle") { onAppleLogin() }
                .controllerButtonStyle(LauncherPrimaryButtonStyle())
                .accessibilityIdentifier(idPrefix + ".useAppleId")
        }
        .onChange(of: request) { _ in copied = false }
    }
}
