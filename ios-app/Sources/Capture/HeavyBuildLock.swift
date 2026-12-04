import Foundation
import os

@MainActor
final class HeavyBuildLock {
    static let shared = HeavyBuildLock()

    struct Holder: Equatable {
        let id: UUID
        let name: String
    }

    private(set) var holder: Holder?

    func tryAcquire(_ name: String) -> UUID? {
        guard holder == nil else { return nil }
        let id = UUID()
        holder = Holder(id: id, name: name)
        return id
    }

    func acquire(_ name: String, onWait: (String) -> Void) async throws -> UUID {
        var waitingFor: String?
        while true {
            try Task.checkCancellation()
            if let id = tryAcquire(name) { return id }
            if let holder, holder.name != waitingFor {
                waitingFor = holder.name
                onWait(holder.name)
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    func release(_ id: UUID) {
        guard holder?.id == id else { return }
        holder = nil
    }
}

@MainActor
enum CaptureActivity {
    private final class Owner {
        weak var value: AnyObject?

        init(_ value: AnyObject) {
            self.value = value
        }
    }

    private static var owners: [ObjectIdentifier: Owner] = [:]

    static var isRunning: Bool {
        owners = owners.filter { $0.value.value != nil }
        return !owners.isEmpty
    }

    static func started(_ owner: AnyObject) {
        owners[ObjectIdentifier(owner)] = Owner(owner)
    }

    static func stopped(_ owner: AnyObject) {
        owners[ObjectIdentifier(owner)] = nil
    }
}

struct BuildLaterError: Error {
    let message: String
}

enum HeavyBuildGuard {
    enum Block: Equatable {
        case hot
        case lowMemory(megabytes: Int)

        var text: String {
            switch self {
            case .hot:
                return "the phone is too warm"
            case .lowMemory(let megabytes):
                return "the phone has only \(megabytes) MB of memory free"
            }
        }
    }

    static let minimumMemoryBytes = 450 * 1_048_576

    static let later = "3D builds later."

    static func captureRunning(step: String) -> String {
        "\(later) \(step) starts when the capture is finished."
    }

    static func refusal(_ block: Block, step: String) -> String {
        switch block {
        case .hot:
            return "\(later) \(step) did not start now. Let the phone cool down, then try again."
        case .lowMemory:
            return "\(later) \(step) did not start now. Close the 3D view and open it again, then try again."
        }
    }

    static func block(available: Int, thermal: ProcessInfo.ThermalState) -> Block? {
        if thermal == .serious || thermal == .critical {
            return .hot
        }
        if available > 0 && available < minimumMemoryBytes {
            return .lowMemory(megabytes: available / 1_048_576)
        }
        return nil
    }

    static func current() -> Block? {
        block(available: Int(os_proc_available_memory()), thermal: ProcessInfo.processInfo.thermalState)
    }
}

enum WebTourModelOwners {
    static let key = "webTourModelOwners"

    static func capture(for sessionId: String, defaults: UserDefaults = .standard) -> String? {
        (defaults.dictionary(forKey: key) as? [String: String])?[sessionId]
    }

    static func set(_ capture: String, for sessionId: String, defaults: UserDefaults = .standard) {
        var owners = (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
        owners[sessionId] = capture
        defaults.set(owners, forKey: key)
    }

    static func keepReason(sessionId: String, capture: String, captureRooms: Int, planRooms: Int, defaults: UserDefaults = .standard) -> String? {
        if let owner = Self.capture(for: sessionId, defaults: defaults), owner != capture {
            return "The web tour keeps the 3D model of an earlier capture of this scan. Open View 3D mesh, Photo, and tap Send to replace it."
        }
        if planRooms > max(captureRooms, 1) {
            return "This capture has \(captureRooms) of the \(planRooms) rooms of the scan, so the web tour keeps its 3D model. Open View 3D mesh, Photo, and tap Send to replace it."
        }
        return nil
    }
}
