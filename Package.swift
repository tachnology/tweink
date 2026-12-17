// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "DasungTouch",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "DasungTouchCore",
            targets: ["DasungTouchCore"]
        ),
        .executable(
            name: "DasungTouch",
            targets: ["DasungTouch"]
        ),
    ],
    targets: [
        .target(
            name: "DasungTouchCore",
            path: "Sources/DasungTouchCore"
        ),
        .executableTarget(
            name: "DasungTouch",
            dependencies: ["DasungTouchCore"],
            path: "Sources/DasungTouch",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("IOUSBHost"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("WebKit"),
            ]
        ),
        .testTarget(
            name: "DasungTouchCoreTests",
            dependencies: ["DasungTouchCore"],
            path: "Tests/DasungTouchCoreTests"
        ),
    ]
)
