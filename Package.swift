// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TokenUsage",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "TokenUsageCore", targets: ["TokenUsageCore"]),
        .executable(name: "TokenUsage", targets: ["TokenUsage"]),
    ],
    targets: [
        .target(name: "TokenUsageCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "TokenUsage", dependencies: ["TokenUsageCore"]),
        .testTarget(name: "TokenUsageCoreTests", dependencies: ["TokenUsageCore"]),
    ]
)
