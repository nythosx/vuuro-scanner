import Foundation
import UIKit
import os

enum MeshTestRender {
    static func appBuild(bundle: Bundle = .main) -> String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        return "\(version) (\(build)) · \(commit(bundle: bundle))"
    }

    static func commit(bundle: Bundle = .main) -> String {
        let sha = (bundle.object(forInfoDictionaryKey: "GitCommitSHA") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? "unknown" : sha
    }

    static func label(build: String, holeFix: PhotoHoleFix) -> String {
        "Build \(build), hole fix \(holeFix.title)"
    }

    static func stats(built: MeshSceneBuilder.Built, output: MeshPhotoTexturer.Output) -> [String: TestRenderStat] {
        let inPhoto = output.totalFaces > 0 ? Double(output.facesInPhoto) / Double(output.totalFaces) * 100 : 0
        return [
            "triangles": .int(built.triangles),
            "photos_lined_up": .int(output.photosLinedUp),
            "photos_used": .int(output.photosUsed),
            "photos_in_texture": .int(output.photosInTexture),
            "photo_limit": .int(output.photoLimit),
            "atlas_pages": .int(output.atlasPages),
            "atlas_scale_percent": .int(Int((output.atlasScale * 100).rounded())),
            "faces_in_photo_percent": .number((inPhoto * 10).rounded() / 10),
            "faces_filled": .int(output.facesFilled),
            "faces_coloured": .int(output.facesColoured),
            "faces_borrowed": .int(output.facesLoose),
            "faces_thin_left_out": .int(output.facesThin),
            "outlier_faces": .int(output.outlierFaces),
            "hole_fix": .text(output.holeFix.title),
            "hole_fill_faces": .int(built.holeFillFaces),
            "plane_fill_faces": .int(built.planeFillFaces),
            "below_floor_removed": .int(built.cleanup.belowFloor),
            "outward_wall_removed": .int(built.cleanup.outwardWall),
            "fragments_removed": .int(built.cleanup.fragments),
            "spurs_removed": .int(built.cleanup.spurs),
            "bridged_removed": .int(built.cleanup.bridged),
            "outside_room_removed": .int(built.cleanup.outsideRoom),
            "loose_faces_removed": .int(built.looseFacesRemoved),
            "edge_points_smoothed": .int(built.edgePoints),
            "flat_points": .int(built.flatPoints),
            "cleanup_seconds": .number(rounded(built.cleanupSeconds)),
            "plane_seconds": .number(rounded(built.planeSeconds)),
            "gain_lowest": .number(rounded(Double(output.gains.min() ?? 1))),
            "gain_highest": .number(rounded(Double(output.gains.max() ?? 1))),
            "brightened_faces": .int(output.brightenedFaces),
            "brightened_most": .number(rounded(Double(output.brightenedMost))),
            "rest_seconds": .number(rounded(output.restSeconds)),
            "main_photos": .int(output.mainPhotos),
            "main_photo_faces": .int(output.mainFaces),
            "cool_waits": .int(output.coolWaits),
            "cool_seconds": .number(rounded(output.coolSeconds)),
            "heat_at_photo_start": .text(thermalName(output.heatAtStart)),
            "heat_at_photo_end": .text(thermalName(output.heatAtEnd))
        ]
    }

    static func phoneStats(stages: [MeshPhotoBuildLog.Stage], frames: Int, thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState, freeBytes: Int = Int(os_proc_available_memory())) -> [String: TestRenderStat] {
        var stats: [String: TestRenderStat] = [
            "frames": .int(frames),
            "commit": .text(commit()),
            "phone": .text(DiagnosticsReport.modelIdentifier()),
            "ios": .text(UIDevice.current.systemVersion),
            "heat_at_send": .text(thermalName(thermal)),
            "memory_free_mb_at_send": .int(freeBytes / 1_048_576),
            "photo_seconds": .number(rounded(stages.reduce(0) { $0 + $1.seconds }))
        ]
        for stage in stages {
            let key = "seconds_" + stageKey(stage.name)
            if stats[key] == nil {
                stats[key] = .number(rounded(stage.seconds))
            }
        }
        return stats
    }

    static func logText(_ entries: [DiagnosticsLogEntry], since: Date, maxLines: Int = 1500, maxBytes: Int = 500 * 1024) -> String {
        let formatter = ISO8601DateFormatter()
        var lines: [String] = []
        var bytes = 0
        for entry in entries.reversed() where entry.timestamp >= since {
            let line = "[\(formatter.string(from: entry.timestamp))] \(entry.category.rawValue): \(entry.message)"
            bytes += line.utf8.count + 1
            if lines.count >= maxLines || bytes > maxBytes { break }
            lines.append(line)
        }
        return lines.reversed().joined(separator: "\n")
    }

    static func stageKey(_ name: String) -> String {
        let lowered = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }
        return String(String(lowered).split(separator: "_").joined(separator: "_").prefix(48))
    }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}
