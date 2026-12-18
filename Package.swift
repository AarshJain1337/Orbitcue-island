// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "OrbitCue",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "OrbitCue", targets: ["OrbitCue"]),
        .executable(name: "orbitcue-bridge", targets: ["OrbitCueBridge"]),
        .executable(name: "orbitcue-checks", targets: ["OrbitCueCoreTests"])
    ],
    targets: [
        .target(name: "OrbitCueCore"),
        .target(name: "OrbitCueCodex", dependencies: ["OrbitCueCore"]),
        .executableTarget(name: "OrbitCue", dependencies: ["OrbitCueCore", "OrbitCueCodex"]),
        .executableTarget(name: "OrbitCueBridge", dependencies: ["OrbitCueCore"]),
        .executableTarget(name: "OrbitCueCoreTests", dependencies: ["OrbitCueCore", "OrbitCueCodex"], path: "Tests/OrbitCueCoreTests")
    ]
)
