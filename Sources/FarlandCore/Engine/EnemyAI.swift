import Foundation

/// Java `EnemyAI` (APK v1.0.57: status 7 = confused, 6 = silenced). jadx mangled the score bookkeeping (`i6 = i8` after the physical block);
/// smali confirms the running best score IS updated whenever a candidate beats it.
public final class EnemyAI {
    public final class Decision {
        public var attackTarget: Unit? = nil
        public var castMagic: GameData.MagicDef? = nil
        public var destX = 0
        public var destY = 0
        public var magicTargetX = 0
        public var magicTargetY = 0
        public var path: [[Int]]? = nil
        /// v1.0.57: direction to face after acting (set by Ft1NativeAI); -1 = unchanged.
        public var faceDir = -1
        public init() {}
    }

    public init() {}

    public func decide(_ map: Fm2Map?, _ gd: GameData, _ unit: Unit?, _ units: [Unit?],
                       _ combat: CombatEngine?, _ cheat: CheatState?) -> Decision {
        decide(map, gd, unit, units, combat, cheat, false)
    }

    func decide(_ map: Fm2Map?, _ gd: GameData, _ unit: Unit?, _ units: [Unit?],
                _ combat: CombatEngine?, _ cheat: CheatState?, _ forceStay: Bool) -> Decision {
        let decision = Decision()
        guard let unit = unit else { return decision }
        decision.destX = unit.mapX
        decision.destY = unit.mapY
        guard let map = map, unit.isAlive(), !unit.isImmobileStatus() else { return decision }

        let confused = unit.status == 7
        let stationary = forceStay || (unit.team == 3 && !confused)
        let guardOnly = unit.team == 4 && !confused
        let moveMap: Pathfinder.MoveMap? = stationary ? nil : Pathfinder.computeMoveRange(map, gd, unit, units)
        let tiles: [[Int]] = (stationary || moveMap == nil) ? [[unit.mapX, unit.mapY]] : moveMap!.reachableTiles

        var enemies: [Unit] = []
        var allies: [Unit] = []
        for u in units {
            guard let u = u, u.isActive(), u.isAlive(), u.visible, u.team != 7 else { continue }
            if u === unit {
                if !confused { allies.append(u) }
            } else if confused {
                enemies.append(u)
            } else if unit.isHostileTo(u) {
                enemies.append(u)
            } else if unit.isSameSide(u) {
                allies.append(u)
            }
        }
        if enemies.isEmpty && allies.isEmpty { return decision }

        let known = unit.getKnownMagics(gd)
        var best = Int(Int32.min)

        for tile in tiles {
            let tx = tile[0], ty = tile[1]
            let tileH = map.getTileHeight(tx, ty)

            // --- physical attacks from this tile
            for target in enemies {
                if !CombatEngine.isPhysicalTargetInRange(map, gd, unit, tx, ty, target) { continue }
                let dir = Pathfinder.calcDirection(tx, ty, target.mapX, target.mapY)
                let base: Int
                if dir == target.dir { base = 235 } else { base = dir != (target.dir ^ 3) ? 215 : 200 }
                var score = base + ((tileH - map.getTileHeight(target.mapX, target.mapY)) * 4)
                let dmg = max(1, unit.getEffAtk(gd) - target.getEffDef(gd))
                if dmg >= target.curHp { score += 120 }
                score += min(80, dmg)
                if score > best {
                    decision.destX = tx
                    decision.destY = ty
                    decision.attackTarget = target
                    decision.castMagic = nil
                    best = score
                }
            }

            // --- magic from this tile (silenced units cast nothing)
            if unit.status == 6 { continue }
            for magic in known {
                if magic.actualMpCost() > unit.curMp { continue }
                if magic.isSelfChargeSkill() { continue }
                if !magic.isHealingOrSupport() || confused {
                    if magic.isHealingOrSupport() { continue }
                    let radius = magic.aoeRadiusFor(unit)
                    for target in enemies {
                        let d = Pathfinder.manhattan(tx, ty, target.mapX, target.mapY)
                        let maxR = magic.aoeType == 4 ? 999 : max(1, magic.maxRange)
                        if d < magic.minRange || d > maxR { continue }
                        let line = magic.aoeType == 5
                        let dir = Pathfinder.calcDirection(tx, ty, target.mapX, target.mapY)
                        if line && !Pathfinder.isOnAxis(tx, ty, target.mapX, target.mapY, dir) { continue }
                        var score = (magic.actualMpCost() * 2) + 230
                        if magic.isAoeFor(unit) {
                            var count = 0
                            for o in enemies {
                                let dist = magic.aoeType == 3
                                    ? Pathfinder.manhattan(tx, ty, o.mapX, o.mapY)
                                    : Pathfinder.manhattan(target.mapX, target.mapY, o.mapX, o.mapY)
                                if line {
                                    let d3 = Pathfinder.manhattan(tx, ty, o.mapX, o.mapY)
                                    if d3 >= magic.minRange && d3 <= magic.maxRange
                                        && Pathfinder.isOnAxis(tx, ty, o.mapX, o.mapY, dir) { count += 1 }
                                } else if magic.aoeType == 4 || dist <= radius {
                                    count += 1
                                }
                            }
                            score += count * 45
                        }
                        if score > best {
                            decision.destX = tx
                            decision.destY = ty
                            decision.attackTarget = nil
                            decision.castMagic = magic
                            decision.magicTargetX = target.mapX
                            decision.magicTargetY = target.mapY
                            best = score
                        }
                    }
                } else {
                    let id = magic.id
                    let cure = id == 2 || id == 10 || id == 13 || id == 45
                    let buff = id == 3 || id == 21 || id == 33 || id == 44
                    let heal = !(cure || buff || id == 25 || id == 35 || id == 41 || id == 69 || id == 64)
                    for ally in allies {
                        let d = Pathfinder.manhattan(tx, ty, ally.mapX, ally.mapY)
                        if d < magic.minRange || d > max(magic.minRange, magic.maxRange) { continue }
                        var score: Int
                        if heal && ally.curHp * 100 < ally.maxHp * 65 {
                            score = min(120, (ally.maxHp - ally.curHp) * 2) + 260
                            if ally.curHp * 100 < ally.maxHp * 35 { score += 80 }
                        } else if cure && ally.status != 0 && ally.status != 1 {
                            score = 250
                        } else if buff && ally.buffAtk == 0 && ally.buffDef == 0 && unit.team == 5 {
                            score = 190
                        } else {
                            score = Int(Int32.min)
                        }
                        if score > best {
                            decision.destX = tx
                            decision.destY = ty
                            decision.attackTarget = nil
                            decision.castMagic = magic
                            decision.magicTargetX = ally.mapX
                            decision.magicTargetY = ally.mapY
                            best = score
                        }
                    }
                }
            }
        }

        // nothing to attack or cast: walk toward the nearest enemy
        if best == Int(Int32.min) && !stationary && !guardOnly, let mm = moveMap, !enemies.isEmpty {
            var nearestDist = Int(Int32.max)
            var nearest: Unit? = nil
            for e in enemies {
                let d = Pathfinder.manhattan(unit.mapX, unit.mapY, e.mapX, e.mapY)
                if d < nearestDist { nearest = e; nearestDist = d }
            }
            if let n = nearest {
                for t in mm.reachableTiles {
                    let d = Pathfinder.manhattan(t[0], t[1], n.mapX, n.mapY)
                    if d < nearestDist {
                        decision.destX = t[0]
                        decision.destY = t[1]
                        nearestDist = d
                    }
                }
            }
        }
        if let mm = moveMap, !(decision.destX == unit.mapX && decision.destY == unit.mapY) {
            decision.path = mm.getPath(decision.destX, decision.destY)
        } else {
            decision.path = nil
        }
        return decision
    }
}
