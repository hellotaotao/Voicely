//
//  ActiveRecordingView.swift
//  Voicely
//

import SwiftUI

/// The live page shares its header, transcript rendering and column width
/// with the saved note. Only the recording status stays above the scroll view.
struct ActiveRecordingView<Header: View>: View {
    let note: VoiceNote
    let isPaused: Bool
    let languageKey: String
    let compact: Bool
    let typography: TranscriptTypography
    let presentation: SpeakerTranscriptPresentation?
    let speakers: [NoteSpeakerSummary.Entry]
    let bottomClearance: CGFloat
    let onBack: (() -> Void)?
    @ViewBuilder let header: () -> Header

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var following = LiveTranscriptFollowing()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            statusRow
                .padding(.horizontal, compact ? 16 : VoiceNoteDetailView.wideSidePadding)
                .frame(minHeight: compact ? 44 : 60)

            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 16 : 18) {
                    header()
                    if compact {
                        SurfaceCard(padding: 0) {
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: 12) {
                                    Text("Transcription")
                                        .font(.headline)
                                        .layoutPriority(1)
                                    if showsInlineSpeakers {
                                        speakerDurations
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                Divider().opacity(0.5)
                                transcript.padding(16)
                            }
                        }
                        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.transcriptionCard)
                    } else {
                        transcript
                    }
                }
                .frame(maxWidth: compact ? .infinity : VoiceNoteDetailView.wideColumnWidth, alignment: .leading)
                .padding(.horizontal, compact ? 16 : VoiceNoteDetailView.wideSidePadding)
                .padding(.vertical, compact ? 16 : 0)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollPosition($position)
            .onScrollGeometryChange(for: LiveTranscriptFollowing.Geometry.self) { geometry in
                LiveTranscriptFollowing.Geometry(
                    contentHeight: geometry.contentSize.height,
                    viewportSize: geometry.containerSize,
                    visibleBottom: geometry.visibleRect.maxY
                )
            } action: { old, new in
                // Speaker labels and line wrapping may settle after the text arrives.
                // Follow the laid-out content rather than an earlier string update.
                guard following.update(from: old, to: new) else { return }
                let animate = old.contentHeight > 0 && new.contentHeight > old.contentHeight && !reduceMotion
                withAnimation(animate ? .easeOut(duration: 0.2) : nil) {
                    position.scrollTo(edge: .bottom)
                }
            }
        }
        .padding(.bottom, bottomClearance)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(compact ? VoicelyTheme.groupedBackground : VoicelyTheme.surface)
    }

    private var showsInlineSpeakers: Bool {
        compact && !dynamicTypeSize.isAccessibilitySize && !speakers.isEmpty
    }

    private var speakerDurations: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 16) {
                ForEach(speakers) { speaker in
                    HStack(spacing: 5) {
                        Circle()
                            .fill(VoicelyTheme.speakerColor(forOrderIndex: speaker.orderIndex))
                            .frame(width: 7, height: 7)
                        Text(speaker.name)
                        Text(formatCompactSpeakerDuration(speaker.spokenDuration))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption.weight(.medium))
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var transcript: some View {
        // The speaker text view already has a bottom inset for selection.
        VStack(alignment: .leading, spacing: showsInlineSpeakers ? 0 : 12) {
            if !speakers.isEmpty && !showsInlineSpeakers {
                speakerDurations
            }

            if let presentation {
                TappableTranscriptView(
                    text: note.displayTranscription, spans: [], speakerPresentation: presentation,
                    onSeek: nil, typography: typography
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if !note.transcription.isEmpty {
                SavedTranscriptText(text: note.displayTranscription)
                    .equatable()
            }

            PendingTranscriptTailRow(isPaused: isPaused)
        }
    }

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

            Text(SpeechLanguageCopy.shortName(for: languageKey))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(VoicelyTheme.textSecondary)
                .lineLimit(1)
        }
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
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var placeholders: some View {
        HStack(spacing: 8) {
            Capsule()
                .frame(maxWidth: 72)
                .frame(height: 7)
            Capsule()
                .frame(maxWidth: 40)
                .frame(height: 7)
        }
        .foregroundStyle(VoicelyTheme.track)
    }
}
