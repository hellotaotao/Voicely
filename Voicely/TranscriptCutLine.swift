import SwiftUI

struct TranscriptCutLine: Equatable {
    let cut: TranscriptTrimCut
    let location: Int
    let removedBefore: String
    let removedAfter: String
    let hasFollowingText: Bool
    let suggestion: String?
    let isBusy: Bool
}

struct TranscriptCutLineRow: View {
    let line: TranscriptCutLine
    let onAction: (AudioTrimmer.Action) -> Void
    let onHover: (AudioTrimmer.Action, Bool) -> Void
    let onPreview: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CutRule()
                .stroke(VoicelyTheme.accent, style: StrokeStyle(lineWidth: 2, dash: line.suggestion == nil ? [] : [5, 4]))
                .frame(height: 2)
                .accessibilityHidden(true)
            if let suggestion = line.suggestion {
                Text(suggestion)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("TrimSuggestion")
            }
            WrappingFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                if line.hasFollowingText {
                    action(.start, title: "Start Here", detail: "Remove first \(line.removedBefore)", identifier: "TrimStart")
                }
                action(.end, title: "End Here", detail: "Remove last \(line.removedAfter)", identifier: "TrimEnd")
                if line.hasFollowingText {
                    action(.split, title: "Split Here", detail: "Move last \(line.removedAfter)", identifier: "TrimSplit")
                }
                Button(action: onPreview) {
                    Image(systemName: "play.circle")
                        .frame(minWidth: 24, minHeight: 28)
                }
                .help("Preview Cut")
                .accessibilityLabel("Preview Cut")
                .accessibilityIdentifier("TrimPreview")
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .frame(minWidth: 24, minHeight: 28)
                }
                .help("Remove Cut Line")
                .accessibilityLabel("Remove Cut Line")
                .accessibilityIdentifier("TrimRemove")
                if line.isBusy { ProgressView().controlSize(.small) }
            }
            .buttonStyle(.bordered)
            .disabled(line.isBusy)
        }
        .font(.footnote)
        .padding(.vertical, 7)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func action(_ action: AudioTrimmer.Action, title: LocalizedStringKey, detail: LocalizedStringKey,
                        identifier: String) -> some View {
        Button {
            onAction(action)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: true, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
        #if targetEnvironment(macCatalyst)
        .onHover { onHover(action, $0) }
        #endif
    }

    private struct CutRule: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }
}

/// TextKit lays out an extra paragraph per row; transcript, search and
/// playback offsets remain in the unmodified display string.
struct TranscriptCutInsertion {
    let location: Int
    let length: Int
    let attachmentLocation: Int

    static func laidOutRanges(for range: NSRange, inserting gaps: [Self]) -> [NSRange] {
        var ranges: [NSRange] = []
        var start = range.location
        let end = NSMaxRange(range)
        var offset = 0
        for gap in gaps where gap.location < end {
            if gap.location > start {
                ranges.append(NSRange(location: start + offset, length: gap.location - start))
                start = gap.location
            }
            offset += gap.length
        }
        if start < end { ranges.append(NSRange(location: start + offset, length: end - start)) }
        return ranges
    }

    static func displayLocation(for character: Int, inserting gaps: [Self]) -> Int? {
        var offset = 0
        for gap in gaps {
            let start = gap.location + offset
            if character < start { break }
            offset += gap.length
            if character < gap.location + offset { return nil }
        }
        return character - offset
    }
}
