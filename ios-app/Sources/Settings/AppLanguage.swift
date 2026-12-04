
import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case dutch = "nl"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "System default"
        case .english: return "English"
        case .dutch: return "Nederlands"
        }
    }

    var locale: Locale? {
        switch self {
        case .system: return nil
        case .english: return Locale(identifier: "en")
        case .dutch: return Locale(identifier: "nl")
        }
    }
}

enum AppLanguageSettings {
    static let storageKey = "appLanguage"
    static let dutchEnabled = false

    static var current: AppLanguage {
        language(for: UserDefaults.standard.string(forKey: storageKey))
    }

    static func language(for raw: String?, dutchEnabled: Bool = Self.dutchEnabled) -> AppLanguage {
        guard dutchEnabled else { return .english }
        return AppLanguage(rawValue: raw ?? AppLanguage.system.rawValue) ?? .system
    }

    static func locale(for raw: String?) -> Locale {
        language(for: raw).locale ?? Locale.autoupdatingCurrent
    }

    static var effectiveLocale: Locale {
        current.locale ?? Locale.autoupdatingCurrent
    }

    static var exportLanguageCode: String {
        exportLanguageCode(for: current, preferredLocalizations: Bundle.main.preferredLocalizations)
    }

    static func exportLanguageCode(for language: AppLanguage, preferredLocalizations: [String]) -> String {
        switch language {
        case .english:
            return "en"
        case .dutch:
            return "nl"
        case .system:
            return preferredLocalizations.first?.lowercased().hasPrefix("nl") == true ? "nl" : "en"
        }
    }
}

func vuuroLocalized(_ key: String) -> String {
    if AppLanguageSettings.current != .system,
       let path = Bundle.main.path(forResource: AppLanguageSettings.current.rawValue, ofType: "lproj"),
       let bundle = Bundle(path: path) {
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
    return Bundle.main.localizedString(forKey: key, value: key, table: nil)
}
