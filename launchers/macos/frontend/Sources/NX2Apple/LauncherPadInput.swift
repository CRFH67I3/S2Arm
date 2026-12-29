// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import AppKit
import GameController
import LauncherPadBridge
import NXLauncher

enum LauncherPadAction: String, Equatable {
    case left, right, up, down, confirm, submit, back, details, filter, previousGroup, nextGroup, pageUp, search, menu, scrollUp, scrollDown
}

struct LauncherPadInput: Equatable {
    // The standard Npad button order, also used by the Switch helper's relay.
    var buttons: UInt64 = 0
    var x: Float = 0
    var y: Float = 0
    var rightY: Float = 0
    var neutral: Bool { buttons == 0 && abs(x) < 0.55 && abs(y) < 0.55 && abs(rightY) < 0.55 }

    /// sideways：系统合成的一对一代 Joy-Con 里，拆成单只玩家（横握）的那几侧（0 左 / 1 右）。系统照竖着拿的一对报，这里转成横握；
    ///   转法同 NS2LauncherController.padAction，拆成单只后唯一的摇杆当左摇杆
    static func system(_ pad: GCExtendedGamepad, mapping: ControllerFaceMapping = .identity, sideways: Set<Int> = []) -> Self {
        var input = Self(x: pad.leftThumbstick.xAxis.value, y: pad.leftThumbstick.yAxis.value, rightY: pad.rightThumbstick.yAxis.value)
        if sideways.contains(0) { (input.x, input.y) = (-input.y, input.x) }
        if sideways.contains(1) {
            let x = pad.rightThumbstick.yAxis.value, y = -pad.rightThumbstick.xAxis.value
            if abs(x) > abs(input.x) { input.x = x }
            if abs(y) > abs(input.y) { input.y = y }
            input.rightY = 0
        }
        let face = sideways.contains(1) ? [1, 3, 0, 2] : [0, 1, 2, 3]   // 右只横握：印着 A B X Y 的四颗在 下 左 右 上 = B Y A X
        let buttons: [(GCControllerButtonInput?, Int)] = [(pad.buttonA, face[0]), (pad.buttonB, face[1]), (pad.buttonX, face[2]), (pad.buttonY, face[3]),
            (pad.leftShoulder, 6), (pad.rightShoulder, 7), (pad.leftTrigger, 8), (pad.rightTrigger, 9),
            (pad.buttonMenu, 10), (pad.buttonOptions, 11)]
        for (button, bit) in buttons where button?.isPressed == true { input.buttons |= 1 << bit }
        if sideways.contains(0) {   // 左只横握：方向键当四颗面键，下 左 右 上 = A B X Y
            let x = pad.dpad.xAxis.value, y = pad.dpad.yAxis.value
            for (pressed, bit) in [(y < -0.5, 0), (x < -0.5, 1), (x > 0.5, 2), (y > 0.5, 3)] where pressed { input.buttons |= 1 << bit }
        }
        input.buttons = mapping.apply(input.buttons)
        if sideways.contains(0) { return input }
        if pad.dpad.xAxis.value < -0.5 { input.buttons |= 1 << 12 }
        if pad.dpad.xAxis.value > 0.5 { input.buttons |= 1 << 14 }
        if pad.dpad.yAxis.value > 0.5 { input.buttons |= 1 << 13 }
        if pad.dpad.yAxis.value < -0.5 { input.buttons |= 1 << 15 }
        return input
    }

    /// 系统合成的一对一代 Joy-Con 里只属于某一侧的键和摇杆（0 左 / 1 右）：两只都拆成单只时，用它认是哪一只在按。只看有没有动，不转横握
    static func half(_ pad: GCExtendedGamepad, side: Int) -> Self {
        let stick = side == 0 ? pad.leftThumbstick : pad.rightThumbstick
        let own: [GCControllerButtonInput?] = side == 0
            ? [pad.dpad.left, pad.dpad.right, pad.dpad.up, pad.dpad.down, pad.leftShoulder, pad.leftTrigger, pad.buttonOptions]
            : [pad.buttonA, pad.buttonB, pad.buttonX, pad.buttonY, pad.rightShoulder, pad.rightTrigger, pad.buttonMenu]
        var input = Self(x: stick.xAxis.value, y: stick.yAxis.value)
        for (bit, button) in own.enumerated() where button?.isPressed == true { input.buttons |= 1 << UInt64(bit) }
        return input
    }

    /// 只有通用物理描述的单只一代 Joy-Con（没有 extendedGamepad：系统只连着一只时就这样给）。系统已照横握报：A / B / X / Y 在下 / 左 / 右 / 上
    ///   （同 SystemControllers.switchLabel），唯一的摇杆是「Direction Pad」；upright = 和另一只登记成一对（竖握），转回竖着拿
    static func isSingleGen1(_ controller: GCController) -> Bool {
        controller.extendedGamepad == nil && PlayerAssignment.gen1Sides(controller.vendorName ?? controller.productCategory).count == 1
            && controller.physicalInputProfile.buttons[GCInputButtonA] != nil
    }
    static func single(_ profile: GCPhysicalInputProfile, side: Int, mapping: ControllerFaceMapping = .identity, upright: Bool = false) -> Self {
        let stick = profile.dpads[GCInputDirectionPad] ?? profile.dpads[GCInputLeftThumbstick]
        let x = stick?.xAxis.value ?? 0, y = stick?.yAxis.value ?? 0
        let face = !upright ? [1, 3, 0, 2] : side == 1 ? [0, 1, 2, 3] : [12, 13, 15, 14]
        var input = !upright ? Self(x: x, y: y) : side == 1 ? Self(rightY: x) : Self(x: y, y: -x)
        for (name, bit) in [(GCInputButtonA, face[0]), (GCInputButtonB, face[1]), (GCInputButtonX, face[2]), (GCInputButtonY, face[3]),
                            (GCInputLeftShoulder, 6), (GCInputRightShoulder, 7), (GCInputButtonMenu, 10)] where profile.buttons[name]?.isPressed == true {
            input.buttons |= 1 << UInt64(bit)
        }
        input.buttons = mapping.apply(input.buttons)
        return input
    }

    /// HID 兜底手柄（#1151，LauncherPadBridge/HIDPads.m）：按键已是 Npad 位（含十字键 12–15），摇杆 Y 向上为正
    static func hid(_ pad: s2a_launcher_hid_pad, mapping: ControllerFaceMapping) -> Self {
        Self(buttons: mapping.apply(UInt64(pad.buttons)), x: Float(pad.lx) / 32767, y: Float(pad.ly) / 32767, rightY: Float(pad.ry) / 32767)
    }
    /// 读哪些兜底手柄（纯函数，单测）：GameController 已列出同名的那只让位（同 HIDFallbackPads.listed、宿主 s2a_hidg_route），不读两遍
    static func fallback(_ hid: [s2a_launcher_hid_pad], system: [String]) -> [s2a_launcher_hid_pad] {
        let known = Set(system.map { $0.lowercased() })
        return hid.filter { !known.contains(hidName($0).lowercased()) }
    }
    static func hidName(_ pad: s2a_launcher_hid_pad) -> String {
        withUnsafeBytes(of: pad.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

/// Buttons are edge triggered; only directions/scroll repeat. A held button must
/// be released after activation/reconnection, so returning from a game cannot launch it again.
struct LauncherPadRepeater {
    /// 摇杆快弹放手后的反向回弹（snapback）防抖窗口；只限类比摇杆，十字键不受影响
    private static let snapbackWindow: TimeInterval = 0.12
    private var previous: UInt64 = 0
    private var direction: LauncherPadAction?
    private var directionFromStick = false
    private var snapbackBlocked: LauncherPadAction?
    private var snapbackUntil: TimeInterval = 0
    private var scroll: LauncherPadAction?
    private var repeatAt: TimeInterval = 0
    private var scrollAt: TimeInterval = 0
    private var waitingForNeutral = true

    private static func opposite(_ action: LauncherPadAction) -> LauncherPadAction? {
        switch action {
        case .left: return .right
        case .right: return .left
        case .up: return .down
        case .down: return .up
        default: return nil
        }
    }

    mutating func reset() { self = Self() }
    mutating func actions(_ input: LauncherPadInput, time: TimeInterval) -> [LauncherPadAction] {
        if waitingForNeutral {
            if input.neutral { waitingForNeutral = false }
            return []
        }
        let pressed = input.buttons & ~previous
        previous = input.buttons
        if pressed & (1 << 1) != 0 { return [.back] }
        let mappings: [(Int, LauncherPadAction)] = [(0, .confirm), (1, .back), (2, .filter), (3, .details), (6, .previousGroup), (7, .nextGroup),
            (8, .pageUp), (9, .submit), (10, .menu), (11, .search)]
        var result = mappings.compactMap { pressed & (1 << $0.0) != 0 ? $0.1 : nil }
        let b = input.buttons
        var dpad: LauncherPadAction?
        if b & (1 << 12) != 0 { dpad = .left }
        else if b & (1 << 14) != 0 { dpad = .right }
        else if b & (1 << 13) != 0 { dpad = .up }
        else if b & (1 << 15) != 0 { dpad = .down }

        var next: LauncherPadAction?
        var fromStick = false
        if let dpad {
            next = dpad
            snapbackBlocked = nil
        } else {
            let mag = max(abs(input.x), abs(input.y))
            let candidate: LauncherPadAction? = mag > 0.30
                ? (abs(input.x) > abs(input.y) ? (input.x > 0 ? .right : .left) : (input.y > 0 ? .up : .down))
                : nil
            // 按住同一方向才沿用 0.30 迟滞；换方向或刚起推一律要过 0.55，防止回弹跨中线误触发
            let continuing = directionFromStick && candidate != nil && candidate == direction
            if let candidate, continuing || mag > 0.55 {
                if directionFromStick, let prev = direction, candidate == Self.opposite(prev) {
                    // 单帧直接跨过中心点弹到反方向：记进回弹窗口并忽略
                    snapbackBlocked = candidate
                    snapbackUntil = time + Self.snapbackWindow
                } else if candidate == snapbackBlocked && time < snapbackUntil {
                    // 刚松手后的短窗口内，忽略弹簧反冲
                } else {
                    next = candidate
                    fromStick = true
                    snapbackBlocked = nil
                }
            } else if directionFromStick, let prev = direction {
                snapbackBlocked = Self.opposite(prev)
                snapbackUntil = time + Self.snapbackWindow
            }
        }
        if next != direction {
            direction = next; directionFromStick = fromStick; repeatAt = time + 0.36
            if let next { result.append(next) }
        } else if let next, time >= repeatAt {
            result.append(next); repeatAt = time + 0.095
        }
        let nextScroll: LauncherPadAction? = abs(input.rightY) > 0.55 ? (input.rightY > 0 ? .scrollUp : .scrollDown) : nil
        if let nextScroll, nextScroll != scroll || time >= scrollAt { result.append(nextScroll); scrollAt = time + 0.09 }
        scroll = nextScroll
        return result
    }
}

/// Reads system controller values without replacing anyone's input handlers.
/// The private Switch socket is held only while the launcher owns input.
@MainActor final class LauncherPadSource {
    var receive: (LauncherPadAction) -> Void = { _ in }
    var relayPath: () -> String? = { nil }
    var relayAllowed: () -> Bool = { true }
    var controllers: () -> [GCController] = { GCController.controllers() }
    var relayConnected: () -> Bool = { false }
    var assignment: () -> PlayerAssignment = { PlayerAssignment() }
    var faceMapping: (ControllerFaceFamily) -> ControllerFaceMapping = { _ in .identity }
    /// 系统合成的那只一代 Joy-Con 里哪几侧已拆成单只玩家（横握）
    var gen1Sideways: (PlayerAssignment.SystemKey) -> Set<Int> = { _ in [] }
    /// 系统分开给的单只一代 Joy-Con 里哪几侧已登记成一对（竖握）
    var gen1Paired: (PlayerAssignment.SystemKey) -> Set<Int> = { _ in [] }
    var isActive: () -> Bool = { NSApp.isActive }
    var updatePresentation: (Bool, [PadShortcut: String]) -> Void = { _, _ in }
    var refresh: () -> Void = {}
    /// HID 兜底手柄（#1151）：启动器在前台时开着读，失焦（游戏在前台）就关，免得和游戏里的宿主同读
    var hidOpen: () -> Void = { s2a_launcher_hid_open() }
    var hidClose: () -> Void = { s2a_launcher_hid_close() }
    var hidPads: () -> [s2a_launcher_hid_pad] = {
        var out = [s2a_launcher_hid_pad](repeating: s2a_launcher_hid_pad(), count: 8)
        let n = Int(s2a_launcher_hid_read(&out, Int32(out.count)))
        return Array(out.prefix(max(0, n)))
    }
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var client: OpaquePointer?
    private var relay = s2a_launcher_pad_sample()
    private var retryAt: TimeInterval = 0
    private var lastPacketAt: TimeInterval = 0
    private var token = ""
    private var repeater = LauncherPadRepeater()
    private let notifications: NotificationCenter
    private var announced: [ObjectIdentifier: GCController] = [:]
    private var disconnected = Set<ObjectIdentifier>()

    init(notifications: NotificationCenter = .default) { self.notifications = notifications }

    func start() {
        guard observers.isEmpty else { return }
        observers.append(notifications.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.resume() }
        })
        observers.append(notifications.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.pause() }
        })
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let controller = note.object as? GCController else { return }
                    let id = ObjectIdentifier(controller)
                    if note.name == .GCControllerDidConnect {
                        self.announced[id] = controller; self.disconnected.remove(id)
                    } else {
                        self.announced[id] = nil; self.disconnected.insert(id)
                    }
                    self.refreshPresentation()
                }
            })
        }
        refreshPresentation()
        if NSApp.isActive { resume() }
    }
    func stop() {
        pause()
        for observer in observers { notifications.removeObserver(observer) }
        observers.removeAll()
        announced.removeAll(); disconnected.removeAll()
    }
    func releaseRelay() {
        if let client { s2a_launcher_pad_close(client) }
        client = nil; relay = .init(); repeater.reset(); token = ""
        refreshPresentation()
    }
    /// Connection notifications can precede the system enumeration (or remove
    /// a device before enumeration catches up). Preserve that authoritative edge.
    private func currentControllers() -> [GCController] {
        let listed = controllers()
        let ids = Set(listed.map(ObjectIdentifier.init))
        for id in ids { announced[id] = nil }
        let current = listed.filter { !disconnected.contains(ObjectIdentifier($0)) } + Array(announced.values)
        let idsToRead = Set(SystemControllers.snapshot(current).map(\.id))
        return current.filter { idsToRead.contains(ObjectIdentifier($0)) }
    }
    func refreshPresentation() {
        let pads = currentControllers()
        publishPresentation(pads, hid: fallbackPads(pads))
        refresh()
    }
    /// 哪只手柄：提示跟着最后按过键、或明显推过摇杆的那只
    ///   system 的 side：系统合成的一对两只都拆开时，是哪一侧在按（0 左 / 1 右）；direct：分配玩家时面板直接读到的那只，side = 横握的哪一侧
    private enum Device: Hashable { case system(ObjectIdentifier, side: Int?), hid(String), relay, direct(side: Int?) }
    private var active: Device?
    private var seen: [Device: (buttons: UInt64, pushed: Bool)] = [:]
    /// 新按下的键、摇杆刚推过 0.55 才算用过；按着不放和轻微飘移都不算
    private func note(_ device: Device, _ state: LauncherPadInput) {
        let pushed = max(abs(state.x), abs(state.y), abs(state.rightY)) > 0.55
        if let before = seen[device], state.buttons & ~before.buttons != 0 || (pushed && !before.pushed) { active = device }
        seen[device] = (state.buttons, pushed)
    }
    /// 分配玩家中，二代 Joy-Con 和系统没接手的一代不经这里读：面板读到按键时告诉这里是哪一种，提示才跟得上
    func pressedDirectly(side: Int?) { active = .direct(side: side); refreshPresentation() }
    private static func keyed(_ pads: [GCController]) -> [(pad: GCController, key: PlayerAssignment.SystemKey)] {
        var sameName: [String: Int] = [:]
        return pads.map { controller in
            let name = controller.vendorName ?? controller.productCategory
            let index = sameName[name, default: 0]; sameName[name] = index + 1   // 同名第几只：没有扩展档的也数，同 SystemControllers.keys
            return (controller, .init(name: name, index: index))
        }
    }
    private func fallbackPads(_ pads: [GCController]) -> [s2a_launcher_hid_pad] {
        LauncherPadInput.fallback(hidPads(), system: SystemControllers.snapshot(pads).map(\.name))
    }
    private func publishPresentation(_ pads: [GCController], hid: [s2a_launcher_hid_pad]) {
        let ids = Set(pads.map(ObjectIdentifier.init)), names = Set(hid.map(LauncherPadInput.hidName))
        func present(_ device: Device) -> Bool {
            switch device {
            case .system(let id, _): return ids.contains(id)
            case .hid(let name): return names.contains(name)
            case .relay: return relay.ready != 0
            case .direct: return !relayAllowed()   // 面板关了就回到平常的读法
            }
        }
        seen = seen.filter { present($0.key) }
        if let active, !present(active) { self.active = nil }
        let players = assignment()
        var system: GCController?
        var relayed = false, half: Int?, held = players.primarySideways   // half：合成的一对里正在用的那侧；held：连接程序那边横握的是哪一侧
        switch active {
        case .system(let id, let side): system = pads.first { ObjectIdentifier($0) == id }; half = side
        case .direct(let side): relayed = true; held = side
        case .relay: relayed = true
        case .hid: break
        case nil:
            system = players.primarySystem(in: pads)
            if system == nil {
                relayed = players.primaryIsNintendo || relayConnected() || relay.ready != 0
                if !relayed { system = pads.first }
            }
        }
        var symbols: [PadShortcut: String] = [:]
        if let system, let key = Self.keyed(pads).first(where: { $0.pad === system })?.key {
            let family = ControllerFaceFamily.of(system)
            let split = system.extendedGamepad != nil ? gen1Sideways(key) : []
            // 两只都拆开：标正在按的那只；还没按过键时照玩家 1 那只
            let sideways = system.extendedGamepad != nil ? (split.count == 2 ? half ?? players.primarySideways ?? 0 : split.first) : LauncherPadInput.isSingleGen1(system) && gen1Paired(key).isEmpty ? PlayerAssignment.gen1Sides(key.name)[0] : nil
            if family == .other, let pad = system.extendedGamepad { symbols = faceMapping(family).symbols(asking: pad) }
            else { symbols = faceMapping(family).symbols(for: family, sideways: sideways) }
            // 两只一代都连着、系统合成一个：不报 SL / SR，清空用这只自己的肩键，确认用左只的 − / 右只的 +
            if system.extendedGamepad != nil, let sideways {
                symbols[.leftTrigger] = sideways == 0 ? "l.rectangle.roundedtop" : "r.rectangle.roundedtop"
                symbols[.rightTrigger] = sideways == 0 ? "minus.circle" : "plus.circle"
            }
        } else if relayed || !hid.isEmpty {
            symbols = faceMapping(.nintendo).symbols(for: .nintendo, sideways: !relayed ? nil : relay.ready == 0 ? held : relay.sideways == 0 ? nil : Int(relay.sideways) - 1,
                                                          unknown: !relayed && (hid.first { active == .hid(LauncherPadInput.hidName($0)) } ?? hid.first)?.pro == 0)
        }
        updatePresentation(!pads.isEmpty || !hid.isEmpty || relayConnected() || relay.ready != 0, symbols)
    }
    private func pause() { timer?.invalidate(); timer = nil; releaseRelay(); hidClose() }
    private func resume() {
        guard timer == nil else { return }
        repeater.reset(); hidOpen()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        RunLoop.main.add(t, forMode: .modalPanel)
        timer = t
    }
    func tick(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard isActive() else { pause(); return }
        if !relayAllowed() { if client != nil { releaseRelay() } }
        else {
            if client == nil, now >= retryAt, let path = relayPath() {
                client = path.withCString { s2a_launcher_pad_open($0) }; retryAt = now + 1
            }
            if let client {
                let result = s2a_launcher_pad_poll(client, &relay)
                if result < 0 { releaseRelay(); retryAt = now + 1 }
                else if result > 0 { lastPacketAt = now }
                else if relay.ready != 0, now - lastPacketAt > 0.25 { relay = .init() }
            }
        }
        let pads = currentControllers()
        let players = assignment()
        let primary = players.primarySystem(in: pads)
        let hid = fallbackPads(pads)
        var input = LauncherPadInput()
        var controllerTokens: [String] = []
        for (controller, key) in Self.keyed(pads) {
            let mapping = faceMapping(ControllerFaceFamily.of(controller))
            let state: LauncherPadInput, id = ObjectIdentifier(controller)
            var split = false
            if let pad = controller.extendedGamepad {
                let sideways = gen1Sideways(key)
                controllerTokens.append("\(ObjectIdentifier(controller)):\(mapping.code):\(sideways.sorted())")
                state = .system(pad, mapping: mapping, sideways: sideways)
                split = sideways.count == 2
                if split { for side in [0, 1] { note(.system(id, side: side), .half(pad, side: side)) } }
            } else if LauncherPadInput.isSingleGen1(controller) {
                let upright = !gen1Paired(key).isEmpty
                controllerTokens.append("\(ObjectIdentifier(controller)):\(mapping.code):\(upright)")
                state = .single(controller.physicalInputProfile, side: PlayerAssignment.gen1Sides(key.name)[0], mapping: mapping, upright: upright)
            } else { continue }
            if !split { note(.system(id, side: nil), state) }
            input.buttons |= state.buttons
            if abs(state.x) > abs(input.x) { input.x = state.x }
            if abs(state.y) > abs(input.y) { input.y = state.y }
            if abs(state.rightY) > abs(input.rightY) { input.rightY = state.rightY }
        }
        let nintendoMapping = faceMapping(.nintendo)
        // HID 兜底手柄：Switch 样式（Pro 协议）与按位置映射的通用手柄，按键都已是任天堂语义的 Npad 位，同 NS2 中继用任天堂映射
        for pad in hid {
            controllerTokens.append("hid:\(LauncherPadInput.hidName(pad))")
            let state = LauncherPadInput.hid(pad, mapping: nintendoMapping)
            note(.hid(LauncherPadInput.hidName(pad)), state)
            input.buttons |= state.buttons
            if abs(state.x) > abs(input.x) { input.x = state.x }
            if abs(state.y) > abs(input.y) { input.y = state.y }
            if abs(state.rightY) > abs(input.rightY) { input.rightY = state.rightY }
        }
        if relay.ready != 0 {
            note(.relay, .init(buttons: relay.buttons, x: relay.x, y: relay.y, rightY: relay.right_y))
            input.buttons |= nintendoMapping.apply(relay.buttons)
            if abs(relay.x) > abs(input.x) { input.x = relay.x }
            if abs(relay.y) > abs(input.y) { input.y = relay.y }
            if abs(relay.right_y) > abs(input.rightY) { input.rightY = relay.right_y }
        }
        publishPresentation(pads, hid: hid)
        refresh()
        let nextToken = controllerTokens.joined(separator: ",")
            + ":\(relay.ready):\(relay.epoch):\(nintendoMapping.code):\(primary.map { String(describing: ObjectIdentifier($0)) } ?? ""):\(players.generation)"
        if token != nextToken { token = nextToken; repeater.reset() }
        for action in repeater.actions(input, time: now) { receive(action) }
    }
    deinit {
        timer?.invalidate()
        for observer in observers { notifications.removeObserver(observer) }
        if let client { s2a_launcher_pad_close(client) }
    }
}
