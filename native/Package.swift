// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "yap-helper",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.7")
    ],
    targets: [
        .target(
            name: "DiveCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "yap-helper",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                "DiveCore",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "yap-helper-tests",
            dependencies: ["yap-helper", "DiveCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
