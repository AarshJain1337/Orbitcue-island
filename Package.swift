// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "NovaIsland",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "NovaIsland", targets: ["NovaIsland"]),
        .executable(name: "nova-bridge", targets: ["NovaBridge"]),
        .executable(name: "nova-checks", targets: ["NovaCoreTests"])
    ],
    targets: [
        .target(name: "NovaCore"),
        .target(name: "NovaCodex", dependencies: ["NovaCore"]),
        .executableTarget(name: "NovaIsland", dependencies: ["NovaCore", "NovaCodex"]),
        .executableTarget(name: "NovaBridge", dependencies: ["NovaCore"]),
        .executableTarget(name: "NovaCoreTests", dependencies: ["NovaCore", "NovaCodex"], path: "Tests/NovaCoreTests")
    ]
)
