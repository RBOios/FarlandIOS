// Port of the static byte readers in com.ftport.core.vfs.SzddDecompressor
// (u8 / u16 / s16 / s32). Little-endian, same sign semantics as the Java code.
//
// Porting convention for the whole project:
//   Java `int`  -> Swift `Int` (64-bit) wherever the original never relies on 32-bit overflow.
//   Where the Java code depends on int wrap-around (hashes, RNG mixing, ARGB math),
//   the port uses Int32 with &+ &- &* and says so in a comment.
//   Java `byte[]` -> `[UInt8]`; signed reads must go through `s8` / `s16` / `s32`.

public enum Bytes {
    @inline(__always)
    public static func u8(_ b: [UInt8], _ i: Int) -> Int {
        Int(b[i])
    }

    @inline(__always)
    public static func s8(_ b: [UInt8], _ i: Int) -> Int {
        Int(Int8(bitPattern: b[i]))
    }

    @inline(__always)
    public static func u16(_ b: [UInt8], _ i: Int) -> Int {
        (Int(b[i + 1]) << 8) | Int(b[i])
    }

    @inline(__always)
    public static func s16(_ b: [UInt8], _ i: Int) -> Int {
        Int(Int16(bitPattern: UInt16(truncatingIfNeeded: u16(b, i))))
    }

    /// Java: ((b[i+3]&255)<<24) | (b[i]&255) | ((b[i+1]&255)<<8) | ((b[i+2]&255)<<16)  (signed int)
    @inline(__always)
    public static func s32(_ b: [UInt8], _ i: Int) -> Int {
        let v = (UInt32(b[i + 3]) << 24) | UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16)
        return Int(Int32(bitPattern: v))
    }
}
