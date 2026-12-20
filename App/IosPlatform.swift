// iOS implementation of PlatformBridge (Java: MainActivity's PlatformBridge half).
//
// * Preferences  -> UserDefaults, keys prefixed with "ft_port_prefs." (Java: SharedPreferences "ft_port_prefs").
// * Game data    -> the user picks a ZIP / folder with the document picker. iOS forgets access to files outside the
//                   sandbox after a relaunch, so the picked URL is stored as a security-scoped bookmark and resolved again
//                   BEFORE the engine reads "ft1_path" / "ft2_path" (see `restoreBookmarks`).
// * Saves        -> Documents/saves/FT1 and Documents/saves/FT2 (visible in the Files app because UIFileSharingEnabled).
// * requestExit  -> iOS apps must not terminate themselves; the host maps it to "back to launcher".

import UIKit
import UniformTypeIdentifiers
import FarlandCore

final class IosPlatform: NSObject, PlatformBridge, UIDocumentPickerDelegate {
    static var launcherIconSize: Int { 32 }

    private let iosAudio = IosAudio()
    var audio: AudioBridge { iosAudio }
    let cacheDir: URL
    var isAndroid: Bool { false }

    /// Wired by `GameHost` after the engine exists.
    var onToast: ((String) -> Void)?
    var onExit: (() -> Void)?
    var onSourcePicked: ((URL, GameVfs.GameVersion) -> Void)?
    var onEditFaces: (() -> Void)?

    private let defaults = UserDefaults.standard
    private let prefix = "ft_port_prefs."
    private var scopedURLs: [URL] = []
    private var pendingPick: GameVfs.GameVersion = .unknown
    private var pendingZip = false
    private var lastHaptic = Date.distantPast

    override init() {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        cacheDir = caches.appendingPathComponent("FarlandTactics", isDirectory: true)
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        super.init()
        restoreBookmarks()
    }

    static var documentsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    }

    // MARK: PlatformBridge

    func getPreference(_ key: String, _ defaultValue: String) -> String {
        defaults.string(forKey: prefix + key) ?? defaultValue
    }

    func setPreference(_ key: String, _ value: String) {
        defaults.set(value, forKey: prefix + key)
    }

    func getSaveDir(_ version: GameVfs.GameVersion) -> URL {
        let dir = IosPlatform.documentsDir
            .appendingPathComponent("saves", isDirectory: true)
            .appendingPathComponent(version.rawValue, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func requestExit() {
        DispatchQueue.main.async { self.onExit?() }
    }

    func editFaces() -> Bool {
        guard onEditFaces != nil else { return false }
        DispatchQueue.main.async { self.onEditFaces?() }
        return true
    }

    func showToast(_ message: String) {
        DispatchQueue.main.async { self.onToast?(message) }
    }

    func vibrate(_ a: Int, _ b: Int) {
        // a = duration ms, b = amplitude 1...255 (Android VibrationEffect). Map amplitude to an impact style.
        let now = Date()
        if now.timeIntervalSince(lastHaptic) < 0.04 { return }
        lastHaptic = now
        let style: UIImpactFeedbackGenerator.FeedbackStyle = b >= 170 ? .heavy : (b >= 85 ? .medium : .light)
        DispatchQueue.main.async { UIImpactFeedbackGenerator(style: style).impactOccurred() }
    }

    /// `flag` = pick a ZIP (Java `pickZip`); otherwise a game folder. The launcher has separate buttons for both.
    func requestPickGameData(_ version: GameVfs.GameVersion, _ flag: Bool) {
        pendingPick = version
        pendingZip = flag
        DispatchQueue.main.async { self.presentPicker() }
    }

    // MARK: Document picker

    private func presentPicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: pendingZip ? [.zip] : [.folder], asCopy: false)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        IosPlatform.topViewController()?.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        adopt(url)
    }

    /// Also used by the SwiftUI `fileImporter` path.
    func adopt(_ url: URL) {
        if url.startAccessingSecurityScopedResource() { scopedURLs.append(url) }
        let probed = GameVfs.probeSource(url)
        guard probed == .ft1 || probed == .ft2 else {
            showToast("유효한 파랜드 택틱스 1 또는 2 데이터(폴더/ZIP)가 아닙니다: " + url.lastPathComponent)
            return
        }
        if pendingPick != .unknown && pendingPick != probed {
            showToast("선택한 데이터는 파랜드 택틱스 \(probed == .ft1 ? "1" : "2")이라 그쪽에 등록했어요.")
        }
        if let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(bookmark, forKey: "bookmark." + probed.rawValue)
        }
        onSourcePicked?(url, probed)
    }

    /// Resolve stored bookmarks and publish the resulting paths as "ft1_path" / "ft2_path" so
    /// `GameEngine.restoreSavedSources()` finds them.
    private func restoreBookmarks() {
        for version in [GameVfs.GameVersion.ft1, .ft2] {
            let key = "bookmark." + version.rawValue
            guard let data = defaults.data(forKey: key) else { continue }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
                defaults.removeObject(forKey: key)
                continue
            }
            if url.startAccessingSecurityScopedResource() { scopedURLs.append(url) }
            if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                defaults.set(fresh, forKey: key)
            }
            setPreference(version == .ft1 ? "ft1_path" : "ft2_path", url.path)
        }
    }

    static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
