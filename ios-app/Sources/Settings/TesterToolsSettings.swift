import Foundation

enum TesterToolsSettings {
    static let key = "testerToolsEnabled"
    static let defaultValue = true

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}
