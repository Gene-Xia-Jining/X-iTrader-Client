// swift-tools-version:6.4
import PackageDescription

let package = Package(
    name: "iTrader",
    // 工具链版本与部署目标对齐 X-iTrader-Server 的 shell/Package.swift：
    // Swift 6 语言模式 + macOS 27。最低系统版本另见 build-mac.sh 的
    // LSMinimumSystemVersion，以及 CI 的 mac runner（需 Xcode 27 镜像）。
    platforms: [.macOS(.v27)],
    targets: [
        // 无 UI 核心层：后端进程管理 + RPC 客户端（可单元测试）
        .target(name: "iTraderCore"),
        // SwiftUI 壳
        .executableTarget(
            name: "iTrader",
            dependencies: ["iTraderCore"]
        ),
        .testTarget(
            name: "iTraderCoreTests",
            dependencies: ["iTraderCore"]
        ),
    ]
)
