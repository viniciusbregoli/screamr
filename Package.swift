// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Screamr",
    platforms: [.macOS("14.4")],
    products: [
        .executable(name: "Screamr", targets: ["Screamr"]),
        .executable(name: "screamr-mcp", targets: ["ScreamrMCP"]),
    ],
    dependencies: [
        // On-device speaker embeddings (Core ML) for recognizing people across meetings.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.17.7"),
    ],
    targets: [
        .target(
            name: "ScreamrCore",
            path: "Sources/ScreamrCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Screamr",
            dependencies: ["ScreamrCore", .product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/Screamr",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "ScreamrMCP",
            dependencies: ["ScreamrCore"],
            path: "Sources/ScreamrMCP",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "ScreamrTests", dependencies: ["Screamr", "ScreamrCore"]),
        .testTarget(name: "ScreamrMCPTests", dependencies: ["ScreamrMCP", "ScreamrCore"]),
    ]
)
