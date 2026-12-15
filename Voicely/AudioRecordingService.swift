//
//  AudioRecordingService.swift
//  Voicely
//
//  Created by Tao Wang on 1/6/2025.
//

import Accelerate
@preconcurrency import AVFoundation
import Combine
import Foundation
import os
#if canImport(UIKit)
import UIKit
#endif

#if DEBUG
/// A callback duration comparison, not evidence of a hardware audio overload.
struct AudioTapTiming {
    let frameCount: UInt32
    let sampleRate: Double

    func exceedsBufferPeriod(elapsedNanoseconds: UInt64) -> Bool {
        guard frameCount > 0, sampleRate.isFinite, sampleRate > 0 else { return false }
        let periodNanoseconds = Double(frameCount) / sampleRate * 1_000_000_000
        return Double(elapsedNanoseconds) > periodNanoseconds
    }
}
#endif

struct RecordingStopResult {
    let filePath: String?
    let duration: TimeInterval

    private let awaitConversion: (@Sendable () async -> Void)?
    private var resolvePath: (@Sendable () async -> String?)?
    private var cleanup: (@Sendable () async -> Void)?

    init(
        filePath: String?,
        duration: TimeInterval,
        awaitConversion: (@Sendable () async -> Void)? = nil
    ) {
        self.filePath = filePath
        self.duration = duration
        self.awaitConversion = awaitConversion
    }

    /// Starts conversion without transferring ownership of the PCM source.
    /// The caller releases that source only after incremental final-flush finishes.
    static func converting(
        sourceURL: URL,
        destinationURL: URL,
        duration: TimeInterval,
        convert: @escaping @Sendable (URL, URL) async throws -> Void
    ) -> RecordingStopResult {
        let task = Task.detached(priority: .utility) { () -> URL in
            do {
                try await convert(sourceURL, destinationURL)
                let size = try destinationURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0 else { throw CocoaError(.fileWriteUnknown) }
                return destinationURL
            } catch {
                // A failed export can leave an unusable partial destination.
                try? FileManager.default.removeItem(at: destinationURL)
                let fallbackURL = destinationURL.deletingPathExtension().appendingPathExtension("caf")
                do {
                    try FileManager.default.copyItem(at: sourceURL, to: fallbackURL)
                    return fallbackURL
                } catch {
                    // Never discard the only recording, even if durable storage is unavailable.
                    return sourceURL
                }
            }
        }
        var result = RecordingStopResult(
            // Keep the persisted identity portable while export is pending.
            filePath: destinationURL.lastPathComponent,
            duration: duration,
            awaitConversion: { _ = await task.value }
        )
        result.resolvePath = {
            let resolved = await task.value
            return resolved == sourceURL ? resolved.path : resolved.lastPathComponent
        }
        result.cleanup = {
            let resolved = await task.value
            // Preserve the source if conversion and durable fallback both failed.
            guard resolved != sourceURL,
                  FileManager.default.fileExists(atPath: resolved.path) else { return }
            try? FileManager.default.removeItem(at: sourceURL)
        }
        return result
    }

    /// Returns the durable export path, or the retained source if export failed.
    func resolvedFilePath() async -> String? {
        if let resolvePath { return await resolvePath() }
        await awaitConversion?()
        return filePath
    }

    /// Call only after every PCM reader, including final-flush, has finished.
    func cleanupTemporaryAudio() async {
        await cleanup?()
    }

    func awaitConversionIfNeeded(forIncrementalTranscript transcript: String) async {
        guard transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        await awaitConversion?()
    }
}

enum MicrophonePermission: Equatable {
    case undetermined
    case granted
    case denied
}

#if canImport(UIKit)
enum MicrophoneSettings {
    static let deniedExplanation = String(localized: "Voicely needs the microphone to record. Turn it on for Voicely in Settings, then come back and tap record.")

    /// Voicely's page in Settings on iPhone and iPad; the Microphone privacy
    /// pane of System Settings on the Mac, where per-app pages do not exist.
    @MainActor static func open() {
        #if targetEnvironment(macCatalyst)
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        #else
        let url = URL(string: UIApplication.openSettingsURLString)
        #endif
        if let url { UIApplication.shared.open(url) }
    }
}
#endif

/// Notices a recording that looks alive but captures nothing, as when the
/// microphone was unplugged and no notification said so. While capture is
/// running (not paused), frames written to the file must keep advancing.
/// After `stallThreshold` seconds without new frames it asks for a restart,
/// then again every `retryInterval`; once `maxRestarts` restarts have not
/// helped it gives up, and the recording is ended with what it has.
struct CaptureStallWatchdog {
    enum Action: Equatable {
        case none
        case restart
        case giveUp
    }

    var stallThreshold: TimeInterval = 3
    var retryInterval: TimeInterval = 2
    var maxRestarts = 4

    private var lastFramePosition: Int64 = 0
    private var lastAdvance: TimeInterval = 0
    private var lastRestart: TimeInterval?
    private var restarts = 0

    /// Starts watching from now, as when capture starts or resumes.
    mutating func reset(framePosition: Int64, now: TimeInterval) {
        lastFramePosition = framePosition
        lastAdvance = now
        lastRestart = nil
        restarts = 0
    }

    /// `now` must not count time the device slept (system uptime does not),
    /// or a Mac waking from sleep would look stalled for the whole nap.
    mutating func observe(framePosition: Int64, now: TimeInterval) -> Action {
        if framePosition != lastFramePosition {
            reset(framePosition: framePosition, now: now)
            return .none
        }
        guard now - lastAdvance >= stallThreshold else { return .none }
        if let lastRestart, now - lastRestart < retryInterval { return .none }
        guard restarts < maxRestarts else { return .giveUp }
        restarts += 1
        lastRestart = now
        return .restart
    }
}

/// Counts how long a recording has captured nothing but exact digital zeros.
/// A real microphone always picks up some noise, even in a quiet room; exact
/// zeros come from a virtual input (a Mac mini whose only microphone was
/// unplugged falls back to one) or from a broken conversion.
struct SilentInputTracker {
    /// Ten seconds of 16 kHz audio.
    static let thresholdFrames: Int64 = 10 * 16000

    private(set) var silentFrames: Int64 = 0

    var isSilentTooLong: Bool { silentFrames >= Self.thresholdFrames }

    mutating func record(frames: Int64, isDigitalSilence: Bool) {
        silentFrames = isDigitalSilence ? silentFrames + frames : 0
    }

    mutating func reset() {
        silentFrames = 0
    }
}

/// The elapsed time shown while recording, as whole seconds. Kept apart from
/// `AudioRecordingService`: the library and the open note observe the service,
/// and when the 10 Hz duration tick was published there it redrew both ten
/// times a second for a number that changes once a second.
@MainActor
final class RecordingClock: ObservableObject {
    @Published private(set) var wholeSeconds = 0

    var seconds: TimeInterval { TimeInterval(wholeSeconds) }

    func show(_ duration: TimeInterval) {
        let whole = duration.isFinite ? max(0, Int(duration)) : 0
        if whole != wholeSeconds { wholeSeconds = whole }
    }
}

@MainActor
class AudioRecordingService: ObservableObject {

    // MARK: Published state (same public interface as before)

    @Published var isRecording = false
    @Published var isPaused = false
    /// Exact, updated ten times a second; not published. Views show `clock`.
    var recordingDuration: TimeInterval = 0 {
        didSet { clock.show(recordingDuration) }
    }
    let clock = RecordingClock()
    @Published private(set) var microphonePermission: MicrophonePermission = .undetermined
    var hasPermission: Bool { microphonePermission == .granted }
    /// Set when a recording could not start because the user turned the
    /// microphone off; the controls explain how to turn it back on.
    @Published var isShowingMicrophoneDeniedNotice = false
    /// Set when a recording could not start because no microphone is
    /// connected, as on a Mac mini or Mac Studio without one.
    @Published var isShowingNoMicrophoneNotice = false
    /// Names the microphone a recording moved to after its input changed
    /// mid-recording. Cleared a few seconds later.
    @Published private(set) var microphoneSwitchNotice: String?
    /// Set while the recording has captured only exact digital silence for
    /// ten seconds or more; names the input when it is known.
    @Published private(set) var silentInputNotice: String?
    /// True from the moment startRecording begins, including while the
    /// microphone prompt is up, until it returns.
    private var isStartingCapture = false
    @Published private(set) var isPreparingRecordingSession = false
    /// True from the start of a capture until it stops. The shared audio session
    /// is the recorder's then: playback must neither take it over nor deactivate it.
    private(set) static var isCapturing = false

    // MARK: New: exposes PCM file URL and live frame position

    /// URL of the live CAF/PCM temp file being written. Nil when not recording.
    private(set) var currentPCMFileURL: URL?

    /// Approximate number of 16 kHz frames written so far.
    /// Read-safe from any thread; updated under lock from the audio tap thread.
    nonisolated var currentFramePosition: AVAudioFramePosition {
        sharedState.withLock { $0.framePosition }
    }

    /// Latest per-buffer RMS level (raw, unsmoothed). Safe to call from any thread.
    nonisolated func peekAudioLevel() -> Float {
        sharedState.withLock { $0.latestLevel }
    }

    // MARK: Private

    /// Shared state written by the audio tap thread and read by the MainActor UI tick.
    private struct SharedState {
        var framePosition: AVAudioFramePosition = 0
        var latestLevel: Float = 0
        var isWritingSuspended = false
        /// A write to the recording file failed, as on a full disk. Nothing
        /// more is written, and the recording is being ended.
        var writeFailed = false
        var silence = SilentInputTracker()
    }
    private let sharedState = OSAllocatedUnfairLock<SharedState>(initialState: SharedState())

    private var engine: AVAudioEngine?
    /// The format the current engine's tap was installed with.
    private var captureInputFormat: AVAudioFormat?
    /// The input the current engine started on. Read at start: by the time
    /// a change is reported, the route already names the new input.
    private var captureInputName: String?
    private var configurationObserver: NSObjectProtocol?
    private var stallWatchdog = CaptureStallWatchdog()
    private var switchNoticeTask: Task<Void, Never>?

    /// What the speech model takes, and what the recording file holds whatever
    /// the microphone delivers: 16 kHz Float32 mono.
    nonisolated static let recordingFileFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16000,
        channels: 1,
        interleaved: false
    )!

    private enum CaptureStartFailure: Error {
        case noUsableInput
        case unsupportedFormat
        case engineStart(Error)
    }
    private struct AudioWriteTargets: @unchecked Sendable {
        var file: AVAudioFile?
        var converter: AVAudioConverter?
    }
    private let writeTargets = OSAllocatedUnfairLock(initialState: AudioWriteTargets())
    private var recordingTimer: Timer?
    private var pendingM4AURL: URL?
    private var prewarmTask: Task<Void, Never>?
    /// Identifies the current prewarm, which can still be finishing session work
    /// after `startRecording` has taken over.
    private var prewarmToken: UUID?
    private var isRecordingSessionPrewarmed = false

    #if !os(macOS) || targetEnvironment(macCatalyst)
    private var audioSession = AVAudioSession.sharedInstance()
    private var interruptionObserver: NSObjectProtocol?
    #endif

    // MARK: Init

    init() {
        refreshPermission()
        registerForAudioSessionInterruptions()
    }

    deinit {
        prewarmTask?.cancel()
        #if !os(macOS) || targetEnvironment(macCatalyst)
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        #endif
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
    }

    // MARK: Interruptions

    /// iOS forbids restarting input IO from the background, so a recording
    /// cannot reliably survive an interruption (incoming call, another app
    /// grabbing the audio session). Policy: end the recording cleanly and let
    /// the UI layer finalize it, rather than show a phantom "recording" state.
    private func registerForAudioSessionInterruptions() {
        #if !os(macOS) || targetEnvironment(macCatalyst)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: audioSession,
            queue: .main
        ) { [weak self] notification in
            guard AudioInterruptionDecision.shouldEndRecording(userInfo: notification.userInfo) else {
                return
            }
            MainActor.assumeIsolated {
                self?.handleInterruptionThatEndsRecording()
            }
        }
        #endif
    }

    private func handleInterruptionThatEndsRecording() {
        guard isRecording else { return }
        debugLog("⚠️ [AudioRecordingService] Audio session interrupted — ending recording")
        NotificationCenter.default.post(name: .recordingInterruptedBySystem, object: nil)
    }

    // MARK: Write failures

    /// The recording file could not take more audio, as on a full disk. Called
    /// from the audio tap thread; only the first failure of a recording ends
    /// it. Without this the timer froze while the recording looked alive, and
    /// everything said after that point was lost unnoticed.
    nonisolated func reportWriteFailure() {
        let isFirstFailure = sharedState.withLock { state -> Bool in
            guard !state.writeFailed else { return false }
            state.writeFailed = true
            return true
        }
        guard isFirstFailure else { return }
        Task { @MainActor [weak self] in
            self?.handleWriteFailureThatEndsRecording()
        }
    }

    private func handleWriteFailureThatEndsRecording() {
        guard isRecording else { return }
        debugLog("⚠️ [AudioRecordingService] Writing audio failed — ending recording")
        NotificationCenter.default.post(name: .recordingStoppedAfterWriteFailure, object: self)
    }

    // MARK: Permission

    /// Reads the microphone permission without asking. Onboarding asks with an
    /// explanation, and the first recording asks if onboarding was skipped, so
    /// the system prompt never appears unexplained at launch.
    func refreshPermission() {
        #if os(macOS) && !targetEnvironment(macCatalyst)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphonePermission = .granted
        case .notDetermined: microphonePermission = .undetermined
        default: microphonePermission = .denied
        }
        #else
        switch AVAudioApplication.shared.recordPermission {
        case .granted: microphonePermission = .granted
        case .undetermined: microphonePermission = .undetermined
        default: microphonePermission = .denied
        }
        #endif
    }

    /// Shows the system prompt when the user has not decided yet. Returns
    /// whether recording is allowed.
    @discardableResult
    func requestPermission() async -> Bool {
        refreshPermission()
        guard microphonePermission == .undetermined else { return hasPermission }
        #if os(macOS) && !targetEnvironment(macCatalyst)
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        #else
        let allowed = await AVAudioApplication.requestRecordPermission()
        #endif
        microphonePermission = allowed ? .granted : .denied
        return allowed
    }

    // MARK: Recording Session Prewarm

    func prewarmRecordingSessionIfPossible() {
        // UI/unit fixtures do not need a live input route. Simulator audio RPCs can stall launch.
        guard !AppRuntime.isRunningTests else { return }
        // Granting the microphone from inside startRecording triggers a prewarm,
        // whose session changes would land in the middle of the engine start.
        guard !isStartingCapture else { return }
        guard RecordingSessionPrewarmState.shouldStartPrewarm(
            hasPermission: hasPermission,
            isRecording: isRecording,
            isPrewarming: isPreparingRecordingSession,
            isPrewarmed: isRecordingSessionPrewarmed
        ) else {
            return
        }

        isPreparingRecordingSession = true
        prewarmTask?.cancel()
        let token = UUID()
        prewarmToken = token
        prewarmTask = Task { @MainActor [weak self] in
            await Task.yield()
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let self, !Task.isCancelled, self.isPreparingRecordingSession, !self.isStartingCapture else {
                return
            }

            defer {
                if self.prewarmToken == token {
                    self.isPreparingRecordingSession = false
                    self.prewarmTask = nil
                    self.prewarmToken = nil
                }
            }

            do {
                try await AudioSessionActivation.perform { session in
                    try Self.configureForCapture(session)
                    Self.warmInputRoute()
                }
                guard !Task.isCancelled, self.prewarmToken == token else { return }
                self.isRecordingSessionPrewarmed = true
                debugLog("✅ [AudioRecordingService] Recording session prewarmed")
            } catch {
                guard self.prewarmToken == token else { return }
                self.isRecordingSessionPrewarmed = false
                debugLog("⚠️ [AudioRecordingService] Recording session prewarm failed: \(error)")
            }
        }
    }

    // MARK: Start Recording

    /// Starts recording. Returns the M4A filename (last path component) for cross-device compat.
    func startRecording() async -> String? {
        isStartingCapture = true
        Self.isCapturing = true
        defer {
            isStartingCapture = false
            if !isRecording { Self.isCapturing = false }
        }
        guard await requestPermission() else {
            isShowingMicrophoneDeniedNotice = true
            return nil
        }

        prewarmTask?.cancel()
        prewarmTask = nil
        prewarmToken = nil
        isPreparingRecordingSession = false

        do {
            try await AudioSessionActivation.perform { try Self.configureForCapture($0) }
            isRecordingSessionPrewarmed = false
        } catch {
            debugLog("❌ [AudioRecordingService] Audio session setup failed: \(error)")
            return nil
        }
        guard !isRecording else { return nil }

        let m4aURL = CloudStorageManager.shared.generateAudioFilename()
        let pcmURL = Self.makeLivePCMURL()

        pendingM4AURL = m4aURL

        do {
            let file = try AVAudioFile(forWriting: pcmURL, settings: Self.recordingFileFormat.settings)
            writeTargets.withLock { $0.file = file }
        } catch {
            debugLog("❌ [AudioRecordingService] Failed to create PCM file: \(error)")
            return nil
        }

        sharedState.withLock { state in
            state.framePosition = 0
            state.latestLevel = 0
            state.isWritingSuspended = false
            state.writeFailed = false
            state.silence.reset()
        }

        do {
            engine = try startCaptureEngine()
        } catch {
            debugLog("❌ [AudioRecordingService] Capture did not start: \(error)")
            writeTargets.withLock { $0 = AudioWriteTargets() }
            try? FileManager.default.removeItem(at: pcmURL)
            pendingM4AURL = nil
            if case CaptureStartFailure.noUsableInput = error {
                isShowingNoMicrophoneNotice = true
            }
            return nil
        }
        currentPCMFileURL = pcmURL

        isRecording = true
        isPaused = false
        recordingDuration = 0

        startUITimer()
        debugLog("✅ [AudioRecordingService] Recording started → \(m4aURL.lastPathComponent)")
        return m4aURL.lastPathComponent
    }

    // MARK: Stop Recording

    /// Stops recording synchronously (engine stop + UI state update).
    /// Kicks off PCM→M4A conversion in the background.
    /// Returns the M4A filename and recorded duration immediately.
    func stopRecording() -> RecordingStopResult {
        // The engine can be missing: after the microphone went away and no
        // restart has worked yet, the file still holds everything until then.
        guard isRecording else {
            return RecordingStopResult(filePath: nil, duration: 0)
        }

        stopCaptureEngine()
        clearMicrophoneSwitchNotice()
        updateSilentInputNotice(isSilent: false)

        // Wait for any in-flight write before closing the file and starting export.
        writeTargets.withLock { $0 = AudioWriteTargets() }

        stopUITimer()

        isRecording = false
        isPaused = false
        Self.isCapturing = false

        let duration = recordingDuration

        #if !os(macOS) && !targetEnvironment(macCatalyst)
        AudioSessionActivation.enqueue { try $0.setActive(false) }
        #elseif targetEnvironment(macCatalyst)
        AudioSessionActivation.enqueue { try $0.setActive(false, options: .notifyOthersOnDeactivation) }
        #endif
        isRecordingSessionPrewarmed = false

        let result: RecordingStopResult
        if let pcmURL = currentPCMFileURL, let m4aURL = pendingM4AURL {
            result = .converting(
                sourceURL: pcmURL,
                destinationURL: m4aURL,
                duration: duration,
                convert: { @Sendable sourceURL, destinationURL in
                    try await Self.convertCAFToM4A(from: sourceURL, to: destinationURL)
                }
            )
        } else {
            result = RecordingStopResult(filePath: currentPCMFileURL?.path, duration: duration)
        }

        currentPCMFileURL = nil
        pendingM4AURL = nil

        debugLog("✅ [AudioRecordingService] Recording stopped. Duration: \(duration)s")
        return result
    }

    // MARK: Pause / Resume

    func pauseRecording() {
        guard isRecording, !isPaused else { return }
        // Keep the engine (and mic IO) running and only suspend file writes:
        // iOS refuses to restart input IO from the background, so stopping IO
        // here would make resume impossible from the lock screen Live Activity.
        sharedState.withLock { $0.isWritingSuspended = true }
        isPaused = true
        stopUITimer()
        debugLog("⏸ [AudioRecordingService] Paused")
    }

    @discardableResult
    func resumeRecording() -> Bool {
        guard isRecording, isPaused else { return false }
        if engine?.isRunning != true {
            // Capture actually stopped (an interruption, or the microphone
            // changed while paused) and needs a real IO restart, which only works
            // in the foreground. This rare path stays synchronous because
            // lock-screen controls need an immediate answer.
            guard restartCapture() else {
                debugLog("❌ [AudioRecordingService] Resume failed: capture did not restart")
                return false
            }
        }
        sharedState.withLock { $0.isWritingSuspended = false }
        isPaused = false
        startUITimer()
        debugLog("▶️ [AudioRecordingService] Resumed")
        return true
    }

    // MARK: Capture engine

    /// Builds an engine on the current input, points the converter at that
    /// input's format, installs the tap and starts it. The recording file is
    /// left as it is, so a restart keeps writing where the last engine stopped.
    private func startCaptureEngine() throws -> AVAudioEngine {
        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        // A Mac with no microphone attached reports a 0 Hz, 0-channel input,
        // and installing a tap on that raises an exception.
        guard Self.isUsableInput(inputFormat) else {
            debugLog("❌ [AudioRecordingService] No usable audio input: \(inputFormat)")
            throw CaptureStartFailure.noUsableInput
        }

        // Avoid Catalyst's implicit stereo-to-mono conversion for USB microphones.
        // Mix channels explicitly; the converter only changes the sample rate.
        let targetFormat = Self.recordingFileFormat
        guard let monoInputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: inputFormat.sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: monoInputFormat, to: targetFormat) else {
            throw CaptureStartFailure.unsupportedFormat
        }
        writeTargets.withLock { $0.converter = converter }

        #if DEBUG
        // Construct the log on the main actor, never lazily inside the audio tap.
        let tapPerformanceLog = OSLog(subsystem: "com.hellotaotao.Voicely", category: "AudioTapPerformance")
        #endif
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            #if DEBUG
            let measureTap = tapPerformanceLog.signpostsEnabled
            let signpostID = measureTap ? OSSignpostID(log: tapPerformanceLog) : .invalid
            let startedAt = measureTap ? DispatchTime.now().uptimeNanoseconds : 0
            if measureTap {
                os_signpost(.begin, log: tapPerformanceLog, name: "AudioTap", signpostID: signpostID)
            }
            defer {
                if measureTap {
                    let elapsed = DispatchTime.now().uptimeNanoseconds - startedAt
                    os_signpost(.end, log: tapPerformanceLog, name: "AudioTap", signpostID: signpostID)
                    let timing = AudioTapTiming(frameCount: buffer.frameLength, sampleRate: buffer.format.sampleRate)
                    if timing.exceedsBufferPeriod(elapsedNanoseconds: elapsed) {
                        os_signpost(.event, log: tapPerformanceLog, name: "AudioTapExceededBufferPeriod",
                                    signpostID: signpostID, "elapsed_ns=%llu frames=%u sample_rate=%f",
                                    elapsed, buffer.frameLength, buffer.format.sampleRate)
                    }
                }
            }
            #endif
            guard let mono = Self.mixedDownToMono(buffer) else { return }
            self?.processTapBuffer(mono, inputFormat: monoInputFormat, outputFormat: targetFormat)
        }
        newEngine.prepare()

        do {
            try newEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw CaptureStartFailure.engineStart(error)
        }

        captureInputFormat = inputFormat
        captureInputName = Self.currentInputName()
        observeConfigurationChanges(of: newEngine)
        return newEngine
    }

    private func stopCaptureEngine() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        captureInputFormat = nil
        captureInputName = nil
    }

    /// The engine stops itself when its input or output hardware changes: a
    /// microphone unplugged or out of battery, AirPods connected, a different
    /// input picked in System Settings. Nothing was captured after that until
    /// this restart existed.
    private func observeConfigurationChanges(of observedEngine: AVAudioEngine) {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: observedEngine,
            queue: .main
        ) { [weak self, weak observedEngine] _ in
            MainActor.assumeIsolated {
                guard let self, let observedEngine else { return }
                self.handleConfigurationChange(of: observedEngine)
            }
        }
    }

    private func handleConfigurationChange(of changedEngine: AVAudioEngine) {
        guard isRecording, let engine, engine === changedEngine else { return }
        // An output-only change can leave capture running on the same input.
        if engine.isRunning, engine.inputNode.outputFormat(forBus: 0) == captureInputFormat {
            return
        }
        debugLog("⚠️ [AudioRecordingService] Audio hardware changed — restarting capture")
        // If no input is ready yet, the stall watchdog keeps retrying and ends
        // the recording when none comes back.
        restartCapture()
    }

    /// Replaces the engine with one on the current input and keeps writing to
    /// the same file. Returns whether capture is running again.
    @discardableResult
    private func restartCapture() -> Bool {
        guard isRecording else { return false }
        let previousInput = captureInputName
        stopCaptureEngine()
        #if !os(macOS) || targetEnvironment(macCatalyst)
        // A route change can leave the session needing activation again.
        try? Self.configureForCapture(audioSession)
        #endif
        do {
            engine = try startCaptureEngine()
        } catch {
            debugLog("❌ [AudioRecordingService] Capture restart failed: \(error)")
            return false
        }
        // A new input gets its own ten seconds before it is called silent.
        sharedState.withLock { $0.silence.reset() }
        let input = captureInputName
        debugLog("✅ [AudioRecordingService] Capture restarted on \(input ?? "unknown input")")
        if let input, input != previousInput {
            showMicrophoneSwitchNotice(String(localized: "Now recording from \(input)"))
        }
        return true
    }

    private nonisolated static func currentInputName() -> String? {
        #if !os(macOS) || targetEnvironment(macCatalyst)
        let name = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName
        return name?.isEmpty == false ? name : nil
        #else
        return nil
        #endif
    }

    private func showMicrophoneSwitchNotice(_ text: String) {
        switchNoticeTask?.cancel()
        microphoneSwitchNotice = text
        switchNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            self?.microphoneSwitchNotice = nil
        }
    }

    private func clearMicrophoneSwitchNotice() {
        switchNoticeTask?.cancel()
        switchNoticeTask = nil
        microphoneSwitchNotice = nil
    }

    private func updateSilentInputNotice(isSilent: Bool) {
        guard isSilent != (silentInputNotice != nil) else { return }
        if isSilent {
            let input = captureInputName
            debugLog("⚠️ [AudioRecordingService] Only digital silence from \(input ?? "the input") for 10 s")
            silentInputNotice = input.map { String(localized: "No sound from \($0)") }
                ?? String(localized: "No sound from the microphone")
            RecordingStopNotifier.shared.announceSilentInput(named: input)
        } else {
            silentInputNotice = nil
            RecordingStopNotifier.shared.withdrawSilentInputNotice()
        }
    }

    /// True when every sample is exactly zero, which no real microphone produces.
    nonisolated static func isDigitalSilence(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard buffer.frameLength > 0, let data = buffer.floatChannelData?[0] else { return false }
        var peak: Float = 0
        vDSP_maxmgv(data, 1, &peak, vDSP_Length(buffer.frameLength))
        return peak == 0
    }

    private func endRecordingAfterMicrophoneLost() {
        guard isRecording else { return }
        debugLog("⚠️ [AudioRecordingService] No microphone captures audio — ending recording")
        NotificationCenter.default.post(name: .recordingStoppedAfterMicrophoneLost, object: self)
    }

    // MARK: UI timer (single 10 Hz tick)

    private func startUITimer() {
        stopUITimer()
        stallWatchdog.reset(
            framePosition: currentFramePosition,
            now: ProcessInfo.processInfo.systemUptime
        )
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tickUIFromSharedState()
            }
        }
    }

    private func stopUITimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
    }

    // MARK: Private helpers

    private nonisolated static func configureForCapture(_ session: AVAudioSession) throws {
        #if !os(macOS) && !targetEnvironment(macCatalyst)
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        #elseif targetEnvironment(macCatalyst)
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        #endif
    }

    nonisolated static func isUsableInput(_ format: AVAudioFormat) -> Bool {
        format.sampleRate.isFinite && format.sampleRate > 0 && format.channelCount > 0
    }

    private nonisolated static func warmInputRoute() {
        let warmupEngine = AVAudioEngine()
        _ = warmupEngine.inputNode.outputFormat(forBus: 0)
        warmupEngine.prepare()
    }

    /// Called from the real-time audio tap thread. NOT @MainActor.
    private nonisolated func processTapBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        inputFormat: AVAudioFormat,
        outputFormat: AVAudioFormat
    ) {
        writeTargets.withLock { targets in
            guard let file = targets.file, let converter = targets.converter else { return }
            processWritableBuffer(inputBuffer, inputFormat: inputFormat, outputFormat: outputFormat,
                                  file: file, converter: converter)
        }
    }

    private nonisolated func processWritableBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        inputFormat: AVAudioFormat,
        outputFormat: AVAudioFormat,
        file: AVAudioFile,
        converter: AVAudioConverter
    ) {
        guard inputBuffer.frameLength > 0 else { return }
        guard !sharedState.withLock({ $0.isWritingSuspended || $0.writeFailed }) else { return }

        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let outputFrameCapacity = AVAudioFrameCount(
            (Double(inputBuffer.frameLength) * ratio).rounded(.up) + 16
        )
        guard outputFrameCapacity > 0,
              let outputBuffer = AVAudioPCMBuffer(
                  pcmFormat: outputFormat,
                  frameCapacity: outputFrameCapacity
              ) else { return }

        // Block-based convert is required for sample-rate conversion.
        // The simple convert(to:from:) form asserts outputCapacity >= inputLength,
        // which is impossible when downsampling (e.g. 48 kHz → 16 kHz).
        var nsError: NSError?
        var provided = false
        let status = converter.convert(to: outputBuffer, error: &nsError) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        if status == .error || nsError != nil {
            return
        }
        guard outputBuffer.frameLength > 0 else { return }

        let wroteFrames: AVAudioFramePosition
        do {
            try file.write(from: outputBuffer)
            wroteFrames = AVAudioFramePosition(outputBuffer.frameLength)
        } catch {
            // Never crash on the audio thread; what is already in the file is
            // kept, and the recording ends so the loss does not go unnoticed.
            wroteFrames = 0
            reportWriteFailure()
        }

        let rms = computeRMS(outputBuffer)
        let isDigitalSilence = Self.isDigitalSilence(outputBuffer)

        sharedState.withLock { state in
            state.framePosition += wroteFrames
            state.latestLevel = rms
            if wroteFrames > 0 {
                state.silence.record(frames: wroteFrames, isDigitalSilence: isDigitalSilence)
            }
        }
    }

    /// Average Float32 channels before sample-rate conversion. Supports both
    /// planar engine buffers and interleaved input without dropping a channel.
    nonisolated static func mixedDownToMono(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0, buffer.format.channelCount > 0,
              let source = buffer.floatChannelData else { return nil }
        if buffer.format.channelCount == 1, !buffer.format.isInterleaved { return buffer }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
              let destination = mono.floatChannelData?[0] else { return nil }
        let frames = vDSP_Length(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        let stride = vDSP_Stride(buffer.format.isInterleaved ? channels : 1)
        var scale = 1 / Float(channels)
        vDSP_vsmul(source[0], stride, &scale, destination, 1, frames)
        for channel in 1..<channels {
            let input = buffer.format.isInterleaved ? source[0].advanced(by: channel) : source[channel]
            vDSP_vsma(input, stride, &scale, destination, 1, destination, 1, frames)
        }
        mono.frameLength = buffer.frameLength
        return mono
    }

    private nonisolated func computeRMS(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        let count = vDSP_Length(buffer.frameLength)
        guard count > 0 else { return 0 }

        var rms: Float = 0
        vDSP_rmsqv(data, 1, &rms, count)
        return rms
    }

    /// Pull-model UI tick: runs on MainActor at 10 Hz.
    /// Only publishes the duration; the waveform pulls the raw level itself
    /// via peekAudioLevel() at its own render cadence.
    private func tickUIFromSharedState() {
        let (framePosition, writeFailed, isSilent) = sharedState.withLock {
            ($0.framePosition, $0.writeFailed, $0.silence.isSilentTooLong)
        }
        recordingDuration = Double(framePosition) / 16000.0
        if isRecording { updateSilentInputNotice(isSilent: isSilent) }

        // A failed write ends the recording on its own path.
        guard isRecording, !isPaused, !writeFailed else { return }
        switch stallWatchdog.observe(framePosition: framePosition, now: ProcessInfo.processInfo.systemUptime) {
        case .none:
            break
        case .restart:
            debugLog("⚠️ [AudioRecordingService] No audio captured for a while — restarting capture")
            restartCapture()
        case .giveUp:
            endRecordingAfterMicrophoneLost()
        }
    }

    /// Live PCM files are named `<prefix><unixSeconds>_<uuid>.caf`; launch recovery
    /// parses the start time back out of the name.
    nonisolated static let livePCMFilePrefix = "voicely_rec_"

    /// Where live PCM files go. Until stop exports it, the PCM file is the only
    /// copy of the recording, and the system may empty tmp while the app is not
    /// running, so it lives in Application Support, kept out of device backups.
    nonisolated static func liveRecordingDirectory(fileManager: FileManager = .default) -> URL? {
        var directory = AppRuntime.applicationSupportDirectory.appendingPathComponent("LiveRecordings", isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        } catch {
            debugLog("⚠️ [AudioRecordingService] Live recording directory unavailable: \(error)")
            return nil
        }
        return directory
    }

    nonisolated static func makeLivePCMURL(now: Date = Date(), in directory: URL? = liveRecordingDirectory()) -> URL {
        (directory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("\(livePCMFilePrefix)\(Int(now.timeIntervalSince1970))_\(UUID().uuidString).caf")
    }

    // MARK: PCM (CAF) → M4A conversion

    nonisolated static func convertCAFToM4A(from cafURL: URL, to m4aURL: URL) async throws {
        let asset = AVURLAsset(url: cafURL)
        guard let exportSession = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetAppleM4A
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        exportSession.outputURL = m4aURL
        exportSession.outputFileType = .m4a

        await exportSession.export()

        if let error = exportSession.error {
            throw error
        }
    }
}
