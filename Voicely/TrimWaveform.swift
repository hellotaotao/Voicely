import Accelerate
import AVFoundation
import SwiftUI

/// Read just the visible twenty seconds plus a margin on each side. Buckets
/// align to the recording, not the viewport, so bars don't swim during a drag.
struct TrimWaveformWindow: Sendable {
    struct Key: Hashable {
        let path: String
        let page: Int
        init(path: String, time: Double) {
            self.path = path
            page = Int(time / 10)
        }
    }

    let key: Key
    let first: Int
    let levels: [Double]

    nonisolated static func read(url: URL, key: Key) throws -> Self {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let first = max(0, key.page * 50 - 75)
        let size = AVAudioFrameCount((format.sampleRate / 5).rounded())
        guard size > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size),
              let channels = buffer.floatChannelData else { throw AudioTrimError.audioUnavailable }
        file.framePosition = AVAudioFramePosition(first) * Int64(size)
        var levels: [Double] = []
        while file.framePosition < file.length && levels.count < 200 {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: min(size, AVAudioFrameCount(clamping: file.length - file.framePosition)))
            guard buffer.frameLength > 0 else { break }
            var level: Float = 0
            for channel in 0..<Int(format.channelCount) {
                var rms: Float = 0
                vDSP_rmsqv(channels[channel], 1, &rms, vDSP_Length(buffer.frameLength))
                level = max(level, rms)
            }
            levels.append(min(1, pow(Double(level) * 6, 0.58)))
        }
        guard !levels.isEmpty else { throw AudioTrimError.audioUnavailable }
        return Self(key: key, first: first, levels: levels)
    }
}

struct TrimWaveform: View {
    let path: String
    let duration: TimeInterval
    let position: TimeInterval
    let playhead: TimeInterval?
    let scrub: (Double?) -> Void
    let commit: (Double) -> Void

    @State private var window: TrimWaveformWindow?
    @State private var failed = false
    @GestureState private var dragging = false

    var body: some View {
        let key = TrimWaveformWindow.Key(path: path, time: position)
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack {
                Canvas { context, size in draw(context: &context, size: size) }
                if window == nil && !failed { ProgressView() }
                if failed { Text("Audio file unavailable.").font(.footnote) }
            }
            .background(VoicelyTheme.background, in: RoundedRectangle(cornerRadius: 15))
            .clipShape(RoundedRectangle(cornerRadius: 15))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { scrub($0.translation.width / max(1, width)) }
                .onEnded { commit($0.translation.width / max(1, width)) })
        }
        .onChange(of: dragging) { _, active in if !active { scrub(nil) } }
        .accessibilityElement()
        .accessibilityLabel("Adjust Cut")
        .accessibilityValue(TrimScale.label(position))
        .accessibilityAdjustableAction { direction in
            commit((direction == .increment ? -0.1 : 0.1) / TrimScale.width)
        }
        .accessibilityIdentifier("TrimWaveform")
        .task(id: key) {
            if window?.key == key { return }
            failed = false
            if window?.key.path != key.path { window = nil }
            guard let url = await CloudStorageManager.shared.prepareFileForReading(at: key.path) else {
                if !Task.isCancelled { failed = true }
                return
            }
            guard !Task.isCancelled else { return }
            let task = Task.detached(priority: .userInitiated) { try TrimWaveformWindow.read(url: url, key: key) }
            do {
                let next = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                if !Task.isCancelled { window = next }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func draw(context: inout GraphicsContext, size: CGSize) {
        let center = size.width / 2
        let scale = size.width / TrimScale.width
        let height = size.height - 30
        let accent = VoicelyTheme.accent
        func x(_ t: Double) -> Double { center + (t - position) * scale }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
            context.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
        }
        let left = max(0, x(0))
        rect(left, 0, center - left, height, accent.opacity(0.09))
        if let window {
            let width = max(1.5, scale * 0.13)
            for (i, level) in window.levels.enumerated() {
                let px = x(Double(window.first + i) / 5 + 0.1)
                guard px >= 0, px <= size.width else { continue }
                let h = 3 + level * (height - 12)
                let bar = CGRect(x: px - width / 2, y: (height - h) / 2, width: width, height: h)
                context.fill(Path(roundedRect: bar, cornerRadius: width / 2),
                             with: .color(px < center ? accent : .secondary))
            }
        }
        let lower = max(0, position - TrimScale.width / 2)
        let upper = max(lower, min(position + TrimScale.width / 2, duration))
        for tick in Int(lower * 2)...Int(upper * 2) {
            let px = x(Double(tick) / 2)
            let major = tick.isMultiple(of: 10)
            rect(px, height, 1, major ? 8 : 4, .secondary.opacity(0.65))
            if major && px >= 19 && px <= size.width - 19 {
                let label = String(NoteRowDuration.compact(Double(tick / 2)).suffix(5))
                context.draw(Text(label).font(.caption2.monospacedDigit()).foregroundColor(.secondary),
                             at: CGPoint(x: px, y: height + 18))
            }
        }
        if let playhead {
            rect(x(playhead) - 1, 8, 2, height - 9, .orange)
            if playhead >= position && playhead - position < 0.3 {
                rect(center - 5, 0, 10, height + 3, .primary.opacity(0.35))
            }
        }
        rect(center - 1, 3, 2, height + 1, .primary)
        context.fill(Path { path in
            path.move(to: CGPoint(x: center - 6, y: 0))
            path.addLine(to: CGPoint(x: center + 6, y: 0))
            path.addLine(to: CGPoint(x: center, y: 10))
            path.closeSubpath()
        }, with: .color(.primary))
    }
}
