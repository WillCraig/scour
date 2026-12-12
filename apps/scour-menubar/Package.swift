// swift-tools-version: 6.0
import PackageDescription

// Scour menu bar app (issue #12, S3–S5). A thin, separate package from
// the engine: the app contains NO cleaning logic and NO deletion code
// paths. It shells out to the built `scour` binary and renders its
// versioned JSON/NDJSON (schema_version 1, see docs/SPEC.md).
let package = Package(
    name: "ScourMenuBar",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "ScourMenuBar",
            path: "Sources/ScourMenuBar"
        ),
        .testTarget(
            name: "ScourMenuBarTests",
            dependencies: ["ScourMenuBar"],
            path: "Tests/ScourMenuBarTests"
        ),
    ]
)
