// Minimal random-access ZIP reader (replaces java.util.zip.ZipFile, which iOS does not have).
//
//  * The archive is memory-mapped, so the 350 MB FT2 zip never gets loaded into RAM.
//  * Only the central directory is parsed up front; entries are inflated on demand.
//  * Supports stored (0) and deflate (8) entries and Zip64 sizes/offsets.
//  * File names: strict UTF-8 first (what java.util.zip.ZipFile does); if any name is not valid
//    UTF-8 the whole archive falls back to CP949, exactly like GameVfs.openZipWithFallbackCharset.
//  * Instances are immutable after init, so concurrent `read` calls are safe.
import Foundation
#if canImport(Compression)
import Compression
#endif

public enum ZipError: Error, Equatable {
    case notAZip
    case truncated
    case corrupt(String)
    case unsupportedMethod(Int)
    case inflateFailed
}

public final class ZipArchive {
    public struct Entry {
        public let name: String
        public let method: Int
        public let compressedSize: Int
        public let uncompressedSize: Int
        public let localHeaderOffset: Int
        public var isDirectory: Bool { name.hasSuffix("/") }
    }

    public let entries: [Entry]
    private let data: Data

    public init(url: URL) throws {
        let d = try Data(contentsOf: url, options: .alwaysMapped)
        self.data = d
        self.entries = try ZipArchive.parseCentralDirectory(d)
    }

    // MARK: - Reading

    public func read(_ e: Entry) throws -> [UInt8] {
        let r = LE(data)
        let lh = e.localHeaderOffset
        guard try r.u32(lh) == 0x0403_4B50 else { throw ZipError.corrupt("bad local header for \(e.name)") }
        let nameLen = try r.u16(lh + 26)
        let extraLen = try r.u16(lh + 28)
        let start = lh + 30 + nameLen + extraLen
        guard start >= 0, start + e.compressedSize <= data.count else { throw ZipError.truncated }

        switch e.method {
        case 0:
            let a = data.startIndex + start
            return [UInt8](data[a..<(a + e.compressedSize)])
        case 8:
            return try inflate(offset: start, compressedSize: e.compressedSize, expected: e.uncompressedSize)
        default:
            throw ZipError.unsupportedMethod(e.method)
        }
    }

    private func inflate(offset: Int, compressedSize: Int, expected: Int) throws -> [UInt8] {
        if expected == 0 { return [] }
        #if canImport(Compression)
        var out = [UInt8](repeating: 0, count: expected)
        // COMPRESSION_ZLIB in Apple's Compression framework decodes *raw* deflate (RFC 1951),
        // which is exactly what a zip entry stores.
        let produced: Int = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
            guard let base = raw.baseAddress else { return 0 }
            let src = base.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
            return out.withUnsafeMutableBufferPointer { dst -> Int in
                guard let d = dst.baseAddress else { return 0 }
                return compression_decode_buffer(d, expected, src, compressedSize, nil, COMPRESSION_ZLIB)
            }
        }
        guard produced == expected else { throw ZipError.inflateFailed }
        return out
        #else
        throw ZipError.unsupportedMethod(8)
        #endif
    }

    // MARK: - Central directory

    private struct RawEntry {
        let nameBytes: [UInt8]
        let utf8Flag: Bool
        let method: Int
        let csize: Int
        let usize: Int
        let lho: Int
    }

    /// Little-endian, bounds-checked reader over `Data`.
    private struct LE {
        let d: Data
        init(_ d: Data) { self.d = d }

        func u16(_ o: Int) throws -> Int {
            guard o >= 0, o + 2 <= d.count else { throw ZipError.truncated }
            let i = d.startIndex + o
            return Int(d[i]) | (Int(d[i + 1]) << 8)
        }

        func u32(_ o: Int) throws -> Int {
            guard o >= 0, o + 4 <= d.count else { throw ZipError.truncated }
            let i = d.startIndex + o
            return Int(d[i]) | (Int(d[i + 1]) << 8) | (Int(d[i + 2]) << 16) | (Int(d[i + 3]) << 24)
        }

        func u64(_ o: Int) throws -> Int {
            let lo = try u32(o)
            let hi = try u32(o + 4)
            guard hi < 0x8000_0000 else { throw ZipError.corrupt("zip64 value too large") }
            return lo | (hi << 32)
        }

        func bytes(_ o: Int, _ n: Int) throws -> [UInt8] {
            guard o >= 0, n >= 0, o + n <= d.count else { throw ZipError.truncated }
            let a = d.startIndex + o
            return [UInt8](d[a..<(a + n)])
        }
    }

    private static func parseCentralDirectory(_ d: Data) throws -> [Entry] {
        let r = LE(d)
        let n = d.count
        guard n >= 22 else { throw ZipError.notAZip }

        // End Of Central Directory: scan backwards (comment may be up to 65535 bytes).
        var eocd = -1
        var i = n - 22
        let lowest = max(0, n - 22 - 65535)
        while i >= lowest {
            if try r.u32(i) == 0x0605_4B50 {
                eocd = i
                break
            }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }

        var total = try r.u16(eocd + 10)
        var cdOff = try r.u32(eocd + 16)
        let cdSize16 = try r.u32(eocd + 12)

        if total == 0xFFFF || cdOff == 0xFFFF_FFFF || cdSize16 == 0xFFFF_FFFF, eocd >= 20 {
            let loc = try r.u32(eocd - 20)
            if loc == 0x0706_4B50 {
                let z64 = try r.u64(eocd - 20 + 8)
                if try r.u32(z64) == 0x0606_4B50 {
                    total = try r.u64(z64 + 32)
                    cdOff = try r.u64(z64 + 48)
                }
            }
        }

        var raws: [RawEntry] = []
        raws.reserveCapacity(total)
        var pos = cdOff
        for _ in 0..<total {
            guard try r.u32(pos) == 0x0201_4B50 else { throw ZipError.corrupt("bad central directory entry") }
            let flags = try r.u16(pos + 8)
            let method = try r.u16(pos + 10)
            var csize = try r.u32(pos + 20)
            var usize = try r.u32(pos + 24)
            let nameLen = try r.u16(pos + 28)
            let extraLen = try r.u16(pos + 30)
            let commentLen = try r.u16(pos + 32)
            var lho = try r.u32(pos + 42)
            let nameStart = pos + 46

            if csize == 0xFFFF_FFFF || usize == 0xFFFF_FFFF || lho == 0xFFFF_FFFF {
                var e = nameStart + nameLen
                let eEnd = e + extraLen
                while e + 4 <= eEnd {
                    let id = try r.u16(e)
                    let sz = try r.u16(e + 2)
                    if id == 0x0001 {
                        var f = e + 4
                        if usize == 0xFFFF_FFFF { usize = try r.u64(f); f += 8 }
                        if csize == 0xFFFF_FFFF { csize = try r.u64(f); f += 8 }
                        if lho == 0xFFFF_FFFF { lho = try r.u64(f); f += 8 }
                        break
                    }
                    e += 4 + sz
                }
            }

            let nameBytes = try r.bytes(nameStart, nameLen)
            raws.append(RawEntry(nameBytes: nameBytes,
                                 utf8Flag: (flags & 0x0800) != 0,
                                 method: method, csize: csize, usize: usize, lho: lho))
            pos = nameStart + nameLen + extraLen + commentLen
        }

        // Name decoding policy (see header comment).
        var useCp949 = false
        for e in raws where !e.utf8Flag {
            if String(bytes: e.nameBytes, encoding: .utf8) == nil {
                useCp949 = true
                break
            }
        }

        return raws.map { e in
            let name: String
            if e.utf8Flag || !useCp949 {
                name = String(bytes: e.nameBytes, encoding: .utf8)
                    ?? TextCodec.decode(e.nameBytes[...], as: TextCodec.cp949)
            } else {
                name = TextCodec.decode(e.nameBytes[...], as: TextCodec.cp949)
            }
            return Entry(name: name, method: e.method, compressedSize: e.csize,
                         uncompressedSize: e.usize, localHeaderOffset: e.lho)
        }
    }
}
