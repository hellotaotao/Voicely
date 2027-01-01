import Foundation
import Testing
@testable import Voicely

struct SpeakerTranscriptTests {
    private func token(_ location: Int, _ length: Int, _ start: Double, _ end: Double) -> SpeakerAlignedToken {
        .init(range: NSRange(location: location, length: length), start: start, end: end)
    }

    private func segment(_ speaker: Int, _ start: Double, _ end: Double) -> SpeakerTimeRange {
        .init(speaker: speaker, start: start, end: end)
    }

    private func spans(_ text: String) -> [TranscriptSpan] {
        [.init(length: text.utf16.count, start: 0, end: 8)]
    }

    @Test func numbersSpeakersInTranscriptOrderAndKeepsTheirNumber() throws {
        let text = "First. Then. First."
        let payload = try #require(SpeakerTranscriptBuilder.make(
            text: text, spans: spans(text), audioPath: "a",
            tokens: [token(0, 5, 0.5, 1.5), token(7, 4, 2, 3), token(13, 5, 4, 5)],
            segments: [segment(6, 0, 1.5), segment(1, 2, 3), segment(6, 4, 5)]
        ))
        #expect(payload.units.map(\.speaker) == [1, 2, 1])
        #expect(payload.units.map(\.start) == [0.5, 2, 4])
        #expect(payload.units.map(\.length).reduce(0, +) == text.utf16.count)
    }

    @Test func insertsChangeOfSpeakerInsideLongSentenceAtAlignedWord() throws {
        let text = "Welcome everyone please continue."
        let payload = try #require(SpeakerTranscriptBuilder.make(
            text: text, spans: spans(text), audioPath: "a",
            tokens: [token(0, 7, 0, 0.8), token(8, 8, 0.9, 1.8),
                     token(17, 6, 2.0, 2.6), token(24, 8, 2.7, 3.3)],
            segments: [segment(3, 0, 1.8), segment(5, 2, 3.3)]
        ))
        #expect(payload.units.map(\.speaker) == [1, 2])
        #expect(payload.units.map(\.length) == [17, 16])
        #expect(payload.units.last?.start == 2)
    }

    @Test func overlappingVoicesAndUnalignedTextRemainUnknown() throws {
        let text = "Overlap. Missing. Clear."
        let payload = try #require(SpeakerTranscriptBuilder.make(
            text: text, spans: spans(text), audioPath: "a",
            tokens: [token(0, 7, 0, 1), token(18, 5, 4, 5)],
            segments: [segment(4, 0, 1), segment(7, 0, 1), segment(7, 4, 5)]
        ))
        #expect(payload.units.map(\.speaker) == [nil, nil, 1])
        #expect(payload.units[1].start == nil)
    }

    @Test func cannotDoubleCountDuplicateSegmentsOrAssignFromTinyOverlap() {
        let text = "Unclear."
        // 0.2 s of speech once merged; counted twice it would reach the 0.3 s minimum.
        #expect(SpeakerTranscriptBuilder.make(
            text: text, spans: spans(text), audioPath: "a", tokens: [token(0, 7, 0, 1)],
            segments: [segment(0, 0, 0.2), segment(0, 0.1, 0.2)]
        ) == nil)
    }

    @Test func sentenceGoesToItsOnlyVoiceEvenWhenPausesFillMostOfIt() throws {
        let text = "We should ship it next week."
        let payload = try #require(SpeakerTranscriptBuilder.make(
            text: text, spans: spans(text), audioPath: "a", tokens: [token(0, 27, 0, 4)],
            // 1.5 s heard in a 4 s sentence: far-field speech the model partly misses.
            segments: [segment(2, 0.2, 1.2), segment(2, 2.5, 3.0)]
        ))
        #expect(payload.units.map(\.speaker) == [1])
    }

    @Test func splitsLongSentenceWhenEachWordIsOnlyPartlyHeard() throws {
        let text = "Welcome everyone please continue."
        let payload = try #require(SpeakerTranscriptBuilder.make(
            text: text, spans: spans(text), audioPath: "a",
            tokens: [token(0, 7, 0, 0.8), token(8, 8, 0.9, 1.8),
                     token(17, 6, 2.0, 2.6), token(24, 8, 2.7, 3.3)],
            segments: [segment(3, 0.1, 0.3), segment(3, 1.0, 1.3), segment(5, 2.1, 2.3), segment(5, 2.8, 3.0)]
        ))
        #expect(payload.units.map(\.speaker) == [1, 2])
        #expect(payload.units.map(\.length) == [17, 16])
    }

    @Test func assignsShortUtterancesOnlyWhenAudioContinuesIntoTheNextTurn() throws {
        let text = "Not yet. It's still in progress. Great. How many people are searching?"
        let source = text as NSString
        func timed(_ word: String, _ start: Double, _ end: Double) -> SpeakerAlignedToken {
            .init(range: source.range(of: word), start: start, end: end)
        }
        let payload = try #require(SpeakerTranscriptBuilder.make(
            text: text, spans: spans(text), audioPath: "a",
            tokens: [
                timed("Not", 0, 0.2), timed("yet", 0.2, 0.5), timed("It's still in progress", 0.65, 2.5),
                timed("Great", 2.8, 3.13), timed("How many people are searching", 3.27, 5.25)
            ],
            segments: [segment(0, 0.32, 2.55), segment(1, 3.02, 5.3)]
        ))
        #expect(payload.units.map(\.speaker) == [1, 1, 2, 2])
        #expect(payload.units.map(\.start) == [0, 0.65, 2.8, 3.27])
        let presentation = try #require(SpeakerTranscriptPresentation(
            text: text, speakers: payload, label: { "S\($0 ?? 0)" }
        ))
        #expect(presentation.headings.count == 2)
        #expect(presentation.playbackUnits.map(\.start) == [0, 0.65, 2.8, 3.27])
    }

    @Test func shortUtteranceStaysUnknownWithoutAContinuousUncontestedRange() throws {
        let text = "Not yet. Still in progress."
        let words = [token(0, 3, 0, 0.2), token(4, 3, 0.2, 0.5), token(9, 17, 0.65, 1.7)]
        let rejected: [[SpeakerTimeRange]] = [
            [segment(0, 0.65, 2)], // No audio evidence in the short utterance.
            [segment(0, 0.32, 0.55), segment(0, 0.6, 2)], // Same speaker but disjoint ranges.
            [segment(0, 0.32, 2), segment(1, 0, 0.20)], // Another voice in the short utterance.
            [segment(0, 0.32, 2), segment(1, 0.5, 0.60)], // Another voice in the gap.
            [segment(0, 0.32, 2), segment(1, 0.66, 0.75)], // Another voice as the next sentence starts.
            [segment(0, 0.49, 2)] // A single 10 ms frame is not enough evidence.
        ]
        for segments in rejected {
            let payload = try #require(SpeakerTranscriptBuilder.make(
                text: text, spans: spans(text), audioPath: "a", tokens: words, segments: segments
            ))
            #expect(payload.units.map(\.speaker) == [nil, 1])
        }
    }

    @Test func shortUtteranceStaysUnknownWithMissingTimingOrALongPause() throws {
        let text = "Not yet. Still in progress."
        let next = token(9, 17, 1.0, 2.3)
        for words in [[token(4, 3, 0.2, 0.5), token(9, 17, 0.65, 1.7)],
                      [token(0, 3, 0, 0.2), token(4, 3, 0.2, 0.5), next]] {
            let payload = try #require(SpeakerTranscriptBuilder.make(
                text: text, spans: spans(text), audioPath: "a", tokens: words, segments: [segment(0, 0.32, 2.5)]
            ))
            #expect(payload.units.map(\.speaker) == [nil, 1])
        }
    }

    @Test func shortUtteranceStaysUnknownWhenOnlyItsInteriorHasReliableTiming() throws {
        for text in ["Oh, thank you. Still in progress.", "Thank you, oh. Still in progress."] {
            let source = text as NSString
            let words: [SpeakerAlignedToken] = [
                .init(range: source.range(of: "thank you", options: .caseInsensitive), start: 0.2, end: 0.65),
                .init(range: source.range(of: "Still in progress"), start: 0.78, end: 2)
            ]
            let payload = try #require(SpeakerTranscriptBuilder.make(
                text: text, spans: spans(text), audioPath: "a", tokens: words, segments: [segment(0, 0.5, 2.1)]
            ))
            #expect(payload.units.map(\.speaker) == [nil, 1])
        }
    }

    @Test func transcriptPresentationPreservesSearchAndPlaybackCoordinates() throws {
        let text = "A🙂. Bye."
        let speakers = SpeakerTranscript(audioPath: "a", units: [
            .init(length: 4, start: 1, speaker: 1),
            .init(length: 5, start: 3, speaker: 2)
        ])
        let presentation = try #require(SpeakerTranscriptPresentation(
            text: text, speakers: speakers, label: { "S\($0 ?? 0)" }
        ))
        #expect(presentation.text == "S1\nA🙂.\n\nS2\nBye.")
        let original = (text as NSString).range(of: "Bye")
        let displayed = presentation.displayRange(for: original)
        #expect((presentation.text as NSString).substring(with: displayed) == "Bye")
        #expect(presentation.displayRange(for: NSRange(location: 4, length: 1)).length == 0)
        let cut = try #require(presentation.trimmedDisplayRange(fromSource: 4, sourceLength: 9))
        #expect((presentation.text as NSString).substring(with: cut) == "S2\nBye.")
        let crossesTurn = presentation.displayRange(for: NSRange(location: 3, length: 2))
        #expect(presentation.textRanges(in: crossesTurn).map {
            (presentation.text as NSString).substring(with: $0)
        } == ["."])
        #expect(presentation.playbackUnits.map(\.start) == [1, 3])
    }

    @Test func shortUncertainStretchJoinsTheTurnBeforeItBehindATag() throws {
        func present(_ text: String, _ units: [SpeakerTranscript.Unit]) throws -> SpeakerTranscriptPresentation {
            try #require(SpeakerTranscriptPresentation(
                text: text, speakers: SpeakerTranscript(audioPath: "a", units: units), label: { "S\($0 ?? 0)" },
                uncertainTag: "?"
            ))
        }
        func inlineText(_ presentation: SpeakerTranscriptPresentation) -> [String] {
            presentation.inlineUncertainRanges.map { (presentation.text as NSString).substring(with: $0) }
        }
        let text = "First part. Yeah. Second part."
        // A quick interjection the speaker talks straight through.
        let through = try present(text, [
            .init(length: 11, start: 0, speaker: 1), .init(length: 6, start: 5, speaker: nil),
            .init(length: 13, start: 6.5, speaker: 1)
        ])
        #expect(through.text == "S1\nFirst part. \u{2009}?\u{2009} Yeah. Second part.")
        #expect(through.shareText == "S1\nFirst part. Yeah. Second part.")
        #expect(inlineText(through) == ["Yeah."])
        #expect(through.inlineUncertainTags.map { (through.text as NSString).substring(with: $0) } == ["\u{2009}?\u{2009}"])
        #expect(through.editableHeadings.count == 1)
        // Search and playback still land on the words, not on the tag.
        let yeah = through.displayRange(for: (text as NSString).range(of: "Yeah"))
        #expect((through.text as NSString).substring(with: yeah) == "Yeah")
        let second = through.displayRange(for: (text as NSString).range(of: "Second"))
        #expect((through.text as NSString).substring(with: second) == "Second")
        #expect(through.playbackUnits.map { (through.text as NSString).substring(with: $0.range) }
                == ["First part.", "Yeah.", " Second part."])
        // The speaker stops for it.
        let stopped = try present(text, [
            .init(length: 11, start: 0, speaker: 1), .init(length: 6, start: 5, speaker: nil),
            .init(length: 13, start: 8.5, speaker: 1)
        ])
        #expect(stopped.headings.count == 3)
        #expect(stopped.inlineUncertainRanges.isEmpty)
        // At a change of speaker no pause rule applies.
        let change = try present(text, [
            .init(length: 11, start: 0, speaker: 1), .init(length: 6, start: 5, speaker: nil),
            .init(length: 13, start: 20, speaker: 2)
        ])
        #expect(change.text == "S1\nFirst part. \u{2009}?\u{2009} Yeah.\n\nS2\nSecond part.")
        #expect(change.shareText == "S1\nFirst part. Yeah.\n\nS2\nSecond part.")
        #expect(inlineText(change) == ["Yeah."])

        let long = "First part. One two three four five six seven. Second part."
        let longStretch = try present(long, [
            .init(length: 11, start: 0, speaker: 1), .init(length: 35, start: 5, speaker: nil),
            .init(length: 13, start: 6, speaker: 1)
        ])
        #expect(longStretch.headings.count == 3)
        // Nothing comes before the first stretch to join.
        let opening = try present("Yeah. Second part.", [
            .init(length: 5, start: 0, speaker: nil), .init(length: 13, start: 1, speaker: 1)
        ])
        #expect(opening.headings.count == 2)
        #expect(opening.inlineUncertainRanges.isEmpty)
    }

    @Test func spokenWordCountTreatsTwoIdeographsAsOneWord() {
        #expect(SpeakerTranscriptPresentation.spokenWordCount("Oh, that's good. 15 minutes!") == 5)
        #expect(SpeakerTranscriptPresentation.spokenWordCount("好的，没问题。") == 2.5)
        #expect(SpeakerTranscriptPresentation.spokenWordCount("OK 好的") == 2)
    }

    @Test func uncertainUnalignedSentenceKeepsItsEstimatedPlaybackTarget() throws {
        let text = "One. Two. Three."
        let speakers = SpeakerTranscript(audioPath: "a", units: [
            .init(length: 4, start: 1, speaker: 1),
            .init(length: 5, start: nil, speaker: nil),
            .init(length: 7, start: 2, speaker: 2)
        ])
        let presentation = try #require(SpeakerTranscriptPresentation(
            text: text, speakers: speakers, fallbackSpans: spans(text), label: { "S\($0 ?? 0)" }
        ))
        #expect(presentation.playbackUnits.count == 3)
        let estimated = presentation.playbackUnits[1].start
        #expect(estimated > 1 && estimated < 2)
        #expect((presentation.text as NSString).substring(with: presentation.playbackUnits[1].range) == "Two.")
    }

    @Test @MainActor func storedLabelsRequireMatchingAudioAndTextAndDowngradeGracefully() throws {
        let note = VoiceNote(title: "Note", audioFilePath: "a")
        note.setTranscript("Hi.", spans: spans("Hi."))
        let originalData = note.transcriptSpansData
        #expect(note.speakerTranscript == nil)
        #expect(note.setSpeakerTranscript(.init(
            audioPath: "a", units: [.init(length: 3, start: 1, speaker: 1)]
        )))
        #expect(note.speakerTranscript?.units.first?.speaker == 1)
        #expect(note.transcriptSpans == spans("Hi."))
        note.audioFilePath = "b"
        #expect(note.speakerTranscript == nil)
        note.audioFilePath = "a"
        note.transcription = "No."
        #expect(note.speakerTranscript == nil)
        note.transcription = "Hi."
        note.applyEditedTranscript("Hi!")
        #expect(note.speakerTranscript?.units == [.init(length: 3, start: 1, speaker: 1)])
        note.transcriptSpansData = originalData
        note.transcription = "Hi."
        #expect(note.transcriptSpans == spans("Hi."))
        #expect(note.speakerTranscript == nil)
    }

    @Test @MainActor func invalidPayloadDoesNotReplaceExistingData() {
        let note = VoiceNote(title: "Note", audioFilePath: "a")
        note.setTranscript("Hi.", spans: spans("Hi."))
        let original = note.transcriptSpansData
        let wroteInvalidLabels = note.setSpeakerTranscript(.init(
            audioPath: "a", units: [.init(length: 9, start: 1, speaker: 1)]
        ))
        #expect(wroteInvalidLabels == false)
        #expect(note.transcriptSpansData == original)
    }
}

