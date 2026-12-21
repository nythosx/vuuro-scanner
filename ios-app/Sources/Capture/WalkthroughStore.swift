import Foundation

struct WalkthroughState: Codable {
    let identity: ScanIdentity
    var session: ScanSessionResponse?
    var rooms: [StoredRoom]
    var startedAt: Date
    var pendingRescan: StoredRescanChoice? = nil
    var captureGroupId: String? = nil
    var earlySession: ScanSessionResponse? = nil
    var earlyRoomKeys: [Int: EarlyRoomKey]? = nil

    struct StoredRoom: Codable {
        let exportJSON: Data
        let floor: String?
        let label: String
    }
}

enum WalkthroughStore {
    static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VuuroScan", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("walkthrough.json")
    }

    static func save(_ state: WalkthroughState) {
        let url = fileURL
        do {
            let data = try JSONEncoder().encode(state)
            try data.write(to: url, options: .atomic)
        } catch {
            DiagnosticsLog.shared.record("Multi-room scan progress save failed, it will not survive the app closing: \(error.localizedDescription)", category: .error, flush: true)
            return
        }
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    static func load() -> WalkthroughState? {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(WalkthroughState.self, from: data)
        } catch {
            DiagnosticsLog.shared.record("Multi-room scan progress could not be read back, the saved state is ignored: \(error.localizedDescription)", category: .error)
            return nil
        }
    }

    static func clear() {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            DiagnosticsLog.shared.record("Multi-room scan progress could not be cleared: \(error.localizedDescription)", category: .error)
        }
    }
}
