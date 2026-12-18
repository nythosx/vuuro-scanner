import Foundation

enum TesterToolsSettings {
    static let key = "testerToolsEnabled"
    static let defaultValue = true

    static var isAvailable: Bool {
        !BuildChannel.isStore
    }

    static var isEnabled: Bool {
        get { isAvailable && (UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

enum WalkthroughSettings {
    static let key = "walkthroughCaptureEnabled"

    static var isAvailable: Bool {
        !BuildChannel.isStore
    }

    static func isOn(_ stored: Bool) -> Bool {
        isAvailable && stored
    }
}

enum BuildChannel {
    static var isStore: Bool {
        #if APP_STORE
        return true
        #else
        return false
        #endif
    }

    static var isDebug: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
}
