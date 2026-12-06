// "이전 세이브 가져오기" — port of the Unified Android launcher's legacy save importer (v1.0.4).
// Copies SAVE00.DAT..SAVE29.DAT (and AUTO*.DAT) from an older standalone version / the PC game into BOTH the remaster save folder
// (Documents/saves/<ft>) and the original player's save folder (Documents/saves_orig/<ft>/SAVE). `.ftstate` files go to the
// original player's save-state folder (Documents/savestates_orig/<ft>). Game data is never touched.

import Foundation
import FarlandCore

enum SaveImporter {
    struct Result {
        var dat = 0
        var states = 0
        var skipped = 0
        var summary: String {
            if dat == 0 && states == 0 { return "가져올 세이브를 찾지 못했어요. (SAVE00.DAT~SAVE29.DAT, .ftstate)" }
            var parts: [String] = []
            if dat > 0 { parts.append("세이브 \(dat)개") }
            if states > 0 { parts.append("강제저장(.ftstate) \(states)개") }
            return parts.joined(separator: ", ") + "를 가져왔어요. 리마스터와 원본 모두에서 불러올 수 있어요."
        }
    }

    static func targets(_ version: GameVfs.GameVersion) -> (remaster: URL, orig: URL, state: URL) {
        let docs = IosPlatform.documentsDir
        let remaster = docs.appendingPathComponent("saves", isDirectory: true).appendingPathComponent(version.rawValue, isDirectory: true)
        let orig = docs.appendingPathComponent("saves_orig", isDirectory: true).appendingPathComponent(version.rawValue, isDirectory: true)
            .appendingPathComponent("SAVE", isDirectory: true)
        let state = docs.appendingPathComponent("savestates_orig", isDirectory: true).appendingPathComponent(version.rawValue, isDirectory: true)
        let fm = FileManager.default
        for d in [remaster, orig, state] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
        return (remaster, orig, state)
    }

    /// `urls` may contain files and/or folders (searched recursively).
    static func importSaves(_ version: GameVfs.GameVersion, from urls: [URL]) -> Result {
        let t = targets(version)
        var result = Result()
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { continue }
                for case let f as URL in en { importOne(f, t, &result) }
            } else {
                importOne(url, t, &result)
            }
        }
        FtLog.shared.i("save", "이전 세이브 가져오기 \(version.rawValue): dat=\(result.dat) state=\(result.states) 건너뜀=\(result.skipped)")
        return result
    }

    private static func importOne(_ url: URL, _ t: (remaster: URL, orig: URL, state: URL), _ result: inout Result) {
        let name = url.lastPathComponent
        let low = name.lowercased()
        if name.contains("..") { return }
        let isDat = low.hasSuffix(".dat") && (low.hasPrefix("save") || low.hasPrefix("auto"))
        let isState = low.hasSuffix(".ftstate")
        guard isDat || isState else { return }
        guard let data = try? Data(contentsOf: url), data.count >= 64 else { result.skipped += 1; return }
        if isDat {
            let canonical = name.uppercased()
            if write(data, t.remaster.appendingPathComponent(canonical)) && write(data, t.orig.appendingPathComponent(canonical)) {
                result.dat += 1
                // a re-imported slot is no longer "deleted"
                if let n = Int(canonical.dropFirst(4).prefix(2)) {
                    try? FileManager.default.removeItem(at: SaveData.getDeletedMarker(t.remaster, n))
                }
            } else { result.skipped += 1 }
        } else if write(data, t.state.appendingPathComponent(name)) {
            result.states += 1
        } else { result.skipped += 1 }
    }

    private static func write(_ data: Data, _ dest: URL) -> Bool {
        (try? data.write(to: dest, options: .atomic)) != nil
    }
}
