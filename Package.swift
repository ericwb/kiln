// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Kiln",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "KilnCore"),
        .executableTarget(name: "Kiln", dependencies: ["KilnCore"]),
        .executableTarget(name: "kiln-selftest", dependencies: ["KilnCore"], path: "Sources/SelfTest"),
    ],
    swiftLanguageModes: [.v5]
)
