import Foundation

/// Java `Ft1NativeAI` (new in APK v1.0.57): a port of the original game's own enemy AI. Scores a 21x21 window
/// around the unit and picks the best destination, then an attack or spell.
///
/// jadx problem spots, all settled against smali:
/// * `scoreMagic` / `scoreLineSpell`: jadx printed empty `if` blocks. They are `continue`s — a unit is SKIPPED when
///   `(spell.targetSide == 0) != hostile(self, unit)` (and, in `scoreMagic`, only for dead/object units while
///   `targetSide != 2`).
/// * `buildPath`: the initial `short s3 = -2147483648` is really an int `MIN_VALUE`.
/// * `lastIterMode` is an original quirk: terrain id 8 scores `lastIterMode` (5 after `unitAt`, 7 after `unitsInRange`),
///   so call order of those two helpers is part of the behaviour.
/// * Status numbers use the v1.0.57 numbering (6 = silence, 7 = confusion).
/// * `move/score/phys/mag/spell` are Java `short[]`; stores truncate to 16 bits (`s16`).
public final class Ft1NativeAI {
    private static let tileValue = [0, 10, 15, 20, 40, 15, 20, 10]
    private static let none = -9999

    private var ft2Rules = false
    private var boundL = 0, boundT = 0
    private var data: GameData! = nil
    private var lastIterMode = 0
    private var map: Fm2Map! = nil
    private var ox = 0, oy = 0
    private var pixW = 0, pixH = 0
    private var race: GameData.RaceDef? = nil
    private var selfUnit: Unit! = nil
    private var units: [Unit?] = []
    private var move = [Int](repeating: 0, count: 441)
    private var score = [Int](repeating: 0, count: 441)
    private var phys = [Int](repeating: 0, count: 441)
    private var mag = [Int](repeating: 0, count: 441)
    private var spell = [Int](repeating: 0, count: 441)
    private var physSlot = [Int](repeating: 0, count: 441)
    private var magX = [Int](repeating: 0, count: 441)
    private var magY = [Int](repeating: 0, count: 441)
    private var tblX = [Int](repeating: 0, count: 50)
    private var tblY = [Int](repeating: 0, count: 50)
    private var tblScore = [Int](repeating: 0, count: 50)
    private var tblUnit = [Unit?](repeating: nil, count: 50)

    // Keep the PC score transcription available for the historical replay vectors.
    private let gameplay: Bool
    public init(gameplay: Bool = true) { self.gameplay = gameplay }

    /// Android v1.0.39/40: resolve a heal from the caster's real tile after walking.
    /// Only spend MP when at least one wounded ally is reached; cancel otherwise.
    public static func validateHeal(_ d: EnemyAI.Decision, _ caster: Unit, _ units: [Unit?]) {
        guard let spell = d.castMagic, spell.id == 22 || spell.id == 32 || spell.id == 40 else { return }
        let radius = spell.aoeRadiusFor(caster)
        var bestScore = 0
        var bestX = 0, bestY = 0
        // Prefer a wounded unit on ties. A legal area aim from the map search can
        // cover a cluster or reach beyond cast range even if the center is empty.
        for i in 0..<(units.count + (radius > 0 ? 1 : 0)) {
            var x = d.magicTargetX, y = d.magicTargetY
            if i < units.count {
                guard let center = units[i], woundedAlly(caster, center) else { continue }
                x = center.mapX
                y = center.mapY
            }
            if x < 0 || y < 0 { continue }
            let range = dist(caster.mapX, caster.mapY, x, y)
            if range < spell.minRange || range > spell.maxRange { continue }
            var score = 0
            for u in units {
                if let u = u, woundedAlly(caster, u),
                   dist(x, y, u.mapX, u.mapY) <= radius {
                    score += 1 + (u.maxHp - u.curHp) * 100 / u.maxHp
                }
            }
            if score > bestScore { bestScore = score; bestX = x; bestY = y }
        }
        if bestScore == 0 {
            d.castMagic = nil
        } else {
            d.magicTargetX = bestX
            d.magicTargetY = bestY
        }
    }

    private static func woundedAlly(_ caster: Unit, _ u: Unit) -> Bool {
        u.visible && u.status != 9 && u.isAlive() && u.curHp < u.maxHp && caster.isSameSide(u)
    }

    @inline(__always) private static func s16(_ v: Int) -> Int { Int(Int16(truncatingIfNeeded: v)) }
    private static func idx(_ x: Int, _ y: Int) -> Int { ((y + 10) * 21) + x + 10 }
    private static func inGrid(_ x: Int, _ y: Int) -> Bool { x >= -10 && x <= 10 && y >= -10 && y <= 10 }

    /// `flag1`: unit stays put (no movement search); `flag2`: unit is treated as disabled (no attacks / spells).
    public func decide(_ map: Fm2Map?, _ gd: GameData?, _ unit: Unit, _ units: [Unit?], _ flag1: Bool, _ flag2: Bool) -> EnemyAI.Decision {
        let d = EnemyAI.Decision()
        d.destX = unit.mapX
        d.destY = unit.mapY
        guard let map = map, let gd = gd else { return d }
        prepareGrid(map, gd, unit, units, flag1)
        chooseDestination(d, flag1, flag2)
        d.path = buildPath(d.destX, d.destY)
        return d
    }

    private func prepareGrid(_ map: Fm2Map, _ gd: GameData, _ unit: Unit, _ units: [Unit?], _ moved: Bool) {
        self.map = map
        self.data = gd
        ft2Rules = gd.version == .ft2
        self.units = units
        selfUnit = unit
        ox = unit.mapX
        oy = unit.mapY
        race = gd.getRace(unit.raceId)
        boundL = map.boundMinX
        boundT = map.boundMinY
        let w = ((map.boundMaxX - map.boundMaxY) - (map.boundMinX - map.boundMinY)) * 32
        let h = ((map.boundMaxX + map.boundMaxY) - (map.boundMinY + map.boundMinX)) * 16
        pixW = max(w, SoftwareRenderer.fbW)
        pixH = max(h, SoftwareRenderer.fbH)
        buildMoveGrid(moved)
    }

    /// Android v1.0.47 read-only preview. Reuse the enemy's actual landing, terrain, ZOC and equipment
    /// rules without scoring a decision, moving a unit or spending a turn.
    func preview(_ map: Fm2Map, _ gd: GameData, _ actor: Unit, _ units: [Unit?], _ hold: Bool,
                 _ mask: inout [UInt8]) {
        prepareGrid(map, gd, actor, units, hold)
        if disabled(actor) { return }
        let weapon = gd.getItem(actor.equipWeapon)
        let minR = weapon?.minRange ?? 1
        let maxR = max(0, min(2 * map.gridSize, weapon?.maxRange ?? 1))
        for y in (oy - 10)...(oy + 10) {
            for x in (ox - 10)...(ox + 10) {
                if !reachable(x, y) { continue }
                if let occupant = unitAt(x, y), occupant !== actor { continue }
                if x != ox || y != oy { mask[y * map.gridSize + x] |= EnemyRange.move }
                for ty in max(0, y - maxR)...min(map.gridSize - 1, y + maxR) {
                    let span = maxR - abs(ty - y)
                    for tx in max(0, x - span)...min(map.gridSize - 1, x + span) {
                        if (tx == ox && ty == oy) || Ft1NativeAI.dist(x, y, tx, ty) < minR { continue }
                        guard let t = tile(tx, ty), weaponReaches(weapon, x, y, tx, ty) else { continue }
                        if t.blockA != 0 || t.terrain == 0 {
                            guard let target = unitAt(tx, ty), target.visible, target.isAlive(),
                                  Ft1NativeAI.hostile(actor, target) else { continue }
                        }
                        mask[ty * map.gridSize + tx] |= EnemyRange.attack
                    }
                }
            }
        }
    }

    // MARK: - small helpers

    private func tile(_ x: Int, _ y: Int) -> Fm2Map.Tile? { map.getTile(x, y) }
    private func height(_ x: Int, _ y: Int) -> Int { tile(x, y)?.height ?? 0 }

    /// Moves `p` one step in `dir` (even when the step then fails) and reports whether the new tile is usable.
    private func step(_ p: inout [Int], _ dir: Int) -> Bool {
        switch dir {
        case 0: p[0] += 1
        case 1: p[0] -= 1
        case 2: p[1] += 1
        case 3: p[1] -= 1
        default: break
        }
        guard let t = tile(p[0], p[1]), t.blockA == 0 else { return false }
        let px = ((p[0] - boundL) - (p[1] - boundT)) * 32
        let py = ((((p[0] + p[1]) - boundT) - boundL) * 16) - (t.height * 8)
        return px >= 16 && py >= 8 && pixW - 16 > px && pixH - 8 > py
    }

    private func disabled(_ u: Unit) -> Bool {
        let s = u.status
        if s == 1 || s == 3 || s == 4 || s == 5 || s == 8 { return true }
        return ft2Rules && s == 9
    }

    static func hostile(_ a: Unit, _ b: Unit) -> Bool {
        if a === b || a.team == 7 || b.team == 7 || a.team == 1 || b.team == 1 { return false }
        return ((b.team != 0) != (a.team != 0)) != (a.status == 7)
    }

    private static func dist(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Int { abs(x0 - x1) + abs(y0 - y1) }

    private static func dir(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Int {
        let dx = x1 - x0
        let dy = y1 - y0
        if abs(dy) < abs(dx) { return dx >= 0 ? 1 : 2 }
        return dy >= 0 ? 0 : 3
    }

    private func hiddenFromSearch(_ u: Unit) -> Bool { ft2Rules && u.status == 9 && u.unitId != 8 }

    private func unitAt(_ x: Int, _ y: Int) -> Unit? {
        lastIterMode = 5
        for u in units {
            if let u = u, u.unitId != 0, !hiddenFromSearch(u), u.mapX == x, u.mapY == y { return u }
        }
        return nil
    }

    private func unitsInRange(_ x: Int, _ y: Int, _ lo: Int, _ hi: Int) -> [Unit] {
        lastIterMode = 7
        var list: [Unit] = []
        for u in units {
            if let u = u, u.unitId != 0, !hiddenFromSearch(u) {
                let d = Ft1NativeAI.dist(u.mapX, u.mapY, x, y)
                if lo <= d && d <= hi { list.append(u) }
            }
        }
        return list
    }

    private func terrainCost(_ t: Int) -> Int {
        guard let r = race, t >= 0, t < r.terrainCosts.count else { return 99 }
        return r.terrainCosts[t]
    }

    private func moveCost(_ x: Int, _ y: Int) -> Int {
        guard let t = tile(x, y) else { return 99 }
        let base = t.blockB != 0 ? 0 : t.terrain
        let occ = unitAt(x, y)
        let terr = (occ == nil || occ!.team == 7) ? base : 0
        var cost = terrainCost(terr)
        if ft2Rules {
            if terr == 0 && hasGearEffect(selfUnit, 11) { cost = terrainCost(1) }
            if hasGearEffect(selfUnit, 10) { cost -= 1 }
        }
        if t.blockA != 0 { return 99 }
        return cost
    }

    private func hasGearEffect(_ u: Unit, _ effect: Int) -> Bool {
        for id in [u.equipWeapon, u.equipArmor, u.equipAcc1, u.equipAcc2] {
            if let item = data.getItem(id), item.specialParam2 == effect { return true }
        }
        return false
    }

    private func zoneOfControl(_ x: Int, _ y: Int) -> Bool {
        if terrainCost(0) != 99 { return false }
        if ft2Rules && (selfUnit.status == 11 || hasGearEffect(selfUnit, 11)) { return false }
        for d in 0..<4 {
            var p = [x, y]
            if step(&p, d), let u = unitAt(p[0], p[1]), u.team != 7,
               abs(height(x, y) - height(p[0], p[1])) < 8, !disabled(u), Ft1NativeAI.hostile(selfUnit, u) {
                return true
            }
        }
        return false
    }

    // MARK: - movement grid

    private func buildMoveGrid(_ stay: Bool) {
        for i in 0..<move.count { move[i] = 0 }
        move[Ft1NativeAI.idx(0, 0)] = 30
        if selfUnit.team == 3 || stay || disabled(selfUnit) { return }
        flood(0, 0)
    }

    private func flood(_ gx: Int, _ gy: Int) {
        let s = move[Ft1NativeAI.idx(gx, gy)]
        let x = ox + gx
        let y = oy + gy
        if s != 30 && zoneOfControl(x, y) {
            move[Ft1NativeAI.idx(gx, gy)] = 1
            return
        }
        let h = height(x, y)
        for d in 0..<4 {
            var p = [x, y]
            if !step(&p, d) { continue }
            let nx = p[0] - ox
            let ny = p[1] - oy
            if !Ft1NativeAI.inGrid(nx, ny) { continue }
            let h2 = height(p[0], p[1])
            if race == nil || (race!.jumpUp >= h2 - h && race!.jumpDown >= h - h2) {
                let left = s - moveCost(p[0], p[1])
                if move[Ft1NativeAI.idx(nx, ny)] < left {
                    let m = max(left, 1)
                    move[Ft1NativeAI.idx(nx, ny)] = Ft1NativeAI.s16(m)
                    if m > 1 { flood(nx, ny) }
                }
            }
        }
    }

    private func reachable(_ x: Int, _ y: Int) -> Bool {
        guard let t = tile(x, y), t.blockA == 0, t.blockB == 0 else { return false }
        let gx = x - ox
        let gy = y - oy
        if !Ft1NativeAI.inGrid(gx, gy) || move[Ft1NativeAI.idx(gx, gy)] <= 0 { return false }
        let u = unitAt(x, y)
        return u == nil || u!.team == 7 || u === selfUnit
    }

    private func canAttack(_ x: Int, _ y: Int, _ target: Unit) -> Bool {
        if !Ft1NativeAI.hostile(selfUnit, target) || target.status == 1 || target.team == 7 { return false }
        return weaponReaches(data.getItem(selfUnit.equipWeapon), x, y, target.mapX, target.mapY)
    }

    private func weaponReaches(_ weapon: GameData.ItemDef?, _ x: Int, _ y: Int, _ tx: Int, _ ty: Int) -> Bool {
        let kind = weapon?.specialParam1 ?? 0
        if kind != 3 && abs(height(x, y) - height(tx, ty)) > 4 { return false }
        return kind != 1 || x == tx || y == ty
    }

    // MARK: - destination choice

    private func chooseDestination(_ decision: EnemyAI.Decision, _ stay: Bool, _ disabledFlag: Bool) {
        let teamKey = selfUnit.team == 0 ? 4 : selfUnit.team
        let mode = (teamKey == 6 || !(disabledFlag || disabled(selfUnit))) ? teamKey : 5
        for i in 0..<441 {
            score[i] = 0; phys[i] = 0; mag[i] = 0; spell[i] = 0
            physSlot[i] = 0; magX[i] = 0; magY[i] = 0
        }
        for i in 0..<50 { tblUnit[i] = nil; tblX[i] = 0; tblY[i] = 0; tblScore[i] = 0 }

        for gy in -10...10 {
            for gx in -10...10 {
                let i = Ft1NativeAI.idx(gx, gy)
                let x = ox + gx
                let y = oy + gy
                if !reachable(x, y) {
                    score[i] = Ft1NativeAI.none
                    continue
                }
                if let occ = unitAt(x, y), occ !== selfUnit {
                    score[i] = Ft1NativeAI.none
                    continue
                }
                let isSelfTile = gx == 0 && gy == 0
                if !((!stay && !disabled(selfUnit)) || isSelfTile) { continue }
                if isSelfTile {
                    if mode == 2 {
                        score[i] = 10
                    } else if mode == 5 {
                        score[i] = 10
                        for u in unitsInRange(x, y, 1, 4) where Ft1NativeAI.hostile(u, selfUnit) && !disabled(u) {
                            score[i] = 0
                        }
                    }
                }
                let t = tile(x, y)!
                let value: Int
                if t.terrain < 0 || t.terrain >= Ft1NativeAI.tileValue.count {
                    value = t.terrain == 8 ? lastIterMode : 0
                } else {
                    value = Ft1NativeAI.tileValue[t.terrain]
                }
                score[i] = Ft1NativeAI.s16(score[i] + (value / (mode == 5 ? 5 : 10)))
                var crowd = 0
                for u in unitsInRange(x, y, 1, 4) {
                    if mode != 6 && Ft1NativeAI.hostile(selfUnit, u) && !disabled(u) {
                        score[i] = Ft1NativeAI.s16(score[i] - ((crowd * 3) / 2))
                        crowd += 1
                    }
                }
                if mode == 5 || crowd == 0 {
                    var nearest = 999
                    for u in units {
                        guard let u = u, u !== selfUnit, u.unitId != 0 else { continue }
                        if ft2Rules && u.status == 9 { continue }
                        if Ft1NativeAI.hostile(selfUnit, u) && u.status != 1 && u.team != 7 {
                            nearest = min(nearest, Ft1NativeAI.dist(u.mapX, u.mapY, x, y))
                        }
                    }
                    if mode == 6 { nearest <<= 1 }
                    if mode == 5 {
                        score[i] = Ft1NativeAI.s16(score[i] + nearest)
                    } else {
                        score[i] = Ft1NativeAI.s16(score[i] - (nearest - 4))
                    }
                }
                scorePhysical(i, x, y, isSelfTile, mode, disabledFlag)
                scoreMagic(i, x, y, isSelfTile, mode, disabledFlag)
            }
        }

        var k = 0
        while k < tblUnit.count && tblUnit[k] != nil {
            let gx = tblX[k] - ox
            let gy = tblY[k] - oy
            if Ft1NativeAI.inGrid(gx, gy) {
                let i = Ft1NativeAI.idx(gx, gy)
                if phys[i] < tblScore[k] { phys[i] = Ft1NativeAI.s16(tblScore[k]) }
            }
            k += 1
        }
        for i in 0..<441 { score[i] = Ft1NativeAI.s16(score[i] + max(phys[i], mag[i])) }

        var bx = 0, by = 0
        var bestDist = 999
        var bestScore = Ft1NativeAI.none
        for gy in -10...10 {
            for gx in -10...10 {
                let s = score[Ft1NativeAI.idx(gx, gy)]
                if s != Ft1NativeAI.none {
                    let d = abs(gy) + abs(gx)
                    if bestScore < s || (bestScore == s && bestDist > d) {
                        by = gy; bx = gx; bestScore = s; bestDist = d
                    }
                }
            }
        }
        decision.destX = ox + bx
        decision.destY = oy + by
        let bi = Ft1NativeAI.idx(bx, by)
        if spell[bi] != 0 && phys[bi] < mag[bi] {
            decision.castMagic = data.getMagic(spell[bi])
            decision.magicTargetX = magX[bi]
            decision.magicTargetY = magY[bi]
            return
        }
        if physSlot[bi] - 1 >= 0 {
            decision.attackTarget = tblUnit[physSlot[bi] - 1]
            return
        }
        var best = 999
        for u in units {
            guard let u = u, u !== selfUnit, u.unitId != 0 else { continue }
            if ft2Rules && u.status == 9 { continue }
            if Ft1NativeAI.hostile(selfUnit, u) && u.status != 1 && u.team != 7 {
                let d = Ft1NativeAI.dist(u.mapX, u.mapY, decision.destX, decision.destY)
                if d < best {
                    decision.faceDir = Ft1NativeAI.dir(decision.destX, decision.destY, u.mapX, u.mapY)
                    best = d
                }
            }
        }
    }

    private func scorePhysical(_ i: Int, _ x: Int, _ y: Int, _ isSelfTile: Bool, _ mode: Int, _ disabledFlag: Bool) {
        if disabledFlag || disabled(selfUnit) { return }
        let item = data.getItem(selfUnit.equipWeapon)
        let list = unitsInRange(x, y, item == nil ? 1 : item!.minRange, item != nil ? item!.maxRange : 1)
        if list.isEmpty { return }
        var base = mode == 5 ? 5 : (mode == 6 ? 40 : 20)
        if mode == 2 && isSelfTile {
            score[i] = 0
            base += 10
        }
        for u in list where canAttack(x, y, u) {
            var slot = 0
            while tblUnit[slot] !== u && tblUnit[slot] != nil { slot += 1 }
            tblUnit[slot] = u
            let d = Ft1NativeAI.dir(x, y, u.mapX, u.mapY)
            var v = u.dir == d ? 8 : (u.dir == (d ^ 3) ? 0 : 4)
            if u.status == 7 { base = 5 }                       // persists for the following targets (as in Java)
            if mode == 5 { v /= 4 }
            if selfUnit.team == 0
                && (((u.mapX == x && selfUnit.mapX == x) || (u.mapY == y && selfUnit.mapY == y))
                    && Ft1NativeAI.dist(selfUnit.mapX, selfUnit.mapY, x, y) >= 3) {
                v += 40
            }
            let total = v + base
            if tblScore[slot] < total {
                tblX[slot] = x
                tblY[slot] = y
                tblScore[slot] = total
            }
            if total > phys[i] {
                phys[i] = Ft1NativeAI.s16(total)
                physSlot[i] = slot + 1
            }
        }
    }

    private func scoreMagic(_ i: Int, _ x: Int, _ y: Int, _ isSelfTile: Bool, _ mode: Int, _ disabledFlag: Bool) {
        for slot in 0..<10 {
            let id = selfUnit.magics[slot]
            if id == 0 || disabledFlag || disabled(selfUnit) || selfUnit.status == 6 { continue }
            guard let magic = data.getMagic(id), abs(magic.mpCost) <= selfUnit.curMp, id != 31 else { continue }
            if magic.aoeType == 2 {
                scoreLineSpell(i, x, y, mode, id, magic)
                continue
            }
            let tileMin: Int, tileMax: Int, aoeMax: Int, aoeMin: Int
            switch magic.aoeType {
            case 0:
                tileMin = magic.minRange; tileMax = magic.maxRange; aoeMax = 0; aoeMin = 0
            case 1:
                let diff = selfUnit.level - magic.learnLevel
                aoeMax = diff >= 20 ? 2 : (diff >= 10 ? 1 : 0)
                tileMin = magic.minRange; tileMax = magic.maxRange; aoeMin = 0
            case 3:
                aoeMin = magic.minRange; aoeMax = magic.maxRange; tileMax = 0; tileMin = 0
            case 4:
                tileMax = 0; tileMin = 0; aoeMax = 9999; aoeMin = 0
            default:
                continue
            }
            var ty = y - tileMax
            while ty <= y + tileMax {
                var tx = x - tileMax
                while tx <= x + tileMax {
                    defer { tx += 1 }
                    let t = tile(tx, ty)
                    let d = Ft1NativeAI.dist(tx, ty, x, y)
                    if t == nil || t!.blockA != 0 || d < tileMin || d > tileMax { continue }
                    let targets = unitsInRange(tx, ty, aoeMin, aoeMax)
                    if targets.isEmpty { continue }
                    var total = 0
                    for u in targets {
                        if (u.status == 1 || u.team == 7) && magic.targetSide != 2 {
                            if (magic.targetSide == 0) != Ft1NativeAI.hostile(selfUnit, u) { continue }
                        }
                        total = scoreSpellUnit(total, id, u, tx, ty, mode)
                    }
                    if total > 0 && isSelfTile { total += 5 }
                    let final = total - (slot * 10)
                    if mag[i] < final {
                        spell[i] = Ft1NativeAI.s16(id)
                        magX[i] = tx
                        magY[i] = ty
                        mag[i] = Ft1NativeAI.s16(final)
                    }
                }
                ty += 1
            }
        }
    }

    private func scoreSpellUnit(_ acc: Int, _ sid: Int, _ u: Unit, _ tx: Int, _ ty: Int, _ mode: Int) -> Int {
        var v = acc
        let id = (gameplay && sid == 22) ? 32 : sid   // Aid shares Earth's ally healing score
        let hostile = Ft1NativeAI.hostile(selfUnit, u)
        let onCenter = u.mapX == tx && u.mapY == ty
        switch id {
        case 13, 45:
            if !hostile && u.status != 0 {
                switch u.status {
                case 2: v = 60
                case 3: v = 50
                case 4: v = 80
                case 5: v = 70
                case 7: v = 80
                case 8: v = 60
                default: break
                }
            }
            return (v <= 0 || !onCenter) ? v : v + 1
        case 32, 40:
            if !hostile && u.status != 1 && u.team != 7 && u.maxHp > u.curHp {
                v += ((u.maxHp - u.curHp) * 100) / u.maxHp
            }
            return (v <= 0 || !onCenter) ? v : v + 1
        case 41:
            if hostile { return v }
            if u.status == 1 || u.team == 7 { return 100 }
            return v
        case 47:
            if ft2Rules { return scoreDamageSpell(v, id, u, hostile, onCenter, mode) }
            if hostile { return v }
            if u.status == 1 || u.team == 7 { return v + 40 }
            return v + (((u.maxHp - u.curHp) * 10) / u.maxHp)
        case 55, 81:
            if selfUnit.maxHp > selfUnit.curHp && hostile {
                return v + ((selfUnit.maxHp - selfUnit.curHp) - (u.baseMdef / 10))
            }
            return v
        default:
            return scoreDamageSpell(v, id, u, hostile, onCenter, mode)
        }
    }

    private func scoreDamageSpell(_ acc: Int, _ id: Int, _ u: Unit, _ hostile: Bool, _ onCenter: Bool, _ mode: Int) -> Int {
        if !hostile { return acc - (mode == 6 ? 10 : 20) }
        var v = acc + (mode == 6 ? 50 : 30)
        if onCenter { v += 1 }
        var resist = -1
        if ft2Rules {
            if id == 5 || id == 11 || id == 12 { resist = 8 }
            else if id == 24 { resist = 3 }
            else if id == 50 { resist = 2 }
            else if id == 52 { resist = 7 }
            else if id == 78 { resist = 5 }
        } else if id == 11 || id == 12 || id == 78 {
            resist = 5
        } else if id == 50 {
            resist = 2
        } else if id == 52 {
            resist = 7
        } else if id == 53 {
            resist = 3
        }
        return (resist < 0 || u.status != resist) ? v : v - 20
    }

    private func scoreLineSpell(_ i: Int, _ x: Int, _ y: Int, _ mode: Int, _ id: Int, _ magic: GameData.MagicDef) {
        let list = unitsInRange(x, y, magic.minRange, magic.maxRange)
        if list.isEmpty || id == 62 { return }
        var sums = [Int](repeating: 0, count: 5)
        var victims = [Unit?](repeating: nil, count: 4)
        for u in list {
            if u.status == 1 || u.team == 7 { continue }
            if u === selfUnit { continue }
            if magic.targetSide != 2 && (magic.targetSide == 0) != Ft1NativeAI.hostile(selfUnit, u) { continue }
            if !(u.mapX == x || u.mapY == y) { continue }
            let d = Ft1NativeAI.dir(x, y, u.mapX, u.mapY)
            if Ft1NativeAI.hostile(selfUnit, u) {
                if id == 77 {
                    var remaining = Ft1NativeAI.dist(x, y, u.mapX, u.mapY)
                    var p = [x, y]
                    while remaining > 0 {
                        let px = p[0], py = p[1]
                        if !step(&p, Ft1NativeAI.stepDirFor(d)) || height(px, py) < height(p[0], p[1]) { break }
                        remaining -= 1
                    }
                    if remaining > 0 { continue }
                }
                sums[d] += (mode != 6 ? 20 : 40)
                if id == 72 && u.status == 5 {
                    sums[d] -= 20
                } else if (id == 73 && u.status == 2) || (id == 74 && u.status == 8) || (id == 75 && u.status == 4) {
                    sums[d] -= 20
                }
            } else {
                sums[d] -= 40
            }
            victims[d] = u
        }
        var best = 4
        for d in 0..<4 where sums[d] > sums[best] { best = d }
        if best != 4 && sums[best] > mag[i], let v = victims[best] {
            spell[i] = Ft1NativeAI.s16(id)
            magX[i] = v.mapX
            magY[i] = v.mapY
            mag[i] = Ft1NativeAI.s16(sums[best])
        }
    }

    private static func stepDirFor(_ d: Int) -> Int {
        switch d {
        case 0: return 2
        case 1: return 0
        case 2: return 1
        default: return 3
        }
    }

    private func buildPath(_ destX: Int, _ destY: Int) -> [[Int]]? {
        if destX == ox && destY == oy { return nil }
        var list: [[Int]] = [[destX, destY]]
        var cx = destX, cy = destY
        var iter = 0
        while iter < 64 && (cx != ox || cy != oy) {
            let cur = move[Ft1NativeAI.idx(cx - ox, cy - oy)]
            var bestV = Int.min
            var bx = Int.min, by = 0
            var hitOrigin = false
            for d in 0..<4 {
                var p = [cx, cy]
                if step(&p, d) {
                    let gx = p[0] - ox
                    let gy = p[1] - oy
                    if Ft1NativeAI.inGrid(gx, gy) {
                        let v = move[Ft1NativeAI.idx(gx, gy)]
                        if v > cur {
                            if p[0] == ox && p[1] == oy {
                                cx = p[0]; cy = p[1]
                                hitOrigin = true
                                break
                            }
                            if v > bestV { bx = p[0]; by = p[1]; bestV = v }
                        }
                    }
                }
            }
            if !hitOrigin { cx = bx; cy = by }
            if cx == Int.min { return nil }
            list.append([cx, cy])
            iter += 1
        }
        if cx != ox || cy != oy { return nil }
        list.reverse()
        return list
    }
}
