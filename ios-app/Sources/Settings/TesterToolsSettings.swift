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

enum BuildChannel {
    static let isStore: Bool = isStore(debug: isDebug, receiptName: Bundle.main.appStoreReceiptURL?.lastPathComponent)

    static var isDebug: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    static func isStore(debug: Bool, receiptName: String?) -> Bool {
        !debug && receiptName != "sandboxReceipt"
    }
}
