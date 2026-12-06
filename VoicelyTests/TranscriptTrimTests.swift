import AVFoundation
import Foundation
import SwiftData
import Testing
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

    @Test func aTappedSentenceOrThePlayheadSnapsToTheNearestBoundary() {
        let cuts = TranscriptTrim.cuts(spans: spans, duration: 60)
        #expect(TranscriptTrim.nearestCut(to: 10, in: cuts, spans: spans)?.keptSpans == 1)
        #expect(TranscriptTrim.nearestCut(to: 17, in: cuts, spans: spans)?.keptSpans == 2)
        #expect(TranscriptTrim.nearestCut(to: 45, in: cuts, spans: spans)?.keptSpans == 3)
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
                                                             splitOff: true, archive: archive))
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

        try AudioTrimmer.undo(note, archive: archive)
        #expect(note.transcription == text)
        #expect(note.audioFilePath == source.path)
        #expect(try context.fetchCount(FetchDescriptor<VoiceNote>()) == 1)
    }

    // MARK: Note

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
