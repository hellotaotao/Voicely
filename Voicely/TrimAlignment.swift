import Foundation

/// A fine cut keeps the exact audio position. Only the text is rounded, to a
/// whole aligned word or (without word timings) a sentence or speaker unit.
struct TrimAlignment: Sendable {
    private var boundaries: [TranscriptTrimCut]
    /// Only estimates based on the file's end need rescaling when a quiet
    /// tail is detected. Never move a known word or speaker start.
    private var tailEstimates: (first: Int, offset: Int, start: Double, end: Double)?
    /// Where each word, speaker unit or sentence starts, in the text and in
    /// the audio, closed by the end of the text. A tapped sentence is cut here.
    private var starts: [(offset: Int, time: Double)] = []
    /// How far the audio of the timed words up to each offset runs. A word can
    /// run past its slice's end, into the slice the next sentence starts.
    private var wordEnds: [(offset: Int, end: Double)] = []
    private let text: String
    private let spanLengths: [Int]
    let suggestions: [TranscriptTrimCut]
    private(set) var lastWords: TranscriptTrimCut
    let duration: TimeInterval

    init(text: String, spans: [TranscriptSpan], speakers: SpeakerTranscript?, duration: TimeInterval) {
        self.duration = duration
        self.text = text
        spanLengths = spans.map(\.length)
        suggestions = TranscriptTrim.cuts(spans: spans, duration: duration)
        let end = TranscriptTrim.afterLastWords(in: suggestions, spans: spans)
        // If the last span includes room noise, the end is still a selectable
        // anchor. No operation is enabled until there is audio to remove.
        lastWords = end ?? TranscriptTrimCut(keptSpans: spans.count, time: min(duration, spans.map(\.end).max() ?? duration))

        var labels: [(offset: Int, start: Double)] = []
        var offset = 0
        for unit in speakers?.units ?? [] {
            if let start = unit.start { labels.append((offset, start)) }
            offset += unit.length
        }
        var cursor = 0
        var points: [TranscriptTrimCut] = []
        let source = text as NSString
        offset = 0
        for (index, span) in spans.enumerated() {
            let upper = offset + span.length
            let firstLabel = cursor
            while cursor < labels.count && labels[cursor].offset < upper { cursor += 1 }
            let piece = source.substring(with: NSRange(location: offset, length: span.length))
            let words = span.wordTimings?.isEmpty == false
                ? SpeakerTimingPlan(text: piece, spans: [span])?.storedTokens ?? []
                : []
            var units: [(offset: Int, start: Double, end: Double?)] = []
            if !words.isEmpty {
                for word in words {
                    units.append((word.range.location, word.start, word.end))
                    wordEnds.append((offset + word.range.location, max(wordEnds.last?.end ?? 0, word.end)))
                }
            } else if cursor > firstLabel && labels[firstLabel].offset == offset {
                for label in labels[firstLabel..<cursor] {
                    units.append((label.offset - offset, label.start, nil))
                }
                if index == spans.count - 1, let last = units.last {
                    tailEstimates = (points.count + units.count - 1, offset + last.offset, last.start, span.end)
                }
            } else {
                if index == spans.count - 1 {
                    tailEstimates = (points.count, offset, span.start, span.end)
                }
                for sentence in TranscriptTimeline.units(text: piece, spans: [span]) {
                    units.append((sentence.range.location, sentence.start, nil))
                }
            }
            starts += units.map { (offset + $0.offset, $0.start) }
            for i in units.indices {
                let next = i + 1 < units.count ? units[i + 1] : nil
                let stop = units[i].end ?? next?.start ?? span.end
                let midpoint = (units[i].start + max(units[i].start, stop)) / 2
                let threshold = max(points.last?.time ?? 0, midpoint)
                let partial = next?.offset
                if let partial, partial <= units[i].offset || partial >= span.length { continue }
                points.append(TranscriptTrimCut(keptSpans: index + 1, time: threshold, partialLength: partial))
            }
            offset = upper
        }
        boundaries = points
        starts.append((offset, spans.last?.end ?? 0))
    }

    /// Some untimed transcripts cover the entire file, including silence.
    /// Reuse the suggestion scan; keep the entire last audible second and
    /// never move behind the last known speaker or word.
    mutating func refineEnd(levels: [Float], lastKnownStart: TimeInterval) {
        guard lastWords.time >= duration - 0.1,
              let last = levels.lastIndex(where: { $0 > -48 }) else { return }
        let time = Double(last + 1) + TranscriptTrim.lastWordPadding
        guard time > lastKnownStart, duration - time >= TranscriptTrim.minimumRemoved else { return }
        if let tail = tailEstimates {
            let audibleEnd = Double(last + 1)
            guard audibleEnd > tail.start, tail.end > audibleEnd else { return }
            let scale = (audibleEnd - tail.start) / (tail.end - tail.start)
            for i in tail.first..<boundaries.count {
                let estimate = tail.start + (boundaries[i].time - tail.start) * scale
                boundaries[i].time = max(i > 0 ? boundaries[i - 1].time : 0, estimate)
            }
            for i in starts.indices where starts[i].offset > tail.offset {
                starts[i].time = tail.start + (starts[i].time - tail.start) * scale
            }
        }
        lastWords.time = time
    }

    func cut(at position: TimeInterval) -> TranscriptTrimCut {
        let time = min(duration, max(0, position))
        if time >= lastWords.time { return TranscriptTrimCut(keptSpans: lastWords.keptSpans, time: time) }
        var low = 0
        var high = boundaries.count
        while low < high {
            let mid = (low + high) / 2
            if boundaries[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return TranscriptTrimCut(keptSpans: 0, time: time) }
        var result = boundaries[low - 1]
        result.time = time
        return result
    }

    /// The cut right before the sentence at this UTF-16 offset. Its text is
    /// chosen by position: the start time shown for a sentence can be an
    /// estimate that word times or a detected quiet tail disagree with.
    func cut(beforeTextAt offset: Int) -> TranscriptTrimCut {
        let source = text as NSString
        var location = max(0, offset)
        while location < source.length, isBlank(source, location..<(location + 1), in: .whitespacesAndNewlines) { location += 1 }
        guard location < source.length else { return lastWords }
        // Never cut off the end of a word that stays before the cut.
        let spoken = wordEnds.last { $0.offset < location }?.end ?? 0
        let time = min(duration, max(0, spoken, startTime(at: location, in: source)))
        var spanStart = 0
        for (index, length) in spanLengths.enumerated() {
            if location < spanStart + length {
                // Only blanks before it: the whole span goes with the sentence.
                if isBlank(source, spanStart..<location, in: .whitespacesAndNewlines) {
                    return TranscriptTrimCut(keptSpans: index, time: time)
                }
                return TranscriptTrimCut(keptSpans: index + 1, time: time, partialLength: location - spanStart)
            }
            spanStart += length
        }
        return lastWords
    }

    /// The same choice once the quiet tail is known. `sentence` is the tapped
    /// sentence; a cut adjusted by hand keeps its time and only its text moves.
    func updated(_ cut: TranscriptTrimCut, sentence: Int?, from previous: TrimAlignment) -> TranscriptTrimCut {
        if let sentence { return self.cut(beforeTextAt: sentence) }
        return cut == previous.lastWords ? lastWords : self.cut(at: cut.time)
    }

    private func startTime(at location: Int, in source: NSString) -> TimeInterval {
        let next = starts.firstIndex { $0.offset >= location } ?? starts.count
        // Word ranges leave out quotes and other marks around the word.
        if next < starts.count, isBlank(source, location..<starts[next].offset, in: Self.unspoken) { return starts[next].time }
        guard next > 0 else { return starts.first?.time ?? 0 }
        let before = starts[next - 1]
        if next == starts.count || isBlank(source, before.offset..<location, in: Self.unspoken) { return before.time }
        let after = starts[next]
        let fraction = Double(location - before.offset) / Double(after.offset - before.offset)
        return before.time + fraction * (after.time - before.time)
    }

    private static let unspoken = CharacterSet.alphanumerics.inverted

    private func isBlank(_ source: NSString, _ range: Range<Int>, in blanks: CharacterSet) -> Bool {
        source.substring(with: NSRange(range)).unicodeScalars.allSatisfy(blanks.contains)
    }
}

enum TrimScale {
    static let width: TimeInterval = 20
    static let previewRadius: TimeInterval = 2

    static func preview(at time: TimeInterval, duration: TimeInterval) -> ClosedRange<TimeInterval> {
        let cut = min(duration, max(0, time))
        return max(0, cut - previewRadius)...min(duration, cut + previewRadius)
    }

    static func position(from time: TimeInterval, translation: Double, width: Double, duration: TimeInterval) -> Double {
        let adjusted = time - translation / max(1, width) * Self.width
        return min(duration, max(0, (adjusted * 10).rounded() / 10))
    }

    static func label(_ time: TimeInterval) -> String {
        let tenths = max(0, Int((time * 10).rounded()))
        return NoteRowDuration.compact(Double(tenths / 10)) + "." + String(tenths % 10)
    }
}
