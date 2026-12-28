import Foundation

extension RoomPlanCaptureExport {
    struct FiniteReport: Equatable {
        var surfacesLeftOut = 0
        var sectionsLeftOut = 0
        var walkPointsLeftOut = 0
        var valuesCleared: [String] = []

        var isClean: Bool {
            surfacesLeftOut == 0 && sectionsLeftOut == 0 && walkPointsLeftOut == 0 && valuesCleared.isEmpty
        }

        var summary: String {
            var parts: [String] = []
            if surfacesLeftOut > 0 { parts.append("\(surfacesLeftOut) surface(s) left out") }
            if sectionsLeftOut > 0 { parts.append("\(sectionsLeftOut) section(s) left out") }
            if walkPointsLeftOut > 0 { parts.append("\(walkPointsLeftOut) walk point(s) left out") }
            if !valuesCleared.isEmpty { parts.append("cleared \(valuesCleared.joined(separator: ", "))") }
            return parts.joined(separator: "; ")
        }
    }

    func withFiniteValues() -> (export: RoomPlanCaptureExport, report: FiniteReport) {
        var report = FiniteReport()
        var copy = self

        func keepSurfaces(_ surfaces: [SurfaceExport]) -> [SurfaceExport] {
            var kept: [SurfaceExport] = []
            for surface in surfaces {
                let shape = [surface.dimensions ?? [], surface.position ?? [], surface.transform ?? []] + (surface.polygonCorners ?? [])
                guard shape.allSatisfy(Self.allFinite) else {
                    report.surfacesLeftOut += 1
                    continue
                }
                var surface = surface
                if let yaw = surface.yawDeg, !yaw.isFinite {
                    surface.yawDeg = nil
                    report.valuesCleared.append("\(surface.category) yaw")
                }
                kept.append(surface)
            }
            return kept
        }

        copy.floors = keepSurfaces(floors)
        copy.walls = keepSurfaces(walls)
        copy.doors = keepSurfaces(doors)
        copy.windows = keepSurfaces(windows)
        copy.openings = keepSurfaces(openings)
        copy.objects = keepSurfaces(objects)

        if let sections {
            let kept = sections.filter { Self.allFinite($0.center) }
            report.sectionsLeftOut = sections.count - kept.count
            copy.sections = kept.isEmpty ? nil : kept
        }
        if let walkPathM {
            let kept = walkPathM.filter(Self.allFinite)
            report.walkPointsLeftOut = walkPathM.count - kept.count
            copy.walkPathM = kept.isEmpty ? nil : kept
        }
        copy.structureOriginM = Self.finiteOrNil(structureOriginM, name: "structure origin", report: &report)
        copy.entryDoorwayM = Self.finiteOrNil(entryDoorwayM, name: "entry doorway", report: &report)
        copy.headingDeg = Self.finiteOrNil(headingDeg, name: "heading", report: &report)
        copy.headroomShare = Self.finiteOrNil(headroomShare, name: "headroom share", report: &report)
        if let headroomGrid, !(headroomGrid.cellM.isFinite && headroomGrid.cellM > 0) {
            report.valuesCleared.append("headroom grid")
            copy.headroomGrid = nil
        }
        return (copy, report)
    }

    private static func allFinite(_ values: [Double]) -> Bool {
        values.allSatisfy { $0.isFinite }
    }

    private static func finiteOrNil(_ values: [Double]?, name: String, report: inout FiniteReport) -> [Double]? {
        guard let values else { return nil }
        guard allFinite(values) else {
            report.valuesCleared.append(name)
            return nil
        }
        return values
    }

    private static func finiteOrNil(_ value: Double?, name: String, report: inout FiniteReport) -> Double? {
        guard let value else { return nil }
        guard value.isFinite else {
            report.valuesCleared.append(name)
            return nil
        }
        return value
    }
}

extension CaptureLocation {
    var isFinite: Bool {
        lat.isFinite && lon.isFinite && accuracyM.isFinite
    }
}
