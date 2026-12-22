//
//  MainScreenStyleTests.swift
//  VoicelyTests
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Voicely

struct MainScreenStyleTests {

    @Test func mainScreenStyleDefaultsAndRawValues() {
        #expect(MainScreenStyle.storageKey == "mainScreenStyle")
        #expect(MainScreenStyle.cards.rawValue == "cards")
        #expect(MainScreenStyle.list.rawValue == "list")
        #expect(MainScreenStyle(rawValue: "cards") == .cards)
        #expect(MainScreenStyle(rawValue: "list") == .list)
        #expect(MainScreenStyle(rawValue: "unknown") == nil)
    }

    @Test func libraryRowDurationUsesCompactClockFormatting() {
        #expect(NoteRowDuration.compact(5) == "00:05")
        #expect(NoteRowDuration.compact(3599.7) == "1:00:00")
        #expect(NoteRowDuration.compact(1152) == "19:12")
        #expect(NoteRowDuration.display(5) == "0:05")
        #expect(NoteRowDuration.display(2538) == "42:18")
        #expect(NoteRowDuration.display(3605) == "1:00:05")
    }

    @Test func dateGroupingDiffersBetweenCardsAndList() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 15))!
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 9))!
        let yesterday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 18))!
        let threeDaysAgo = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 10))!
        let twoWeeksAgo = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 10))!

        let n1 = VoiceNote(title: "Today")
        n1.timestamp = today
        let n2 = VoiceNote(title: "Yesterday")
        n2.timestamp = yesterday
        let n3 = VoiceNote(title: "3 Days Ago")
        n3.timestamp = threeDaysAgo
        let n4 = VoiceNote(title: "2 Weeks Ago")
        n4.timestamp = twoWeeksAgo

        let cardsSections = NoteDateGrouping.sections(for: [n1, n2, n3, n4], style: .cards, now: now, calendar: calendar)
        #expect(cardsSections.map(\.bucket) == [.today, .yesterday, .earlier])
        #expect(cardsSections[2].notes.map(\.title) == ["3 Days Ago", "2 Weeks Ago"])

        let listSections = NoteDateGrouping.sections(for: [n1, n2, n3, n4], style: .list, now: now, calendar: calendar)
        #expect(listSections.map(\.bucket) == [.today, .yesterday, .thisWeek, .earlier])
        #expect(listSections[2].notes.map(\.title) == ["3 Days Ago"])
        #expect(listSections[3].notes.map(\.title) == ["2 Weeks Ago"])
    }

    @Test func dateGroupingOmitsEmptySections() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 15))!

        let note = VoiceNote(title: "Today only")
        note.timestamp = now
        let sections = NoteDateGrouping.sections(for: [note], style: .list, now: now, calendar: calendar)
        #expect(sections.map(\.bucket) == [.today])
    }

    @Test func speakerSummaryOrdersByAppearanceCalculatesShareAndInitials() {
        let s1 = "Hello team. "
        let s2 = "Let us start. "
        let s3 = "Sounds good. "
        let s4 = "Agreed."
        let text = s1 + s2 + s3 + s4

        let speakers = SpeakerTranscript(
            audioPath: "test.m4a",
            units: [
                .init(length: s1.utf16.count, start: 0, speaker: 3),
                .init(length: s2.utf16.count, start: 2, speaker: 1),
                .init(length: s3.utf16.count, start: 6, speaker: 4),
                .init(length: s4.utf16.count, start: 10, speaker: 3),
            ],
            customNames: [3: "Alice", 1: "张伟"]
        )

        let summary = NoteSpeakerSummary.build(text: text, speakers: speakers, totalDuration: 12)
        #expect(summary.speakers.map(\.id) == [3, 1, 4])
        #expect(summary.speakers.map(\.orderIndex) == [0, 1, 2])
        #expect(summary.speakers[0].name == "Alice")
        #expect(summary.speakers[0].avatarInitial == "A")
        #expect(summary.speakers[1].name == "张伟")
        #expect(summary.speakers[1].avatarInitial == "张")
        #expect(summary.speakers[2].avatarInitial == "4")

        // Durations: speaker 3 = (2-0) + (12-10) = 4s; speaker 1 = (6-2) = 4s; speaker 4 = (10-6) = 4s
        #expect(abs(summary.speakers[0].spokenDuration - 4) < 0.01)
        let totalShare = summary.speakers.reduce(0) { $0 + $1.share }
        #expect(abs(totalShare - 1.0) < 0.0001)

        #expect(summary.firstExcerptSpeaker?.id == 3)
        #expect(summary.firstExcerptText == "Hello team.")
        #expect(summary.turns.count == 4)
    }

    @Test func speakerSummaryMeasuresLastTurnUsingTotalOrFallbackDuration() {
        let s1 = "First part. "
        let s2 = "Second ongoing part."
        let text = s1 + s2
        let speakers = SpeakerTranscript(
            audioPath: "live.m4a",
            units: [
                .init(length: s1.utf16.count, start: 0, speaker: 1),
                .init(length: s2.utf16.count, start: 10, speaker: 2),
            ]
        )

        let summary = NoteSpeakerSummary.build(text: text, speakers: speakers, totalDuration: 25)
        #expect(summary.speakers.count == 2)
        #expect(abs(summary.speakers[0].spokenDuration - 10) < 0.01)
        #expect(abs(summary.speakers[1].spokenDuration - 15) < 0.01)
        #expect(summary.speakers[1].share > 0.5)
    }

    @Test func speakerSummaryBuildsTimedTurnsFromSpansWithoutSpeakers() {
        let s1 = "Hello world. "
        let s2 = "How are you?"
        let text = s1 + s2
        let spans = [
            TranscriptSpan(length: s1.utf16.count, start: 0, end: 3),
            TranscriptSpan(length: s2.utf16.count, start: 4, end: 8),
        ]
        let summary = NoteSpeakerSummary.build(text: text, speakers: nil, spans: spans, totalDuration: 8)
        #expect(summary.speakers.isEmpty)
        #expect(summary.turns.count == 2)
        #expect(summary.turns[0].startTime == 0)
        #expect(summary.turns[1].startTime == 4)
    }

    @MainActor
    @Test func liveSpeakerSummaryUsesTheLatestTranscriptEnd() {
        let first = "First part. "
        let second = "Second part."
        let note = VoiceNote(title: "Recording", audioFilePath: "live.m4a")
        note.setTranscript(first + second, spans: [
            .init(length: first.utf16.count, start: 0, end: 8),
            .init(length: second.utf16.count, start: 10, end: 15),
        ])
        let stored = note.setSpeakerTranscript(.init(
            audioPath: note.audioFilePath,
            units: [
                .init(length: first.utf16.count, start: 0, speaker: 1),
                .init(length: second.utf16.count, start: 10, speaker: 2),
            ]
        ))
        #expect(stored)
        #expect(note.knownDuration == nil)

        let summary = NoteSpeakerSummary.from(note: note)
        #expect(summary.speakers.map(\.spokenDuration) == [10, 5])
    }

    @MainActor
    @Test func speakerShareBarRendersWhenGapsExhaustTheAvailableWidth() {
        let speakers = [1, 2].map {
            NoteSpeakerSummary.Entry(
                id: $0, orderIndex: $0 - 1, name: String($0), avatarInitial: String($0),
                spokenDuration: 5, share: 0.5
            )
        }
        let renderer = ImageRenderer(content: SpeakerShareBar(speakers: speakers).frame(width: 1, height: 4))
        #expect(renderer.cgImage != nil)
    }

    @MainActor
    @Test func onlyTheLibraryWordmarkUsesSerifs() {
        for style in MainScreenStyle.allCases {
            let size: CGFloat = style == .cards ? 34 : 32
            #expect(VoicelyTypography.libraryTitle(style: style) == .system(size: size, weight: .bold, design: .serif))
        }
        #expect(VoicelyTypography.noteTitle(compact: true) == .system(size: 24.5, weight: .bold))
        #expect(VoicelyTypography.noteTitle(compact: false) == .system(size: 30, weight: .bold))
        #expect(VoicelyTypography.rowTitle(style: .cards) == .system(size: 17, weight: .semibold))
        #expect(VoicelyTypography.rowTitle(style: .cards, compact: true) == .system(size: 18, weight: .semibold))
        #expect(VoicelyTypography.rowTitle(style: .list) == .system(size: 16, weight: .semibold))
    }

    @MainActor
    @Test func liveAndSavedSpeakerTextUseTheSameBodyAndSpacing() throws {
        let text = "Hello. 你好。"
        let speakers = SpeakerTranscript(audioPath: "note.m4a", units: [
            .init(length: 7, start: 0, speaker: 1),
            .init(length: 3, start: 1, speaker: 2)
        ])
        let presentation = try #require(SpeakerTranscriptPresentation(
            text: text, speakers: speakers, label: { "Speaker \($0 ?? 0)" }
        ))
        // TextKit substitutes the system's CJK font for Chinese glyphs.
        // Compare with the same words rendered as unstyled system body text.
        let reference = UITextView(usingTextLayoutManager: false)
        reference.attributedText = NSAttributedString(
            string: presentation.text, attributes: [.font: UIFont.preferredFont(forTextStyle: .body)]
        )
        for typography in [TranscriptTypography.standard, .reading] {
            for live in [true, false] {
                let surface = TranscriptSurface(frame: .zero)
                let coordinator = TappableTranscriptView.Coordinator(onSeek: live ? nil : { _ in })
                coordinator.surface = surface
                coordinator.textView = surface.textView
                coordinator.typography = typography
                coordinator.apply(text: text, spans: [], speakerPresentation: presentation,
                                  trimmedRange: nil, cutLines: [], locale: .current,
                                  currentTime: nil, followsPlayback: false)
                let output = try #require(surface.textView.attributedText)
                for word in ["Hello", "你好"] {
                    let index = try #require(output.string.range(of: word)?.lowerBound)
                    let offset = index.utf16Offset(in: output.string)
                    let attributes = output.attributes(at: offset, effectiveRange: nil)
                    let font = try #require(attributes[.font] as? UIFont)
                    let body = try #require(reference.attributedText.attribute(.font, at: offset, effectiveRange: nil) as? UIFont)
                    #expect(font.pointSize == body.pointSize)
                    #expect(font.fontName == body.fontName)
                    #expect((attributes[.paragraphStyle] as? NSParagraphStyle)?.lineSpacing == 6)
                }
                #expect(output.string.contains("Speaker 1\nHello"))
                #expect(output.string.contains("Speaker 2\n你好"))
            }
        }
    }
}
