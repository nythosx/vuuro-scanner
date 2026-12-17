import Foundation

extension Notification.Name {
    static let scanPlanRefitted = Notification.Name("VuuroScan.scanPlanRefitted")
}

enum PlanAfterCapture {
    static let checksAfterSeconds: [Double] = [4, 10, 20]
    static let changeM2 = 0.005
    static let sessionIdKey = "sessionId"
    static let planKey = "plan"

    static func area(_ plan: FloorPlan) -> Double {
        plan.rooms.reduce(0.0) { $0 + $1.floorAreaM2 }
    }

    static func changed(before: Double?, after: Double) -> Bool {
        guard let before, before.isFinite, after.isFinite else { return false }
        return abs(before - after) >= changeM2
    }

    @MainActor
    static func watch(sessionId: String, accessToken: String) async {
        var sent: Double?
        var waited = 0.0
        for at in checksAfterSeconds {
            do {
                try await Task.sleep(nanoseconds: UInt64((at - waited) * 1_000_000_000))
            } catch {
                return
            }
            waited = at
            let plan: FloorPlan
            do {
                plan = try await ScanServiceClient().fetchSession(sessionId: sessionId, accessToken: accessToken)
            } catch {
                DiagnosticsLog.shared.record("Plan check \(Int(at)) s after the capture could not be read: \(error.localizedDescription)", category: .error)
                continue
            }
            let now = area(plan)
            guard sent == nil || changed(before: sent, after: now) else { continue }
            DiagnosticsLog.shared.record("Plan read \(Int(at)) s after the capture: area \(String(format: "%.2f", now)) m2\(sent.map { String(format: ", was %.2f m2", $0) } ?? "")", category: .state)
            sent = now
            ScanHistoryStore.shared.updateRoomSummary(sessionId: sessionId, summary: RoomSummary.text(for: plan.rooms), floorAreaM2: now)
            ScanHistoryStore.shared.updateRoomsByFloor(sessionId: sessionId, roomsByFloor: CachedFloorSummary.buckets(from: plan.rooms))
            NotificationCenter.default.post(name: .scanPlanRefitted, object: nil, userInfo: [sessionIdKey: sessionId, planKey: plan])
        }
    }

    static func newerPlan(in note: Notification, sessionId: String, shown: FloorPlan?) -> FloorPlan? {
        guard let plan = plan(in: note, sessionId: sessionId), let shown else { return nil }
        guard changed(before: area(shown), after: area(plan)) else { return nil }
        DiagnosticsLog.shared.record("Shown plan updated after the capture: area \(String(format: "%.2f", area(shown))) to \(String(format: "%.2f", area(plan))) m2", category: .state)
        return plan
    }

    static func plan(in note: Notification, sessionId: String) -> FloorPlan? {
        guard note.userInfo?[sessionIdKey] as? String == sessionId else { return nil }
        return note.userInfo?[planKey] as? FloorPlan
    }
}
