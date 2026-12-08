// Custom TTF/OTF font (Android v1.0.11 CustomFontManager): the user picks a font file in the Files picker, it is validated, copied into
// the app's own Application Support folder and handed to FontPrefs, which the remaster text renderer and the original game's GDI
// text rasterizer both use. "기본 폰트로 복원" deletes the copy again.

import CoreGraphics
import Foundation
import FarlandCore

enum CustomFontManager {
    enum FontError: LocalizedError {
        case unreadable, notAFont, tooLarge
        var errorDescription: String? {
            switch self {
            case .unreadable: return "글꼴 파일을 읽을 수 없어요."
            case .notAFont: return "TTF/OTF 글꼴 파일이 아니에요."
            case .tooLarge: return "글꼴 파일이 너무 커요 (최대 40MB)."
            }
        }
    }

    private static let defaults = UserDefaults.standard
    private static let nameKey = "customFontFileName"
    private static let displayKey = "customFontDisplayName"

    private static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CustomFont", isDirectory: true)
    }

    /// Display name of the active custom font, nil = built-in font.
    static var activeName: String? {
        FontPrefs.customFont == nil ? nil : defaults.string(forKey: displayKey)
    }

    /// Call once at launch: re-activates the font that was installed in an earlier run.
    static func loadSaved() {
        guard let file = defaults.string(forKey: nameKey) else { return }
        let url = folder.appendingPathComponent(file)
        guard let font = makeFont(url) else {
            defaults.removeObject(forKey: nameKey)
            defaults.removeObject(forKey: displayKey)
            return
        }
        FontPrefs.setCustomFont(font, name: defaults.string(forKey: displayKey) ?? file)
    }

    /// Installs the picked file (security-scoped URL from the Files picker).
    @discardableResult
    static func install(from picked: URL) throws -> String {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: picked.path) else { throw FontError.unreadable }
        if let size = attrs[.size] as? NSNumber, size.intValue > 40 * 1024 * 1024 { throw FontError.tooLarge }
        guard let data = try? Data(contentsOf: picked), !data.isEmpty else { throw FontError.unreadable }
        let ext = picked.pathExtension.lowercased() == "otf" ? "otf" : "ttf"
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileName = "custom-\(Int(Date().timeIntervalSince1970)).\(ext)"
        let dest = folder.appendingPathComponent(fileName)
        try data.write(to: dest, options: .atomic)
        guard let font = makeFont(dest) else {
            try? fm.removeItem(at: dest)
            throw FontError.notAFont
        }
        // remove older copies only after the new one is known to be good
        if let items = try? fm.contentsOfDirectory(atPath: folder.path) {
            for item in items where item != fileName { try? fm.removeItem(at: folder.appendingPathComponent(item)) }
        }
        let display = (font.fullName as String?) ?? picked.deletingPathExtension().lastPathComponent
        defaults.set(fileName, forKey: nameKey)
        defaults.set(display, forKey: displayKey)
        FontPrefs.setCustomFont(font, name: display)
        return display
    }

    /// "기본 폰트로 복원"
    static func reset() {
        defaults.removeObject(forKey: nameKey)
        defaults.removeObject(forKey: displayKey)
        try? FileManager.default.removeItem(at: folder)
        FontPrefs.setCustomFont(nil, name: "")
    }

    private static func makeFont(_ url: URL) -> CGFont? {
        guard let provider = CGDataProvider(url: url as CFURL), let font = CGFont(provider) else { return nil }
        // reject files whose first glyph lookup fails entirely (corrupt tables)
        guard font.numberOfGlyphs > 0 else { return nil }
        return font
    }
}
