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
    let isRemoteStalled: Bool
    let isPending: Bool
    let waitReason: TranscriptionWaitReason?
    let localProgress: Float
    let isRecordingPaused: Bool
    var style: MainScreenStyle = .cards
    var isFirstInSection = true
    var isLastInSection = true
    var isSelected = false
    var isBeingDragged = false
    var folderName: String? = nil
    /// Trimmed; empty when the library is not being searched.
    var searchQuery = ""
    var compact = false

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
        return note.knownDuration.map(NoteRowDuration.display)
    }

    private var timestampString: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(note.timestamp) || calendar.isDateInYesterday(note.timestamp) {
            return note.timestamp.formatted(Date.FormatStyle(date: .omitted, time: .shortened))
        }
        if NoteDateGrouping.bucket(for: note.timestamp, style: style, calendar: calendar) == .thisWeek {
            return note.timestamp.formatted(.dateTime.weekday(.abbreviated).hour().minute())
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
        if !trimmed.isEmpty {
            guard compact else { return trimmed }
            let preview = VoiceNoteAutoTitle.preview(after: note.displayTitle, in: trimmed, manual: note.titleWasManuallyEdited)
            return preview.isEmpty ? nil : preview
        }
        if isLocallyTranscribing { return nil }
        if isRecordingPaused { return String(localized: "Recording paused. Resume when you are ready.") }
        if isRecordingInProgress { return String(localized: "Transcribing what was just said…") }
        if isFinalizingTranscription { return String(localized: "Finalizing transcription…") }
        if isAwaitingTranscription { return queuedExcerptLabel }
        if isRemoteStalled { return String(localized: "Transcription stopped on another device") }
        if isRemoteTranscribing { return String(localized: "Transcribing on another device.") }
        if note.transcriptionOutcome == .noSpeech { return String(localized: "No speech detected.") }
        if note.transcriptionOutcome == .failed { return String(localized: "Couldn't transcribe. Open to try again.") }
        return nil
    }

    var body: some View {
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

    private var isFailed: Bool {
        note.transcriptionOutcome == .failed && !hasVisibleTranscript
    }

    /// Failed, but with text: the row would otherwise look finished.
    private var mayBeIncomplete: Bool {
        note.transcriptionOutcome == .failed && hasVisibleTranscript
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                titleText
                    .font(VoicelyTypography.rowTitle(style: .cards, compact: compact))
                    .foregroundStyle(VoicelyTheme.textPrimary)
                    .lineLimit(1)

                if !compact { Spacer(minLength: 8) }

                if !compact, let durationText {
                    Text(durationText)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(VoicelyTheme.textSecondary)
                }
            }

            HStack(spacing: 6) {
                cardMetadataLine
                if compact, let duration = note.knownDuration, !isRecordingInProgress {
                    Spacer(minLength: 0)
                    RecordingDurationTag(duration: duration)
                }
            }
            .padding(.top, compact ? 4 : 3)

            if isLocallyTranscribing {
                cardTranscriptionProgress
                    .padding(.top, 12)
                if searchSnippet != nil {
                    cardExcerptLine
                        .padding(.top, 8)
                }
            } else {
                cardExcerptLine
                    .padding(.top, compact ? 5 : 8)
            }
        }
        .padding(.vertical, compact ? 13 : 14)
        .padding(.horizontal, compact ? 15 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isSelected ? VoicelyTheme.accentSoft : VoicelyTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isSelected ? VoicelyTheme.accent : VoicelyTheme.border,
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

    private var cardTranscriptionProgress: some View {
        HStack(spacing: 10) {
            GeometryReader { geo in
                Capsule()
                    .fill(VoicelyTheme.track)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(VoicelyTheme.accent)
                            .frame(width: geo.size.width * CGFloat(progressPercent) / 100)
                    }
            }
            .frame(height: 4)
            .accessibilityHidden(true)

            Text("Transcribing \(progressPercent)%")
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(VoicelyTheme.accent)
                .lineLimit(1)
        }
    }

    private func folderMetadata(_ fontSize: CGFloat) -> some View {
        Group {
            if let folderName {
                Text(verbatim: "·")
                Text(folderName)
            }
        }
        .font(.system(size: fontSize))
        .foregroundStyle(VoicelyTheme.textSecondary)
    }

    @ViewBuilder
    private var cardMetadataLine: some View {
        HStack(spacing: 6) {
            if isLocallyTranscribing {
                Text(timestampString)
                    .font(.system(size: 12))
                    .foregroundStyle(VoicelyTheme.textSecondary)
                folderMetadata(12)
            } else if isAwaitingTranscription || isPending {
                Group {
                    Text(timestampString)
                    Text(verbatim: "·")
                    Text(queuedMetaLabel)
                }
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
                if isFailed {
                    // The excerpt line says it failed.
                } else if mayBeIncomplete {
                    Text(verbatim: "·")
                        .font(.system(size: 12))
                        .foregroundStyle(VoicelyTheme.textSecondary)
                    Text("May be incomplete")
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
                if !mayBeIncomplete {
                    folderMetadata(12)
                }
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private var cardExcerptLine: some View {
        if let searchSnippet {
            Text(searchSnippet)
                .font(.system(size: 14))
                .foregroundStyle(VoicelyTheme.textStrong)
                .lineLimit(1)
        } else if isAwaitingTranscription || isPending {
            Text(queuedExcerptLabel)
                .font(.system(size: 14))
                .foregroundStyle(VoicelyTheme.warningText)
                .lineLimit(1)
        } else if isFailed {
            HStack(spacing: 6) {
                FailedStatusMark(size: 18, glyphSize: 10)
                Text("Transcription Failed")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(VoicelyTheme.record)
                    .lineLimit(1)
            }
        } else if let plainPreviewText {
            Text(plainPreviewText)
                .font(.system(size: 14))
                .foregroundStyle(compact ? VoicelyTheme.textPrimary.opacity(0.74) : VoicelyTheme.textStrong)
                .lineLimit(1)
        }
    }

    // MARK: - Grouped List style

    private var groupedListBody: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isFirstInSection ? 18 : 0,
            bottomLeadingRadius: isLastInSection ? 18 : 0,
            bottomTrailingRadius: isLastInSection ? 18 : 0,
            topTrailingRadius: isFirstInSection ? 18 : 0,
            style: .continuous
        )

        return HStack(spacing: 12) {
            listLeadingVisual
                .frame(width: 48, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    titleText
                        .font(VoicelyTypography.rowTitle(style: .list))
                        .foregroundStyle(isSelected ? VoicelyTheme.accent : VoicelyTheme.textPrimary)
                        .lineLimit(1)

                    if !compact { Spacer(minLength: 6) }

                    if !compact, let durationText {
                        Text(durationText)
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(VoicelyTheme.textSecondary)
                    }
                }

                HStack(spacing: 5) {
                    listSubtitleLine
                    if compact, let duration = note.knownDuration, !isRecordingInProgress {
                        Spacer(minLength: 0)
                        RecordingDurationTag(duration: duration)
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .padding(.horizontal, 14)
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
                    // The divider starts at the text, not under the status column.
                    .padding(.leading, 14 + 48 + 12)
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
    private var listLeadingVisual: some View {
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
                    .foregroundStyle(VoicelyTheme.accent)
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
        } else if isFailed {
            FailedStatusMark(size: 36, glyphSize: 15)
                .accessibilityLabel("Transcription Failed")
        } else {
            ZStack {
                Circle()
                    .fill(VoicelyTheme.accentSoft)
                    .frame(width: 36, height: 36)
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(VoicelyTheme.accent)
            }
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var listSubtitleLine: some View {
        if let searchSnippet {
            Text(searchSnippet)
                .font(.system(size: 13))
                .foregroundStyle(VoicelyTheme.textSecondary)
                .lineLimit(1)
        } else if isLocallyTranscribing || isAwaitingTranscription || isPending {
            HStack(spacing: 4) {
                Text(timestampString)
                    .foregroundStyle(VoicelyTheme.textSecondary)
                Text(verbatim: "·")
                    .foregroundStyle(VoicelyTheme.textSecondary)
                if isLocallyTranscribing {
                    Text("Transcribing")
                        .foregroundStyle(VoicelyTheme.accent)
                        .fontWeight(.medium)
                } else {
                    Text(queuedMetaLabel)
                        .foregroundStyle(VoicelyTheme.warningText)
                        .fontWeight(.medium)
                }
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
                    .foregroundStyle(isFailed ? VoicelyTheme.record : VoicelyTheme.textSecondary)
                if isFailed {
                    Text(verbatim: "·")
                        .foregroundStyle(VoicelyTheme.record)
                    Text("Transcription Failed")
                        .foregroundStyle(VoicelyTheme.record)
                } else if mayBeIncomplete {
                    Text(verbatim: "·")
                        .foregroundStyle(VoicelyTheme.textSecondary)
                    Text("May be incomplete")
                        .foregroundStyle(VoicelyTheme.warningText)
                        .fontWeight(.medium)
                } else if note.transcriptionOutcome == .noSpeech {
                    Text(verbatim: "·")
                        .foregroundStyle(VoicelyTheme.textSecondary)
                    Text("No speech")
                        .foregroundStyle(VoicelyTheme.textSecondary)
                }
                if !isFailed && !mayBeIncomplete {
                    folderMetadata(13)
                }
            }
            .font(.system(size: 13))
            .lineLimit(1)
        }
    }

}

/// A light red disc with a red exclamation mark: a recording whose transcription failed.
struct FailedStatusMark: View {
    let size: CGFloat
    let glyphSize: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(VoicelyTheme.failSoft)
            Image(systemName: "exclamationmark")
                .font(.system(size: glyphSize, weight: .bold))
                .foregroundStyle(VoicelyTheme.record)
        }
        .frame(width: size, height: size)
    }
}

struct RecordingDurationTag: View {
    let duration: TimeInterval
    var fontSize: CGFloat = 13

    var body: some View {
        Text(NoteRowDuration.compact(duration))
            .font(.system(size: fontSize, weight: .semibold).monospacedDigit())
            .foregroundStyle(VoicelyTheme.textPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            .fixedSize()
    }
}

enum NoteRowDuration {
    static func compact(_ duration: TimeInterval) -> String {
        let value = display(duration)
        return value.count == 4 ? "0" + value : value
    }

    static func display(_ duration: TimeInterval) -> String {
        let seconds = Int(duration.rounded())
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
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
