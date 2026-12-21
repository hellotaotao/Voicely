import SwiftUI

struct TranscriptCutLine: Equatable {
    let cut: TranscriptTrimCut
    let location: Int
    let removedBefore: String
    let removedAfter: String
    let hasFollowingText: Bool
    let suggestion: String?
    let isBusy: Bool

    func canPerform(_ action: AudioTrimmer.Action, duration: Double) -> Bool {
        guard !isBusy, cut.time >= 0.1, duration - cut.time >= 0.1 else { return false }
        switch action {
        case .start: return hasFollowingText
        case .end: return cut.keptSpans > 0
        case .split: return cut.keptSpans > 0 && hasFollowingText
        }
    }
}

/// TextKit lays out an extra paragraph per row; transcript, search and
/// playback offsets remain in the unmodified display string.
struct TranscriptCutInsertion {
    let location: Int
    let length: Int
    let attachmentLocation: Int

    static func laidOutRanges(for range: NSRange, inserting gaps: [Self]) -> [NSRange] {
        var ranges: [NSRange] = []
        var start = range.location
        let end = NSMaxRange(range)
        var offset = 0
        for gap in gaps where gap.location < end {
            if gap.location > start {
                ranges.append(NSRange(location: start + offset, length: gap.location - start))
                start = gap.location
            }
            offset += gap.length
        }
        if start < end { ranges.append(NSRange(location: start + offset, length: end - start)) }
        return ranges
    }

    static func displayLocation(for character: Int, inserting gaps: [Self]) -> Int? {
        var offset = 0
        for gap in gaps {
            let start = gap.location + offset
            if character < start { break }
            offset += gap.length
            if character < gap.location + offset { return nil }
        }
        return character - offset
    }
}
