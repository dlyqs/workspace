// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "WorkspaceKit",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Workspace", targets: ["WorkspaceApp"]),
        .executable(name: "SSHAskPass", targets: ["SSHAskPass"]),
        .executable(name: "WorkspaceBench", targets: ["WorkspaceBench"]),
    ],
    dependencies: [
        // 锁定已验证版本，升级需重跑 TerminalTests 与 WorkspaceBench。
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
        // 升级需重跑 ReaderTests 与 WorkspaceBench reader。
        .package(url: "https://github.com/swiftlang/swift-cmark.git", exact: "0.9.0"),
    ],
    targets: [
        .target(name: "WorkspaceCore"),
        .target(name: "ProviderOpenAI", dependencies: ["WorkspaceCore"]),
        .target(name: "ProviderClaude", dependencies: ["WorkspaceCore"]),
        .target(name: "ProviderCursor", dependencies: ["WorkspaceCore"]),
        .target(name: "ProviderAntigravity", dependencies: ["WorkspaceCore"]),
        .target(name: "GitKit", dependencies: ["WorkspaceCore"]),
        .target(name: "ReaderKit", dependencies: [
            .product(name: "cmark-gfm", package: "swift-cmark"), .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
        ]),
        .target(name: "ProjectKit", dependencies: ["GitKit", "ReaderKit", "WorkspaceCore"]),
        .target(name: "AccountsKit", dependencies: ["WorkspaceCore"]),
        .target(name: "TerminalKit", dependencies: [
            "WorkspaceCore", .product(name: "SwiftTerm", package: "SwiftTerm"),
        ]),
        .target(name: "SSHKit", dependencies: ["WorkspaceCore"]),
        .target(name: "WorkbenchKit", dependencies: ["WorkspaceCore", "TerminalKit", "SSHKit"]),
        .executableTarget(name: "SSHAskPass", dependencies: ["SSHKit"]),
        .executableTarget(name: "WorkspaceApp", dependencies: [
            "WorkspaceCore", "AccountsKit", "ProviderOpenAI", "ProviderClaude", "ProviderCursor", "ProviderAntigravity",
            "TerminalKit", "SSHKit", "WorkbenchKit",
            "GitKit", "ProjectKit", "ReaderKit",
        ]),
        .executableTarget(name: "WorkspaceBench", dependencies: [
            "TerminalKit", "GitKit", "WorkspaceCore", "WorkbenchKit", "ProjectKit", "ReaderKit", "AccountsKit",
        ]),
        .testTarget(name: "CoreTests", dependencies: ["WorkspaceCore"]),
        .testTarget(name: "OpenAITests", dependencies: ["ProviderOpenAI", "AccountsKit"]),
        .testTarget(name: "ClaudeTests", dependencies: ["ProviderClaude"]),
        .testTarget(name: "CursorTests", dependencies: ["ProviderCursor"]),
        .testTarget(name: "AntigravityTests", dependencies: ["ProviderAntigravity"]),
        .testTarget(name: "AccountsTests", dependencies: ["AccountsKit"]),
        .testTarget(name: "GitTests", dependencies: ["GitKit"]),
        .testTarget(name: "ReaderTests", dependencies: ["ReaderKit"]),
        .testTarget(name: "ProjectTests", dependencies: ["ProjectKit", "ReaderKit", "GitKit", "TerminalKit", "SSHKit", "WorkbenchKit", "WorkspaceApp"]),
        .testTarget(name: "TerminalTests", dependencies: ["TerminalKit", "WorkbenchKit"]),
        .testTarget(name: "SSHTests", dependencies: ["SSHKit", "SSHAskPass", "TerminalKit", "WorkbenchKit"]),
    ],
    swiftLanguageModes: [.v6]
)
