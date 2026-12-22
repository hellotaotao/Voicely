//
//  VoicelyFonts.swift
//  Voicely
//

import SwiftUI

enum VoicelyTypography {
    static func libraryTitle(style: MainScreenStyle) -> Font {
        .system(size: style == .cards ? 34 : 32, weight: .bold, design: .serif)
    }

    static func noteTitle(compact: Bool) -> Font {
        .system(size: compact ? 24.5 : 30, weight: .bold)
    }

    static func rowTitle(style: MainScreenStyle, compact: Bool = false) -> Font {
        switch style {
        case .cards:
            return .system(size: compact ? 18 : 17, weight: .semibold)
        case .list:
            return .system(size: 16, weight: .semibold)
        }
    }
}
