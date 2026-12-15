import Foundation

enum ScanReportLog {
    static func objectChange(_ change: PendingObjectChange?, waiting: Int) -> String {
        let what: String
        if let change {
            if change.delete == true {
                what = "item removed"
            } else if let excluded = change.excluded {
                what = excluded ? "item turned off" : "item turned on"
            } else if change.customNameChanged {
                what = "item renamed"
            } else {
                what = "item changed"
            }
        } else {
            what = "item change undone"
        }
        return "Scan report: \(what), \(waiting) change\(waiting == 1 ? "" : "s") waiting to save"
    }
}
