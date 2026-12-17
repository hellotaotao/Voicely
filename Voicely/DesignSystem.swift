//
//  DesignSystem.swift
//  Voicely
//
//  Shared visual tokens and reusable building blocks for the redesigned UI.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum VoicelyTheme {
    static let accent = Color.accentColor

    static func accentTint(_ opacity: Double = 1.0) -> Color {
        accent.opacity(opacity)
    }

    static let background = Color("background")
    static let groupedBackground = background
    static let surface = Color("surface")
    static let surfaceRaised = Color("track")
    static let border = Color("border")

    static let textPrimary = Color("textPrimary")
    static let textSecondary = Color("textSecondary")
    static let textStrong = Color("textStrong")
    static let accentSoft = Color("accentSoft")
    static let record = Color("record")
    static let track = Color("track")
    static let warningText = Color("warningText")
    static let failSoft = Color("failSoft")

    static let speaker1 = Color("speaker1")
    static let speaker2 = Color("speaker2")
    static let speaker3 = Color("speaker3")
    static let onColor = Color("onColor")

    static let barBackground = Color("barBackground")
    static let barBorder = Color("barBorder")
    static let barText = Color("barText")
    static let barSecondary = Color("barSecondary")
    static let barLine = Color("barLine")
    static let barPauseFill = Color("barPauseFill")
    static let barPill = Color("barPill")
    static let barPillText = Color("barPillText")
    static let waveform = Color("waveform")
    /// The bar's "ready to record" dot.
    static let barReady = Color("barReady")
    /// The record key's dot keeps the light red in both modes: it sits on the light pill.
    static let recordKeyDot = Color(red: 0xC9 / 255, green: 0x3A / 255, blue: 0x3A / 255)

    /// Floating controls over content, such as the iPad player bar.
    static let floatingSurface = Color("floatingSurface")
    static let floatingBorder = Color("floatingBorder")

    static let hairline = border
    static let subtleBorder = border

    static let cornerLarge: CGFloat = 20
    static let cornerSmall: CGFloat = 10

    static func speakerColor(forOrderIndex index: Int) -> Color {
        let palette = [speaker1, speaker2, speaker3]
        let normalized = ((index % palette.count) + palette.count) % palette.count
        return palette[normalized]
    }
}

// MARK: - Waveform Bars

struct WaveformBars: View {
    let seed: Int
    let progress: Double
    var levels: [Double]? = nil
    var barCount: Int = 80
    var activeTint: Color = .accentColor
    var inactiveTint: Color = .secondary
    var height: CGFloat = 52
    var barSpacing: CGFloat = 1.5
    /// Played bars in full `activeTint`, the rest in full `inactiveTint`.
    var solidColors = false
    var onSeek: ((Double) -> Void)? = nil
    var onScrubbingChanged: ((Bool) -> Void)? = nil

    @GestureState private var isScrubbing = false

    private var bars: [CGFloat] {
        if let levels, !levels.isEmpty {
            return AudioWaveformExtractor.resampledLevels(levels, count: barCount)
                .map { CGFloat(min(max($0, 0), 1)) }
        }

        return WaveformBars.generate(seed: seed, count: barCount)
    }

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: barSpacing) {
                ForEach(Array(bars.enumerated()), id: \.offset) { index, h in
                    let pos = Double(index) / Double(max(barCount - 1, 1))
                    let played = pos <= progress
                    let near = abs(pos - progress) < 0.018
                    RoundedRectangle(cornerRadius: 1.6, style: .continuous)
                        .fill(barColor(played: played, near: near))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(2, geo.size.height * h))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in
                        applySeek(at: value.location.x, width: geo.size.width)
                    }
            )
            .gesture(
                DragGesture(minimumDistance: 12)
                    .updating($isScrubbing) { _, state, _ in state = true }
                    .onChanged { value in
                        applySeek(at: value.location.x, width: geo.size.width)
                    }
            )
        }
        .frame(height: height)
        .onChange(of: isScrubbing) { _, scrubbing in onScrubbingChanged?(scrubbing) }
    }

    private func barColor(played: Bool, near: Bool) -> Color {
        if solidColors { return played ? activeTint : inactiveTint }
        if near { return activeTint }
        if played { return activeTint.opacity(0.78) }
        return inactiveTint.opacity(0.35)
    }

    private func applySeek(at locationX: CGFloat, width: CGFloat) {
        guard let onSeek else { return }
        let ratio = max(0, min(1, locationX / max(width, 1)))
        onSeek(Double(ratio))
    }

    static func generate(seed: Int, count: Int) -> [CGFloat] {
        func rand(_ n: Int) -> CGFloat {
            let x = sin(Double(n) + 1) * 73856.0
            return CGFloat(x - x.rounded(.down))
        }
        let raw = (0..<count).map { rand(seed * 419 + $0) }
        return raw.enumerated().map { i, v in
            let a = raw[max(0, i - 2)]
            let b = raw[max(0, i - 1)]
            let c = raw[min(count - 1, i + 1)]
            return max(0.08, (a * 0.15 + b * 0.3 + v * 0.4 + c * 0.15) * 0.92 + 0.08)
        }
    }
}

// MARK: - Pill Badge

struct PillBadge: View {
    enum Variant {
        case neutral, accent, success, warning, info, danger
    }

    let text: String
    var systemImage: String? = nil
    var variant: Variant = .neutral

    private var tint: Color {
        switch variant {
        case .neutral:  return .secondary
        case .accent:   return .accentColor
        case .success:  return .green
        case .warning:  return .orange
        case .info:     return .blue
        case .danger:   return .red
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
            }
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(tint.opacity(0.14), in: Capsule())
        .fixedSize(horizontal: true, vertical: true)
    }
}

// MARK: - Card

struct SurfaceCard<Content: View>: View {
    var padding: CGFloat = 16
    var corner: CGFloat = VoicelyTheme.cornerLarge
    var tint: Color? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(VoicelyTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .stroke(tint?.opacity(0.25) ?? VoicelyTheme.subtleBorder, lineWidth: 1)
            )
    }
}

// MARK: - Uppercase section label

struct SectionHeaderLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .tracking(0.9)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }
}

// MARK: - Pulsing Record Dot

struct PulsingRecordDot: View {
    var isPaused: Bool
    var size: CGFloat = 9
    @State private var isDimmed = false

    var body: some View {
        Circle()
            .fill(isPaused ? VoicelyTheme.warningText : VoicelyTheme.record)
            .frame(width: size, height: size)
            .opacity(isPaused ? 0.85 : (isDimmed ? 0.32 : 1.0))
            .onAppear {
                updateAnimation(paused: isPaused)
            }
            .onChange(of: isPaused) { _, paused in
                updateAnimation(paused: paused)
            }
    }

    private func updateAnimation(paused: Bool) {
        if paused {
            withAnimation(.easeOut(duration: 0.2)) {
                isDimmed = false
            }
        } else {
            isDimmed = false
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                isDimmed = true
            }
        }
    }
}
