// Replacement for the Charset helpers in SzddDecompressor
// (cp949(), shiftJis(), decodeCp949Z(), decodeAsciiZ()).
import Foundation

public enum TextCodec {
    /// Java: "x-windows-949" / MS949
    public static let cp949: String.Encoding = make(.dosKorean)
    /// Java: "Shift_JIS" / MS932 (CP932 is the superset the Windows game data was authored with)
    public static let shiftJis: String.Encoding = make(.dosJapanese)

    private static func make(_ e: CFStringEncodings) -> String.Encoding {
        let cf = CFStringEncoding(e.rawValue)
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    /// Decode like `new String(bytes, off, len, charset)`: never fails.
    /// Invalid sequences become U+FFFD instead of making the whole string nil.
    public static func decode(_ bytes: ArraySlice<UInt8>, as enc: String.Encoding) -> String {
        if bytes.isEmpty { return "" }
        if let s = String(bytes: bytes, encoding: enc) { return s }

        var out = String.UnicodeScalarView()
        var i = bytes.startIndex
        let end = bytes.endIndex
        while i < end {
            let b = bytes[i]
            if b < 0x80 {
                out.append(Unicode.Scalar(b))
                i += 1
                continue
            }
            if i + 1 < end, let s = String(bytes: bytes[i...(i + 1)], encoding: enc) {
                out.append(contentsOf: s.unicodeScalars)
                i += 2
                continue
            }
            if let s = String(bytes: bytes[i...i], encoding: enc) {
                out.append(contentsOf: s.unicodeScalars)
                i += 1
                continue
            }
            out.append(Unicode.Scalar(0xFFFD)!)
            i += 1
        }
        return String(out)
    }

    /// Java: new String(bytes, StandardCharsets.ISO_8859_1)
    public static func latin1(_ bytes: ArraySlice<UInt8>) -> String {
        var v = String.UnicodeScalarView()
        for b in bytes { v.append(Unicode.Scalar(b)) }
        return String(v)
    }

    /// Java String.trim(): strips every leading/trailing char <= U+0020.
    public static func javaTrim(_ s: String) -> String {
        let u = Array(s.unicodeScalars)
        var a = 0
        var b = u.count
        while a < b && u[a].value <= 0x20 { a += 1 }
        while b > a && u[b - 1].value <= 0x20 { b -= 1 }
        var v = String.UnicodeScalarView()
        v.append(contentsOf: u[a..<b])
        return String(v)
    }

    /// Java: SzddDecompressor.decodeCp949Z(bytes, offset, maxLen)
    public static func decodeCp949Z(_ b: [UInt8], _ offset: Int, _ maxLen: Int) -> String {
        let end = min(b.count, maxLen + offset)
        var i = offset
        while i < end && b[i] != 0 { i += 1 }
        return i <= offset ? "" : javaTrim(decode(b[offset..<i], as: cp949))
    }

    /// Java: SzddDecompressor.decodeAsciiZ(bytes, offset, maxLen)  (ISO-8859-1)
    public static func decodeAsciiZ(_ b: [UInt8], _ offset: Int, _ maxLen: Int) -> String {
        let end = min(b.count, maxLen + offset)
        var i = offset
        while i < end && b[i] != 0 { i += 1 }
        return i <= offset ? "" : javaTrim(latin1(b[offset..<i]))
    }
}

extension TextCodec {
    /// Java: String.getBytes(charset). Unmappable characters become '?' (Java's replacement byte).
    public static func encode(_ s: String, as enc: String.Encoding) -> [UInt8] {
        if let d = s.data(using: enc) { return [UInt8](d) }
        var out: [UInt8] = []
        for ch in s {
            if let d = String(ch).data(using: enc) { out.append(contentsOf: d) } else { out.append(0x3F) }
        }
        return out
    }
}
