import AppKit
import CoreGraphics
import FeedbackCore
@testable import FeedbackRecorderApp
import Foundation
import SwiftUI
import XCTest

@MainActor
final class AppLayerTests: XCTestCase {
    private let forbiddenJargon = ["CoreMediaIO", "TCC", "UDID", "ndjson", "muxed"]

    private func assertNoJargon(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, file: file, line: line)
        for term in forbiddenJargon {
            XCTAssertFalse(
                text.localizedCaseInsensitiveContains(term),
                "User-facing copy contains jargon '\(term)': \(text)",
                file: file, line: line
            )
        }
    }

    func testPopoverViewModelSingleAndMultiSourceState() {
        let model = PopoverViewModel()
        let primary = DisplayOption(displayID: 1, width: 3024, height: 1964, label: "Built-in Display (3024×1964)")
        let external = DisplayOption(displayID: 2, width: 2560, height: 1440, label: "External Display (2560×1440)")

        // Single display
        model.displays = [primary]
        model.selectedDisplayID = primary.displayID
        XCTAssertFalse(model.hasMultipleCaptureSources)
        XCTAssertEqual(model.captureSourceCount, 1)
        XCTAssertEqual(model.activeCaptureSourceTitle, primary.label)
        XCTAssertEqual(model.activeCaptureSourceIcon, "display")
        assertNoJargon(model.activeCaptureSourceSummary)

        // Multi-display
        model.displays = [primary, external]
        XCTAssertTrue(model.hasMultipleCaptureSources)
        XCTAssertEqual(model.captureSourceCount, 2)
        assertNoJargon(model.activeCaptureSourceSummary)

        // Single-app scope summary
        model.onlyAppBundleID = "com.example.app"
        model.onlyAppName = "Example"
        XCTAssertTrue(model.activeCaptureSourceSummary.contains("Example"))
        assertNoJargon(model.activeCaptureSourceSummary)
        model.onlyAppBundleID = nil
        model.onlyAppName = nil

        // iPhone USB (with and without optional logs)
        let iPhone = MobileDevice(id: "iphone-1", name: "iPhone", kind: .iosDevice, udid: "udid-1")
        model.displays = [primary]
        model.mobileDevices = [iPhone]
        model.selectedMobileDevice = iPhone
        model.isSelectedMobileDeviceConnected = true
        XCTAssertTrue(model.hasMultipleCaptureSources)
        XCTAssertEqual(model.captureSourceCount, 2)
        XCTAssertEqual(model.activeCaptureSourceIcon, "iphone")

        model.hasIdeviceSyslog = false
        assertNoJargon(model.activeCaptureSourceSummary)
        model.hasIdeviceSyslog = true
        assertNoJargon(model.activeCaptureSourceSummary)

        let iPhoneNoUDID = MobileDevice(id: "iphone-2", name: "iPhone", kind: .iosDevice, udid: nil)
        model.selectedMobileDevice = iPhoneNoUDID
        model.mobileDevices = [iPhoneNoUDID]
        assertNoJargon(model.activeCaptureSourceSummary)

        // Android USB & Wi-Fi
        let androidUSB = MobileDevice(id: "serial-usb", name: "Pixel Phone", kind: .android, isWireless: false)
        model.mobileDevices = [androidUSB]
        model.selectedMobileDevice = androidUSB
        XCTAssertTrue(model.activeCaptureSourceSummary.contains("cable"))
        assertNoJargon(model.activeCaptureSourceSummary)

        let androidWiFi = MobileDevice(id: "192.0.2.1:5555", name: "Pixel Phone", kind: .android, isWireless: true)
        model.mobileDevices = [androidWiFi]
        model.selectedMobileDevice = androidWiFi
        XCTAssertTrue(model.activeCaptureSourceSummary.contains("Wi-Fi"))
        assertNoJargon(model.activeCaptureSourceSummary)

        // iOS Simulator
        let sim = MobileDevice(id: "sim-1", name: "iOS Simulator", kind: .iosSimulator)
        model.mobileDevices = [sim]
        model.selectedMobileDevice = sim
        XCTAssertTrue(model.activeCaptureSourceSummary.contains("Simulator"))
        assertNoJargon(model.activeCaptureSourceSummary)

        // Disconnected phone stays selectable and warns clearly
        model.mobileDevices = []
        model.selectedMobileDevice = iPhone
        model.isSelectedMobileDeviceConnected = false
        XCTAssertTrue(model.hasMultipleCaptureSources)
        XCTAssertEqual(model.captureSourceCount, 2)
        XCTAssertEqual(model.activeCaptureSourceIcon, "iphone.slash")
        XCTAssertTrue(model.activeCaptureSourceSummary.contains("Reconnect"))
        XCTAssertFalse(model.needsScreenRecording)
        assertNoJargon(model.activeCaptureSourceSummary)
    }

    func testProcessingProgressAndHUDModel() {
        let briefSteps = [
            ProcessingProgress(step: 1, totalSteps: 4, phaseTitle: "Finishing recording", detail: "Saving video…"),
            ProcessingProgress(step: 2, totalSteps: 4, phaseTitle: "Writing your notes", detail: "Listening to your voice…"),
            ProcessingProgress(step: 3, totalSteps: 4, phaseTitle: "Picking screenshots", detail: "Capturing picture 1 of 3…"),
            ProcessingProgress(step: 4, totalSteps: 4, phaseTitle: "Saving your brief", detail: "Writing summary…")
        ]
        for (idx, p) in briefSteps.enumerated() {
            XCTAssertEqual(p.step, idx + 1)
            XCTAssertEqual(p.totalSteps, 4)
            assertNoJargon(p.phaseTitle)
            assertNoJargon(p.detail)
        }

        let videoTwoSteps = ProcessingProgress(step: 1, totalSteps: 2, phaseTitle: "Saving your video", detail: "Writing file…")
        XCTAssertEqual(videoTwoSteps.totalSteps, 2)
        let videoOneStep = ProcessingProgress(step: 1, totalSteps: 1, phaseTitle: "Saving your video", detail: "Finalizing…")
        XCTAssertEqual(videoOneStep.totalSteps, 1)

        let hud = RecordingHUDModel()
        XCTAssertEqual(hud.elapsedText, "00:00")
        XCTAssertEqual(hud.flagCount, 0)
        hud.processing = briefSteps[1]
        XCTAssertEqual(hud.processing, briefSteps[1])
    }

    func testAppSettingsIsolatedPersistence() {
        let suite = "com.reelbrief.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.captureMic)
        XCTAssertTrue(settings.captureSystemAudio)
        XCTAssertFalse(settings.logClicks)
        XCTAssertEqual(settings.sensitivity, .medium)
        XCTAssertEqual(settings.lastRecordingMode, .feedbackOnly)
        XCTAssertFalse(settings.hasSeenScreenCaptureBypassNotice)
        XCTAssertFalse(settings.hasDismissedMenuBarHint)

        settings.captureMic = false
        settings.logClicks = true
        settings.sensitivity = .high
        settings.lastRecordingMode = .feedbackAndVideo
        settings.onlyAppBundleID = "com.example.test"
        settings.onlyAppName = "TestApp"
        settings.hasSeenScreenCaptureBypassNotice = true
        settings.hasDismissedMenuBarHint = true

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertFalse(reloaded.captureMic)
        XCTAssertTrue(reloaded.logClicks)
        XCTAssertEqual(reloaded.sensitivity, .high)
        XCTAssertEqual(reloaded.lastRecordingMode, .feedbackAndVideo)
        XCTAssertEqual(reloaded.onlyAppBundleID, "com.example.test")
        XCTAssertEqual(reloaded.onlyAppName, "TestApp")
        XCTAssertTrue(reloaded.hasSeenScreenCaptureBypassNotice)
        XCTAssertTrue(reloaded.hasDismissedMenuBarHint)
    }

    func testEventRecorderIgnoresInitialMacAppSwitchInMobileMode() {
        let recorder = EventRecorder()
        recorder.start(startDate: Date(), mapping: nil, logClicks: false, nameClicks: false)
        recorder.addFlag(source: .button, at: Date().addingTimeInterval(1.0))
        let log = recorder.stop()

        XCTAssertNil(log.videoWidth)
        XCTAssertNil(log.videoHeight)
        XCTAssertFalse(log.events.contains { $0.kind == .appSwitch })
        XCTAssertEqual(log.events.filter { $0.kind == .flag }.count, 1)
    }

    func testSwiftUIViewsRenderValidImages() {
        func assertRenders(_ view: some View, _ label: String) {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
            renderer.scale = 2
            guard let cg = renderer.cgImage else {
                XCTFail("\(label) failed to render CGImage")
                return
            }
            XCTAssertGreaterThanOrEqual(cg.width, 300, "\(label) width too small")
            XCTAssertGreaterThanOrEqual(cg.height, 100, "\(label) height too small")
        }

        let display = DisplayOption(displayID: 1, width: 3024, height: 1964, label: "Built-in Display (3024×1964)")
        let iPhone = MobileDevice(id: "mock-iphone", name: "iPhone", kind: .iosDevice, udid: "mock-udid")
        let android = MobileDevice(id: "mock-android", name: "Pixel Phone", kind: .android, isWireless: false)

        // Desktop ready with one-time menu bar hint
        let desktop = PopoverViewModel()
        desktop.displays = [display]
        desktop.selectedDisplayID = display.displayID
        desktop.showMenuBarHint = true
        assertRenders(MenuBarPopoverView(model: desktop), "desktop menu with hint")
        desktop.showMenuBarHint = false
        assertRenders(MenuBarPopoverView(model: desktop), "desktop menu")
        assertRenders(MenuBarPopoverView(model: desktop, isSettingsPanel: true, flatForSnapshot: true), "desktop settings")

        // Multi-device picker
        let multi = PopoverViewModel()
        multi.displays = [display]
        multi.selectedDisplayID = display.displayID
        multi.mobileDevices = [iPhone, android]
        assertRenders(MenuBarPopoverView(model: multi), "multi-device menu")

        // Mobile selected
        let mobile = PopoverViewModel()
        mobile.displays = [display]
        mobile.mobileDevices = [iPhone]
        mobile.selectedMobileDevice = iPhone
        mobile.isSelectedMobileDeviceConnected = true
        assertRenders(MenuBarPopoverView(model: mobile), "mobile menu")
        assertRenders(MenuBarPopoverView(model: mobile, isSettingsPanel: true, flatForSnapshot: true), "mobile settings")

        // Cold-install Android helper missing tools
        let coldAndroid = PopoverViewModel()
        coldAndroid.displays = [display]
        coldAndroid.dependencyStatus = DependencyStatus(
            hasAppleSpeech: true,
            hasWhisperCLI: false,
            hasADB: false,
            hasScrcpy: false,
            hasSimctl: false
        )
        assertRenders(MenuBarPopoverView(model: coldAndroid), "cold-android menu")
        assertRenders(MenuBarPopoverView(model: coldAndroid, isSettingsPanel: true, flatForSnapshot: true), "cold-android settings")

        // Recording & processing HUD pills
        let hud = RecordingHUDModel()
        hud.sourceLabel = "Desktop"
        hud.elapsedText = "00:42"
        assertRenders(RecordingHUDView(model: hud), "recording pill")

        hud.processing = ProcessingProgress(
            step: 2,
            totalSteps: 4,
            phaseTitle: "Writing your notes",
            detail: "Listening to your voice…"
        )
        assertRenders(RecordingHUDView(model: hud), "processing pill")

        // OnboardingView callout visible both before and after Screen Recording is granted
        let suite = "com.reelbrief.tests.onboarding.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let onboardingSettings = AppSettings(defaults: defaults)
        let onboardingVM = OnboardingViewModel(
            settings: onboardingSettings,
            onChooseProjectFolder: { nil },
            onChooseVideoFolder: {},
            onDone: {}
        )
        for granted in [false, true] {
            onboardingVM.screenRecordingGranted = granted
            onboardingVM.microphoneStatus = .authorized
            let renderer = ImageRenderer(content: OnboardingView(viewModel: onboardingVM).environment(\.colorScheme, .light))
            renderer.scale = 2
            guard let cg = renderer.cgImage else {
                XCTFail("onboarding (granted=\(granted)) failed to render CGImage")
                continue
            }
            XCTAssertGreaterThanOrEqual(cg.width, 600, "onboarding (granted=\(granted)) width too small")
            XCTAssertGreaterThanOrEqual(cg.height, 400, "onboarding (granted=\(granted)) height too small")
        }

        // ReviewView with a multi-shot flagged note (Option A switcher)
        let reviewMeta = SessionMetadata(
            sessionId: "test-session",
            createdAt: "2026-12-30T00:00:00Z",
            durationSec: 12,
            sensitivity: .medium,
            notes: [
                FeedbackNote(
                    index: 1,
                    startSec: 1.5,
                    endSec: 4.0,
                    text: "First flagged item",
                    isFlagged: true,
                    flagTimesSec: [2.0],
                    shots: [
                        FeedbackShot(kind: .still, reason: .flag, timeSec: 2.0, imagePath: "screenshots/01a.png"),
                        FeedbackShot(kind: .change, reason: .screenChange, timeSec: 3.5, beforeTimeSec: 2.8, imagePath: "screenshots/01b-after.png")
                    ]
                )
            ],
            rawTranscript: []
        )
        let reviewVM = ReviewViewModel(
            metadata: reviewMeta,
            sessionDirectory: FileManager.default.temporaryDirectory,
            reviewAfterRecording: true,
            sortIntoTypes: false,
            onCopyPrompt: {},
            onOpenFolder: {},
            onToggleReviewAfter: { _ in },
            onToggleSortIntoTypes: { _ in },
            onClose: {}
        )
        let reviewRenderer = ImageRenderer(content: ReviewView(model: reviewVM).environment(\.colorScheme, .light))
        reviewRenderer.scale = 2
        if let cg = reviewRenderer.cgImage {
            XCTAssertGreaterThanOrEqual(cg.width, 760, "review view width too small")
            XCTAssertGreaterThanOrEqual(cg.height, 520, "review view height too small")
        } else {
            XCTFail("review view failed to render CGImage")
        }
    }
}
