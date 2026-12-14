// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Diskmap",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "Diskmap", targets: ["Diskmap"]),
    ],
    targets: [
        .target(name: "DiskmapCore"),
        .target(name: "DiskmapUI", dependencies: ["DiskmapCore"]),
        .executableTarget(name: "Diskmap", dependencies: ["DiskmapUI"]),
        .executableTarget(name: "diskmap-bench", dependencies: ["DiskmapCore"]),
        .executableTarget(name: "diskmap-mcp", dependencies: ["DiskmapCore"]),
        .testTarget(name: "DiskmapTests", dependencies: ["DiskmapCore", "DiskmapUI"], exclude: ["Snapshots", "Fixtures"]),
    ]
)
