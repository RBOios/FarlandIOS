// ◆ 원본 시작 — step 1: turn the data the user picked (folder or ZIP) into a plain folder the native player can read.
//
// The native VFS (vfs.cpp) scans a directory with POSIX calls, so a ZIP has to be unpacked first (the Android app does the
// same). The unpacked copy lives in Application Support (not Documents: it is cache-like and big) and is reused until the ZIP
// changes. The ZIP itself is never modified. Nothing of the game data is part of the app or the repo.

import Foundation
import FarlandCore

enum OrigDataPrep {
    struct Failure: Error { let message: String }

    /// Folder that contains FT.EXE / FT2.EXE (and DATA, BMP, ...). `progress(fraction, text)` is called on a background queue.
    static func prepare(version: GameVfs.GameVersion, sourcePath: String,
                        progress: @escaping (Double, String) -> Void) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourcePath, isDirectory: &isDir) else {
            throw Failure(message: "게임 데이터 경로를 찾을 수 없어요.\n폴더/ZIP을 다시 선택해 주세요.")
        }
        if isDir.boolValue {
            guard let root = findExeRoot(URL(fileURLWithPath: sourcePath), exe: exeName(version)) else {
                throw Failure(message: "\(exeName(version)) 파일이 들어 있는 폴더를 찾지 못했어요.")
            }
            return root
        }
        return try extractZip(version: version, zipURL: URL(fileURLWithPath: sourcePath), progress: progress)
    }

    static func exeName(_ version: GameVfs.GameVersion) -> String { version == .ft2 ? "ft2.exe" : "ft.exe" }

    /// The picked folder itself, or (when it is a wrapper folder such as "FT2_Win_261004") the first sub-folder holding the exe.
    static func findExeRoot(_ top: URL, exe: String, depth: Int = 2) -> URL? {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: top.path) else { return nil }
        if names.contains(where: { $0.lowercased() == exe }) { return top }
        if depth <= 0 { return nil }
        for n in names.sorted() {
            // Android v1.0.40: an interrupted unzip's staging folder may already hold
            // the EXE; never treat it as the game root during discovery.
            if OrigStagedGamePath.isStagedTmpName(n) { continue }
            let child = top.appendingPathComponent(n, isDirectory: true)
            var d: ObjCBool = false
            if fm.fileExists(atPath: child.path, isDirectory: &d), d.boolValue,
               let hit = findExeRoot(child, exe: exe, depth: depth - 1) { return hit }
        }
        return nil
    }

    // MARK: ZIP

    private static func extractZip(version: GameVfs.GameVersion, zipURL: URL,
                                   progress: @escaping (Double, String) -> Void) throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("orig_data", isDirectory: true)
            .appendingPathComponent(version.rawValue, isDirectory: true)
        let attrs = (try? fm.attributesOfItem(atPath: zipURL.path)) ?? [:]
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = Int64(((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0).rounded())
        let stamp = "\(zipURL.lastPathComponent)|\(size)|\(mtime)"
        let stampURL = base.appendingPathComponent(".extracted")
        if let old = try? String(contentsOf: stampURL, encoding: .utf8), old == stamp,
           findExeRoot(base, exe: exeName(version), depth: 0) != nil {
            return base
        }

        progress(0, "ZIP 여는 중…")
        try? fm.removeItem(at: base)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let vfs: GameVfs
        do { vfs = try GameVfs(source: zipURL, cacheDir: nil) } catch {
            throw Failure(message: "ZIP을 열지 못했어요: \(error)")
        }
        defer { vfs.close() }

        let files = vfs.listFiles("", nil)
        let total = max(1, files.count)
        var written = 0
        for (i, rel) in files.enumerated() {
            try autoreleasepool {
                guard let bytes = vfs.readRaw(rel) else { return }
                let target = base.appendingPathComponent(rel)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(bytes).write(to: target, options: .atomic)
                written += 1
            }
            if i % 20 == 0 || i == total - 1 {
                progress(Double(i + 1) / Double(total), "게임 데이터 풀는 중… \(i + 1)/\(total)")
            }
        }
        guard findExeRoot(base, exe: exeName(version), depth: 0) != nil else {
            try? fm.removeItem(at: base)
            throw Failure(message: "ZIP 안에서 \(exeName(version).uppercased())를 찾지 못했어요. (\(written)개 파일)")
        }
        try? stamp.write(to: stampURL, atomically: true, encoding: .utf8)
        var url = base
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? url.setResourceValues(rv)
        return base
    }

    /// Case-insensitive path lookup below `root` (BGM names in the game are upper/lower case mixed, a folder source keeps them).
    static func resolveCaseInsensitive(_ root: URL, _ rel: String) -> URL? {
        let fm = FileManager.default
        var cur = root
        let parts = rel.replacingOccurrences(of: "\\", with: "/").split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
        for part in parts {
            let direct = cur.appendingPathComponent(part)
            if fm.fileExists(atPath: direct.path) { cur = direct; continue }
            guard let names = try? fm.contentsOfDirectory(atPath: cur.path),
                  let hit = names.first(where: { $0.lowercased() == part.lowercased() }) else { return nil }
            cur = cur.appendingPathComponent(hit)
        }
        return fm.fileExists(atPath: cur.path) ? cur : nil
    }
}
