// swift-tools-version: 6.0
// 示例 App：只给开发者看界面、走流程，不进 S2Arm.app。单向依赖 frontend / adapter，没有别的包依赖它；用法见 README.md
import PackageDescription

let package = Package(
    name: "S2ArmDemo", platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../frontend"), .package(path: "../adapter")],
    targets: [.executableTarget(name: "S2ArmDemo", dependencies: [.product(name: "NX2AppleUI", package: "frontend"), .product(name: "S2ArmAppleAdapter", package: "adapter")],
                                linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])])],
    swiftLanguageModes: [.v5])
