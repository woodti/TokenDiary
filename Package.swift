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
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
    ],
    targets: [
        .target(name: "TokenDiaryCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(
            name: "TokenDiary",
            dependencies: ["TokenDiaryCore", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "TokenDiaryCoreTests", dependencies: ["TokenDiaryCore"]),
    ]
)
