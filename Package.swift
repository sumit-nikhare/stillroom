// swift-tools-version: 5.10
import PackageDescription

// No third-party packages, on purpose: nothing here may bring its own networking.
let package = Package(
    name: "Stillroom",
    platforms: [.macOS(.v14)],
    products: [.library(name: "StillroomCore", targets: ["StillroomCore"])],
    targets: [
        .target(name: "StillroomCore", swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]),
        .executableTarget(name: "Stillroom", dependencies: ["StillroomCore"], swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]),
        .testTarget(name: "StillroomTests", dependencies: ["Stillroom", "StillroomCore"]),
        .testTarget(name: "StillroomCoreTests", dependencies: ["StillroomCore"], exclude: ["FakeEngine.c"]),
    ]
)
