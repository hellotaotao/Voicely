import Testing
@testable import Voicely

/// A recording that stops receiving audio (the microphone went away) is
/// restarted a few times, then ended, instead of looking alive while saving nothing.
struct CaptureStallWatchdogTests {
    /// Observes the same frame position every 0.1 s from `start` to `end`
    /// and returns the actions taken with their times.
    private static func run(
        _ watchdog: inout CaptureStallWatchdog,
        frame: Int64,
        from start: Double,
        to end: Double
    ) -> [(Double, CaptureStallWatchdog.Action)] {
        // Whole tenths, so the times are exact.
        var actions: [(Double, CaptureStallWatchdog.Action)] = []
        for tick in Int((start * 10).rounded())...Int((end * 10).rounded()) {
            let now = Double(tick) / 10
            let action = watchdog.observe(framePosition: frame, now: now)
            if action != .none { actions.append((now, action)) }
        }
        return actions
    }

    @Test func advancingFramesNeverTrigger() {
        var watchdog = CaptureStallWatchdog()
        watchdog.reset(framePosition: 0, now: 0)
        for tick in 1...600 {
            let action = watchdog.observe(framePosition: Int64(tick * 1600), now: Double(tick) / 10)
            #expect(action == .none)
        }
    }

    @Test func aStallRestartsEveryTwoSecondsThenGivesUp() {
        var watchdog = CaptureStallWatchdog()
        watchdog.reset(framePosition: 16000, now: 0)
        let actions = Self.run(&watchdog, frame: 16000, from: 0.1, to: 11.5)
        #expect(actions.map(\.0) == [3.0, 5.0, 7.0, 9.0, 11.0, 11.1, 11.2, 11.3, 11.4, 11.5])
        #expect(actions.prefix(4).allSatisfy { $0.1 == .restart })
        #expect(actions.dropFirst(4).allSatisfy { $0.1 == .giveUp })
    }

    @Test func audioComingBackAfterARestartStartsOver() {
        var watchdog = CaptureStallWatchdog()
        watchdog.reset(framePosition: 0, now: 0)
        _ = Self.run(&watchdog, frame: 0, from: 0.1, to: 9.5)
        // The fourth restart worked: frames advance again.
        #expect(watchdog.observe(framePosition: 1600, now: 9.6) == .none)
        let later = Self.run(&watchdog, frame: 1600, from: 9.7, to: 12.6)
        #expect(later.map(\.0) == [12.6])
        #expect(later.first?.1 == .restart)
    }

    @Test func resetForgetsTimeSpentPaused() {
        var watchdog = CaptureStallWatchdog()
        watchdog.reset(framePosition: 0, now: 0)
        // Paused for a minute: nothing is observed, and resume resets.
        watchdog.reset(framePosition: 0, now: 60)
        #expect(Self.run(&watchdog, frame: 0, from: 60.1, to: 62.9).isEmpty)
        #expect(watchdog.observe(framePosition: 0, now: 63) == .restart)
    }
}
