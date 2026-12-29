// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WhisperBar",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "WhisperBar", targets: ["WhisperBar"]),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.1.1"),
        .package(url: "https://github.com/jimmystridh/codex-sdk-swift.git", exact: "0.1.0"),
    ],
    targets: [
        .executableTarget(
            name: "WhisperBar",
            dependencies: [
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "SpeakerKit", package: "argmax-oss-swift"),
                .product(name: "CodexSDK", package: "codex-sdk-swift"),
            ],
            path: "Sources/WhisperBar",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency"),
            ]),
        .testTarget(
            name: "WhisperBarTests",
            dependencies: ["WhisperBar"],
            path: "Tests",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency"),
            ]),
    ])
