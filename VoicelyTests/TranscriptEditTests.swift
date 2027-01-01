import Foundation
import SwiftData
import Testing
@testable import Voicely

@MainActor
struct TranscriptEditTests {
    private func makeNote(_ text: String, spans: [TranscriptSpan]) throws -> (ModelContainer, VoiceNote) {
        let container = try ModelContainer(for: VoiceNote.self, configurations: .init(isStoredInMemoryOnly: true))
        let note = VoiceNote(title: "Note", audioFilePath: "a.m4a")
        container.mainContext.insert(note)
        note.setTranscript(text, spans: spans)
        return (container, note)
    }

    private let speech = "Hello thare. How are you? Fine."
    private var people: SpeakerTranscript {
        SpeakerTranscript(audioPath: "a.m4a", units: [
            .init(length: 13, start: 0, speaker: 1), .init(length: 13, start: 4, speaker: 2), .init(length: 5, start: 8, speaker: 1)
        ], customNames: [2: "Ann"])
    }

    @Test func fixingAWordKeepsTheSpeakersAndTheirNames() throws {
        let (container, note) = try makeNote(speech, spans: [TranscriptSpan(length: 31, start: 0, end: 10)])
        defer { withExtendedLifetime(container) {} }
        #expect(note.setSpeakerTranscript(people))
        let edit = TranscriptEdit(note: note)
        edit.text = "Hello there, Bob. How are you? Fine."
        edit.save()
        #expect(note.transcription == edit.text)
        let speakers = try #require(note.speakerTranscript)
        #expect(speakers.units.map(\.length) == [18, 13, 5])
        #expect(speakers.units.map(\.speaker) == [1, 2, 1])
        #expect(speakers.customName(for: 2) == "Ann")
    }

    @Test func deletingAcrossSpeakersKeepsTheOthers() throws {
        let moved = try #require(TranscriptTimeline.reanchored(people, from: speech, to: "Hello you? Fine."))
        #expect(moved.units.map(\.length).reduce(0, +) == 16)
        #expect(moved.units.last == .init(length: 5, start: 8, speaker: 1))
        #expect(moved.fits(text: "Hello you? Fine."))
        // One speaker's words removed entirely.
        let dropped = try #require(TranscriptTimeline.reanchored(people, from: speech, to: "Hello thare. Fine."))
        #expect(dropped.units.map(\.speaker) == [1, 1])
        #expect(TranscriptTimeline.reanchored(people, from: speech, to: "") == nil)
        #expect(TranscriptTimeline.reanchored(people, from: "abc", to: "abd") == nil)
    }

    @Test func wordsAfterAnEditKeepTheirTimes() throws {
        let text = "One two three."
        var span = TranscriptSpan(length: 14, start: 0, end: 4)
        span.wordTimings = [.init(offset: 0, length: 3, start: 0.1, end: 0.5),
                            .init(offset: 4, length: 3, start: 1, end: 1.5),
                            .init(offset: 8, length: 5, start: 2, end: 3)]
        let fixed = try #require(TranscriptTimeline.reanchored([span], from: text, to: "One twelve three."))
        #expect(fixed[0].wordTimings == [.init(offset: 0, length: 3, start: 0.1, end: 0.5),
                                         .init(offset: 4, length: 6, start: 1, end: 1.5),
                                         .init(offset: 11, length: 5, start: 2, end: 3)])
        let removed = try #require(TranscriptTimeline.reanchored([span], from: text, to: "One three."))
        #expect(removed[0].wordTimings?.map(\.start) == [0.1, 2])
        #expect(removed[0].wordTimings?.last?.offset == 4)
    }

    @Test func removingASentenceLeavesTheNextSpeakerAlone() throws {
        // Both sentences start with "So ", which makes the removal ambiguous.
        let text = "So we start. So they end. Bye."
        let speakers = SpeakerTranscript(audioPath: "a", units: [
            .init(length: 13, start: 0, speaker: 1), .init(length: 13, start: 4, speaker: 2), .init(length: 4, start: 8, speaker: 1)
        ])
        let first = try #require(TranscriptTimeline.reanchored(speakers, from: text, to: "So they end. Bye."))
        #expect(first.units == Array(speakers.units.dropFirst()))
        let second = try #require(TranscriptTimeline.reanchored(speakers, from: text, to: "So we start. Bye."))
        #expect(second.units == [speakers.units[0], speakers.units[2]])
    }

    @Test func wordsFollowTheirSliceWhenAnEditMergesTwo() throws {
        var first = TranscriptSpan(length: 4, start: 0, end: 2)
        first.wordTimings = [.init(offset: 0, length: 3, start: 0, end: 1)]
        var second = TranscriptSpan(length: 7, start: 2, end: 5)
        second.wordTimings = [.init(offset: 0, length: 3, start: 2, end: 3), .init(offset: 4, length: 3, start: 4, end: 5)]
        let merged = try #require(TranscriptTimeline.reanchored([first, second], from: "aaa\nbbb ccc", to: "aaXbb ccc"))
        #expect(merged.count == 1)
        #expect(merged[0].wordTimings?.last == .init(offset: 6, length: 3, start: 4, end: 5))
    }

    @Test func untouchedTextIsNotWritten() throws {
        let (container, note) = try makeNote(speech, spans: [TranscriptSpan(length: 31, start: 0, end: 10)])
        defer { withExtendedLifetime(container) {} }
        let data = note.transcriptSpansData
        let edit = TranscriptEdit(note: note)
        edit.save()
        #expect(note.transcription == speech)
        #expect(note.transcriptSpansData == data)
    }

    @Test func onlyTheEditedWordsLeaveTheStoredScript() {
        // Shown in Traditional, stored in Simplified.
        #expect(TranscriptEdit.merged(stored: "\u{8BF4}\u{8BDD} ok \u{8BF4}", shown: "\u{8AAA}\u{8A71} ok \u{8AAA}",
                                      edited: "\u{8AAA}\u{8A71} yes \u{8AAA}") == "\u{8BF4}\u{8BDD} yes \u{8BF4}")
        #expect(TranscriptEdit.merged(stored: "abc", shown: "abc", edited: "abd") == "abd")
    }

    @Test func aNewerTranscriptIsNotOverwrittenUntilTheUserDecides() throws {
        let (container, note) = try makeNote("One.", spans: [TranscriptSpan(length: 4, start: 0, end: 1)])
        defer { withExtendedLifetime(container) {} }
        let edit = TranscriptEdit(note: note)
        edit.text = "One more."
        note.setTranscript("Two.", spans: nil)
        #expect(edit.isOutdated)
        edit.save()
        #expect(note.transcription == "Two.")
        edit.keepOverNewerText()
        edit.save()
        #expect(note.transcription == "One more.")
    }
}
