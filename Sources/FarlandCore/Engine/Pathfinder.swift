import Foundation

/// Java `Pathfinder`. The jadx output of `computeMoveRange` was register-allocation spaghetti;
/// this is the logical structure (verified against the control flow, not line by line).
public enum Pathfinder {
    public static let DX = [0, 1, -1, 0]
    public static let DY = [1, 0, 0, -1]

    /// Java `Integer.MAX_VALUE` used as the "unreachable" marker in `MoveMap.cost`.
    public static let unreachable = Int(Int32.max)

    public final class MoveMap {
        public var cost: [Int]
        public let gridSize: Int
        public var parent: [Int]
        public var reachableTiles: [[Int]] = []

        init(_ gridSize: Int) {
            self.gridSize = gridSize
            let n = gridSize * gridSize
            cost = [Int](repeating: Pathfinder.unreachable, count: n)
            parent = [Int](repeating: -1, count: n)
        }

        public func canReach(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && x < gridSize && y < gridSize && cost[(y * gridSize) + x] < Pathfinder.unreachable
        }

        public func getPath(_ x: Int, _ y: Int) -> [[Int]] {
            var list: [[Int]] = []
            if !canReach(x, y) { return list }
            var i = (y * gridSize) + x
            while i >= 0 {
                list.append([i % gridSize, i / gridSize])
                i = parent[i]
            }
            list.reverse()
            return list
        }
    }

    public static func calcDirection(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Int {
        let dx = x1 - x0
        let dy = y1 - y0
        if abs(dy) < abs(dx) { return dx >= 0 ? 1 : 2 }
        return dy >= 0 ? 0 : 3
    }

    static func isOnAxis(_ ax: Int, _ ay: Int, _ bx: Int, _ by: Int, _ dir: Int) -> Bool {
        if DX[dir & 3] == 0 { return bx == ax }
        return by == ay
    }

    public static func manhattan(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Int {
        abs(x0 - x1) + abs(y0 - y1)
    }

    /// Re-implementation of `java.util.PriorityQueue` (binary heap, same sift order) with the
    /// comparator `Integer.compare(b[2], a[2])` (max-heap on remaining move points).
    /// Ties are resolved exactly like Java, so `parent[]` (and therefore the walked path) matches.
    private struct JavaMaxHeap {
        private var q: [[Int]] = []
        var isEmpty: Bool { q.isEmpty }

        private func cmp(_ a: [Int], _ b: [Int]) -> Int {
            // Integer.compare(b[2], a[2])
            b[2] < a[2] ? -1 : (b[2] == a[2] ? 0 : 1)
        }

        mutating func add(_ e: [Int]) {
            q.append(e)
            var k = q.count - 1
            while k > 0 {
                let parent = (k - 1) >> 1
                let p = q[parent]
                if cmp(e, p) >= 0 { break }
                q[k] = p
                k = parent
            }
            q[k] = e
        }

        mutating func poll() -> [Int]? {
            if q.isEmpty { return nil }
            let result = q[0]
            let last = q.removeLast()
            let n = q.count
            if n > 0 {
                var k = 0
                let half = n >> 1
                while k < half {
                    var child = (k << 1) + 1
                    var c = q[child]
                    let right = child + 1
                    if right < n && cmp(c, q[right]) > 0 {
                        child = right
                        c = q[child]
                    }
                    if cmp(last, c) <= 0 { break }
                    q[k] = c
                    k = child
                }
                q[k] = last
            }
            return result
        }
    }

    public static func computeMoveRange(_ map: Fm2Map?, _ gd: GameData, _ unit: Unit?, _ units: [Unit?]) -> MoveMap {
        guard let map = map else { return MoveMap(0) }
        let n = map.gridSize
        let mm = MoveMap(n)
        guard let unit = unit, unit.isAlive() else { return mm }

        let movePoints = unit.getMovePoints(gd)
        let flying = unit.isFlying(gd)
        let levitating = unit.status == 11
        let race = gd.getRace(unit.raceId)
        let jumpUp = flying ? 99 : ((race == nil || race!.jumpUp <= 0) ? 4 : race!.jumpUp)
        let jumpDown = flying ? 99 : ((race == nil || race!.jumpDown <= 0) ? 4 : race!.jumpDown)

        // Other living, visible, non-object units block tiles (later units overwrite earlier ones, like HashMap.put).
        // v1.0.75: fallen party members (team 0, status 1) keep blocking their tile as well.
        var occupied: [Int: Unit] = [:]
        for u in units {
            if let u = u, u.isAlive() || (u.isActive() && u.team == 0 && u.status == 1), u.visible, u !== unit, u.team != 7 {
                occupied[(u.mapY * n) + u.mapX] = u
            }
        }

        let start = (unit.mapY * n) + unit.mapX
        if !map.inBounds(unit.mapX, unit.mapY) { return mm }

        var best = [Int](repeating: 0, count: n * n)      // remaining move points per tile
        best[start] = movePoints
        mm.cost[start] = 0

        var heap = JavaMaxHeap()
        heap.add([unit.mapX, unit.mapY, movePoints])

        while let cur = heap.poll() {
            let cx = cur[0], cy = cur[1], rem = cur[2]
            let ci = (cy * n) + cx
            if !(rem >= best[ci] && rem > 1) { continue }
            let curH = map.getTile(cx, cy)?.height ?? 0
            if rem != movePoints && isInEnemyZoc(map, unit, cx, cy, curH, occupied) { continue }

            for d in 0..<4 {
                let nx = cx + DX[d]
                let ny = cy + DY[d]
                if !map.inBounds(nx, ny) { continue }
                guard let t = map.getTile(nx, ny) else { continue }
                if t.blockA != 0 { continue }
                let dh = t.height - curH
                if !(flying || (dh <= jumpUp && -dh <= jumpDown)) { continue }
                let ni = (ny * n) + nx
                let terr = (t.blockB != 0 || occupied[ni] != nil) ? 0 : t.terrain
                let stepCost: Int
                if levitating && terr == 0 {
                    stepCost = 4
                } else if let r = race, terr >= 0, terr < r.terrainCosts.count {
                    stepCost = r.terrainCosts[terr]
                } else {
                    stepCost = terr == 0 ? 99 : 5
                }
                if stepCost >= 99 { continue }
                let left = rem - stepCost
                if left <= 0 || left <= best[ni] { continue }
                best[ni] = left
                mm.cost[ni] = movePoints - left
                mm.parent[ni] = ci
                heap.add([nx, ny, left])
            }
        }

        // Collect valid landing tiles (Android v1.0.49, FT.EXE 0x43a7b7 / FT2.EXE: cannot end on
        // another living non-object unit OR on a blockA/blockB obstacle tile such as trees,
        // gardens, walls — flyers may fly OVER blockB but must land on open ground).
        for y in 0..<n {
            for x in 0..<n {
                let i = (y * n) + x
                if best[i] > 0 {
                    let t = map.getTile(x, y)
                    if (x == unit.mapX && y == unit.mapY)
                        || (occupied[i] == nil && t != nil && t!.blockA == 0 && t!.blockB == 0) {
                        mm.reachableTiles.append([x, y])
                    } else {
                        mm.cost[i] = unreachable
                    }
                }
            }
        }
        return mm
    }

    private static func isInEnemyZoc(_ map: Fm2Map, _ unit: Unit, _ x: Int, _ y: Int, _ h: Int, _ occupied: [Int: Unit]) -> Bool {
        let n = map.gridSize
        for d in 0..<4 {
            let nx = DX[d] + x
            let ny = DY[d] + y
            if map.inBounds(nx, ny), let o = occupied[(ny * n) + nx],
               unit.isHostileTo(o), !o.isImmobileStatus(),
               abs(h - map.getTileHeight(nx, ny)) < 8 {
                return true
            }
        }
        return false
    }

    public static func computeDirectionalLine(_ map: Fm2Map?, _ x: Int, _ y: Int, _ dir: Int, _ minRange: Int, _ maxRange: Int, units: [Unit?]? = nil) -> [[Int]] {
        var list: [[Int]] = []
        guard let map = map else { return list }
        let d = dir & 3
        var step = max(1, minRange)
        let end = max(step, maxRange)
        while step <= end {
            let tx = (DX[d] * step) + x
            let ty = (DY[d] * step) + y
            if !map.inBounds(tx, ty) { break }
            if let t = map.getTile(tx, ty), t.blockA == 0 || hasActiveUnit(units, tx, ty) { list.append([tx, ty]) }
            step += 1
        }
        return list
    }

    /// Android v1.0.8: tiles occupied by an active, visible unit stay targetable even when blockA != 0
    /// (FT2 STAGE61 enemy on cliff tile (13,25) otherwise cannot be attacked -> soft-lock).
    static func hasActiveUnit(_ units: [Unit?]?, _ gx: Int, _ gy: Int) -> Bool {
        guard let units = units else { return false }
        for u in units {
            if let u = u, u.isActive(), u.visible, u.mapX == gx, u.mapY == gy { return true }
        }
        return false
    }

    public static func computeRangeDiamond(_ map: Fm2Map?, _ x: Int, _ y: Int, _ minRange: Int, _ maxRange: Int, units: [Unit?]? = nil) -> [[Int]] {
        var list: [[Int]] = []
        guard let map = map else { return list }
        let lo = max(0, minRange)
        let hi = max(lo, maxRange)
        if -hi > hi { return list }
        for dy in (-hi)...hi {
            for dx in (-hi)...hi {
                let dist = abs(dx) + abs(dy)
                if dist >= lo && dist <= hi {
                    let tx = x + dx
                    let ty = y + dy
                    if map.inBounds(tx, ty), let t = map.getTile(tx, ty), t.blockA == 0 || hasActiveUnit(units, tx, ty) {
                        list.append([tx, ty])
                    }
                }
            }
        }
        return list
    }
}
