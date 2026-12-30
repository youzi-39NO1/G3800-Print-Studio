// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "G3800PrintStudio",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "G3800Core", targets: ["G3800Core"]),
        .executable(name: "G3800PrintStudio", targets: ["G3800PrintStudio"]),
        .executable(name: "G3800SelfTest", targets: ["G3800SelfTest"])
    ],
    targets: [
        .target(
            name: "G3800Core",
            path: "Sources/G3800Core",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "G3800PrintStudio",
            dependencies: ["G3800Core"],
            path: "Sources/G3800PrintStudio",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "G3800SelfTest",
            dependencies: ["G3800Core"],
            path: "Sources/G3800SelfTest",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
