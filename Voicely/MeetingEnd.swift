import Accelerate
import AVFoundation
import Foundation

/// Finds where a meeting ended in a recording that was left running: the
/// talking stops and the room goes much quieter for the rest of the file,
/// with at most a few stretches of someone coming back to speak.
///
/// Measured on 60 real recordings of 20 minutes to 2 hours (2026-12-06):
/// the 11 it marked all had the goodbyes just before the drop, followed by
/// humming, room noise or a short chat. A tail as loud as the meeting (a
/// family conversation right after) is not found.
enum MeetingEnd {
    /// How much quieter the tail is than the meeting, in dB.
    static let drop: Float = 12
    /// Share of the tail that has to stay that quiet. From 0.6 to 0.75 the
    /// same 11 of 60 real recordings are found; at 0.5 normal meetings with
    /// quiet stretches start to show up.
    static let quietShare = 0.6
    static let window = 30
    static let minimumMeeting: TimeInterval = 120
    static let minimumTail: TimeInterval = 150

    /// Loudness of each second of the recording, in dBFS.
    nonisolated static func loudness(of url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let perSecond = AVAudioFrameCount(max(1, format.sampleRate.rounded()))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: perSecond) else { return [] }
        let channelCount = Int(format.channelCount)
        var levels: [Float] = []
        // Reading past the end throws instead of returning nothing.
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: perSecond)
            let frames = vDSP_Length(buffer.frameLength)
            guard frames > 0, let channels = buffer.floatChannelData else { break }
            var power: Float = 0
            for channel in 0..<channelCount {
                var meanSquare: Float = 0
                vDSP_measqv(channels[channel], 1, &meanSquare, frames)
                power += meanSquare / Float(channelCount)
            }
            levels.append(10 * log10(power + 1e-12))
        }
        return levels
    }

    /// The last second of meeting speech before a quiet tail, if there is one.
    static func lastSpeech(in levels: [Float]) -> TimeInterval? {
        let windows = levels.count / window
        guard windows * window >= Int(minimumMeeting + minimumTail) else { return nil }
        // The loud end of each window: speech, not the pauses between words.
        let loud = (0..<windows).map { index in
            percentile(Array(levels[(index * window)..<((index + 1) * window)]), 0.9)
        }
        let first = Int(minimumMeeting) / window
        let last = windows - Int(minimumTail) / window
        guard first <= last else { return nil }
        for start in first...last {
            let meeting = percentile(Array(loud[..<start]), 0.5)
            let threshold = meeting - drop
            guard loud[start] < threshold else { continue }
            let tail = loud[start...]
            let quiet = Double(tail.filter { $0 < threshold }.count) / Double(tail.count)
            guard quiet >= quietShare else { continue }
            // The goodbyes sit in the last loud seconds before the drop.
            let searchEnd = min(levels.count, (start + 1) * window)
            let searchStart = max(0, start * window - 2 * window)
            let spoken = (searchStart..<searchEnd).last { levels[$0] >= threshold }
            return TimeInterval((spoken ?? start * window) + 1)
        }
        return nil
    }

    /// The cut that keeps everything said up to `time`.
    static func cut(keeping time: TimeInterval, in cuts: [TranscriptTrimCut]) -> TranscriptTrimCut? {
        cuts.first { $0.time >= time - 1 }
    }

    private static func percentile(_ values: [Float], _ fraction: Double) -> Float {
        guard !values.isEmpty else { return -120 }
        let sorted = values.sorted()
        let index = min(sorted.count - 1, Int((Double(sorted.count - 1) * fraction).rounded()))
        return sorted[index]
    }
}
