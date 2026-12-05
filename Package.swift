// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReelBrief",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "FeedbackCore",
            targets: ["FeedbackCore"]
        ),
        .executable(
            name: "reelbrief-process",
            targets: ["feedback-process"]
        ),
        .executable(
            name: "ReelBrief",
            targets: ["FeedbackRecorderApp"]
        )
    ],
    targets: [
        .target(
            name: "FeedbackCore"
        ),
        .executableTarget(
            name: "feedback-process",
            dependencies: ["FeedbackCore"]
        ),
        .executableTarget(
            name: "FeedbackRecorderApp",
            dependencies: ["FeedbackCore"],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .testTarget(
            name: "FeedbackCoreTests",
            dependencies: ["FeedbackCore"]
        )
    ]
)
