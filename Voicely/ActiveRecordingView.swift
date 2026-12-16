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
    var onBack: (() -> Void)? = nil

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

    private var recordingStartedAt: Text {
        let time = Text(note.timestamp, format: .dateTime.hour().minute())
        if Calendar.current.isDateInToday(note.timestamp) {
            return Text("Today") + Text(verbatim: " ") + time
        }
        return Text(note.timestamp, format: .dateTime.month(.abbreviated).day().hour().minute())
    }

    var body: some View {
        let _ = serifLoader.revision
        VStack(alignment: .leading, spacing: style == .cards ? 12 : 10) {
            statusRow
                .padding(.horizontal, 20)
                .padding(.top, onBack == nil ? 8 : 2)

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
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(VoicelyTheme.textPrimary)
                        .frame(width: 28, height: 40, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
            }
            RecordingStatusLabel(isPaused: isPaused)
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
        return VStack(alignment: .leading, spacing: 8) {
            Text(recordingTitle)
                .font(VoicelyTypography.recordingTitle(style: .cards))
                .foregroundStyle(VoicelyTheme.textPrimary)
                .lineLimit(2)
                .accessibilityIdentifier(AccessibilityIdentifiers.Detail.title)

            HStack(spacing: 6) {
                recordingStartedAt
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
                        .frame(width: 40, alignment: .leading)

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
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(VoicelyTheme.border, lineWidth: 1)
                }
                .mask {
                    GeometryReader { geo in
                        topFade(height: geo.size.height)
                    }
                }
        )
    }

    // MARK: - List Header Card & Full-Bleed Transcript

    private var listHeaderCard: some View {
        let headerSummary = summary
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(recordingTitle)
                    .font(VoicelyTypography.recordingTitle(style: .list))
                    .foregroundStyle(VoicelyTheme.textPrimary)
                    .lineLimit(2)
                    .accessibilityIdentifier(AccessibilityIdentifiers.Detail.title)

                Spacer(minLength: 8)

                recordingStartedAt
                    .font(.system(size: 12, weight: .medium))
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
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(VoicelyTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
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
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: style == .cards ? 16 : 18) {
                        Spacer(minLength: 0)

                        content()

                        PendingTranscriptTailRow(style: style, isPaused: isPaused)
                            .id("recording-tail")
                    }
                    .frame(minHeight: geo.size.height, alignment: .bottomLeading)
                }
                .scrollIndicators(.hidden)
                .mask(topFade(height: geo.size.height))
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

    private func topFade(height: CGFloat) -> LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: min(0.32, 68 / max(height, 1))),
                .init(color: .black, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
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

struct RecordingStatusLabel: View {
    let isPaused: Bool

    var body: some View {
        HStack(spacing: 8) {
            PulsingRecordDot(isPaused: isPaused, size: 9)
            Text(isPaused ? "Paused" : "Currently recording")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isPaused ? VoicelyTheme.warningText : VoicelyTheme.record)
                .lineLimit(1)
        }
    }
}

private struct PendingTranscriptTailRow: View {
    let style: MainScreenStyle
    let isPaused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shimmerDim = false

    var body: some View {
        HStack(spacing: 8) {
            if isPaused {
                Text("Recording paused")
                    .foregroundStyle(VoicelyTheme.warningText)
            } else {
                placeholders
                    .accessibilityHidden(true)
                    .opacity(shimmerDim ? 0.44 : 0.95)
                    .onAppear {
                        shimmerDim = false
                        guard !reduceMotion else { return }
                        withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                            shimmerDim = true
                        }
                    }
                Text("Transcribing what was just said…")
                    .foregroundStyle(VoicelyTheme.textSecondary)
                    .layoutPriority(1)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.leading, style == .cards ? 52 : 0)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var placeholders: some View {
        HStack(spacing: 8) {
            if style == .list {
                Circle()
                    .frame(width: 26, height: 26)
                Capsule()
                    .frame(maxWidth: 94)
                    .frame(height: 7)
            } else {
                Capsule()
                    .frame(maxWidth: 72)
                    .frame(height: 7)
                Capsule()
                    .frame(maxWidth: 40)
                    .frame(height: 7)
            }
        }
        .foregroundStyle(VoicelyTheme.track)
    }
}
