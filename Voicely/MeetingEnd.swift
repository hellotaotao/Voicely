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
    /// same 11 of 60 real recordings are found at the same places, and at 0.5
    /// normal meetings with quiet stretches start to show up. Below 0.7, a
    /// tail where someone talks every other minute passes near its very end.
    static let quietShare = 0.7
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
        dropEvidence(in: levels)?.time
    }

    fileprivate static func dropEvidence(in levels: [Float]) -> (time: TimeInterval, threshold: Float)? {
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
            return (TimeInterval((spoken ?? start * window) + 1), threshold)
        }
        return nil
    }

    /// The cut that keeps everything said up to `time`.
    static func cut(keeping time: TimeInterval, in cuts: [TranscriptTrimCut]) -> TranscriptTrimCut? {
        cuts.first { $0.time >= time - 1 }
    }

    fileprivate static func percentile(_ values: [Float], _ fraction: Double) -> Float {
        guard !values.isEmpty else { return -120 }
        let sorted = values.sorted()
        let index = min(sorted.count - 1, Int((Double(sorted.count - 1) * fraction).rounded()))
        return sorted[index]
    }
}

struct MeetingCutSuggestions: Sendable {
    struct Suggestion: Sendable {
        let cut: TranscriptTrimCut
        let phrase: String?
    }

    let start: Suggestion?
    let end: Suggestion?

    private static let farewells = try? NSRegularExpression(
        pattern: #"\b(?:thank\s+you|thanks\s+(?:everyone|everybody|all)|bye|see\s+you|have\s+a\s+good\s+one)\b|\u8C22\u8C22\u5927\u5BB6|\u8B1D\u8B1D\u5927\u5BB6|\u62DC\u62DC|\u518D[\u89C1\u898B]|\u5148[\u8FD9\u9019]\u6837|\u5148\u9019\u6A23"#,
        options: .caseInsensitive
    )
    private static let greetings = try? NSRegularExpression(
        pattern: #"\b(?:hi\s+everyone|can\s+you\s+hear\s+me|let['’]s\s+get\s+started)\b|\u5927\u5BB6\u597D|\u80FD[\u542C\u807D]\u5230[\u5417\u55CE]|\u6211[\u4EEC\u5011][\u5F00\u958B]\u59CB\u5427"#,
        options: .caseInsensitive
    )

    static func find(in levels: [Float], text: String, spans: [TranscriptSpan],
                     cuts: [TranscriptTrimCut]) -> Self {
        guard TranscriptTimeline.fits(spans, text), !cuts.isEmpty else { return Self(start: nil, end: nil) }
        let source = text as NSString
        var offset = 0
        let passages = spans.map { span in
            defer { offset += span.length }
            return source.substring(with: NSRange(location: offset, length: span.length))
        }
        let byBoundary = Dictionary(uniqueKeysWithValues: cuts.map { ($0.keptSpans, $0) })
        let end = MeetingEnd.dropEvidence(in: levels).flatMap { evidence -> Suggestion? in
            let fallback = MeetingEnd.cut(keeping: evidence.time, in: cuts)
            for index in spans.indices.reversed() {
                let span = spans[index]
                guard span.start < evidence.time, span.end >= evidence.time - 120,
                      let cut = byBoundary[index + 1], let fallback, cut.time <= fallback.time,
                      // An earlier goodbye must not remove another passage of meeting speech.
                      cut.time >= evidence.time - Double(MeetingEnd.window) else { continue }
                if let phrase = matches(farewells, in: passages[index]).reversed().first(where: { match in
                    let times = phraseTimes(match, in: span)
                    let lower = max(0, times.start, evidence.time - 120)
                    let upper = min(Double(levels.count), times.end, evidence.time)
                    guard lower < upper else { return false }
                    let start = Int(lower.rounded(.down))
                    let end = Int(upper.rounded(.up))
                    // Words transcribed entirely from the quiet tail cannot move the marker.
                    return start < end && levels[start..<end].contains { $0 >= evidence.threshold }
                }) {
                    return Suggestion(cut: cut, phrase: phrase.text)
                }
            }
            return fallback.map { Suggestion(cut: $0, phrase: nil) }
        }

        let start = firstSustainedSpeech(in: levels).flatMap { onset -> Suggestion? in
            for index in spans.indices.dropFirst() {
                let span = spans[index]
                guard abs(span.start - onset) <= 10, let cut = byBoundary[index],
                      cut.time >= 15, cut.time >= onset - 25, cut.time <= onset + 2 else { continue }
                if let phrase = matches(greetings, in: passages[index]).first(where: { match in
                    let times = phraseTimes(match, in: span)
                    // Untimed greetings must be in a short slice, not buried in a long passage.
                    return times.end > onset && times.start <= onset + 8
                        && (times.verified || span.end <= onset + 30)
                }) {
                    return Suggestion(cut: cut, phrase: phrase.text)
                }
            }
            return nil
        }
        return Self(start: start, end: end)
    }

    /// Only considers an early, sustained rise after a reliably quiet lead-in.
    static func firstSustainedSpeech(in levels: [Float]) -> TimeInterval? {
        let window = 10
        let count = min(levels.count / window, 24)
        guard count >= 8 else { return nil }
        let loud = (0..<count).map { index in
            MeetingEnd.percentile(Array(levels[(index * window)..<((index + 1) * window)]), 0.9)
        }
        for index in 2...(count - 6) {
            let after = loud[index..<(index + 6)]
            let reference = MeetingEnd.percentile(Array(after), 0.5)
            let quiet = reference - 15
            guard loud[..<index].allSatisfy({ $0 < quiet }),
                  loud[index] >= reference - 6, loud[index + 1] >= reference - 6,
                  after.filter({ $0 >= reference - 6 }).count >= 5 else { continue }
            let start = index * window
            let first = ((start - window)..<(start + window)).first { levels[$0] >= reference - 6 }
            return TimeInterval(first ?? start)
        }
        return nil
    }

    private struct PhraseMatch {
        let range: NSRange
        let text: String
    }

    private static func matches(_ pattern: NSRegularExpression?, in text: String) -> [PhraseMatch] {
        let source = text as NSString
        return pattern?.matches(in: text, range: NSRange(location: 0, length: source.length)).map {
            PhraseMatch(range: $0.range, text: source.substring(with: $0.range))
        } ?? []
    }

    private static func phraseTimes(_ phrase: PhraseMatch, in span: TranscriptSpan)
        -> (start: TimeInterval, end: TimeInterval, verified: Bool) {
        let words = span.wordTimings?.filter {
            NSIntersectionRange(NSRange(location: $0.offset, length: $0.length), phrase.range).length > 0
        } ?? []
        if let start = words.map(\.start).min(), let end = words.map(\.end).max() { return (start, end, true) }
        return (span.start, span.end, false)
    }
}
