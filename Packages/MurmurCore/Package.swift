// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MurmurCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MurmurCore", targets: ["MurmurCore"]),
    ],
    targets: [
        // Optimized even in Debug: the keyboard runs the pinyin decoder on every keystroke, and
        // unoptimized it is ~10x slower.
        .target(name: "MurmurCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .testTarget(name: "MurmurCoreTests", dependencies: ["MurmurCore"]),
    ]
)
