import SwiftUI
import UIKit

final class VuuroAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        CrashWatch.shared.start()
        ModelQualitySettings.applyFloorPlanFirst()
        return true
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}

enum OrientationLock {
    static var mask: UIInterfaceOrientationMask = .allButUpsideDown
    private(set) static var portraitHolds = 0

    @MainActor
    static func holdPortrait() {
        portraitHolds += 1
        set(.portrait)
    }

    @MainActor
    static func releasePortrait() {
        portraitHolds = max(0, portraitHolds - 1)
        if portraitHolds == 0 {
            set(.allButUpsideDown)
        }
    }

    @MainActor
    static func set(_ newMask: UIInterfaceOrientationMask) {
        mask = newMask
        for case let windowScene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in windowScene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            if newMask == .portrait {
                windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
        }
    }
}

@MainActor
private struct RotationUnlockedModifier: ViewModifier {
    @State private var previousMask: UIInterfaceOrientationMask?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if previousMask == nil {
                    previousMask = OrientationLock.mask
                }
                OrientationLock.set(.allButUpsideDown)
            }
            .onDisappear {
                OrientationLock.set(OrientationLock.portraitHolds > 0 ? .portrait : (previousMask ?? .portrait))
                previousMask = nil
            }
    }
}

@MainActor
private struct PortraitLockedModifier: ViewModifier {
    @State private var holding = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !holding else { return }
                holding = true
                OrientationLock.holdPortrait()
            }
            .onDisappear {
                guard holding else { return }
                holding = false
                OrientationLock.releasePortrait()
            }
    }
}

extension View {
    func portraitLocked() -> some View {
        modifier(PortraitLockedModifier())
    }

    func rotationUnlocked() -> some View {
        modifier(RotationUnlockedModifier())
    }
}
