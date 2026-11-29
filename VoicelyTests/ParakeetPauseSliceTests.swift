import Foundation
import Testing
@testable import Voicely

@MainActor
struct ParakeetPauseSliceTests {
    /// One word a second from `from` to `to`, each 0.6 s long.
    private static func words(_ range: ClosedRange<Int>, prefix: String = "w") -> [TimedWord] {
        range.map { TimedWord(text: "\(prefix)\($0)", start: Double($0), end: Double($0) + 0.6) }
    }

    @Test func cutsAtTheLongestPauseBetweenTheMinimumAndTheTarget() {
        // Words 0…9, a 2.4 s pause, words 12…40.
        let words = Self.words(0...9) + Self.words(12...40)
        let slices = EnglishStretchRouting.slicesAtPauses(
            words, from: 0, to: 41, targetSeconds: 14, minimumSeconds: 7, shortTailSeconds: 4)
        #expect(slices.first?.words.last?.text == "w9")
        #expect(slices.first.map { abs($0.end - 10.8) < 0.001 } == true)
        // Slices tile the stretch with no gap and no word left out.
        #expect(slices.first?.start == 0)
        #expect(slices.last?.end == 41)
        for (a, b) in zip(slices, slices.dropFirst()) { #expect(a.end == b.start) }
        #expect(slices.flatMap(\.words) == words)
        // Measured from a slice's first word: silence before it joins the slice.
        for slice in slices.dropLast() {
            #expect(slice.end - (slice.words.first?.start ?? slice.start) <= 14)
        }
    }

    @Test func aShortTailJoinsTheSliceBeforeIt() {
        // The best pause, after 12 s, would leave 2.7 s of audio.
        let words = Self.words(0...12) + [TimedWord(text: "tail", start: 14, end: 15)]
        let slices = EnglishStretchRouting.slicesAtPauses(
            words, from: 0, to: 16, targetSeconds: 14, minimumSeconds: 7, shortTailSeconds: 4)
        #expect(slices.count == 1)
        #expect(slices[0].words.count == 14)
        #expect(slices[0].end == 16)
    }

    @Test func silenceBeforeTheFirstWordJoinsItsSlice() {
        let words = Self.words(60...70)
        let slices = EnglishStretchRouting.slicesAtPauses(
            words, from: 0, to: 80, targetSeconds: 14, minimumSeconds: 7, shortTailSeconds: 4)
        #expect(slices.first?.start == 0)
        #expect(slices.first?.words.first?.text == "w60")
        #expect(slices.allSatisfy { !$0.words.isEmpty })
    }

    @Test func aStretchThatFitsIsOneSliceAndNoWordsAreNoSlices() {
        let one = EnglishStretchRouting.slicesAtPauses(
            Self.words(0...5), from: 0, to: 10, targetSeconds: 14, minimumSeconds: 7, shortTailSeconds: 4)
        #expect(one.count == 1)
        #expect(EnglishStretchRouting.slicesAtPauses([], from: 0, to: 60).isEmpty)
    }

    @Test func aLongWordlessGapStillEndsASlice() {
        // Words 0…5, then nothing until 100 s.
        let words = Self.words(0...5) + Self.words(100...110)
        let slices = EnglishStretchRouting.slicesAtPauses(
            words, from: 0, to: 111, targetSeconds: 14, minimumSeconds: 7, shortTailSeconds: 4)
        #expect(slices.count == 2)
        #expect(slices[0].words.map(\.text).last == "w5")
        #expect(slices[1].words.first?.text == "w100")
    }

    @Test func progressPlanSharesOneBarAndOnlyMovesForward() {
        let plan = TranscriptionProgressPlan(parakeetTranscribes: true)
        #expect(plan.speakers(0) == 0)
        #expect(plan.speakers(1) == plan.transcription(0))
        #expect(plan.transcription(1) == 1)
        #expect(plan.speakers(2) == plan.speakers(1))
        #expect(plan.transcription(.nan) == plan.transcription(0))
        #expect(TranscriptionProgressPlan(parakeetTranscribes: false).speakerShare < plan.speakerShare)
    }

    @Test func parakeetPassMovesWithTheClockOnceItsReportsStop() {
        let share = ParakeetPassProgress.reportedShare
        let plan = TranscriptionProgressPlan(parakeetTranscribes: true)
        var pass = ParakeetPassProgress(stretchSeconds: 1000)
        #expect(pass.fraction(at: 0) == 0)
        pass.report(0.5, at: 1)
        #expect(abs(pass.fraction(at: 5) - share * 0.5) < 0.0001)
        // The last report comes a chunk before the end: the bar shows 75%,
        // and the clock takes it toward 99% for as long as the 2 s the
        // reports took, never reaching the end.
        pass.report(0.99, at: 3)
        #expect(abs(Double(plan.transcription(pass.fraction(at: 3))) - 0.75) < 0.0001)
        #expect(abs(pass.fraction(at: 4) - (share + ParakeetPassProgress.clockCeiling) / 2) < 0.0001)
        #expect(abs(Double(plan.transcription(pass.fraction(at: 100))) - 0.99) < 0.0001)
        pass.report(0.2, at: 4)
        #expect(pass.reported == 0.99)
    }

    /// A 48 s English import: Parakeet's words become lines at their own
    /// pauses, with no VAD cut search and no slice through Qwen3-ASR.
    @Test func longEnglishImportCutsLinesAtParakeetPausesWithoutVAD() async throws {
        let url = try SegmentedAudioTestSupport.makeSilentCAF(seconds: 48)
        defer { try? FileManager.default.removeItem(at: url) }
        let service = TranscriptionService()
        let transcriber = SegmentedAudioTestSupport.makeTranscriber(
            store: SegmentedAudioTestSupport.makeStore(), service: service)
        transcriber.storeImportedAudio = { _ in "listening-copy.m4a" }
        transcriber.releaseEnglishEngine = {}
        var cutSearches = 0
        transcriber.nextCutFrame = { _, start, _ in cutSearches += 1; return start + 14 * 16_000 }
        transcriber.transcribeSegmentOutcome = { _ in
            Issue.record("English import unexpectedly went to Qwen3-ASR")
            return .noSpeech
        }
        var calls = 0
        transcriber.transcribeEnglish = { _, start, end, progress in
            calls += 1
            #expect(start == 0)
            #expect(end == 48 * 16_000)
            progress(0.5)
            progress(1)
            // Pauses after 9 s, 22 s and 34 s.
            return Self.words(0...9) + Self.words(12...22) + Self.words(24...34) + Self.words(37...45)
        }
        let note = VoiceNote(title: "Import", audioFilePath: "")
        service.setLanguageKey("english", for: note.id)

        await transcriber.transcribe(note: note, sourceURL: url)

        #expect(calls == 1)
        #expect(cutSearches == 0)
        #expect(note.transcriptionOutcome == .transcribed)
        #expect(note.transcriptionModelIdentifier == EnglishStretchRouting.parakeetOnlyModelIdentifier)
        let lines = note.transcription.components(separatedBy: "\n")
        #expect(lines.count == 4)
        #expect(lines.first?.hasSuffix("w9") == true)
        #expect(note.transcriptSpans?.count == 4)
        #expect(note.transcriptSpans?.first?.wordTimings?.count == 10)
    }
}
