import XCTest
@testable import FarlandCore

final class SzddTests: XCTestCase {
    private func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map { (i: Int) -> UInt8 in
            let a = hex.index(hex.startIndex, offsetBy: i)
            return UInt8(hex[a..<hex.index(a, offsetBy: 2)], radix: 16)!
        }
    }

    // Vectors were produced by a line-by-line Python port that was verified against
    // 136 real SZDD files (BMP header + declared size) from FT1/FT2.
    func testMatchCopiesOverlappingWindow() {
        let out = SzddDecompressor.decompress(bytes("535a444488f0273341000900000007414243f0f3"))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "ABCABCABC")
    }

    func testMatchIntoPrefilledSpaces() {
        let out = SzddDecompressor.decompress(bytes("535a444488f0273341000500000001580001"))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "X    ")
    }

    func testDanglingMatchTokenIsIgnored() {
        let out = SzddDecompressor.decompress(bytes("535a444488f02733410001000000015105"))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "Q")
    }

    func testNonSzddPassesThrough() {
        let raw: [UInt8] = Array("BM not compressed at all".utf8)
        XCTAssertFalse(SzddDecompressor.isSzdd(raw))
        XCTAssertEqual(SzddDecompressor.decompress(raw), raw)
    }
}

final class BytesTests: XCTestCase {
    func testSignedReads() {
        let b: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x80]
        XCTAssertEqual(Bytes.u8(b, 0), 255)
        XCTAssertEqual(Bytes.s8(b, 0), -1)
        XCTAssertEqual(Bytes.u16(b, 4), 0x8000)
        XCTAssertEqual(Bytes.s16(b, 4), -32768)
        XCTAssertEqual(Bytes.s32(b, 0), -1)
    }
}

final class TextCodecTests: XCTestCase {
    func testCp949AndTrim() {
        let b: [UInt8] = [0x20, 0xB7, 0xA1, 0x00, 0x41]   // " 래\0A"
        XCTAssertEqual(TextCodec.decodeCp949Z(b, 0, 5), "래")
    }

    func testAsciiZStopsAtNul() {
        let b: [UInt8] = Array("Hi \0zzz".utf8)
        XCTAssertEqual(TextCodec.decodeAsciiZ(b, 0, 8), "Hi")
    }

    func testShiftJis() {
        let out = TextCodec.decode([0x83, 0x41][...], as: TextCodec.shiftJis)   // ア
        XCTAssertEqual(out, "ア")
    }
}

final class GameVfsTests: XCTestCase {
    private static let zipB64 =
        "UEsDBBQAAAAAAAAAIVwAAAAAAAAAAAAAAAAIAAAAt6EvRGF0YS9QSwMEFAAAAAgAAAAhXEApKJAQAAAAwgEAABAAAAC3oS9EYXRh" +
        "L3JhY2UuZGF0K0pMTtVNSSxJLBplDE0GAFBLAwQUAAAAAAAAACFchDtkawEAAAABAAAAEgAAALehL0RhdGEvdnNsbHN0LmRhdHZQ" +
        "SwMEFAAAAAgAAAAhXAqP1eAWAAAAFAAAABEAAAC3oS9CTVAvVG93bjAwLkJNUAuOcnHp+KBu7MjAycDAwO7o5PzhMwBQSwMEFAAA" +
        "AAAAAAAhXIGZoS8DAAAAAwAAABIAAAC3oS9CR00vVHJhY2swMi5tcDNtcDNQSwMEFAAAAAAAAAAhXJ3/CWwBAAAAAQAAABAAAAC3" +
        "oS9EYXRhL1JhY2UuTkRUclBLAwQUAAAAAAAAACFccTZs5gEAAAABAAAAEAAAALehL0RhdGEvSXRlbS5ORFRpUEsDBBQAAAAAAAAA" +
        "IVxo8gHhAQAAAAEAAAARAAAAt6EvRGF0YS9NYWdpYy5ORFRtUEsDBBQAAAAAAAAAIVzO9K5BAwAAAAMAAAARAAAAt6FcTWlkaVxC" +
        "R00wMC5NSURtaWRQSwECFAMUAAAAAAAAACFcAAAAAAAAAAAAAAAACAAAAAAAAAAAAAAAgAEAAAAAt6EvRGF0YS9QSwECFAMUAAAA" +
        "CAAAACFcQCkokBAAAADCAQAAEAAAAAAAAAAAAAAAgAEmAAAAt6EvRGF0YS9yYWNlLmRhdFBLAQIUAxQAAAAAAAAAIVyEO2RrAQAA" +
        "AAEAAAASAAAAAAAAAAAAAACAAWQAAAC3oS9EYXRhL3ZzbGxzdC5kYXRQSwECFAMUAAAACAAAACFcCo/V4BYAAAAUAAAAEQAAAAAA" +
        "AAAAAAAAgAGVAAAAt6EvQk1QL1Rvd24wMC5CTVBQSwECFAMUAAAAAAAAACFcgZmhLwMAAAADAAAAEgAAAAAAAAAAAAAAgAHaAAAA" +
        "t6EvQkdNL1RyYWNrMDIubXAzUEsBAhQDFAAAAAAAAAAhXJ3/CWwBAAAAAQAAABAAAAAAAAAAAAAAAIABDQEAALehL0RhdGEvUmFj" +
        "ZS5ORFRQSwECFAMUAAAAAAAAACFccTZs5gEAAAABAAAAEAAAAAAAAAAAAAAAgAE8AQAAt6EvRGF0YS9JdGVtLk5EVFBLAQIUAxQA" +
        "AAAAAAAAIVxo8gHhAQAAAAEAAAARAAAAAAAAAAAAAACAAWsBAAC3oS9EYXRhL01hZ2ljLk5EVFBLAQIUAxQAAAAAAAAAIVzO9K5B" +
        "AwAAAAMAAAARAAAAAAAAAAAAAACAAZsBAAC3oVxNaWRpXEJHTTAwLk1JRFBLBQYAAAAACQAJAC0CAADNAQAAAAA="

    private func makeZip() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fixture-\(UUID().uuidString).zip")
        try XCTUnwrap(Data(base64Encoded: Self.zipB64)).write(to: url)
        return url
    }

    func testNormalize() {
        XCTAssertEqual(GameVfs.normalize("  .\\Data\\Race.DAT "), "data/race.dat")
        XCTAssertEqual(GameVfs.normalize("./BMP/A.bmp"), "bmp/a.bmp")
        XCTAssertEqual(GameVfs.normalize("/BMP/A.bmp"), "bmp/a.bmp")
        XCTAssertEqual(GameVfs.normalize("/./BMP/A.bmp"), "./bmp/a.bmp")   // Java order: "./" loop first, then "/" loop
        XCTAssertEqual(GameVfs.normalize(nil), "")
    }

    func testCp949ZipWithWrapperFolder() throws {
        let url = try makeZip()
        defer { try? FileManager.default.removeItem(at: url) }

        // Entry names are CP949 (not valid UTF-8) and everything sits under a wrapper folder "래/".
        let vfs = try GameVfs(source: url, cacheDir: nil)
        XCTAssertTrue(vfs.isZip)
        XCTAssertEqual(vfs.version, .ft2)           // data/vsllst.dat present
        XCTAssertTrue(vfs.hasNewData)
        XCTAssertTrue(vfs.hasMp3Bgm)
        XCTAssertTrue(vfs.hasMidiBgm)               // came from a backslash-separated name
        XCTAssertFalse(vfs.hasHardMode)
        XCTAssertFalse(vfs.hasVoiceMode)
        XCTAssertEqual(vfs.fileCount, 8)            // directory entry is not indexed

        XCTAssertEqual(vfs.listFiles("data", nil),
                       ["data/item.ndt", "data/magic.ndt", "data/race.dat", "data/race.ndt", "data/vsllst.dat"])
        XCTAssertEqual(vfs.listFiles("DATA", ".NDT").count, 3)
    }

    func testReadStoredDeflatedAndSzdd() throws {
        let url = try makeZip()
        defer { try? FileManager.default.removeItem(at: url) }
        let vfs = try GameVfs(source: url, cacheDir: nil)

        XCTAssertEqual(vfs.readRaw("DATA\\race.dat"), Array(String(repeating: "race-data", count: 50).utf8))   // deflate
        XCTAssertEqual(vfs.readRaw("data/vsllst.dat"), [0x76])                                                  // stored
        XCTAssertNil(vfs.readRaw("data/missing.dat"))

        let raw = try XCTUnwrap(vfs.readRaw("bmp/town00.bmp"))
        XCTAssertTrue(SzddDecompressor.isSzdd(raw))
        XCTAssertEqual(vfs.readDecompressed("bmp/town00.bmp").map { String(decoding: $0, as: UTF8.self) }, "ABCABCABC")
    }

    func testStreamingCacheExtractsDecompressedOnce() throws {
        let url = try makeZip()
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("cache-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: cache)
        }
        let vfs = try GameVfs(source: url, cacheDir: cache)

        let f1 = try XCTUnwrap(vfs.fileForStreaming("BMP/Town00.BMP"))
        XCTAssertTrue(f1.path.contains("zip_stream_FT2"))
        XCTAssertEqual(try String(contentsOf: f1, encoding: .utf8), "ABCABCABC")   // SZDD removed
        XCTAssertEqual(vfs.fileForStreaming("bmp/town00.bmp"), f1)                  // cache hit
    }

    func testDirectorySourceAndProbe() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dir-\(UUID().uuidString)")
        let data = root.appendingPathComponent("Wrapper/Data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let map = root.appendingPathComponent("Wrapper/Map")
        try FileManager.default.createDirectory(at: map, withIntermediateDirectories: true)
        for name in ["Race.DAT", "grplist.dat", "item.dat", "magic.dat", "event01.dat", "stage001.dat", ".hidden"] {
            try Data([1]).write(to: data.appendingPathComponent(name))
        }
        try Data([1]).write(to: map.appendingPathComponent("stage01.map"))      // v1.0.3: probe needs the core game files
        defer { try? FileManager.default.removeItem(at: root) }

        let vfs = try GameVfs(source: root, cacheDir: nil)
        XCTAssertFalse(vfs.isZip)
        XCTAssertTrue(vfs.exists("data/race.dat"))          // wrapper prefix stripped
        XCTAssertFalse(vfs.exists("data/.hidden"))
        XCTAssertEqual(vfs.version, .ft1)
        XCTAssertEqual(GameVfs.probeSource(root), .ft1)
        XCTAssertEqual(GameVfs.probeSource(root.appendingPathComponent("nope")), .unknown)
    }

    // MARK: v1.0.3 (Unified APK): junk entries, shortest wrapper prefix, core-asset probe

    private func makeDir(_ files: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vfs-\(UUID().uuidString)")
        for f in files {
            let url = root.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: url)
        }
        return root
    }

    func testIgnoredArchiveEntries() {
        XCTAssertTrue(GameVfs.isIgnoredArchiveEntry(nil))
        XCTAssertTrue(GameVfs.isIgnoredArchiveEntry(""))
        XCTAssertTrue(GameVfs.isIgnoredArchiveEntry("__macosx/data/race.dat"))
        XCTAssertTrue(GameVfs.isIgnoredArchiveEntry("ft/__macosx/data/race.dat"))
        XCTAssertTrue(GameVfs.isIgnoredArchiveEntry("data/._race.dat"))
        XCTAssertTrue(GameVfs.isIgnoredArchiveEntry("data/.ds_store"))
        XCTAssertTrue(GameVfs.isIgnoredArchiveEntry("thumbs.db"))
        XCTAssertTrue(GameVfs.isIgnoredArchiveEntry("data/"))
        XCTAssertFalse(GameVfs.isIgnoredArchiveEntry("data/race.dat"))
        XCTAssertFalse(GameVfs.isIgnoredArchiveEntry("data/a._b"))
    }

    func testShortestWrapperPrefixWins() throws {
        // Sorted order would pick "a/inner/" first; the outermost wrapper "z/" is the shortest.
        let root = try makeDir(["a/inner/data/race.dat", "z/data/race.dat"])
        defer { try? FileManager.default.removeItem(at: root) }
        let vfs = try GameVfs(source: root, cacheDir: nil)
        XCTAssertTrue(vfs.exists("data/race.dat"))
        XCTAssertFalse(vfs.exists("z/data/race.dat"))             // remapped
        XCTAssertTrue(vfs.exists("a/inner/data/race.dat"))        // untouched
    }

    func testWrapperFallsBackToItemDat() throws {
        let root = try makeDir(["w/data/item.dat", "w/data/grplist.dat"])
        defer { try? FileManager.default.removeItem(at: root) }
        let vfs = try GameVfs(source: root, cacheDir: nil)
        XCTAssertTrue(vfs.exists("data/item.dat"))
        XCTAssertFalse(vfs.exists("w/data/item.dat"))
    }

    func testCoreAssetsRequiredForProbe() throws {
        let ft2 = ["data/race.dat", "data/item.dat", "data/magic.dat", "data/vsllst.dat", "data/event00.dat", "map/stage02.map"]
        let ok = try makeDir(ft2)
        defer { try? FileManager.default.removeItem(at: ok) }
        XCTAssertTrue(try GameVfs(source: ok, cacheDir: nil).hasCoreGameAssets())
        XCTAssertEqual(GameVfs.probeSource(ok), .ft2)

        let noMap = try makeDir(Array(ft2.dropLast()))             // stage map missing
        defer { try? FileManager.default.removeItem(at: noMap) }
        XCTAssertFalse(try GameVfs(source: noMap, cacheDir: nil).hasCoreGameAssets())
        XCTAssertEqual(GameVfs.probeSource(noMap), .unknown)

        let unrelated = try makeDir(["docs/readme.txt"])
        defer { try? FileManager.default.removeItem(at: unrelated) }
        XCTAssertEqual(GameVfs.probeSource(unrelated), .unknown)

        let ft1Partial = try makeDir(["data/race.dat", "data/item.dat", "data/magic.dat", "data/grplist.dat", "data/event01.dat"])
        defer { try? FileManager.default.removeItem(at: ft1Partial) }
        XCTAssertEqual(GameVfs.probeSource(ft1Partial), .unknown) // FT1 also needs stage001/stage01 data and map/stage01.map
    }
}
