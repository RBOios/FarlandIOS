import Foundation

/// Java `CombatRandom` — Wichmann-Hill style generator. Must stay bit-exact: battle results depend on it.
/// All intermediate values stay far below Int32 range and are non-negative after the fix-ups,
/// so Swift `Int` arithmetic (truncating `/` and `%`, same as Java) is identical.
final class CombatRandom {
    private var x = 0
    private var y = 0
    private var z = 0

    init() { reset() }

    func reset() {
        x = 167
        y = 19960
        z = 5150
    }

    /// Java `nextInt(int)`: returns `sum % n` for n > 0, otherwise the raw sum.
    func nextInt(_ n: Int) -> Int {
        x = ((x % 177) * 171) - ((x / 177) * 2)
        y = ((y % 176) * 172) - ((y / 176) * 35)
        z = ((z % 178) * 170) - ((z / 178) * 63)
        if x < 0 { x += 30269 }
        if y < 0 { y += 30307 }
        if z < 0 { z += 30323 }
        let sum = x + y + z
        return n > 0 ? sum % n : sum
    }
}
