import Foundation

/// The same canonical/pending messages as Rust, extracted at build time for offline chrome.
enum NativeText {
    private static let catalogues: [String: [String: String]] = {
        guard let url = Bundle.main.url(forResource: "ipados-foundation", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let result = try? JSONDecoder().decode([String: [String: String]].self, from: data)
        else { return [:] }
        return result
    }()

    // Apple adds script tags to preferred languages. Resolve the script before
    // considering the region so zh-Hans-TW still uses Simplified Chinese.
    static func catalogueIDs(for identifier: String) -> [String] {
        let language = Locale.Language(identifier: identifier)
        guard let base = language.languageCode?.identifier else { return [] }
        if base == "zh" { return language.script?.identifier == "Hant" ? ["zh-TW", "zh"] : ["zh"] }
        if let region = language.region?.identifier { return [base + "-" + region, base] }
        return [base]
    }

    private static let preferred = (Locale.preferredLanguages.flatMap(catalogueIDs) + ["en"]).compactMap { catalogues[$0] }

    static func value(_ key: String) -> String {
        for catalogue in preferred {
            if let value = catalogue[key] { return value }
        }
        return key
    }
}
