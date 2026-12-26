// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TokenDiary",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "TokenDiaryCore", targets: ["TokenDiaryCore"]),
        .executable(name: "TokenDiary", targets: ["TokenDiary"]),
    ],
    targets: [
        .target(name: "TokenDiaryCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "TokenDiary", dependencies: ["TokenDiaryCore"]),
        .testTarget(name: "TokenDiaryCoreTests", dependencies: ["TokenDiaryCore"]),
    ]
)
