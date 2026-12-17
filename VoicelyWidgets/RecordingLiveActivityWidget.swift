//
//  RecordingLiveActivityWidget.swift
//  VoicelyWidgets
//
//  Created by Codex on 5/28/2026.
//

import ActivityKit
import SwiftUI
import WidgetKit

@main
struct VoicelyWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RecordingLiveActivityWidget()
    }
}

/// The recording banner keeps one opaque graphite look in light and dark mode,
/// so it reads on any wallpaper.
private enum ActivityPalette {
    static let background = Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1C / 255)
    static let red = Color(red: 0xE5 / 255, green: 0x60 / 255, blue: 0x5A / 255)
    static let redSoft = Color(red: 0x3A / 255, green: 0x24 / 255, blue: 0x22 / 255)
    static let secondaryText = Color(red: 0xA8 / 255, green: 0xA8 / 255, blue: 0xA8 / 255)
    static let paused = Color(red: 0xD9 / 255, green: 0xA0 / 255, blue: 0x66 / 255)
}

struct RecordingLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            RecordingLiveActivityLockScreenView(context: context)
                .activityBackgroundTint(ActivityPalette.background)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    RecordingActivityRow(context: context, iconDiameter: 40)
                }
            } compactLeading: {
                RecordingStatusDot(state: context.state.recordingState, diameter: 8)
                    .padding(.leading, 4)
            } compactTrailing: {
                ActivityElapsedTimeView(state: context.state)
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ActivityPalette.red)
                    .frame(maxWidth: 64, alignment: .trailing)
            } minimal: {
                RecordingStatusDot(state: context.state.recordingState, diameter: 8)
            }
            .keylineTint(ActivityPalette.red)
        }
    }
}

private struct RecordingLiveActivityLockScreenView: View {
    let context: ActivityViewContext<RecordingActivityAttributes>

    var body: some View {
        RecordingActivityRow(context: context, iconDiameter: 44)
            .padding(14)
            // The tint alone can come out black; the view paints its own graphite.
            .background(ActivityPalette.background)
    }
}

/// Microphone mark, two lines of text, the elapsed time and the pause control,
/// shared by the Lock Screen and the expanded Dynamic Island.
private struct RecordingActivityRow: View {
    let context: ActivityViewContext<RecordingActivityAttributes>
    let iconDiameter: CGFloat

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(ActivityPalette.redSoft)
                Image(systemName: "mic")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(ActivityPalette.red)
            }
            .frame(width: iconDiameter, height: iconDiameter)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    RecordingStatusDot(state: context.state.recordingState, diameter: 7)
                    Text(statusText)
                        .font(.system(size: 13))
                        .foregroundStyle(ActivityPalette.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                Text(titleText)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .invalidatableContent()
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            ActivityElapsedTimeView(state: context.state)
                .font(.system(size: 24, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .multilineTextAlignment(.trailing)
                // A live timer reserves room for its longest reading, which would
                // crowd out the status line; "59:59" fits, an hour or more shrinks.
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: 80, alignment: .trailing)
                .invalidatableContent()

            RecordingPauseButton(state: context.state, diameter: 44)
        }
    }

    /// The recording's title; a scheduled stop takes its place, as before.
    private var titleText: String {
        guard let endDate = context.state.scheduledEndDate,
              context.state.recordingState != .stopping else {
            return context.attributes.title
        }
        return String(localized: "Stops at \(endDate.formatted(date: .omitted, time: .shortened))")
    }

    private var statusText: String {
        switch context.state.recordingState {
        case .recording:
            return String(localized: "Voicely is recording")
        case .paused:
            return String(localized: "Voicely is paused")
        case .stopping:
            return String(localized: "Voicely is stopping")
        }
    }
}

private struct RecordingStatusDot: View {
    let state: RecordingActivityAttributes.RecordingState
    let diameter: CGFloat

    var body: some View {
        Circle()
            .fill(state == .recording ? ActivityPalette.red : ActivityPalette.paused)
            .frame(width: diameter, height: diameter)
    }
}

/// A `Toggle` rather than a `Button`: the system draws a tapped toggle in its
/// new state immediately, before the intent reaches the app and a new
/// Live Activity state comes back (about 0.4 s on device), so the icon flips
/// under the finger.
private struct RecordingPauseButton: View {
    let state: RecordingActivityAttributes.ContentState
    let diameter: CGFloat

    private var isPaused: Bool { state.recordingState == .paused }

    var body: some View {
        Toggle(isOn: isPaused, intent: SetRecordingPausedIntent(paused: !isPaused)) {
            Text(isPaused ? String(localized: "Resume recording") : String(localized: "Pause recording"))
        }
        .toggleStyle(RecordingPauseToggleStyle(diameter: diameter))
    }
}

/// On = paused, so the control offers play; off = recording, so it offers pause.
private struct RecordingPauseToggleStyle: ToggleStyle {
    let diameter: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Image(systemName: configuration.isOn ? "play.fill" : "pause.fill")
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(ActivityPalette.red, in: Circle())
            .contentShape(Circle())
            .accessibilityElement()
            .accessibilityLabel(configuration.isOn ? String(localized: "Resume recording") : String(localized: "Pause recording"))
    }
}

private struct ActivityElapsedTimeView: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        if state.recordingState == .recording {
            Text(timerInterval: state.timerBaseDate...Date.distantFuture, countsDown: false)
                .lineLimit(1)
        } else {
            Text(formatElapsed(state.elapsedDuration))
                .lineLimit(1)
        }
    }

    private func formatElapsed(_ duration: TimeInterval) -> String {
        let totalSeconds = max(0, Int(duration.rounded()))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }

        return String(format: "%d:%02d", minutes, seconds)
    }
}
