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
