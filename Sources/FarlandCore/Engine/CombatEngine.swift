import Foundation

/// Java `CombatEngine` (APK v1.0.57). RNG call order and short-circuit evaluation are preserved exactly,
/// because battle outcomes depend on the sequence of `CombatRandom` draws.
///
/// v1.0.57 changed the status numbering: 6 = silence, 7 = confusion (v1.0.51 had them the other way round),
/// and spell 28 now inflicts silence (status 6, "침묵!"). Spell 53's random table is numerically unchanged.
///
/// jadx problem spots resolved against smali:
/// * `executePhysical` status application: jadx dropped a `!` — the real condition is
///   `!target.isImmobileStatus() || (status==3 && spec in 4,5,8) || (status==8 && spec in 4,5)`.
///   The status roll (and its RNG draw) only happens when the weapon has a status special and the
///   target is player-team or the boss unit.
/// * `forecastPhysical`: type-inference warnings only; `canCounter=false`, `counterDamage=0`.
/// * Android v1.0.49 status tables: 4=석화, 5=냉동, 7=매료, 8=마비 (constant names
///   STATUS_PARALYZE/PETRIFY/CONFUSE/FREEZE do not match); FT1 #53 나이트메어 is sleep-only,
///   FT2 #53 다크포스 keeps the 7-way random table.
public final class CombatEngine {
    private let rng = CombatRandom()

    public init() {}

    public final class Forecast {
        public var canCounter = false
        public var counterDamage = 0
        public var critPercent = 0
        public var elemModPercent = 0
        public var facingLabel: String? = nil
        public var hitPercent = 0
        public var isChargeDash = false
        public var predictedDamage = 0
        public init() {}
    }


    /// Android v1.0.36 magic/heal forecast for one affected unit.
    public final class MagicTargetForecast {
        public let target: Unit
        /// Positive damage, or actual HP restored when the parent forecast `isHeal`.
        public let amount: Int
        public let elemModPercent: Int
        public let killed: Bool
        public let effectNote: String
        public init(_ target: Unit, _ amount: Int, _ elemModPercent: Int, _ killed: Bool, _ effectNote: String) {
            self.target = target
            self.amount = amount
            self.elemModPercent = elemModPercent
            self.killed = killed
            self.effectNote = effectNote
        }
    }

    /// Android v1.0.36 magic/heal forecast, including the compact multi-target summary data.
    public final class MagicForecast {
        public let magic: GameData.MagicDef
        public let isHeal: Bool
        public let isSupport: Bool
        public let isSelfCharge: Bool
        public var entries: [MagicTargetForecast] = []
        public var minAmount = 0
        public var maxAmount = 0
        public var killCount = 0
        public var summaryNote = ""
        public init(_ magic: GameData.MagicDef, _ isHeal: Bool, _ isSupport: Bool, _ isSelfCharge: Bool) {
            self.magic = magic
            self.isHeal = isHeal
            self.isSupport = isSupport
            self.isSelfCharge = isSelfCharge
        }
    }

    public final class ActionResult {
        public var chargeDash = false
        public var critical = false
        public var damage = 0
        public var killed = false
        public var missed = false
        /// Android v1.0.37/38: original writes 0x15f96 (MISS) on status/utility spells, which still awards support EXP.
        public var grantsSupportExpOnMiss = false
        /// Android v1.0.38: original writes a status/effect code (>= 0x15f90), using the decaying 7,3,1... support EXP loop even on enemies.
        public var usesSupportExp = false
        public var mpRestore = 0
        public var note = ""
        public let target: Unit
        public init(_ target: Unit) { self.target = target }
    }

    func resetRandom() { rng.reset() }
    func nextEffectRandom(_ n: Int) -> Int { rng.nextInt(n) }

    // MARK: - weapon / range helpers

    public static func isPiercingWeapon(_ gd: GameData, _ unit: Unit) -> Bool {
        guard let item = gd.getItem(unit.equipWeapon) else { return false }
        return item.category == 0 && item.specialParam1 == 1
    }

    public static func isBowWeapon(_ gd: GameData, _ unit: Unit) -> Bool {
        guard let item = gd.getItem(unit.equipWeapon) else { return false }
        return item.category == 0 && item.specialParam1 == 3
    }

    static func isPhysicalTargetInRange(_ map: Fm2Map?, _ gd: GameData, _ unit: Unit, _ x: Int, _ y: Int, _ target: Unit) -> Bool {
        let d = Pathfinder.manhattan(x, y, target.mapX, target.mapY)
        if d < unit.getAttackMinRange(gd) || d > unit.getAttackMaxRange(gd) { return false }
        // Android v1.0.34 (FT.EXE 0x43889d): non-bow physical attacks require height difference <= 4.
        if let map = map, !isBowWeapon(gd, unit),
           abs(map.getTileHeight(x, y) - map.getTileHeight(target.mapX, target.mapY)) > 4 {
            return false
        }
        if isPiercingWeapon(gd, unit) {
            return x == target.mapX || y == target.mapY
        }
        return true
    }

    func executePhysicalStrike(_ map: Fm2Map?, _ gd: GameData, _ unit: Unit, _ target: Unit,
                               _ units: [Unit?], _ cheat: CheatState?) -> [ActionResult] {
        if !CombatEngine.isPiercingWeapon(gd, unit) {
            return [executePhysical(map, gd, unit, target, cheat, false)]
        }
        let dir = Pathfinder.calcDirection(unit.mapX, unit.mapY, target.mapX, target.mapY)
        let saved = unit.charged
        var results: [ActionResult] = []
        var step = unit.getAttackMinRange(gd)
        while step <= unit.getAttackMaxRange(gd) {
            let tx = unit.mapX + (Pathfinder.DX[dir] * step)
            let ty = unit.mapY + (Pathfinder.DY[dir] * step)
            if let map = map, map.inBounds(tx, ty),
               abs(map.getTileHeight(tx, ty) - map.getTileHeight(unit.mapX, unit.mapY)) <= 4 {
                for u in units {
                    if let u = u, u !== unit, u.visible, u.isAlive(), u.team != 7, u.mapX == tx, u.mapY == ty {
                        unit.charged = saved
                        results.append(executePhysical(map, gd, unit, u, cheat, false))
                        break
                    }
                }
            }
            step += 1
        }
        unit.charged = 0
        return results
    }

    func rollStatusRecovery(_ threshold: Int) -> Bool { rng.nextInt(100) > threshold }

    static func isChargeDash(_ gd: GameData, _ unit: Unit, _ target: Unit, _ dir: Int) -> Bool {
        if unit.team != 0 || unit.charged != 0 || unit.dashSteps < 3 || unit.dashDir != dir { return false }
        if gd.version == .ft2 {
            let race = gd.getRace(unit.raceId)
            if unit.status == 11 || !(race == nil || (race!.terrainCosts.first ?? 99) == 99) { return false }
            for id in [unit.equipWeapon, unit.equipArmor, unit.equipAcc1, unit.equipAcc2] {
                if let item = gd.getItem(id), item.specialParam2 == 11 { return false }
            }
        }
        guard let w = gd.getItem(unit.equipWeapon) else { return true }
        return w.specialParam1 != 3 || Pathfinder.manhattan(unit.mapX, unit.mapY, target.mapX, target.mapY) == 1
    }

    // MARK: - physical

    public func forecastPhysical(_ map: Fm2Map?, _ gd: GameData, _ unit: Unit, _ target: Unit, _ cheat: CheatState?) -> Forecast {
        let f = Forecast()
        let dir = Pathfinder.calcDirection(unit.mapX, unit.mapY, target.mapX, target.mapY)
        let base = max(1, unit.getEffAtk(gd) - target.getEffDef(gd))
        let elem = computeElementalModifier(gd, unit, target, 0, 0, 0, false)
        let afterElem = max(1, (base * (elem + 100)) / 100)
        let dash = CombatEngine.isChargeDash(gd, unit, target, dir)
        f.isChargeDash = dash
        var pct = unit.charged != 0 ? 300 : 100
        if dash { pct += 80 }
        if dir == target.dir {
            pct += 25
            f.facingLabel = dash ? "배후 +25% · 돌격!" : "배후 +25%"
        } else if dir != (target.dir ^ 3) {
            pct += 15
            f.facingLabel = dash ? "측면 +15% · 돌격!" : "측면 +15%"
        } else {
            f.facingLabel = dash ? "정면 · 돌격!" : "정면"
        }
        let heightDiff = map != nil ? map!.getTileHeight(unit.mapX, unit.mapY) - map!.getTileHeight(target.mapX, target.mapY) : 0
        var dmg = max(1, (afterElem * (pct + (heightDiff * 2))) / 100)
        if let c = cheat, c.oneHitKill, unit.isPlayerControlled() { dmg = 999 }
        if let c = cheat, c.godMode, target.isPlayerControlled() { dmg = 0 }
        f.predictedDamage = dmg
        f.elemModPercent = elem
        let tStatus = target.status == 3 ? 0 : target.status
        if unit.charged != 0 || CombatEngine.isAgiCheckIncapacitated(gd, tStatus) {
            f.hitPercent = 100
        } else {
            f.hitPercent = 100 - calcAgiCheckPercent(gd, target, unit, target.dir, dir, unit.status, 3)
        }
        if unit.charged != 0 {
            f.critPercent = 0
        } else if dash {
            f.critPercent = 100
        } else {
            f.critPercent = calcAgiCheckPercent(gd, unit, target, dir, target.dir, tStatus, 3)
        }
        f.canCounter = false
        f.counterDamage = 0
        return f
    }

    public func executePhysical(_ map: Fm2Map?, _ gd: GameData, _ unit: Unit, _ target: Unit,
                                _ cheat: CheatState?, _ reduced: Bool) -> ActionResult {
        let result = ActionResult(target)
        // Android v1.0.54: a fixed-front boss (FT2 race 23/73) keeps dir 0 even when attacking sideways.
        let isFt2 = gd.version == .ft2
        let dir = Pathfinder.calcDirection(unit.mapX, unit.mapY, target.mapX, target.mapY)
        unit.dir = unit.hasFixedFrontFacing(isFt2) ? 0 : dir
        if target.status == 3 { target.status = 0 }
        if let c = cheat, c.godMode, target.isPlayerControlled() {
            unit.charged = 0
            result.damage = 0
            result.note = "무적!"
            return result
        }
        let fc = forecastPhysical(map, gd, unit, target, cheat)
        result.chargeDash = fc.isChargeDash
        let charged = unit.charged != 0
        let oneHit = cheat != nil && cheat!.oneHitKill && unit.isPlayerControlled()
        // crit roll draws only when !oneHit && !charged (short-circuit)
        let crit = (oneHit || charged || rng.nextInt(100) >= fc.critPercent) ? false : true
        let canMiss = (charged || CombatEngine.isAgiCheckIncapacitated(gd, target.status)) ? false : true
        if !oneHit && canMiss && rng.nextInt(100) < 100 - fc.hitPercent {
            unit.charged = 0
            result.missed = true
            result.note = "MISS"
            if !target.hasFixedFrontFacing(isFt2) {
                target.dir = Pathfinder.calcDirection(target.mapX, target.mapY, unit.mapX, unit.mapY)
            }
            return result
        }
        var damage: Int
        if !oneHit {
            let afterElem = max(1, (max(1, unit.getEffAtk(gd) - target.getEffDef(gd)) * (fc.elemModPercent + 100)) / 100)
            var pct = charged ? 300 : 100
            if charged {
                result.critical = true
                result.note = "필살 일격!"
            } else if fc.isChargeDash {
                result.critical = true
                pct += 80
                result.note = "돌격 크리티컬!"
            } else if crit {
                result.critical = true
                pct += 80
                result.note = "크리티컬!"
            }
            if dir == target.dir { pct += 25 } else if dir != (target.dir ^ 3) { pct += 15 }
            let heightDiff = map != nil ? map!.getTileHeight(unit.mapX, unit.mapY) - map!.getTileHeight(target.mapX, target.mapY) : 0
            damage = max(1, (afterElem * (pct + (heightDiff * 2))) / 100)
            if reduced { damage = max(1, (damage * 85) / 100) }
        } else {
            result.critical = true
            result.note = "일격필살!"
            damage = 999
        }
        unit.charged = 0
        let weapon = gd.getItem(unit.equipWeapon)
        let bossId = gd.version == .ft2 ? 8 : 10
        let spec = weapon == nil ? 0 : weapon!.specialParam2
        var statusRolled = false
        if spec != 0 && (target.team == 0 || target.unitId == bossId) {
            statusRolled = rng.nextInt(100) < calcAgiCheckPercent(gd, unit, target, dir, target.dir, target.status, 20)
        }
        let dealt = min(target.curHp, damage)
        target.curHp -= dealt
        result.damage = dealt
        if target.curHp <= 0 {
            target.curHp = 0
            target.status = 1
            result.killed = true
        } else if statusRolled && spec >= 2 && spec <= 8 {
            var apply = false
            if !target.isImmobileStatus()
                || (target.status == 3 && (spec == 4 || spec == 5 || spec == 8))
                || (target.status == 8 && (spec == 4 || spec == 5)) {
                apply = true
            }
            if apply {
                target.status = spec
                target.aiState = 100
                result.note = target.getStatusText() + "!"
            }
        }
        return result
    }

    // MARK: - agility / status checks

    static func isAgiCheckIncapacitated(_ gd: GameData, _ status: Int) -> Bool {
        if status == 1 || status == 3 || status == 4 || status == 5 || status == 8 { return true }
        return gd.version == .ft2 && status == 9
    }

    private func calcAgiCheckPercent(_ gd: GameData, _ a: Unit, _ b: Unit, _ dirA: Int, _ dirB: Int, _ status: Int, _ base: Int) -> Int {
        var m = max(1, base)
        if CombatEngine.isAgiCheckIncapacitated(gd, status) {
            m *= 3
        } else if dirA == dirB {
            m *= 2
        } else if dirA != (dirB ^ 3) {
            m += m / 2
        }
        return CombatEngine.clamp((max(1, a.getEffAgi(gd)) * m) / max(1, b.getEffAgi(gd)), 1, 100)
    }

    private func rollMagicStatusCheck(_ gd: GameData, _ unit: Unit, _ target: Unit, _ base: Int, _ elemIdx: Int, _ sign: Int) -> Bool {
        if target.isBossOrNamed(gd) { return false }
        var b = base
        if elemIdx >= 0 && elemIdx < 3 && sign != 0 {
            let ea = unit.getEffElem(gd, elemIdx)
            let eb = target.getEffElem(gd, elemIdx)
            b += sign > 0 ? ea - eb : eb - ea
        }
        var m = max(1, b)
        let dir = Pathfinder.calcDirection(unit.mapX, unit.mapY, target.mapX, target.mapY)
        if CombatEngine.isAgiCheckIncapacitated(gd, target.status) {
            m *= 3
        } else if dir == target.dir {
            m *= 2
        } else if dir != (3 ^ target.dir) {
            m += m / 2
        }
        let num = max(1, unit.getEffInt(gd) + unit.getEffAgi(gd)) * m
        let den = max(1, target.getEffMdef(gd) + target.getEffAgi(gd))
        return rng.nextInt(100) < CombatEngine.clamp(num / den, 1, 100)
    }

    // MARK: - magic


    /// Android v1.0.36: exact predicted damage/healing/support effect for MAGIC_TARGET preview.
    /// A few Android forecast values are corrected to the shared execution formulas here: revive HP
    /// is effInt/2 (not maxHp/2), sacrifice (#64) heals effInt/2 and kills the caster, status-only
    /// silence (#23) is support rather than damage, buffs respect their caps, and god-mode /
    /// one-hit-kill follow `applyOffensiveMagic` order.
    public func forecastMagic(_ map: Fm2Map?, _ gd: GameData, _ caster: Unit, _ magic: GameData.MagicDef,
                              _ targetX: Int, _ targetY: Int, _ units: [Unit?],
                              _ cheats: CheatState?) -> MagicForecast? {
        if magic.isSelfChargeSkill() {
            let mf = MagicForecast(magic, false, true, true)
            mf.summaryNote = "다음 물리 공격 피해 300% (명중 100%)"
            return mf
        }
        let isRevive = magic.id == 41 || magic.id == 69
        let isSacrifice = magic.id == 64
        let isFullHeal = magic.id == 47
        let supportIds: Set<Int> = [2, 3, 10, 13, 21, 25, 33, 35, 44, 45]
        let isHeal = isSacrifice || (magic.isHealingOrSupport() && !supportIds.contains(magic.id) && !isRevive)
        let isSupport = magic.isHealingOrSupport() || isRevive || isSacrifice
            || [23, 24, 28, 31, 52, 82].contains(magic.id)
            || (magic.id == 88 && gd.version != .ft2)   // FT1 #88 매력 캐논 = #52; FT2 #88 is a damage spell

        var targets: [Unit] = []
        for u in collectMagicTargets(map, caster, magic, targetX, targetY, units) {
            if isRevive {
                if caster.isSameSide(u) && !u.isAlive() { targets.append(u) }
            } else if isSacrifice {
                // Execution heals every same-side unit except the caster, dead ones included.
                if u !== caster && caster.isSameSide(u) { targets.append(u) }
            } else {
                if !u.isAlive() { continue }
                if magic.targetSide == 1 && !caster.isSameSide(u) { continue }
                if magic.targetSide == 0 && !caster.isHostileTo(u) { continue }
                if magic.targetSide == 2 && u === caster { continue }
                targets.append(u)
            }
        }
        if targets.isEmpty { return nil }
        // Hovered target first, then slot order, so the summary card highlights what is under the cursor.
        targets.sort {
            let ah = $0.mapX == targetX && $0.mapY == targetY
            let bh = $1.mapX == targetX && $1.mapY == targetY
            if ah != bh { return ah }
            return $0.slotIndex < $1.slotIndex
        }

        let mf = MagicForecast(magic, isHeal, isSupport, false)
        var minA = Int.max
        var maxA = Int.min
        let wis = caster.getEffInt(gd)
        let spellPower: Int
        if magic.elemFireWater != 0 { spellPower = abs(magic.elemFireWater) }
        else if magic.elemWindEarth != 0 { spellPower = abs(magic.elemWindEarth) }
        else { spellPower = magic.elemLightDark != 0 ? abs(magic.elemLightDark) : 0 }
        let offensivePath = !isRevive && !isSacrifice && magic.targetSide != 1

        for t in targets {
            if offensivePath, let c = cheats, c.godMode, t.isPlayerControlled() {
                mf.entries.append(MagicTargetForecast(t, 0, 0, false, "무적!"))
                minA = min(minA, 0); maxA = max(maxA, 0)
            } else if offensivePath, let c = cheats, c.oneHitKill, caster.isPlayerControlled() {
                mf.killCount += 1
                mf.entries.append(MagicTargetForecast(t, 999, 0, true, "일격필살!"))
                minA = min(minA, 999); maxA = max(maxA, 999)
            } else if isRevive {
                let hp = min(t.maxHp, max(1, wis / 2))
                mf.entries.append(MagicTargetForecast(t, hp, 0, false, "부활 (HP \(hp))"))
                minA = min(minA, hp); maxA = max(maxA, hp)
            } else if isSacrifice {
                let amount = max(1, wis / 2)
                let actual = max(0, min(t.maxHp - t.curHp, amount))
                let note = actual > 0 ? "+\(actual) HP · 상태 해제" : "상태 해제"
                mf.entries.append(MagicTargetForecast(t, actual, 0, false, note))
                minA = min(minA, actual); maxA = max(maxA, actual)
            } else if isFullHeal {
                let actual = max(0, t.maxHp - t.curHp)
                let afflicted = t.status != Unit.STATUS_NORMAL && t.status != Unit.STATUS_DEAD
                let note = (actual <= 0 && !afflicted) ? "효과 없음" : "완전 회복 + 상태 해제"
                mf.entries.append(MagicTargetForecast(t, actual, 0, false, note))
                minA = min(minA, actual); maxA = max(maxA, actual)
            } else if isHeal {
                let actual = max(0, min(t.maxHp - t.curHp, max(1, wis)))
                let note = actual <= 0 ? "이미 최대 HP (EXP 0)" : "+\(actual) HP"
                mf.entries.append(MagicTargetForecast(t, actual, 0, false, note))
                minA = min(minA, actual); maxA = max(maxA, actual)
            } else if isSupport {
                let note = CombatEngine.describeSupportEffect(gd, t, magic)
                mf.entries.append(MagicTargetForecast(t, 0, 0, false, note))
                minA = 0; maxA = 0
            } else {
                let statOff = magic.isPhysicalSkill() ? caster.getEffAtk(gd) : wis
                let statDef = magic.isPhysicalSkill() ? t.getEffDef(gd) : t.getEffMdef(gd)
                let base = max(1, statOff + spellPower - statDef)
                let elemMod = computeElementalModifier(gd, caster, t,
                                                       magic.elemFireWater, magic.elemWindEarth,
                                                       magic.elemLightDark, true)
                let dmg = max(1, (base * (100 + elemMod)) / 100)
                let killed = dmg >= t.curHp
                if killed { mf.killCount += 1 }
                mf.entries.append(MagicTargetForecast(t, dmg, elemMod, killed, ""))
                minA = min(minA, dmg); maxA = max(maxA, dmg)
            }
        }
        mf.minAmount = minA == Int.max ? 0 : minA
        mf.maxAmount = maxA == Int.min ? 0 : maxA
        if isSacrifice {
            mf.summaryNote = "시전자 희생"
        } else if isSupport && !isHeal && !isRevive, let first = mf.entries.first {
            mf.summaryNote = first.effectNote
        }
        return mf
    }

    private static func describeSupportEffect(_ gd: GameData, _ target: Unit,
                                              _ magic: GameData.MagicDef) -> String {
        func buffNote(_ label: String, _ base: Int, _ current: Int, _ cap: Int) -> String {
            let actual = min(cap, current + (base / 10) + 1) - current
            return actual > 0 ? "\(label) UP (+\(actual))" : "효과 없음 (최대)"
        }
        switch magic.id {
        case 2:   // Melt cures status 5 (냉동) only (Android v1.0.49)
            return target.status == Unit.STATUS_PETRIFY ? "냉동 해제" : "효과 없음"
        case 10:
            return target.status == Unit.STATUS_POISON ? "독 해제" : "효과 없음"
        case 13, 45:
            return (target.status != Unit.STATUS_NORMAL && target.status != Unit.STATUS_DEAD)
                ? "상태이상 해제" : "효과 없음"
        case 3:
            let cap = max(1, gd.version == .ft2 ? target.baseAtk / 4 : target.baseAtk / 2)
            return buffNote("공격력", target.baseAtk, target.buffAtk, cap)
        case 21:
            return buffNote("민첩성", target.baseAgi, target.buffAgi, max(1, target.baseAgi / 2))
        case 25:
            return (target.canMove && target.canAct) ? "이미 행동 가능" : "행동·이동 회복"
        case 33:
            return buffNote("방어력", target.baseDef, target.buffDef, max(1, target.baseDef / 2))
        case 35:
            return (target.status == Unit.STATUS_NORMAL && !target.isFlying(gd)) ? "부유 부여" : "효과 없음"
        case 44:
            return buffNote("마항력", target.baseMdef, target.buffMdef, max(1, target.baseMdef / 2))
        case 23:
            return target.isImmobileStatus() ? "효과 없음" : "침묵 부여 시도"
        case 24:
            return target.isImmobileStatus() ? "효과 없음" : "수면 부여 시도"
        case 28:
            if target.isBossOrNamed(gd) { return "보스 면역" }
            return target.isImmobileStatus() ? "효과 없음" : "침묵 부여"
        case 31:
            return target.isImmobileStatus() ? "효과 없음" : "방향 전환 시도"
        case 52, 88:
            return target.isImmobileStatus() ? "효과 없음" : "매료 부여 시도"
        case 82:
            return "천사 소환"
        default:
            return magic.name
        }
    }

    public func executeMagic(_ map: Fm2Map?, _ gd: GameData, _ unit: Unit?, _ magic: GameData.MagicDef?,
                             _ tx: Int, _ ty: Int, _ units: [Unit?], _ cheat: CheatState?) -> [ActionResult] {
        var results: [ActionResult] = []
        guard let unit = unit, let magic = magic else { return results }
        let cost = magic.actualMpCost()
        if cheat == nil || !cheat!.godMode || !unit.isPlayerControlled() {
            unit.curMp = max(0, unit.curMp - cost)
        }
        // Android v1.0.54: caster-centered ring (aoeType 3, e.g. FT1 T.T. & FT2 Lulu Order #31) and
        // map-wide (aoeType 4) spells have no target direction — preserve the chosen facing so the
        // Order targets rotate to it; a fixed-front boss also keeps dir 0.
        if (tx != unit.mapX || ty != unit.mapY)
            && magic.aoeType != 3 && magic.aoeType != 4
            && !unit.hasFixedFrontFacing(gd.version == .ft2) {
            unit.dir = Pathfinder.calcDirection(unit.mapX, unit.mapY, tx, ty)
        }
        if magic.isSelfChargeSkill() {
            unit.charged = 1
            let r = ActionResult(unit)
            r.note = "기합! 다음 공격 3배!"
            results.append(r)
            return results
        }
        let targets = collectMagicTargets(map, unit, magic, tx, ty, units)
        if magic.id == 64 {
            unit.curHp = 0
            unit.status = 1
            let reviveHp = max(1, unit.getEffInt(gd) / 2)
            for t in targets where t !== unit && unit.isSameSide(t) {
                let r = ActionResult(t)
                if !t.isAlive() {
                    // Android v1.0.51: a knocked-out ally wakes with move/action restored.
                    t.reviveToBattle(reviveHp)
                    r.damage = -t.curHp
                } else {
                    let wasHeld = t.isPlayerUncontrollableStatus()
                    t.status = Unit.STATUS_NORMAL
                    let actual = min(t.maxHp - t.curHp, reviveHp)
                    t.curHp += actual
                    t.onStatusCured(wasHeld)
                    r.damage = -actual
                }
                r.note = "희생 회복!"
                results.append(r)
            }
            return results
        }
        var drain = 0
        for t in targets {
            if magic.id == 41 || magic.id == 69 {
                if unit.isSameSide(t) && !t.isAlive() {
                    let r = ActionResult(t)
                    // Android v1.0.51: reviveToBattle also clears dying/flash/alpha and
                    // restores a player hero's move/action flags.
                    let heal = min(t.maxHp, max(1, unit.getEffInt(gd) / 2))
                    t.reviveToBattle(heal)
                    r.damage = -t.curHp
                    r.note = "부활!"
                    results.append(r)
                }
            } else if !t.isAlive() {
                continue
            } else if magic.targetSide == 1 {
                if unit.isSameSide(t) { results.append(applySupportMagic(gd, unit, t, magic)) }
            } else if magic.targetSide == 0 && !unit.isHostileTo(t) {
                // Hostile-only spells skip allies. Both-sides spells (targetSide == 2: 오더 #31,
                // 슬래셔 #60, 데스폴트 #61, ...) fall through to the caster check below, so allies
                // are valid targets without an id-31 special case (Android v1.0.31).
                continue
            } else if magic.targetSide == 2 && t === unit {
                continue
            } else {
                let r = applyOffensiveMagic(map, gd, unit, t, magic, cheat)
                results.append(r)
                if (magic.id == 55 || magic.id == 81) && r.damage > 0 { drain += r.damage }
            }
        }
        if drain > 0 && unit.isAlive() {
            let heal = min(unit.maxHp - unit.curHp, drain)
            if heal > 0 {
                unit.curHp += heal
                let r = ActionResult(unit)
                r.damage = -heal
                r.note = "흡수 +\(heal)"
                results.append(r)
            }
        }
        return results
    }

    public func collectMagicTargets(_ map: Fm2Map?, _ unit: Unit, _ magic: GameData.MagicDef, _ tx: Int, _ ty: Int, _ units: [Unit?]) -> [Unit] {
        var list: [Unit] = []
        let radius = magic.aoeRadiusFor(unit)
        let dir = (tx != unit.mapX || ty != unit.mapY) ? Pathfinder.calcDirection(unit.mapX, unit.mapY, tx, ty) : unit.dir
        for u in units {
            guard let u = u, u.isActive(), u.visible, u.team != 7 else { continue }
            var hit = true
            switch magic.aoeType {
            case 0:
                if u.mapX != tx || u.mapY != ty { hit = false }
            case 1:
                if Pathfinder.manhattan(tx, ty, u.mapX, u.mapY) > radius { hit = false }
            case 2:
                let dx = u.mapX - unit.mapX
                let dy = u.mapY - unit.mapY
                let dist = abs(dx) + abs(dy)
                if dist >= max(1, magic.minRange) && dist <= max(1, magic.maxRange) {
                    let sx = dx.signum(), sy = dy.signum()
                    if (Pathfinder.DX[dir] == 0 || dy != 0 || sx != Pathfinder.DX[dir])
                        && (Pathfinder.DY[dir] == 0 || dx != 0 || sy != Pathfinder.DY[dir]) {
                        hit = false
                    }
                } else {
                    hit = false
                }
            case 3:
                let d = Pathfinder.manhattan(unit.mapX, unit.mapY, u.mapX, u.mapY)
                if d < magic.minRange || d > magic.maxRange { hit = false }
            case 4:
                break
            case 5:
                let d = Pathfinder.manhattan(unit.mapX, unit.mapY, u.mapX, u.mapY)
                if d < magic.minRange || d > magic.maxRange || !Pathfinder.isOnAxis(unit.mapX, unit.mapY, u.mapX, u.mapY, dir) { hit = false }
            default:
                if u.mapX != tx || u.mapY != ty { hit = false }
            }
            if hit { list.append(u) }
        }
        return list
    }

    private func applySupportMagic(_ gd: GameData, _ unit: Unit, _ t: Unit, _ magic: GameData.MagicDef) -> ActionResult {
        let r = ActionResult(t)
        r.usesSupportExp = true
        let effInt = unit.getEffInt(gd)
        let ft2 = gd.version == .ft2
        // Android v1.0.31 + v1.0.37/38: a support spell that changes nothing is missed=true. Only a
        // 0-HP heal (#22/#32/#40, and #47 with nothing to cure) earns no EXP; status-cure / levitate
        // spells (#2/#10/#13/#45/#35) still award support EXP on MISS, as in the original.
        // Curing an incapacitating status restores the target's turn at once.
        switch magic.id {
        case 2:   // Melt (FT1 0x43e272 / FT2 0x40ffaf: cures status 5 = 냉동 ONLY, Android v1.0.49)
            if t.status == Unit.STATUS_PETRIFY {
                let wasImmobile = t.isImmobileStatus()
                t.status = Unit.STATUS_NORMAL
                t.onStatusCured(wasImmobile)
                r.note = "냉동 해제!"
            } else { r.missed = true; r.grantsSupportExpOnMiss = true; r.note = "효과 없음" }
        case 3:   // Heat Blade: cap FT1 baseAtk/2, FT2 baseAtk/4; note shows the actual gain
            let inc = (t.baseAtk / 10) + 1
            let cap = max(1, ft2 ? t.baseAtk / 4 : t.baseAtk / 2)
            let before = t.buffAtk
            t.buffAtk = min(cap, t.buffAtk + inc)
            let delta = t.buffAtk - before
            r.note = delta > 0 ? "공격력 +\(delta)" : "공격력 최대!"
        case 10:
            if t.status == 2 { t.status = 0; r.note = "해독!" } else { r.missed = true; r.grantsSupportExpOnMiss = true; r.note = "효과 없음" }
        case 13, 45:
            if t.status != 0 && t.status != 1 {
                let wasHeld = t.isPlayerUncontrollableStatus()
                t.status = 0
                t.onStatusCured(wasHeld)
                r.note = "상태회복!"
            } else { r.missed = true; r.grantsSupportExpOnMiss = true; r.note = "효과 없음" }
        case 21:   // Haste: cap baseAgi/2 (FT1 0x43e586 / FT2 0x4103e1)
            let before = t.buffAgi
            t.buffAgi = min(max(1, t.baseAgi / 2), t.buffAgi + (t.baseAgi / 10) + 1)
            let delta = t.buffAgi - before
            r.note = delta > 0 ? "민첩 +\(delta)" : "민첩 최대!"
        case 25:
            t.canMove = true
            t.canAct = true
            r.note = "행동 회복!"
        case 33:   // Protection: cap baseDef/2 (FT1 0x43ec87 / FT2 0x410c27)
            let before = t.buffDef
            t.buffDef = min(max(1, t.baseDef / 2), t.buffDef + (t.baseDef / 10) + 1)
            let delta = t.buffDef - before
            r.note = delta > 0 ? "방어력 +\(delta)" : "방어력 최대!"
        case 35:
            if t.status == 0 && !t.isFlying(gd) {
                t.status = 11
                t.aiState = (unit.level * 5) + 20
                r.note = "부유!"
            } else {
                r.missed = true
                r.grantsSupportExpOnMiss = true
                r.note = "효과 없음"
            }
        case 44:   // Magic Shield: cap baseMdef/2 (FT1 0x43eea1 / FT2 0x410f52)
            let before = t.buffMdef
            t.buffMdef = min(max(1, t.baseMdef / 2), t.buffMdef + (t.baseMdef / 10) + 1)
            let delta = t.buffMdef - before
            r.note = delta > 0 ? "마항력 +\(delta)" : "마항력 최대!"
        case 47:
            let wasAfflicted = t.status != 0 && t.status != 1
            let wasHeld = t.isPlayerUncontrollableStatus()
            t.status = 0
            t.onStatusCured(wasHeld)
            let missing = max(0, t.maxHp - t.curHp)
            t.curHp = t.maxHp
            r.damage = -missing
            if missing <= 0 && !wasAfflicted {
                r.missed = true
                r.note = "효과 없음"
            } else {
                r.note = "완전 회복!"
            }
        default:
            // Aid (#22) / Earth (#32) / Healing (#40): healing a full-HP target recovers 0 and
            // earns no EXP in the original (missed), subsuming the earlier pure-heal EXP exclusion.
            let heal = min(t.maxHp - t.curHp, max(1, effInt))
            t.curHp += heal
            r.damage = -heal
            if heal <= 0 {
                r.missed = true
                r.note = "효과 없음"
            } else {
                r.note = "HP +\(heal)"
            }
        }
        return r
    }

    private func applyOffensiveMagic(_ map: Fm2Map?, _ gd: GameData, _ unit: Unit, _ t: Unit,
                                     _ magic: GameData.MagicDef, _ cheat: CheatState?) -> ActionResult {
        let r = ActionResult(t)
        if let c = cheat, c.godMode, t.isPlayerControlled() {
            r.damage = 0
            r.note = "무적!"
            return r
        }
        if cheat != nil && cheat!.oneHitKill && unit.isPlayerControlled() {
            let hp = t.curHp
            t.curHp = 0
            t.status = 1
            r.damage = hp
            r.killed = true
            r.note = "일격필살!"
            return r
        }
        func miss() { r.missed = true; r.grantsSupportExpOnMiss = true; r.note = "MISS" }
        // Android v1.0.49: FT1 #88 매력 캐논 shares the #52 charm handler; in FT2 #88 breaks out
        // of that switch and falls through to the damage path (default below).
        switch (magic.id == 88 && gd.version == .ft2) ? -1 : magic.id {
        case 23:
            r.usesSupportExp = true
            if !t.isImmobileStatus() && rollMagicStatusCheck(gd, unit, t, 30, 1, 1) {
                t.status = 6; t.aiState = 100; r.note = "침묵!"
            } else { miss() }
        case 24:
            r.usesSupportExp = true
            if !t.isImmobileStatus() && rollMagicStatusCheck(gd, unit, t, 30, 1, 1) {
                t.status = 3; t.aiState = 100; r.note = "수면!"
            } else { miss() }
        case 28:
            r.usesSupportExp = true
            if !t.isBossOrNamed(gd) && !t.isImmobileStatus() {
                t.status = 6; t.aiState = 100; r.note = "침묵!"
            } else { miss() }
        case 31:   // Order (FT1 / FT2 0x410a76: 60% check -> rotate target to the caster's dir)
            r.usesSupportExp = true
            if !t.isImmobileStatus() && !t.hasFixedFrontFacing(gd.version == .ft2)
                && rollMagicStatusCheck(gd, unit, t, 60, 1, -1) {
                t.dir = unit.dir; r.note = "방향 전환!"
            } else { miss() }
        case 52, 88:   // Puppet/Charm (FT1 0x43ef21 / FT2 0x411161: 50% check -> status 7 매료)
            r.usesSupportExp = true
            if !t.isImmobileStatus() && rollMagicStatusCheck(gd, unit, t, 50, 2, -1) {
                t.status = Unit.STATUS_CONFUSE; t.aiState = 100; r.note = "매료!"
            } else { miss() }
        case 82:
            r.usesSupportExp = true
            r.note = "소환!"
        default:
            if (magic.id == 1 || magic.id == 9 || magic.id == 71) && t.status == 5 { t.status = 0 }
            // Pre-damage status rolls (Android v1.0.49): cold -> status 5 냉동
            // (FT1 0x43f25c, incl. FT1 #78/#84), shock -> status 8 마비 (FT1 0x43f872,
            // incl. FT1 #82/#86/#89; #82 never reaches here, the summon case above returns first,
            // exactly as in Java).
            let isFt2 = gd.version == .ft2
            let cold = magic.id == 11 || magic.id == 12 || magic.id == 72
                || (!isFt2 && (magic.id == 78 || magic.id == 84))
                || (isFt2 && magic.id == 19)
            let shock = magic.id == 74 || magic.id == 79
                || (!isFt2 && (magic.id == 82 || magic.id == 86 || magic.id == 89))
                || (isFt2 && magic.id == 26)
            if cold || shock {
                if !CombatEngine.isAgiCheckIncapacitated(gd, t.status) || t.status == Unit.STATUS_SLEEP
                    || (cold && t.status == Unit.STATUS_FREEZE) {
                    if rollMagicStatusCheck(gd, unit, t, 30, cold ? 1 : 2, cold ? -1 : 1) {
                        t.status = cold ? Unit.STATUS_PETRIFY : Unit.STATUS_FREEZE
                        t.aiState = 100
                        r.note = cold ? "냉동!" : "마비!"
                    }
                }
            }
            let atk = magic.isPhysicalSkill() ? unit.getEffAtk(gd) : unit.getEffInt(gd)
            let def = magic.isPhysicalSkill() ? t.getEffDef(gd) : t.getEffMdef(gd)
            let bonus: Int
            if magic.elemFireWater != 0 { bonus = abs(magic.elemFireWater) }
            else if magic.elemWindEarth != 0 { bonus = abs(magic.elemWindEarth) }
            else { bonus = magic.elemLightDark != 0 ? abs(magic.elemLightDark) : 0 }
            let base = max(1, (atk + bonus) - def)
            let elem = computeElementalModifier(gd, unit, t, magic.elemFireWater, magic.elemWindEarth, magic.elemLightDark, true)
            let dealt = min(t.curHp, max(1, (base * (elem + 100)) / 100))
            t.curHp -= dealt
            r.damage = dealt
            if r.note.isEmpty {
                if elem > 15 { r.note = "약점! +\(elem)%" }
                else if elem < -15 { r.note = "저항 \(elem)%" }
            }
            // Secondary ailments (Android v1.0.49, FT1 0x43e2f1..0x43fc90 & FT2 0x410024..0x4114fd):
            // 2=독, 3=잠, 4=석화 (STATUS_PARALYZE), 5=냉동 (STATUS_PETRIFY), 6=침묵,
            // 7=매료 (STATUS_CONFUSE), 8=마비 (STATUS_FREEZE).
            if t.curHp > 0 && !t.isImmobileStatus() {
                if magic.id == 5 || magic.id == 51 {   // Flash / Evil Eye -> status 8 마비
                    if rollMagicStatusCheck(gd, unit, t, 30, 0, 1) {
                        t.status = Unit.STATUS_FREEZE; t.aiState = 100; r.note = "마비!"
                    }
                } else if magic.id == 34 || magic.id == 73 || (!isFt2 && magic.id == 85) {
                    // Gas Cloud / Poison Breath / FT1 Earth Cannon -> status 2 독
                    if rollMagicStatusCheck(gd, unit, t, 30, 1, -1) {
                        t.status = Unit.STATUS_POISON; t.aiState = 100; r.note = "중독!"
                    }
                } else if magic.id == 50 || magic.id == 75 || (!isFt2 && magic.id == 87) {
                    // Petro Cloud / Breath / FT1 Petro Cannon -> status 4 석화
                    if rollMagicStatusCheck(gd, unit, t, 20, 2, -1) {
                        t.status = Unit.STATUS_PARALYZE; t.aiState = 100; r.note = "석화!"
                    }
                } else if magic.id == 53 {
                    if !isFt2 {
                        // FT1 #53 나이트메어 (FT.EXE 0x43f666): ONLY status 3 (수면), never 냉동/마비,
                        // and no extra RNG draw for the random table.
                        if rollMagicStatusCheck(gd, unit, t, 30, 2, -1) {
                            t.status = Unit.STATUS_SLEEP; t.aiState = 100; r.note = "수면!"
                        }
                    } else if rollMagicStatusCheck(gd, unit, t, 30, 2, -1) {
                        // FT2 #53 다크포스 (FT2.EXE 0x4114a2): exact 7-way random ailment table.
                        let roll = rng.nextInt(100)
                        var s = roll < 50 ? 3 : 0
                        if roll < 40 { s = 6 }
                        var s2 = roll < 5 ? 5 : (roll < 10 ? 7 : (roll < 20 ? 8 : (roll < 30 ? 2 : s)))
                        if roll < 1 { s2 = 4 }
                        if s2 != 0 {
                            t.status = s2
                            t.aiState = 100
                            r.note = t.getStatusText() + "!"
                        }
                    }
                }
            }
            if t.curHp <= 0 {
                t.curHp = 0
                t.status = 1
                r.killed = true
            }
        }
        return r
    }

    // MARK: - items

    public func executeConsumableItem(_ gd: GameData, _ unit: Unit?, _ target: Unit?, _ item: GameData.ItemDef?) -> ActionResult? {
        guard let target = target else { return nil }
        let r = ActionResult(target)
        guard let item = item else { return r }
        // Revive / wake items (Android v1.0.51: specialMagicId == 69 = FT1 각성제/브랜디/화신의 영예,
        // FT2 깨어나는 약/보드카/브랜디; specialParam2 == 1 also covers full-recovery
        // Elixir / 에리쿠사 #183/#163). reviveToBattle restores pose, alpha and turn flags —
        // the turn-flag part was already in iOS (v1.0.43), the rest is new.
        if (item.specialMagicId == 69 || item.specialParam2 == 1) && !target.isAlive() {
            target.reviveToBattle(max(20, item.hpBonus))
            r.damage = -target.curHp
            if item.mpBonus > 0 {
                let mp = min(target.maxMp - target.curMp, item.mpBonus)
                target.curMp += mp
                r.mpRestore = mp
            }
            r.note = "부활!"
            return r
        }
        if item.specialMagicId == 69 && target.status == Unit.STATUS_SLEEP {   // Android v1.0.5: wake a sleeping ally
            target.status = Unit.STATUS_NORMAL
            target.onStatusCured(true)   // Android v1.0.31: act again this turn
            r.note = "기상!"
            return r
        }
        // Android v1.0.51: 보드카(#8)/브랜디(#9) also thaw a frozen (status 5 냉동) ally.
        // No early return: HP/MP recovery below still applies, as in Java.
        if item.specialMagicId == 69 && (item.id == 8 || item.id == 9)
            && target.status == Unit.STATUS_PETRIFY {
            target.status = Unit.STATUS_NORMAL
            target.onStatusCured(true)
            r.note = "냉동 해제!"
        }
        if item.atkBonus > 0 || item.defBonus > 0 || item.intBonus > 0 || item.mdefBonus > 0 || item.agiBonus > 0 {
            target.baseAtk = min(999, target.baseAtk + item.atkBonus)
            target.baseDef = min(999, target.baseDef + item.defBonus)
            target.baseInt = min(999, target.baseInt + item.intBonus)
            target.baseMdef = min(999, target.baseMdef + item.mdefBonus)
            target.baseAgi = min(999, target.baseAgi + item.agiBonus)
            r.note = "능력치 상승!"
            return r
        }
        if item.specialMagicId == 68 || item.specialMagicId == 70
            || (item.specialParam2 == 1 && item.specialMagicId != 69
                && target.status != Unit.STATUS_NORMAL) {   // Android v1.0.51: Elixir/에리쿠사 cures status too
            let wasHeld = target.isPlayerUncontrollableStatus() && target.status != Unit.STATUS_DEAD
            target.status = 0
            target.onStatusCured(wasHeld)   // Android v1.0.31: act again this turn
            r.note = "상태회복!"
        }
        if item.hpBonus > 0 {
            let heal = min(target.maxHp - target.curHp, item.hpBonus)
            target.curHp += heal
            r.damage = -heal
            r.note = "HP +\(heal)"
        }
        if item.mpBonus > 0 {
            let heal = min(target.maxMp - target.curMp, item.mpBonus)
            target.curMp += heal
            r.mpRestore = heal
            let prefix = r.note.isEmpty ? "" : r.note + " "
            r.note = prefix + "MP +\(heal)"
        }
        return r
    }

    // MARK: - elemental modifier

    public func computeElementalModifier(_ gd: GameData, _ unit: Unit, _ target: Unit, _ fw: Int, _ we: Int, _ ld: Int) -> Int {
        computeElementalModifier(gd, unit, target, fw, we, ld, !(fw == 0 && we == 0 && ld == 0))
    }

    public func computeElementalModifier(_ gd: GameData, _ unit: Unit, _ target: Unit,
                                         _ fw: Int, _ we: Int, _ ld: Int, _ useGiven: Bool) -> Int {
        let given = [fw, we, ld]
        let race = gd.getRace(unit.raceId)
        let item = gd.getItem(unit.equipWeapon)
        var bestIdx = -1
        var bestDiff = -1
        var bestA = 0
        var bestB = 0
        for i in 0..<3 {
            let a = unit.getEffElem(gd, i)
            let b = target.getEffElem(gd, i)
            if a != 0 && b != 0 {
                let raceElem: Int
                if race == nil { raceElem = 0 }
                else if i == 0 { raceElem = race!.elemFireWater }
                else { raceElem = i == 1 ? race!.elemWindEarth : race!.elemLightDark }
                let src: Int
                if useGiven { src = given[i] }
                else if item == nil { src = 0 }
                else if i == 0 { src = item!.elemFireWater }
                else { src = i == 1 ? item!.elemWindEarth : item!.elemLightDark }
                let s = a.signum()
                if s == raceElem.signum() || s == src.signum() {
                    let diff = abs(a - b)
                    if diff > bestDiff {
                        bestDiff = diff
                        bestIdx = i
                        bestA = a
                        bestB = b
                    }
                }
            }
        }
        if bestIdx < 0 { return 0 }
        if (bestA > 0 && bestB > 0) || (bestA < 0 && bestB < 0) {
            return (-((abs(bestB) - abs(bestA)) + 100)) / 4
        }
        return abs(bestB - bestA) / 2
    }

    // MARK: - exp / level up

    public func calculateExpGain(_ gd: GameData?, _ unit: Unit?, _ target: Unit?, _ damage: Int,
                                 _ killed: Bool, _ minimal: Bool, _ halvings: Int, _ cheat: CheatState?) -> Int {
        guard let unit = unit, unit.isPlayerControlled(), let target = target else { return 0 }
        var exp: Int
        if minimal || !unit.isHostileTo(target) {
            exp = 7
            var i = 0
            while i < halvings { exp = max(1, exp / 2); i += 1 }
        } else {
            let race = gd != nil ? gd!.getRace(target.raceId) : nil
            let baseExp = race != nil ? race!.baseExp : 15
            var e = (max(0, damage) * baseExp) / max(1, target.maxHp)
            if killed { e += baseExp }
            let bossId = (gd == nil || gd!.version != .ft2) ? 10 : 8
            if target.unitId != bossId { e *= 2 }
            exp = max(1, (e * max(10, ((target.level - unit.level) * 20) + 100)) / 100)
        }
        if let c = cheat, c.expMultiplier5x { exp *= 5 }
        return min(999, exp)
    }

    public func calculateExpGain(_ unit: Unit?, _ target: Unit?, _ killed: Bool, _ minimal: Bool, _ cheat: CheatState?) -> Int {
        calculateExpGain(nil, unit, target, target != nil ? max(1, target!.maxHp / 2) : 10, killed, minimal, 0, cheat)
    }

    public func awardExpAndLevelUp(_ gd: GameData, _ unit: Unit?, _ amount: Int) -> [String] {
        var msgs: [String] = []
        guard let unit = unit, unit.isPlayerControlled(), amount > 0 else { return msgs }
        unit.exp += amount
        let race = gd.getRace(unit.raceId)
        while unit.level < 99 && unit.exp >= unit.level * 100 {
            unit.level += 1
            if let race = race {
                unit.maxHp = growStat(unit.maxHp, race.growHp)
                unit.maxMp = growStat(unit.maxMp, race.growMp)
                unit.baseAtk = growStat(unit.baseAtk, race.growAtk)
                unit.baseDef = growStat(unit.baseDef, race.growDef)
                unit.baseInt = growStat(unit.baseInt, race.growInt)
                unit.baseMdef = growStat(unit.baseMdef, race.growMdef)
                unit.baseAgi = growStat(unit.baseAgi, race.growAgi)
                if unit.status != 1 {
                    unit.curHp = unit.maxHp
                    unit.curMp = unit.maxMp
                }
            }
            msgs.append("\(unit.getDisplayName(gd)) 레벨 \(unit.level) 달성!")
            // Android v1.0.31: sync the learned spells into magics[] (not just the message), and
            // FT1 Lian before promotion (raceId == 12) learns nothing yet.
            if unit.canLearnLevelMagics(gd) {
                unit.syncPlayerLearnedMagics(gd, false)
                for m in gd.magics where m.learnLevel == unit.level && m.canUnitLearn(unit.unitId, unit.level) {
                    msgs.append("\(unit.getDisplayName(gd))은(는) \(m.name)를 배웠다!")
                }
            }
        }
        return msgs
    }

    /// Two RNG draws unless the first one already overflows 999 (Java evaluates them in this order).
    private func growStat(_ value: Int, _ grow: Int) -> Int {
        let sum = value + grow
        if (rng.nextInt(3) + sum) - 1 > 999 { return 999 }
        return (sum + rng.nextInt(3)) - 1
    }

    static func clamp(_ v: Int, _ lo: Int, _ hi: Int) -> Int { max(lo, min(hi, v)) }
}
