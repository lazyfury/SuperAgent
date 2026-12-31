// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SuperAgent",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SuperAgentApp", targets: ["SuperAgentApp"]),
        .executable(name: "superagent", targets: ["superagent"]),
        .executable(name: "dockui", targets: ["DockUIPrototype"]),
    ],
    targets: [
        .target(name: "AppCore"),
        .target(name: "ToolKit", dependencies: ["AppCore"]),
        .target(name: "AgentHookKit", dependencies: ["AppCore"]),
        .target(name: "PowerKit", dependencies: ["AppCore", "AgentHookKit"]),
        .target(name: "ScreenKit", dependencies: ["AppCore"]),
        .target(name: "ScreenFeature", dependencies: ["AppCore", "ToolKit", "AgentHookKit"]),
        .target(name: "IntegrationKit", dependencies: ["AppCore", "AgentHookKit"]),
        .target(name: "KeepAwakeFeature", dependencies: ["AppCore", "ToolKit", "AgentHookKit", "PowerKit"]),
        .target(name: "HumanFeature", dependencies: ["AppCore", "ToolKit", "AgentHookKit"]),
        .target(name: "AgentsFeature", dependencies: ["AppCore", "ToolKit", "AgentHookKit", "IntegrationKit"]),
        .target(name: "WorldFeedFeature", dependencies: ["AppCore", "ToolKit", "AgentHookKit"]),
        .executableTarget(
            name: "superagent",
            dependencies: ["AppCore", "AgentHookKit"],
            path: "Sources/SuperAgentCLI"
        ),
        .executableTarget(name: "SuperAgentApp", dependencies: [
            "AppCore", "ToolKit", "PowerKit", "AgentHookKit", "IntegrationKit", "ScreenKit",
            "KeepAwakeFeature", "HumanFeature", "AgentsFeature", "ScreenFeature", "WorldFeedFeature",
        ]),
        .executableTarget(
            name: "DockUIPrototype",
            path: "Sources/DockUIPrototype"
        ),
        .testTarget(name: "AppCoreTests", dependencies: ["AppCore"]),
        .testTarget(name: "AgentHookKitTests", dependencies: ["AgentHookKit"]),
        .testTarget(name: "IntegrationKitTests", dependencies: ["IntegrationKit", "AppCore", "AgentHookKit"]),
        .testTarget(name: "KeepAwakeFeatureTests", dependencies: ["KeepAwakeFeature", "AppCore", "AgentHookKit"]),
        .testTarget(name: "HumanFeatureTests", dependencies: ["HumanFeature", "AppCore", "AgentHookKit"]),
        .testTarget(name: "ScreenFeatureTests", dependencies: ["ScreenFeature", "AppCore", "AgentHookKit"]),
        .testTarget(name: "WorldFeedFeatureTests", dependencies: ["WorldFeedFeature", "AppCore", "AgentHookKit"]),
    ]
)
