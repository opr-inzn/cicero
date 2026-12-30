// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CiceroShared",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "CiceroShared", type: .dynamic, targets: ["CiceroCore", "CiceroCommands", "CiceroTool"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", exact: "1.8.2"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk", exact: "0.12.1"),
    ],
    targets: [
        .target(name: "CiceroCore", path: "CiceroCore"),
        .target(name: "CiceroCommands", dependencies: ["CiceroCore"], path: "CiceroCommands"),
        .target(
            name: "CiceroTool",
            dependencies: [
                "CiceroCommands",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "MCP", package: "swift-sdk"),
            ],
            path: "CiceroTool"
        ),
    ]
)
