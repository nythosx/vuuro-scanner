import Foundation
import MetricKit
import os
import UIKit

struct SessionMarker: Codable, Equatable {
    var startedAt: Date
    var updatedAt: Date
    var appVersion: String
    var commit: String
    var screen: String
    var step: String
    var sessionId: String?
    var freeMemoryMB: Int?
    var lowestFreeMemoryMB: Int?
    var inBackground: Bool
    var appMemoryMB: Int? = nil
    var highestAppMemoryMB: Int? = nil
    var memoryWarnings: Int? = nil
    var thermal: String? = nil
}

struct SessionMarkerStore {
    let url: URL

    func load() throws -> SessionMarker? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SessionMarker.self, from: Data(contentsOf: url))
    }

    func save(_ marker: SessionMarker) throws {
        let directory = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(marker).write(to: url, options: .atomic)
    }

    func clear() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}

enum SessionEnd {
    static let noStep = "none"

    static func unexpected(_ marker: SessionMarker) -> Bool {
        !marker.inBackground || marker.step != noStep
    }

    static func memoryText(_ megabytes: Int?) -> String {
        megabytes.map { "\($0) MB" } ?? "not known"
    }

    static func report(_ marker: SessionMarker) -> String {
        let stamp = ISO8601DateFormatter()
        let details = "screen \(marker.screen), step \(marker.step), free memory \(memoryText(marker.freeMemoryMB)), lowest free memory \(memoryText(marker.lowestFreeMemoryMB)), app memory \(memoryText(marker.appMemoryMB)), highest app memory \(memoryText(marker.highestAppMemoryMB)), memory warnings \(marker.memoryWarnings ?? 0), heat \(marker.thermal ?? "not known"), session \(marker.sessionId ?? "none"), started \(stamp.string(from: marker.startedAt)), last seen \(stamp.string(from: marker.updatedAt)), app \(marker.appVersion) (\(marker.commit))"
        if !marker.inBackground {
            return "Last session ended unexpectedly: \(details)"
        }
        if marker.step != noStep {
            return "Last session ended unexpectedly in the background: \(details)"
        }
        return "Last session ended in the background: \(details)"
    }
}

enum MetricKitSummary {
    static func crashedThread(json: Data, maxFrames: Int) throws -> [String] {
        let root = try JSONSerialization.jsonObject(with: json)
        guard let payload = root as? [String: Any],
              let crashes = payload["crashDiagnostics"] as? [[String: Any]] else { return [] }
        var lines: [String] = []
        for crash in crashes {
            if let meta = crash["diagnosticMetaData"] as? [String: Any],
               let reason = meta["exceptionReason"] as? [String: Any] {
                let parts = ["exceptionName", "className", "composedMessage"].compactMap { reason[$0] as? String }.filter { !$0.isEmpty }
                if !parts.isEmpty {
                    lines.append("Exception: " + parts.joined(separator: ", "))
                }
            }
            let tree = crash["callStackTree"] as? [String: Any]
            let stacks = tree?["callStacks"] as? [[String: Any]] ?? []
            guard let stack = stacks.first(where: { ($0["threadAttributed"] as? Bool) == true }) else {
                lines.append("No thread is marked as the crashed one")
                continue
            }
            var frames: [[String: Any]] = []
            var level = stack["callStackRootFrames"] as? [[String: Any]] ?? []
            while let frame = level.first, frames.count < maxFrames {
                frames.append(frame)
                level = frame["subFrames"] as? [[String: Any]] ?? []
            }
            lines.append("Crashed thread, \(frames.count) frame(s), top first:")
            for (index, frame) in frames.enumerated() {
                let name = frame["binaryName"] as? String ?? "unknown"
                let offset = (frame["offsetIntoBinaryTextSegment"] as? NSNumber)?.intValue ?? -1
                let uuid = frame["binaryUUID"] as? String ?? "no UUID"
                lines.append("\(index) \(name) +\(offset) \(uuid)")
            }
        }
        return lines
    }

    static func signalName(_ signal: Int) -> String {
        switch signal {
        case 4: return "SIGILL"
        case 5: return "SIGTRAP"
        case 6: return "SIGABRT"
        case 9: return "SIGKILL"
        case 10: return "SIGBUS"
        case 11: return "SIGSEGV"
        default: return "signal \(signal)"
        }
    }

    static func exceptionName(_ type: Int) -> String {
        switch type {
        case 1: return "EXC_BAD_ACCESS"
        case 2: return "EXC_BAD_INSTRUCTION"
        case 3: return "EXC_ARITHMETIC"
        case 6: return "EXC_BREAKPOINT"
        case 10: return "EXC_CRASH"
        case 11: return "EXC_RESOURCE"
        case 12: return "EXC_GUARD"
        default: return "exception \(type)"
        }
    }

    static func crash(exceptionType: Int?, exceptionCode: Int?, signal: Int?, reason: String?, build: String, end: Date) -> String {
        var parts = ["MetricKit crash before \(ISO8601DateFormatter().string(from: end))", "build \(build)"]
        if let exceptionType { parts.append(exceptionName(exceptionType)) }
        if let exceptionCode { parts.append("code \(exceptionCode)") }
        if let signal { parts.append(signalName(signal)) }
        if let reason, !reason.isEmpty { parts.append("reason: \(reason)") }
        return parts.joined(separator: ", ")
    }

    static func hang(seconds: Double, build: String, end: Date) -> String {
        String(format: "MetricKit hang of %.1f s before %@, build %@", seconds, ISO8601DateFormatter().string(from: end), build)
    }

    struct Exits: Equatable {
        var foregroundNormal = 0
        var foregroundMemoryLimit = 0
        var foregroundCrash = 0
        var foregroundWatchdog = 0
        var backgroundMemoryLimit = 0
        var backgroundMemoryPressure = 0
        var backgroundCrash = 0
    }

    static func exits(_ exits: Exits, end: Date) -> String? {
        let problems = exits.foregroundMemoryLimit + exits.foregroundCrash + exits.foregroundWatchdog + exits.backgroundMemoryLimit + exits.backgroundMemoryPressure + exits.backgroundCrash
        guard problems > 0 else { return nil }
        return "MetricKit app exits up to \(ISO8601DateFormatter().string(from: end)): on screen \(exits.foregroundMemoryLimit) memory limit, \(exits.foregroundCrash) crash, \(exits.foregroundWatchdog) watchdog, \(exits.foregroundNormal) normal; in background \(exits.backgroundMemoryLimit) memory limit, \(exits.backgroundMemoryPressure) memory pressure, \(exits.backgroundCrash) crash"
    }
}

final class MetricKitReceiver: NSObject, MXMetricManagerSubscriber {
    static let keptReports = 10

    let folder: URL

    init(folder: URL) {
        self.folder = folder
    }

    func start() {
        MXMetricManager.shared.add(self)
        handle(MXMetricManager.shared.pastDiagnosticPayloads)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        handle(payloads)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            guard let metric = payload.applicationExitMetrics else { continue }
            let foreground = metric.foregroundExitData
            let background = metric.backgroundExitData
            let exits = MetricKitSummary.Exits(
                foregroundNormal: foreground.cumulativeNormalAppExitCount,
                foregroundMemoryLimit: foreground.cumulativeMemoryResourceLimitExitCount,
                foregroundCrash: foreground.cumulativeBadAccessExitCount + foreground.cumulativeAbnormalExitCount + foreground.cumulativeIllegalInstructionExitCount,
                foregroundWatchdog: foreground.cumulativeAppWatchdogExitCount,
                backgroundMemoryLimit: background.cumulativeMemoryResourceLimitExitCount,
                backgroundMemoryPressure: background.cumulativeMemoryPressureExitCount,
                backgroundCrash: background.cumulativeBadAccessExitCount + background.cumulativeAbnormalExitCount + background.cumulativeIllegalInstructionExitCount
            )
            if let text = MetricKitSummary.exits(exits, end: payload.timeStampEnd) {
                DiagnosticsLog.shared.record(text, category: .error)
            }
        }
    }

    static func lines(_ payload: MXDiagnosticPayload) -> [String] {
        var lines: [String] = []
        for crash in payload.crashDiagnostics ?? [] {
            lines.append(MetricKitSummary.crash(
                exceptionType: crash.exceptionType?.intValue,
                exceptionCode: crash.exceptionCode?.intValue,
                signal: crash.signal?.intValue,
                reason: crash.terminationReason,
                build: crash.metaData.applicationBuildVersion,
                end: payload.timeStampEnd
            ))
        }
        for hang in payload.hangDiagnostics ?? [] {
            lines.append(MetricKitSummary.hang(seconds: hang.hangDuration.converted(to: .seconds).value, build: hang.metaData.applicationBuildVersion, end: payload.timeStampEnd))
        }
        return lines
    }

    private func handle(_ payloads: [MXDiagnosticPayload]) {
        let manager = FileManager.default
        for payload in payloads {
            let name = "diagnostic-\(Int(payload.timeStampBegin.timeIntervalSince1970))-\(Int(payload.timeStampEnd.timeIntervalSince1970))"
            let json = folder.appendingPathComponent(name + ".json")
            guard !manager.fileExists(atPath: json.path) else { continue }
            let lines = Self.lines(payload)
            for line in lines {
                DiagnosticsLog.shared.record(line, category: .error)
            }
            do {
                if !manager.fileExists(atPath: folder.path) {
                    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                }
                try payload.jsonRepresentation().write(to: json, options: .atomic)
                try lines.joined(separator: "\n").write(to: folder.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
            } catch {
                DiagnosticsLog.shared.record("MetricKit report could not be saved: \(error.localizedDescription)", category: .error)
            }
        }
        prune()
    }

    private func prune() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        let names = Set(files.map { $0.deletingPathExtension().lastPathComponent }).sorted()
        for name in names.dropLast(Self.keptReports) {
            for ext in ["json", "txt"] {
                let url = folder.appendingPathComponent(name + "." + ext)
                if manager.fileExists(atPath: url.path) {
                    do {
                        try manager.removeItem(at: url)
                    } catch {
                        DiagnosticsLog.shared.record("Old MetricKit report could not be removed: \(error.localizedDescription)", category: .error)
                    }
                }
            }
        }
    }

    static func savedSummaries(in folder: URL, limit: Int) -> [String] {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        let texts = files.filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.suffix(limit)
        return texts.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.filter { !$0.isEmpty }
    }

    static func latestCrashedThread(in folder: URL, maxFrames: Int) -> [String] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return [] }
        do {
            let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            guard let latest = files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).last else { return [] }
            return try MetricKitSummary.crashedThread(json: Data(contentsOf: latest), maxFrames: maxFrames)
        } catch {
            return ["The latest MetricKit report could not be read: \(error.localizedDescription)"]
        }
    }

    static func latestReport(in folder: URL, maxCharacters: Int) -> String? {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
              let latest = files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).last,
              let text = try? String(contentsOf: latest, encoding: .utf8) else { return nil }
        return String(text.prefix(maxCharacters))
    }
}

@MainActor
final class CrashWatch {
    static let shared = CrashWatch()
    nonisolated static let sampleSeconds: TimeInterval = 5
    nonisolated static let reportKind = "app_session_report"
    nonisolated static let reportLineCharacters = 400

    nonisolated static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Diagnostics", isDirectory: true)
    }

    nonisolated static var metricKitFolder: URL {
        directory.appendingPathComponent("MetricKit", isDirectory: true)
    }

    private let store = SessionMarkerStore(url: CrashWatch.directory.appendingPathComponent("session.json"))
    private var receiver: MetricKitReceiver?
    private var marker: SessionMarker?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private(set) var lastSessionEnd: String?
    private let pendingStore = PendingReportStore(url: CrashWatch.directory.appendingPathComponent("pending-report.json"))
    private var sendingPending = false
    private var stepStarts: [String: Date] = [:]
    private var activeSteps: [String] = []
    private var lastTrailFreeMB: Int?

    nonisolated static func freeMemoryMB() -> Int? {
        MemoryProbe.freeMB()
    }

    var currentScreen: String {
        marker?.screen ?? "Launch"
    }

    func start() {
        guard marker == nil else { return }
        let previous: SessionMarker?
        do {
            previous = try store.load()
        } catch {
            previous = nil
            DiagnosticsLog.shared.record("The marker of the last session could not be read: \(error.localizedDescription)", category: .error)
        }
        if let previous {
            let text = SessionEnd.report(previous)
            lastSessionEnd = text
            let unexpected = SessionEnd.unexpected(previous)
            DiagnosticsLog.shared.record(text, category: unexpected ? .error : .state)
            if unexpected {
                send(previous, text: text)
            }
        }
        let bundle = Bundle.main
        let now = Date()
        let free = Self.freeMemoryMB()
        marker = SessionMarker(
            startedAt: now,
            updatedAt: now,
            appVersion: "\(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown") (\(bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"))",
            commit: BuildInfo.commitSHA,
            screen: "Launch",
            step: SessionEnd.noStep,
            sessionId: nil,
            freeMemoryMB: free,
            lowestFreeMemoryMB: free,
            inBackground: UIApplication.shared.applicationState == .background,
            appMemoryMB: MemoryProbe.appMB(),
            highestAppMemoryMB: MemoryProbe.appMB(),
            memoryWarnings: 0,
            thermal: MemoryProbe.thermalName(ProcessInfo.processInfo.thermalState)
        )
        DiagnosticsLog.shared.record("App start, phone memory \(MemoryProbe.deviceMB) MB, \(MemoryProbe.read().text), heat \(MemoryProbe.thermalName(ProcessInfo.processInfo.thermalState)), Low Power Mode \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off"), \(Self.settingsText())", category: .state, flush: true)
        save()
        let receiver = MetricKitReceiver(folder: Self.metricKitFolder)
        self.receiver = receiver
        receiver.start()
        timer = Timer.scheduledTimer(withTimeInterval: Self.sampleSeconds, repeats: true) { _ in
            Task { @MainActor in
                CrashWatch.shared.sample()
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                MainThreadStallWatch.shared.stop()
                Task { @MainActor in
                    CrashWatch.shared.lifecycle("App in the background")
                    CrashWatch.shared.setBackground(true)
                }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
                MainThreadStallWatch.shared.start()
                Task { @MainActor in
                    CrashWatch.shared.lifecycle("App back from the background")
                    CrashWatch.shared.setBackground(false)
                }
            },
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in CrashWatch.shared.lifecycle("App inactive (Control Center, a call, a system prompt or another app)") }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in CrashWatch.shared.lifecycle("App active") }
            },
            center.addObserver(forName: UIApplication.userDidTakeScreenshotNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in CrashWatch.shared.lifecycle("Screenshot taken") }
            },
            center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { CrashWatch.shared.memoryWarning() }
            },
            center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in CrashWatch.shared.thermalChanged() }
            },
            center.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    CrashWatch.shared.lifecycle("Low Power Mode \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off")")
                }
            },
            center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { CrashWatch.shared.endCleanly() }
            },
        ]
        if UIApplication.shared.applicationState != .background {
            MainThreadStallWatch.shared.start()
        }
    }

    func screen(_ name: String, sessionId: String? = nil) {
        guard marker != nil else { return }
        if marker?.screen != name {
            DiagnosticsLog.shared.record("Screen: \(name)\(sessionId.map { ", scan \($0)" } ?? "")", category: .state)
        }
        marker?.screen = name
        if let sessionId {
            marker?.sessionId = sessionId
            sendPending(sessionId: sessionId)
        }
        sample()
    }

    func beginStep(_ name: String) {
        stepStarts[name] = Date()
        activeSteps.append(name)
        DiagnosticsLog.shared.record("Memory before \(name): \(MemoryProbe.read().text), heat \(MemoryProbe.thermalName(ProcessInfo.processInfo.thermalState))", category: .state, flush: true)
        marker?.step = name
        sample()
    }

    func replaceSteps(prefix: String, with name: String) {
        activeSteps.removeAll { $0.hasPrefix(prefix) }
        beginStep(name)
    }

    func endStep(_ name: String) {
        let took = stepStarts.removeValue(forKey: name).map { String(format: ", took %.1f s", Date().timeIntervalSince($0)) } ?? ""
        DiagnosticsLog.shared.record("Memory after \(name): \(MemoryProbe.read().text)\(took)", category: .state, flush: true)
        if let index = activeSteps.lastIndex(of: name) {
            activeSteps.remove(at: index)
        }
        marker?.step = SessionSteps.current(activeSteps)
        sample()
    }

    func finishSteps(prefix: String, name: String) {
        for step in activeSteps where step.hasPrefix(prefix) {
            stepStarts.removeValue(forKey: step)
        }
        activeSteps.removeAll { $0.hasPrefix(prefix) }
        DiagnosticsLog.shared.record("Memory after \(name): \(MemoryProbe.read().text)", category: .state, flush: true)
        marker?.step = SessionSteps.current(activeSteps)
        sample()
    }

    func sample() {
        guard var current = marker else { return }
        current.updatedAt = Date()
        let reading = MemoryProbe.read()
        if let free = reading.freeMB {
            current.freeMemoryMB = free
            current.lowestFreeMemoryMB = min(current.lowestFreeMemoryMB ?? free, free)
        }
        if let app = reading.appMB {
            current.appMemoryMB = app
            current.highestAppMemoryMB = max(current.highestAppMemoryMB ?? app, app)
        }
        marker = current
        save()
        if MemoryProbe.shouldLogTrail(lastLoggedFreeMB: lastTrailFreeMB, freeMB: reading.freeMB) {
            lastTrailFreeMB = reading.freeMB
            DiagnosticsLog.shared.record("Memory on \(current.screen), step \(current.step): \(reading.text)", category: .state, flush: true)
        }
    }

    func lifecycle(_ text: String) {
        DiagnosticsLog.shared.record("\(text), screen \(marker?.screen ?? "not known"), step \(marker?.step ?? SessionEnd.noStep), \(MemoryProbe.read().text)", category: .state, flush: true)
    }

    private func memoryWarning() {
        let warnings = (marker?.memoryWarnings ?? 0) + 1
        marker?.memoryWarnings = warnings
        DiagnosticsLog.shared.record("iOS memory warning \(marker?.memoryWarnings ?? 1) on \(marker?.screen ?? "not known"), step \(marker?.step ?? SessionEnd.noStep): \(MemoryProbe.read().text)", category: .error, flush: true)
        sample()
    }

    private func thermalChanged() {
        let name = MemoryProbe.thermalName(ProcessInfo.processInfo.thermalState)
        marker?.thermal = name
        DiagnosticsLog.shared.record("Phone heat now \(name), screen \(marker?.screen ?? "not known"), step \(marker?.step ?? SessionEnd.noStep)", category: .state, flush: true)
        sample()
    }

    nonisolated static func settingsText(_ defaults: UserDefaults = .standard) -> String {
        "3D model \(ModelQualitySettings.mode(defaults.string(forKey: ModelQualitySettings.key)).rawValue), tour photos \(PhotoTourSettings.afterRoom(defaults) ? "on" : "off"), 12 MP photos \(HighResPhotoSettings.isEnabled(defaults) ? "on" : "off"), Dutch \(AppLanguageSettings.dutchEnabled ? "on" : "off"), room type guess \(RoomTypeGuessSettings.isEnabled(defaults) ? "on" : "off")"
    }

    private func setBackground(_ value: Bool) {
        marker?.inBackground = value
        sample()
    }

    private func endCleanly() {
        timer?.invalidate()
        marker = nil
        do {
            try store.clear()
        } catch {
            DiagnosticsLog.shared.record("The session marker could not be removed: \(error.localizedDescription)", category: .error)
        }
    }

    private func save() {
        guard let marker else { return }
        do {
            try store.save(marker)
        } catch {
            DiagnosticsLog.shared.record("The session marker could not be saved: \(error.localizedDescription)", category: .error)
        }
    }

    private func send(_ previous: SessionMarker, text: String) {
        let stamp = ISO8601DateFormatter()
        let recent = DiagnosticsLogStore(url: Self.directory.appendingPathComponent("activity.log"), maxLines: 40, maxBytes: 200_000).load().map { String(DiagnosticsLogStore.encode($0).prefix(Self.reportLineCharacters)) }
        let report = SessionReport(
            text: text,
            screen: previous.screen,
            step: previous.step,
            freeMemoryMB: previous.freeMemoryMB,
            lowestFreeMemoryMB: previous.lowestFreeMemoryMB,
            startedAt: stamp.string(from: previous.startedAt),
            lastSeenAt: stamp.string(from: previous.updatedAt),
            app: previous.appVersion,
            commit: previous.commit,
            recentLog: recent
        )
        if let sessionId = previous.sessionId, let token = Self.token(for: sessionId) {
            post(report, sessionId: sessionId, token: token)
        } else {
            keepForLater(report)
        }
    }

    private func keepForLater(_ report: SessionReport, reason: String = "has no scan yet") {
        do {
            try pendingStore.save(report)
            DiagnosticsLog.shared.record("The report of the last session \(reason), it is kept and sent with the next scan", category: .state)
        } catch {
            DiagnosticsLog.shared.record("The report of the last session could not be kept: \(error.localizedDescription)", category: .error)
        }
    }

    private func sendPending(sessionId: String) {
        guard !sendingPending, pendingStore.exists, let token = Self.token(for: sessionId) else { return }
        let report: SessionReport?
        do {
            report = try pendingStore.load()
        } catch {
            DiagnosticsLog.shared.record("The kept report of an earlier session could not be read: \(error.localizedDescription)", category: .error)
            pendingStore.clear()
            return
        }
        guard let report else { return }
        post(report, sessionId: sessionId, token: token)
    }

    private func post(_ report: SessionReport, sessionId: String, token: String) {
        sendingPending = true
        Task {
            defer { sendingPending = false }
            do {
                try await ScanServiceClient().postClientEvent(sessionId: sessionId, accessToken: token, kind: Self.reportKind, payload: report)
                pendingStore.clear(ifStill: report)
                DiagnosticsLog.shared.record("The report of an earlier session was sent with scan \(sessionId)", category: .state)
            } catch {
                keepForLater(report, reason: "was not sent")
                DiagnosticsLog.shared.record("The report of an earlier session could not be sent: \(error.localizedDescription)", category: .error)
            }
        }
    }

    private static func token(for sessionId: String) -> String? {
        guard let token = ScanHistoryStore.shared.all().first(where: { $0.sessionId == sessionId })?.accessToken, !token.isEmpty else { return nil }
        return token
    }
}

struct SessionReport: Codable, Equatable {
    let text: String
    let screen: String
    let step: String
    let freeMemoryMB: Int?
    let lowestFreeMemoryMB: Int?
    let startedAt: String
    let lastSeenAt: String
    let app: String
    let commit: String
    let recentLog: [String]

    enum CodingKeys: String, CodingKey {
        case text, screen, step, app, commit
        case freeMemoryMB = "free_memory_mb"
        case lowestFreeMemoryMB = "lowest_free_memory_mb"
        case startedAt = "started_at"
        case lastSeenAt = "last_seen_at"
        case recentLog = "recent_log"
    }
}

enum SessionSteps {
    static func current(_ active: [String]) -> String {
        active.last ?? SessionEnd.noStep
    }
}

struct PendingReportStore {
    let url: URL

    var exists: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func clear(ifStill report: SessionReport) {
        do {
            guard try load() == report else { return }
        } catch {
            DiagnosticsLog.shared.record("The kept session report could not be read before removing it: \(error.localizedDescription)", category: .error)
        }
        clear()
    }

    func load() throws -> SessionReport? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(SessionReport.self, from: Data(contentsOf: url))
    }

    func save(_ report: SessionReport) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(report).write(to: url, options: .atomic)
    }

    func clear() {
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            DiagnosticsLog.shared.record("The kept session report could not be removed: \(error.localizedDescription)", category: .error)
        }
    }
}
