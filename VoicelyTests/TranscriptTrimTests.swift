import AVFoundation
import Foundation
import SwiftData
import Testing
import UIKit
@testable import Voicely

struct TranscriptTrimTests {
    /// "aaa\n" 0–10 s, "bbb\n" 10–20 s, "ccc" 20–30 s, in a 60 s recording.
    private let text = "aaa\nbbb\nccc"
    private let spans = [
        TranscriptSpan(length: 4, start: 0, end: 10),
        TranscriptSpan(length: 4, start: 10, end: 20),
        TranscriptSpan(length: 3, start: 20, end: 30)
    ]

    // MARK: Cuts

    @Test func cutsSitOnSliceBoundariesAndAfterTheLastWords() {
        let cuts = TranscriptTrim.cuts(spans: spans, duration: 60)
        #expect(cuts == [
            TranscriptTrimCut(keptSpans: 1, time: 10),
            TranscriptTrimCut(keptSpans: 2, time: 20),
            TranscriptTrimCut(keptSpans: 3, time: 30)
        ])
        #expect(TranscriptTrim.afterLastWords(in: cuts, spans: spans)?.keptSpans == 3)
    }

    @Test func theAudioEndsWhereTheKeptTextEnds() {
        // A silent stretch with no text between 10 s and 40 s goes with the tail.
        let gapped = [TranscriptSpan(length: 4, start: 0, end: 10), TranscriptSpan(length: 3, start: 40, end: 50)]
        let cuts = TranscriptTrim.cuts(spans: gapped, duration: 50.5)
        #expect(cuts == [TranscriptTrimCut(keptSpans: 1, time: 10)])
    }

    @Test func noCutWhenNothingFollowsTheLastWords() {
        #expect(TranscriptTrim.cuts(spans: [spans[0]], duration: 10.5).isEmpty)
        #expect(TranscriptTrim.cuts(spans: [], duration: 60).isEmpty)
        #expect(TranscriptTrim.afterLastWords(in: TranscriptTrim.cuts(spans: spans, duration: 30.5), spans: spans) == nil)
    }

    @Test func waveformAdjustmentsDoNotSnapBackToTheNearestSlice() {
        let map = TrimAlignment(text: text, spans: spans, speakers: nil, duration: 60)
        #expect(map.cut(at: 10) == TranscriptTrimCut(keptSpans: 1, time: 10))
        #expect(map.cut(at: 17) == TranscriptTrimCut(keptSpans: 2, time: 17))
        #expect(map.cut(at: 45) == TranscriptTrimCut(keptSpans: 3, time: 45))
    }

    @Test func silenceInsideAnUntimedFinalSpanStillOffersAnEndCut() {
        let whole = [TranscriptSpan(length: 11, start: 0, end: 60)]
        var map = TrimAlignment(text: text, spans: whole, speakers: nil, duration: 60)
        let levels: [Float] = [-22, -16, -18, -24] + Array(repeating: -76, count: 56)
        map.refineEnd(levels: levels, lastKnownStart: 12)
        #expect(map.lastWords.time == 60)
        map.refineEnd(levels: levels, lastKnownStart: 2)
        #expect(map.lastWords.time == 4.5)
        let earlier = map.cut(at: map.lastWords.time - 0.5)
        #expect(TranscriptTrim.keptLength(of: earlier, spans: whole) == 11)
        #expect(map.cut(at: 2).partialLength == 4)
        #expect(TranscriptTrim.keptLength(of: map.cut(at: 5), spans: whole) == 11)
    }

    @Test func refiningTheTailPreservesTheFinalSpeakersRealStart() {
        let speakers = SpeakerTranscript(audioPath: "old", units: [
            .init(length: 4, start: 0, speaker: 1),
            .init(length: 7, start: 3, speaker: 2)
        ])
        let whole = [TranscriptSpan(length: 11, start: 0, end: 60)]
        var map = TrimAlignment(text: text, spans: whole, speakers: speakers, duration: 60)
        map.refineEnd(levels: [-20, -19, -30, -20] + Array(repeating: -80, count: 56), lastKnownStart: 3)
        #expect(map.lastWords.time == 4.5)
        #expect(map.cut(at: 3).partialLength == 4)
        #expect(TranscriptTrim.keptLength(of: map.cut(at: 4), spans: whole) == 11)
    }

    // MARK: Tapped sentences

    private func keptText(_ cut: TranscriptTrimCut, of text: String, spans: [TranscriptSpan]) -> String {
        (text as NSString).substring(to: TranscriptTrim.keptLength(of: cut, spans: spans))
    }

    @Test func aTappedSentenceIsCutWhereItStartsNotWhereItsTimeIsEstimated() {
        let speech = "One. “Two three.”"
        var whole = [TranscriptSpan(length: speech.utf16.count, start: 0, end: 3)]
        whole[0].wordTimings = [TranscriptWordTiming(offset: 0, length: 4, start: 0, end: 0.3),
                                TranscriptWordTiming(offset: 6, length: 3, start: 0.4, end: 0.8),
                                TranscriptWordTiming(offset: 10, length: 5, start: 2.2, end: 2.9)]
        let units = TranscriptTimeline.units(text: speech, spans: whole.map { $0.withoutWordTimings() })
        let map = TrimAlignment(text: speech, spans: whole, speakers: nil, duration: 3)
        let cut = map.cut(beforeTextAt: units[1].range.location)
        #expect(keptText(cut, of: speech, spans: whole) == "One. ")
        #expect(cut.time == 0.4)
    }

    @Test func aTappedSentenceFollowsTheQuietTail() {
        let speech = "First one here. Second one here. Third one here."
        let whole = [TranscriptSpan(length: speech.utf16.count, start: 0, end: 28)]
        let units = TranscriptTimeline.units(text: speech, spans: whole)
        var map = TrimAlignment(text: speech, spans: whole, speakers: nil, duration: 28)
        let before = map.cut(beforeTextAt: units[1].range.location)
        map.refineEnd(levels: Array(repeating: -20, count: 12) + Array(repeating: -80, count: 16), lastKnownStart: 0)
        let second = map.cut(beforeTextAt: units[1].range.location)
        let third = map.cut(beforeTextAt: units[2].range.location)
        #expect(keptText(second, of: speech, spans: whole) == "First one here. ")
        #expect(keptText(third, of: speech, spans: whole) == "First one here. Second one here. ")
        #expect(second.partialLength == before.partialLength)
        #expect(abs(second.time - before.time * 12 / 28) < 0.001)
        #expect(second.time < third.time && third.time < 12)
        // Nudging the waveform from there still finds the same words.
        let nudged = keptText(map.cut(at: second.time), of: speech, spans: whole)
        #expect(nudged.trimmingCharacters(in: .whitespaces) == "First one here.")
    }

    @Test func aTappedSentenceAtASliceStartCutsBetweenSlices() {
        let map = TrimAlignment(text: text, spans: spans, speakers: nil, duration: 60)
        #expect(map.cut(beforeTextAt: 4) == TranscriptTrimCut(keptSpans: 1, time: 10))
        #expect(map.cut(beforeTextAt: 8) == TranscriptTrimCut(keptSpans: 2, time: 20))
        #expect(map.cut(beforeTextAt: 0) == TranscriptTrimCut(keptSpans: 0, time: 0))
    }

    @Test func aTapUnderASpeakerHeadingMapsBackToTheSourceText() throws {
        let speech = "Hello there. Hi. Bye."
        let people = SpeakerTranscript(audioPath: "a", units: [
            .init(length: 12, start: 0, speaker: 1), .init(length: 4, start: 5, speaker: 2), .init(length: 5, start: 8, speaker: 1)
        ])
        let whole = [TranscriptSpan(length: speech.utf16.count, start: 0, end: 10)]
        let shown = try #require(SpeakerTranscriptPresentation(text: speech, speakers: people, fallbackSpans: whole,
                                                              label: { "Speaker \($0 ?? 0)" }))
        let offsets = shown.playbackUnits.compactMap { shown.sourceLocation(forDisplay: $0.range.location) }
        #expect(offsets == [0, 13, 17])
        let map = TrimAlignment(text: speech, spans: whole, speakers: people, duration: 10)
        #expect(offsets.map { map.cut(beforeTextAt: $0).time } == [0, 5, 8])
        #expect(keptText(map.cut(beforeTextAt: 17), of: speech, spans: whole) == "Hello there. Hi. ")
    }

    @Test func aSingleWordTimedSliceCanStillLoseItsSilentTail() {
        // English mode: Parakeet's one slice runs to the end of the file, but
        // its word times show where the talking stopped.
        var whole = [TranscriptSpan(length: 11, start: 0, end: 60)]
        whole[0].wordTimings = [TranscriptWordTiming(offset: 0, length: 3, start: 1, end: 2),
                                TranscriptWordTiming(offset: 8, length: 3, start: 28, end: 30)]
        let cuts = TranscriptTrim.cuts(spans: whole, duration: 60)
        #expect(cuts == [TranscriptTrimCut(keptSpans: 1, time: 30 + TranscriptTrim.lastWordPadding)])
        #expect(TranscriptTrim.afterLastWords(in: cuts, spans: whole) == cuts.first)
    }

    @Test func aWordRunningPastItsSliceMovesTheCutAfterIt() {
        var timed = spans
        timed[0].wordTimings = [TranscriptWordTiming(offset: 0, length: 3, start: 9, end: 10.4)]
        let cuts = TranscriptTrim.cuts(spans: timed, duration: 60)
        #expect(cuts.first == TranscriptTrimCut(keptSpans: 1, time: 10.4))
    }

    @Test func aTappedSentenceKeepsAWordThatRunsIntoItsSlice() {
        var timed = spans
        timed[0].wordTimings = [TranscriptWordTiming(offset: 0, length: 3, start: 9, end: 10.4)]
        let map = TrimAlignment(text: text, spans: timed, speakers: nil, duration: 60)
        #expect(map.cut(beforeTextAt: 4) == TranscriptTrimCut(keptSpans: 1, time: 10.4))
        #expect(map.cut(beforeTextAt: 0).time == 9)
        #expect(map.cut(beforeTextAt: 8) == TranscriptTrimCut(keptSpans: 2, time: 20))
    }

    @Test func aCutPlacedBeforeTheScanEndsFollowsTheQuietTail() {
        let speech = "First one here. Second one here. Third one here."
        let whole = [TranscriptSpan(length: speech.utf16.count, start: 0, end: 28)]
        let before = TrimAlignment(text: speech, spans: whole, speakers: nil, duration: 28)
        var after = before
        after.refineEnd(levels: Array(repeating: -20, count: 12) + Array(repeating: -80, count: 16), lastKnownStart: 0)
        let second = TranscriptTimeline.units(text: speech, spans: whole)[1].range.location
        let tapped = before.cut(beforeTextAt: second)
        #expect(after.updated(tapped, sentence: second, from: before) == after.cut(beforeTextAt: second))
        #expect(after.updated(before.lastWords, sentence: nil, from: before) == after.lastWords)
        // Adjusted by hand: the time stays, the text is what was said by then.
        let adjusted = after.updated(before.cut(at: 10), sentence: nil, from: before)
        #expect(adjusted == after.cut(at: 10))
        #expect(adjusted.time == 10)
    }

    // MARK: Text

    @Test func keepsTheTextBeforeTheCutWithoutItsJoiningLineBreak() throws {
        let cut = TranscriptTrimCut(keptSpans: 2, time: 20)
        let result = try #require(TranscriptTrim.apply(cut, text: text, spans: spans, speakers: nil, audioPath: "new.m4a"))
        #expect(result.text == "aaa\nbbb")
        #expect(result.spans.map(\.length) == [4, 3])
        #expect(result.spans.map(\.end) == [10, 20])
        #expect(TranscriptTimeline.fits(result.spans, result.text))
    }

    @Test func cuttingAfterTheLastWordsKeepsAllTheText() throws {
        let cut = TranscriptTrimCut(keptSpans: 3, time: 30)
        let result = try #require(TranscriptTrim.apply(cut, text: text, spans: spans, speakers: nil, audioPath: "new.m4a"))
        #expect(result.text == text)
        #expect(result.spans == spans)
    }

    @Test func wordTimesOfKeptWordsSurvive() throws {
        var timed = spans
        timed[1].wordTimings = [TranscriptWordTiming(offset: 0, length: 3, start: 11, end: 12)]
        let result = try #require(TranscriptTrim.apply(TranscriptTrimCut(keptSpans: 2, time: 20), text: text,
                                                       spans: timed, speakers: nil, audioPath: "new.m4a"))
        #expect(result.spans[1].wordTimings == timed[1].wordTimings)
    }

    @Test func keptTimesEndAtTheCut() throws {
        var whole = [TranscriptSpan(length: 11, start: 0, end: 60)]
        whole[0].wordTimings = [TranscriptWordTiming(offset: 0, length: 3, start: 1, end: 2),
                                TranscriptWordTiming(offset: 8, length: 3, start: 30, end: 31),
                                TranscriptWordTiming(offset: 4, length: 3, start: 40, end: 41)]
        let result = try #require(TranscriptTrim.apply(TranscriptTrimCut(keptSpans: 1, time: 30.5), text: text,
                                                       spans: whole, speakers: nil, audioPath: "new.m4a"))
        #expect(result.spans[0].end == 30.5)
        #expect(result.spans[0].wordTimings?.map(\.start) == [1, 30])
        #expect(result.spans[0].wordTimings?.last?.end == 30.5)
    }

    @Test func speakerLabelsAreCutAndBoundToTheNewAudio() throws {
        let speakers = SpeakerTranscript(audioPath: "old.m4a", units: [
            .init(length: 4, start: 0, speaker: 1),
            .init(length: 4, start: 10, speaker: 2),
            .init(length: 3, start: 20, speaker: 1)
        ], customNames: [2: "Ana"])
        let result = try #require(TranscriptTrim.apply(TranscriptTrimCut(keptSpans: 2, time: 20), text: text,
                                                       spans: spans, speakers: speakers, audioPath: "new.m4a"))
        let kept = try #require(result.speakers)
        #expect(kept.audioPath == "new.m4a")
        #expect(kept.units.map(\.length) == [4, 3])
        #expect(kept.customName(for: 2) == "Ana")
        #expect(kept.fits(text: result.text, audioPath: "new.m4a"))
    }

    @Test func labelsWithNoSpeakerLeftAreDropped() throws {
        let speakers = SpeakerTranscript(audioPath: "old.m4a", units: [
            .init(length: 8, start: 0, speaker: nil),
            .init(length: 3, start: 20, speaker: 1)
        ])
        let result = try #require(TranscriptTrim.apply(TranscriptTrimCut(keptSpans: 2, time: 20), text: text,
                                                       spans: spans, speakers: speakers, audioPath: "new.m4a"))
        #expect(result.speakers == nil)
    }

    @Test func rejectsACutTheSpansCannotMake() {
        #expect(TranscriptTrim.apply(TranscriptTrimCut(keptSpans: 0, time: 0), text: text, spans: spans,
                                     speakers: nil, audioPath: "new.m4a") == nil)
        #expect(TranscriptTrim.apply(TranscriptTrimCut(keptSpans: 2, time: 20), text: text + "!", spans: spans,
                                     speakers: nil, audioPath: "new.m4a") == nil)
    }

    @Test func theStruckTextTakesTheSpeakerHeadingOfTheRemovedTurn() throws {
        let speakers = SpeakerTranscript(audioPath: "old.m4a", units: [
            .init(length: 4, start: 0, speaker: 1),
            .init(length: 4, start: 10, speaker: 2),
            .init(length: 3, start: 20, speaker: 1)
        ])
        let presentation = try #require(SpeakerTranscriptPresentation(
            text: text, speakers: speakers, label: { "Speaker \($0 ?? 0)" }))
        let range = try #require(presentation.trimmedDisplayRange(fromSource: 8, sourceLength: 11))
        let display = presentation.text as NSString
        let struck = display.substring(with: range)
        #expect(struck.contains("Speaker 1"))
        #expect(struck.hasSuffix("ccc"))
        #expect(!display.substring(to: range.location).contains("ccc"))
        #expect(display.substring(to: range.location).contains("bbb"))
        #expect(NSMaxRange(range) == display.length)
    }

    @Test func theStruckTextWithinATurnLeavesItsHeading() throws {
        let speakers = SpeakerTranscript(audioPath: "old.m4a", units: [
            .init(length: 4, start: 0, speaker: 1),
            .init(length: 7, start: 10, speaker: 2)
        ])
        let presentation = try #require(SpeakerTranscriptPresentation(
            text: text, speakers: speakers, label: { "Speaker \($0 ?? 0)" }))
        let range = try #require(presentation.trimmedDisplayRange(fromSource: 8, sourceLength: 11))
        let struck = (presentation.text as NSString).substring(with: range)
        #expect(struck.trimmingCharacters(in: .whitespacesAndNewlines) == "ccc")
    }

    @Test func inlineCutRowsDoNotShiftSentenceOrSearchOffsets() {
        let gaps = [
            TranscriptCutInsertion(location: 4, length: 3, attachmentLocation: 5),
            TranscriptCutInsertion(location: 8, length: 2, attachmentLocation: 11)
        ]
        #expect(TranscriptCutInsertion.laidOutRanges(for: NSRange(location: 2, length: 8), inserting: gaps) == [
            NSRange(location: 2, length: 2), NSRange(location: 7, length: 4), NSRange(location: 13, length: 2)
        ])
        #expect(TranscriptCutInsertion.displayLocation(for: 5, inserting: gaps) == nil)
        #expect(TranscriptCutInsertion.displayLocation(for: 11, inserting: gaps) == nil)
        #expect(TranscriptCutInsertion.displayLocation(for: 7, inserting: gaps) == 4)
        #expect(TranscriptCutInsertion.displayLocation(for: 13, inserting: gaps) == 8)
    }

    @MainActor
    @Test func cutControlsHaveRoomBetweenPassagesAndHoverStrikesOnlyTheChosenSide() throws {
        let surface = TranscriptSurface(frame: .zero)
        let coordinator = TappableTranscriptView.Coordinator(onSeek: { _ in })
        coordinator.surface = surface
        coordinator.textView = surface.textView
        surface.onLayout = { coordinator.layoutDidChange(widthChanged: $0) }
        surface.textView.isScrollEnabled = false
        let line = TranscriptCutLine(cut: TranscriptTrimCut(keptSpans: 1, time: 10), location: 4,
                                     removedBefore: "00:10", removedAfter: "00:50", hasFollowingText: true,
                                     suggestion: nil, isBusy: false)
        let leading = NSRange(location: 0, length: 4)
        coordinator.apply(text: text, spans: spans, speakerPresentation: nil, trimmedRange: leading,
                          cutLines: [line], locale: Locale(identifier: "en"), currentTime: nil, followsPlayback: true)
        let width: CGFloat = 320
        surface.frame.size = CGSize(width: width, height: coordinator.height(for: width, in: surface.textView))
        surface.layoutIfNeeded()
        let textView = surface.textView
        let row = try #require(surface.subviews.last?.subviews.first)
        #expect(row.frame.height >= 35)
        #expect(row.frame.width == width)
        let attributed = try #require(textView.attributedText)
        #expect(attributed.attribute(.attachment, at: 4, effectiveRange: nil) is NSTextAttachment)
        #expect(attributed.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) != nil)
        #expect(attributed.attribute(.strikethroughStyle, at: 6, effectiveRange: nil) == nil)
        let manager = textView.layoutManager
        let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: 6, length: 3), actualCharacterRange: nil)
        let nextPassage = manager.boundingRect(forGlyphRange: glyphs, in: textView.textContainer)
        #expect(row.frame.maxY <= nextPassage.minY + textView.textContainerInset.top)
        coordinator.apply(text: text, spans: spans, speakerPresentation: nil, trimmedRange: nil,
                          cutLines: [], locale: Locale(identifier: "en"), currentTime: nil, followsPlayback: true)
        #expect(row.superview == nil)
        #expect(textView.attributedText.string == text)
    }

    // MARK: Split

    @Test func theSplitOffPartStartsItsOwnTimeline() throws {
        var timed = spans
        timed[2].wordTimings = [TranscriptWordTiming(offset: 0, length: 3, start: 21, end: 22)]
        let speakers = SpeakerTranscript(audioPath: "old.m4a", units: [
            .init(length: 6, start: 0, speaker: 1),
            .init(length: 5, start: 12, speaker: 2)
        ], customNames: [2: "Ana"])
        let cut = TranscriptTrimCut(keptSpans: 1, time: 10)
        let tail = try #require(TranscriptTrim.tail(cut, text: text, spans: timed, speakers: speakers,
                                                    audioPath: "tail.m4a"))
        #expect(tail.text == "bbb\nccc")
        #expect(tail.spans.map(\.start) == [0, 10])
        #expect(tail.spans.map(\.end) == [10, 20])
        #expect(tail.spans[1].wordTimings?.first?.start == 11)
        let moved = try #require(tail.speakers)
        #expect(moved.audioPath == "tail.m4a")
        // The first label ran across the cut: its remaining two characters stay with speaker 1.
        #expect(moved.units.map(\.length) == [2, 5])
        #expect(moved.units.map(\.start) == [0, 2])
        #expect(moved.customName(for: 2) == "Ana")
        #expect(TranscriptTimeline.fits(tail.spans, tail.text))
    }

    @Test func nothingToSplitOffAfterTheLastWords() {
        #expect(TranscriptTrim.tail(TranscriptTrimCut(keptSpans: 3, time: 30), text: text, spans: spans,
                                    speakers: nil, audioPath: "tail.m4a") == nil)
    }

    @MainActor
    @Test func splittingMakesANewRecordingAndUndoTakesItBack() async throws {
        let source = try await makeRecording(seconds: 12)
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: VoiceNote.self, configurations: configuration)
        let context = container.mainContext
        let note = VoiceNote(title: "Meeting", audioFilePath: source.path)
        note.duration = 12
        note.folderSlot = 2
        let start = Date(timeIntervalSince1970: 1_000_000)
        note.timestamp = start
        note.setTranscript(text, spans: [
            TranscriptSpan(length: 4, start: 0, end: 4),
            TranscriptSpan(length: 4, start: 4, end: 8),
            TranscriptSpan(length: 3, start: 8, end: 12)
        ])
        context.insert(note)
        try context.save()
        let archive = AudioTrimArchive(directory: TestTemporaryDirectory.directoryURL(prefix: "trims-"))

        let split = try #require(try await AudioTrimmer.trim(note, at: TranscriptTrimCut(keptSpans: 1, time: 4),
                                                             action: .split, archive: archive))
        #expect(note.transcription == "aaa")
        #expect(abs(note.duration - 4) < 0.2)
        #expect(split.transcription == "bbb\nccc")
        #expect(abs(split.duration - 8) < 0.2)
        #expect(split.timestamp == start.addingTimeInterval(4))
        #expect(split.folderSlot == 2)
        #expect(split.transcriptSpans?.first?.start == 0)
        #expect(FileManager.default.fileExists(atPath: split.audioFilePath))
        #expect(try context.fetchCount(FetchDescriptor<VoiceNote>()) == 2)
        #expect(archive.record(for: note.id)?.splitNotes?.map(\.noteID) == [split.id])

        let splitID = split.id
        var stopped: [UUID] = []
        try AudioTrimmer.undo(note, archive: archive) { other in
            // Runs while the split-off note is still alive, so its transcription can stop.
            #expect(!other.isDeleted)
            stopped.append(other.id)
        }
        #expect(stopped == [splitID])
        #expect(note.transcription == text)
        #expect(note.audioFilePath == source.path)
        #expect(try context.fetchCount(FetchDescriptor<VoiceNote>()) == 1)
    }

    // MARK: Note

    @MainActor
    @Test(arguments: [true, false])
    func trimmingTheStartKeepsTheSuffixAndUndoRestoresTheFirstRecording(startFirst: Bool) async throws {
        let source = try await makeRecording(seconds: 12)
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: VoiceNote.self, configurations: configuration)
        let context = container.mainContext
        let note = VoiceNote(title: "Meeting", audioFilePath: source.path)
        let timestamp = Date(timeIntervalSince1970: 1_000_000)
        note.timestamp = timestamp
        note.duration = 12
        let timed = [
            TranscriptSpan(length: 4, start: 0, end: 4),
            TranscriptSpan(length: 4, start: 4, end: 8, wordTimings: [
                TranscriptWordTiming(offset: 0, length: 3, start: 5, end: 6)
            ]),
            TranscriptSpan(length: 3, start: 8, end: 12)
        ]
        note.setTranscript(text, spans: timed)
        let speakers = SpeakerTranscript(audioPath: source.path, units: [
            .init(length: 4, start: 0, speaker: 1), .init(length: 7, start: 5, speaker: 2)
        ], customNames: [2: "Ana"])
        #expect(note.setSpeakerTranscript(speakers))
        context.insert(note)
        try context.save()
        let archive = AudioTrimArchive(directory: TestTemporaryDirectory.directoryURL(prefix: "trims-"))

        if !startFirst {
            try await AudioTrimmer.trim(note, at: TranscriptTrimCut(keptSpans: 2, time: 8), archive: archive)
        }
        try await AudioTrimmer.trim(note, at: TranscriptTrimCut(keptSpans: 1, time: 4),
                                    action: .start, archive: archive)
        #expect(note.timestamp == timestamp.addingTimeInterval(4))
        #expect(note.transcription == (startFirst ? "bbb\nccc" : "bbb"))
        #expect(abs(note.duration - (startFirst ? 8 : 4)) < 0.2)
        let exported = try await AVURLAsset(url: URL(fileURLWithPath: note.audioFilePath)).load(.duration).seconds
        #expect(abs(exported - note.duration) < 0.01)
        #expect(note.transcriptSpans?.map(\.start) == (startFirst ? [0, 4] : [0]))
        #expect(note.transcriptSpans?.first?.wordTimings?.first?.start == 1)
        #expect(note.speakerTranscript?.units.map(\.start) == [1])
        #expect(note.speakerTranscript?.customName(for: 2) == "Ana")
        #expect(note.speakerTranscript?.audioPath == note.audioFilePath)
        if startFirst {
            try await AudioTrimmer.trim(note, at: TranscriptTrimCut(keptSpans: 1, time: 4), archive: archive)
        }
        #expect(archive.record(for: note.id)?.originalTimestamp == timestamp)
        try AudioTrimmer.undo(note, archive: archive)
        #expect(note.timestamp == timestamp)
        #expect(note.audioFilePath == source.path)
        #expect(note.duration == 12)
        #expect(note.transcription == text)
        #expect(note.transcriptSpans == timed)
        #expect(note.speakerTranscript == speakers)
    }

    @Test func aTrimmedNoteKeepsItsTimelineAndUndoRestoresEverything() throws {
        let note = VoiceNote(title: "Meeting", audioFilePath: "old.m4a")
        note.duration = 60
        var timed = spans
        timed[0].wordTimings = [TranscriptWordTiming(offset: 0, length: 3, start: 1, end: 2)]
        note.setTranscript(text, spans: timed)
        let speakers = SpeakerTranscript(audioPath: "old.m4a", units: [
            .init(length: 4, start: 0, speaker: 1), .init(length: 7, start: 10, speaker: 2)
        ])
        #expect(note.setSpeakerTranscript(speakers))
        let record = AudioTrimRecord(noteID: note.id, originalAudioPath: note.audioFilePath,
                                     originalDuration: note.duration, originalTranscription: note.transcription,
                                     originalTimeline: note.transcriptSpansData, trimmedAudioPath: "new.m4a",
                                     trimmedAt: Date())

        let noteSpans = try #require(note.transcriptSpans)
        let result = try #require(TranscriptTrim.apply(TranscriptTrimCut(keptSpans: 1, time: 10), text: text,
                                                       spans: noteSpans, speakers: note.speakerTranscript,
                                                       audioPath: "new.m4a"))
        note.applyTrim(result, audioPath: "new.m4a", duration: 10)
        #expect(note.audioFilePath == "new.m4a")
        #expect(note.duration == 10)
        #expect(note.transcription == "aaa")
        #expect(note.transcriptSpans?.first?.wordTimings == timed[0].wordTimings)
        #expect(note.speakerTranscript?.audioPath == "new.m4a")

        note.restore(from: record)
        #expect(note.audioFilePath == "old.m4a")
        #expect(note.duration == 60)
        #expect(note.transcription == text)
        #expect(note.transcriptSpans == timed)
        #expect(note.speakerTranscript == speakers)
    }

    // MARK: Undo records

    @Test func legacyUndoRecordsWithoutATimestampStillDecodeAndRestore() throws {
        let note = VoiceNote(title: "Meeting", audioFilePath: "edited.m4a")
        let timestamp = note.timestamp
        let legacy = AudioTrimRecord(noteID: note.id, originalAudioPath: "full.m4a", originalDuration: 60,
                                     originalTranscription: text, originalTimeline: nil,
                                     trimmedAudioPath: note.audioFilePath, trimmedAt: Date())
        let data = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: data, as: UTF8.self).contains("originalTimestamp"))
        note.restore(from: try JSONDecoder().decode(AudioTrimRecord.self, from: data))
        #expect(note.timestamp == timestamp)
        #expect(note.audioFilePath == "full.m4a")
    }

    @Test func expiredRecordsDeleteOnlyAudioNoNotePlays() throws {
        let archive = AudioTrimArchive(directory: TestTemporaryDirectory.directoryURL(prefix: "trims-"))
        let now = Date()
        let old = now.addingTimeInterval(-AudioTrimRecord.retention - 1)
        let expired = AudioTrimRecord(noteID: UUID(), originalAudioPath: "a.m4a", originalDuration: 60,
                                      originalTranscription: "a", originalTimeline: nil,
                                      trimmedAudioPath: "a2.m4a", trimmedAt: old)
        let stillUsed = AudioTrimRecord(noteID: UUID(), originalAudioPath: "b.m4a", originalDuration: 60,
                                        originalTranscription: "b", originalTimeline: nil,
                                        trimmedAudioPath: "b2.m4a", trimmedAt: old)
        let fresh = AudioTrimRecord(noteID: UUID(), originalAudioPath: "c.m4a", originalDuration: 60,
                                    originalTranscription: "c", originalTimeline: nil,
                                    trimmedAudioPath: "c2.m4a", trimmedAt: now)
        for record in [expired, stillUsed, fresh] { try archive.save(record) }
        #expect(archive.record(for: fresh.noteID) == fresh)

        let due = archive.expired(at: now, audioInUse: ["b.m4a"])
        #expect(Set(due.map(\.record.noteID)) == [expired.noteID, stillUsed.noteID])
        #expect(due.first { $0.record.noteID == expired.noteID }?.deletesAudio == true)
        #expect(due.first { $0.record.noteID == stillUsed.noteID }?.deletesAudio == false)

        archive.remove(for: expired.noteID)
        #expect(archive.record(for: expired.noteID) == nil)
    }

    // MARK: Waveform adjustments

    @Test func waveformUsesLocalSecondsAndPreviewStraddlesCut() {
        #expect(TrimScale.position(from: 6_000, translation: -92.5, width: 370, duration: 7_200) == 6_005)
        #expect(TrimScale.position(from: 10, translation: 92.5, width: 370, duration: 25) == 5)
        #expect(TrimScale.position(from: 2, translation: 500, width: 370, duration: 25) == 0)
        #expect(TrimScale.position(from: 24, translation: -500, width: 370, duration: 25) == 25)
        #expect(TrimScale.preview(at: 6_000, duration: 7_200) == 5_998...6_002)
        #expect(TrimScale.preview(at: 0.5, duration: 10) == 0...2.5)
        #expect(TrimScale.preview(at: 9.5, duration: 10) == 7.5...10)
        #expect(TrimScale.label(3_599.98) == "1:00:00.0")
    }

    @Test func aFineCutInsideOneSpanSplitsWordsLabelsAndOffsetsTogether() throws {
        let speech = "Hi! Bye."
        let times = [TranscriptSpan(length: 8, start: 0, end: 60, wordTimings: [
            .init(offset: 0, length: 2, start: 1, end: 2),
            .init(offset: 3, length: 4, start: 5, end: 6)
        ])]
        let people = SpeakerTranscript(audioPath: "old", units: [
            .init(length: 4, start: 1, speaker: 1),
            .init(length: 4, start: 5, speaker: 2)
        ], customNames: [1: "Ana", 2: "Kay"])
        let map = TrimAlignment(text: speech, spans: times, speakers: people, duration: 60)
        let cut = map.cut(at: 3.7)
        #expect(cut.time == 3.7)
        let left = try #require(TranscriptTrim.apply(cut, text: speech, spans: times, speakers: people, audioPath: "a"))
        let right = try #require(TranscriptTrim.tail(cut, text: speech, spans: times, speakers: people, audioPath: "b"))
        #expect(left.text == "Hi!")
        #expect(right.text == "Bye.")
        #expect(left.speakers?.speakerIDs == [1])
        #expect(right.speakers?.speakerIDs == [2])
        #expect(right.speakers?.customName(for: 2) == "Kay")
        let first = try #require(right.spans.first?.wordTimings?.first)
        #expect(first.offset == 0)
        #expect(first.length == 3)
        #expect(abs(first.start - 1.3) < 0.001)
        #expect(right.speakers?.units.first?.start == first.start)
        #expect(map.lastWords.time == 6.5)
        #expect(map.cut(at: 7).partialLength == nil)
        #expect(map.cut(at: 0.5).keptSpans == 0)
        let lead = try #require(TranscriptTrim.tail(map.cut(at: 0.5), text: speech, spans: times,
                                                   speakers: people, audioPath: "c"))
        #expect(lead.text == speech)
        #expect(lead.speakers?.units.first?.start == 0.5)
    }

    @Test func finalSentenceHasItsOwnCutEvenWithoutASeparateAudioSpan() throws {
        let speech = "好的。谢谢！"
        let times = [TranscriptSpan(length: speech.utf16.count, start: 0, end: 10)]
        let map = TrimAlignment(text: speech, spans: times, speakers: nil, duration: 10)
        #expect(map.suggestions.isEmpty)
        #expect(map.lastWords.time == 10)
        let cut = map.cut(at: 9.5)
        #expect(TranscriptTrim.keptLength(of: cut, spans: times) == speech.utf16.count)
        let split = map.cut(at: 5)
        #expect(TranscriptTrim.keptLength(of: split, spans: times) == 3)
        #expect(TranscriptTrim.tail(split, text: speech, spans: times, speakers: nil, audioPath: "tail")?.text == "谢谢！")
    }

    @Test func localWaveformReadsOnlyTheWindowAroundTheCut() async throws {
        let source = try await makeRecording(seconds: 65)
        let window = try TrimWaveformWindow.read(url: source, key: .init(path: source.path, time: 38))
        #expect(window.first == 75)
        #expect(window.levels.count == 200)
        #expect(window.levels.allSatisfy { $0 > 0.1 && $0 <= 1 })
        let end = try TrimWaveformWindow.read(url: source, key: .init(path: source.path, time: 64))
        #expect(end.first == 225)
        #expect((99...101).contains(end.levels.count))
    }

    @Test @MainActor func trimmingAfterTheFinalSpeakerKeepsEverythingSaidAndCanBeUndone() async throws {
        let source = try await makeRecording(seconds: 12)
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: VoiceNote.self, configurations: config)
        let note = VoiceNote(title: "Call", audioFilePath: source.path)
        let times = [TranscriptSpan(length: 4, start: 0, end: 4),
                     TranscriptSpan(length: 7, start: 4, end: 8)]
        let people = SpeakerTranscript(audioPath: source.path, units: [
            .init(length: 4, start: 0, speaker: 1),
            .init(length: 4, start: 4, speaker: 2),
            .init(length: 3, start: 7, speaker: 2)
        ], customNames: [2: "Ana"])
        note.duration = 12
        note.setTranscript(text, spans: times)
        note.setSpeakerTranscript(people)
        container.mainContext.insert(note)
        try container.mainContext.save()
        let archive = AudioTrimArchive(directory: TestTemporaryDirectory.directoryURL(prefix: "trim-end-"))
        let map = TrimAlignment(text: text, spans: times, speakers: people, duration: 12)
        #expect(map.cut(at: 7).partialLength == 4)
        #expect(map.lastWords.time == 8)
        let cut = map.cut(at: map.lastWords.time + 0.5)
        try await AudioTrimmer.trim(note, at: cut, archive: archive)
        #expect(abs(note.duration - 8.5) < 0.15)
        #expect(note.transcription == text)
        #expect(note.speakerTranscript?.units == people.units)
        #expect(note.speakerTranscript?.customName(for: 2) == "Ana")
        #expect(note.speakerTranscript?.audioPath == note.audioFilePath)
        try AudioTrimmer.undo(note, archive: archive)
        #expect(note.duration == 12)
        #expect(note.speakerTranscript == people)
    }

    // MARK: Audio

    private func makeRecording(seconds: Int) async throws -> URL {
        let pcm = TestTemporaryDirectory.fileURL(prefix: "trim-source-", extension: "caf")
        let source = TestTemporaryDirectory.fileURL(prefix: "trim-source-", extension: "m4a")
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                                channels: 1, interleaved: false))
        let frames = AVAudioFrameCount(16_000 * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(frames) { samples[index] = 0.3 * sin(Float(index) * 2 * .pi * 440 / 16_000) }
        try AVAudioFile(forWriting: pcm, settings: format.settings).write(from: buffer)
        try await AudioRecordingService.convertCAFToM4A(from: pcm, to: source)
        return source
    }

    @Test func writesTheEndOfTheRecording() async throws {
        let source = try await makeRecording(seconds: 12)
        let destination = TestTemporaryDirectory.fileURL(prefix: "trim-output-", extension: "m4a")
        let written = try await AudioTrimExport.writeSuffix(of: source, to: destination, from: 4.5)
        #expect(abs(written - 7.5) < 0.2)
    }

    @Test func writesTheStartOfTheRecording() async throws {
        let pcm = TestTemporaryDirectory.fileURL(prefix: "trim-source-", extension: "caf")
        let source = TestTemporaryDirectory.fileURL(prefix: "trim-source-", extension: "m4a")
        let destination = TestTemporaryDirectory.fileURL(prefix: "trim-output-", extension: "m4a")
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                                channels: 1, interleaved: false))
        let frames: AVAudioFrameCount = 16_000 * 12
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(frames) { samples[index] = 0.3 * sin(Float(index) * 2 * .pi * 440 / 16_000) }
        try AVAudioFile(forWriting: pcm, settings: format.settings).write(from: buffer)
        try await AudioRecordingService.convertCAFToM4A(from: pcm, to: source)

        let written = try await AudioTrimExport.writePrefix(of: source, to: destination, duration: 4.5)
        #expect(abs(written - 4.5) < 0.2)
        let loaded = try await AVURLAsset(url: destination).load(.duration).seconds
        #expect(abs(loaded - 4.5) < 0.2)
    }
}
