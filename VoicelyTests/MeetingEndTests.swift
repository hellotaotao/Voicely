import AVFoundation
import Foundation
import Testing
@testable import Voicely

struct MeetingEndTests {
    /// Speech at about -20 dB with short pauses, one level per second.
    private func meeting(seconds: Int) -> [Float] {
        (0..<seconds).map { $0 % 7 == 6 ? -45 : -20 }
    }

    @Test func findsTheLastWordsBeforeAQuietTail() throws {
        var levels = meeting(seconds: 20 * 60)
        levels += [Float](repeating: -48, count: 20 * 60)
        let end = try #require(MeetingEnd.lastSpeech(in: levels))
        // Second 1199 is the last loud one, so speech runs to 1200.
        #expect(end == 1200)
    }

    @Test func someoneComingBackToTalkStillLeavesAQuietTail() throws {
        var levels = meeting(seconds: 22 * 60)
        for minute in 0..<30 {
            // A few minutes of talking spread through the half hour after.
            levels += [Float](repeating: [5, 6, 14, 20].contains(minute) ? -22 : -50, count: 60)
        }
        let end = try #require(MeetingEnd.lastSpeech(in: levels))
        #expect(abs(end - 22 * 60) <= 2)
    }

    @Test func noSuggestionWithoutAQuietTail() {
        #expect(MeetingEnd.lastSpeech(in: meeting(seconds: 40 * 60)) == nil)
        // Too short a tail to bother.
        #expect(MeetingEnd.lastSpeech(in: meeting(seconds: 20 * 60) + [Float](repeating: -50, count: 60)) == nil)
        // A tail where the talking keeps coming back is not quiet.
        var busy = meeting(seconds: 20 * 60)
        for minute in 0..<10 { busy += [Float](repeating: minute.isMultiple(of: 2) ? -20 : -50, count: 60) }
        #expect(MeetingEnd.lastSpeech(in: busy) == nil)
    }

    @Test func theSuggestedCutKeepsEverythingSaidBeforeTheDrop() {
        let cuts = [TranscriptTrimCut(keptSpans: 1, time: 25), TranscriptTrimCut(keptSpans: 2, time: 52),
                    TranscriptTrimCut(keptSpans: 3, time: 80)]
        #expect(MeetingEnd.cut(keeping: 40, in: cuts)?.keptSpans == 2)
        #expect(MeetingEnd.cut(keeping: 52.5, in: cuts)?.keptSpans == 2)
        #expect(MeetingEnd.cut(keeping: 90, in: cuts) == nil)
    }

    @Test func farewellRefinesTheVolumeCutButQuietTailHallucinationsDoNot() throws {
        let levels = meeting(seconds: 330) + [Float](repeating: -48, count: 180)
        let parts = [
            "Hello. ", "Old goodbye. ", "Thanks everyone. ", "See you. ", "Bye bye bye. ", "Quiet."
        ]
        let starts: [TimeInterval] = [0, 100, 300, 321, 332, 360]
        let ends: [TimeInterval] = [90, 120, 321, 327, 350, 390]
        let spans = parts.indices.map { TranscriptSpan(length: parts[$0].utf16.count, start: starts[$0], end: ends[$0]) }
        let cuts = TranscriptTrim.cuts(spans: spans, duration: 510)
        let result = try #require(MeetingCutSuggestions.find(
            in: levels, text: parts.joined(), spans: spans, cuts: cuts
        ).end)
        #expect(result.cut.keptSpans == 4)
        #expect(result.phrase == "See you")
        #expect(MeetingCutSuggestions.find(in: meeting(seconds: 510), text: parts.joined(),
                                           spans: spans, cuts: cuts).end == nil)
    }

    @Test func missingFarewellLeavesTheVolumeCut() throws {
        let levels = meeting(seconds: 330) + [Float](repeating: -48, count: 180)
        let text = "Meeting. Room noise."
        let spans = [TranscriptSpan(length: 9, start: 0, end: 332), TranscriptSpan(length: 11, start: 332, end: 350)]
        let cuts = TranscriptTrim.cuts(spans: spans, duration: 510)
        let result = try #require(MeetingCutSuggestions.find(in: levels, text: text, spans: spans, cuts: cuts).end)
        #expect(result.cut == cuts.first)
        #expect(result.phrase == nil)
    }

    @Test func anEarlierGoodbyeDoesNotRemoveAnotherPassageOfSpeech() throws {
        let parts = ["Meeting. ", "Thank you. ", "Discussion continued. ", "Room noise."]
        let levels = meeting(seconds: 330) + [Float](repeating: -48, count: 180)
        let starts: [TimeInterval] = [0, 252, 273, 332]
        let ends: [TimeInterval] = [252, 273, 332, 350]
        let spans = parts.indices.map { TranscriptSpan(length: parts[$0].utf16.count, start: starts[$0], end: ends[$0]) }
        let cuts = TranscriptTrim.cuts(spans: spans, duration: 510)
        let result = try #require(MeetingCutSuggestions.find(
            in: levels, text: parts.joined(), spans: spans, cuts: cuts
        ).end)
        #expect(result.cut.keptSpans == 3)
        #expect(result.phrase == nil)
    }

    @Test func startRequiresAQuietLeadInASustainedRiseAndAGreetingNearTheBoundary() throws {
        let parts = ["Setup. ", "大家好！能听到吗？ ", "The meeting continues."]
        let spans = [
            TranscriptSpan(length: parts[0].utf16.count, start: 12, end: 28),
            TranscriptSpan(length: parts[1].utf16.count, start: 30, end: 48),
            TranscriptSpan(length: parts[2].utf16.count, start: 49, end: 135)
        ]
        let cuts = TranscriptTrim.cuts(spans: spans, duration: 145)
        let quietLead = [Float](repeating: -50, count: 30)
        let levels = quietLead + meeting(seconds: 115)
        let result = try #require(MeetingCutSuggestions.find(in: levels, text: parts.joined(),
                                                            spans: spans, cuts: cuts).start)
        #expect(result.cut == cuts.first)
        #expect(result.phrase == "大家好")
        #expect(MeetingCutSuggestions.find(in: meeting(seconds: 145), text: parts.joined(),
                                           spans: spans, cuts: cuts).start == nil)
        let noGreeting = parts[0] + String(repeating: "x", count: parts[1].utf16.count) + parts[2]
        #expect(MeetingCutSuggestions.find(in: levels, text: noGreeting, spans: spans, cuts: cuts).start == nil)
        let burst = quietLead + meeting(seconds: 10) + [Float](repeating: -50, count: 105)
        #expect(MeetingCutSuggestions.find(in: burst, text: parts.joined(), spans: spans, cuts: cuts).start == nil)
        let lateGreeting = [Float](repeating: -50, count: 60) + meeting(seconds: 85)
        #expect(MeetingCutSuggestions.find(in: lateGreeting, text: parts.joined(), spans: spans, cuts: cuts).start == nil)
    }

    @Test func measuresEachSecondOfARecording() throws {
        let url = TestTemporaryDirectory.fileURL(prefix: "meeting-end-", extension: "caf")
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                                channels: 1, interleaved: false))
        let frames: AVAudioFrameCount = 16_000 * 6
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData?[0])
        for index in 0..<Int(frames) {
            samples[index] = index < 16_000 * 3 ? 0.3 * sin(Float(index) * 2 * .pi * 440 / 16_000) : 0
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)

        let levels = try MeetingEnd.loudness(of: url)
        // A partial last second counts as one more.
        #expect((6...7).contains(levels.count), "\(levels)")
        #expect(levels.prefix(3).allSatisfy { abs($0 - -13.5) < 1 })
        #expect(levels.suffix(2).allSatisfy { $0 < -100 })
    }
}
