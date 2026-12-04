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
                OrientationLock.set(previousMask ?? .portrait)
                previousMask = nil
            }
    }
}

@MainActor
private struct PortraitLockedModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onAppear { OrientationLock.set(.portrait) }
            .onDisappear { OrientationLock.set(.allButUpsideDown) }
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
