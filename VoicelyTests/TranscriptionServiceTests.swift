//
//  TranscriptionServiceTests.swift
//  VoicelyTests
//
//  Created by Codex on 1/22/2026.
//

import Foundation
import Testing
import SwiftData
@testable import Voicely

struct TranscriptionServiceTests {
    @Test func ordinaryRepeatedChecklistIsPreserved() {
        let text = "When recording starts, check the recording status. When recording pauses, check the recording timer. When recording resumes, check the recording timer again. When recording stops, check the recording file. When the recording file opens, check the beginning and the end of the recording."
        if case .text(let result) = TranscriptionService.validatedEngineOutput(text) {
            #expect(result == text)
        } else {
            Issue.record("A normal checklist must not be rejected for repeated terminology")
        }
    }

    @Test func repeatedEngineOutputIsNotAcceptedAsSuccess() {
        let text = "First segment. " + String(repeating: "Claude Code, ", count: 80)
        if case .engineError = TranscriptionService.validatedEngineOutput(text) {} else {
            Issue.record("Degenerate decoder output must not replace the transcript")
        }
    }

    @Test func repeatedUnicodeEngineOutputIsNotAcceptedAsSuccess() {
        let text = "First segment. " + String(repeating: "ḕ", count: 80)
        if case .engineError = TranscriptionService.validatedEngineOutput(text) {} else {
            Issue.record("Repeated Unicode output must be rejected")
        }
    }

    @Test func ordinaryEngineOutputIsPreserved() {
        let text = "The first meeting starts at three. The second meeting starts at four."
        if case .text(let result) = TranscriptionService.validatedEngineOutput(text) {
            #expect(result == text)
        } else {
            Issue.record("Ordinary speech must be preserved")
        }
    }

    actor TranscriptionGate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var armedContinuation: CheckedContinuation<Void, Never>?

        func wait() async {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                armedContinuation?.resume()
                armedContinuation = nil
            }
        }

        func waitUntilArmed() async {
            if continuation != nil {
                return
            }

            await withCheckedContinuation { continuation in
                armedContinuation = continuation
            }
        }

        func resume() {
            continuation?.resume()
            continuation = nil
        }
    }

    final class LoadedModelManager: ModelManager {
        override func isModelLoaded() -> Bool { true }
    }

    final class UnloadedModelManager: ModelManager {
        override func isModelLoaded() -> Bool { false }
    }

    final class ToggleableModelManager: ModelManager {
        var loaded = false

        override func isModelLoaded() -> Bool { loaded }

        func setLoaded(_ value: Bool) {
            loaded = value
            modelState = value ? .loaded : .unloaded
        }
    }

    @Test @MainActor func transcribeAudioReturnsResultWhenModelLoaded() async {
        let service = makeService(deviceID: "device-a")
        service.transcribeImpl = { _, progress in
            progress(0.2)
            return "hello"
        }

        let result = await service.transcribeAudio(filePath: "file.m4a")

        #expect(result?.text == "hello")
        #expect((result?.duration ?? -1) >= 0)
        #expect(result?.modelIdentifier == Qwen3Backend.coreML.modelIdentifier)
        #expect(service.isTranscribing == false)
    }

    @Test func uncertainAudioKeepsSentencesAndDropsFragments() {
        // Fragments the decoder writes over near-silence.
        for fragment in ["嗯。", "No.", "To uh"] {
            guard case .noSpeech = TranscriptionService.gatedOutput(fragment, presence: .uncertain) else {
                Issue.record("\(fragment) should count as no speech"); continue
            }
        }
        // Far-field speech the VAD scored under the speech rule.
        guard case .text = TranscriptionService.gatedOutput("下面公布分项比赛第一轮内容票投票结果。", presence: .uncertain),
              case .text = TranscriptionService.gatedOutput("Hey, Bobo. Oh no!", presence: .uncertain) else {
            Issue.record("whole sentences from uncertain audio should be kept"); return
        }
        // Confirmed speech keeps even a single word.
        guard case .text("嗯。") = TranscriptionService.gatedOutput("嗯。", presence: .speech) else {
            Issue.record("short output from confirmed speech should be kept"); return
        }
        guard case .noSpeech = TranscriptionService.gatedOutput(" 。 ", presence: .speech) else {
            Issue.record("punctuation-only output is no speech"); return
        }
    }

    @Test func wordCountTreatsEachCJKCharacterAsAWord() {
        #expect(TranscriptionService.wordCount("嗯。") == 1)
        #expect(TranscriptionService.wordCount("No.") == 1)
        #expect(TranscriptionService.wordCount("Hey, Bobo. Oh no!") == 4)
        #expect(TranscriptionService.wordCount("用 GPU 跑") == 3)
        #expect(TranscriptionService.wordCount("こんにちは") == 5)
        // Punctuation, half-width kana, and decomposed Hangul.
        #expect(TranscriptionService.wordCount("はい・・") == 2)
        #expect(TranscriptionService.wordCount("ｺﾝﾆﾁﾊ") == 5)
        #expect(TranscriptionService.wordCount("안녕하세요") == 5)
        #expect(TranscriptionService.wordCount("안녕하세요".decomposedStringWithCanonicalMapping) == 5)
        #expect(TranscriptionService.wordCount("😀 ok") == 1)
    }

    @Test func uncertainAudioKeepsOutputOfExactlyThreeWords() {
        guard case .text = TranscriptionService.gatedOutput("好的吧", presence: .uncertain) else {
            Issue.record("three words is enough"); return
        }
        guard case .noSpeech = TranscriptionService.gatedOutput("好的。", presence: .uncertain) else {
            Issue.record("two words is a fragment"); return
        }
    }

    @Test @MainActor func transcribeAudioKeepsNoSpeechMarkerLinesAlongsideSpeech() async {
        let service = makeService(deviceID: "device-a")
        service.transcribeImpl = { _, _ in
            "hello\n[BLANK_AUDIO]\n(humming)"
        }

        let result = await service.transcribeAudio(filePath: "file.m4a")

        #expect(result?.text == "hello\n[BLANK_AUDIO]\n(humming)")
    }

    @Test @MainActor func transcribeAudioKeepsNonSpeechMarkersVerbatim() async {
        let service = makeService(deviceID: "device-a")
        service.transcribeImpl = { _, _ in
            "[Silence]\n[BLANK_AUDIO]\n(humming)"
        }

        let result = await service.transcribeAudio(filePath: "file.m4a")

        // A clip that is all non-speech keeps the engine's own words instead of one [BLANK_AUDIO].
        #expect(result?.text == "[Silence]\n[BLANK_AUDIO]\n(humming)")
    }

    @Test @MainActor func transcribeAudioReturnsNilWhenModelNotLoaded() async {
        let service = TranscriptionService()
        service.setModelManager(UnloadedModelManager(backend: .coreML))
        service.transcribeImpl = { _, _ in "hello" }

        let result = await service.transcribeAudio(filePath: "file.m4a")

        #expect(result == nil)
        #expect(service.isTranscribing == false)
    }

    @Test @MainActor func cancelRequestedBeforeTranscribeReturnsNilAndMarksCancelled() async {
        let service = makeService(deviceID: "device-a")

        service.cancelTranscription()
        let outcome = await service.transcribeAudioOutcome(filePath: "file.m4a")

        if case .cancelled = outcome {} else {
            Issue.record("Expected a cancelled outcome, got \(outcome)")
        }
    }

    @Test @MainActor func originDeviceClaimsQueuedNoteImmediately() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "origin", now: now)
        service.transcribeImpl = { _, _ in "Transcribed text" }

        let note = VoiceNote(title: "Queued", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "origin"
        note.queueTranscription(at: now)

        await service.processPendingTranscriptions(notes: [note])

        #expect(note.transcription == "Transcribed text")
        #expect(note.transcriptionState == .completed)
        #expect(note.transcriptionModelIdentifier == Qwen3Backend.coreML.modelIdentifier)
        #expect(service.activeNoteID == nil)
    }

    @Test @MainActor func nonOriginDeviceNeverClaimsQueuedNoteOnItsOwn() async {
        let queuedAt = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "desktop", now: queuedAt.addingTimeInterval(3600))
        service.waitingRecheckInterval = 0.05
        service.transcribeImpl = { _, _ in "Should not run" }

        let note = VoiceNote(title: "Queued", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: queuedAt)

        await service.processPendingTranscriptions(notes: [note])
        try? await Task.sleep(nanoseconds: 200_000_000)

        #expect(note.transcription.isEmpty)
        #expect(note.transcriptionState == .queued)
        #expect(note.transcriptionOwnerDeviceID == nil)
        #expect(service.waitReason(for: note) == .waitingForOtherDevice)
    }

    @Test @MainActor func explicitRequestTranscribesAnotherDevicesQueuedNote() async {
        let queuedAt = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "desktop", now: queuedAt.addingTimeInterval(60))
        service.transcribeImpl = { _, _ in "Desktop result" }

        let note = VoiceNote(title: "Queued", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: queuedAt)

        let didStart = await service.requestTranscription(for: note)

        #expect(didStart == true)
        #expect(note.transcription == "Desktop result")
        #expect(note.transcriptionState == .completed)
    }

    @Test @MainActor func waitReasonReportsQueuePositions() async {
        let service = makeService(deviceID: "desktop")
        let gate = TranscriptionGate()
        service.transcribeImpl = { path, _ in
            if path.hasSuffix("first.m4a") { await gate.wait() }
            return "Done"
        }
        let notes = ["first", "second", "third"].map { name in
            let note = VoiceNote(title: name, audioFilePath: "\(name).m4a")
            note.transcriptionOriginDeviceID = "desktop"
            note.queueTranscription(at: Date())
            return note
        }

        let run = Task { await service.processPendingTranscriptions(notes: notes) }
        await gate.waitUntilArmed()
        #expect(service.activeNoteID == notes[0].id)
        #expect(service.waitReason(for: notes[0]) == nil)
        #expect(service.waitReason(for: notes[1]) == .inLine(position: 1))
        #expect(service.waitReason(for: notes[2]) == .inLine(position: 2))

        await gate.resume()
        await run.value
        #expect(notes.allSatisfy { $0.transcription == "Done" })
        #expect(service.localQueueOrder.isEmpty)
    }

    @Test @MainActor func unavailableAudioIsRetriedWithoutAnotherTrigger() async {
        let service = makeService(deviceID: "local")
        service.waitingRecheckInterval = 0.05
        var attempts = 0
        service.prepareAudioFileForReading = { path in
            attempts += 1
            return attempts == 1 ? nil : URL(fileURLWithPath: path)
        }
        service.isAudioPermanentlyMissing = { _ in false }
        service.transcribeImpl = { _, _ in "Arrived" }
        let note = VoiceNote(title: "Downloading", audioFilePath: "cloud.m4a")
        note.transcriptionOriginDeviceID = "local"
        note.queueTranscription(at: Date())

        await service.processPendingTranscriptions(notes: [note])

        let deadline = Date().addingTimeInterval(5)
        while note.transcription.isEmpty, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(note.transcription == "Arrived")
        #expect(attempts == 2)
    }

    @Test @MainActor func lapsedRemoteClaimStaysWithItsDevice() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "desktop", now: now)
        service.waitingRecheckInterval = 0.05
        service.transcribeImpl = { _, _ in "Should not run" }
        let note = VoiceNote(title: "Remote", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.claimTranscription(
            ownerDeviceID: "phone",
            attemptID: "phone-attempt",
            queuedAt: now.addingTimeInterval(-3600),
            leaseExpiresAt: now.addingTimeInterval(-600)
        )

        await service.processPendingTranscriptions(notes: [note])
        try? await Task.sleep(nanoseconds: 200_000_000)

        // A lapsed lease may only mean the phone is asleep; it keeps the note.
        #expect(note.transcription.isEmpty)
        #expect(note.transcriptionOwnerDeviceID == "phone")
        #expect(service.isTranscribingOnAnotherDevice(note))
        #expect(service.waitReason(for: note) == nil)
        // Only an explicit takeover moves it to this device.
        #expect(await service.requestTranscription(for: note) == false)
        #expect(await service.requestTranscription(for: note, force: true) == false)
        #expect(note.transcriptionOwnerDeviceID == "phone")
    }

    @Test @MainActor func takeOverIsRefusedWhileTheOtherDeviceIsStillRecording() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "desktop", now: now)
        service.transcribeImpl = { _, _ in "Should not run" }
        let note = VoiceNote(title: "Recording", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.claimTranscription(
            ownerDeviceID: "phone",
            attemptID: "live",
            queuedAt: now.addingTimeInterval(-900),
            leaseExpiresAt: now.addingTimeInterval(-600)
        )
        note.isTranscribing = true

        #expect(await service.requestTranscription(for: note, takeOver: true) == false)
        #expect(note.transcriptionOwnerDeviceID == "phone")
        #expect(note.isTranscribing)
    }

    @Test @MainActor func takeOverIsOfferedForANoteThatAlreadyHasText() async {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let service = makeService(deviceID: "phone", now: now)
        let note = VoiceNote(title: "Stuck", audioFilePath: "file.m4a")
        note.duration = 600
        note.transcription = "Earlier text"
        note.transcriptionOriginDeviceID = "desktop"
        note.claimTranscription(
            ownerDeviceID: "desktop",
            attemptID: "interrupted",
            queuedAt: now.addingTimeInterval(-864_000),
            leaseExpiresAt: now.addingTimeInterval(-863_700)
        )
        var textDuringRun: String?
        service.transcribeImpl = { _, _ in
            textDuringRun = note.transcription
            return "Phone result"
        }

        #expect(service.canTakeOver(note))
        #expect(service.remoteTranscriptionHasStalled(note))
        #expect(await service.requestTranscription(for: note, force: true) == false)
        #expect(await service.requestTranscription(for: note, force: true, takeOver: true) == true)
        #expect(textDuringRun == "Earlier text")
        #expect(note.transcription == "Phone result")
        #expect(note.transcriptionState == .completed)
        #expect(!service.canTakeOver(note))
    }

    @Test @MainActor func takeOverWorksOnceTheAudioOfADeadRecordingArrives() async {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let service = makeService(deviceID: "desktop", now: now)
        service.transcribeImpl = { _, _ in "Desktop result" }
        let note = VoiceNote(title: "Recording", audioFilePath: "file.m4a")
        note.timestamp = now.addingTimeInterval(-7200)
        note.transcriptionOriginDeviceID = "phone"
        note.claimTranscription(
            ownerDeviceID: "phone",
            attemptID: "live",
            queuedAt: now.addingTimeInterval(-7200),
            leaseExpiresAt: now.addingTimeInterval(-6900)
        )
        note.isTranscribing = true

        #expect(!service.canTakeOver(note))
        #expect(!service.remoteTranscriptionHasStalled(note))
        service.audioHasArrived = { $0 == "file.m4a" }
        #expect(service.canTakeOver(note))
        #expect(await service.requestTranscription(for: note, takeOver: true) == true)
        #expect(note.transcription == "Desktop result")
    }

    @Test @MainActor func remoteClaimOnlyCountsAsStalledLongAfterItsLastSign() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let service = makeService(deviceID: "desktop", now: now)
        let note = VoiceNote(title: "Remote", audioFilePath: "file.m4a")
        note.duration = 7200
        note.timestamp = now.addingTimeInterval(-7260)
        func claim(lease: TimeInterval, owner: String = "phone") {
            note.claimTranscription(ownerDeviceID: owner, attemptID: "a", queuedAt: note.timestamp,
                                    leaseExpiresAt: now.addingTimeInterval(lease))
        }

        claim(lease: 240)
        #expect(!service.remoteTranscriptionHasStalled(note))
        claim(lease: -600)
        #expect(!service.remoteTranscriptionHasStalled(note))
        claim(lease: -6900)
        #expect(service.remoteTranscriptionHasStalled(note))
        // A two-hour recording that stopped a minute ago is still being finalized.
        note.isTranscribing = true
        #expect(!service.remoteTranscriptionHasStalled(note))
        note.isTranscribing = false
        claim(lease: -6900, owner: "desktop")
        #expect(!service.remoteTranscriptionHasStalled(note))
    }

    @Test @MainActor func takeOverWorksForANoteLeftMidFinalizationElsewhere() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "desktop", now: now)
        service.transcribeImpl = { _, _ in "Desktop result" }
        // The phone stopped recording, then was killed while finalizing.
        let note = VoiceNote(title: "Meeting", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.claimTranscription(
            ownerDeviceID: "phone",
            attemptID: "live",
            queuedAt: now.addingTimeInterval(-7200),
            leaseExpiresAt: now.addingTimeInterval(-3600)
        )
        note.isTranscribing = true
        note.duration = 1800

        #expect(await service.requestTranscription(for: note, takeOver: true) == true)
        #expect(note.transcription == "Desktop result")
        #expect(note.transcriptionState == .completed)
    }

    @Test @MainActor func unavailableAudioKeepsAManualTakeOver() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "desktop", now: now)
        service.waitingRecheckInterval = 0.05
        var attempts = 0
        service.isAudioPermanentlyMissing = { _ in false }
        service.transcribeImpl = { _, _ in "Desktop result" }
        let note = VoiceNote(title: "Remote", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.claimTranscription(
            ownerDeviceID: "phone",
            attemptID: "phone-attempt",
            queuedAt: now.addingTimeInterval(-60),
            leaseExpiresAt: now.addingTimeInterval(240)
        )

        var ownerAtRetry: String?
        service.prepareAudioFileForReading = { path in
            attempts += 1
            if attempts == 2 { ownerAtRetry = note.transcriptionOwnerDeviceID }
            return attempts == 1 ? nil : URL(fileURLWithPath: path)
        }

        #expect(await service.requestTranscription(for: note, takeOver: true) == true)

        let deadline = Date().addingTimeInterval(5)
        while note.transcription.isEmpty, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(note.transcription == "Desktop result")
        #expect(attempts == 2)
        // Queueing between attempts would have cleared the owner and handed the note back to the phone.
        #expect(ownerAtRetry == "desktop")
    }

    @Test @MainActor func launchRecoveryLeavesAnotherDevicesRecordingAlone() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "desktop", now: now)
        let recording = VoiceNote(title: "Live on phone", audioFilePath: "live.m4a")
        recording.transcriptionOriginDeviceID = "phone"
        recording.claimTranscription(
            ownerDeviceID: "phone",
            attemptID: "live",
            queuedAt: now.addingTimeInterval(-900),
            leaseExpiresAt: now.addingTimeInterval(-600)
        )
        recording.isTranscribing = true
        // Being imported on another device: it has no state yet.
        let importing = VoiceNote(title: "Importing elsewhere", audioFilePath: "")

        service.migrateLegacyOwnershipIfNeeded(notes: [recording, importing])

        #expect(recording.transcriptionState == .claimed)
        #expect(recording.transcriptionOwnerDeviceID == "phone")
        #expect(recording.isTranscribing)
        #expect(!importing.hasOwnershipState)
        #expect(importing.transcriptionOriginDeviceID == nil)
    }

    @Test @MainActor func legacyNoteOfUnknownOriginIsNotStartedAutomatically() async {
        let service = makeService(deviceID: "desktop")
        service.transcribeImpl = { _, _ in "Should not run" }
        let legacy = VoiceNote(title: "Legacy", audioFilePath: "file.m4a")
        legacy.pendingTranscription = true

        await service.processPendingTranscriptions(notes: [legacy])

        #expect(legacy.transcriptionState == .queued)
        #expect(legacy.transcriptionOriginDeviceID == nil)
        #expect(legacy.transcription.isEmpty)
        #expect(await service.requestTranscription(for: legacy) == true)
        #expect(legacy.transcription == "Should not run")
    }

    @Test @MainActor func backgroundPauseLeavesANoteTakenOverElsewhere() async {
        let service = makeService(deviceID: "phone")
        let gate = TranscriptionGate()
        service.transcribeImpl = { _, _ in
            await gate.wait()
            return "Phone result"
        }
        let note = VoiceNote(title: "Recorded", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: Date())

        let run = Task { await service.requestTranscription(for: note, force: true) }
        await gate.waitUntilArmed()
        // The Mac takes the note over; the change reaches the phone mid-run.
        note.claimTranscription(
            ownerDeviceID: "mac",
            attemptID: "mac-attempt",
            queuedAt: Date(),
            leaseExpiresAt: Date().addingTimeInterval(300)
        )
        service.savedTranscriptionsDidEnterBackground()
        await gate.resume()
        _ = await run.value

        #expect(note.transcriptionState == .claimed)
        #expect(note.transcriptionOwnerDeviceID == "mac")
        #expect(note.transcription.isEmpty)
        #expect(!service.ownsSavedTranscription(noteID: note.id))
    }

    @Test @MainActor func cancellingTheNextUpNoteMovesTheQueueForward() async {
        let service = makeService(deviceID: "desktop")
        service.transcribeImpl = { _, _ in "Done" }
        let notes = ["second", "third"].map { name in
            let note = VoiceNote(title: name, audioFilePath: "\(name).m4a")
            note.transcriptionOriginDeviceID = "desktop"
            note.queueTranscription(at: Date())
            return note
        }
        // An import holds the decoder, so the loop dequeues "second" and waits.
        let importID = UUID()
        service.beginExternalTranscription(noteID: importID)

        let run = Task { await service.processPendingTranscriptions(notes: notes) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(service.localQueueOrder == notes.map(\.id))

        service.cancelTranscription(for: notes[0])
        #expect(service.localQueueOrder == [notes[1].id])
        #expect(service.waitReason(for: notes[1]) == .inLine(position: 1))

        service.endExternalTranscription(noteID: importID)
        await run.value
        #expect(notes[0].transcription.isEmpty)
        #expect(notes[1].transcription == "Done")
    }

    @Test @MainActor func foreignOwnerWithActiveLeaseIsSkipped() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "desktop", now: now)
        service.transcribeImpl = { _, _ in "Should not run" }

        let note = VoiceNote(title: "Claimed", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.claimTranscription(
            ownerDeviceID: "phone",
            attemptID: "attempt-a",
            queuedAt: now,
            leaseExpiresAt: now.addingTimeInterval(300)
        )

        await service.processPendingTranscriptions(notes: [note])

        #expect(note.transcription.isEmpty)
        #expect(note.transcriptionState == .claimed)
        #expect(note.transcriptionOwnerDeviceID == "phone")
    }

    @Test @MainActor func explicitTakeOverClaimsActiveRemoteTranscription() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "desktop", now: now)
        service.transcribeImpl = { _, _ in "Manual takeover" }

        let note = VoiceNote(title: "Claimed", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.claimTranscription(
            ownerDeviceID: "phone",
            attemptID: "attempt-a",
            queuedAt: now,
            leaseExpiresAt: now.addingTimeInterval(300)
        )

        let didStart = await service.requestTranscription(for: note, takeOver: true)

        #expect(didStart == true)
        #expect(note.transcription == "Manual takeover")
        #expect(note.transcriptionState == .completed)
        #expect(note.transcriptionOwnerDeviceID == nil)
    }

    @Test @MainActor func requestTranscriptionUsesLatestModelManagerState() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = TranscriptionService()
        let modelManager = ToggleableModelManager(backend: .coreML)
        modelManager.setLoaded(false)
        service.setModelManager(modelManager)
        service.deviceIDProvider = { "phone" }
        service.nowProvider = { now }
        service.prepareAudioFileForReading = { URL(fileURLWithPath: $0) }
        service.audioDurationProvider = { _ in 10 }
        service.transcribeImpl = { _, _ in "Queued result" }

        let note = VoiceNote(title: "Queued", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: now)

        modelManager.setLoaded(true)
        let didStart = await service.requestTranscription(for: note)

        #expect(didStart == true)
        #expect(note.transcription == "Queued result")
        #expect(note.transcriptionState == .completed)
    }

    @Test @MainActor func silentSinglePassCountsProcessedAudioAndPreparation() async {
        var now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        service.nowProvider = { now }
        service.audioDurationProvider = { _ in
            now = now.addingTimeInterval(2)
            return 10
        }
        service.transcribeImpl = { _, _ in
            now = now.addingTimeInterval(3)
            return .noSpeech
        }
        let note = VoiceNote(title: "Silence", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: now)
        _ = await service.requestTranscription(for: note)
        #expect(service.transcriptionTelemetry.metrics.processedAudioSeconds == 10)
        #expect(service.transcriptionTelemetry.metrics.elapsedSeconds == 5)
        #expect(service.transcriptionTelemetry.metrics.speedMultiplier == 2)
        #expect(note.transcriptionOutcome == .noSpeech)
    }

    @Test @MainActor func liveTelemetryAccumulatesPreparationAndSilenceWithoutIdle() async throws {
        let url = try SegmentedAudioTestSupport.makeSilentCAF(seconds: 45)
        defer { try? FileManager.default.removeItem(at: url) }
        var now = Date(timeIntervalSince1970: 100)
        let service = makeService(deviceID: "phone", now: now)
        service.nowProvider = { now }
        let note = VoiceNote(title: "Live")
        let coordinator = IncrementalTranscriptionCoordinator(transcriptionService: service, recordingFileURL: url)
        coordinator.configureTelemetry(noteID: note.id)
        coordinator.resolveVoiceActivityCut = { _, start, _, _ in
            now += 2
            return start + 14 * 16_000
        }
        coordinator.telemetryCallback = { note.replaceCumulativeTranscriptionTelemetry($0) }
        service.transcribeImpl = { _, _ in now += 3; return .noSpeech }
        await coordinator.transcribeSegment(upToFrame: 15 * 16_000)
        #expect(service.telemetryState.snapshot(for: note.id)?.metrics.processedAudioSeconds == 14)
        #expect(service.telemetryState.snapshot(for: note.id)?.metrics.elapsedSeconds == 5)
        coordinator.pause()
        now += 300
        #expect(service.telemetryState.snapshot(for: note.id)?.metrics.elapsedSeconds == 5)
        await coordinator.transcribeSegment(upToFrame: 30 * 16_000)
        #expect(service.telemetryState.snapshot(for: note.id)?.metrics.processedAudioSeconds == 28)
        #expect(service.telemetryState.snapshot(for: note.id)?.metrics.elapsedSeconds == 10)
        #expect(note.transcriptionTelemetrySampleCount == 1)
        #expect(note.averageTranscriptionSpeedLabel == "2.8× avg")
        coordinator.finishTelemetry()
    }

    @Test @MainActor func liveEngineWaitDoesNotChangeAnotherRunsTelemetryOrCountIdle() async {
        var now = Date(timeIntervalSince1970: 100)
        let service = makeService(deviceID: "phone", now: now)
        service.nowProvider = { now }
        let saved = service.beginTelemetrySession(noteID: UUID())
        let live = service.beginTelemetrySession(noteID: UUID(), activeWorkOnly: true)
        let gate = TranscriptionGate()
        var calls = 0
        service.transcribeImpl = { _, _ in
            calls += 1
            if calls == 1 { await gate.wait() }
            now += 3
            return .noSpeech
        }
        let first = Task { await service.transcribeAudioOutcome(filePath: "saved", telemetrySession: saved) }
        await gate.waitUntilArmed()
        service.resumeTelemetryWork(live)
        now += 2
        let second = Task { await service.transcribeAudioOutcome(filePath: "live", telemetrySession: live) }
        while live.runningSince != nil { await Task.yield() }
        now += 100
        await gate.resume()
        _ = await first.value
        _ = await second.value
        service.recordProcessedAudio(start: 0, end: 29, session: live)
        service.pauseTelemetryWork(live)
        #expect(service.telemetryState.snapshot(for: live.noteID!)?.metrics.elapsedSeconds == 5)
        #expect(service.telemetryState.snapshot(for: saved.noteID!)?.metrics.processedAudioSeconds == 0)
        service.endTelemetrySession(saved)
        #expect(service.telemetryState.snapshot(for: live.noteID!)?.isActive == true)
        service.endTelemetrySession(live)
    }

    @Test @MainActor func cancellingWaitingSavedNoteDoesNotCancelLiveDecodeOrNextRun() async {
        let service = makeService(deviceID: "phone")
        let note = VoiceNote(title: "Saved", audioFilePath: "saved.m4a")
        service.beginExternalTranscription(noteID: note.id)
        let saved = service.beginTelemetrySession(noteID: note.id)
        let live = service.beginTelemetrySession(noteID: UUID(), activeWorkOnly: true)
        let gate = TranscriptionGate()
        var calls = 0
        service.transcribeImpl = { _, _ in
            calls += 1
            if calls == 1 { await gate.wait() }
            return .noSpeech
        }
        let first = Task { await service.transcribeAudioOutcome(filePath: "live", telemetrySession: live) }
        await gate.waitUntilArmed()
        service.cancelTranscription(for: note)
        #expect(saved.isCancelled)
        #expect(!live.isCancelled)
        await gate.resume()
        let result = await first.value
        if case .noSpeech = result {} else { Issue.record("Live decode was cancelled by a different note") }
        service.endTelemetrySession(saved)
        service.endExternalTranscription(noteID: note.id)
        let next = service.beginTelemetrySession(noteID: note.id)
        let nextResult = await service.transcribeAudioOutcome(filePath: "next", telemetrySession: next)
        if case .noSpeech = nextResult {} else { Issue.record("Previous cancellation leaked into the next run") }
        service.endTelemetrySession(next)
        service.endTelemetrySession(live)
    }

    @Test @MainActor func cancelledLiveChunkPreservesPreviouslyCompletedCoverage() async throws {
        let url = try SegmentedAudioTestSupport.makeSilentCAF(seconds: 40)
        defer { try? FileManager.default.removeItem(at: url) }
        let service = makeService(deviceID: "phone")
        let noteID = UUID()
        let coordinator = IncrementalTranscriptionCoordinator(transcriptionService: service, recordingFileURL: url)
        coordinator.configureTelemetry(noteID: noteID)
        coordinator.resolveVoiceActivityCut = { _, start, _, _ in start + 14 * 16_000 }
        var calls = 0
        service.transcribeImpl = { _, _ in
            calls += 1
            if calls == 2 { service.cancelTranscription() }
            return .noSpeech
        }
        await coordinator.transcribeSegment(upToFrame: 15 * 16_000)
        await coordinator.transcribeSegment(upToFrame: 30 * 16_000)
        #expect(calls == 2)
        #expect(service.telemetryState.snapshot(for: noteID)?.metrics.processedAudioSeconds == 14)
        #expect(coordinator.failedSliceCount == 1)
        coordinator.finishTelemetry()
    }

    @Test @MainActor func successfulTranscriptionPersistsTelemetrySummaryOnNote() async {
        var now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        service.nowProvider = { now }
        service.audioDurationProvider = { _ in 10 }
        service.transcribeImpl = { _, _ in
            now = now.addingTimeInterval(5)
            return "Telemetry result"
        }

        let note = VoiceNote(title: "Telemetry", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: now)

        let didStart = await service.requestTranscription(for: note)

        #expect(didStart == true)
        #expect(note.transcription == "Telemetry result")
        #expect(note.transcriptionTelemetrySampleCount == 1)
        #expect(note.averageTranscriptionSpeedLabel == "2.0× avg")
        #expect(note.transcriptionComputeBadgeLabel == "NPU")
    }

    @Test @MainActor func retranscriptionReplacesEarlierRunsTelemetrySummary() async {
        var now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        service.nowProvider = { now }
        service.audioDurationProvider = { _ in 10 }
        service.transcribeImpl = { _, _ in
            now = now.addingTimeInterval(5)
            return "Fresh result"
        }

        let note = VoiceNote(title: "Telemetry", audioFilePath: "file.m4a", transcription: "Old result")
        note.recordTranscriptionTelemetry(TranscriptionTelemetrySnapshot(
            isActive: false, modelName: "m", computeRoute: TranscriptionComputeRoute(backend: .mlx),
            metrics: TranscriptionTelemetryMetrics(elapsedSeconds: 100, audioDurationSeconds: 10),
            thermalState: .nominal))
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: now)

        _ = await service.requestTranscription(for: note)

        #expect(note.transcription == "Fresh result")
        #expect(note.transcriptionTelemetrySampleCount == 1)
        #expect(note.averageTranscriptionSpeedLabel == "2.0× avg")
        #expect(note.transcriptionComputeBadgeLabel == "NPU")
    }

    @Test @MainActor func blankEngineOutputMarksFailedWithoutRetryAndClearsMetadata() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        var attempts = 0
        service.transcribeImpl = { _, _ in
            attempts += 1
            return "   \n"  // The engine ran but produced nothing usable → a real error
        }

        let note = VoiceNote(title: "Queued", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.lastTranscriptionDuration = 21.7
        note.transcriptionModelIdentifier = "openai_whisper-large-v3-turbo"
        note.queueTranscription(at: now)

        let didStart = await service.requestTranscription(for: note)

        #expect(didStart == true)
        #expect(attempts == 1)  // rejected output would only come back the same
        #expect(note.transcription.isEmpty)
        #expect(note.transcriptionState == .completed)
        #expect(note.transcriptionOutcome == .failed)
        #expect(note.pendingTranscription == false)
        #expect(note.lastTranscriptionDuration == 0)
        #expect(note.transcriptionModelIdentifier == nil)
        // Real diagnostic is kept internally for us to investigate — not shown to the user.
        #expect(note.transcriptionLastErrorMessage == "blank output")
    }

    @Test @MainActor func realErrorRecoversOnAutomaticRetry() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        var attempts = 0
        service.transcribeImpl = { _, _ in
            attempts += 1
            return attempts == 1
                ? .engineError(TranscriptionService.engineFailurePrefix + "transient") : .text("recovered")
        }

        let note = VoiceNote(title: "Queued", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: now)

        let didStart = await service.requestTranscription(for: note)

        #expect(didStart == true)
        #expect(attempts == 2)
        #expect(note.transcription == "recovered")
        #expect(note.transcriptionState == .completed)
        #expect(note.transcriptionOutcome == .transcribed)
        #expect(note.transcriptionLastErrorMessage == nil)
    }

    @Test @MainActor func noSpeechCompletesNoteAsNoSpeechWithoutError() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        service.transcribeImpl = { _, _ in .noSpeech }

        let note = VoiceNote(title: "Queued", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: now)

        let didStart = await service.requestTranscription(for: note)

        #expect(didStart == true)
        #expect(note.transcription.isEmpty)
        #expect(note.transcriptionState == .completed)
        #expect(note.transcriptionOutcome == .noSpeech)
        #expect(note.pendingTranscription == false)
        #expect(note.isTranscribing == false)
        // No speech is a normal outcome, not an error.
        #expect(note.transcriptionLastErrorMessage == nil)
    }

    @Test @MainActor func failedSinglePassRecoveryKeepsPartialTextWithoutSuccessStatus() async {
        let outcomes: [RawTranscription] = [.noSpeech, .engineError("recovery failed")]
        for outcome in outcomes {
            let service = makeService(deviceID: "phone")
            let note = VoiceNote(title: "Partial", audioFilePath: "partial.caf")
            note.transcription = "Previous partial text"
            note.transcriptionOriginDeviceID = "phone"
            note.queueTranscription(at: Date())
            service.transcribeImpl = { _, _ in outcome }
            await service.processPendingTranscriptions(notes: [note])
            #expect(note.transcription == "Previous partial text")
            #expect(note.transcriptionOutcome == .failed)
            #expect(note.transcriptionLastErrorMessage != nil)
        }
    }

    @Test @MainActor func failedImportKeepsAudioUntilExplicitRetrySucceeds() async throws {
        let service = makeService(deviceID: "phone")
        let note = VoiceNote(title: "Import", audioFilePath: "")
        let url = try SegmentedAudioTestSupport.makeSilentCAF(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = service.segmentProgressStore
        _ = try store.importWorkingCopy(from: url, for: note.id)
        service.transcribeImpl = { _, _ in .engineError("failed import") }
        #expect(await service.requestTranscription(for: note))
        #expect(note.transcriptionOutcome == .failed)
        #expect(store.existingWorkingCopyURL(for: note.id) != nil)
        var calls = 0
        service.transcribeImpl = { _, _ in calls += 1; return "Recovered import" }
        let transcriber = SegmentedAudioTestSupport.makeTranscriber(store: store, service: service)
        await transcriber.resumePending(notes: [note])
        #expect(calls == 0)
        // A terminal checkpoint must not let explicit retry skip failed ranges.
        store.save(.init(lastFrame: 32_000, totalFrames: 32_000, accumulatedText: "old failed fragment",
            failedRanges: [.init(startFrame: 0, endFrame: 32_000)], updatedAt: Date()), for: note.id)
        #expect(await service.requestTranscription(for: note))
        #expect(calls == 1)
        #expect(note.transcription == "Recovered import")
        #expect(note.transcriptionOutcome == .transcribed)
        #expect(store.existingWorkingCopyURL(for: note.id) == nil)
        #expect(store.load(for: note.id) == nil)
    }

    @Test @MainActor func modelUnavailableKeepsNoteQueuedWithoutFailure() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        service.transcribeImpl = { _, _ in .modelUnavailable }

        let note = VoiceNote(title: "Queued", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: now)

        let didStart = await service.requestTranscription(for: note)

        #expect(didStart == true)
        // Model not ready yet: not a failure — requeue and wait for it to load.
        #expect(note.transcriptionState == .queued)
        #expect(note.pendingTranscription == true)
        #expect(note.transcriptionOutcome == nil)
        #expect(note.transcriptionLastErrorMessage == nil)
    }


    @Test @MainActor func nonSpeechOnlyTranscriptionCompletesAsBlankAudio() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        service.transcribeImpl = { _, _ in "[BLANK_AUDIO]" }

        let note = VoiceNote(title: "Blank", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.transcription = "[BLANK_AUDIO]"
        note.queueTranscription(at: now)

        let didStart = await service.requestTranscription(for: note)

        #expect(didStart == true)
        #expect(note.transcription == "[BLANK_AUDIO]")
        #expect(note.transcriptionState == .completed)
        #expect(note.pendingTranscription == false)
        #expect(note.isTranscribing == false)
        #expect(note.transcriptionLastErrorMessage == nil)
    }

    @Test @MainActor func staleAttemptDoesNotOverwriteCurrentOwner() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        let gate = TranscriptionGate()
        service.transcribeImpl = { _, _ in
            await gate.wait()
            return "stale result"
        }

        let note = VoiceNote(title: "Claimed", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.claimTranscription(
            ownerDeviceID: "phone",
            attemptID: "attempt-a",
            queuedAt: now,
            leaseExpiresAt: now.addingTimeInterval(300)
        )

        let task = Task {
            await service.processPendingTranscriptions(notes: [note])
        }

        while service.activeNoteID != note.id {
            await Task.yield()
        }
        await gate.waitUntilArmed()

        note.claimTranscription(
            ownerDeviceID: "desktop",
            attemptID: "attempt-b",
            queuedAt: now,
            leaseExpiresAt: now.addingTimeInterval(300)
        )

        await gate.resume()
        await task.value

        #expect(note.transcription.isEmpty)
        #expect(note.transcriptionState == .claimed)
        #expect(note.transcriptionOwnerDeviceID == "desktop")
        #expect(note.transcriptionAttemptID == "attempt-b")
    }

    @Test @MainActor func cancellationPersistsAndClearsOwner() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        let gate = TranscriptionGate()
        service.transcribeImpl = { _, _ in
            await gate.wait()
            return "should not finish"
        }

        let note = VoiceNote(title: "Queued", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: now)

        let task = Task {
            await service.processPendingTranscriptions(notes: [note])
        }

        while service.activeNoteID != note.id {
            await Task.yield()
        }
        await gate.waitUntilArmed()

        service.cancelTranscription(for: note)
        await gate.resume()
        await task.value

        #expect(note.transcriptionStateRaw == "cancelled")
        #expect(note.pendingTranscription == false)
        #expect(note.transcriptionOwnerDeviceID == nil)
        #expect(note.transcriptionAttemptID == nil)
        #expect(note.transcriptionLeaseExpiresAt == nil)
        #expect(note.transcriptionLastErrorMessage == nil)
    }

    @Test @MainActor func queuedNoteAddedDuringActiveProcessingIsDrainedBySameLoop() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        let gate = TranscriptionGate()
        service.transcribeImpl = { filePath, _ in
            if URL(fileURLWithPath: filePath).lastPathComponent == "first.m4a" {
                await gate.wait()
                return "first result"
            }
            return "second result"
        }

        let firstNote = VoiceNote(title: "First", audioFilePath: "first.m4a")
        firstNote.transcriptionOriginDeviceID = "phone"
        firstNote.queueTranscription(at: now)

        let secondNote = VoiceNote(title: "Second", audioFilePath: "second.m4a")
        secondNote.transcriptionOriginDeviceID = "phone"
        secondNote.queueTranscription(at: now)

        let processingTask = Task {
            await service.processPendingTranscriptions(notes: [firstNote])
        }

        while service.activeNoteID != firstNote.id {
            await Task.yield()
        }
        await gate.waitUntilArmed()

        let didStart = await service.requestTranscription(for: secondNote)
        #expect(didStart == true)
        #expect(secondNote.transcriptionState == .claimed)

        await gate.resume()
        await processingTask.value

        #expect(firstNote.transcription == "first result")
        #expect(firstNote.transcriptionState == .completed)
        #expect(secondNote.transcription == "second result")
        #expect(secondNote.transcriptionState == .completed)
    }

    @Test @MainActor func pendingQueueWaitsForExternalOwnerInsteadOfSkippingNote() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        let externalID = UUID()
        service.beginExternalTranscription(noteID: externalID)
        let note = VoiceNote(title: "Queued", audioFilePath: "queued.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: now)
        var calls = 0
        service.transcribeImpl = { _, _ in
            calls += 1
            #expect(service.activeNoteID == note.id)
            return "Queued result"
        }
        var entered = false
        var returned = false
        let processing = Task { @MainActor in
            entered = true
            await service.processPendingTranscriptions(notes: [note])
            returned = true
        }
        while !entered { await Task.yield() }
        await Task.yield()
        #expect(calls == 0)
        #expect(!returned)
        #expect(service.activeNoteID == externalID)
        service.endExternalTranscription(noteID: externalID)
        await processing.value
        #expect(returned)
        #expect(calls == 1)
        #expect(note.transcription == "Queued result")
        #expect(note.transcriptionState == .completed)
    }

    @Test @MainActor func ownedClaimedNoteResumesOnCurrentDevice() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        service.transcribeImpl = { _, _ in "Recovered result" }

        let note = VoiceNote(title: "Claimed", audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.claimTranscription(
            ownerDeviceID: "phone",
            attemptID: "attempt-a",
            queuedAt: now,
            leaseExpiresAt: now.addingTimeInterval(300)
        )

        await service.processPendingTranscriptions(notes: [note])

        #expect(note.transcription == "Recovered result")
        #expect(note.transcriptionState == .completed)
    }

    @Test @MainActor func migrationRequeuesInterruptedLiveRecordingWithPartialTranscript() {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)

        let note = VoiceNote(title: "Interrupted", audioFilePath: "recording.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.transcription = "Partial live transcript"
        note.claimTranscription(
            ownerDeviceID: "phone",
            attemptID: "live-attempt",
            queuedAt: now.addingTimeInterval(-60),
            leaseExpiresAt: now.addingTimeInterval(240)
        )
        note.isTranscribing = true
        note.transcriptionProgress = 0.64

        service.migrateLegacyOwnershipIfNeeded(notes: [note])

        #expect(note.transcription == "Partial live transcript")
        #expect(note.transcriptionState == .queued)
        #expect(note.isTranscribing == false)
        #expect(note.pendingTranscription == true)
        #expect(note.transcriptionProgress == 0.0)
        #expect(note.transcriptionOwnerDeviceID == nil)
        #expect(note.transcriptionAttemptID == nil)
        #expect(note.transcriptionLeaseExpiresAt == nil)
    }

    @Test @MainActor func liveRecordingAndFinalizationAreExcludedFromQueueAndRecovery() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        let note = VoiceNote(title: "Live", audioFilePath: "live.caf")
        note.transcriptionOriginDeviceID = "phone"
        note.claimTranscription(ownerDeviceID: "phone", attemptID: "live",
            queuedAt: now, leaseExpiresAt: now.addingTimeInterval(300))
        note.isTranscribing = true
        service.beginLocalRecording(noteID: note.id)
        var calls = 0
        service.transcribeImpl = { _, _ in calls += 1; return "unexpected" }
        await service.processPendingTranscriptions(notes: [note])
        #expect(calls == 0)
        #expect(note.transcriptionAttemptID == "live")
        #expect(note.isTranscribing)
        #expect(await service.requestTranscription(for: note, force: true) == false)
        service.endLocalRecording(noteID: note.id)
        service.migrateLegacyOwnershipIfNeeded(notes: [note])
        #expect(note.transcriptionState == .queued)
    }

    @Test @MainActor func expiredLiveRecordingLeaseDoesNotExposeQueueActions() async {
        let startedAt = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: startedAt)
        let note = VoiceNote(title: "Live", audioFilePath: "live.caf")
        service.configureNewNote(note, shouldStartImmediately: true)
        note.isTranscribing = true
        note.transcription = "Live transcript"
        service.beginLocalRecording(noteID: note.id)
        let attemptID = note.transcriptionAttemptID
        let expiredAt = startedAt.addingTimeInterval(service.leaseDuration + 60)
        service.nowProvider = { expiredAt }

        #expect(!service.shouldShowPendingState(note))
        #expect(!service.isQueuedForLocalTranscription(note))
        #expect(await service.requestTranscription(for: note, force: true) == false)
        service.cancelTranscription(for: note)

        #expect(note.transcriptionState == .claimed)
        #expect(note.transcriptionAttemptID == attemptID)
        #expect(note.transcriptionOwnerDeviceID == "phone")
        #expect(note.isTranscribing)
        #expect(note.transcription == "Live transcript")

        // Once recording ownership ends, an expired saved-note claim is pending
        // and can be cancelled normally; the guard must not hide real jobs.
        service.endLocalRecording(noteID: note.id)
        #expect(service.shouldShowPendingState(note))
        service.cancelTranscription(for: note)
        #expect(note.transcriptionState == .cancelled)
    }

    @Test @MainActor func cancellingLiveRecordingDoesNotMutateItOrAnotherActiveJob() async {
        let service = makeService(deviceID: "phone")
        let gate = TranscriptionGate()
        service.transcribeImpl = { _, _ in await gate.wait(); return "Saved job completed" }
        let active = VoiceNote(audioFilePath: "saved.m4a")
        service.configureNewNote(active, shouldStartImmediately: false)
        let job = Task { await service.processPendingTranscriptions(notes: [active]) }
        await gate.waitUntilArmed()

        let recording = VoiceNote(audioFilePath: "live.caf")
        service.configureNewNote(recording, shouldStartImmediately: true)
        recording.isTranscribing = true
        service.beginLocalRecording(noteID: recording.id)
        service.cancelTranscription(for: recording)
        #expect(recording.transcriptionState == .claimed)
        #expect(recording.isTranscribing)
        #expect(service.activeNoteID == active.id)

        await gate.resume()
        await job.value
        #expect(active.transcriptionState == .completed)
        #expect(active.transcription == "Saved job completed")
        service.endLocalRecording(noteID: recording.id)
    }

    @Test @MainActor func cancelledImportCanBeExplicitlyResumedFromWorkingCopy() async throws {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)
        let note = VoiceNote(title: "Import", audioFilePath: "")
        let url = try SegmentedAudioTestSupport.makeSilentCAF(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try service.segmentProgressStore.importWorkingCopy(from: url, for: note.id)
        service.beginExternalTranscription(noteID: note.id)
        service.cancelTranscription(for: note)
        service.endExternalTranscription(noteID: note.id)
        #expect(service.isUserPaused(note))
        service.transcribeImpl = { _, _ in "Recovered import" }
        let accepted = await service.requestTranscription(for: note)
        #expect(accepted)
        #expect(!service.isUserPaused(note))
        #expect(note.transcription == "Recovered import")
        #expect(note.transcriptionState == .completed)
        #expect(service.segmentProgressStore.existingWorkingCopyURL(for: note.id) == nil)
    }

    @Test @MainActor func migrationNormalizesLegacyFlags() {
        let now = Date(timeIntervalSince1970: 10_000)
        let service = makeService(deviceID: "phone", now: now)

        let queuedNote = VoiceNote(title: "Legacy queued", audioFilePath: "file.m4a")
        queuedNote.pendingTranscription = true
        queuedNote.isTranscribing = true

        let completedNote = VoiceNote(title: "Legacy complete", audioFilePath: "file.m4a")
        completedNote.transcription = "done"

        service.migrateLegacyOwnershipIfNeeded(notes: [queuedNote, completedNote])

        #expect(queuedNote.transcriptionState == .queued)
        #expect(completedNote.transcriptionState == .completed)
        #expect(queuedNote.pendingTranscription == false)
        #expect(queuedNote.isTranscribing == false)
    }

    @Test @MainActor func serviceOwnsSegmentProgressStore() {
        let service = makeService(deviceID: "d")
        _ = service.segmentProgressStore
    }

    @Test @MainActor func segmentRoutingUsesResolvedAudioDuration() {
        let service = makeService(deviceID: "d")
        #expect(service.shouldSegmentTranscription(audioDuration: 1800))
        #expect(service.shouldSegmentTranscription(audioDuration: 30))
        #expect(!service.shouldSegmentTranscription(audioDuration: 15))
        #expect(!service.shouldSegmentTranscription(audioDuration: 12))
    }

    @Test @MainActor func permanentlyMissingAudioStopsAutomaticRetries() async {
        for duration in [12.0, 1800.0] {
            let service = makeService(deviceID: "local")
            var attempts = 0
            service.prepareAudioFileForReading = { _ in attempts += 1; return nil }
            service.transcribeImpl = { _, _ in attempts += 1; return .audioUnavailable }
            service.isAudioPermanentlyMissing = { _ in true }
            let note = VoiceNote(title: "Missing", audioFilePath: "missing.m4a")
            note.duration = duration
            note.transcription = "Keep existing text"
            note.transcriptionOriginDeviceID = "local"
            note.queueTranscription(at: Date())

            await service.processPendingTranscriptions(notes: [note])
            await service.processPendingTranscriptions(notes: [note])

            #expect(attempts == 1)
            #expect(note.transcriptionState == .completed)
            #expect(note.transcriptionOutcome == .failed)
            #expect(note.transcription == "Keep existing text")
        }
    }

    @Test @MainActor func temporarilyUnavailableAudioStaysQueued() async {
        for duration in [12.0, 1800.0] {
            let service = makeService(deviceID: "local")
            var attempts = 0
            service.prepareAudioFileForReading = { _ in attempts += 1; return nil }
            service.transcribeImpl = { _, _ in attempts += 1; return .audioUnavailable }
            service.isAudioPermanentlyMissing = { _ in false }
            let note = VoiceNote(title: "Downloading", audioFilePath: "cloud.m4a")
            note.duration = duration
            note.transcriptionOriginDeviceID = "local"
            note.queueTranscription(at: Date())

            await service.processPendingTranscriptions(notes: [note])
            #expect(note.transcriptionState == .queued)
            #expect(service.waitReason(for: note) == .waitingForAudio)
            await service.processPendingTranscriptions(notes: [note])
            #expect(note.transcriptionState == .queued)
            #expect(attempts == 2)
        }
    }

    @Test @MainActor func explicitRetryRefreshesExpiredAudioAvailabilityWindow() async {
        for duration in [12.0, 1800.0] {
            for takeOver in [false, true] {
                let now = Date(timeIntervalSince1970: 20_000)
                let service = makeService(deviceID: "local", now: now)
                service.prepareAudioFileForReading = { _ in nil }
                service.transcribeImpl = { _, _ in .audioUnavailable }
                service.isAudioPermanentlyMissing = { _ in false }
                let note = VoiceNote(title: "Retry", audioFilePath: "cloud.m4a")
                note.duration = duration
                note.transcription = "Keep existing text"
                note.transcriptionOriginDeviceID = "local"
                let oldQueueTime = now.addingTimeInterval(-service.audioAvailabilityRetryWindow - 60)
                if takeOver {
                    note.claimTranscription(ownerDeviceID: "remote", attemptID: "previous",
                        queuedAt: oldQueueTime, leaseExpiresAt: now.addingTimeInterval(300))
                } else {
                    note.queueTranscription(at: oldQueueTime)
                    note.completeTranscription()
                }

                let accepted = await service.requestTranscription(for: note, force: !takeOver, takeOver: takeOver)

                #expect(accepted)
                #expect(note.transcriptionState == .queued)
                #expect(note.transcriptionQueuedAt == now)
                #expect(note.transcriptionOutcome != .failed)
                #expect(note.transcription == "Keep existing text")
            }
        }
    }

    @Test @MainActor func unknownCloudAudioStopsRetryingAfterPersistedWindow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let local = root.appendingPathComponent("local")
        let cloud = root.appendingPathComponent("cloud")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = CloudStorageManager(testLocalContainerURL: local,
                                         testCloudContainerURL: cloud, testCloudEnabled: true)
        #expect(!storage.isAudioPermanentlyMissing(at: "recording.m4a"))
        for duration in [12.0, 1800.0] {
            let start = Date(timeIntervalSince1970: 10_000)
            var now = start
            let service = makeService(deviceID: "local", now: start)
            service.nowProvider = { now }
            var attempts = 0
            service.prepareAudioFileForReading = { _ in attempts += 1; return nil }
            service.transcribeImpl = { _, _ in attempts += 1; return .audioUnavailable }
            service.isAudioPermanentlyMissing = { storage.isAudioPermanentlyMissing(at: $0) }
            let note = VoiceNote(title: "Unavailable", audioFilePath: "recording.m4a")
            note.duration = duration
            note.transcription = "Keep existing text"
            note.transcriptionOriginDeviceID = "local"
            note.queueTranscription(at: start)

            await service.processPendingTranscriptions(notes: [note])
            #expect(note.transcriptionState == .queued)
            #expect(note.transcriptionQueuedAt == start)
            now = start.addingTimeInterval(service.audioAvailabilityRetryWindow - 1)
            await service.processPendingTranscriptions(notes: [note])
            #expect(note.transcriptionState == .queued)
            #expect(note.transcriptionQueuedAt == start)
            now = start.addingTimeInterval(service.audioAvailabilityRetryWindow)
            await service.processPendingTranscriptions(notes: [note])
            #expect(note.transcriptionState == .completed)
            #expect(note.transcriptionOutcome == .failed)
            #expect(note.transcriptionLastErrorMessage == "Audio is still unavailable. Automatic retries stopped. Check iCloud and retry.")
            #expect(note.transcription == "Keep existing text")
            await service.processPendingTranscriptions(notes: [note])
            #expect(attempts == 3)

            now = start.addingTimeInterval(service.audioAvailabilityRetryWindow + 60)
            let manualRetryTime = now
            let didRetry = await service.requestTranscription(for: note)
            #expect(didRetry)
            #expect(note.transcriptionState == .queued)
            #expect(note.transcriptionQueuedAt == manualRetryTime)
            #expect(attempts == 4)
            now = manualRetryTime.addingTimeInterval(1)
            await service.processPendingTranscriptions(notes: [note])
            #expect(note.transcriptionState == .queued)
            #expect(note.transcriptionQueuedAt == manualRetryTime)
            #expect(attempts == 5)
        }
    }

    @Test @MainActor func cancellationDuringTelemetryPreparationDoesNotLaunchDecoder() async {
        let service = makeService(deviceID: "phone")
        let gate = TranscriptionGate()
        var reads = 0
        var decodes = 0
        service.audioDurationProvider = { _ in
            reads += 1
            if reads == 1 { await gate.wait() }
            return 12
        }
        service.transcribeImpl = { _, _ in decodes += 1; return "Unwanted decode" }
        let note = VoiceNote(audioFilePath: "audio.m4a", transcription: "Saved text")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: Date())
        let task = Task { await service.processPendingTranscriptions(notes: [note]) }
        await gate.waitUntilArmed()
        service.cancelTranscription(for: note)
        await gate.resume()
        await task.value
        #expect(decodes == 0)
        #expect(note.transcriptionState == .cancelled)
        #expect(note.transcription == "Saved text")
        #expect(!service.isTranscribing)
    }

    @Test @MainActor func cancellationDuringFilePreparationDoesNotRestartDecode() async {
        let service = makeService(deviceID: "phone")
        let gate = TranscriptionGate()
        service.prepareAudioFileForReading = { path in await gate.wait(); return URL(fileURLWithPath: path) }
        var decodes = 0
        service.transcribeImpl = { _, _ in decodes += 1; return "Late result" }
        let note = VoiceNote(audioFilePath: "cloud.m4a", transcription: "Saved text")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: Date())
        let task = Task { await service.processPendingTranscriptions(notes: [note]) }
        await gate.waitUntilArmed()
        service.cancelTranscription(for: note)
        await gate.resume()
        await task.value
        #expect(decodes == 0)
        #expect(note.transcriptionState == .cancelled)
        #expect(note.transcription == "Saved text")
        #expect(service.activeNoteID == nil)
    }

    @Test @MainActor func cancellingQueuedNoteDoesNotCancelActiveDecode() async {
        let service = makeService(deviceID: "phone")
        let gate = TranscriptionGate()
        var decodes = 0
        service.transcribeImpl = { _, _ in decodes += 1; await gate.wait(); return "Active completed" }
        let active = VoiceNote(audioFilePath: "active.m4a")
        let queued = VoiceNote(audioFilePath: "queued.m4a", transcription: "Saved queued text")
        for note in [active, queued] {
            note.transcriptionOriginDeviceID = "phone"
            note.queueTranscription(at: Date())
        }
        let task = Task { await service.processPendingTranscriptions(notes: [active, queued]) }
        await gate.waitUntilArmed()
        service.cancelTranscription(for: queued)
        await gate.resume()
        await task.value
        #expect(decodes == 1)
        #expect(active.transcription == "Active completed")
        #expect(queued.transcription == "Saved queued text")
        #expect(queued.transcriptionState == .cancelled)
    }

    @Test @MainActor func cancelledQueuedNoteSurvivesStoreReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema([VoiceNote.self])
        let configuration = ModelConfiguration(schema: schema,
            url: directory.appendingPathComponent("notes.store"), cloudKitDatabase: .none)
        do {
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let note = VoiceNote(audioFilePath: "file.m4a", transcription: "Previous complete text")
            note.transcriptionOriginDeviceID = "phone"
            note.queueTranscription(at: Date())
            context.insert(note)
            try context.save()
            makeService(deviceID: "phone").cancelTranscription(for: note)
            // The cancellation action must save, even if the app is killed before autosave.
        }
        let reopened = try ModelContainer(for: schema, configurations: [configuration])
        let note = try #require(try ModelContext(reopened).fetch(FetchDescriptor<VoiceNote>()).first)
        let freshService = makeService(deviceID: "phone")
        var calls = 0
        freshService.transcribeImpl = { _, _ in calls += 1; return "Unexpected replacement" }
        await freshService.processPendingTranscriptions(notes: [note])
        #expect(note.transcriptionStateRaw == "cancelled")
        #expect(!note.pendingTranscription)
        #expect(note.transcription == "Previous complete text")
        #expect(calls == 0)
    }

    @Test @MainActor func cancellingActiveNoteStillDrainsOtherQueuedNotes() async {
        let service = makeService(deviceID: "phone")
        let gate = TranscriptionGate()
        var calls = 0
        service.transcribeImpl = { _, _ in
            calls += 1
            if calls == 1 { await gate.wait(); return "Late replacement" }
            return "Second completed"
        }
        let first = VoiceNote(audioFilePath: "first.m4a", transcription: "Original complete text")
        let second = VoiceNote(audioFilePath: "second.m4a")
        for note in [first, second] {
            note.transcriptionOriginDeviceID = "phone"
            note.queueTranscription(at: Date())
        }
        let task = Task { await service.processPendingTranscriptions(notes: [first, second]) }
        await gate.waitUntilArmed()
        service.cancelTranscription(for: first)
        #expect(service.activeNoteID == first.id)
        await gate.resume()
        await task.value
        #expect(first.transcriptionStateRaw == "cancelled")
        #expect(first.transcription == "Original complete text")
        #expect(second.transcription == "Second completed")
        #expect(calls == 2)
    }

    @Test @MainActor func realLongAudioWithUnknownOrStaleDurationIsSegmented() async throws {
        let url = try SegmentedAudioTestSupport.makeSilentCAF(seconds: 35)
        defer { try? FileManager.default.removeItem(at: url) }
        for metadata in [0.0, 12.0] {
            let service = makeService(deviceID: "phone")
            service.prepareAudioFileForReading = { _ in url }
            service.audioDurationProvider = { path in
                await TranscriptionService.estimatedAudioDuration(for: path)
            }
            var calls = 0
            service.transcribeImpl = { path, _ in
                calls += 1
                let duration = await TranscriptionService.estimatedAudioDuration(for: path)
                #expect((duration ?? 100) <= 15)
                return "A complete segment."
            }
            let note = VoiceNote(audioFilePath: url.path)
            note.duration = metadata
            note.transcriptionOriginDeviceID = "phone"
            note.queueTranscription(at: Date())
            await service.processPendingTranscriptions(notes: [note])
            #expect(calls >= 3)
            #expect(abs(note.duration - 35) < 0.01)
            #expect(note.transcriptionState == .completed)
        }
    }

    @Test @MainActor func automaticallyRecoveredSavedJobRequestsBackgroundExecution() async {
        for resumeClaim in [false, true] {
            let service = makeService(deviceID: "phone")
            let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
            service.continuedProcessingDriver = driver
            let note = VoiceNote(audioFilePath: "file.m4a")
            note.transcriptionOriginDeviceID = "phone"
            if resumeClaim {
                note.claimTranscription(ownerDeviceID: "phone", attemptID: "persisted-attempt",
                    queuedAt: Date(), leaseExpiresAt: Date().addingTimeInterval(300))
            } else {
                note.queueTranscription(at: Date())
            }
            let gate = TranscriptionGate()
            var calls = 0
            service.transcribeImpl = { _, _ in calls += 1; await gate.wait(); return "Recovered transcript" }
            let run = Task { await service.processPendingTranscriptions(notes: [note]) }
            await gate.waitUntilArmed()
            #expect(service.ownsSavedTranscription(noteID: note.id))
            #expect(driver.submissions.count == 1)
            #expect(await service.requestTranscription(for: note, force: true) == false)
            #expect(driver.submissions.count == 1)
            #expect(calls == 1)
            service.savedTranscriptionsDidEnterBackground()
            #expect(!service.isPausedForBackground(noteID: note.id))
            await gate.resume()
            await run.value
            #expect(note.transcription == "Recovered transcript")
            #expect(driver.handle.completions == [true])
            #expect(!service.ownsSavedTranscription(noteID: note.id))
        }
    }

    @Test @MainActor func automaticallyRecoveredJobWithoutBackgroundGrantPausesAndResumes() async {
        let service = makeService(deviceID: "phone")
        service.continuedProcessingDriver = nil
        let note = VoiceNote(audioFilePath: "file.m4a", transcription: "Previous text")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: Date())
        let gate = TranscriptionGate()
        var calls = 0
        service.transcribeImpl = { _, _ in
            calls += 1
            if calls == 1 { await gate.wait(); return "Interrupted text" }
            return "Resumed text"
        }
        let run = Task { await service.processPendingTranscriptions(notes: [note]) }
        await gate.waitUntilArmed()
        #expect(service.backgroundStatusByNoteID[note.id] != nil)
        service.savedTranscriptionsDidEnterBackground()
        #expect(service.isPausedForBackground(noteID: note.id))
        await gate.resume()
        await run.value
        #expect(note.transcriptionState == .queued)
        #expect(note.transcription == "Previous text")
        await service.resumeSavedTranscriptionsInForeground()
        #expect(calls == 2)
        #expect(note.transcription == "Resumed text")
        #expect(!service.ownsSavedTranscription(noteID: note.id))
        #expect(service.backgroundStatusByNoteID[note.id] == nil)
    }

    @Test @MainActor func automaticallyRecoveredJobDefersPreparationWhenAlreadyBackgrounded() async {
        let service = makeService(deviceID: "phone")
        let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
        service.continuedProcessingDriver = driver
        let note = VoiceNote(audioFilePath: "file.m4a", transcription: "Previous text")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: Date())
        var preparations = 0
        var calls = 0
        service.prepareAudioFileForReading = { path in
            preparations += 1
            return URL(fileURLWithPath: path)
        }
        service.transcribeImpl = { _, _ in calls += 1; return "Resumed text" }
        service.savedTranscriptionsDidEnterBackground()
        await service.processPendingTranscriptions(notes: [note])
        #expect(preparations == 0)
        #expect(calls == 0)
        #expect(driver.submissions.isEmpty)
        #expect(note.transcriptionState == .queued)
        #expect(service.isPausedForBackground(noteID: note.id))
        #expect(service.ownsSavedTranscription(noteID: note.id))
        await service.resumeSavedTranscriptionsInForeground()
        #expect(preparations == 1)
        #expect(calls == 1)
        #expect(driver.submissions.count == 1)
        #expect(driver.handle.completions == [true])
        #expect(!service.ownsSavedTranscription(noteID: note.id))
    }

    @Test @MainActor func nextRecoveredJobWaitsForForegroundWithoutSubmittingWhileQueued() async {
        let service = makeService(deviceID: "phone")
        let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
        service.continuedProcessingDriver = driver
        let first = VoiceNote(audioFilePath: "first.m4a")
        let second = VoiceNote(audioFilePath: "second.m4a")
        for note in [first, second] {
            note.transcriptionOriginDeviceID = "phone"
            note.queueTranscription(at: Date())
        }
        let gate = TranscriptionGate()
        var calls = 0
        service.transcribeImpl = { _, _ in
            calls += 1
            if calls == 1 { await gate.wait() }
            return "Completed text"
        }
        let run = Task { await service.processPendingTranscriptions(notes: [first, second]) }
        await gate.waitUntilArmed()
        #expect(await service.requestTranscription(for: second, force: true) == false)
        #expect(driver.submissions.count == 1)
        #expect(!service.ownsSavedTranscription(noteID: second.id))
        service.savedTranscriptionsDidEnterBackground()
        await gate.resume()
        await run.value
        #expect(calls == 1)
        #expect(driver.submissions.count == 1)
        #expect(first.transcriptionState == .completed)
        #expect(second.transcriptionState == .queued)
        #expect(service.isPausedForBackground(noteID: second.id))
        await service.resumeSavedTranscriptionsInForeground()
        #expect(calls == 2)
        #expect(driver.submissions.count == 2)
        #expect(second.transcriptionState == .completed)
        #expect(!service.ownsSavedTranscription(noteID: second.id))
    }

    @Test @MainActor func explicitRequestCanAcquireBackgroundGrantForAlreadyRunningSavedJob() async {
        let service = makeService(deviceID: "phone")
        service.continuedProcessingDriver = nil
        let note = VoiceNote(audioFilePath: "file.m4a")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: Date())
        let gate = TranscriptionGate()
        var calls = 0
        service.transcribeImpl = { _, _ in calls += 1; await gate.wait(); return "Recovered text" }
        let run = Task { await service.processPendingTranscriptions(notes: [note]) }
        await gate.waitUntilArmed()
        let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
        service.continuedProcessingDriver = driver
        #expect(await service.requestTranscription(for: note, force: true) == false)
        #expect(driver.submissions.count == 1)
        #expect(calls == 1)
        service.savedTranscriptionsDidEnterBackground()
        #expect(!service.isPausedForBackground(noteID: note.id))
        await gate.resume()
        await run.value
        #expect(driver.handle.completions == [true])
        #expect(!service.ownsSavedTranscription(noteID: note.id))
    }

    @Test @MainActor func cancellingAutomaticallyRecoveredJobReleasesBackgroundOwnership() async {
        let service = makeService(deviceID: "phone")
        let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
        service.continuedProcessingDriver = driver
        let note = VoiceNote(audioFilePath: "file.m4a", transcription: "Previous text")
        note.transcriptionOriginDeviceID = "phone"
        note.queueTranscription(at: Date())
        let gate = TranscriptionGate()
        var calls = 0
        service.transcribeImpl = { _, _ in calls += 1; await gate.wait(); return "Interrupted text" }
        let run = Task { await service.processPendingTranscriptions(notes: [note]) }
        await gate.waitUntilArmed()
        #expect(driver.submissions.count == 1)
        service.cancelTranscription(for: note)
        await gate.resume()
        await run.value
        await service.resumeSavedTranscriptionsInForeground()
        #expect(calls == 1)
        #expect(note.transcriptionState == .cancelled)
        #expect(note.transcription == "Previous text")
        #expect(driver.handle.completions == [false])
        #expect(!service.ownsSavedTranscription(noteID: note.id))
        #expect(service.backgroundStatusByNoteID[note.id] == nil)
    }

    @Test @MainActor func explicitRetranscriptionRequestsBackgroundExecution() async {
        let service = makeService(deviceID: "phone")
        let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
        service.continuedProcessingDriver = driver
        service.transcribeImpl = { _, _ in "New complete transcript" }
        let note = VoiceNote(title: "Saved recording", audioFilePath: "file.m4a")
        note.transcription = "Previous complete transcript"
        note.completeTranscription()

        #expect(await service.requestTranscription(for: note, force: true))
        #expect(driver.submissions.count == 1)
        #expect(driver.handle.completions == [true])
        #expect(note.transcription == "New complete transcript")
    }

    @Test @MainActor func expiredSavedJobWaitsForDecoderExitBeforeForegroundResume() async {
        let service = makeService(deviceID: "phone")
        let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
        service.continuedProcessingDriver = driver
        let gate = TranscriptionGate()
        var calls = 0
        service.transcribeImpl = { _, _ in
            calls += 1
            if calls == 1 { await gate.wait(); return "Interrupted result" }
            return "Complete resumed result"
        }
        let note = VoiceNote(audioFilePath: "file.m4a")
        note.transcription = "Old saved transcript"
        note.completeTranscription()
        let firstRun = Task { await service.requestTranscription(for: note, force: true) }
        await gate.waitUntilArmed()
        service.savedTranscriptionsDidEnterBackground()
        #expect(!service.isPausedForBackground(noteID: note.id))
        driver.handle.expirationHandler?()
        #expect(service.isPausedForBackground(noteID: note.id))
        #expect(note.transcriptionState == .queued)
        #expect(note.transcription == "Old saved transcript")
        await service.processPendingTranscriptions(notes: [note])
        #expect(calls == 1)
        let resume = Task { await service.resumeSavedTranscriptionsInForeground() }
        await Task.yield()
        #expect(calls == 1)
        await gate.resume()
        _ = await firstRun.value
        await resume.value
        #expect(calls == 2)
        #expect(note.transcription == "Complete resumed result")
        #expect(note.transcriptionState == .completed)
        #expect(driver.handle.completions == [false, true])
        #expect(!service.ownsSavedTranscription(noteID: note.id))
    }

    @Test @MainActor func declinedBackgroundJobRunsInForegroundAndPausesOnLock() async {
        let service = makeService(deviceID: "phone")
        service.continuedProcessingDriver = nil
        let gate = TranscriptionGate()
        service.transcribeImpl = { _, _ in await gate.wait(); return "Discard this incomplete run" }
        let note = VoiceNote(audioFilePath: "file.m4a")
        note.transcription = "Old text"
        note.completeTranscription()
        let run = Task { await service.requestTranscription(for: note, force: true) }
        await gate.waitUntilArmed()
        #expect(!service.isPausedForBackground(noteID: note.id))
        #expect(service.backgroundStatusByNoteID[note.id] != nil)
        service.savedTranscriptionsDidEnterBackground()
        #expect(service.isPausedForBackground(noteID: note.id))
        await gate.resume()
        _ = await run.value
        #expect(note.transcription == "Old text")
        #expect(note.transcriptionState == .queued)
        #expect(service.activeNoteID == nil)
    }

    @Test @MainActor func userCancellationNeverAutomaticallyResumesSavedJob() async {
        let service = makeService(deviceID: "phone")
        let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
        service.continuedProcessingDriver = driver
        let gate = TranscriptionGate()
        var calls = 0
        service.transcribeImpl = { _, _ in calls += 1; await gate.wait(); return "Not committed" }
        let note = VoiceNote(audioFilePath: "file.m4a")
        note.transcription = "Old text"
        note.completeTranscription()
        let run = Task { await service.requestTranscription(for: note, force: true) }
        await gate.waitUntilArmed()
        service.cancelTranscription(for: note)
        await gate.resume()
        _ = await run.value
        await service.resumeSavedTranscriptionsInForeground()
        #expect(calls == 1)
        #expect(note.transcriptionState == .cancelled)
        #expect(note.transcription == "Old text")
        #expect(driver.handle.completions == [false])
    }

    @Test(arguments: [false, true]) @MainActor func backgroundExpiryKeepsSegmentCheckpointAndResumesRemainingAudio(automaticRecovery: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = SegmentProgressStore(rootDirectory: root)
        let url = try SegmentedAudioTestSupport.makeSilentCAF(seconds: 35)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: url) }
        let service = TranscriptionService(modelManager: LoadedModelManager(backend: .coreML), segmentProgressStore: store)
        service.requiresBackgroundExecution = true
        service.deviceIDProvider = { "phone" }
        service.prepareAudioFileForReading = { _ in url }
        let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
        service.continuedProcessingDriver = driver
        let gate = TranscriptionGate()
        var calls = 0
        service.transcribeImpl = { _, _ in
            calls += 1
            if calls == 2 { await gate.wait(); return "Interrupted second segment" }
            return calls == 1 ? "Preserved first segment" : "Resumed segment"
        }
        let note = VoiceNote(audioFilePath: url.path)
        note.transcription = "Old complete transcript"
        note.completeTranscription()
        if automaticRecovery {
            note.transcriptionOriginDeviceID = "phone"
            note.queueTranscription(at: Date())
        }
        let run = Task {
            if automaticRecovery {
                await service.processPendingTranscriptions(notes: [note])
            } else {
                _ = await service.requestTranscription(for: note, force: true)
            }
        }
        await gate.waitUntilArmed()
        let checkpoint = try #require(store.load(for: note.id))
        #expect(checkpoint.lastFrame > 0)
        #expect(checkpoint.accumulatedText == "Preserved first segment")
        #expect(await service.requestTranscription(for: note, force: true) == false)
        #expect(store.load(for: note.id)?.lastFrame == checkpoint.lastFrame)
        #expect(driver.submissions.count == 1)
        #expect(driver.handle.progressUpdates.contains { $0 > 0 })
        driver.handle.expirationHandler?()
        await gate.resume()
        _ = await run.value
        #expect(store.load(for: note.id)?.lastFrame == checkpoint.lastFrame)
        #expect(note.transcription == "Old complete transcript")
        if automaticRecovery {
            // A fresh service has no in-memory saved-job ownership after relaunch.
            let relaunchedService = TranscriptionService(modelManager: LoadedModelManager(backend: .coreML), segmentProgressStore: store)
            relaunchedService.requiresBackgroundExecution = true
            relaunchedService.deviceIDProvider = { "phone" }
            relaunchedService.prepareAudioFileForReading = { _ in url }
            relaunchedService.continuedProcessingDriver = driver
            relaunchedService.transcribeImpl = service.transcribeImpl
            await relaunchedService.processPendingTranscriptions(notes: [note])
            #expect(!relaunchedService.ownsSavedTranscription(noteID: note.id))
        } else {
            await service.resumeSavedTranscriptionsInForeground()
        }
        #expect(driver.submissions.count == 2)
        #expect(driver.handle.completions == [false, true])
        #expect(calls > 2)
        #expect(note.transcription.hasPrefix("Preserved first segment"))
        #expect(!note.transcription.contains("Interrupted"))
        #expect(note.transcriptionState == .completed)
        #expect(store.load(for: note.id) == nil)
    }

    @Test @MainActor func gpuSavedJobDoesNotRequestUnsupportedBackgroundExecution() async {
        let service = makeService(deviceID: "phone")
        service.setModelManager(LoadedModelManager(backend: .mlx))
        let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
        service.continuedProcessingDriver = driver
        let gate = TranscriptionGate()
        service.transcribeImpl = { _, _ in await gate.wait(); return "Not completed" }
        let note = VoiceNote(audioFilePath: "file.m4a")
        let run = Task { await service.requestTranscription(for: note) }
        await gate.waitUntilArmed()
        #expect(driver.submissions.isEmpty)
        #expect(service.backgroundStatusByNoteID[note.id]?.contains("GPU") == true)
        service.savedTranscriptionsDidEnterBackground()
        await gate.resume()
        _ = await run.value
        #expect(note.transcriptionState == .queued)
    }

    @Test @MainActor func finishedSavedContinuationRejectsLateLaunchAndReleasesOwnership() {
        let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
        driver.launchesImmediately = false
        var expirations = 0
        var continuation: SavedTranscriptionContinuation? = SavedTranscriptionContinuation(
            driver: driver, title: "Queued", onExpiration: { expirations += 1 })
        weak var weakContinuation = continuation
        #expect(continuation?.isAvailable == true)
        continuation?.finish(success: false)
        continuation = nil
        #expect(weakContinuation == nil)
        #expect(driver.cancelledIdentifiers == ["request-1"])
        driver.launchPending()
        #expect(driver.handle.completions == [false])
        #expect(expirations == 0)
    }

    @Test @MainActor func catalystSavedJobDoesNotPauseOrWarnWhenBackgrounded() async {
        let service = makeService(deviceID: "phone")
        service.requiresBackgroundExecution = false
        service.continuedProcessingDriver = nil
        let gate = TranscriptionGate()
        service.transcribeImpl = { _, _ in await gate.wait(); return "Completed on Mac" }
        let note = VoiceNote(audioFilePath: "file.m4a")
        let run = Task { await service.requestTranscription(for: note) }
        await gate.waitUntilArmed()
        service.savedTranscriptionsDidEnterBackground()
        #expect(service.backgroundStatusByNoteID[note.id] == nil)
        #expect(!service.isPausedForBackground(noteID: note.id))
        await gate.resume()
        _ = await run.value
        #expect(note.transcription == "Completed on Mac")
    }

    @Test @MainActor func repeatedActivationDoesNotReleaseRunningWorkingCopyAssertion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = SegmentProgressStore(rootDirectory: root)
        let source = try SegmentedAudioTestSupport.makeSilentCAF(seconds: 10)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: source) }
        let service = TranscriptionService(modelManager: LoadedModelManager(backend: .coreML), segmentProgressStore: store)
        service.requiresBackgroundExecution = true
        let driver = RecordingSessionTests.FakeContinuedProcessingDriver()
        service.continuedProcessingDriver = driver
        let note = VoiceNote(audioFilePath: "")
        _ = try store.importWorkingCopy(from: source, for: note.id)
        let gate = TranscriptionGate()
        var calls = 0
        service.transcribeImpl = { _, _ in calls += 1; await gate.wait(); return "Completed import retry" }
        let run = Task { await service.requestTranscription(for: note) }
        await gate.waitUntilArmed()
        await service.resumeSavedTranscriptionsInForeground()
        await service.resumeSavedTranscriptionsInForeground()
        #expect(driver.handle.completions.isEmpty)
        #expect(driver.submissions.count == 1)
        #expect(calls == 1)
        await gate.resume()
        _ = await run.value
        #expect(driver.handle.completions == [true])
    }

    @MainActor
    private func makeService(deviceID: String, now: Date = Date()) -> TranscriptionService {
        let service = TranscriptionService()
        let modelManager = LoadedModelManager(backend: .coreML)
        service.setModelManager(modelManager)
        service.deviceIDProvider = { deviceID }
        service.nowProvider = { now }
        service.prepareAudioFileForReading = { URL(fileURLWithPath: $0) }
        service.audioDurationProvider = { _ in 10 }
        service.heartbeatInterval = 3600
        service.requiresBackgroundExecution = true
        return service
    }
}
