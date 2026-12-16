//
//  NoteDateGrouping.swift
//  Voicely
//

import Foundation

enum NoteDateBucket: String, CaseIterable, Identifiable {
    case today
    case yesterday
    case thisWeek
    case earlier

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today:
            return String(localized: "Today")
        case .yesterday:
            return String(localized: "Yesterday")
        case .thisWeek:
            return String(localized: "This Week")
        case .earlier:
            return String(localized: "Earlier")
        }
    }
}

struct NoteDateSection: Identifiable {
    let bucket: NoteDateBucket
    let notes: [VoiceNote]

    var id: NoteDateBucket { bucket }
}

enum NoteDateGrouping {
    static func bucket(
        for timestamp: Date,
        style: MainScreenStyle,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> NoteDateBucket {
        if calendar.isDate(timestamp, inSameDayAs: now) {
            return .today
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(timestamp, inSameDayAs: yesterday) {
            return .yesterday
        }
        if style == .list {
            let startOfToday = calendar.startOfDay(for: now)
            if let weekStart = calendar.date(byAdding: .day, value: -6, to: startOfToday),
               timestamp >= weekStart,
               timestamp <= now {
                return .thisWeek
            }
        }
        return .earlier
    }

    static func sections(
        for notes: [VoiceNote],
        style: MainScreenStyle,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [NoteDateSection] {
        var grouped: [NoteDateBucket: [VoiceNote]] = [:]
        for note in notes {
            let b = bucket(for: note.timestamp, style: style, now: now, calendar: calendar)
            grouped[b, default: []].append(note)
        }
        return NoteDateBucket.allCases.compactMap { bucket in
            guard let items = grouped[bucket], !items.isEmpty else { return nil }
            return NoteDateSection(bucket: bucket, notes: items)
        }
    }
}
