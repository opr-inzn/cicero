// swift-tools-version: 6.2
import Foundation
import PackageDescription

let hasTests = FileManager.default.fileExists(atPath: Context.packageDirectory + "/Tests/CiceroCoreTests")
let shared = Target.Dependency.product(name: "CiceroShared", package: "Sources")
let linkerSettings: [LinkerSetting] = [
    .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
    .unsafeFlags(["-Xlinker", "-no_exported_symbols"], .when(configuration: .release)),
]

let package = Package(
    name: "Cicero",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "Sources"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
    ],
    targets: [
        // Built as cicero-tool because a binary named cicero collides with the Cicero app on a case-insensitive disk.
        .executableTarget(name: "cicero-tool", dependencies: [shared], path: "Sources/CommandMain", linkerSettings: linkerSettings),
        .executableTarget(name: "cicero-mcp", dependencies: [shared], path: "Sources/MCPMain", linkerSettings: linkerSettings),
        .executableTarget(
            name: "Cicero",
            dependencies: [shared, .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Cicero",
            swiftSettings: [.defaultIsolation(MainActor.self)],
            linkerSettings: linkerSettings
        ),
    ] + (hasTests ? [
        .testTarget(name: "CiceroCoreTests", dependencies: [shared], path: "Tests/CiceroCoreTests"),
    ] : [])
)
