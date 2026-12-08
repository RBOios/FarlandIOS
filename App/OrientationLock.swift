// Screen orientation option (Android v1.0.11 "화면 방향": 자동 회전 / 가로 고정 / 세로 고정).
// The Info.plist allows every orientation; this narrows what the app may rotate to at run time.

import UIKit

enum OrientationLock {
    /// 0 auto, 1 landscape, 2 portrait (LauncherSettings.screenOrientation)
    static var mode = 0

    static var mask: UIInterfaceOrientationMask {
        switch mode {
        case 1: return .landscape
        case 2: return .portrait
        default: return UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
        }
    }

    /// Applies a new mode and rotates the interface right away when the current orientation is not allowed any more.
    static func apply(_ newMode: Int) {
        mode = newMode
        DispatchQueue.main.async {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            if #available(iOS 16.0, *) {
                scene?.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                scene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
            } else {
                let target: UIInterfaceOrientation
                switch mode {
                case 1: target = UIDevice.current.orientation == .landscapeRight ? .landscapeRight : .landscapeLeft
                case 2: target = .portrait
                default: return UIViewController.attemptRotationToDeviceOrientation()
                }
                UIDevice.current.setValue(target.rawValue, forKey: "orientation")
                UIViewController.attemptRotationToDeviceOrientation()
            }
        }
    }
}

final class FarlandAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}
