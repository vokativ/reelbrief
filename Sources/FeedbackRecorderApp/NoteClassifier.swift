import FeedbackCore
import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// Optional: suggests a type (Bug / Idea / Question / Works well) for each note with Apple's
/// on-device language model (macOS 26+, Apple silicon, Apple Intelligence turned on).
///
/// It's a lightweight guess from the note's words only: it never sees the screenshots, runs fully
/// on this Mac, and its answers are stored as `kindSource = .model` so the brief can tell the AI
/// assistant to treat them as hints.
@MainActor
enum NoteClassifier {
    enum Availability: Equatable {
        case available
        /// Shown to the user as the reason the button is disabled.
        case unavailable(String)
    }

    static var availability: Availability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(.deviceNotEligible):
                return .unavailable("Needs a Mac with Apple silicon that supports Apple Intelligence.")
            case .unavailable(.appleIntelligenceNotEnabled):
                return .unavailable("Turn on Apple Intelligence in System Settings to use this.")
            case .unavailable(.modelNotReady):
                return .unavailable("Apple's on-device model is still downloading. Try again later.")
            case .unavailable:
                return .unavailable("Apple's on-device model isn't available on this Mac.")
            }
        }
        #endif
        return .unavailable("Needs macOS 26 or later with Apple Intelligence.")
    }

    /// Suggests a type for each text. `nil` means "not sure" (the note stays unsorted).
    static func suggestKinds(for texts: [String]) async -> [NoteKind?] {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), availability == .available {
            var results: [NoteKind?] = []
            for text in texts {
                results.append(await suggest(text))
            }
            return results
        }
        #endif
        return texts.map { _ in nil }
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    @Generable
    enum SuggestedKind: String {
        case bug
        case idea
        case question
        case worksWell
        case unclear
    }

    @available(macOS 26.0, *)
    @Generable
    struct Suggestion {
        @Guide(description: "bug = something is broken, wrong, confusing or hard to use. idea = a wish or suggestion for something new or different. question = the speaker asks how or why something works. worksWell = praise for something that works. unclear = narration or not enough information.")
        var kind: SuggestedKind
    }

    @available(macOS 26.0, *)
    private static func suggest(_ text: String) async -> NoteKind? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return nil }
        // A fresh session per note: notes must not influence each other
        let session = LanguageModelSession(instructions: """
            You sort spoken feedback about an app into one category. The text is a speech transcript \
            and may contain transcription mistakes. Answer with the single best category.
            """)
        do {
            let response = try await session.respond(
                to: "Feedback: \"\(trimmed)\"",
                generating: Suggestion.self,
                options: GenerationOptions(temperature: 0)
            )
            switch response.content.kind {
            case .bug: return .bug
            case .idea: return .idea
            case .question: return .question
            case .worksWell: return .praise
            case .unclear: return nil
            }
        } catch {
            return nil
        }
    }
    #endif
}
