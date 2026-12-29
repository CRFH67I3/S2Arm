// S2Arm（不是上游文件）：启动设置页的分组在 Mac 上自己排，不能漏掉定义表里的项
import XCTest
import S2ArmAppleAdapter
@testable import NX2AppleUI

final class LaunchLayoutTests: XCTestCase {
    /// 定义表里的每一项都刚好出现一次；以后新加、还没排的项落到「进阶」
    func testEveryMacSettingHasOnePlace() throws {
        let all = try GameSettingsSpec.macItems().map(\.id) + ["addedLater"]
        let shown = LaunchLayout.sgrade + LaunchLayout.groups.flatMap { LaunchLayout.rows($0.id, all: all) }
        XCTAssertEqual(shown.count, Set(shown).count, "同一项出现了两次")
        XCTAssertEqual(Set(all).subtracting(shown), ["vsSpeakers", "vsHeadphones"], "只有两项虚拟环绕合成一行")
        XCTAssertTrue(LaunchLayout.rows("advanced", all: all).contains("addedLater"))
    }

    func testSurroundFollowsTheOutputDevice() {
        XCTAssertEqual(LaunchLayout.surround(device: "headphones"), "vsHeadphones")
        XCTAssertEqual(LaunchLayout.surround(device: "builtin"), "vsSpeakers")
        XCTAssertNil(LaunchLayout.surround(device: "auto"))
        XCTAssertNil(LaunchLayout.surround(device: nil))
    }
}
