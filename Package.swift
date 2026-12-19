// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Agent",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "agentd", targets: ["agentd"]),
        .executable(name: "agent-tab", targets: ["agent-tab"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "5.0.0"),
    ],
    targets: [
        .target(name: "AgentKit", dependencies: [
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        .target(name: "AgentHost", dependencies: ["AgentKit"]),
        .executableTarget(name: "agentd", dependencies: [
            "AgentKit", "AgentHost",
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        .target(name: "TabBridge", dependencies: ["AgentKit"]),
        .executableTarget(name: "agent-tab", dependencies: ["TabBridge", "AgentKit", "AgentHost"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "AgentKitTests", dependencies: [
            "AgentKit",
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        .testTarget(name: "TabBridgeTests", dependencies: ["TabBridge", "AgentKit"]),
        .testTarget(name: "AgentHostTests", dependencies: ["AgentHost", "TabBridge", "AgentKit"]),
    ]
)
