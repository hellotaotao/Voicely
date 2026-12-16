//
//  MainScreenStyle.swift
//  Voicely
//

import Foundation

enum MainScreenStyle: String, CaseIterable, Identifiable {
    case cards
    case list

    static let storageKey = "mainScreenStyle"

    var id: String { rawValue }
}
