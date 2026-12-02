// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MikoPet",
    platforms: [
        .macOS(.v14),
    ],
    products: [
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
        .target(
            name: "MikoPetCore",
            path: "Sources/MikoPetCore"
        ),
        .executableTarget(
            name: "MikoPet",
            dependencies: ["MikoPetCore"],
            path: "Sources/MikoPet"
        ),
        .testTarget(
            name: "MikoPetTests",
            dependencies: ["MikoPetCore"],
            path: "Tests/MikoPetTests",
            swiftSettings: [
                // Work around Swift 6.4 CLT swiftbuild intermittently omitting TestingMacros plugin path.
                .unsafeFlags([
                    "-plugin-path",
                    "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing",
                ]),
            ]
        ),
    ]
)
