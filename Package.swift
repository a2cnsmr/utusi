// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Utusi",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Utusi", targets: ["Utusi"]),
        // 他のアプリ（hassha）からも使う
        .library(name: "UtusiCore", targets: ["UtusiCore"]),
    ],
    targets: [
        .target(name: "UtusiCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "Utusi", dependencies: ["UtusiCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "UtusiCoreTests", dependencies: ["UtusiCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
