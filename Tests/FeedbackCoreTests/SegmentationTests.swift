import FeedbackCore
import Foundation
import XCTest

/// Builds timed words from a string: each word lasts `wordSec`; "|n" inserts an n-second pause.
func words(_ script: String, start: Double = 0, wordSec: Double = 0.3) -> [TranscriptWord] {
    var t = start
    var out: [TranscriptWord] = []
    for token in script.split(separator: " ") {
        if token.hasPrefix("|"), let pause = Double(token.dropFirst()) {
            t += pause
            continue
        }
        out.append(TranscriptWord(startSec: t, endSec: t + wordSec, text: String(token)))
        t += wordSec
    }
    return out
}

final class SegmentationTests: XCTestCase {

    // MARK: - Sentences

    func testSentencesSplitOnPunctuationAndLongPauses() {
        let w = words("The save button does nothing. It just sits there |1.5 and the title is wrong")
        let sentences = NoteSegmenter.sentences(from: w)
        XCTAssertEqual(sentences.map(\.text), [
            "The save button does nothing.",
            "It just sits there",
            "and the title is wrong"
        ])
    }

    func testSentenceJoinAttachesPunctuationTokens() {
        let w = [
            TranscriptWord(startSec: 0, endSec: 0.3, text: "Hello"),
            TranscriptWord(startSec: 0.3, endSec: 0.4, text: ","),
            TranscriptWord(startSec: 0.4, endSec: 0.7, text: "world"),
            TranscriptWord(startSec: 0.7, endSec: 0.8, text: ".")
        ]
        XCTAssertEqual(NoteSegmenter.sentences(from: w).map(\.text), ["Hello, world."])
    }

    // MARK: - Voice flags

    func testVoiceFlagIsRemovedAndKeepsSentenceBoundary() {
        let w = words("The save button does nothing, flag this. Also the title is wrong.")
        let (flags, kept) = NoteSegmenter.extractVoiceFlags(from: w)
        XCTAssertEqual(flags.count, 1)
        XCTAssertEqual(flags[0], 1.5, accuracy: 0.001) // 6th word ("flag") starts at 5 * 0.3
        let sentences = NoteSegmenter.sentences(from: kept)
        XCTAssertEqual(sentences.map(\.text), ["The save button does nothing.", "Also the title is wrong."])
    }

    func testVoiceFlagPhrasesAreExplicit() {
        // "screenshot" and "bug" alone are normal speech, not commands
        let normal = words("The screenshot feature has a bug here.")
        XCTAssertTrue(NoteSegmenter.extractVoiceFlags(from: normal).flagTimes.isEmpty)

        let commands = words("Take a screenshot. Okay mark this. Screenshot here.")
        XCTAssertEqual(NoteSegmenter.extractVoiceFlags(from: commands).flagTimes.count, 3)
    }

    // MARK: - Notes

    func testOneThoughtAcrossShortPausesStaysOneNote() {
        // The real-world failure: Whisper chunks cut "you can / also open the settings" mid-thought.
        let w = words("In the setup guide you can open the settings |1.0 and then the folder pops up quickly.")
        let notes = NoteSegmenter.buildNotes(sentences: NoteSegmenter.sentences(from: w), flagTimes: [])
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].text.contains("you can open the settings and then the folder"))
    }

    func testNewNoteOnLongPauseAndTopicStarter() {
        let w = words("The save button does nothing. |3 The title is cut off. And also the dark mode colors are off.")
        let notes = NoteSegmenter.buildNotes(sentences: NoteSegmenter.sentences(from: w), flagTimes: [])
        XCTAssertEqual(notes.map(\.text), [
            "The save button does nothing.",
            "The title is cut off.",
            "And also the dark mode colors are off."
        ])
        XCTAssertEqual(notes.map(\.index), [1, 2, 3])
    }

    func testOpinionStartsANewPoint() {
        // Real recording: praise and a bug were said ~2s apart and used to end up in one note
        let w = words("Oh, I don't see a pop-up anymore. This is excellent. |2 Nice. |1.9 I don't like it, the stop button is cut off.")
        let notes = NoteSegmenter.buildNotes(sentences: NoteSegmenter.sentences(from: w), flagTimes: [])
        XCTAssertEqual(notes.map(\.text), [
            "Oh, I don't see a pop-up anymore. This is excellent. Nice.",
            "I don't like it, the stop button is cut off."
        ])
    }

    func testFillerOnlySpeechMergesIntoNextNote() {
        let w = words("Okay. |3 So the chart on the dashboard is empty.")
        let notes = NoteSegmenter.buildNotes(sentences: NoteSegmenter.sentences(from: w), flagTimes: [])
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes[0].text, "Okay. So the chart on the dashboard is empty.")
    }

    func testFlagAfterSentenceClosesNoteAndAttaches() {
        let w = words("The save button does nothing. The spinner never stops.")
        let sentences = NoteSegmenter.sentences(from: w)
        // Flag pressed right after the first sentence (ends at 1.5s)
        let notes = NoteSegmenter.buildNotes(sentences: sentences, flagTimes: [1.6])
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes[0].isFlagged)
        XCTAssertEqual(notes[0].flagTimesSec, [1.6])
        XCTAssertFalse(notes[1].isFlagged)
    }

    func testSilentFlagBecomesItsOwnNote() {
        let w = words("The save button does nothing.")
        let notes = NoteSegmenter.buildNotes(sentences: NoteSegmenter.sentences(from: w), flagTimes: [30.0])
        XCTAssertEqual(notes.count, 2)
        XCTAssertEqual(notes[1].text, "")
        XCTAssertTrue(notes[1].isFlagged)
        XCTAssertEqual(notes[1].startSec, 30.0)
    }

    func testFlagShortlyAfterNoteEndsAttachesToIt() {
        let w = words("The chart is empty.")
        let notes = NoteSegmenter.buildNotes(sentences: NoteSegmenter.sentences(from: w), flagTimes: [3.5])
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].isFlagged)
    }

    func testTwoMidSentenceFlagsSplitIntoSeparateNotes() {
        let sentences = [
            SpokenSentence(startSec: 1.49, endSec: 3.05, text: "First thing."),
            SpokenSentence(startSec: 3.11, endSec: 4.31, text: "Right now yeah."),
            SpokenSentence(startSec: 4.37, endSec: 5.75, text: "Third part.")
        ]
        let notes = NoteSegmenter.buildNotes(sentences: sentences, flagTimes: [2.02, 5.08])
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes[0].isFlagged)
        XCTAssertEqual(notes[0].flagTimesSec, [2.02])
        XCTAssertTrue(notes[1].isFlagged)
        XCTAssertEqual(notes[1].flagTimesSec, [5.08])
    }

    func testTwoFlagsInsideOneSentenceBecomeSeparateFlaggedNotes() {
        let sentences = [SpokenSentence(startSec: 1.0, endSec: 6.0, text: "Continuous speech across two flags.")]
        let notes = NoteSegmenter.buildNotes(sentences: sentences, flagTimes: [2.0, 5.0])
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes[0].isFlagged)
        XCTAssertEqual(notes[0].flagTimesSec, [2.0])
        XCTAssertEqual(notes[0].text, "Continuous speech across two flags.")
        XCTAssertTrue(notes[1].isFlagged)
        XCTAssertEqual(notes[1].flagTimesSec, [5.0])
    }

    func testAccidentalDoubleTapWithinHalfSecondStaysOneNote() {
        let sentences = [SpokenSentence(startSec: 1.0, endSec: 4.0, text: "Double tapped the flag key.")]
        let notes = NoteSegmenter.buildNotes(sentences: sentences, flagTimes: [2.0, 2.3])
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].isFlagged)
        XCTAssertEqual(notes[0].flagTimesSec, [2.0, 2.3])
    }

    // MARK: - Steps

    func testStepsAreClicksSinceThePreviousNote() {
        var notes = [
            FeedbackNote(index: 1, startSec: 2, endSec: 5, text: "First"),
            FeedbackNote(index: 2, startSec: 12, endSec: 15, text: "Second")
        ]
        let events = [
            SessionEvent(timeSec: 1, kind: .click, x: 10, y: 10, appName: "Safari", windowTitle: "Home"),
            SessionEvent(timeSec: 4, kind: .click, x: 20, y: 20, appName: "Safari", windowTitle: "Home", elementLabel: "“Save” button"),
            SessionEvent(timeSec: 8, kind: .appSwitch, appName: "Notes"),
            SessionEvent(timeSec: 11, kind: .click, x: 30, y: 30, appName: "Notes", windowTitle: "List"),
            SessionEvent(timeSec: 6, kind: .flag, flagSource: .hotkey)
        ]
        NoteSegmenter.attachSteps(to: &notes, events: events)
        XCTAssertEqual(notes[0].steps.map(\.timeSec), [1, 4])
        XCTAssertEqual(notes[1].steps.map(\.timeSec), [8, 11])
        XCTAssertEqual(notes[0].appName, "Safari")
        XCTAssertEqual(notes[1].appName, "Notes")
        XCTAssertEqual(notes[0].steps[1].stepDescription, "Clicked “Save” button in Safari — “Home”")
        XCTAssertEqual(notes[1].steps[0].stepDescription, "Switched to Notes")
    }

    // MARK: - Whisper word output

    func testWhisperWordSegmentsBecomeWords() throws {
        let json = """
        {"transcription":[
          {"offsets":{"from":0,"to":300},"text":" The"},
          {"offsets":{"from":300,"to":700},"text":" button"},
          {"offsets":{"from":700,"to":720},"text":"."},
          {"offsets":{"from":900,"to":1200},"text":" [BLANK_AUDIO]"},
          {"offsets":{"from":2000,"to":2400},"text":" Next"}
        ]}
        """.data(using: .utf8)!
        let segments = try WhisperRunner.parseWhisperJSON(json)
        let w = WhisperRunner.words(fromWordSegments: segments)
        XCTAssertEqual(w.map(\.text), ["The", "button.", "Next"])
        XCTAssertEqual(w[2].startSec, 2.0, accuracy: 0.001)
    }
}
