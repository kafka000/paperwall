// swift-tools-version:6.2.3
import PackageDescription

let package = Package(
    name: "Paperwall",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", .upToNextMajor(from: "1.0.0")),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.0"),
    ],
    targets: [
        .target(name: "PaperwallCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "Paperwall", dependencies: ["PaperwallCore"]),
        .executableTarget(
            name: "paperwall-mcp",
            dependencies: [
                "PaperwallCore", .product(name: "MCP", package: "swift-sdk"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]),
        .testTarget(name: "PaperwallCoreTests", dependencies: ["PaperwallCore"]),
    ]
)
