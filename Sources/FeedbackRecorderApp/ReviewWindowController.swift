import AppKit
import FeedbackCore
import Foundation
import Observation
import SwiftUI

/// Optional quick check after recording: remove noise, fix wording, mark what each note is,
/// then copy the AI prompt. Saving rewrites FEEDBACK.md and session.json.
@MainActor
@Observable
final class ReviewViewModel {
    var metadata: SessionMetadata
    let sessionDirectory: URL
    var reviewAfterRecording: Bool
    /// Show the type buttons (Bug / Idea / …). Off by default.
    var sortIntoTypes: Bool
    var isSuggesting = false
    var suggestMessage: String?
    var justCopied = false
    var saveError: String?
    let classifierAvailability = NoteClassifier.availability

    private let onCopyPrompt: () -> Void
    private let onOpenFolder: () -> Void
    private let onToggleReviewAfter: (Bool) -> Void
    private let onToggleSortIntoTypes: (Bool) -> Void
    private let onClose: () -> Void

    init(
        metadata: SessionMetadata,
        sessionDirectory: URL,
        reviewAfterRecording: Bool,
        sortIntoTypes: Bool,
        onCopyPrompt: @escaping () -> Void,
        onOpenFolder: @escaping () -> Void,
        onToggleReviewAfter: @escaping (Bool) -> Void,
        onToggleSortIntoTypes: @escaping (Bool) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.metadata = metadata
        self.sessionDirectory = sessionDirectory
        self.reviewAfterRecording = reviewAfterRecording
        self.sortIntoTypes = sortIntoTypes
        self.onToggleSortIntoTypes = onToggleSortIntoTypes
        self.onCopyPrompt = onCopyPrompt
        self.onOpenFolder = onOpenFolder
        self.onToggleReviewAfter = onToggleReviewAfter
        self.onClose = onClose
    }

    var activeCount: Int { metadata.activeNotes.count }

    func text(for index: Int) -> String {
        metadata.notes[index].displayText
    }

    func setText(_ text: String, for index: Int) {
        let original = metadata.notes[index].text
        metadata.notes[index].editedText = (text == original) ? nil : text
    }

    func setKind(_ kind: NoteKind?, for index: Int) {
        metadata.notes[index].kind = kind
        metadata.notes[index].kindSource = kind == nil ? nil : .reviewer
    }

    func setSortIntoTypes(_ value: Bool) {
        sortIntoTypes = value
        onToggleSortIntoTypes(value)
        if value {
            applySuggestions()
        } else {
            // Off = no types: take the model's guesses away again (they come back if switched on)
            for i in metadata.notes.indices where metadata.notes[i].kindSource == .model {
                metadata.notes[i].kind = nil
                metadata.notes[i].kindSource = nil
            }
            suggestMessage = nil
        }
    }

    /// Guesses made in the background, by note position. Only shown/saved while sorting is on.
    private var backgroundSuggestions: [Int: NoteKind] = [:]
    private var backgroundStarted = false

    var suggestedCount: Int {
        metadata.activeNotes.filter(\.isKindSuggested).count
    }

    /// Starts as soon as the window opens, so the types are ready by the time someone switches sorting on.
    /// Runs fully on this Mac (Apple's on-device model). Nothing is applied until sorting is on.
    func startBackgroundSuggestions() {
        guard !backgroundStarted, classifierAvailability == .available else { return }
        backgroundStarted = true
        let targets = metadata.notes.indices.filter { !metadata.notes[$0].isRemoved && metadata.notes[$0].kind == nil }
        guard !targets.isEmpty else { return }
        isSuggesting = true
        let texts = targets.map { metadata.notes[$0].displayText }
        Task { @MainActor [weak self] in
            let kinds = await NoteClassifier.suggestKinds(for: texts)
            guard let self else { return }
            for (index, kind) in zip(targets, kinds) {
                if let kind { self.backgroundSuggestions[index] = kind }
            }
            self.isSuggesting = false
            if self.sortIntoTypes { self.applySuggestions() }
        }
    }

    /// Fills notes that have no type with the background guesses. Never overwrites the reviewer's choice.
    private func applySuggestions() {
        guard !isSuggesting else { return }   // shown as soon as they arrive
        var filled = 0
        for (index, kind) in backgroundSuggestions
        where metadata.notes.indices.contains(index) && metadata.notes[index].kind == nil && !metadata.notes[index].isRemoved {
            metadata.notes[index].kind = kind
            metadata.notes[index].kindSource = .model
            filled += 1
        }
        if filled > 0 {
            suggestMessage = "Suggested a type for \(filled) note\(filled == 1 ? "" : "s") on this Mac. Change any that are wrong — your choice always wins."
        }
    }

    func toggleRemoved(_ index: Int) {
        metadata.notes[index].isRemoved.toggle()
    }

    func setReviewAfter(_ value: Bool) {
        reviewAfterRecording = value
        onToggleReviewAfter(value)
    }

    private var imageCache: [String: NSImage] = [:]

    func shotImage(for shot: FeedbackShot) -> NSImage? {
        let path = shot.contextImagePath ?? shot.imagePath
        if let cached = imageCache[path] {
            return cached
        }
        guard let image = NSImage(contentsOf: sessionDirectory.appendingPathComponent(path)) else {
            return nil
        }
        imageCache[path] = image
        return image
    }

    func shotBadge(for shot: FeedbackShot) -> String {
        let time = TimestampFormatter.formatMMSS(shot.timeSec)
        if shot.reason == .flag { return "FLAGGED · \(time)" }
        if shot.kind == .transient { return "BRIEF · \(time)" }
        if shot.kind == .change { return "AFTER · \(time)" }
        return "SCREEN · \(time)"
    }

    func openShot(_ shot: FeedbackShot) {
        let path = shot.contextImagePath ?? shot.imagePath
        NSWorkspace.shared.open(sessionDirectory.appendingPathComponent(path))
    }

    func thumbnail(for note: FeedbackNote) -> NSImage? {
        guard let shot = note.shots.first else { return nil }
        return shotImage(for: shot)
    }

    @discardableResult
    func save() -> Bool {
        do {
            // Sorting off = the reviewer didn't ask for types: none go into the brief or the AI prompt
            let toSave = sortIntoTypes ? metadata : metadata.withoutTypes()
            try MarkdownReportWriter.saveReviewedSession(toSave, sessionDirectory: sessionDirectory)
            saveError = nil
            return true
        } catch {
            saveError = error.localizedDescription
            return false
        }
    }

    func saveAndCopy() {
        guard save() else { return }
        onCopyPrompt()
        justCopied = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            self?.justCopied = false
        }
    }

    func openFolder() {
        onOpenFolder()
    }

    func close() {
        onClose()
    }
}

/// A strip across the whole recording, like a weather timeline: notes as segments,
/// flags as orange pins, screenshots as ticks. Click a note to jump to it.
private struct ReviewTimeline: View {
    let metadata: SessionMetadata
    let selected: Int?
    let onSelect: (Int) -> Void

    private var duration: Double { max(1, metadata.durationSec) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                let w = geo.size.width
                let x = { (t: Double) in CGFloat(min(max(t / duration, 0), 1)) * w }
                ZStack(alignment: .topLeading) {
                    // Track
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(0.07))
                        .frame(height: 22)
                        .offset(y: 10)

                    // Note segments
                    ForEach(Array(metadata.notes.enumerated()), id: \.offset) { index, note in
                        let start = x(note.startSec)
                        let width = max(8, x(note.endSec) - start)
                        let isSelected = selected == index
                        Button {
                            onSelect(index)
                        } label: {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(segmentColor(note).opacity(note.isRemoved ? 0.25 : (isSelected ? 1 : 0.75)))
                                .overlay(
                                    Text("\(note.index)")
                                        .font(Theme.display(13))
                                        .foregroundStyle(.white)
                                        .opacity(width > 16 ? 1 : 0)
                                )
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(isSelected ? 0.8 : 0), lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                        .frame(width: width, height: 22)
                        .offset(x: start, y: 10)
                        .help("Note \(note.index) · \(TimestampFormatter.formatMMSS(note.startSec))")
                        .accessibilityLabel("Note \(note.index) at \(TimestampFormatter.formatMMSS(note.startSec))\(note.isFlagged ? ", flagged" : "")\(note.isRemoved ? ", removed" : "")")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityHint("Jumps to this note")

                        // Screenshot ticks
                        ForEach(Array(note.shots.enumerated()), id: \.offset) { _, shot in
                            Rectangle()
                                .fill(Theme.screen)
                                .frame(width: 2, height: 6)
                                .offset(x: x(shot.timeSec) - 1, y: 34)
                                .accessibilityHidden(true)
                        }

                        // Flag pins
                        ForEach(Array(note.flagTimesSec.enumerated()), id: \.offset) { _, flag in
                            Image(systemName: "flag.fill")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(Theme.flag)
                                .offset(x: x(flag) - 2, y: -2)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            .frame(height: 42)

            HStack {
                Text("00:00")
                Spacer()
                Text(TimestampFormatter.formatMMSS(duration / 2))
                Spacer()
                Text(TimestampFormatter.formatMMSS(duration))
            }
            .font(Theme.label(8.5))
            .foregroundStyle(.tertiary)
        }
    }

    private func segmentColor(_ note: FeedbackNote) -> Color {
        if note.isFlagged { return Theme.flag }
        switch note.kind {
        case .bug: return Theme.rec
        case .idea: return Theme.voice
        case .question: return Theme.screen
        case .praise: return Theme.ready
        case nil: return Color.secondary
        }
    }
}

struct ReviewView: View {
    @Bindable var model: ReviewViewModel
    @State private var selected: Int?
    @State private var shotIndexByNote: [Int: Int] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 22) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Check your notes")
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text("Optional. Remove anything that isn't feedback and fix words the transcript got wrong. Then copy the prompt for your AI assistant.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 10)
                    BigStat(value: model.activeCount, caption: model.activeCount == 1 ? "Note" : "Notes")
                    BigStat(value: model.metadata.activeNotes.filter(\.isFlagged).count, caption: "Flagged",
                            color: model.metadata.flaggedCount > 0 ? Theme.flag : .secondary)
                    BigStat(text: TimestampFormatter.formatMMSS(model.metadata.durationSec), caption: "Length", color: .secondary)
                }

                if !model.metadata.notes.isEmpty {
                    ReviewTimeline(metadata: model.metadata, selected: selected) { index in
                        selected = index
                    }
                }
            }
            .padding(20)

            HStack(spacing: 12) {
                Toggle("Sort notes into types (Bug, Idea, Question, Works well)", isOn: Binding(
                    get: { model.sortIntoTypes },
                    set: { model.setSortIntoTypes($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.callout)

                Spacer()

                if model.sortIntoTypes {
                    if model.isSuggesting {
                        ProgressView().controlSize(.small)
                        Text("Sorting on this Mac…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if case .unavailable(let reason) = model.classifierAvailability {
                        Text("Pick types yourself")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Automatic suggestions need Apple's on-device model. \(reason)")
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            if model.sortIntoTypes, let message = model.suggestMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }

            Divider()

            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if model.metadata.notes.isEmpty {
                        Text("No notes were found in this recording. Was the microphone on? You can also press \(HotKeyManager.flagShortcutDisplay) while recording to flag moments.")
                            .foregroundStyle(.secondary)
                            .padding()
                    }
                    ForEach(Array(model.metadata.notes.enumerated()), id: \.offset) { index, note in
                        noteRow(index: index, note: note)
                            .id(index)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(selected == index ? Color.accentColor : .clear, lineWidth: 2)
                            )
                            .onTapGesture { selected = index }
                    }
                }
                .padding(16)
            }
            .onChange(of: selected) { _, index in
                guard let index else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(index, anchor: .top)
                }
            }
            }

            Divider()

            HStack(spacing: 10) {
                Toggle("Show this after every recording", isOn: Binding(
                    get: { model.reviewAfterRecording },
                    set: { model.setReviewAfter($0) }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)

                Spacer()

                if let error = model.saveError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }

                Button("Open Folder") {
                    model.openFolder()
                }
                Button("Save") {
                    model.save()
                }
                Button {
                    model.saveAndCopy()
                } label: {
                    Label(model.justCopied ? "Copied!" : "Save & Copy AI Prompt",
                          systemImage: model.justCopied ? "checkmark" : "doc.on.doc")
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    @ViewBuilder
    private func noteRow(index: Int, note: FeedbackNote) -> some View {
        let removed = note.isRemoved
        HStack(alignment: .top, spacing: 12) {
            let activeShotIdx = min(max(0, shotIndexByNote[index] ?? 0), max(0, note.shots.count - 1))
            let activeShot = note.shots.indices.contains(activeShotIdx) ? note.shots[activeShotIdx] : nil
            VStack(spacing: 6) {
                Button {
                    if let activeShot { model.openShot(activeShot) }
                } label: {
                    ZStack(alignment: .bottomLeading) {
                        Group {
                            if let activeShot, let image = model.shotImage(for: activeShot) {
                                Image(nsImage: image)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                            } else {
                                Rectangle().fill(Color.primary.opacity(0.06))
                                    .overlay(Image(systemName: "photo").foregroundStyle(.tertiary))
                            }
                        }
                        .frame(width: 180, height: 112)

                        if let activeShot {
                            Text(model.shotBadge(for: activeShot))
                                .font(Theme.label(8.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.72))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .padding(6)
                        }
                    }
                    .frame(width: 180, height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .disabled(activeShot == nil)
                .help("Click to open full image in Preview")
                .accessibilityLabel(activeShot.map { "Note \(note.index) screenshot \(activeShotIdx + 1) of \(note.shots.count), \(model.shotBadge(for: $0))" } ?? "No screenshot")
                .accessibilityHint("Opens full-size picture in Preview")

                if note.shots.count > 1 {
                    HStack(spacing: 6) {
                        Button {
                            shotIndexByNote[index] = (activeShotIdx - 1 + note.shots.count) % note.shots.count
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .bold))
                                .frame(width: 22, height: 18)
                                .background(Color.primary.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Previous picture")
                        .accessibilityHint("Cycles through screenshots for note \(note.index)")

                        Spacer(minLength: 0)

                        HStack(spacing: 4) {
                            Text("\(activeShotIdx + 1) / \(note.shots.count)")
                                .font(Theme.label(9.5, weight: .bold))
                                .foregroundStyle(.secondary)
                            if note.shots.count <= 5 {
                                HStack(spacing: 3) {
                                    ForEach(0..<note.shots.count, id: \.self) { dot in
                                        Capsule()
                                            .fill(dot == activeShotIdx ? Color.accentColor : Color.primary.opacity(0.2))
                                            .frame(width: dot == activeShotIdx ? 10 : 4, height: 4)
                                    }
                                }
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Picture \(activeShotIdx + 1) of \(note.shots.count)")

                        Spacer(minLength: 0)

                        Button {
                            shotIndexByNote[index] = (activeShotIdx + 1) % note.shots.count
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .frame(width: 22, height: 18)
                                .background(Color.primary.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Next picture")
                        .accessibilityHint("Cycles through screenshots for note \(note.index)")
                    }
                    .frame(width: 180)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("\(note.index)")
                        .font(Theme.display(24))
                    Text(TimestampFormatter.formatMMSS(note.startSec))
                        .font(Theme.label(10, weight: .bold))
                        .foregroundStyle(.secondary)
                    if note.isFlagged {
                        HStack(spacing: 3) {
                            GlyphView(glyph: .flag, size: 9)
                            Text("FLAGGED")
                                .font(Theme.label(9, weight: .bold))
                                .tracking(Theme.labelTracking)
                                .foregroundStyle(Theme.flag)
                        }
                    }
                    Text("\(note.shots.count) PICTURE\(note.shots.count == 1 ? "" : "S")")
                        .font(Theme.label(9))
                        .tracking(Theme.labelTracking)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button(removed ? "Restore" : "Remove") {
                        model.toggleRemoved(index)
                    }
                    .controlSize(.small)
                    .help(removed ? "Put this note back in the brief" : "Leave this note out of the brief (e.g. narration, “okay let me go back”)")
                    .accessibilityLabel(removed ? "Restore note \(note.index)" : "Remove note \(note.index)")
                }

                TextField(
                    note.text.isEmpty ? "Flagged without speaking — add a note (optional)" : "What you said",
                    text: Binding(get: { model.text(for: index) }, set: { model.setText($0, for: index) }),
                    axis: .vertical
                )
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...5)
                .disabled(removed)
                .accessibilityLabel("Note \(note.index) text")

                if model.sortIntoTypes {
                    HStack(spacing: 8) {
                        Picker("Type", selection: Binding(
                            get: { note.kind },
                            set: { model.setKind($0, for: index) }
                        )) {
                            Text("Not set").tag(NoteKind?.none)
                            ForEach(NoteKind.allCases, id: \.self) { kind in
                                Text(kind.displayName).tag(NoteKind?.some(kind))
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 420)
                        .disabled(removed)
                        .accessibilityLabel("Note \(note.index) type")

                        if note.isKindSuggested {
                            Label("SUGGESTED", systemImage: "sparkles")
                                .font(Theme.label(8.5, weight: .bold))
                                .foregroundStyle(Theme.screen)
                                .help("Guessed by the on-device model. Pick a type yourself to confirm or change it.")
                        }
                    }
                }

                if !note.steps.isEmpty {
                    Text("Steps: " + note.steps.suffix(3).map(\.stepDescription).joined(separator: " → "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .opacity(removed ? 0.45 : 1.0)
    }
}

@MainActor
final class ReviewWindowController {
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?

    func show(
        sessionDirectory: URL,
        reviewAfterRecording: Bool,
        sortIntoTypes: Bool,
        onCopyPrompt: @escaping () -> Void,
        onToggleReviewAfter: @escaping (Bool) -> Void,
        onToggleSortIntoTypes: @escaping (Bool) -> Void
    ) throws {
        let metadata = try SessionMetadata.load(from: sessionDirectory.appendingPathComponent("session.json"))
        let model = ReviewViewModel(
            metadata: metadata,
            sessionDirectory: sessionDirectory,
            reviewAfterRecording: reviewAfterRecording,
            sortIntoTypes: sortIntoTypes,
            onCopyPrompt: onCopyPrompt,
            onOpenFolder: { NSWorkspace.shared.open(sessionDirectory) },
            onToggleReviewAfter: onToggleReviewAfter,
            onToggleSortIntoTypes: onToggleSortIntoTypes,
            onClose: { [weak self] in self?.window?.close() }
        )

        let hosting = NSHostingController(rootView: ReviewView(model: model))
        let window = self.window ?? NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "ReelBrief — Check Your Notes"
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 820, height: 640))
        window.center()
        if self.window == nil {
            let id = ObjectIdentifier(window)
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { _ in
                // Synchronously (the observer runs on the main queue), so a quick reopen can't be undone by it
                MainActor.assumeIsolated { DockPresence.closed(id) }
            }
        }
        self.window = window

        // In the Dock and ⌘-Tab while open, so it can be found again after clicking another app
        DockPresence.opened(ObjectIdentifier(window))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        model.startBackgroundSuggestions()
        // Don't start with a note's text selected (AppKit focuses the first field): one stray key would
        // replace the whole note.
        DispatchQueue.main.async { [weak window] in
            window?.makeFirstResponder(nil)
        }
    }
}
