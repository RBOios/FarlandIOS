// Port of com.ftport.core.vfs.SzddDecompressor (decompress / isSzdd only;
// the byte readers live in Bytes.swift and the charset helpers in TextCodec.swift).
//
// SZDD = Microsoft "COMPRESS.EXE" LZSS: 4096-byte ring buffer pre-filled with 0x20,
// write cursor starts at 4080, flag bit set = literal, clear = (offset:12, len-3:4).

public enum SzddDecompressor {
    public static let magic: [UInt8] = [83, 90, 68, 68, 0x88, 0xF0, 0x27, 0x33]

    public static func isSzdd(_ b: [UInt8]) -> Bool {
        if b.count < 14 { return false }
        for i in 0..<magic.count where b[i] != magic[i] { return false }
        return true
    }

    /// Returns the input untouched when it is not SZDD (same as the Java code).
    public static func decompress(_ src: [UInt8]) -> [UInt8] {
        guard isSzdd(src) else { return src }

        let n = src.count
        var declared = Bytes.s32(src, 10)
        if declared < 0 || declared > 67_108_864 { declared = n * 4 }

        var out = [UInt8]()
        out.reserveCapacity(max(declared, 16))

        var window = [UInt8](repeating: 0x20, count: 4096)
        var wp = 4080
        var p = 14

        while p < n {
            let flags = Int(src[p])
            p += 1
            var bit = 0
            while bit < 8 && p < n {
                if (flags >> bit) & 1 != 0 {
                    let c = src[p]
                    p += 1
                    out.append(c)
                    window[wp] = c
                    wp = (wp + 1) & 4095
                } else {
                    let q = p + 1
                    // Dangling match token: Java `break`s out of the bit loop WITHOUT advancing p.
                    if q >= n { break }
                    let lo = Int(src[p])
                    let hi = Int(src[q])
                    p = q + 1
                    var off = lo | ((hi & 0xF0) << 4)
                    let len = (hi & 0x0F) + 3
                    for _ in 0..<len {
                        let c = window[off]
                        out.append(c)
                        window[wp] = c
                        off = (off + 1) & 4095
                        wp = (wp + 1) & 4095
                    }
                }
                bit += 1
            }
        }
        return out
    }
}
