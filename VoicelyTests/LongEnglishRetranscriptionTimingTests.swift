#if DEBUG && targetEnvironment(macCatalyst)
import AVFoundation
import Foundation
import os
import Testing
@testable import Voicely

/// Re-transcribes a 17-minute AMI meeting (`build/speaker-cut-english/`, see
/// `EnglishSpeakerCutComparisonTests`) with English chosen, the way the app
/// does, with the real speaker and Parakeet models, and prints how the one
/// progress bar and the text move over time. Local only; run with
/// `TEST_RUNNER_VOICELY_RUN_ENGLISH_TIMING=1` and
/// `TEST_RUNNER_VOICELY_SLICE_LIMITS=production`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["VOICELY_RUN_ENGLISH_TIMING"] == "1"))
struct LongEnglishRetranscriptionTimingTests {
    private static let recording = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("build/speaker-cut-english/ES2004a.array.wav")

    @Test @MainActor func englishRetranscriptionFillsOneBarAndEndsWithParakeet() async throws {
        #expect(Qwen3SliceLimits.current.chunkSeconds > 20, "Run with VOICELY_SLICE_LIMITS=production")
        // The steady state: compiled once already, as after the warm-up.
        await ParakeetEnglishEngine.shared.warmUp()
        // A transcription request needs Qwen3-ASR loaded, though Parakeet does the work.
        let modelManager = ModelManager()
        await modelManager.loadModel()
        try #require(modelManager.isModelLoaded(), "The speech model could not be loaded")
        defer { Task { await modelManager.unloadModel() } }
        let service = TranscriptionService(modelManager: modelManager)
        service.prepareAudioFileForReading = { URL(fileURLWithPath: $0) }
        service.findSpeakerTurns = { url, progress in
            let steps = OSAllocatedUnfairLock(initialState: 0)
            return try? await SpeakerDiarizationEngine.turns(for: url) {
                let done = steps.withLock { count -> Int in count += 1; return count }
                progress(Double(done) * TranscriptionService.speakerWorkStepSeconds)
            }
        }
        let file = try AVAudioFile(forReading: Self.recording)
        let audioSeconds = Double(file.length) / file.processingFormat.sampleRate
        let note = VoiceNote(title: "ES2004a", audioFilePath: Self.recording.path)
        note.transcriptionOriginDeviceID = service.deviceIDProvider()
        note.setTranscript("old text", spans: nil)
        note.completeTranscription()
        note.transcriptionOutcome = .transcribed
        service.setLanguageKey("english", for: note.id)

        let started = ProcessInfo.processInfo.systemUptime
        var samples: [(seconds: Double, progress: Float, previewLines: Int)] = []
        let sampler = Task { @MainActor in
            while !Task.isCancelled {
                let preview = service.transcriptionPreview(for: note.id) ?? ""
                samples.append((ProcessInfo.processInfo.systemUptime - started, service.localProgress(for: note),
                                preview.isEmpty ? 0 : preview.components(separatedBy: "\n").count))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        #expect(await service.requestTranscription(for: note, force: true))
        let seconds = ProcessInfo.processInfo.systemUptime - started
        sampler.cancel()

        var last: Float = -1
        for sample in samples where sample.progress != last || sample.previewLines > 0 {
            print(String(format: "📊 t=%5.2f s bar=%3.0f%% lines=%d", sample.seconds, sample.progress * 100, sample.previewLines))
            last = sample.progress
        }
        let lines = note.transcription.components(separatedBy: "\n").count
        print(String(format: "📊 done in %.2f s for %.0f s audio, %d lines, model %@",
                     seconds, audioSeconds, lines, note.transcriptionModelIdentifier ?? "-"))
        #expect(note.transcriptionOutcome == .transcribed)
        #expect(note.transcriptionModelIdentifier == EnglishStretchRouting.parakeetOnlyModelIdentifier)
        #expect(lines > 10)
        let bar = samples.map(\.progress).filter { $0 > 0 }
        #expect(zip(bar, bar.dropFirst()).allSatisfy { $0 <= $1 })
    }
}
#endif
