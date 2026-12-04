import Foundation

struct AppError {
    let site: Site
    let underlying: Error?
    let occurredAt: Date

    @MainActor
    init(site: Site, underlying: Error?) {
        self.site = site
        self.underlying = underlying
        self.occurredAt = Date()
        DiagnosticsLog.shared.record(copyableDetails, category: .error)
    }

    enum Site: String {
        case healthCheck = "HEALTH_CHECK"
        case sessionCreate = "SESSION_CREATE"
        case captureUpload = "CAPTURE_UPLOAD"
        case captureNoRoom = "CAPTURE_NO_ROOM"
        case captureFailed = "CAPTURE_FAILED"
        case photoAdd = "PHOTO_ADD"
        case photoUpload = "PHOTO_UPLOAD"
        case photoTooLarge = "PHOTO_TOO_LARGE"
        case noteAdd = "NOTE_ADD"
        case noteUpdate = "NOTE_UPDATE"
        case noteDelete = "NOTE_DELETE"
        case photoDelete = "PHOTO_DELETE"
        case photoLoad = "PHOTO_LOAD"
        case roomTypeUpdate = "ROOM_TYPE_UPDATE"
        case roomLabelUpdate = "ROOM_LABEL_UPDATE"
        case roomSplit = "ROOM_SPLIT"
        case roomFloorUpdate = "ROOM_FLOOR_UPDATE"
        case roomDelete = "ROOM_DELETE"
        case resultImageLoad = "RESULT_IMAGE_LOAD"
        case resultImageDecode = "RESULT_IMAGE_DECODE"
        case resultPDFLoad = "RESULT_PDF_LOAD"
        case dollhouseExport = "DOLLHOUSE_EXPORT"
        case accessLog = "ACCESS_LOG"
        case historyImageDownload = "HISTORY_IMAGE_DOWNLOAD"
        case historyPDFDownload = "HISTORY_PDF_DOWNLOAD"
        case historySessionFetch = "HISTORY_SESSION_FETCH"
        case historyServerDelete = "HISTORY_SERVER_DELETE"
        case historyTokenMissing = "HISTORY_TOKEN_MISSING"
        case historyFloorUpdate = "HISTORY_FLOOR_UPDATE"
        case uploadCancelled = "UPLOAD_CANCELLED"
        case groupPlacement = "GROUP_PLACEMENT"

        var defaultMessage: String {
            switch self {
            case .captureNoRoom:
                return "Capture finished without a usable room."
            case .resultImageDecode:
                return "The floor plan image couldn't be decoded."
            case .dollhouseExport:
                return "Couldn't build the 3D model file."
            case .photoUpload:
                return "Couldn't read the selected photo."
            case .photoTooLarge:
                return "Photos are limited to 25MB. Please choose a smaller photo."
            case .uploadCancelled:
                return "Upload cancelled."
            case .historyTokenMissing:
                return "This scan's access token is gone from this device (likely a backup restore). Delete it from history and re-share the original link to get a working one."
            default:
                return "Something went wrong."
            }
        }
    }

    var code: String {
        if let reasonSuffix {
            return "VS-\(site.rawValue)-\(reasonSuffix)"
        }
        return "VS-\(site.rawValue)"
    }

    private var reasonSuffix: String? {
        if underlying is CancellationError {
            return "CANCELLED"
        }
        guard let underlying else { return nil }
        if let scanError = underlying as? ScanServiceError {
            switch scanError {
            case .unexpectedStatus(let status, _):
                return "\(status)"
            case .transport(let transportError):
                let nsError = transportError as NSError
                if nsError.domain == NSURLErrorDomain {
                    return "NETWORK-\(nsError.code)"
                }
                return "NETWORK"
            case .noFloorPlanYet:
                return "NO-FLOORPLAN"
            case .notConfigured:
                return "NOT-CONFIGURED"
            }
        }
        return "ERR"
    }

    var userMessage: String {
        if underlying is CancellationError {
            return "Cancelled."
        }
        guard let scanError = underlying as? ScanServiceError else {
            return underlying?.localizedDescription ?? site.defaultMessage
        }
        switch scanError {
        case .transport:
            return site.defaultMessage
        case .unexpectedStatus, .noFloorPlanYet, .notConfigured:
            return scanError.errorDescription ?? site.defaultMessage
        }
    }

    var isLikelyRetryable: Bool {
        if underlying is CancellationError {
            return false
        }
        guard let scanError = underlying as? ScanServiceError else { return true }
        switch scanError {
        case .unexpectedStatus(let status, _):
            if status == 429 {
                return true
            }
            return !(400...499).contains(status)
        case .transport:
            return true
        case .noFloorPlanYet:
            return false
        case .notConfigured:
            return false
        }
    }

    var copyableDetails: String {
        var lines = [
            "Vuuro Scan error \(code)",
            "When: \(occurredAt.formatted(Date.FormatStyle(date: .abbreviated, time: .standard).locale(AppLanguageSettings.effectiveLocale)))",
            "What: \(userMessage)",
        ]
        if let underlying {
            lines.append("Underlying: \(underlying.localizedDescription)")
        }
        return lines.joined(separator: "\n")
    }
}

struct PlainError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}