import Foundation

struct StoredCapture: Identifiable, Equatable {
    let url: URL
    let createdAt: Date?
    let sessionId: String?
    let propertyId: String?
    let unitId: String?
    let bytes: Int64
    let frames: Int

    var id: String { url.lastPathComponent }
}

enum ServerCopy: Equatable {
    case onServer
    case notOnServer
    case unknown
}

enum CaptureStorage {
    static let unlinkedProperty = "Not linked to a scan"
    static let unlinkedUnit = "Other captures"

    struct UnitGroup: Identifiable, Equatable {
        let unit: String
        let captures: [StoredCapture]

        var id: String { unit }
        var bytes: Int64 { captures.reduce(0) { $0 + $1.bytes } }
    }

    struct PropertyGroup: Identifiable, Equatable {
        let property: String
        let units: [UnitGroup]

        var id: String { property }
        var bytes: Int64 { units.reduce(0) { $0 + $1.bytes } }
        var count: Int { units.reduce(0) { $0 + $1.captures.count } }
    }

    static func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func folderBytes(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: []) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in walker {
            guard let values = try? item.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    static func load(history: [ScanHistoryEntry]) -> [StoredCapture] {
        let folders: [URL]
        do {
            folders = try LidarCaptureLibrary.captures()
        } catch {
            DiagnosticsLog.shared.record("Stored captures could not be listed: \(error.localizedDescription)", category: .error)
            return []
        }
        var bySession: [String: ScanHistoryEntry] = [:]
        for entry in history where bySession[entry.sessionId] == nil {
            bySession[entry.sessionId] = entry
        }
        return folders.map { url -> StoredCapture in
            let manifest = try? LidarCaptureLibrary.manifest(at: url)
            let entry = manifest?.sessionId.flatMap { bySession[$0] }
            return StoredCapture(
                url: url,
                createdAt: manifest.flatMap { LidarCaptureLibrary.date($0.createdAt) },
                sessionId: manifest?.sessionId,
                propertyId: entry?.propertyId,
                unitId: entry?.unitId,
                bytes: folderBytes(url),
                frames: manifest.map { $0.stats.frames + ($0.stats.depthOnlyFrames ?? 0) } ?? 0
            )
        }
    }

    static func grouped(_ captures: [StoredCapture]) -> [PropertyGroup] {
        var properties: [String: [String: [StoredCapture]]] = [:]
        for capture in captures {
            let property = capture.propertyId ?? unlinkedProperty
            let unit = capture.propertyId == nil ? unlinkedUnit : (capture.unitId ?? unlinkedUnit)
            properties[property, default: [:]][unit, default: []].append(capture)
        }
        let groups = properties.map { property, units -> PropertyGroup in
            let unitGroups = units
                .map { UnitGroup(unit: $0.key, captures: $0.value.sorted(by: newestFirst)) }
                .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.unit < $1.unit }
            return PropertyGroup(property: property, units: unitGroups)
        }
        return groups.sorted { a, b in
            let aUnlinked = a.property == unlinkedProperty
            let bUnlinked = b.property == unlinkedProperty
            if aUnlinked != bUnlinked { return bUnlinked }
            return a.bytes != b.bytes ? a.bytes > b.bytes : a.property < b.property
        }
    }

    private static func newestFirst(_ a: StoredCapture, _ b: StoredCapture) -> Bool {
        switch (a.createdAt, b.createdAt) {
        case let (x?, y?):
            return x != y ? x > y : a.id > b.id
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            return a.id > b.id
        }
    }

    @MainActor
    static func blocker(for capture: StoredCapture) -> String? {
        if CaptureActivity.isRunning {
            return "A capture is running. Finish it first, then delete."
        }
        if let holder = HeavyBuildLock.shared.holder {
            return "Wait until \(holder.name) is done, then delete."
        }
        if let status = WebTourAutoPublisher.shared.status, status.capture == capture.id, status.isWorking {
            return "This capture is being sent now. Wait until it is sent, then delete."
        }
        return nil
    }

    static func confirmTitle(_ copy: ServerCopy) -> String {
        copy == .onServer ? "Delete this capture from the phone?" : "Delete the only copy?"
    }

    static func confirmButton(_ copy: ServerCopy) -> String {
        copy == .onServer ? "Delete" : "Delete only copy"
    }

    static let webTourModelNote = "The web tour keeps its 3D model from this capture. A newer capture will not replace it until you open View 3D mesh, Photo, and tap Send."

    static func confirmMessage(bytes: Int64, copy: ServerCopy, ownsWebTourModel: Bool = false) -> String {
        let base = baseMessage(bytes: bytes, copy: copy)
        return ownsWebTourModel ? base + " " + webTourModelNote : base
    }

    private static func baseMessage(bytes: Int64, copy: ServerCopy) -> String {
        let size = sizeText(bytes)
        switch copy {
        case .onServer:
            return "This frees \(size) on this phone. The capture stays on the server, and the scan, its floor plan and its photos are not touched. This cannot be undone."
        case .notOnServer:
            return "This capture is not on the server. Deleting it removes the only copy, so the 3D model cannot be built from it later. The floor plan and photos of the scan stay. This frees \(size). This cannot be undone."
        case .unknown:
            return "The app could not check whether the server has this capture. If it does not, deleting it removes the only copy and the 3D model cannot be built from it later. The floor plan and photos of the scan stay. This frees \(size). This cannot be undone."
        }
    }

    static func serverCopy(matching serverCapture: LidarCaptureInfo?, capture: StoredCapture) -> ServerCopy {
        guard let serverCapture else { return .notOnServer }
        guard let name = serverCapture.capture, !name.isEmpty else { return .unknown }
        return name == capture.id ? .onServer : .notOnServer
    }

    static func serverCopy(of capture: StoredCapture) async -> ServerCopy {
        guard let sessionId = capture.sessionId else { return .unknown }
        let token = await MainActor.run { ScanHistoryStore.shared.all().first { $0.sessionId == sessionId }?.accessToken }
        guard let token, !token.isEmpty else { return .unknown }
        do {
            let info = try await ScanServiceClient().lidarCaptureOnServer(sessionId: sessionId, accessToken: token)
            return serverCopy(matching: info, capture: capture)
        } catch {
            DiagnosticsLog.shared.record("Could not check the server copy of capture \(capture.id): \(error.localizedDescription)", category: .error)
            return .unknown
        }
    }

    static func delete(_ capture: StoredCapture) throws {
        let parent = capture.url.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard parent == LidarCaptureLibrary.rootDirectory.resolvingSymlinksInPath().path else {
            throw PlainError(message: "This folder is not a stored capture, so it was not deleted.")
        }
        try FileManager.default.removeItem(at: capture.url)
        MeshPhotoBuildLog.forget(capture: capture.url)
        DiagnosticsLog.shared.record("Capture \(capture.id) deleted from the phone, \(sizeText(capture.bytes)) freed", category: .state)
    }
}
