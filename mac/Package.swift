// swift-tools-version: 6.0
import PackageDescription

// RemoteSync Mac 端。RemoteSyncCore 是与界面无关的全部逻辑（可单测），
// RemoteSync 只是 SwiftUI 壳。协议口径见 design/SPEC.md §3。
// 平台 macOS 15+（Mutex、@Observable 的最低线）。
let package = Package(
    name: "RemoteSync",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "RemoteSyncCore", targets: ["RemoteSyncCore"]),
        .executable(name: "RemoteSync", targets: ["RemoteSync"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.0"),
    ],
    targets: [
        .target(
            name: "RemoteSyncCore",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]
        ),
        .executableTarget(
            name: "RemoteSync",
            dependencies: ["RemoteSyncCore"]
        ),
        // 两个测试目标共用的小件：临时目录怎么建、以前留下的怎么清
        .target(
            name: "TestScratch",
            path: "Tests/Support"
        ),
        .testTarget(
            name: "RemoteSyncCoreTests",
            dependencies: ["RemoteSyncCore", "TestScratch"]
        ),
        .testTarget(
            name: "RenderProbe",
            dependencies: ["RemoteSync", "TestScratch"]
        ),
    ]
)
