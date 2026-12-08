// swift-tools-version: 6.0

import Foundation
import PackageDescription

let cltTestingPluginPath = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let activeToolchainIsCLT: Bool = {
    let env = ProcessInfo.processInfo.environment
    if let developerDir = env["DEVELOPER_DIR"], !developerDir.isEmpty {
        return developerDir == "/Library/Developer/CommandLineTools"
            || developerDir.hasPrefix("/Library/Developer/CommandLineTools/")
    }
    if let sdkRoot = env["SDKROOT"], !sdkRoot.isEmpty {
        return sdkRoot.hasPrefix("/Library/Developer/CommandLineTools/")
    }
    return false
}()

// Work around Swift 6.4 CLT swiftbuild intermittently omitting TestingMacros plugin path.
let testSwiftSettings: [SwiftSetting] =
    activeToolchainIsCLT && FileManager.default.fileExists(atPath: cltTestingPluginPath)
    ? [.unsafeFlags(["-plugin-path", cltTestingPluginPath])]
    : []

let package = Package(
    name: "MikoPet",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "MikoSpeedCore", targets: ["MikoSpeedCore"]),
        .library(
            name: "MikoPetCore",
            targets: ["MikoPetCore"]
        ),
        .executable(
            name: "MikoPet",
            targets: ["MikoPet"]
        ),
    ],
    targets: [
        .target(name: "MikoSpeedCore", path: "Sources/MikoSpeedCore"),
        .target(name: "MikoMotion"),
        .target(name: "MikoVideoCore"),
        .target(name: "MikoVideo", dependencies: ["MikoVideoCore", "MikoMotion"]),
        .target(
            name: "MikoPetCore",
            path: "Sources/MikoPetCore"
        ),
        .executableTarget(
            name: "MikoPet",
            dependencies: ["MikoPetCore", "MikoSpeedCore", "MikoVideo", "MikoVideoCore"],
            path: "Sources/MikoPet"
        ),
        .testTarget(
            name: "MikoPetTests",
            dependencies: ["MikoPet", "MikoPetCore", "MikoSpeedCore", "MikoMotion", "MikoVideo", "MikoVideoCore"],
            path: "Tests/MikoPetTests",
            swiftSettings: testSwiftSettings
        ),
    ]
)
