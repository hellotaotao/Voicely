import AVFoundation
import Testing
@testable import Voicely

/// A recording that captures only exact digital zeros, as from a virtual
/// input after the real microphone was unplugged, is flagged after ten seconds.
struct SilentInputTrackerTests {
    private static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: AudioRecordingService.recordingFileFormat,
                                      frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (index, sample) in samples.enumerated() { buffer.floatChannelData![0][index] = sample }
        return buffer
    }

    @Test func onlyExactZerosCountAsDigitalSilence() {
        #expect(AudioRecordingService.isDigitalSilence(Self.buffer(Array(repeating: 0, count: 1600))))
        // A quiet room through a real microphone: tiny, but never zero.
        let roomNoise = (0..<1600).map { Float($0 % 7 - 3) * 1e-6 }
        #expect(!AudioRecordingService.isDigitalSilence(Self.buffer(roomNoise)))
        var oneSample = Array(repeating: Float(0), count: 1600)
        oneSample[800] = -1e-7
        #expect(!AudioRecordingService.isDigitalSilence(Self.buffer(oneSample)))
    }

    @Test func tenSecondsOfZerosAreTooLong() {
        var tracker = SilentInputTracker()
        for _ in 0..<99 { tracker.record(frames: 1600, isDigitalSilence: true) }
        #expect(!tracker.isSilentTooLong)
        tracker.record(frames: 1600, isDigitalSilence: true)
        #expect(tracker.isSilentTooLong)
    }

    @Test func anySoundStartsTheCountOver() {
        var tracker = SilentInputTracker()
        for _ in 0..<99 { tracker.record(frames: 1600, isDigitalSilence: true) }
        tracker.record(frames: 1600, isDigitalSilence: false)
        for _ in 0..<99 { tracker.record(frames: 1600, isDigitalSilence: true) }
        #expect(!tracker.isSilentTooLong)
    }
}
