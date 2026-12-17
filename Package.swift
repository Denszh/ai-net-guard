// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AINetGuard",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "AINetGuard",
            targets: ["AINetGuard"]
        )
    ],
    targets: [
        .executableTarget(
            name: "AINetGuard",
            path: "Sources/AINetGuard",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("UserNotifications")
            ]
        )
    ]
)
