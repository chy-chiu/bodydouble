// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "BodyDouble",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "BodyDoubleCore", targets: ["BodyDoubleCore"]),
        .executable(name: "bodydouble-sim", targets: ["BodyDoubleSim"]),
        .executable(name: "bodydouble-menu-app", targets: ["BodyDoubleMenuApp"]),
        .executable(name: "bodydouble-native-host", targets: ["BodyDoubleNativeHost"]),
        .executable(name: "bodydouble-mcp", targets: ["BodyDoubleMCP"])
    ],
    targets: [
        .target(name: "BodyDoubleCore"),
        .executableTarget(
            name: "BodyDoubleSim",
            dependencies: ["BodyDoubleCore"]
        ),
        .executableTarget(
            name: "BodyDoubleMenuApp",
            dependencies: ["BodyDoubleCore"]
        ),
        .executableTarget(
            name: "BodyDoubleNativeHost",
            dependencies: ["BodyDoubleCore"]
        ),
        .executableTarget(
            name: "BodyDoubleMCP",
            dependencies: ["BodyDoubleCore"]
        ),
        .testTarget(
            name: "BodyDoubleCoreTests",
            dependencies: ["BodyDoubleCore"]
        )
    ]
)
