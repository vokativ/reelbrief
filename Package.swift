// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FeedbackRecorder",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "FeedbackCore",
            targets: ["FeedbackCore"]
        ),
        .executable(
            name: "feedback-process",
            targets: ["feedback-process"]
        ),
        .executable(
            name: "FeedbackRecorderApp",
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
