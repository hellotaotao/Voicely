import Foundation

/// One progress bar for a whole transcription run: finding who speaks takes
/// the first share of it and transcribing the rest, each moved by its own real
/// progress, so the bar never goes back. The shares come from how long each
/// takes on a 20-minute recording on an iPhone 17 Pro: speakers 2.7 s,
/// Parakeet 6.9 s, Qwen3-ASR on CoreML about 200 s. Another device keeps the
/// order but not the ratio, so the bar's speed may change at the handover.
struct TranscriptionProgressPlan: Equatable, Sendable {
    /// The share of the bar that finding speakers fills.
    let speakerShare: Double

    nonisolated static let parakeetSpeakerShare = 0.3
    nonisolated static let qwenSpeakerShare = 0.03

    nonisolated init(speakerShare: Double) {
        self.speakerShare = min(max(speakerShare, 0), 1)
    }

    /// The plan for a run Parakeet transcribes (an English choice) or Qwen3-ASR does.
    nonisolated init(parakeetTranscribes: Bool) {
        self.init(speakerShare: parakeetTranscribes ? Self.parakeetSpeakerShare : Self.qwenSpeakerShare)
    }

    /// The bar after finding speakers in `fraction` of the file.
    nonisolated func speakers(_ fraction: Double) -> Float {
        Float(speakerShare * Self.clamped(fraction))
    }

    /// The bar after transcribing `fraction` of the file.
    nonisolated func transcription(_ fraction: Double) -> Float {
        Float(speakerShare + (1 - speakerShare) * Self.clamped(fraction))
    }

    nonisolated private static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }
}

/// How far Parakeet is through one pass over a stretch (0...1). FluidAudio
/// reports its progress as it hands out chunks of audio, then merges them
/// and re-decodes the gaps the merge left in audible speech (its seam-gap
/// repair) without a word. Its reports fill the pass up to where the bar
/// shows 75% on a Parakeet run; the repair then moves with the clock, as
/// long as the reports took, up to 99%, and the bar jumps to the end when
/// the pass returns. Repair took 0.8 to 2.3 times the reports' time on five
/// AMI meetings on a Mac M4 and about 0.7 times on a 20-minute English note
/// on an iPhone 17 Pro, so the bar ends with a jump or a wait near the end.
struct ParakeetPassProgress: Equatable, Sendable {
    nonisolated static let reportedShare = share(ofBar: 0.75)
    nonisolated static let unreportedToReportedRatio = 1.0
    /// How close to the end the clock may take the pass.
    nonisolated static let clockCeiling = share(ofBar: 0.99)

    /// The share of the pass that brings a Parakeet run's bar to `bar`.
    nonisolated private static func share(ofBar bar: Double) -> Double {
        let speakers = TranscriptionProgressPlan.parakeetSpeakerShare
        return (bar - speakers) / (1 - speakers)
    }

    /// The stretch's length, which says when FluidAudio's last report is in:
    /// it reports nothing for its last chunk, about 15 s of audio.
    let stretchSeconds: TimeInterval
    private(set) var reported: Double = 0
    private var firstReportAt: TimeInterval?
    private var lastChunkAt: TimeInterval?

    nonisolated init(stretchSeconds: TimeInterval) {
        self.stretchSeconds = stretchSeconds
    }

    nonisolated mutating func report(_ fraction: Double, at now: TimeInterval) {
        guard fraction.isFinite, fraction > reported else { return }
        reported = min(fraction, 1)
        if firstReportAt == nil { firstReportAt = now }
        if lastChunkAt == nil, reported >= 1 - 16 / max(stretchSeconds, 16) { lastChunkAt = now }
    }

    nonisolated func fraction(at now: TimeInterval) -> Double {
        let share = Self.reportedShare
        guard let lastChunkAt, let firstReportAt else { return share * reported }
        let expected = max(0.5, (lastChunkAt - firstReportAt) * Self.unreportedToReportedRatio)
        let clock = min(1, max(0, now - lastChunkAt) / expected)
        return share + (Self.clockCeiling - share) * clock
    }
}
