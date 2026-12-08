// Text appearance shared by every text renderer (Android v1.0.11 / v1.0.13: custom TTF/OTF font + "글꼴 굵기" option).
//
//   * `bold` — false (default): every "bold" text request is drawn in the regular weight; true: bold requests are honoured.
//   * `customFont` — a user-picked TTF/OTF (set by the app's CustomFontManager); nil = built-in font.
//   * `version` — bumped whenever one of them changes so renderers can drop their glyph caches.

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public enum FontPrefs {
    private static let lock = NSLock()
    private static var _bold = false
    private static var _version = 0
    #if canImport(CoreGraphics)
    private static var _custom: CGFont? = nil
    private static var _customName = ""
    #endif

    public static var bold: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _bold }
        set {
            lock.lock(); defer { lock.unlock() }
            if _bold != newValue { _bold = newValue; _version += 1 }
        }
    }

    public static var version: Int { lock.lock(); defer { lock.unlock() }; return _version }

    #if canImport(CoreGraphics)
    public static var customFont: CGFont? { lock.lock(); defer { lock.unlock() }; return _custom }
    public static var customFontName: String { lock.lock(); defer { lock.unlock() }; return _customName }

    public static func setCustomFont(_ font: CGFont?, name: String) {
        lock.lock(); defer { lock.unlock() }
        _custom = font
        _customName = font == nil ? "" : name
        _version += 1
    }
    #endif
}
