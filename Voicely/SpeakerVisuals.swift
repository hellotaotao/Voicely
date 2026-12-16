//
//  SpeakerVisuals.swift
//  Voicely
//

import Foundation
import SwiftUI

struct NoteSpeakerSummary: Equatable {
    struct Entry: Equatable, Identifiable {
        let id: Int
        let orderIndex: Int
        let name: String
        let avatarInitial: String
        let spokenDuration: TimeInterval
        let share: Double
    }

    struct Turn: Equatable, Identifiable {
        let id: Int
        let speakerID: Int?
        let orderIndex: Int?
        let speakerName: String?
        let avatarInitial: String?
        let startTime: TimeInterval?
        let text: String
    }

    let speakers: [Entry]
    let firstExcerptSpeaker: Entry?
    let firstExcerptText: String?
    let turns: [Turn]

    static let empty = NoteSpeakerSummary(speakers: [], firstExcerptSpeaker: nil, firstExcerptText: nil, turns: [])

    @MainActor
    static func from(note: VoiceNote) -> NoteSpeakerSummary {
        let spans = note.transcriptSpans
        let maxSpanEnd = spans?.lazy.map(\.end).max() ?? 0
        let resolvedDuration = max(note.knownDuration ?? 0, maxSpanEnd)
        return build(
            text: note.displayTranscription,
            speakers: note.speakerTranscript,
            spans: spans,
            totalDuration: resolvedDuration > 0 ? resolvedDuration : nil
        )
    }

    static func build(
        text: String,
        speakers: SpeakerTranscript?,
        spans: [TranscriptSpan]? = nil,
        totalDuration: TimeInterval?
    ) -> NoteSpeakerSummary {
        guard let speakers, speakers.fits(text: text) else {
            // Single-speaker or untagged transcript with spans: still expose timed turns for the recording screen
            guard let spans, !spans.isEmpty else {
                return .empty
            }
            let units = TranscriptTimeline.units(text: text, spans: spans)
            let nsText = text as NSString
            let turns: [Turn] = units.enumerated().compactMap { idx, unit in
                let slice = nsText.substring(with: unit.range).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !slice.isEmpty else { return nil }
                return Turn(
                    id: idx,
                    speakerID: nil,
                    orderIndex: nil,
                    speakerName: nil,
                    avatarInitial: nil,
                    startTime: unit.start,
                    text: slice
                )
            }
            return NoteSpeakerSummary(speakers: [], firstExcerptSpeaker: nil, firstExcerptText: nil, turns: turns)
        }

        let nsText = text as NSString
        var orderMap: [Int: Int] = [:]
        var durationsByID: [Int: TimeInterval] = [:]
        var lengthsByID: [Int: Int] = [:]

        // Compute ordered appearance and duration/length weights per unit
        var unitOffsets: [(offset: Int, unit: SpeakerTranscript.Unit)] = []
        var offset = 0
        for unit in speakers.units {
            unitOffsets.append((offset, unit))
            offset += unit.length
        }

        let maxStart = unitOffsets.compactMap(\.unit.start).max() ?? 0
        let tailEnd = max(maxStart, totalDuration ?? maxStart)

        for index in unitOffsets.indices {
            let unit = unitOffsets[index].unit
            guard let speakerID = unit.speaker, speakerID > 0 else { continue }
            if orderMap[speakerID] == nil {
                orderMap[speakerID] = orderMap.count
            }
            lengthsByID[speakerID, default: 0] += unit.length

            if let start = unit.start {
                var nextStart: TimeInterval?
                for nextIdx in (index + 1)..<unitOffsets.count {
                    if let s = unitOffsets[nextIdx].unit.start {
                        nextStart = s
                        break
                    }
                }
                let end = nextStart ?? tailEnd
                let delta = max(0, end - start)
                durationsByID[speakerID, default: 0] += delta
            }
        }

        let totalMeasuredDuration = durationsByID.values.reduce(0, +)
        let totalLength = Double(lengthsByID.values.reduce(0, +))

        let orderedIDs = orderMap.sorted { $0.value < $1.value }.map(\.key)
        var entriesByID: [Int: Entry] = [:]
        var entries: [Entry] = []

        for speakerID in orderedIDs {
            let orderIndex = orderMap[speakerID] ?? 0
            let name = speakers.displayName(for: speakerID)
            let initial = avatarCharacter(name: name, customName: speakers.customName(for: speakerID), orderIndex: orderIndex)
            let measured = durationsByID[speakerID] ?? 0
            let lengthWeight = totalLength > 0 ? Double(lengthsByID[speakerID] ?? 0) / totalLength : 0
            let share: Double
            if totalMeasuredDuration > 0 {
                share = measured / totalMeasuredDuration
            } else if orderedIDs.count > 0 {
                share = lengthWeight > 0 ? lengthWeight : (1.0 / Double(orderedIDs.count))
            } else {
                share = 0
            }
            let resolvedDuration: TimeInterval
            if totalMeasuredDuration > 0 {
                resolvedDuration = measured
            } else if let totalDuration, totalDuration > 0 {
                resolvedDuration = totalDuration * share
            } else {
                resolvedDuration = 0
            }

            let entry = Entry(
                id: speakerID,
                orderIndex: orderIndex,
                name: name,
                avatarInitial: initial,
                spokenDuration: resolvedDuration,
                share: share
            )
            entriesByID[speakerID] = entry
            entries.append(entry)
        }

        // Merge consecutive units with the same speaker into display turns
        var turns: [Turn] = []
        var currentSpeakerID: Int?
        var currentStartTime: TimeInterval?
        var currentStartOffset = 0
        var currentLength = 0
        var hasOpenTurn = false

        func flushTurn() {
            guard hasOpenTurn, currentLength > 0 else { return }
            let slice = nsText.substring(with: NSRange(location: currentStartOffset, length: currentLength))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !slice.isEmpty {
                let entry = currentSpeakerID.flatMap { entriesByID[$0] }
                turns.append(
                    Turn(
                        id: turns.count,
                        speakerID: currentSpeakerID,
                        orderIndex: entry?.orderIndex,
                        speakerName: entry?.name,
                        avatarInitial: entry?.avatarInitial,
                        startTime: currentStartTime,
                        text: slice
                    )
                )
            }
        }

        for (unitOffset, unit) in unitOffsets {
            let speakerID = (unit.speaker ?? 0) > 0 ? unit.speaker : nil
            if !hasOpenTurn {
                hasOpenTurn = true
                currentSpeakerID = speakerID
                currentStartTime = unit.start
                currentStartOffset = unitOffset
                currentLength = unit.length
            } else if speakerID == currentSpeakerID || (speakerID == nil && currentSpeakerID != nil && unit.length <= 12) {
                currentLength += unit.length
                if currentStartTime == nil { currentStartTime = unit.start }
            } else {
                flushTurn()
                currentSpeakerID = speakerID
                currentStartTime = unit.start
                currentStartOffset = unitOffset
                currentLength = unit.length
            }
        }
        flushTurn()

        let firstAttributedTurn = turns.first { $0.speakerID != nil }
        let firstSpeaker = firstAttributedTurn?.speakerID.flatMap { entriesByID[$0] }
        let excerptText = firstAttributedTurn?.text ?? turns.first?.text

        return NoteSpeakerSummary(
            speakers: entries,
            firstExcerptSpeaker: firstSpeaker,
            firstExcerptText: excerptText,
            turns: turns
        )
    }

    static func avatarCharacter(name: String, customName: String?, orderIndex: Int) -> String {
        let source = (customName ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
        if customName == nil {
            // Default speaker names share the same first word ("Speaker 1" / "说话人 1"),
            // so when a speaker is unnamed, show its number or first character as needed.
            if let first = source.first {
                let digits = source.filter(\.isNumber)
                if !digits.isEmpty, orderIndex >= 0 {
                    return digits
                }
                return String(first).uppercased()
            }
            return "\(orderIndex + 1)"
        }
        guard let first = source.first else { return "\(orderIndex + 1)" }
        return String(first).uppercased()
    }
}

struct SpeakerShareBar: View {
    let speakers: [NoteSpeakerSummary.Entry]
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            let visible = speakers
            let spacing: CGFloat = visible.count > 1 ? 2 : 0
            let totalGap = spacing * CGFloat(max(0, visible.count - 1))
            let usableWidth = max(0, geo.size.width - totalGap)
            let weights = normalizedWeights(for: visible, usableWidth: usableWidth)

            if !weights.isEmpty {
                HStack(spacing: spacing) {
                    ForEach(Array(zip(visible, weights)), id: \.0.id) { speaker, width in
                        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                            .fill(VoicelyTheme.speakerColor(forOrderIndex: speaker.orderIndex))
                            .frame(width: width, height: height)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(height: height)
    }

    private func normalizedWeights(for entries: [NoteSpeakerSummary.Entry], usableWidth: CGFloat) -> [CGFloat] {
        guard !entries.isEmpty, usableWidth > 0 else { return [] }
        let rawShares = entries.map { max($0.share, 0) }
        let sum = rawShares.reduce(0, +)
        let equalShare = 1.0 / Double(entries.count)
        let fractions = rawShares.map { sum > 0 ? ($0 / sum) : equalShare }
        let minWidth = min(6.0, usableWidth / CGFloat(entries.count))
        let rawWidths = fractions.map { max(minWidth, usableWidth * CGFloat($0)) }
        let rawTotal = rawWidths.reduce(0, +)
        guard rawTotal > usableWidth else { return rawWidths }
        let excess = rawTotal - usableWidth
        let reducibleTotal = rawWidths.reduce(0) { $0 + max(0, $1 - minWidth) }
        guard reducibleTotal > 0 else { return rawWidths.map { _ in usableWidth / CGFloat(entries.count) } }
        return rawWidths.map { w in
            let reducible = max(0, w - minWidth)
            return w - excess * (reducible / reducibleTotal)
        }
    }
}

struct SpeakerAvatarStack: View {
    let speakers: [NoteSpeakerSummary.Entry]

    var body: some View {
        let shown = Array(speakers.prefix(3))
        if shown.isEmpty {
            ZStack {
                Circle()
                    .fill(VoicelyTheme.accentSoft)
                    .frame(width: 36, height: 36)
                Image(systemName: "waveform")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(VoicelyTheme.accent)
            }
            .frame(width: 48, height: 36)
        } else if shown.count == 1 {
            avatarCircle(shown[0], size: 26)
                .frame(width: 48, height: 30, alignment: .center)
        } else if shown.count == 2 {
            // 26pt circles overlapping by 8pt = 44pt total width inside 48pt column
            HStack(spacing: -8) {
                avatarCircle(shown[0], size: 26, textOffsetX: -1.5)
                    .zIndex(2)
                avatarCircle(shown[1], size: 26, textOffsetX: 1.5)
                    .zIndex(1)
            }
            .frame(width: 48, height: 30, alignment: .center)
        } else {
            // Compact triangle cluster inside 48pt width so all 3 initials stay clearly visible
            ZStack(alignment: .top) {
                HStack(spacing: -2) {
                    avatarCircle(shown[0], size: 24, fontSize: 10, textOffsetX: -0.5, textOffsetY: -0.5)
                        .zIndex(3)
                    avatarCircle(shown[1], size: 24, fontSize: 10, textOffsetX: 0.5, textOffsetY: -0.5)
                        .zIndex(2)
                }
                avatarCircle(shown[2], size: 24, fontSize: 10, textOffsetY: 1)
                    .offset(y: 16)
                    .zIndex(1)
            }
            .frame(width: 48, height: 42, alignment: .top)
        }
    }

    private func avatarCircle(
        _ speaker: NoteSpeakerSummary.Entry,
        size: CGFloat,
        fontSize: CGFloat = 11,
        textOffsetX: CGFloat = 0,
        textOffsetY: CGFloat = 0
    ) -> some View {
        ZStack {
            Circle()
                .fill(VoicelyTheme.speakerColor(forOrderIndex: speaker.orderIndex))
            Text(speaker.avatarInitial)
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(VoicelyTheme.onColor)
                .offset(x: textOffsetX, y: textOffsetY)
        }
        .frame(width: size, height: size)
        .overlay(
            Circle()
                .stroke(VoicelyTheme.surface, lineWidth: 2)
        )
    }
}

func formatCompactSpeakerDuration(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded()))
    let minutes = total / 60
    let secs = total % 60
    if minutes > 0 {
        return String(format: "%d:%02d", minutes, secs)
    }
    return String(localized: "\(secs)s")
}
