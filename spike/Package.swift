// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UtusiSpike",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(name: "UtusiSpike", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
