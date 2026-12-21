import SwiftUI

/// Only the cut location is embedded in the transcript on narrow screens.
struct CompactCutMarker: View {
    let line: TranscriptCutLine
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Rectangle().frame(height: 1)
                    Label(line.removedBefore, systemImage: "scissors")
                        .font(.footnote.monospacedDigit().weight(.semibold))
                        .fixedSize()
                    Rectangle().frame(height: 1)
                }
                if let suggestion = line.suggestion {
                    Text(suggestion)
                        .font(.footnote)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("TrimSuggestion")
                }
            }
            .foregroundStyle(VoicelyTheme.accent)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(line.isBusy)
    }
}

struct CompactTrimPanel: View {
    let line: TranscriptCutLine
    let previewing: Bool
    let preview: () -> Void
    let cancel: () -> Void
    let commit: (AudioTrimmer.Action) -> Void

    @State private var pending: AudioTrimmer.Action?

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Cut at \(line.removedBefore)")
                    .font(.headline.monospacedDigit())
                Spacer()
                if line.isBusy { ProgressView() }
                Button("Cancel", action: cancel)
                    .frame(minWidth: 44, minHeight: 44)
            }
            Button(action: preview) {
                Label(previewing ? "Pause" : "Preview Cut", systemImage: previewing ? "pause.fill" : "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(VoicelyTheme.accentSoft, in: RoundedRectangle(cornerRadius: 14))
            }
            .accessibilityIdentifier("TrimPreview")
            VStack(spacing: 0) {
                if line.hasFollowingText {
                    row(.start, icon: "arrow.left.to.line", duration: line.removedBefore, id: "TrimStart")
                    Divider()
                }
                row(.end, icon: "arrow.right.to.line", duration: line.removedAfter, id: "TrimEnd")
                if line.hasFollowingText {
                    Divider()
                    row(.split, icon: "arrow.left.and.right", duration: nil, id: "TrimSplit")
                }
            }
            .background(VoicelyTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 16))
        }
        .tint(VoicelyTheme.accent)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(VoicelyTheme.surface, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        .shadow(color: .black.opacity(0.06), radius: 8, y: -2)
        .disabled(line.isBusy)
        .confirmationDialog("Trim Recording", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { action in
            Button(title(action), role: action == .split ? nil : .destructive) { commit(action) }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            switch action {
            case .start: Text("Remove the first \(line.removedBefore) of audio and text?")
            case .end: Text("Remove the last \(line.removedAfter) of audio and text?")
            case .split: Text("Split into two recordings of \(line.removedBefore) and \(line.removedAfter)?")
            }
        }
    }

    private func title(_ action: AudioTrimmer.Action) -> LocalizedStringKey {
        switch action {
        case .start: "Remove Before Here"
        case .end: "Remove After Here"
        case .split: "Split into Two Recordings"
        }
    }

    private func row(_ action: AudioTrimmer.Action, icon: String, duration: String?, id: String) -> some View {
        Button { pending = action } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 22).foregroundStyle(VoicelyTheme.accent)
                Text(title(action)).foregroundStyle(VoicelyTheme.textPrimary)
                Spacer(minLength: 0)
                if let duration {
                    Text(duration).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .font(.body)
            .padding(.horizontal, 14)
            .frame(minHeight: 51)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
