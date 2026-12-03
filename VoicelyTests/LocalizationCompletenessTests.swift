import Foundation
import Testing

/// Every string in the app's string catalogs has to be translated into every
/// language the app ships. Build 20 shipped the speaker-label strings in Chinese
/// only, so Spanish, French, German, Japanese, Korean and Portuguese users saw
/// "Speaker 1" and "Uncertain" in English.
struct LocalizationCompletenessTests {
    private static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let catalogs = [
        "Voicely/Localizable.xcstrings",
        "VoicelyWidgets/Localizable.xcstrings",
    ]

    private static let languages: Set<String> = [
        "de", "es", "fr", "ja", "ko", "pt-BR", "zh-HK", "zh-Hans", "zh-Hant",
    ]

    @Test(arguments: catalogs)
    func everyStringIsTranslatedIntoEveryLanguage(catalog: String) throws {
        let data = try Data(contentsOf: Self.repositoryRoot.appendingPathComponent(catalog))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: [String: Any]])

        var incomplete: [String] = []
        for (key, entry) in strings where !key.isEmpty {
            if entry["shouldTranslate"] as? Bool == false { continue }
            let localizations = entry["localizations"] as? [String: Any] ?? [:]
            let missing = Self.languages.subtracting(localizations.keys)
            if !missing.isEmpty {
                incomplete.append("\(key) — missing \(missing.sorted().joined(separator: ", "))")
            }
        }
        #expect(incomplete.isEmpty, "\(incomplete.count) untranslated in \(catalog):\n\(incomplete.sorted().joined(separator: "\n"))")
    }
}
