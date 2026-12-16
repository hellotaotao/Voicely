//
//  NoteRowViews.swift
//  Voicely
//

import SwiftUI

struct VoiceNoteRow: View {
    // Plain values instead of observing TranscriptionService: high-frequency
    // progress publishes then only re-render rows whose inputs changed.
    let note: VoiceNote
    let isLocallyTranscribing: Bool
    let isRemoteTranscribing: Bool
    let isPending: Bool
    let waitReason: TranscriptionWaitReason?
    let localProgress: Float
    let isRecordingPaused: Bool
    var style: MainScreenStyle = .cards
    var isFirstInSection = true
    var isLastInSection = true
    var isSelected = false
    var isBeingDragged = false
    var folderColor: Color? = nil
    /// Trimmed; empty when the library is not being searched.
    var searchQuery = ""

    @ObservedObject private var serifLoader = SerifFontLoader.shared

    private var isAwaitingTranscription: Bool {
        note.isAwaitingTranscription || (isPending && !isLocallyTranscribing && !isRemoteTranscribing)
    }

    private var hasVisibleTranscript: Bool {
        !note.transcription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var recordingPhase: RecordingNotePhase {
        RecordingNotePhase(
            isTranscribing: note.isTranscribing,
            duration: note.duration,
            hasVisibleTranscript: hasVisibleTranscript,
            isOwnedByTranscriptionJob: isLocallyTranscribing || isAwaitingTranscription || isRemoteTranscribing
        )
    }

    private var isLiveUpdatingTranscript: Bool { recordingPhase.isLiveUpdatingTranscript }
    private var isRecordingInProgress: Bool { recordingPhase.isRecording }
    private var isFinalizingTranscription: Bool { recordingPhase.isFinalizing }

    private var speakerSummary: NoteSpeakerSummary {
        NoteSpeakerSummary.from(note: note)
    }

    private var progressPercent: Int {
        Int((max(0, min(1, localProgress)) * 100).rounded())
    }

    private var searchSnippet: AttributedString? {
        guard !searchQuery.isEmpty else { return nil }
        return NoteSearch.snippet(of: note.displayTranscription, matching: searchQuery)
    }

    private var titleText: Text {
        let title = note.displayTitle
        guard !searchQuery.isEmpty else { return Text(title) }
        return Text(NoteSearch.highlighted(title, ranges: NoteSearch.ranges(of: searchQuery, in: title)))
    }

    private var durationText: String? {
        guard !isRecordingInProgress else { return nil }
        return note.knownDuration.map(formatDuration)
    }

    private var timestampString: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(note.timestamp) || calendar.isDateInYesterday(note.timestamp) {
            return note.timestamp.formatted(Date.FormatStyle(date: .omitted, time: .shortened))
        }
        if calendar.isDate(note.timestamp, equalTo: Date(), toGranularity: .year) {
            return note.timestamp.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        }
        return note.timestamp.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened))
    }

    private var queuedMetaLabel: String {
        switch waitReason {
        case .inLine(let position):
            return String(localized: "Queued, #\(position)")
        case .some(let reason):
            return reason.badgeText
        case nil:
            return String(localized: "Queued")
        }
    }

    private var queuedExcerptLabel: String {
        switch waitReason {
        case .inLine, .startingSoon, nil:
            return String(localized: "Will start transcribing when this device is free")
        case .some(let reason):
            return reason.summary
        }
    }

    private var plainPreviewText: String? {
        let trimmed = note.displayTranscription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if isLocallyTranscribing { return nil }
        if isRecordingPaused { return String(localized: "Recording paused. Resume when you are ready.") }
        if isRecordingInProgress { return String(localized: "Transcribing what was just said…") }
        if isFinalizingTranscription { return String(localized: "Finalizing transcription…") }
        if isAwaitingTranscription { return queuedExcerptLabel }
        if isRemoteTranscribing { return String(localized: "Transcribing on another device.") }
        if note.transcriptionOutcome == .noSpeech { return String(localized: "No speech detected.") }
        if note.transcriptionOutcome == .failed { return String(localized: "Couldn't transcribe. Open to try again.") }
        return nil
    }

    var body: some View {
        let _ = serifLoader.revision
        Group {
            switch style {
            case .cards:
                cardBody
            case .list:
                groupedListBody
            }
        }
        // A lifted row fades in place, like a gap the dragged card came out of.
        .opacity(isBeingDragged ? 0.4 : 1)
        .animation(.easeOut(duration: 0.12), value: isSelected)
        .animation(.easeOut(duration: 0.15), value: isBeingDragged)
    }

    // MARK: - Cards style

    private var cardBody: some View {
        let summary = speakerSummary
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let folderColor {
                    Circle()
                        .fill(folderColor)
                        .frame(width: 8, height: 8)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                        .accessibilityHidden(true)
                }

                titleText
                    .font(VoicelyTypography.rowTitle(style: .cards))
                    .foregroundStyle(isSelected ? VoicelyTheme.accent : VoicelyTheme.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if let durationText {
                    Text(durationText)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(VoicelyTheme.textSecondary)
                }
            }

            cardMetadataLine(speakerCount: summary.speakers.count)

            if isLocallyTranscribing {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(VoicelyTheme.track)
                        Capsule()
                            .fill(VoicelyTheme.accent)
                            .frame(width: max(4, geo.size.width * CGFloat(max(0, min(1, localProgress)))))
                    }
                }
                .frame(height: 4)
            } else if !summary.speakers.isEmpty {
                SpeakerShareBar(speakers: summary.speakers, height: 4)
            }

            cardExcerptLine(summary: summary)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isSelected ? VoicelyTheme.accentSoft.opacity(0.45) : VoicelyTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isSelected ? VoicelyTheme.accent.opacity(0.6) : VoicelyTheme.border,
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .overlay {
            if isBeingDragged {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func cardMetadataLine(speakerCount: Int) -> some View {
        HStack(spacing: 6) {
            if isLocallyTranscribing {
                Text("Transcribing \(progressPercent)%")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(VoicelyTheme.accent)
                Text(verbatim: "·")
                    .foregroundStyle(VoicelyTheme.textSecondary)
                Text(timestampString)
                    .font(.system(size: 12))
                    .foregroundStyle(VoicelyTheme.textSecondary)
            } else if isAwaitingTranscription || isPending {
                Text(queuedMetaLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(VoicelyTheme.warningText)
                Text(verbatim: "·")
                    .foregroundStyle(VoicelyTheme.textSecondary)
                Text(timestampString)
                    .font(.system(size: 12))
                    .foregroundStyle(VoicelyTheme.textSecondary)
            } else if isRecordingPaused {
                Text("Paused")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(VoicelyTheme.warningText)
                Text(verbatim: "·")
                    .foregroundStyle(VoicelyTheme.textSecondary)
                Text(timestampString)
                    .font(.system(size: 12))
                    .foregroundStyle(VoicelyTheme.textSecondary)
            } else if isRecordingInProgress {
                Circle()
                    .fill(VoicelyTheme.record)
                    .frame(width: 6, height: 6)
                Text("Recording")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(VoicelyTheme.record)
            } else if isFinalizingTranscription {
                Text("Finalizing")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(VoicelyTheme.accent)
            } else if isRemoteTranscribing {
                Text("Another device")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(VoicelyTheme.textSecondary)
                Text(verbatim: "·")
                    .foregroundStyle(VoicelyTheme.textSecondary)
                Text(timestampString)
                    .font(.system(size: 12))
                    .foregroundStyle(VoicelyTheme.textSecondary)
            } else {
                Text(timestampString)
                    .font(.system(size: 12))
                    .foregroundStyle(VoicelyTheme.textSecondary)
                if speakerCount > 0 {
                    Text(verbatim: "·")
                        .font(.system(size: 12))
                        .foregroundStyle(VoicelyTheme.textSecondary)
                    Text(speakerCountText(speakerCount))
                        .font(.system(size: 12))
                        .foregroundStyle(VoicelyTheme.textSecondary)
                } else if note.transcriptionOutcome == .failed {
                    Text(verbatim: "·")
                        .font(.system(size: 12))
                        .foregroundStyle(VoicelyTheme.textSecondary)
                    Text("Tap to retry")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(VoicelyTheme.warningText)
                } else if note.transcriptionOutcome == .noSpeech {
                    Text(verbatim: "·")
                        .font(.system(size: 12))
                        .foregroundStyle(VoicelyTheme.textSecondary)
                    Text("No speech")
                        .font(.system(size: 12))
                        .foregroundStyle(VoicelyTheme.textSecondary)
                } else if note.transcriptionState == .cancelled {
                    Text(verbatim: "·")
                        .font(.system(size: 12))
                        .foregroundStyle(VoicelyTheme.textSecondary)
                    Text("Cancelled")
                        .font(.system(size: 12))
                        .foregroundStyle(VoicelyTheme.textSecondary)
                }
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private func cardExcerptLine(summary: NoteSpeakerSummary) -> some View {
        if let searchSnippet {
            Text(searchSnippet)
                .font(.system(size: 14))
                .foregroundStyle(VoicelyTheme.textStrong)
                .lineLimit(1)
        } else if isAwaitingTranscription || isPending {
            Text(queuedExcerptLabel)
                .font(.system(size: 14))
                .foregroundStyle(VoicelyTheme.textSecondary)
                .lineLimit(1)
        } else if let speaker = summary.firstExcerptSpeaker, let excerpt = summary.firstExcerptText {
            (Text(verbatim: "\(speaker.name): ")
                .foregroundColor(VoicelyTheme.speakerColor(forOrderIndex: speaker.orderIndex))
                .fontWeight(.medium)
             + Text(verbatim: excerpt)
                .foregroundColor(VoicelyTheme.textStrong))
            .font(.system(size: 14))
            .lineLimit(1)
        } else if let plainPreviewText {
            Text(plainPreviewText)
                .font(.system(size: 14))
                .foregroundStyle(VoicelyTheme.textStrong)
                .lineLimit(1)
        }
    }

    // MARK: - Grouped List style

    private var groupedListBody: some View {
        let summary = speakerSummary
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isFirstInSection ? 18 : 0,
            bottomLeadingRadius: isLastInSection ? 18 : 0,
            bottomTrailingRadius: isLastInSection ? 18 : 0,
            topTrailingRadius: isFirstInSection ? 18 : 0,
            style: .continuous
        )

        return HStack(spacing: 10) {
            listLeadingVisual(summary: summary)
                .frame(width: 48, alignment: .center)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let folderColor {
                        Circle()
                            .fill(folderColor)
                            .frame(width: 7, height: 7)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3.5 }
                            .accessibilityHidden(true)
                    }

                    titleText
                        .font(VoicelyTypography.rowTitle(style: .list))
                        .foregroundStyle(isSelected ? VoicelyTheme.accent : VoicelyTheme.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    if let durationText {
                        Text(durationText)
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(VoicelyTheme.textSecondary)
                    }
                }

                listSubtitleLine(summary: summary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 66, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            shape.fill(isSelected ? VoicelyTheme.accentSoft.opacity(0.45) : VoicelyTheme.surface)
        )
        .overlay(
            GroupedContainerRowBorder(isFirst: isFirstInSection, isLast: isLastInSection, cornerRadius: 18)
                .stroke(VoicelyTheme.border, lineWidth: 1)
        )
        .overlay(alignment: .bottom) {
            if !isLastInSection {
                Rectangle()
                    .fill(VoicelyTheme.border)
                    .frame(height: 1)
                    .padding(.leading, 72)
                    .padding(.trailing, 1)
            }
        }
        .overlay {
            if isBeingDragged {
                shape.strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }
        }
        .contentShape(shape)
    }

    @ViewBuilder
    private func listLeadingVisual(summary: NoteSpeakerSummary) -> some View {
        if isLocallyTranscribing {
            ZStack {
                Circle()
                    .stroke(VoicelyTheme.track, lineWidth: 3)
                Circle()
                    .trim(from: 0, to: CGFloat(max(0.02, min(1, localProgress))))
                    .stroke(VoicelyTheme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(verbatim: "\(progressPercent)")
                    .font(.system(size: 11, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(VoicelyTheme.textPrimary)
            }
            .frame(width: 36, height: 36)
        } else if isAwaitingTranscription || isPending {
            ZStack {
                Circle()
                    .fill(VoicelyTheme.accentSoft)
                    .frame(width: 36, height: 36)
                Image(systemName: "clock")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(VoicelyTheme.accent)
            }
        } else if isRecordingPaused {
            ZStack {
                Circle()
                    .fill(VoicelyTheme.warningText.opacity(0.14))
                    .frame(width: 36, height: 36)
                Image(systemName: "pause.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(VoicelyTheme.warningText)
            }
        } else if isRecordingInProgress {
            ZStack {
                Circle()
                    .fill(VoicelyTheme.record.opacity(0.14))
                    .frame(width: 36, height: 36)
                Circle()
                    .fill(VoicelyTheme.record)
                    .frame(width: 10, height: 10)
            }
        } else {
            SpeakerAvatarStack(speakers: summary.speakers)
        }
    }

    @ViewBuilder
    private func listSubtitleLine(summary: NoteSpeakerSummary) -> some View {
        if let searchSnippet {
            Text(searchSnippet)
                .font(.system(size: 13))
                .foregroundStyle(VoicelyTheme.textSecondary)
                .lineLimit(1)
        } else if isLocallyTranscribing {
            HStack(spacing: 4) {
                Text("Transcribing \(progressPercent)%")
                    .foregroundStyle(VoicelyTheme.accent)
                    .fontWeight(.medium)
                    .monospacedDigit()
                Text(verbatim: "·")
                    .foregroundStyle(VoicelyTheme.textSecondary)
                Text(timestampString)
                    .foregroundStyle(VoicelyTheme.textSecondary)
            }
            .font(.system(size: 13))
            .lineLimit(1)
        } else if isAwaitingTranscription || isPending {
            HStack(spacing: 4) {
                Text(queuedMetaLabel)
                    .foregroundStyle(VoicelyTheme.warningText)
                    .fontWeight(.medium)
                Text(verbatim: "·")
                    .foregroundStyle(VoicelyTheme.textSecondary)
                Text(timestampString)
                    .foregroundStyle(VoicelyTheme.textSecondary)
            }
            .font(.system(size: 13))
            .lineLimit(1)
        } else if isRecordingPaused {
            Text("Paused")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(VoicelyTheme.warningText)
        } else if isRecordingInProgress {
            Text("Recording")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(VoicelyTheme.record)
        } else if isFinalizingTranscription {
            Text("Finalizing")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(VoicelyTheme.accent)
        } else if isRemoteTranscribing {
            HStack(spacing: 4) {
                Text("Another device")
                    .foregroundStyle(VoicelyTheme.textSecondary)
                Text(verbatim: "·")
                    .foregroundStyle(VoicelyTheme.textSecondary)
                Text(timestampString)
                    .foregroundStyle(VoicelyTheme.textSecondary)
            }
            .font(.system(size: 13))
            .lineLimit(1)
        } else {
            HStack(spacing: 4) {
                Text(timestampString)
                    .foregroundStyle(VoicelyTheme.textSecondary)
                if !summary.speakers.isEmpty {
                    Text(verbatim: "·")
                        .foregroundStyle(VoicelyTheme.textSecondary)
                    Text(speakerCountText(summary.speakers.count))
                        .foregroundStyle(VoicelyTheme.textSecondary)
                } else if note.transcriptionOutcome == .failed {
                    Text(verbatim: "·")
                        .foregroundStyle(VoicelyTheme.textSecondary)
                    Text("Tap to retry")
                        .foregroundStyle(VoicelyTheme.warningText)
                } else if note.transcriptionOutcome == .noSpeech {
                    Text(verbatim: "·")
                        .foregroundStyle(VoicelyTheme.textSecondary)
                    Text("No speech")
                        .foregroundStyle(VoicelyTheme.textSecondary)
                }
            }
            .font(.system(size: 13))
            .lineLimit(1)
        }
    }

    private func speakerCountText(_ count: Int) -> String {
        count == 1 ? String(localized: "1 speaker") : String(localized: "\(count) speakers")
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let total = Int(duration.rounded())
        let minutes = total / 60
        let seconds = total % 60
        if minutes > 0 {
            return String(localized: "\(minutes)m \(seconds)s")
        }
        return String(localized: "\(seconds)s")
    }
}

private struct GroupedContainerRowBorder: Shape {
    let isFirst: Bool
    let isLast: Bool
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let inset: CGFloat = 0.5
        let minX = rect.minX + inset
        let maxX = rect.maxX - inset
        let minY = rect.minY + (isFirst ? inset : 0)
        let maxY = rect.maxY - (isLast ? inset : 0)
        let r = min(cornerRadius, (maxX - minX) / 2, (maxY - minY) / 2)

        var path = Path()
        if isFirst && isLast {
            path.addRoundedRect(
                in: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY),
                cornerSize: CGSize(width: r, height: r),
                style: .continuous
            )
            return path
        }

        if isFirst {
            path.move(to: CGPoint(x: minX, y: maxY))
            path.addLine(to: CGPoint(x: minX, y: minY + r))
            path.addQuadCurve(to: CGPoint(x: minX + r, y: minY), control: CGPoint(x: minX, y: minY))
            path.addLine(to: CGPoint(x: maxX - r, y: minY))
            path.addQuadCurve(to: CGPoint(x: maxX, y: minY + r), control: CGPoint(x: maxX, y: minY))
            path.addLine(to: CGPoint(x: maxX, y: maxY))
            return path
        }

        if isLast {
            path.move(to: CGPoint(x: minX, y: minY))
            path.addLine(to: CGPoint(x: minX, y: maxY - r))
            path.addQuadCurve(to: CGPoint(x: minX + r, y: maxY), control: CGPoint(x: minX, y: maxY))
            path.addLine(to: CGPoint(x: maxX - r, y: maxY))
            path.addQuadCurve(to: CGPoint(x: maxX, y: maxY - r), control: CGPoint(x: maxX, y: maxY))
            path.addLine(to: CGPoint(x: maxX, y: minY))
            return path
        }

        path.move(to: CGPoint(x: minX, y: minY))
        path.addLine(to: CGPoint(x: minX, y: maxY))
        path.move(to: CGPoint(x: maxX, y: minY))
        path.addLine(to: CGPoint(x: maxX, y: maxY))
        return path
    }
}
