// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Napoleon",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure logic: models, PE/Mach-O analysis, compatibility engine, scanner,
        // hardware telemetry, launch backends, log store. No UI dependencies.
        .target(
            name: "NapoleonCore",
            path: "Sources/NapoleonCore"
        ),
        // Native SwiftUI application.
        .executableTarget(
            name: "Napoleon",
            dependencies: ["NapoleonCore"],
            path: "Sources/Napoleon"
        ),
        // Headless diagnostics runner used for smoke-testing core logic.
        .executableTarget(
            name: "NapoleonCLI",
            dependencies: ["NapoleonCore"],
            path: "Sources/NapoleonCLI"
        ),
        // Standalone test runner (XCTest is unavailable with Command Line Tools).
        .executableTarget(
            name: "NapoleonTests",
            dependencies: ["NapoleonCore"],
            path: "Tests/NapoleonTests"
        ),
    ]
)
