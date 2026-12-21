import SwiftUI

struct RecordingScrubber: View {
    let progress: Double
    @Binding var isScrubbing: Bool
    let seek: (Double) -> Void
    @GestureState private var drag: Double?

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let fraction = drag ?? progress
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.35)).frame(height: 4)
                Capsule().fill(VoicelyTheme.accent).frame(width: fraction * width, height: 4)
                Circle().fill(VoicelyTheme.textPrimary)
                    .frame(width: 9, height: 9)
                    .offset(x: fraction * (width - 9))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($drag) { value, state, _ in
                    state = min(1, max(0, value.location.x / width))
                }
                .onEnded { seek(min(1, max(0, $0.location.x / width))) })
        }
        .onChange(of: drag != nil) { _, active in isScrubbing = active }
        .onDisappear { isScrubbing = false }
        .accessibilityElement()
        .accessibilityLabel("Playback Position")
        .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            seek(min(1, max(0, progress + (direction == .increment ? 0.05 : -0.05))))
        }
    }
}
