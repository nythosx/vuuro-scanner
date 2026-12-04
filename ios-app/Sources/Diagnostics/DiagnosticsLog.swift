
import Foundation

struct DiagnosticsLogEntry: Identifiable {
    enum Category: String {
        case info = "INFO"
        case error = "ERROR"
        case state = "STATE"
        case instruction = "INSTRUCTION"
        case request = "REQUEST"
    }

    let id = UUID()
    let timestamp: Date
    let category: Category
    let message: String
}

final class DiagnosticsLog: ObservableObject {
    static let shared = DiagnosticsLog()

    @MainActor @Published private(set) var entries: [DiagnosticsLogEntry] = []

    private let maxEntries = 1500
    private let store: DiagnosticsLogStore
    private let writer = DispatchQueue(label: "com.vuuro.scan.diagnostics-log")

    private init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics", isDirectory: true)
        store = DiagnosticsLogStore(url: directory.appendingPathComponent("activity.log"), maxLines: 1500, maxBytes: 800_000)
        let restored = store.load().map {
            DiagnosticsLogEntry(timestamp: $0.timestamp, category: DiagnosticsLogEntry.Category(rawValue: $0.category) ?? .info, message: $0.message)
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.entries = restored + self.entries
        }
        record(BuildInfo.summary, category: .info)
    }

    nonisolated func record(_ rawMessage: String, category: DiagnosticsLogEntry.Category, flush: Bool = false) {
        let message = DiagnosticsRedactor.redact(rawMessage)
        #if DEBUG
        print("[VuuroScan][\(category.rawValue)] \(message)")
        #endif
        let entry = DiagnosticsLogEntry(timestamp: Date(), category: category, message: message)
        let line = DiagnosticsLogStore.Line(timestamp: entry.timestamp, category: category.rawValue, message: message)
        let store = store
        if flush {
            writer.sync { store.append(line) }
        } else {
            writer.async { store.append(line) }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.entries.append(entry)
            if self.entries.count > self.maxEntries {
                self.entries.removeFirst(self.entries.count - self.maxEntries)
            }
        }
    }
}
