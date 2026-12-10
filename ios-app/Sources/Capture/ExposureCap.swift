import AVFoundation
import ARKit
import Foundation

enum ExposureCapSettings {
    private static let key = "shortExposureEnabled"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

enum HighResPhotoSettings {
    static let key = "highResPhotosEnabled"
    static let defaultValue = false

    static func isEnabled(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) == nil ? defaultValue : defaults.bool(forKey: key)
    }

    static var isEnabled: Bool {
        isEnabled(.standard)
    }
}

enum ExposureCap {
    static let targetSeconds = 1.0 / 120.0
    private static var applied = false

    static func cappedDuration(minimum: CMTime, maximum: CMTime, target: Double = targetSeconds) -> CMTime {
        let wanted = CMTime(seconds: target, preferredTimescale: 1_000_000)
        if CMTimeCompare(wanted, minimum) < 0 { return minimum }
        if CMTimeCompare(wanted, maximum) > 0 { return maximum }
        return wanted
    }

    static func applyIfEnabled() {
        guard ExposureCapSettings.isEnabled, !applied else { return }
        guard let device = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera else {
            DiagnosticsLog.shared.record("Shorter exposure: the camera cannot be set from here", category: .error)
            return
        }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            let format = device.activeFormat
            let duration = cappedDuration(minimum: format.minExposureDuration, maximum: format.maxExposureDuration)
            device.activeMaxExposureDuration = duration
            applied = true
            DiagnosticsLog.shared.record("Shorter exposure on: the longest exposure is \(Int((1 / duration.seconds).rounded())) of a second", category: .state)
        } catch {
            DiagnosticsLog.shared.record("Shorter exposure could not be set: \(error.localizedDescription)", category: .error)
        }
    }

    static func restore() {
        guard applied else { return }
        applied = false
        guard let device = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.activeMaxExposureDuration = device.activeFormat.maxExposureDuration
            DiagnosticsLog.shared.record("Shorter exposure off: the camera is back to automatic", category: .state)
        } catch {
            DiagnosticsLog.shared.record("The camera exposure could not be set back: \(error.localizedDescription)", category: .error)
        }
    }
}
