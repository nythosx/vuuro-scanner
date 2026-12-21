import Foundation

struct PendingUploadState: Codable {
    var session: ScanSessionResponse?
    let identity: ScanIdentity
    var captures: [PendingCapture]
    var skippedAt: Date? = nil
    var pendingRescan: StoredRescanChoice? = nil
    var captureGroupId: String? = nil
    var replacesAllRooms: Bool? = nil

    struct PendingCapture: Codable {
        let idempotencyKey: String
        let bodyJSON: Data
    }
}

enum PendingUploadStore {
    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VuuroScan", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pending_upload.json")
    }

    static func save(_ state: PendingUploadState) {
        let url = fileURL
        do {
            let data = try JSONEncoder().encode(state)
            try data.write(to: url, options: .atomic)
        } catch {
            DiagnosticsLog.shared.record("Pending upload save failed, it will not survive the app closing: \(error.localizedDescription)", category: .error, flush: true)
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

    static func load() -> PendingUploadState? {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(PendingUploadState.self, from: data)
        } catch {
            DiagnosticsLog.shared.record("Pending upload could not be read back, the saved state is ignored: \(error.localizedDescription)", category: .error)
            return nil
        }
    }

    static func markSkipped() {
        guard var state = load() else { return }
        state.skippedAt = Date()
        save(state)
    }

    static func clear() {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            DiagnosticsLog.shared.record("Pending upload could not be cleared: \(error.localizedDescription)", category: .error)
        }
    }
}
