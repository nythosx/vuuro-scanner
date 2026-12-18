
import RoomPlan
import simd

struct RoomPlanCaptureExport: Codable {
    let story: Int
    let floors: [SurfaceExport]
    let walls: [SurfaceExport]
    let doors: [SurfaceExport]
    let windows: [SurfaceExport]
    let openings: [SurfaceExport]
    let objects: [SurfaceExport]
    var sections: [SectionExport]? = nil

    var roomType: RoomTypeExport? = nil
    var structureOriginM: [Double]? = nil
    var walkPathM: [[Double]]? = nil
    var headingDeg: Double? = nil
    var captureGroupId: String? = nil
    var replacesRoomId: String? = nil
    var joinedToGroupId: String? = nil
    var roomLabel: String? = nil
    var entryDoorwayM: [Double]? = nil
    var headroomShare: Double? = nil
    var headroomGrid: HeadroomGrid? = nil

    enum CodingKeys: String, CodingKey {
        case story, floors, walls, doors, windows, openings, objects, sections
        case captureGroupId = "capture_group_id"
        case replacesRoomId = "replaces_room_id"
        case joinedToGroupId = "joined_to_group_id"
        case roomLabel = "room_label"
        case roomType = "room_type"
        case structureOriginM = "structure_origin_m"
        case walkPathM = "walk_path"
        case headingDeg = "heading_deg"
        case entryDoorwayM = "entry_doorway"
        case headroomShare = "headroom_1_5m_share"
        case headroomGrid = "headroom_grid_1_5m"
    }

    struct SurfaceExport: Codable {
        let identifier: String
        let category: String
        let confidence: String
        var dimensions: [Double]? = nil
        var polygonCorners: [[Double]]? = nil
        var position: [Double]? = nil
        var yawDeg: Double? = nil
        var transform: [Double]? = nil
        var curve: String? = nil
        var attributes: [String]? = nil
    }

    struct SectionExport: Codable {
        let label: String
        let center: [Double]
        let story: Int
    }

    struct RoomTypeExport: Codable {
        let guess: String?
        let guessSource: String?
        var confirmed: String? = nil

        enum CodingKeys: String, CodingKey {
            case guess
            case guessSource = "guess_source"
            case confirmed
        }
    }
}

struct RoomTypeConfirmation {
    let value: String
    let answeredForGuessType: String?
    var customName: String? = nil

    var displayName: String {
        if let customName, !customName.isEmpty { return customName }
        return RoomTypeClassifier.displayName(for: value)
    }
}

enum CapturedRoomExporter {
    static func export(_ room: CapturedRoom, roomTypeConfirmation: RoomTypeConfirmation? = nil, walkPath: [[Double]]? = nil, headingDeg: Double? = nil) -> RoomPlanCaptureExport {
        var export = RoomPlanCaptureExport(
            story: room.story,
            floors: room.floors.map { mapSurface($0, category: "floor") },
            walls: room.walls.map { mapSurface($0, category: "wall") },
            doors: room.doors.map { mapSurface($0, category: "door") },
            windows: room.windows.map { mapSurface($0, category: "window") },
            openings: room.openings.map { mapSurface($0, category: "opening") },
            objects: room.objects.map(mapObject)
        )
        export.sections = room.sections.isEmpty ? nil : room.sections.map(mapSection)
        export.walkPathM = (walkPath?.isEmpty ?? true) ? nil : walkPath
        export.headingDeg = headingDeg
        export.roomLabel = roomTypeConfirmation?.customName
        let guess = RoomTypeGuessSettings.isEnabled ? RoomTypeClassifier.guess(for: room) : nil
        export.roomType = roomType(guess: guess, confirmation: roomTypeConfirmation)
        return export
    }

    static func roomType(guess: RoomTypeClassifier.Guess?, confirmation: RoomTypeConfirmation?) -> RoomPlanCaptureExport.RoomTypeExport? {
        guard guess != nil || confirmation != nil else { return nil }
        return RoomPlanCaptureExport.RoomTypeExport(
            guess: guess?.type,
            guessSource: guess?.source,
            confirmed: confirmation?.value
        )
    }

    static func worldCorners(transform: simd_float4x4, dimensions: simd_float3, polygonCorners: [simd_float3]) -> [[Double]] {
        let halfWidth = dimensions.x / 2
        let halfHeight = dimensions.y / 2
        let local: [simd_float3] = polygonCorners.isEmpty
            ? [
                simd_float3(-halfWidth, -halfHeight, 0),
                simd_float3(halfWidth, -halfHeight, 0),
                simd_float3(halfWidth, halfHeight, 0),
                simd_float3(-halfWidth, halfHeight, 0),
            ]
            : polygonCorners
        return local.map { corner in
            let world = transform * simd_float4(corner, 1)
            return [Double(world.x), Double(world.y), Double(world.z)]
        }
    }

    static func yawDegrees(_ transform: simd_float4x4) -> Double? {
        let axis = transform.columns.0
        let yaw = atan2(Double(axis.z), Double(axis.x)) * 180 / Double.pi
        guard yaw.isFinite else { return nil }
        return (yaw.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    private static func mapSurface(_ surface: CapturedRoom.Surface, category: String) -> RoomPlanCaptureExport.SurfaceExport {
        var export = RoomPlanCaptureExport.SurfaceExport(
            identifier: surface.identifier.uuidString,
            category: category,
            confidence: mapConfidence(surface.confidence),
            dimensions: [Double(surface.dimensions.x), Double(surface.dimensions.y), Double(surface.dimensions.z)]
        )
        export.polygonCorners = worldCorners(transform: surface.transform, dimensions: surface.dimensions, polygonCorners: surface.polygonCorners)
        let translation = surface.transform.columns.3
        export.position = [Double(translation.x), Double(translation.y), Double(translation.z)]
        export.yawDeg = yawDegrees(surface.transform)
        export.transform = [
            Double(surface.transform.columns.0.x), Double(surface.transform.columns.0.y), Double(surface.transform.columns.0.z), Double(surface.transform.columns.0.w),
            Double(surface.transform.columns.1.x), Double(surface.transform.columns.1.y), Double(surface.transform.columns.1.z), Double(surface.transform.columns.1.w),
            Double(surface.transform.columns.2.x), Double(surface.transform.columns.2.y), Double(surface.transform.columns.2.z), Double(surface.transform.columns.2.w),
            Double(surface.transform.columns.3.x), Double(surface.transform.columns.3.y), Double(surface.transform.columns.3.z), Double(surface.transform.columns.3.w)
        ]
        if let curve = surface.curve {
            export.curve = String(describing: curve)
        }
        return export
    }

    private static func mapObject(_ object: CapturedRoom.Object) -> RoomPlanCaptureExport.SurfaceExport {
        var export = RoomPlanCaptureExport.SurfaceExport(
            identifier: object.identifier.uuidString,
            category: mapObjectCategory(object.category),
            confidence: mapConfidence(object.confidence),
            dimensions: [Double(object.dimensions.x), Double(object.dimensions.y), Double(object.dimensions.z)]
        )
        let translation = object.transform.columns.3
        export.position = [Double(translation.x), Double(translation.y), Double(translation.z)]
        export.yawDeg = yawDegrees(object.transform)
        export.transform = [
            Double(object.transform.columns.0.x), Double(object.transform.columns.0.y), Double(object.transform.columns.0.z), Double(object.transform.columns.0.w),
            Double(object.transform.columns.1.x), Double(object.transform.columns.1.y), Double(object.transform.columns.1.z), Double(object.transform.columns.1.w),
            Double(object.transform.columns.2.x), Double(object.transform.columns.2.y), Double(object.transform.columns.2.z), Double(object.transform.columns.2.w),
            Double(object.transform.columns.3.x), Double(object.transform.columns.3.y), Double(object.transform.columns.3.z), Double(object.transform.columns.3.w)
        ]
        let attributes = object.attributes.map { String(describing: $0) }
        export.attributes = attributes.isEmpty ? nil : attributes
        return export
    }

    private static func mapSection(_ section: CapturedRoom.Section) -> RoomPlanCaptureExport.SectionExport {
        RoomPlanCaptureExport.SectionExport(
            label: RoomTypeClassifier.sectionLabel(section.label),
            center: [Double(section.center.x), Double(section.center.y), Double(section.center.z)],
            story: section.story
        )
    }

    private static func mapObjectCategory(_ category: CapturedRoom.Object.Category) -> String {
        switch category {
        case .storage: return "storage"
        case .refrigerator: return "refrigerator"
        case .stove: return "stove"
        case .bed: return "bed"
        case .sink: return "sink"
        case .toilet: return "toilet"
        case .bathtub: return "bathtub"
        case .oven: return "oven"
        case .dishwasher: return "dishwasher"
        case .table: return "table"
        case .sofa: return "sofa"
        case .chair: return "chair"
        case .fireplace: return "fireplace"
        case .television: return "television"
        case .stairs: return "stairs"
        case .washerDryer: return "washerDryer"
        @unknown default: return "object"
        }
    }

    private static func mapConfidence(_ confidence: CapturedRoom.Confidence) -> String {
        switch confidence {
        case .high: return "high"
        case .medium: return "medium"
        case .low: return "low"
        @unknown default: return "low"
        }
    }
}

extension RoomPlanCaptureExport {
    private static let minFloorAreaM2 = 0.25

    var floorAreaM2: Double {
        floors.reduce(0.0) { sum, floor in
            guard let corners = floor.polygonCorners, corners.count >= 3 else { return sum }
            let points = corners.map { (x: $0[0], z: $0[2]) }
            var area = 0.0
            for i in points.indices {
                let a = points[i]
                let b = points[(i + 1) % points.count]
                area += a.x * b.z - b.x * a.z
            }
            return sum + (abs(area) / 2.0 * 100).rounded() / 100
        }
    }

    var hasUsableFloorOutline: Bool {
        guard !floors.isEmpty else { return false }
        return floors.allSatisfy { floor in
            guard let corners = floor.polygonCorners, corners.count >= 3 else { return false }
            let points = corners.map { (x: $0[0], z: $0[2]) }
            var sum = 0.0
            for i in points.indices {
                let a = points[i]
                let b = points[(i + 1) % points.count]
                sum += a.x * b.z - b.x * a.z
            }
            return abs(sum) / 2.0 >= Self.minFloorAreaM2
        }
    }
}