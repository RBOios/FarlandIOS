// Port of com.ftport.core.data.Unit

import Foundation

public final class Unit {
    public static let STATUS_NORMAL = 0
    public static let STATUS_DEAD = 1
    public static let STATUS_POISON = 2
    public static let STATUS_SLEEP = 3
    public static let STATUS_PARALYZE = 4
    public static let STATUS_PETRIFY = 5
    public static let STATUS_CONFUSE = 7
    public static let STATUS_SILENCE = 6
    public static let STATUS_FREEZE = 8
    public static let STATUS_CHARM = 9
    public static let STATUS_LEVITATE = 11
    public static let TEAM_PLAYER = 0
    public static let TEAM_NPC_ALLY = 1
    public static let TEAM_ENEMY = 2
    public static let TEAM_OBJECT = 7

    public var aiState = 0
    public var awaitingPropAnimation = false
    /// Android v1.0.49: FT2 SUB 2(uid, flag) — explicitly show a ground shadow beneath a spawned cutscene prop.
    public var forceEventShadow = false
    /// Android v1.0.53: FT2 SUB 33(uid, z) — explicit cutscene sprite Z-priority (-1=back, 0=normal, +1=front).
    public var eventDepthLayer = 0
    public var baseAgi = 0, baseAtk = 0, baseDef = 0, baseInt = 0, baseMdef = 0
    public var buffAgi = 0, buffAtk = 0, buffDef = 0, buffInt = 0, buffMdef = 0
    public var buffElemFW = 0, buffElemLD = 0, buffElemWE = 0
    public var charged = 0
    public var curHp = 0, curMp = 0, maxHp = 0, maxMp = 0
    public var customApdName: String? = nil
    public var dir = 0
    public var equipAcc1 = 0, equipAcc2 = 0, equipArmor = 0, equipWeapon = 0
    public var exp = 0
    public var ft2Unit = false
    public var level = 0
    public var mapX = 0, mapY = 0
    public var raceId = 0
    public var scriptedAnimDisplacement = false
    public var scriptedAnimFlipped = false
    private var scriptedAnimName: String? = nil
    private var scriptedAnimStartMs: Int64 = 0
    public var scriptedScreenPosition: [Int]? = nil
    /// Android v1.0.28: set once an event script poses this unit; a fallen unit the script is still directing stays on screen.
    public var eventPosed = false
    public var sfxClockClip: ApdSprite.Animation? = nil   // transient in Java (Object); only compared by identity
    public var slotIndex = 0
    public var status = 0
    public var team = 0
    public var unitId = 0
    public var walkFromX = 0, walkFromY = 0

    public var bag = [Int](repeating: 0, count: 4)
    public var magics = [Int](repeating: 0, count: 10)
    public var canMove = true
    /// Android v1.0.16: ally that started the player turn frozen by a status; cured mid-turn -> gets its move/action back.
    public var turnHeldByStatus = false
    public var canAct = true
    public var visible = true
    public var hiddenUntilFound = false
    public var spriteSuffix: Character = "a"
    public var activeAnimName = "SET"
    public var animLoop = true
    public var animStartMs: Int64 = 0
    public var sfxClockStartMs: Int64 = Int64.min  // transient
    public var sfxClockLastMs: Int64 = -1          // transient
    public var eventSweatStartMs: Int64 = -1
    public var eventSweatEndMs: Int64 = -1
    public var renderOffX: Float = 0
    public var renderOffY: Float = 0
    public var dyingStartMs: Int64 = 0
    public var dyingUntilMs: Int64 = 0
    public var hitFlashUntilMs: Int64 = 0
    public var spriteAlpha: Float = 1
    public var spriteAlphaTarget: Float = 1
    public var spriteAlphaSpeed: Float = 4
    public var walkQueue: [[Int]] = []
    public var walkProgress: Float = 0
    public var isWalking = false
    /// FT1 flyer battle move (FT.EXE 0x449a6a): 1 JUMP1, 2 JUMP2 rising, 3 RUN at altitude, 4 DOWN2 descending, 5 DOWN1; 0 = none.
    public var flightPhase = 0
    public var flightLift: Float = 0
    public var flightElapsedMs: Float = 0
    /// Android v1.0.12: true while a battle move (not an event walk) is under way: it runs at the RUN clip's own tile time.
    public var battleRun = false
    public var dashDir = -1
    public var dashSteps = 0

    public init() {}

    public func startScriptedAnimation(_ name: String, _ loop: Bool, _ startMs: Int64, _ flipped: Bool, _ displacement: Bool) {
        eventPosed = true
        scriptedAnimName = name
        activeAnimName = name
        scriptedAnimStartMs = startMs
        animStartMs = startMs
        animLoop = loop
        scriptedAnimFlipped = flipped
        scriptedAnimDisplacement = displacement
    }

    public func hasScriptedAnimation() -> Bool {
        scriptedAnimName != nil && scriptedAnimName == activeAnimName && scriptedAnimStartMs == animStartMs
    }

    public func isActive() -> Bool { unitId != 0 }
    public func isAlive() -> Bool { isActive() && curHp > 0 && status != 1 }
    /// Android v1.0.53: every team == 0 unit in a party slot is player-controlled, including
    /// guest heroes such as FT2 Day 10 John (uid 23) and Son (uid 11).
    public func isPlayerControlled() -> Bool {
        isActive() && team == Unit.TEAM_PLAYER
            && ((unitId >= 1 && unitId <= 9) || (slotIndex >= 0 && slotIndex < 10))
    }

    public func isNpcAlly() -> Bool {
        isActive() && (team == Unit.TEAM_NPC_ALLY || (team == Unit.TEAM_PLAYER && !isPlayerControlled()))
            && !isFt1Scenery() && (customApdName == nil || customApdName!.isEmpty)
    }

    /// Android v1.0.53 (FT2.EXE 0x41c761, 0x41c7d5, 0x4391d2, 0x43b0e2): Behemoth (race 23)
    /// and the Final Boss (race 73) always face front in FT2.
    public func hasFixedFrontFacing(_ isFt2: Bool) -> Bool {
        isFt2 && (raceId == 23 || raceId == 73)
    }

    public func isAllySide() -> Bool { isPlayerControlled() || isNpcAlly() }

    public func isEnemy() -> Bool {
        if !isActive() || team == 0 || team == 1 || team == 7 || isFt1Scenery() { return false }
        if let c = customApdName, !c.isEmpty { return false }
        return true
    }

    public func isFt1Scenery() -> Bool {
        !ft2Unit && (raceId == 68 || raceId == 69 || raceId == 70)
    }

    public func isBossOrNamed(_ gd: GameData?) -> Bool {
        if !isEnemy() { return false }
        if gd == nil || gd!.version != .ft2 {
            return !(unitId == 10 || unitId == 1000)
        }
        return unitId != 8
    }

    public func isSameSide(_ other: Unit?) -> Bool {
        guard let o = other, isActive(), o.isActive() else { return false }
        if isAllySide() { return o.isAllySide() }
        if isEnemy() { return o.isEnemy() }
        return false
    }

    public func isHostileTo(_ other: Unit?) -> Bool {
        guard let o = other, isActive(), o.isActive() else { return false }
        return (isAllySide() && o.isEnemy()) || (isEnemy() && o.isAllySide())
    }

    public func isImmobileStatus() -> Bool {
        status == 1 || status == 3 || status == 4 || status == 5 || status == 8
    }

    /// Android v1.0.33: true when the player cannot control this unit on the player turn
    /// (incapacitated or charmed/매료 status 7).
    public func isPlayerUncontrollableStatus() -> Bool {
        isImmobileStatus() || status == Unit.STATUS_CONFUSE
    }

    /// Android v1.0.31: when a living player unit is cured from an incapacitating status
    /// (sleep/paralyze/petrify/freeze), restore its turn flags immediately — even across save/load
    /// where the transient `turnHeldByStatus` was lost. Boundary (Android `Unit.onStatusCured`):
    /// a unit that already spent only one of move/action this turn (e.g. acted in place, so
    /// canMove is still true) and was not held by status gets no extra turn; only a unit with
    /// both flags spent (indistinguishable from status-held after a load) or `turnHeldByStatus`
    /// set is restored. Non-player, dead, or still-immobile units are never restored.
    public func onStatusCured(_ wasHeld: Bool) {
        if wasHeld && status != Unit.STATUS_DEAD && !isPlayerUncontrollableStatus() {
            if isPlayerControlled() && isAlive() && ((!canMove && !canAct) || turnHeldByStatus) {
                canMove = true
                canAct = true
            }
            turnHeldByStatus = false
            if !isWalking {
                activeAnimName = "STAND"
                animLoop = true
            }
        }
    }

    /// Android v1.0.51 `Unit.reviveToBattle`: revives a knocked-out unit cleanly back into battle
    /// (Resurrection #41/#69, Sacrifice #64, 각성제/깨어나는 약/보드카/브랜디/엘릭서/에리쿠사).
    /// Restores standing pose and both turn flags for player heroes so a revived ally does not
    /// wake up in a turn-ended state.
    public func reviveToBattle(_ newHp: Int) {
        status = Unit.STATUS_NORMAL
        visible = true
        curHp = max(1, min(maxHp, newHp))
        dyingStartMs = 0
        dyingUntilMs = 0
        hitFlashUntilMs = 0
        spriteAlpha = 1
        activeAnimName = "STAND"
        animLoop = true
        if isPlayerControlled() {
            canMove = true
            canAct = true
            turnHeldByStatus = false
        }
    }

    public func isIncapacitatedForDefeat(_ includeCharm: Bool) -> Bool {
        isImmobileStatus() || (includeCharm && status == 9)
    }

    public func getDisplayName(_ gd: GameData) -> String {
        // Android v1.0.31 (FT.EXE 0x42ad13 / FT2.EXE 0x41d1b0): a named unit (unitId != the generic-enemy id,
        // FT1 10 / FT2 8) below 30 shows its character name regardless of team — e.g. FT1 건트 (15, enemy team)
        // instead of his race name 타이탄, FT2 사라 (4). Generic monsters keep the race name.
        let genericId = gd.version == .ft2 ? 8 : 10
        if unitId >= 1 && unitId < 30 && unitId != genericId {
            let n = gd.getCharName(unitId)
            if !n.hasPrefix("유닛 #") { return n }
        }
        if let race = gd.getRace(raceId), !race.name.isEmpty { return race.name }
        return "유닛 #\(unitId)"
    }

    /// Android `Unit.getStatusText` (unchanged in v1.0.49, but iOS had drifted): status codes in
    /// both FT.EXE & FT2.EXE are 4=석화, 5=냉동, 7=매료, 8=마비 — the constant names
    /// (STATUS_PARALYZE/PETRIFY/CONFUSE/FREEZE) do not match the displayed names.
    public func getStatusText() -> String {
        switch status {
        case 0: return "정상"
        case 1: return "기절"
        case 2: return "독"
        case 3: return "잠"
        case 4: return "석화"
        case 5: return "냉동"
        case 6: return "침묵"
        case 7: return "매료"
        case 8: return "마비"
        case 9: return ft2Unit ? "불가시" : "상태9"
        case 10: return ft2Unit ? "준민" : "상태10"
        case 11: return "비행"
        default: return "상태\(status)"
        }
    }

    // MARK: - effective stats

    public func getEffAtk(_ gd: GameData) -> Int {
        max(1, baseAtk + buffAtk + itemStat(gd, equipWeapon, 0) + itemStat(gd, equipAcc1, 0) + itemStat(gd, equipAcc2, 0))
    }

    public func getEffDef(_ gd: GameData) -> Int {
        max(0, baseDef + buffDef + itemStat(gd, equipArmor, 1) + itemStat(gd, equipAcc1, 1) + itemStat(gd, equipAcc2, 1))
    }

    public func getEffInt(_ gd: GameData) -> Int {
        max(1, baseInt + buffInt + itemStat(gd, equipWeapon, 2) + itemStat(gd, equipArmor, 2)
            + itemStat(gd, equipAcc1, 2) + itemStat(gd, equipAcc2, 2))
    }

    public func getEffMdef(_ gd: GameData) -> Int {
        max(0, baseMdef + buffMdef + itemStat(gd, equipWeapon, 3) + itemStat(gd, equipArmor, 3)
            + itemStat(gd, equipAcc1, 3) + itemStat(gd, equipAcc2, 3))
    }

    public func getEffAgi(_ gd: GameData) -> Int {
        max(1, baseAgi + buffAgi + itemStat(gd, equipWeapon, 4) + itemStat(gd, equipArmor, 4)
            + itemStat(gd, equipAcc1, 4) + itemStat(gd, equipAcc2, 4))
    }

    public func getEffElem(_ gd: GameData, _ kind: Int) -> Int {
        var raceVal = 0
        if let race = gd.getRace(raceId) {
            raceVal = kind == 0 ? race.elemFireWater : (kind == 1 ? race.elemWindEarth : race.elemLightDark)
        }
        let buff = kind == 0 ? buffElemFW : (kind == 1 ? buffElemWE : buffElemLD)
        return raceVal + buff + itemElem(gd, equipWeapon, kind) + itemElem(gd, equipArmor, kind)
            + itemElem(gd, equipAcc1, kind) + itemElem(gd, equipAcc2, kind)
    }

    public func getAttackMinRange(_ gd: GameData) -> Int {
        guard let item = gd.getItem(equipWeapon), item.minRange > 0 else { return 1 }
        return item.minRange
    }

    public func getAttackMaxRange(_ gd: GameData) -> Int {
        guard let item = gd.getItem(equipWeapon), item.maxRange > 0 else { return 1 }
        return item.maxRange
    }

    public func getMovePoints(_ gd: GameData) -> Int { 30 }

    public func isFlying(_ gd: GameData) -> Bool {
        if status == 11 { return true }
        return gd.getRace(raceId)?.isFlying() ?? false
    }

    /// Android v1.0.31 (FT.EXE 0x42bca5): FT1 Lian before promotion (raceId == 12, 소녀) cannot
    /// learn spells by level yet. Enemies/NPCs never learn by level either.
    public func canLearnLevelMagics(_ gd: GameData) -> Bool {
        if !isPlayerControlled() { return false }
        if gd.version != .ft2 && raceId == 12 { return false }
        return true
    }

    /// Android v1.0.31: populate a player hero's magics[] slots from MAGIC.DAT learnLevel/learnMask
    /// (FT.EXE 0x42bc9c / FT2.EXE 0x41dcf5). Never copies RACE.DAT defaultMagics — those are
    /// enemy/Doppelganger AI slots (e.g. FT2 Karin's Lv.12 Explosion showing up at Lv.2).
    public func syncPlayerLearnedMagics(_ gd: GameData, _ clearExisting: Bool) {
        if !isPlayerControlled() { return }
        if clearExisting { magics = [Int](repeating: 0, count: magics.count) }
        if !canLearnLevelMagics(gd) { return }
        for m in gd.magics where m.canUnitLearn(unitId, level) {
            var already = false
            var freeSlot = -1
            for i in 0..<magics.count {
                if magics[i] == m.id { already = true; break }
                if magics[i] == 0 && freeSlot < 0 { freeSlot = i }
            }
            if !already && freeSlot >= 0 { magics[freeSlot] = m.id }
        }
    }

    /// Android v1.0.31 `GameEngine.loadGame`: strip premature RACE.DAT defaultMagics leaked into
    /// slots 0..3 by pre-v1.0.31 saves (e.g. FT2 Lv.2 Karin holding Lv.12 Explosion), while
    /// keeping explicit imported slots (e.g. slot 9) and defaults already learnable at this level.
    public func stripPrematureDefaultMagics(_ gd: GameData) {
        guard let race = gd.getRace(raceId) else { return }
        var k = 0
        while k < 4 && k < race.defaultMagics.count && k < magics.count {
            let mid = magics[k]
            if mid > 0 && mid == race.defaultMagics[k],
               let md = gd.getMagic(mid),
               md.canUnitLearn(unitId, 99) && level < md.learnLevel {
                magics[k] = 0
            }
            k += 1
        }
    }

    public func getKnownMagics(_ gd: GameData) -> [GameData.MagicDef] {
        var list: [GameData.MagicDef] = []
        func contains(_ m: GameData.MagicDef) -> Bool { list.contains { $0 === m } }
        for id in magics {
            let m: GameData.MagicDef? = id > 0 ? gd.getMagic(id) : nil
            if let m = m, !m.name.isEmpty, m.name != "결번", !contains(m) { list.append(m) }
        }
        if canLearnLevelMagics(gd) {
            for m in gd.magics where m.canUnitLearn(unitId, level) && !contains(m) {
                list.append(m)
            }
        }
        return list
    }

    public func addToBag(_ itemId: Int) -> Bool {
        for i in 0..<bag.count where bag[i] == 0 {
            bag[i] = itemId
            return true
        }
        return false
    }

    private func itemStat(_ gd: GameData, _ id: Int, _ stat: Int) -> Int {
        guard id > 0, let item = gd.getItem(id) else { return 0 }
        switch stat {
        case 0: return item.atkBonus
        case 1: return item.defBonus
        case 2: return item.intBonus
        case 3: return item.mdefBonus
        case 4: return item.agiBonus
        default: return 0
        }
    }

    private func itemElem(_ gd: GameData, _ id: Int, _ kind: Int) -> Int {
        guard id > 0, let item = gd.getItem(id) else { return 0 }
        if kind == 0 { return item.elemFireWater }
        return kind == 1 ? item.elemWindEarth : item.elemLightDark
    }

    public func getSpriteAssetName() -> String {
        if let c = customApdName, !c.isEmpty { return c }
        return String(format: "char_%02ld", raceId) + String(spriteSuffix)
    }
}
