import Foundation

enum PhotoTourSettings {
    static let afterRoomKey = "photoTourAfterRoomEnabled"
    static let afterRoomDefault = true

    static func afterRoom(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: afterRoomKey) as? Bool ?? afterRoomDefault
    }

    static func showsStep(photosAfterRoom: Bool, walkthrough: Bool) -> Bool {
        photosAfterRoom || walkthrough
    }
}
