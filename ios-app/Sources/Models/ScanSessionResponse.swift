
import Foundation

struct ScanSessionResponse: Codable {
    let id: String
    let propertyId: String
    let unitId: String
    let organisationId: String
    let purpose: String
    let createdAt: String
    let status: String
    let occupied: Bool
    let consentObtained: Bool
    let accessToken: String
    let expiresAt: String
    let defaultFloor: String?
    let tour: TourMetadata?

    enum CodingKeys: String, CodingKey {
        case id
        case propertyId = "property_id"
        case unitId = "unit_id"
        case organisationId = "organisation_id"
        case purpose
        case createdAt = "created_at"
        case status
        case occupied
        case consentObtained = "consent_obtained"
        case accessToken = "access_token"
        case expiresAt = "expires_at"
        case defaultFloor = "default_floor"
        case tour
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        propertyId = try c.decode(String.self, forKey: .propertyId)
        unitId = try c.decode(String.self, forKey: .unitId)
        organisationId = try c.decode(String.self, forKey: .organisationId)
        purpose = try c.decode(String.self, forKey: .purpose)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        status = try c.decode(String.self, forKey: .status)
        occupied = try c.decode(Bool.self, forKey: .occupied)
        consentObtained = try c.decode(Bool.self, forKey: .consentObtained)
        accessToken = try c.decode(String.self, forKey: .accessToken)
        expiresAt = try c.decode(String.self, forKey: .expiresAt)
        defaultFloor = try c.decodeIfPresent(String.self, forKey: .defaultFloor)
        tour = try c.decodeIfPresent(TourMetadata.self, forKey: .tour)
    }

    init(
        id: String,
        propertyId: String,
        unitId: String,
        organisationId: String,
        purpose: String,
        createdAt: String,
        status: String,
        occupied: Bool,
        consentObtained: Bool,
        accessToken: String,
        expiresAt: String,
        defaultFloor: String? = nil,
        tour: TourMetadata? = nil
    ) {
        self.id = id
        self.propertyId = propertyId
        self.unitId = unitId
        self.organisationId = organisationId
        self.purpose = purpose
        self.createdAt = createdAt
        self.status = status
        self.occupied = occupied
        self.consentObtained = consentObtained
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.defaultFloor = defaultFloor
        self.tour = tour
    }
}

struct TourMetadata: Codable, Equatable {
    let viewerUrl: String
    let planImageUrl: String
    let dollhouseGlbUrl: String?

    enum CodingKeys: String, CodingKey {
        case viewerUrl = "viewer_url"
        case planImageUrl = "plan_image_url"
        case dollhouseGlbUrl = "dollhouse_glb_url"
    }
}

struct FloorPlan: Codable {
    let scanSessionId: String
    let propertyId: String
    let unitId: String
    let organisationId: String
    let captureProvider: String
    let capturedAt: String
    let measurementBasis: String
    let purpose: String
    let rooms: [Room]
    let photos: [Photo]
    let notes: [Note]
    let captureLocation: CaptureLocation?
    let roomSplits: [RoomSplit]?
    let roomSplitWarnings: [RoomSplitWarning]?
    let photos360: [Photo360]?
    let tour: TourMetadata?

    struct Photo360: Codable, Equatable {
        let photoId: String
        let roomId: String
        let url: String
        let positionM: [Double]
        let headingDeg: Double
        let capturedAt: String
        let zoom: Double?
        let pitchDeg: Double?

        init(photoId: String, roomId: String, url: String, positionM: [Double], headingDeg: Double, capturedAt: String, zoom: Double? = nil, pitchDeg: Double? = nil) {
            self.photoId = photoId
            self.roomId = roomId
            self.url = url
            self.positionM = positionM
            self.headingDeg = headingDeg
            self.capturedAt = capturedAt
            self.zoom = zoom
            self.pitchDeg = pitchDeg
        }

        enum CodingKeys: String, CodingKey {
            case photoId = "photo_id"
            case roomId = "room_id"
            case url
            case positionM = "position_m"
            case headingDeg = "heading_deg"
            case capturedAt = "captured_at"
            case zoom
            case pitchDeg = "pitch_deg"
        }
    }

    struct RoomSplitWarning: Codable {
        let roomLabel: String
        let reason: String

        enum CodingKeys: String, CodingKey {
            case roomLabel = "room_label"
            case reason
        }
    }

    struct RoomSplit: Codable {
        let roomId: String
        let newRoomId: String?
        let mode: String

        enum CodingKeys: String, CodingKey {
            case roomId = "room_id"
            case newRoomId = "new_room_id"
            case mode
        }
    }

    var lastSplitRoomIds: Set<String> {
        guard let last = roomSplits?.last else { return [] }
        return Set([last.roomId, last.newRoomId].compactMap { $0 })
    }

    struct Photo: Codable {
        let photoId: String
        let url: String
        let caption: String
        let roomId: String?
        let takenAt: String

        enum CodingKeys: String, CodingKey {
            case photoId = "photo_id"
            case url
            case caption
            case roomId = "room_id"
            case takenAt = "taken_at"
        }
    }

    struct Note: Codable {
        let noteId: String
        let text: String
        let roomId: String?
        let createdAt: String
        let tags: [String]?

        enum CodingKeys: String, CodingKey {
            case noteId = "note_id"
            case text
            case roomId = "room_id"
            case createdAt = "created_at"
            case tags
        }
    }

    struct Room: Codable {
        let roomId: String
        let label: String
        let floorAreaM2: Double
        let perimeterM: Double
        let boundingDimensionsM: BoundingDimensions
        let confidence: String
        let outlineM: [[Double]]
        let coverage: Coverage
        let openings: [Opening]
        let heightM: Double?
        let volumeM3Indicative: Double?
        let objects: [CapturedObject]
        let structureOriginM: [Double]?
        let roomType: RoomType?
        let floor: String?
        let openEdges: [Int]
        let captureGroupId: String?
        let joinedToGroupId: String?
        let headingDeg: Double?
        let headroomAreaM2: Double?

        enum CodingKeys: String, CodingKey {
            case roomId = "room_id"
            case label
            case floorAreaM2 = "floor_area_m2"
            case perimeterM = "perimeter_m"
            case boundingDimensionsM = "bounding_dimensions_m"
            case confidence
            case outlineM = "outline_m"
            case coverage
            case openings
            case heightM = "height_m"
            case volumeM3Indicative = "volume_m3_indicative"
            case objects
            case structureOriginM = "structure_origin_m"
            case roomType = "room_type"
            case floor
            case openEdges = "open_edges"
            case captureGroupId = "capture_group_id"
            case joinedToGroupId = "joined_to_group_id"
            case headingDeg = "heading_deg"
            case headroomAreaM2 = "headroom_area_m2"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            roomId = try c.decode(String.self, forKey: .roomId)
            label = try c.decode(String.self, forKey: .label)
            floorAreaM2 = try c.decode(Double.self, forKey: .floorAreaM2)
            perimeterM = try c.decode(Double.self, forKey: .perimeterM)
            boundingDimensionsM = try c.decode(BoundingDimensions.self, forKey: .boundingDimensionsM)
            confidence = try c.decode(String.self, forKey: .confidence)
            outlineM = try c.decode([[Double]].self, forKey: .outlineM)
            coverage = try c.decode(Coverage.self, forKey: .coverage)
            heightM = try c.decodeIfPresent(Double.self, forKey: .heightM)
            volumeM3Indicative = try c.decodeIfPresent(Double.self, forKey: .volumeM3Indicative)
            openings = try c.decodeIfPresent([Opening].self, forKey: .openings) ?? []
            objects = try c.decodeIfPresent([CapturedObject].self, forKey: .objects) ?? []
            structureOriginM = try c.decodeIfPresent([Double].self, forKey: .structureOriginM)
            roomType = try c.decodeIfPresent(RoomType.self, forKey: .roomType)
            floor = try c.decodeIfPresent(String.self, forKey: .floor)
            openEdges = try c.decodeIfPresent([Int].self, forKey: .openEdges) ?? []
            captureGroupId = try c.decodeIfPresent(String.self, forKey: .captureGroupId)
            joinedToGroupId = try c.decodeIfPresent(String.self, forKey: .joinedToGroupId)
            headingDeg = try c.decodeIfPresent(Double.self, forKey: .headingDeg)
            headroomAreaM2 = try c.decodeIfPresent(Double.self, forKey: .headroomAreaM2)
        }
    }

    struct RoomType: Codable {
        let guess: String?
        let guessSource: String?
        let confirmed: String?

        enum CodingKeys: String, CodingKey {
            case guess
            case guessSource = "guess_source"
            case confirmed
        }
    }

    struct Opening: Codable {
        let openingId: String
        let category: String
        let positionM: [Double]
        let confidence: String
        let widthM: Double?
        let bottomM: Double?
        let heightM: Double?

        enum CodingKeys: String, CodingKey {
            case openingId = "opening_id"
            case category
            case positionM = "position_m"
            case confidence
            case widthM = "width_m"
            case bottomM = "bottom_m"
            case heightM = "height_m"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            openingId = try c.decode(String.self, forKey: .openingId)
            category = try c.decode(String.self, forKey: .category)
            positionM = try c.decode([Double].self, forKey: .positionM)
            confidence = try c.decode(String.self, forKey: .confidence)
            widthM = try c.decodeIfPresent(Double.self, forKey: .widthM)
            bottomM = try c.decodeIfPresent(Double.self, forKey: .bottomM)
            heightM = try c.decodeIfPresent(Double.self, forKey: .heightM)
        }
    }

    struct CapturedObject: Codable, Equatable {
        let objectId: String
        let category: String
        let positionM: [Double]
        let dimensionsM: [Double]
        let confidence: String
        let customName: String?
        let excluded: Bool
        let yawDeg: Double?

        enum CodingKeys: String, CodingKey {
            case objectId = "object_id"
            case category
            case positionM = "position_m"
            case dimensionsM = "dimensions_m"
            case confidence
            case customName = "custom_name"
            case excluded
            case yawDeg = "yaw_deg"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            objectId = try c.decode(String.self, forKey: .objectId)
            category = try c.decode(String.self, forKey: .category)
            positionM = try c.decode([Double].self, forKey: .positionM)
            dimensionsM = try c.decode([Double].self, forKey: .dimensionsM)
            confidence = try c.decode(String.self, forKey: .confidence)
            customName = try c.decodeIfPresent(String.self, forKey: .customName)
            excluded = try c.decodeIfPresent(Bool.self, forKey: .excluded) ?? false
            yawDeg = try c.decodeIfPresent(Double.self, forKey: .yawDeg)
        }

        var displayName: String {
            if let customName, !customName.isEmpty { return customName }
            return ObjectCategoryCatalog.displayName(for: category)
        }
    }

    struct Coverage: Codable {
        let score: Int
        let confidenceCounts: ConfidenceCounts
        let usable: Bool
        let message: String?

        enum CodingKeys: String, CodingKey {
            case score
            case confidenceCounts = "confidence_counts"
            case usable
            case message
        }

        struct ConfidenceCounts: Codable {
            let high: Int
            let medium: Int
            let low: Int
        }
    }

    struct BoundingDimensions: Codable {
        let widthM: Double
        let lengthM: Double

        enum CodingKeys: String, CodingKey {
            case widthM = "width_m"
            case lengthM = "length_m"
        }
    }

    enum CodingKeys: String, CodingKey {
        case scanSessionId = "scan_session_id"
        case propertyId = "property_id"
        case unitId = "unit_id"
        case organisationId = "organisation_id"
        case captureProvider = "capture_provider"
        case capturedAt = "captured_at"
        case measurementBasis = "measurement_basis"
        case purpose
        case rooms
        case photos
        case notes
        case captureLocation = "capture_location"
        case roomSplits = "room_splits"
        case roomSplitWarnings = "room_split_warnings"
        case photos360 = "photos_360"
        case tour
    }
}
