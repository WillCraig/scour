// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "scour",
    platforms: [.macOS(.v13)],
    targets: [
        // C++20 directory walker behind a thin C ABI (the documented fallback
        // in docs/ARCHITECTURE.md). No external dependencies: the CLI parses
        // arguments itself so the package builds offline.
        .target(
            name: "Walker",
            path: "Sources/Walker",
            publicHeadersPath: "include",
            cxxSettings: [
                .unsafeFlags(["-std=c++20", "-O3"])
            ]
        ),
        .executableTarget(
            name: "scour",
            dependencies: ["Walker"],
            path: "Sources/scour"
        ),
    ]
)
