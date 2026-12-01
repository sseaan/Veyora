// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Veyora",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Veyora", targets: ["VeyoraApp"]),
        .library(name: "VeyoraCore", targets: ["VeyoraCore"]),
    ],
    targets: [
        .target(
            name: "VeyoraCore",
            path: "Sources/VeyoraCore"
        ),
        .executableTarget(
            name: "VeyoraApp",
            dependencies: ["VeyoraCore"],
            path: "Sources/VeyoraApp"
        ),
        .testTarget(
            name: "VeyoraCoreTests",
            dependencies: ["VeyoraCore"],
            path: "Tests/VeyoraCoreTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
