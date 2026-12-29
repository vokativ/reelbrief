import AppKit
import ApplicationServices
import CoreGraphics
import FeedbackCore
import Foundation

/// Records flags, clicks and app switches while a recording runs, timed against the video.
///
/// What it records: when you click, where on the recorded screen, which app and window were under the
/// pointer, and (only if you allowed Accessibility) the name of the button or link. It never records
/// keystrokes or what you type, and never reads text-field contents.
@MainActor
final class EventRecorder {
    struct DisplayMapping {
        /// The recorded display in global AppKit coordinates (points, bottom-left origin).
        let frame: CGRect
        /// Recorded video size in pixels.
        let videoSize: CGSize
    }

    private(set) var isRunning = false
    private var startDate = Date()
    private var mapping: DisplayMapping?
    private var logClicks = true
    private var nameClicks = false
    private var events: [SessionEvent] = []
    private var mouseMonitor: Any?
    private var appObserver: NSObjectProtocol?
    private let lookupQueue = DispatchQueue(label: "reelbrief.click-lookup", qos: .utility)

    var flagCount: Int {
        events.filter { $0.kind == .flag }.count
    }

    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Shows the macOS Accessibility prompt (only needed for "name the buttons I click").
    static func requestAccessibility() {
        // "AXTrustedCheckOptionPrompt" is the value of kAXTrustedCheckOptionPrompt (a C global, not concurrency-safe)
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func start(startDate: Date, mapping: DisplayMapping?, logClicks: Bool, nameClicks: Bool) {
        stopMonitors()
        self.startDate = startDate
        self.mapping = mapping
        self.logClicks = logClicks
        self.nameClicks = nameClicks && Self.isAccessibilityTrusted
        self.events = []
        self.isRunning = true

        // Only record the frontmost Mac app when capturing the Mac desktop (not for phone recordings).
        if mapping != nil,
           let app = NSWorkspace.shared.frontmostApplication,
           app.bundleIdentifier != Bundle.main.bundleIdentifier {
            events.append(SessionEvent(timeSec: 0, kind: .appSwitch, appName: app.localizedName))
        }

        guard logClicks else { return }

        // Global mouse monitors need no extra permission (keyboard monitors would; we don't use any).
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let location = NSEvent.mouseLocation
            let button = event.type == .rightMouseDown ? "right" : "left"
            Task { @MainActor [weak self] in
                self?.recordClick(at: location, button: button, time: Date())
            }
        }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let name = app?.localizedName
            let isSelf = app?.bundleIdentifier == Bundle.main.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, !isSelf else { return }
                self.events.append(SessionEvent(timeSec: self.elapsed(Date()), kind: .appSwitch, appName: name))
            }
        }
    }

    /// Updates the start time once the first video frame is actually written (keeps clicks in sync).
    func updateStartDate(_ date: Date) {
        let shift = date.timeIntervalSince(startDate)
        guard abs(shift) > 0.001 else { return }
        startDate = date
        events = events.map { event in
            SessionEvent(
                timeSec: max(0, event.timeSec - shift),
                kind: event.kind,
                flagSource: event.flagSource,
                x: event.x, y: event.y, button: event.button,
                appName: event.appName, windowTitle: event.windowTitle, elementLabel: event.elementLabel
            )
        }
    }

    @discardableResult
    func addFlag(source: FlagSource, at date: Date = Date()) -> Int {
        guard isRunning else { return flagCount }
        events.append(SessionEvent(timeSec: elapsed(date), kind: .flag, flagSource: source))
        return flagCount
    }

    func stop() -> RecordingEventLog {
        stopMonitors()
        isRunning = false
        let log = RecordingEventLog(
            version: 1,
            videoWidth: mapping.map { Int($0.videoSize.width) },
            videoHeight: mapping.map { Int($0.videoSize.height) },
            accessibilityLabels: nameClicks,
            events: events.sorted { $0.timeSec < $1.timeSec }
        )
        events = []
        return log
    }

    // MARK: - Private

    private func elapsed(_ date: Date) -> Double {
        max(0, date.timeIntervalSince(startDate))
    }

    private func stopMonitors() {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        if let appObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appObserver)
            self.appObserver = nil
        }
    }

    private func recordClick(at location: NSPoint, button: String, time: Date) {
        guard isRunning else { return }
        let t = elapsed(time)

        // Video pixel coordinates (top-left origin) when the click is on the recorded display
        var px: Double?
        var py: Double?
        if let mapping, mapping.frame.contains(location), mapping.frame.width > 0, mapping.frame.height > 0 {
            px = (location.x - mapping.frame.minX) * mapping.videoSize.width / mapping.frame.width
            py = (mapping.frame.maxY - location.y) * mapping.videoSize.height / mapping.frame.height
        }

        // Global top-left coordinates (what CGWindowList and Accessibility use)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let globalTopLeft = CGPoint(x: location.x, y: primaryHeight - location.y)
        let wantLabel = nameClicks
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let videoX = px
        let videoY = py

        lookupQueue.async { [weak self] in
            let window = Self.windowInfo(at: globalTopLeft, excludingPID: ownPID)
            let label = wantLabel ? Self.accessibilityLabel(at: globalTopLeft) : nil
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.events.append(SessionEvent(
                    timeSec: t,
                    kind: .click,
                    x: videoX,
                    y: videoY,
                    button: button,
                    appName: window?.app ?? NSWorkspace.shared.frontmostApplication?.localizedName,
                    windowTitle: window?.title,
                    elementLabel: label
                ))
            }
        }
    }

    /// The app and window title under a point (front-most normal window).
    nonisolated static func windowInfo(at point: CGPoint, excludingPID: pid_t) -> (app: String, title: String?)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != excludingPID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.contains(point) else { continue }
            let app = info[kCGWindowOwnerName as String] as? String ?? "Unknown app"
            let title = (info[kCGWindowName as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return (app, title)
        }
        return nil
    }

    /// A short, human description of the control under a point, e.g. `“Save” button`.
    /// Never reads the contents of text fields (they can contain private text or passwords).
    nonisolated static func accessibilityLabel(at point: CGPoint) -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element) == .success,
              var current = element else { return nil }

        for _ in 0..<3 {
            let role = stringAttribute(current, kAXRoleAttribute) ?? ""
            let isTextEntry = ["AXTextField", "AXTextArea", "AXSecureTextField", "AXComboBox", "AXSearchField"].contains(role)
            var name: String?
            if role == "AXSecureTextField" {
                return "password field"
            }
            for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute] {
                if let value = stringAttribute(current, attribute), !value.isEmpty {
                    name = value
                    break
                }
            }
            if name == nil, role == "AXStaticText", !isTextEntry, let value = stringAttribute(current, kAXValueAttribute) {
                name = value
            }
            let kind = roleName(role)
            if let name {
                let trimmed = name.count > 60 ? String(name.prefix(57)) + "…" : name
                return kind.isEmpty ? "“\(trimmed)”" : "“\(trimmed)” \(kind)"
            }
            if isTextEntry {
                return kind
            }
            // Try the parent (e.g. a label inside a button)
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
                  let parentRef = parent, CFGetTypeID(parentRef) == AXUIElementGetTypeID() else { break }
            current = parentRef as! AXUIElement
        }
        return nil
    }

    nonisolated private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func roleName(_ role: String) -> String {
        switch role {
        case "AXButton": return "button"
        case "AXLink": return "link"
        case "AXMenuItem", "AXMenuBarItem": return "menu item"
        case "AXCheckBox": return "checkbox"
        case "AXRadioButton": return "option"
        case "AXPopUpButton", "AXMenuButton": return "menu"
        case "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox": return "text field"
        case "AXTab", "AXTabGroup": return "tab"
        case "AXImage": return "image"
        case "AXStaticText": return "text"
        case "AXRow", "AXCell", "AXOutlineRow": return "row"
        case "AXSlider": return "slider"
        case "AXSwitch", "AXToggle": return "switch"
        default: return ""
        }
    }
}
