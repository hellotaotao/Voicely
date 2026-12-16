//
//  VoicelyFonts.swift
//  Voicely
//

import CoreText
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum SerifLanguageScript: Equatable {
    case simplifiedChinese
    case traditionalChinese
    case japanese
    case latin
    case other

    static var current: SerifLanguageScript {
        let code = Bundle.main.preferredLocalizations.first ?? Locale.current.identifier
        return script(forLanguageIdentifier: code)
    }

    static func script(forLanguageIdentifier identifier: String) -> SerifLanguageScript {
        let normalized = identifier.lowercased().replacingOccurrences(of: "_", with: "-")
        if normalized.hasPrefix("zh-hant")
            || normalized.hasPrefix("zh-hk")
            || normalized.hasPrefix("zh-tw")
            || normalized.hasPrefix("zh-mo") {
            return .traditionalChinese
        }
        if normalized.hasPrefix("zh") {
            return .simplifiedChinese
        }
        if normalized.hasPrefix("ja") {
            return .japanese
        }

        let base = normalized.split(separator: "-").first.map(String.init) ?? normalized
        if latinLanguageCodes.contains(base) {
            return .latin
        }
        return .other
    }

    private static let latinLanguageCodes: Set<String> = [
        "en", "fr", "de", "es", "pt", "tr", "it", "nl", "sv", "da", "no", "nb", "nn",
        "fi", "pl", "cs", "ro", "hu", "vi", "id", "ms", "ca", "hr", "sk", "sl", "et",
        "lv", "lt", "is", "ga", "cy", "mt", "sq", "eu", "gl", "af", "sw", "tl"
    ]
}

@MainActor
final class SerifFontLoader: ObservableObject {
    static let shared = SerifFontLoader()

    @Published private(set) var revision: Int = 0
    private var inFlightScripts: Set<SerifLanguageScript> = []

    private init() {}

    func ensureLoadedIfNeeded(for script: SerifLanguageScript) {
        guard script == .simplifiedChinese || script == .traditionalChinese else { return }
        guard !inFlightScripts.contains(script) else { return }
        let postScriptNames = Self.postScriptNames(for: script)
        if postScriptNames.allSatisfy(Self.isFontAvailable) {
            return
        }
        inFlightScripts.insert(script)

        var descriptors = postScriptNames.map { name in
            CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: name] as CFDictionary)
        }
        let familyName = script == .traditionalChinese ? "Songti TC" : "Songti SC"
        descriptors.append(
            CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: familyName] as CFDictionary)
        )

        CTFontDescriptorMatchFontDescriptorsWithProgressHandler(descriptors as CFArray, nil) { state, _ in
            switch state {
            case .didMatch:
                Task { @MainActor [weak self] in
                    self?.revision &+= 1
                }
            case .didFinish:
                Task { @MainActor [weak self] in
                    self?.inFlightScripts.remove(script)
                    self?.revision &+= 1
                }
            case .didFailWithError:
                Task { @MainActor [weak self] in
                    self?.inFlightScripts.remove(script)
                }
            default:
                break
            }
            return true
        }
    }

    nonisolated static func postScriptNames(for script: SerifLanguageScript) -> [String] {
        switch script {
        case .simplifiedChinese:
            return ["STSongti-SC-Black", "STSongti-SC-Bold", "STSongti-SC-Regular"]
        case .traditionalChinese:
            return ["STSongti-TC-Bold", "STSongti-TC-Regular"]
        case .japanese:
            return ["HiraMinProN-W6", "HiraMinProN-W3"]
        case .latin, .other:
            return []
        }
    }

    nonisolated static func isFontAvailable(_ postScriptName: String) -> Bool {
        #if canImport(UIKit)
        return UIFont(name: postScriptName, size: 17) != nil
        #else
        return false
        #endif
    }
}

enum VoicelyTypography {
    @MainActor
    static func serifFont(
        size: CGFloat,
        weight: Font.Weight,
        script: SerifLanguageScript? = nil,
        loader: SerifFontLoader = .shared
    ) -> Font {
        let resolvedScript = script ?? .current
        switch resolvedScript {
        case .simplifiedChinese:
            let candidates: [String] = switch weight {
            case .bold, .heavy, .black:
                ["STSongti-SC-Black", "STSongti-SC-Bold"]
            case .semibold, .medium:
                ["STSongti-SC-Bold", "STSongti-SC-Regular"]
            default:
                ["STSongti-SC-Regular"]
            }
            if let name = candidates.first(where: SerifFontLoader.isFontAvailable) {
                return .custom(name, size: size)
            }
            loader.ensureLoadedIfNeeded(for: .simplifiedChinese)
            return .system(size: size, weight: weight)

        case .traditionalChinese:
            let candidates: [String] = switch weight {
            case .bold, .heavy, .black, .semibold, .medium:
                ["STSongti-TC-Bold", "STSongti-TC-Regular"]
            default:
                ["STSongti-TC-Regular"]
            }
            if let name = candidates.first(where: SerifFontLoader.isFontAvailable) {
                return .custom(name, size: size)
            }
            loader.ensureLoadedIfNeeded(for: .traditionalChinese)
            return .system(size: size, weight: weight)

        case .japanese:
            let candidates: [String] = switch weight {
            case .bold, .heavy, .black, .semibold, .medium:
                ["HiraMinProN-W6", "HiraMinProN-W3"]
            default:
                ["HiraMinProN-W3"]
            }
            if let name = candidates.first(where: SerifFontLoader.isFontAvailable) {
                return .custom(name, size: size)
            }
            return .system(size: size, weight: weight)

        case .latin:
            return .system(size: size, weight: weight, design: .serif)

        case .other:
            return .system(size: size, weight: weight)
        }
    }

    @MainActor
    static func libraryTitle(style: MainScreenStyle) -> Font {
        switch style {
        case .cards:
            // The Latin wordmark stays serif even while the script-specific font downloads.
            return .system(size: 34, weight: .bold, design: .serif)
        case .list:
            return .system(size: 32, weight: .bold)
        }
    }

    @MainActor
    static func recordingTitle(style: MainScreenStyle) -> Font {
        switch style {
        case .cards:
            return serifFont(size: 28, weight: .bold)
        case .list:
            return .system(size: 22, weight: .bold)
        }
    }

    @MainActor
    static func rowTitle(style: MainScreenStyle) -> Font {
        switch style {
        case .cards:
            return serifFont(size: 17, weight: .semibold)
        case .list:
            return .system(size: 16, weight: .semibold)
        }
    }

    @MainActor
    static func recordingTranscriptBody(style: MainScreenStyle) -> Font {
        switch style {
        case .cards:
            return serifFont(size: 17, weight: .regular)
        case .list:
            return .system(size: 16, weight: .regular)
        }
    }
}
