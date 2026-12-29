// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import Foundation
import IOKit

/// 手机的数据线插上 / 拔下：看是 iPhone / iPad 还是开了 USB 调试的安卓手机。只读系统的 USB 登记表，不打开设备、不需要 adb。
///   开始看的时候已经插着的不报（进总控台本来就会现查一次）
final class PhoneUSBWatch {
    typealias Kind = S2ArmLauncherModel.ConsolePlatform
    private final class Rule {
        let kind: Kind, attached: Bool, report: (Kind, Bool) -> Void
        var primed = false
        init(_ kind: Kind, _ attached: Bool, _ report: @escaping (Kind, Bool) -> Void) { self.kind = kind; self.attached = attached; self.report = report }

        /// 迭代器要取空才会报下一次
        func drain(_ found: io_iterator_t) {
            var hit = false
            while case let service = IOIteratorNext(found), service != 0 {
                hit = hit || kind == .android || PhoneUSBWatch.isAppleMobile(IORegistryEntryCreateCFProperty(service, "USB Product Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String)
                IOObjectRelease(service)
            }
            if hit, primed { report(kind, attached) }
            primed = true
        }
    }
    private var port: IONotificationPortRef?
    private var rules: [Rule] = []
    private var iterators: [io_iterator_t] = []

    /// 苹果的 USB 设备里只认 iPhone / iPad（键盘、耳机、显示器也是同一个厂商号）
    static func isAppleMobile(_ product: String?) -> Bool { product.map { $0.hasPrefix("iPhone") || $0.hasPrefix("iPad") } ?? false }

    private static func matching(_ kind: Kind) -> CFDictionary? {
        let match = IOServiceMatching(kind == .iphone ? "IOUSBHostDevice" : "IOUSBHostInterface") as NSMutableDictionary?
        // 安卓认 adb 自己的接口（厂商类 255 / 子类 66 / 协议 1），不用列各家厂商号；只插线充电、没开调试的没有这个接口
        for (key, value) in kind == .iphone ? ["idVendor": 0x05ac] : ["bInterfaceClass": 255, "bInterfaceSubClass": 66, "bInterfaceProtocol": 1] { match?[key] = value }
        return match
    }

    /// `report` 在主线程上叫。返回四条通知是不是都登记上了
    @discardableResult func start(_ report: @escaping (Kind, Bool) -> Void) -> Bool {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return false }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        for kind in [Kind.iphone, .android] {
            for attached in [true, false] {
                let rule = Rule(kind, attached, report); var found: io_iterator_t = 0
                let status = IOServiceAddMatchingNotification(port, attached ? kIOFirstMatchNotification : kIOTerminatedNotification, Self.matching(kind),
                                                              { context, found in Unmanaged<Rule>.fromOpaque(context!).takeUnretainedValue().drain(found) },
                                                              Unmanaged.passUnretained(rule).toOpaque(), &found)
                guard status == KERN_SUCCESS else { NSLog("S2Arm PhoneUSBWatch: %d", status); continue }
                rules.append(rule); iterators.append(found); rule.drain(found)
            }
        }
        return rules.count == 4
    }

    deinit {
        iterators.forEach { IOObjectRelease($0) }
        if let port { IONotificationPortDestroy(port) }
    }
}
