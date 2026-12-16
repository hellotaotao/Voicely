//
//  ActiveRecordingView.swift
//  Voicely
//

import SwiftUI

struct ActiveRecordingView: View {
    let note: VoiceNote
    @ObservedObject var audioService: AudioRecordingService
    let languageKey: String
    let style: MainScreenStyle
    var bottomClearance: CGFloat = 108

    @ObservedObject private var serifLoader = SerifFontLoader.shared

    private var isPaused: Bool {
        audioService.isPaused
    }

    private var summary: NoteSpeakerSummary {
        NoteSpeakerSummary.from(note: note)
    }

    private var languageLabel: String {
        SpeechLanguageCopy.shortName(for: languageKey)
    }

    private var recordingTitle: String {
        note.titleWasManuallyEdited ? note.displayTitle : String(localized: "New Recording")
    }

    private var trimmedTranscript: String {
        note.displayTranscription.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let _ = serifLoader.revision
        VStack(alignment: .leading, spacing: 14) {
            statusRow
                .padding(.horizontal, 20)
                .padding(.top, 8)

            switch style {
            case .cards:
                cardsHeader
                    .padding(.horizontal, 20)
                cardsTranscriptContainer
                    .padding(.horizontal, 20)
            case .list:
                listHeaderCard
                    .padding(.horizontal, 20)
                listTranscriptContainer
                    .padding(.horizontal, 20)
            }
        }
        .padding(.bottom, bottomClearance)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(VoicelyTheme.background)
    }

    // MARK: - Shared Status Row

    private var statusRow: some View {
        HStack(spacing: 8) {
            PulsingRecordDot(isPaused: isPaused, size: 9)

            Text(isPaused ? "Paused" : "Currently recording")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isPaused ? VoicelyTheme.warningText : VoicelyTheme.record)

            Spacer(minLength: 8)

            Text(languageLabel)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(VoicelyTheme.textSecondary)
                .lineLimit(1)
        }
    }

    // MARK: - Cards Header & Transcript Card

    private var cardsHeader: some View {
        let headerSummary = summary
        return RecordingClockReader(clock: audioService.clock) { elapsed in
            VStack(alignment: .leading, spacing: 8) {
                Text(recordingTitle)
                    .font(VoicelyTypography.recordingTitle(style: .cards))
                    .foregroundStyle(VoicelyTheme.textPrimary)
                    .lineLimit(2)
                    .accessibilityIdentifier(AccessibilityIdentifiers.Detail.title)

                HStack(spacing: 6) {
                    Text(formatClock(elapsed))
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(VoicelyTheme.textSecondary)

                    if !headerSummary.speakers.isEmpty {
                        Text(verbatim: "·")
                            .font(.system(size: 13))
                            .foregroundStyle(VoicelyTheme.textSecondary)
                        Text(headerSummary.speakers.count == 1
                             ? String(localized: "Heard 1 speaker")
                             : String(localized: "Heard \(headerSummary.speakers.count) speakers"))
                            .font(.system(size: 13))
                            .foregroundStyle(VoicelyTheme.textSecondary)
                    }
                }

                if !headerSummary.speakers.isEmpty {
                    WrappingFlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                        ForEach(headerSummary.speakers) { speaker in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(VoicelyTheme.speakerColor(forOrderIndex: speaker.orderIndex))
                                    .frame(width: 7, height: 7)
                                Text(speaker.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(VoicelyTheme.textPrimary)
                                Text(formatCompactSpeakerDuration(speaker.spokenDuration))
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(VoicelyTheme.textSecondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(VoicelyTheme.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(VoicelyTheme.border, lineWidth: 1))
                        }
                    }
                }
            }
        }
    }

    private var cardsTranscriptContainer: some View {
        bottomGrowingTranscriptScroll(style: .cards) {
            if !summary.turns.isEmpty {
                ForEach(summary.turns) { turn in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            if let speakerName = turn.speakerName, let orderIndex = turn.orderIndex {
                                Text(speakerName)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(VoicelyTheme.speakerColor(forOrderIndex: orderIndex))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            if let startTime = turn.startTime {
                                Text(formatClock(startTime))
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundStyle(VoicelyTheme.textSecondary)
                            }
                        }
                        .frame(width: 44, alignment: .leading)

                        Text(turn.text)
                            .font(VoicelyTypography.recordingTranscriptBody(style: .cards))
                            .lineSpacing(11)
                            .foregroundStyle(VoicelyTheme.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if !trimmedTranscript.isEmpty {
                Text(trimmedTranscript)
                    .font(VoicelyTypography.recordingTranscriptBody(style: .cards))
                    .lineSpacing(11)
                    .foregroundStyle(VoicelyTheme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcriptionBody)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(VoicelyTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(VoicelyTheme.border, lineWidth: 1)
        )
    }

    // MARK: - List Header Card & Full-Bleed Transcript

    private var listHeaderCard: some View {
        let headerSummary = summary
        return RecordingClockReader(clock: audioService.clock) { elapsed in
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(recordingTitle)
                        .font(VoicelyTypography.recordingTitle(style: .list))
                        .foregroundStyle(VoicelyTheme.textPrimary)
                        .lineLimit(2)
                        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.title)

                    Spacer(minLength: 8)

                    Text(formatClock(elapsed))
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(VoicelyTheme.textSecondary)
                }

                if !headerSummary.speakers.isEmpty {
                    SpeakerShareBar(speakers: headerSummary.speakers, height: 6)

                    WrappingFlowLayout(horizontalSpacing: 12, verticalSpacing: 4) {
                        ForEach(headerSummary.speakers) { speaker in
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(VoicelyTheme.speakerColor(forOrderIndex: speaker.orderIndex))
                                    .frame(width: 7, height: 7)
                                Text(speaker.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(VoicelyTheme.textPrimary)
                                Text(formatCompactSpeakerDuration(speaker.spokenDuration))
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(VoicelyTheme.textSecondary)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(VoicelyTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(VoicelyTheme.border, lineWidth: 1)
        )
    }

    private var listTranscriptContainer: some View {
        bottomGrowingTranscriptScroll(style: .list) {
            if !summary.turns.isEmpty {
                ForEach(summary.turns) { turn in
                    HStack(alignment: .top, spacing: 10) {
                        if let orderIndex = turn.orderIndex, let initial = turn.avatarInitial {
                            ZStack {
                                Circle()
                                    .fill(VoicelyTheme.speakerColor(forOrderIndex: orderIndex))
                                Text(initial)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(VoicelyTheme.onColor)
                            }
                            .frame(width: 26, height: 26)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            if turn.speakerName != nil || turn.startTime != nil {
                                HStack(spacing: 6) {
                                    if let speakerName = turn.speakerName, let orderIndex = turn.orderIndex {
                                        Text(speakerName)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(VoicelyTheme.speakerColor(forOrderIndex: orderIndex))
                                    }
                                    if let startTime = turn.startTime {
                                        Text(formatClock(startTime))
                                            .font(.system(size: 12))
                                            .monospacedDigit()
                                            .foregroundStyle(VoicelyTheme.textSecondary)
                                    }
                                }
                            }

                            Text(turn.text)
                                .font(VoicelyTypography.recordingTranscriptBody(style: .list))
                                .lineSpacing(9.6)
                                .foregroundStyle(VoicelyTheme.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            } else if !trimmedTranscript.isEmpty {
                Text(trimmedTranscript)
                    .font(VoicelyTypography.recordingTranscriptBody(style: .list))
                    .lineSpacing(9.6)
                    .foregroundStyle(VoicelyTheme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcriptionBody)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Bottom-Up Scroll with Top Fade

    private func bottomGrowingTranscriptScroll<Content: View>(
        style: MainScreenStyle,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        GeometryReader { geo in
            let fadeFraction = min(0.32, 68.0 / max(geo.size.height, 1))
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: style == .cards ? 16 : 18) {
                        Spacer(minLength: 0)

                        content()

                        PendingTranscriptTailRow(isPaused: isPaused)
                            .id("recording-tail")
                    }
                    .frame(minHeight: geo.size.height, alignment: .bottomLeading)
                }
                .scrollIndicators(.hidden)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: fadeFraction),
                            .init(color: .black, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .onAppear {
                    proxy.scrollTo("recording-tail", anchor: .bottom)
                }
                .onChange(of: note.transcription) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("recording-tail", anchor: .bottom)
                    }
                }
            }
        }
    }

    private func formatClock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

private struct PendingTranscriptTailRow: View {
    let isPaused: Bool
    @State private var shimmerDim = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isPaused {
                Text("Recording paused")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(VoicelyTheme.warningText)
            } else {
                Text("Transcribing what was just said…")
                    .font(.system(size: 13))
                    .foregroundStyle(VoicelyTheme.textSecondary)

                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(VoicelyTheme.track)
                        .frame(maxWidth: 210)
                        .frame(height: 10)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(VoicelyTheme.track)
                        .frame(maxWidth: 135)
                        .frame(height: 10)
                }
                .opacity(shimmerDim ? 0.38 : 0.95)
                .onAppear {
                    shimmerDim = false
                    withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                        shimmerDim = true
                    }
                }
            }
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
