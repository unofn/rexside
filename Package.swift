// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "rexside",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "rexside", targets: ["rexside"]),
    ],
    targets: [
        // Shared models, protocols, settings and paths. Owned by the lead.
        .target(name: "RexsideCore"),
        // Rex control connection, structure/status model, sessions, screen text, jump.
        .target(name: "RexKit", dependencies: ["RexsideCore"]),
        // Worktrees, git status, file watching, diffs, PR/CI via gh, task orchestration.
        .target(name: "GitKit", dependencies: ["RexsideCore"]),
        // SwiftUI views and the AppKit glue (panels, follow, hotkey, notifications, review window).
        .target(name: "RexsideUI", dependencies: ["RexsideCore", "RexKit", "GitKit"]),
        // Thin executable: wires the app delegate.
        .executableTarget(name: "rexside", dependencies: ["RexsideUI"]),

        .testTarget(name: "RexsideCoreTests", dependencies: ["RexsideCore"]),
        .testTarget(name: "RexKitTests", dependencies: ["RexKit"]),
        .testTarget(name: "GitKitTests", dependencies: ["GitKit"]),
        .testTarget(name: "RexsideUITests", dependencies: ["RexsideUI"]),
    ]
)
