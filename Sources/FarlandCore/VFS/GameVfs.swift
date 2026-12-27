// Port of com.ftport.core.vfs.GameVfs
//
// A read-only virtual file system over either
//   * a folder the user picked (security-scoped access must already be started by the caller), or
//   * a FT1_Win_* / FT2_Win_* .zip file.
// Paths are case-insensitive and use "/" (backslashes are accepted), exactly like the Java version.
import Foundation

public enum VfsError: Error {
    case sourceNotFound(URL)
}

public final class GameVfs {
    /// Raw values match Java `GameVersion.name()`; they are used in the stream-cache folder name.
    public enum GameVersion: String {
        case unknown = "UNKNOWN"
        case ft1 = "FT1"
        case ft2 = "FT2"
    }

    private enum Source {
        case file(URL)
        case zip(ZipArchive.Entry)
    }

    public let sourceURL: URL
    public let isZip: Bool
    public let version: GameVersion
    public let hasHardMode: Bool
    public let hasNewData: Bool
    public let hasVoiceMode: Bool
    public let hasMp3Bgm: Bool
    public let hasOggBgm: Bool
    public let hasMidiBgm: Bool
    /// Android v1.0.50: `_inmm.ini` CD-track mapping (index = CD track number; 0/1 unused).
    private let inmmTracks: [String]

    private let cacheDir: URL?
    private let index: [String: Source]
    private var zip: ZipArchive?

    public var fileCount: Int { index.count }

    // MARK: - Init

    public init(source: URL, cacheDir: URL?) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDir) else {
            throw VfsError.sourceNotFound(source)
        }

        // Everything is built in locals first so `self` is never touched before it is fully initialized.
        var idx: [String: Source] = [:]
        var archive: ZipArchive?
        let zipMode: Bool

        if isDir.boolValue {
            zipMode = false
            GameVfs.indexDirectory(source, prefix: "", into: &idx)
        } else {
            zipMode = true
            let a = try ZipArchive(url: source)
            archive = a
            for e in a.entries where !e.isDirectory {
                let key = GameVfs.normalize(e.name)
                if GameVfs.isIgnoredArchiveEntry(key) { continue }       // v1.0.3: macOS zip junk is never indexed
                idx[key] = .zip(e)
            }
        }
        GameVfs.stripWrapperPrefixIfNeeded(&idx)

        let finalIndex = idx
        let has: (String) -> Bool = { finalIndex[GameVfs.normalize($0)] != nil }

        let isFT2 = has("data/vsllst.dat") || has("bmp/town00.bmp") || has("data/event00.dat") || has("ft2.exe")
        let isFT1 = has("data/grplist.dat") || has("ft.exe") || (has("data/event01.dat") && !isFT2)

        self.sourceURL = source
        self.cacheDir = cacheDir
        self.isZip = zipMode
        self.zip = archive
        self.index = finalIndex
        self.version = isFT2 ? .ft2 : (isFT1 ? .ft1 : .unknown)
        self.hasHardMode = has("data/hard.dat")
        self.hasNewData = has("data/race.ndt") && has("data/item.ndt") && has("data/magic.ndt")
        self.hasVoiceMode = has("data/voice01.dat") || has("data/voice00.dat")
        // Android v1.0.50: _inmm.ini is parsed before the BGM probes, so a copy whose music
        // only exists through the ini mapping still counts as having MP3 BGM.
        let tracks = GameVfs.loadInmmTracks(index: finalIndex, zip: archive)
        self.inmmTracks = tracks
        self.hasMp3Bgm = has("bgm/track02.mp3") || GameVfs.inmmTrackPath(tracks, 2) != nil
        self.hasOggBgm = has("music/track02.ogg")
        self.hasMidiBgm = has("midi/bgm00.mid")
    }

    /// Parses `_inmm.ini` identically to the original PC _inmm.dll / native audio_hle.cpp
    /// (Android v1.0.50): index 0 unused, index 1 = CD data track, line 1 = CD Track 2
    /// (bgmId 0), line 2 = CD Track 3 (bgmId 1), ... Blank and `;` comment lines are skipped
    /// (they do not consume a track slot), exactly like the Java loader.
    private static func loadInmmTracks(index: [String: Source], zip: ZipArchive?) -> [String] {
        var tracks = ["", ""]   // Track 0 unused, Track 1 data track
        guard let src = index[normalize("_inmm.ini")] else { return tracks }
        let raw: [UInt8]?
        switch src {
        case .file(let url):
            raw = (try? Data(contentsOf: url, options: .mappedIfSafe)).map { [UInt8]($0) }
        case .zip(let entry):
            raw = zip.flatMap { try? $0.read(entry) }
        }
        guard let raw = raw, !raw.isEmpty else { return tracks }
        let txt = TextCodec.decode(raw[...], as: TextCodec.cp949)
        for line in txt.components(separatedBy: .newlines) {
            let trimmed = TextCodec.javaTrim(line)
            if trimmed.isEmpty || trimmed.hasPrefix(";") { continue }
            tracks.append(normalize(trimmed))
        }
        return tracks
    }

    private static func inmmTrackPath(_ tracks: [String], _ trackNo: Int) -> String? {
        guard trackNo >= 2, trackNo < tracks.count else { return nil }
        let path = tracks[trackNo]
        return path.isEmpty ? nil : path
    }

    /// Resolves a CD track number (bgmId + 2) via `_inmm.ini` when present, or nil if not listed.
    public func resolveInmmTrackPath(_ trackNo: Int) -> String? {
        GameVfs.inmmTrackPath(inmmTracks, trackNo)
    }

    public func close() {
        zip = nil
    }

    /// Java: GameVfs.probeSource(File). Since v1.0.3 a source only counts when the core game files are there
    /// (`hasCoreGameAssets`), so a half-copied folder or an unrelated zip is rejected instead of opening a broken game.
    public static func probeSource(_ url: URL) -> GameVersion {
        guard let vfs = try? GameVfs(source: url, cacheDir: nil) else { return .unknown }
        let v = vfs.hasCoreGameAssets() ? vfs.version : .unknown
        vfs.close()
        return v
    }

    /// Java `isIgnoredArchiveEntry` (v1.0.3). `s` is an already normalized (lower-case, '/') path.
    static func isIgnoredArchiveEntry(_ s: String?) -> Bool {
        guard let s = s, !s.isEmpty else { return true }
        if s.hasPrefix("__macosx/") || s.contains("/__macosx/") { return true }
        var name = Substring(s)
        if let slash = s.lastIndex(of: "/") { name = s[s.index(after: slash)...] }
        return name.isEmpty || name.hasPrefix("._") || name == ".ds_store" || name == "thumbs.db"
    }

    /// Java `hasCoreGameAssets` (v1.0.3): the minimum set of files a playable FT1 / FT2 copy has.
    public func hasCoreGameAssets() -> Bool {
        if version == .unknown { return false }
        guard exists("data/race.dat"), exists("data/item.dat"), exists("data/magic.dat") else { return false }
        if version == .ft1 {
            guard exists("data/event01.dat") else { return false }
            return (exists("data/stage001.dat") || exists("data/stage01.dat")) && exists("map/stage01.map")
        }
        if exists("data/event00.dat") || exists("data/event01.dat") {
            return exists("map/stage02.map") || exists("map/stage01.map")
        }
        return false
    }

    // MARK: - Path handling

    /// Java: replace('\\','/'), trim(), strip leading "./" and "/", lowercase(Locale.ROOT)
    public static func normalize(_ s: String?) -> String {
        guard let s = s else { return "" }
        var t = TextCodec.javaTrim(s.replacingOccurrences(of: "\\", with: "/"))
        while t.hasPrefix("./") { t.removeFirst(2) }
        while t.hasPrefix("/") { t.removeFirst() }
        return t.lowercased()
    }

    private static func indexDirectory(_ dir: URL, prefix: String, into index: inout [String: Source]) {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: []) else { return }
        for child in children {
            var name = child.lastPathComponent
            if name.hasPrefix(".") || name == "__MACOSX" { continue }
            if !prefix.isEmpty { name = prefix + "/" + name }
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                indexDirectory(child, prefix: name, into: &index)
            } else {
                index[normalize(name)] = .file(child)
            }
        }
    }

    /// Users often zip/copy the game inside an extra top-level folder. If `data/race.dat` is not at the root, find
    /// `<prefix>/data/race.dat` (else `<prefix>/data/item.dat`) and drop `<prefix>/` from every key.
    /// v1.0.3: among several candidates the SHORTEST prefix wins (the outermost wrapper) and junk entries never count.
    /// Java iterates a HashMap (arbitrary order for equal lengths); sorted order makes ties deterministic.
    private static func stripWrapperPrefixIfNeeded(_ index: inout [String: Source]) {
        if index["data/race.dat"] != nil || index["data/item.dat"] != nil { return }

        func shortestPrefix(for file: String) -> String? {
            var best: String? = nil
            for key in index.keys.sorted() where !isIgnoredArchiveEntry(key) && key.hasSuffix("/" + file) {
                let prefix = String(key.dropLast(file.count))
                if best == nil || prefix.utf16.count < best!.utf16.count { best = prefix }
            }
            return best
        }
        guard let prefix = shortestPrefix(for: "data/race.dat") ?? shortestPrefix(for: "data/item.dat"), !prefix.isEmpty else { return }

        var remapped: [String: Source] = [:]
        remapped.reserveCapacity(index.count)
        for (k, v) in index {
            remapped[k.hasPrefix(prefix) ? String(k.dropFirst(prefix.count)) : k] = v
        }
        index = remapped
    }

    // MARK: - Queries

    public func exists(_ path: String) -> Bool {
        index[GameVfs.normalize(path)] != nil
    }

    /// Whole file as stored (may still be SZDD-compressed). nil when missing or unreadable.
    public func readRaw(_ path: String) -> [UInt8]? {
        guard let src = index[GameVfs.normalize(path)] else { return nil }
        switch src {
        case .file(let url):
            guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return [UInt8](d)
        case .zip(let entry):
            guard let zip = zip else { return nil }
            return try? zip.read(entry)
        }
    }

    /// readRaw + transparent SZDD decompression.
    public func readDecompressed(_ path: String) -> [UInt8]? {
        guard let raw = readRaw(path) else { return nil }
        return SzddDecompressor.decompress(raw)
    }

    /// A real file on disk for APIs that need one (AVAudioPlayer for BGM, etc.).
    /// Zip entries are extracted once into `cacheDir/zip_stream_<VERSION>/<path>`.
    public func fileForStreaming(_ path: String) -> URL? {
        let key = GameVfs.normalize(path)
        guard let src = index[key] else { return nil }
        switch src {
        case .file(let url):
            return url
        case .zip:
            guard let cacheDir = cacheDir else { return nil }
            let target = cacheDir
                .appendingPathComponent("zip_stream_" + version.rawValue, isDirectory: true)
                .appendingPathComponent(key)
            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: target.path),
               let size = attrs[.size] as? NSNumber, size.intValue > 0 {
                return target
            }
            guard var raw = readRaw(key) else { return nil }
            if SzddDecompressor.isSzdd(raw) { raw = SzddDecompressor.decompress(raw) }
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(raw).write(to: target, options: .atomic)
                return target
            } catch {
                return nil
            }
        }
    }

    /// Sorted (UTF-16 code-unit order, like Java String.compareTo) list of normalized paths.
    /// `prefix` is a folder ("data"), `suffix` an optional extension filter (".bmp").
    public func listFiles(_ prefix: String, _ suffix: String?) -> [String] {
        var p = GameVfs.normalize(prefix)
        if !p.isEmpty && !p.hasSuffix("/") { p += "/" }
        let s = (suffix ?? "").lowercased()
        let hits = index.keys.filter { $0.hasPrefix(p) && (s.isEmpty || $0.hasSuffix(s)) }
        return hits.sorted { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) }
    }
}
