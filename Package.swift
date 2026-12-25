// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TinyClipboard",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "Clipo", targets: ["Clipo"]),
        .library(name: "TinyClipboardCore", targets: ["TinyClipboardCore"])
    ],
    targets: [
        .target(
            name: "TinyClipboardCore",
            dependencies: [],
            path: "Sources/TinyClipboardCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "Clipo",
            dependencies: ["TinyClipboardCore"],
            path: "Sources/TinyClipboard",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Network"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ScreenCaptureKit")
            ]
        ),
        .executableTarget(
            name: "TinyClipboardCoreTests",
            dependencies: ["TinyClipboardCore"],
            path: "Tests/TinyClipboardCoreTests"
        )
    ]
)
