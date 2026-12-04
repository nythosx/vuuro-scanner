import Darwin
import Foundation
import os

struct MemoryReading: Equatable {
    let appMB: Int?
    let freeMB: Int?

    var limitMB: Int? {
        guard let appMB, let freeMB else { return nil }
        return appMB + freeMB
    }

    var text: String {
        "app uses \(SessionEnd.memoryText(appMB)), free \(SessionEnd.memoryText(freeMB)), limit about \(SessionEnd.memoryText(limitMB))"
    }
}

enum MemoryProbe {
    static let lowFreeMB = 300
    static let lowFreeStepMB = 25
    static let bigChangeMB = 150

    static var deviceMB: Int {
        Int(ProcessInfo.processInfo.physicalMemory / 1_048_576)
    }

    static func appMB() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { raw in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), raw, &count)
            }
        }
        guard result == KERN_SUCCESS, info.phys_footprint > 0 else { return nil }
        return Int(info.phys_footprint / 1_048_576)
    }

    static func freeMB() -> Int? {
        let available = os_proc_available_memory()
        return available > 0 ? Int(available / 1_048_576) : nil
    }

    static func read() -> MemoryReading {
        MemoryReading(appMB: appMB(), freeMB: freeMB())
    }

    static func shouldLogTrail(lastLoggedFreeMB: Int?, freeMB: Int?) -> Bool {
        guard let freeMB else { return false }
        guard let lastLoggedFreeMB else { return true }
        let change = abs(freeMB - lastLoggedFreeMB)
        if freeMB < lowFreeMB { return change >= lowFreeStepMB }
        return change >= bigChangeMB
    }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "normal"
        case .fair: return "warm"
        case .serious: return "hot"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}
