import Foundation

enum StallReport {
    static let thresholdMS = 250
    static let maxLinesPerLaunch = 60
    static let limitReachedText = "Screen freezes: \(maxLinesPerLaunch) logged, further freezes in this app session are not logged"

    static func line(delayMS: Int, screen: String, heat: String) -> String? {
        guard delayMS >= thresholdMS else { return nil }
        return "Screen froze for \(delayMS) ms on \(screen), heat \(heat)"
    }
}

final class MainThreadStallWatch: @unchecked Sendable {
    static let shared = MainThreadStallWatch()

    private let queue = DispatchQueue(label: "com.vuuro.scan.stallwatch", qos: .utility)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var pingOut = false
    private var generation = 0
    private var linesWritten = 0

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard timer == nil else { return }
        generation += 1
        pingOut = false
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100), leeway: .milliseconds(20))
        source.setEventHandler { [weak self] in
            self?.tick()
        }
        timer = source
        source.resume()
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        pingOut = false
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        lock.lock()
        guard !pingOut else {
            lock.unlock()
            return
        }
        pingOut = true
        let sent = generation
        lock.unlock()
        let sentAt = CFAbsoluteTimeGetCurrent()
        DispatchQueue.main.async { [weak self] in
            self?.arrived(sentAt: sentAt, generation: sent)
        }
    }

    private func arrived(sentAt: CFAbsoluteTime, generation sent: Int) {
        let delayMS = Int(((CFAbsoluteTimeGetCurrent() - sentAt) * 1000).rounded())
        lock.lock()
        guard sent == generation else {
            lock.unlock()
            return
        }
        pingOut = false
        guard delayMS >= StallReport.thresholdMS, linesWritten <= StallReport.maxLinesPerLaunch else {
            lock.unlock()
            return
        }
        linesWritten += 1
        let reachedLimit = linesWritten > StallReport.maxLinesPerLaunch
        lock.unlock()
        if reachedLimit {
            DiagnosticsLog.shared.record(StallReport.limitReachedText, category: .info)
            return
        }
        let screen = MainActor.assumeIsolated { CrashWatch.shared.currentScreen }
        let heat = MemoryProbe.thermalName(ProcessInfo.processInfo.thermalState)
        guard let text = StallReport.line(delayMS: delayMS, screen: screen, heat: heat) else { return }
        DiagnosticsLog.shared.record(text, category: .info)
    }
}
