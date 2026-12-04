// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "UsageBar",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "UsageBar", targets: ["UsageBar"])
    ],
    targets: [
        .target(name: "UsageBarCore", resources: [.process("Resources")]),
        .executableTarget(name: "UsageBar", dependencies: ["UsageBarCore"]),
        .executableTarget(name: "UsageBarProbe", dependencies: ["UsageBarCore"]),
        .testTarget(name: "UsageBarCoreTests", dependencies: ["UsageBarCore"])
    ]
)
