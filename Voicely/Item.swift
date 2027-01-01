//
//  Item.swift
//  Voicely
//
//  Created by Tao Wang on 1/6/2025.
//

import Foundation
import SwiftData

enum TranscriptionOwnershipState: String {
    case queued
    case claimed
    case completed
    case cancelled
}

/// How a finished transcription attempt turned out, so the UI can show the right
/// calm state without re-deriving it from scattered flags. Absent (nil) means the
/// note hasn't produced a finished attempt yet.
enum VoiceNoteTranscriptionOutcome: String {
    case transcribed   // produced text (including verbatim non-speech like "Music")
    case noSpeech      // VAD found no speech anywhere — nothing to transcribe
    case failed        // a real error we couldn't recover from (diagnostic kept internally)
}

enum WaveformSeedGenerator {
    static func stableSeed(for uuid: UUID) -> Int {
        let hash = uuid.uuidString.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { partial, byte in
            (partial ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return Int(hash % 10_000)
    }
}

@Model
final class VoiceNote {
    var id: UUID = UUID()
    var title: String = "Voice Note"
    /// True once the user has explicitly set the title, or the note was created
    /// with a meaningful title (imported file name, seeded data). When false,
    /// the title is auto-derived from the transcript on completion.
    var titleWasManuallyEdited: Bool = false
    var timestamp: Date = Date()
    var duration: TimeInterval = 0
    var audioFilePath: String = ""
    var transcription: String = ""
    /// JSON `StoredTranscriptTimeline` tying the transcript to the audio.
    /// Includes optional speaker labels tied to the same text and audio revision.
    var transcriptSpansData: Data?
    var transcriptionModelIdentifier: String?
    var transcriptionLastErrorMessage: String?
    var isTranscribing: Bool = false
    var transcriptionProgress: Float = 0.0
    var pendingTranscription: Bool = false // Mark if waiting for transcription
    var lastTranscriptionDuration: TimeInterval = 0
    var transcriptionStateRaw: String = ""
    var transcriptionOutcomeRaw: String = ""
    var transcriptionOriginDeviceID: String?
    var transcriptionOwnerDeviceID: String?
    var transcriptionAttemptID: String?
    var transcriptionQueuedAt: Date?
    var transcriptionLeaseExpiresAt: Date?
    var transcriptionTelemetrySampleCount: Int = 0
    var transcriptionAverageProcessingTimeRatioPercent: Double = 0
    var transcriptionAverageSpeedMultiplier: Double = 0
    var transcriptionComputeSummary: String?
    var transcriptionComputeDetail: String?
    var transcriptionThermalStateLabel: String?
    /// 0 = no folder, 1...4 = a `NoteFolder` slot.
    var folderSlot: Int = 0

    init(title: String = "", audioFilePath: String = "", transcription: String = "") {
        self.id = UUID()
        self.title = title.isEmpty ? String(localized: "Voice Note") : title
        self.timestamp = Date()
        self.duration = 0
        self.audioFilePath = audioFilePath
        self.transcription = transcription
        self.transcriptionModelIdentifier = nil
        self.transcriptionLastErrorMessage = nil
        self.isTranscribing = false
        self.transcriptionProgress = 0.0
        self.pendingTranscription = false
        self.transcriptionTelemetrySampleCount = 0
        self.transcriptionAverageProcessingTimeRatioPercent = 0
        self.transcriptionAverageSpeedMultiplier = 0
        self.transcriptionComputeSummary = nil
        self.transcriptionComputeDetail = nil
        self.transcriptionThermalStateLabel = nil
    }
}

enum AudioDurationMetadata {
    static func known(_ duration: TimeInterval) -> TimeInterval? {
        duration.isFinite && duration > 0 ? duration : nil
    }
}

enum SpeakerNameSaveError: LocalizedError, Equatable {
    case changed
    case couldNotSave

    var errorDescription: String? {
        switch self {
        case .changed:
            String(localized: "Speaker labels changed while you were editing. Open the editor again to try again.")
        case .couldNotSave:
            String(localized: "The speaker names could not be saved.")
        }
    }
}

extension VoiceNote {
    var knownDuration: TimeInterval? { AudioDurationMetadata.known(duration) }

    /// Where each part of the transcript sits in the audio, or nil when the
    /// note has no timeline or its spans no longer fit the text.
    var transcriptSpans: [TranscriptSpan]? {
        storedTranscriptTimeline?.spans(for: transcription, audioPath: audioFilePath)
    }

    private var storedTranscriptTimeline: StoredTranscriptTimeline? {
        transcriptSpansData.flatMap { try? JSONDecoder().decode(StoredTranscriptTimeline.self, from: $0) }
    }

    var speakerTranscript: SpeakerTranscript? {
        guard let timeline = storedTranscriptTimeline, timeline.spans(for: transcription) != nil,
              let speakers = timeline.speakerTranscript,
              speakers.fits(text: transcription, audioPath: audioFilePath) else { return nil }
        return speakers
    }

    /// Labels never alter the original transcript, even when the result is invalid.
    @discardableResult
    func setSpeakerTranscript(_ speakers: SpeakerTranscript?) -> Bool {
        guard var timeline = storedTranscriptTimeline, timeline.spans(for: transcription) != nil,
              speakers?.fits(text: transcription, audioPath: audioFilePath) != false else { return false }
        timeline.speakerTranscript = speakers
        guard let data = try? JSONEncoder().encode(timeline) else { return false }
        transcriptSpansData = data
        return true
    }

    /// Replace the name map only if the labels still match the editor snapshot.
    @MainActor
    func saveSpeakerNames(_ names: [Int: String], matching expected: SpeakerTranscript) throws {
        guard !isDeleted, let context = modelContext, let current = speakerTranscript,
              current == expected, let previous = transcriptSpansData else {
            throw SpeakerNameSaveError.changed
        }
        var normalized: [Int: String] = [:]
        for id in current.speakerIDs {
            if let name = names[id], let cleanName = SpeakerTranscript.normalizedName(name) {
                normalized[id] = cleanName
            }
        }
        var updated = current
        updated.customNames = normalized.isEmpty ? nil : normalized
        guard updated != current else { return }
        guard setSpeakerTranscript(updated) else { throw SpeakerNameSaveError.couldNotSave }
        do {
            try context.save()
        } catch {
            transcriptSpansData = previous
            throw SpeakerNameSaveError.couldNotSave
        }
    }

    @MainActor
    func saveSpeakerName(_ name: String, for speakerID: Int, matching expected: SpeakerTranscript) throws {
        guard expected.speakerIDs.contains(speakerID) else { throw SpeakerNameSaveError.changed }
        var names = expected.customNames ?? [:]
        names[speakerID] = name
        try saveSpeakerNames(names, matching: expected)
    }

    /// The one way to change the transcript, so its spans never describe
    /// other text.
    func setTranscript(_ text: String, spans: [TranscriptSpan]?) {
        transcription = text
        if let spans, TranscriptTimeline.fits(spans, text) {
            let timeline = StoredTranscriptTimeline(spans: spans, text: text, audioPath: audioFilePath)
            transcriptSpansData = try? JSONEncoder().encode(timeline)
        } else {
            transcriptSpansData = nil
        }
    }

    /// The listening copy preserves the source clock; bind exact timings from
    /// transcription of the working copy to this note's first audio file.
    func attachImportedAudio(_ path: String) {
        if audioFilePath.isEmpty, !path.isEmpty,
           var timeline = storedTranscriptTimeline, timeline.wordTimingAudioPath == "",
           timeline.spans(for: transcription) != nil {
            timeline.wordTimingAudioPath = path
            if let data = try? JSONEncoder().encode(timeline) { transcriptSpansData = data }
        }
        audioFilePath = path
    }

    /// Saves text the user edited, carrying the timeline and the speaker
    /// labels across the edit.
    func applyEditedTranscript(_ text: String) {
        guard text != transcription else { return }
        let spans = transcriptSpans.flatMap { TranscriptTimeline.reanchored($0, from: transcription, to: text) }
        let speakers = speakerTranscript.flatMap { TranscriptTimeline.reanchored($0, from: transcription, to: text) }
        setTranscript(text, spans: spans)
        if let speakers { setSpeakerTranscript(speakers) }
    }

    func updateDuration(_ resolvedDuration: TimeInterval, forAudioPath path: String) {
        guard audioFilePath == path, let known = AudioDurationMetadata.known(resolvedDuration) else { return }
        duration = known
    }

    var transcriptionState: TranscriptionOwnershipState? {
        get {
            TranscriptionOwnershipState(rawValue: transcriptionStateRaw)
        }
        set {
            transcriptionStateRaw = newValue?.rawValue ?? ""
        }
    }

    var transcriptionOutcome: VoiceNoteTranscriptionOutcome? {
        get {
            VoiceNoteTranscriptionOutcome(rawValue: transcriptionOutcomeRaw)
        }
        set {
            transcriptionOutcomeRaw = newValue?.rawValue ?? ""
        }
    }

    var transcriptionModelDisplayName: String? {
        guard let transcriptionModelIdentifier, !transcriptionModelIdentifier.isEmpty else {
            return nil
        }
        return ModelManager.displayName(for: transcriptionModelIdentifier)
    }

    /// True when Parakeet wrote the English parts of the transcript.
    var usedParakeetForEnglish: Bool {
        transcribedByParakeetAlone
            || transcriptionModelIdentifier?.hasSuffix(EnglishStretchRouting.parakeetModelSuffix) == true
    }

    /// True when Parakeet wrote all of the transcript.
    var transcribedByParakeetAlone: Bool {
        EnglishStretchRouting.isParakeetOnly(transcriptionModelIdentifier)
    }

    var averageTranscriptionSpeedLabel: String? {
        guard transcriptionTelemetrySampleCount > 0 else {
            return nil
        }

        return String(format: "%.1f× avg", transcriptionAverageSpeedMultiplier)
    }

    var transcriptionComputeBadgeLabel: String? {
        guard let transcriptionComputeSummary,
              !transcriptionComputeSummary.isEmpty else {
            return nil
        }

        switch transcriptionComputeSummary {
        case "Mixed Compute":
            // Written by runs before each model's units were named.
            return "Mixed"
        default:
            return transcriptionComputeSummary.replacingOccurrences(of: "Neural Engine (NPU)", with: "NPU")
        }
    }

    var hasOwnershipState: Bool {
        !transcriptionStateRaw.isEmpty
    }

    var isAwaitingTranscription: Bool {
        get {
            pendingTranscription
        }
        set {
            pendingTranscription = newValue
        }
    }

    /// A user cancellation is durable and can only be cleared by an explicit retry.
    func cancelTranscription() {
        transcriptionState = .cancelled
        transcriptionLastErrorMessage = nil
        transcriptionOwnerDeviceID = nil
        transcriptionAttemptID = nil
        transcriptionLeaseExpiresAt = nil
        clearTransientTranscriptionFlags()
    }

    func resumeCancelledTranscription(at date: Date) {
        guard transcriptionState == .cancelled else { return }
        transcriptionState = .queued
        queueTranscription(at: date)
    }

    func queueTranscription(at queuedAt: Date) {
        guard transcriptionState != .cancelled else { return }
        transcriptionState = .queued
        transcriptionQueuedAt = queuedAt
        transcriptionOwnerDeviceID = nil
        transcriptionAttemptID = nil
        transcriptionLeaseExpiresAt = nil
        pendingTranscription = true
        isTranscribing = false
        transcriptionProgress = 0.0
    }

    func claimTranscription(
        ownerDeviceID: String,
        attemptID: String,
        queuedAt: Date,
        leaseExpiresAt: Date
    ) {
        guard transcriptionState != .cancelled else { return }
        transcriptionState = .claimed
        transcriptionOwnerDeviceID = ownerDeviceID
        transcriptionAttemptID = attemptID
        transcriptionQueuedAt = queuedAt
        transcriptionLeaseExpiresAt = leaseExpiresAt
        transcriptionLastErrorMessage = nil
        transcriptionOutcomeRaw = ""
        pendingTranscription = false
    }

    func completeTranscription() {
        transcriptionState = .completed
        transcriptionOwnerDeviceID = nil
        transcriptionAttemptID = nil
        transcriptionLeaseExpiresAt = nil
        transcriptionLastErrorMessage = nil
        pendingTranscription = false
        applyAutoTitleIfNeeded()
    }

    /// Replaces an auto-generated title with one derived from the transcript's
    /// first sentence. No-op once the user has set their own title, or when the
    /// transcript has no usable speech. Runs fully on-device.
    func applyAutoTitleIfNeeded() {
        guard !titleWasManuallyEdited else { return }
        guard let derived = VoiceNoteAutoTitle.derive(from: transcription) else { return }
        guard derived != title else { return }
        title = derived
    }

    func markTranscriptionFailure(_ message: String) {
        transcriptionLastErrorMessage = message
    }

    func clearTransientTranscriptionFlags() {
        isTranscribing = false
        transcriptionProgress = 0.0
        pendingTranscription = false
    }

    /// A snapshot describes its entire run, and the note shows the latest run:
    /// runs on different devices or backends are not samples to average.
    func replaceCumulativeTranscriptionTelemetry(_ snapshot: TranscriptionTelemetrySnapshot) {
        guard snapshot.metrics.speedMultiplier != nil else { return }
        clearTranscriptionTelemetrySummary()
        recordTranscriptionTelemetry(snapshot)
    }

    func recordTranscriptionTelemetry(_ snapshot: TranscriptionTelemetrySnapshot) {
        guard let processingTimeRatioPercent = snapshot.metrics.processingTimeRatioPercent,
              let speedMultiplier = snapshot.metrics.speedMultiplier else {
            return
        }

        let currentCount = max(transcriptionTelemetrySampleCount, 0)
        let nextCount = currentCount + 1

        transcriptionAverageProcessingTimeRatioPercent = Self.updatedAverage(
            currentAverage: transcriptionAverageProcessingTimeRatioPercent,
            currentCount: currentCount,
            newValue: Double(processingTimeRatioPercent)
        )
        transcriptionAverageSpeedMultiplier = Self.updatedAverage(
            currentAverage: transcriptionAverageSpeedMultiplier,
            currentCount: currentCount,
            newValue: speedMultiplier
        )
        transcriptionTelemetrySampleCount = nextCount
        transcriptionComputeSummary = snapshot.computeRoute.summary
        transcriptionComputeDetail = snapshot.computeRoute.detail
        transcriptionThermalStateLabel = snapshot.thermalStateLabel
    }

    func clearTranscriptionTelemetrySummary() {
        transcriptionTelemetrySampleCount = 0
        transcriptionAverageProcessingTimeRatioPercent = 0
        transcriptionAverageSpeedMultiplier = 0
        transcriptionComputeSummary = nil
        transcriptionComputeDetail = nil
        transcriptionThermalStateLabel = nil
    }

    private static func updatedAverage(
        currentAverage: Double,
        currentCount: Int,
        newValue: Double
    ) -> Double {
        guard currentCount > 0 else {
            return newValue
        }

        let total = currentAverage * Double(currentCount) + newValue
        return total / Double(currentCount + 1)
    }

}
