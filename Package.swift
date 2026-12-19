// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Agent",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "agentd", targets: ["agentd"]),
        .executable(name: "agent-tab", targets: ["agent-tab"]),
        .executable(name: "agent-web", targets: ["agent-web"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "5.0.0"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.5.0"),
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
        .target(name: "AgentWeb", dependencies: [
            .product(name: "Hummingbird", package: "hummingbird"),
            .product(name: "Crypto", package: "swift-crypto"),
        ]),
        .executableTarget(name: "agent-web", dependencies: [
            "AgentWeb", "AgentKit", "AgentHost",
            .product(name: "Hummingbird", package: "hummingbird"),
        ]),
        .testTarget(name: "AgentWebTests", dependencies: [
            "AgentWeb",
            .product(name: "HummingbirdTesting", package: "hummingbird"),
            .product(name: "Crypto", package: "swift-crypto"),
        ]),
        .testTarget(name: "AgentKitTests", dependencies: [
            "AgentKit",
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        .testTarget(name: "TabBridgeTests", dependencies: ["TabBridge", "AgentKit"]),
        .testTarget(name: "AgentHostTests", dependencies: ["AgentHost", "TabBridge", "AgentKit"]),
    ]
)
