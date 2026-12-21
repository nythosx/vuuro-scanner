import Foundation

enum LidarWork: String, CaseIterable, Codable {
    case mainLoop = "main_loop"
    case meshCopy = "mesh_copy"
    case coverage
    case photos
    case depth
    case meshSave = "mesh_save"
    case liveMesh = "live_mesh"

    var label: String {
        switch self {
        case .mainLoop: return "main loop"
        case .meshCopy: return "mesh copy"
        case .coverage: return "coverage map"
        case .photos: return "photos"
        case .depth: return "depth"
        case .meshSave: return "mesh saves"
        case .liveMesh: return "live mesh"
        }
    }
}

final class LidarWorkMeter: @unchecked Sendable {
    static let shared = LidarWorkMeter()

    private let lock = NSLock()
    private var seconds: [LidarWork: Double] = [:]

    static func threadSeconds() -> Double {
        var spec = timespec()
        guard clock_gettime(CLOCK_THREAD_CPUTIME_ID, &spec) == 0 else { return 0 }
        return Double(spec.tv_sec) + Double(spec.tv_nsec) / 1_000_000_000
    }

    func add(_ work: LidarWork, since start: Double) {
        let spent = Self.threadSeconds() - start
        guard spent.isFinite, spent > 0 else { return }
        lock.lock()
        seconds[work, default: 0] += spent
        lock.unlock()
    }

    func reset() {
        lock.lock()
        seconds = [:]
        lock.unlock()
    }

    func read() -> [LidarWork: Double] {
        lock.lock()
        defer { lock.unlock() }
        return seconds
    }

    static func summary(_ spent: [LidarWork: Double], cpuSeconds: Double?) -> String {
        let parts = LidarWork.allCases.map { "\($0.label) \(String(format: "%.1f", spent[$0] ?? 0)) s" }
        let ours = LidarWork.allCases.filter { $0 != .meshCopy }.reduce(0) { $0 + (spent[$1] ?? 0) }
        let total = cpuSeconds.map { String(format: "%.0f s", $0) } ?? "not known"
        let share = cpuSeconds.flatMap { $0 > 0 ? " (\(Int((ours / $0 * 100).rounded()))%)" : nil } ?? ""
        return "our work \(String(format: "%.1f", ours)) s\(share) of the app's \(total) CPU: \(parts.joined(separator: ", "))"
    }

    static func keyed(_ spent: [LidarWork: Double]) -> [String: Double] {
        var out: [String: Double] = [:]
        for (work, value) in spent { out[work.rawValue] = (value * 10).rounded() / 10 }
        return out
    }
}
