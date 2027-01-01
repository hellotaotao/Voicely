import SwiftUI

/// Only the cut location is embedded in the transcript on either layout.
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
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(line.isBusy)
    }
}

struct TrimPanel: View {
    let line: TranscriptCutLine
    let path: String
    let duration: Double
    /// The cut can still move while the audio is being checked for a quiet tail.
    let isAnalyzing: Bool
    @ObservedObject var player: AudioPlayerService
    let adjust: (Double) -> Void
    let cancel: () -> Void
    let hover: (AudioTrimmer.Action, Bool) -> Void
    let commit: (AudioTrimmer.Action) -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var pending: AudioTrimmer.Action?
    @State private var drag: Double?
    private var position: Double { min(duration, drag ?? line.cut.time) }
    private var short: Bool { verticalSizeClass == .compact }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text("Adjust Cut").font(.headline)
                Spacer()
                if line.isBusy {
                    ProgressView()
                } else if isAnalyzing {
                    ProgressView().accessibilityLabel("Looking for suggested cuts…")
                }
                Button("Cancel", action: cancel)
                    .frame(minWidth: 44, minHeight: 44)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) {
                    waveform.frame(minWidth: 265)
                    actions.frame(minWidth: 250)
                }
                VStack(spacing: 10) {
                    waveform
                    actions
                }
            }
        }
        .tint(VoicelyTheme.accent)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                .fill(VoicelyTheme.surface)
                .shadow(color: .black.opacity(0.08), radius: 8, y: -2)
                .ignoresSafeArea(edges: .bottom)
        }
        .disabled(line.isBusy)
        .onDisappear { if player.previewCut != nil { player.pause() } }
        .confirmationDialog("Trim Recording", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { action in
            Button(title(action), role: action == .split ? nil : .destructive) { commit(action) }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            switch action {
            case .start: Text("Remove the first \(line.removedBefore) of audio and text?")
            case .end:
                if line.hasFollowingText {
                    Text("Remove the last \(line.removedAfter) of audio and text?")
                } else {
                    Text("Remove the last \(line.removedAfter) of audio? The entire transcript will be kept.")
                }
            case .split: Text("Split into two recordings of \(line.removedBefore) and \(line.removedAfter)?")
            }
        }
    }

    private var waveform: some View {
        VStack(spacing: 8) {
            HStack {
                step(-0.5, label: "−0.5 s")
                Spacer(minLength: 3)
                Text(TrimScale.label(position))
                    .font(.title2.monospacedDigit().weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityIdentifier("TrimPosition")
                Spacer(minLength: 3)
                step(0.5, label: "+0.5 s")
            }
            TrimWaveform(path: path, duration: duration, position: position,
                         playhead: player.previewCut == nil ? nil : player.currentTime,
                         scrub: { fraction in
                             if fraction != nil && player.previewCut != nil { player.pause() }
                             drag = fraction.map { shifted($0) }
                         }, commit: { fraction in
                             drag = nil
                             adjust(shifted(fraction))
                         })
                .frame(height: short ? 78 : 112)
            Button {
                if player.previewCut != nil { player.pause() }
                else { player.preview(at: position, duration: duration) }
            } label: {
                Label(previewLabel, systemImage: player.previewCut == nil ? "play.fill" : "stop.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(VoicelyTheme.accentSoft, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(drag != nil)
            .accessibilityIdentifier("TrimPreview")
        }
    }

    private func shifted(_ fraction: Double) -> Double {
        TrimScale.position(from: line.cut.time, translation: fraction, width: 1, duration: duration)
    }

    private func step(_ delta: Double, label: LocalizedStringKey) -> some View {
        Button { adjust(min(duration, max(0, line.cut.time + delta))) } label: {
            Text(label).font(.subheadline.weight(.medium))
                .frame(minWidth: 65, minHeight: 44)
                .background(VoicelyTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 13))
        }
        .disabled(delta < 0 ? position <= 0 : position >= duration)
        .accessibilityIdentifier(delta < 0 ? "TrimEarlier" : "TrimLater")
    }

    private var previewLabel: LocalizedStringKey {
        if let cut = player.previewCut {
            return player.currentTime < cut ? "Previewing · Before Cut" : "Previewing · After Cut"
        }
        if position < TrimScale.previewRadius || duration - position < TrimScale.previewRadius {
            return "Preview Cut"
        }
        return "Preview 2s Before and After"
    }

    private var actions: some View {
        VStack(spacing: 0) {
            row(.start, icon: "arrow.left.to.line", duration: TrimScale.label(position), id: "TrimStart")
            Divider()
            row(.end, icon: "arrow.right.to.line", duration: TrimScale.label(duration - position), id: "TrimEnd")
            Divider()
            row(.split, icon: "arrow.left.and.right", duration: nil, id: "TrimSplit")
        }
        .background(VoicelyTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 16))
    }

    private func title(_ action: AudioTrimmer.Action) -> LocalizedStringKey {
        switch action {
        case .start: "Remove Before Here"
        case .end: "Remove After Here"
        case .split: "Split into Two Recordings"
        }
    }

    private func row(_ action: AudioTrimmer.Action, icon: String, duration: String?, id: String) -> some View {
        let allowed = drag == nil && !isAnalyzing && line.canPerform(action, duration: self.duration)
        return Button {
            player.pause()
            pending = action
        } label: {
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
            .frame(minHeight: short ? 44 : 49)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!allowed)
        .opacity(allowed ? 1 : 0.4)
        #if targetEnvironment(macCatalyst)
        .onHover { if allowed { hover(action, $0) } }
        #endif
        .accessibilityIdentifier(id)
    }
}
