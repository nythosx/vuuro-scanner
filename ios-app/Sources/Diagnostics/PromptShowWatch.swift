import Foundation

@MainActor
final class PromptShowWatch {
    nonisolated static let defaultTimeoutNanoseconds: UInt64 = 8_000_000_000

    private let timeoutNanoseconds: UInt64
    private let report: @MainActor (String) -> Void
    private var pending: Task<Void, Never>?

    init(
        timeoutNanoseconds: UInt64 = PromptShowWatch.defaultTimeoutNanoseconds,
        report: @escaping @MainActor (String) -> Void = { DiagnosticsLog.shared.record($0, category: .error, flush: true) }
    ) {
        self.timeoutNanoseconds = timeoutNanoseconds
        self.report = report
    }

    var isWaiting: Bool { pending != nil }

    func asked(_ name: String, fallback: (@MainActor () -> Void)? = nil) {
        pending?.cancel()
        let timeout = timeoutNanoseconds
        pending = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: timeout)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            let seconds = Double(timeout) / 1_000_000_000
            if let fallback {
                self.report(String(format: "%@ was asked but did not appear within %.0f s, went on without it", name, seconds))
                fallback()
            } else {
                self.report(String(format: "%@ was asked but did not appear within %.0f s", name, seconds))
            }
        }
    }

    func shown(_ name: String) {
        pending?.cancel()
        pending = nil
        DiagnosticsLog.shared.record("\(name) shown", category: .state)
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}
