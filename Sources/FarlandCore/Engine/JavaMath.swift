import Foundation

/// Java numeric semantics that Swift does not share.
enum JavaMath {
    /// `Math.round(float)` = floor(x + 0.5) (Swift's `.rounded()` rounds half away from zero).
    static func round(_ x: Float) -> Int { Int((Double(x) + 0.5).rounded(.down)) }
    /// `(short) x`
    static func wrap16(_ x: Int) -> Int { Int(Int16(truncatingIfNeeded: x)) }
    /// `Math.floorMod(x, m)` (Java's synthetic backport used for town-spot cycling)
    static func floorMod(_ x: Int, _ m: Int) -> Int { ((x % m) + m) % m }
    /// `System.currentTimeMillis()`
    static func currentTimeMillis() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000.0).rounded(.down)) }
}
