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
        .package(url: "https://github.com/argmaxinc/WhisperKit", from: "0.9.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio", from: "0.7.9"),
    ],
    targets: [
        .executableTarget(
            name: "WhisperBar",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit"),
                .product(name: "FluidAudio", package: "FluidAudio"),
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
