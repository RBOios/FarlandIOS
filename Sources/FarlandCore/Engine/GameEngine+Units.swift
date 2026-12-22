// GameEngine drop 2 (step 4c-3): map loading, stage unit placement, unit lookup, walking, party inventory,
// battle start / stage completion. Port of the matching members of GameEngine (APK v1.0.57).
//
// jadx traps resolved against smali:
//  * loadStageUnits: loop conditions and the party-slot search were printed inverted; the structure below follows the smali.
//  * startScriptWalk: characters other than s/n/e/w add NOTHING to the walk queue (jadx put the add() after the whole chain).
// Not ported here (needs the battle drop): onEventFinished (hasLivingAllies / checkBattleEndConditions /
// offerCompletedPlayerTurn / tryTriggerStageEvent) stays a stub in GameEnginePending.swift.

import Foundation

extension GameEngine {
    // MARK: - map / stage placement

    public func loadMap(_ id: Int) {
        guard let vfs = vfs, let map = Fm2Map.load(vfs, id) else { return }
        if ft2MapPaletteDimmed || isFt2() { resetPaletteTint(50.0) }   // Android v1.0.16: also on every FT2 map load (lamp-scene dimming never lingers)
        ft1EventPaletteDimmed = false
        popups.removeAll()
        clearBattleEffect()
        currentMap = map
        enemyRange = nil
        cursorX = map.gridSize / 2
        cursorY = map.gridSize / 2
        centerCameraOnTile(cursorX, cursorY)
    }

    /// Android v1.0.47: FT1 chapter 2's T.T. holds position until event variable 'a' advances.
    func holdsPosition(_ u: Unit) -> Bool {
        !isFt2() && currentStage == 2 && u.unitId == 9 && eventVm.vars[0] == 0
    }

    /// Android v1.0.47: while the ally waits, hovering an enemy shows its move (blue) and
    /// basic-attack-after-moving (red) range. Magic, specials and unspawned enemies are excluded.
    public func hoveredEnemyRange() -> EnemyRange? {
        guard state == .battlePlayer, battleSub == .idle, let map = currentMap, let data = data,
              (ui?.isNoOverlay ?? true), map.inBounds(cursorX, cursorY),
              let u = findUnitAt(cursorX, cursorY), u.isEnemy(), !u.isImmobileStatus(),
              !(isFt2() && u.status == 9) else { return nil }
        if enemyRange == nil { enemyRange = EnemyRange() }
        return enemyRange!.update(map, data, u, units, holdsPosition(u))
    }

    func hiddenPlacementStatus() -> Int { isFt2() ? 9 : 10 }

    func initUnitStatsFromRace(_ unit: Unit) {
        let race = data!.getRace(unit.raceId)
        let level = max(1, unit.level)
        if let race = race {
            let i = level - 1
            unit.maxHp = max(10, min(999, race.baseHp + (max(1, race.growHp) * i)))
            unit.maxMp = max(0, min(999, race.baseMp + (max(0, race.growMp) * i)))
            unit.baseAtk = max(1, min(999, race.baseAtk + (max(0, race.growAtk) * i)))
            unit.baseDef = max(0, min(999, race.baseDef + (max(0, race.growDef) * i)))
            unit.baseInt = max(1, min(999, race.baseInt + (max(0, race.growInt) * i)))
            unit.baseMdef = max(0, min(999, race.baseMdef + (max(0, race.growMdef) * i)))
            unit.baseAgi = max(1, min(999, race.baseAgi + (i * max(0, race.growAgi))))
            // Android v1.0.31 (FT2.EXE 0x41df1e / FT.EXE 0x42bc9c): RACE.DAT defaultMagics are for
            // enemies/NPCs (and the Doppelganger, see copyDoppelgangerStats). Player heroes learn
            // strictly by level from MAGIC.DAT — never FT2 Karin's Lv.12 Explosion at Lv.2.
            // (Party records reach here with team still 0, enemy records with their team set.)
            if unit.isPlayerControlled() {
                unit.syncPlayerLearnedMagics(data!, true)
            } else {
                var k = 0
                while k < 4 && k < race.defaultMagics.count {
                    unit.magics[k] = race.defaultMagics[k]
                    k += 1
                }
            }
        } else {
            unit.maxHp = level * 5 + 35
            unit.maxMp = level * 2 + 10
            unit.baseAtk = level * 2 + 12
            unit.baseDef = level + 8
            unit.baseInt = level + 10
            unit.baseMdef = level + 8
            unit.baseAgi = level + 10
        }
        unit.curHp = unit.maxHp
        unit.curMp = unit.maxMp
        // Android v1.0.5: cumulative EXP lives in [(level-1)*100 ..< level*100); a Lv.5 joiner must start at 400/500, never 0/500.
        let minExp = (level - 1) * 100
        if unit.exp < minExp { unit.exp = minExp }
    }

    /// STAGEnnn.DAT: 28-byte records (u16 id, u16 race, u16 level, u16 dir, s32 x, s32 y, u16 state,
    /// u16 team, u16 weapon, u16 armor, u16 bag0, u16 bag1). Party members (team 0, id 1...9) are matched to the
    /// persistent party slots 0..9; everything else is appended to slots 10..49.
    public func loadStageUnits(_ stage: Int) {
        guard let vfs = vfs, data != nil else { return }
        var bytes = vfs.readDecompressed(String(format: "data/stage%03d.dat", stage))
        if bytes == nil { bytes = vfs.readDecompressed(String(format: "data/stage%02d.dat", stage)) }
        guard let rec = bytes, rec.count >= 28 else { return }
        clearNonPartyUnits()
        for i in 0..<10 where units[i]!.isActive() { units[i]!.visible = false }

        let count = rec.count / 28
        var nextSlot = 10
        for n in 0..<count {
            let o = n * 28
            let unitId = Bytes.u16(rec, o + 0)
            if unitId == 0 { continue }
            let raceId = Bytes.u16(rec, o + 2)
            let level = max(1, Bytes.u16(rec, o + 4))
            let dir = Bytes.u16(rec, o + 6) & 3
            let x = Bytes.s32(rec, o + 8)
            let y = Bytes.s32(rec, o + 12)
            let state = Bytes.u16(rec, o + 16)
            let team = Bytes.u16(rec, o + 18)
            let weapon = Bytes.u16(rec, o + 20)
            let armor = Bytes.u16(rec, o + 22)
            let bag0 = Bytes.u16(rec, o + 24)
            let bag1 = Bytes.u16(rec, o + 26)

            if team == 0 && unitId >= 1 && unitId <= 9 {
                // 1) a slot that already holds this party member
                var idx = -1
                for i in 0..<10 where units[i]!.isActive() && units[i]!.unitId == unitId { idx = i; break }
                if idx < 0 {
                    // 2) the member's home slot if free, else the first free party slot, else the home slot anyway
                    let home = unitId - 1
                    var found = units[home]!.isActive() ? -1 : home
                    if found < 0 {
                        for i in 0..<10 where !units[i]!.isActive() { found = i; break }
                    }
                    idx = found >= 0 ? found : home
                }
                var u = units[idx]!
                if !u.isActive() || u.maxHp <= 0 {
                    u = Unit()
                    u.ft2Unit = isFt2()
                    u.slotIndex = idx
                    units[idx] = u
                    u.unitId = unitId
                    u.raceId = raceId
                    u.level = level
                    u.equipWeapon = weapon
                    u.equipArmor = armor
                    if isFt2() && weapon == 0 && armor == 0 {
                        if unitId == 1 { u.equipWeapon = 30; u.equipArmor = 112 }
                        else if unitId == 2 { u.equipWeapon = 10; u.equipArmor = 81 }
                    }
                    u.bag[0] = bag0
                    u.bag[1] = bag1
                    initUnitStatsFromRace(u)
                } else {
                    // Existing party hero keeps level/stats/equip; update race if promoted.
                    if raceId > 0 { u.raceId = raceId }
                    // Android v1.0.38: promotion (race change) must fill the learned-magic slots too.
                    if let gd = data { u.syncPlayerLearnedMagics(gd, false) }
                }
                u.dir = dir
                u.mapX = x
                u.mapY = y
                u.team = 0
                u.status = state == 1 ? 1 : 0
                if u.status == 0 && u.curHp <= 0 { u.curHp = max(1, u.maxHp) }
                let minExp = (max(1, u.level) - 1) * 100
                if u.exp < minExp { u.exp = minExp }
                u.canMove = true
                u.canAct = true
                // Android v1.0.31: FT2 uses status 9 (불가시) the same way as FT1 hidden placement: every such hero
                // record sits at (0,0), e.g. Karin and Alice in STAGE026 while Al duels Sara. Forcing them visible
                // left two off-map heroes selected and unacted, so the duel stalled on Karin.
                let absent = state == hiddenPlacementStatus()
                u.visible = !absent
                if absent && isFt2() {
                    u.canMove = false
                    u.canAct = false
                }
                u.customApdName = nil
                u.activeAnimName = "SET"
                u.animLoop = true
            } else {
                if nextSlot >= 50 { continue }
                let u = Unit()
                u.ft2Unit = isFt2()
                u.slotIndex = nextSlot
                units[nextSlot] = u
                nextSlot += 1
                u.unitId = unitId
                u.raceId = raceId
                u.level = level
                u.dir = dir
                u.mapX = x
                u.mapY = y
                let hidden = state == hiddenPlacementStatus()
                u.status = hidden ? 0 : state
                u.hiddenUntilFound = hidden && team == 7
                u.team = team
                u.equipWeapon = weapon
                u.equipArmor = armor
                u.bag[0] = bag0
                u.bag[1] = bag1
                initUnitStatsFromRace(u)
                u.visible = !u.hiddenUntilFound
                u.canMove = true
                u.canAct = true
                u.activeAnimName = "SET"
                u.animLoop = true
                // A unit placed already fallen stays undrawn until a script poses it (Android has no placement
                // latch): FT1 건트 is brought back by EVENT09 'complete' SUB 21, not by his stage-10 record.
            }
        }
    }

    // MARK: - unit slots and lookup

    public func clearNonPartyUnits() {
        for i in 10..<50 {
            let u = Unit()
            u.slotIndex = i
            units[i] = u
        }
    }

    public func clearAllUnits() {
        for i in 0..<50 {
            let u = Unit()
            u.slotIndex = i
            units[i] = u
        }
    }

    public func removeUnitById(_ id: Int) {
        for i in 0..<50 {
            if let u = units[i], u.unitId == id {
                if i < 10 {
                    u.visible = false
                } else {
                    let fresh = Unit()
                    fresh.slotIndex = i
                    units[i] = fresh
                }
                return
            }
        }
    }

    public func findUnitById(_ id: Int) -> Unit? {
        var hiddenMatch: Unit? = nil
        for u in units {
            if let u = u, u.isActive(), u.unitId == id {
                if u.visible { return u }
                if hiddenMatch == nil { hiddenMatch = u }
            }
        }
        return hiddenMatch
    }

    /// Android v1.0.5: a KO'd ally standing on (x, y) that a revive item (specialMagicId == 69) may target.
    public func findRevivableAllyAt(_ user: Unit?, _ x: Int, _ y: Int) -> Unit? {
        guard let user = user else { return nil }
        for u in units {
            guard let u = u, u.isActive(), u.visible, !u.isAlive() else { continue }
            if u.team == 7 || u.isFt1Scenery() { continue }
            if user.isSameSide(u) && u.mapX == x && u.mapY == y { return u }
        }
        return nil
    }

    public func findUnitAt(_ x: Int, _ y: Int) -> Unit? {
        var fallback: Unit? = nil
        for u in units {
            if let u = u, u.visible, u.isAlive(), u.mapX == x, u.mapY == y {
                if u.team != 7 && !u.isFt1Scenery() { return u }
                if fallback == nil { fallback = u }
            }
        }
        return fallback
    }

    public func findAnyUnitOrObjectAt(_ x: Int, _ y: Int) -> Unit? {
        if let u = findUnitAt(x, y) { return u }
        for u in units {
            if let u = u, u.isActive(), u.visible, u.mapX == x, u.mapY == y,
               u.isAlive() || u.team == 7 || u.team == 0 || u.customApdName != nil {
                return u
            }
        }
        return nil
    }

    public func spawnEventProp(_ id: Int, _ apd: String?, _ x: Int, _ y: Int) {
        var prop = findUnitById(id)
        if prop == nil {
            var slot = -1
            for i in 10..<50 where !units[i]!.isActive() { slot = i; break }
            if slot < 0 { slot = 49 }
            let u = Unit()
            u.slotIndex = slot
            units[slot] = u
            u.unitId = id
            u.team = 7
            u.maxHp = 10
            u.curHp = 10
            prop = u
        }
        let p = prop!
        p.mapX = x
        p.mapY = y
        p.scriptedScreenPosition = nil
        p.eventSweatEndMs = -1
        p.eventSweatStartMs = -1
        p.customApdName = apd
        p.visible = false
        p.activeAnimName = ""
        p.animLoop = false
        p.animStartMs = JavaMath.currentTimeMillis()
    }

    public func hasLivingEnemies() -> Bool {
        for i in 10..<50 {
            if let u = units[i], u.isActive(), u.visible, u.isEnemy(), u.isAlive(), (!isFt2() || u.status != 9) {
                return true
            }
        }
        return false
    }

    public func hasLivingAllies() -> Bool {
        for i in 0..<10 {
            if let u = units[i], u.isActive(), u.visible, !u.isIncapacitatedForDefeat(isFt2()) { return true }
        }
        return false
    }

    public func focusFirstActiveAlly() {
        var fallback: Unit? = nil
        for i in 0..<10 {
            if let u = units[i], u.isPlayerControlled(), u.visible, u.isAlive() {
                if !u.isPlayerUncontrollableStatus() {
                    cursorX = u.mapX
                    cursorY = u.mapY
                    centerCameraOnTile(cursorX, cursorY)
                    return
                }
                if fallback == nil { fallback = u }
            }
        }
        if let fallback = fallback {
            cursorX = fallback.mapX
            cursorY = fallback.mapY
            centerCameraOnTile(cursorX, cursorY)
        }
    }

    public func countUnactedAllies() -> Int {
        var n = 0
        for i in 0..<10 {
            if let u = units[i], u.isPlayerControlled(), u.visible, u.isAlive(), !u.isPlayerUncontrollableStatus(), (u.canMove || u.canAct) {
                n += 1
            }
        }
        return n
    }

    // MARK: - walking

    public func startScriptWalk(_ unit: Unit, _ anim: String?, _ path: String, _ nowMs: Int64) {
        unit.scriptedScreenPosition = nil
        unit.walkQueue.removeAll()
        unit.battleRun = false
        var x = unit.mapX
        var y = unit.mapY
        for c in path {
            switch c {
            case "s": y += 1
            case "n": y -= 1
            case "e": x += 1
            case "w": x -= 1
            default: continue          // smali: unknown characters are skipped without queuing a step
            }
            // Android v1.0.43 (EVENT03 / VOICE03): the last south step would put the guard (99) on Palm
            // in Abi's office (map 92); stop the walk at (13, 22) instead of stepping to (13, 23).
            if !isFt2() && currentStage == 3 && currentMap?.mapId == 92
                && unit.unitId == 99 && x == 13 && y == 23 && c == "s" { break }
            unit.walkQueue.append([x, y])
        }
        if !unit.walkQueue.isEmpty {
            var name = anim
            if name == nil || name!.isEmpty { name = "WALK" }
            // Android v1.0.36: FT2 scripted walks such as Karin's "dragged" clip exist only on the
            // char_XXv sheet. Staying on char_XXa made the arrival fallback pick STAND, whose large
            // battle staff protruded through Al's bedroom wall. Switch before the walk starts.
            if isFt2(), let clip = anim, !clip.isEmpty,
               (unit.customApdName == nil || unit.customApdName!.isEmpty),
               unit.spriteSuffix != "v" {
                let current = getSpriteCached(unit.getSpriteAssetName())
                if current == nil || !current!.hasExactOrPrefixedAnim(clip) {
                    let vSheet = getSpriteCached(String(format: "char_%02ldv", unit.raceId))
                    if let vSheet = vSheet, vSheet.hasExactOrPrefixedAnim(clip) {
                        unit.spriteSuffix = "v"
                    }
                }
            }
            unit.activeAnimName = name!
            unit.animLoop = true
            unit.animStartMs = nowMs
            beginNextWalkStep(unit)
        }
    }

    func startPathWalk(_ unit: Unit, _ path: [[Int]]?, _ nowMs: Int64) {
        unit.walkQueue.removeAll()
        if let path = path, path.count > 1 {
            for i in 1..<path.count { unit.walkQueue.append(path[i]) }
            unit.activeAnimName = "RUN"
            unit.battleRun = true
            unit.animLoop = true
            unit.animStartMs = nowMs
            if isFt1FlyerRace(unit) {
                // FT.EXE 0x449a6a: flying race -> JUMP1, JUMP2 (rise 0x30 px), RUN at that height, DOWN2 (descend), DOWN1.
                unit.flightPhase = 1
                unit.flightLift = 0
                unit.flightElapsedMs = 0
                unit.activeAnimName = "JUMP1"
                unit.animLoop = false
            }
            beginNextWalkStep(unit)
        }
    }

    static let ft1FlightLiftPx: Float = 48

    func isFt1FlyerRace(_ u: Unit) -> Bool {
        if isFt2() { return false }
        return data?.getRace(u.raceId)?.isFlying() ?? false
    }

    private func flightClipMs(_ u: Unit, _ clip: String, _ fallback: Int) -> Int {
        if let a = getSpriteForUnit(u, clip)?.findAnim(clip, u.dir), a.totalDurationMs > 0 { return a.totalDurationMs }
        return fallback
    }

    private func setFlightPhase(_ u: Unit, _ phase: Int, _ clip: String, _ nowMs: Int64) {
        u.flightPhase = phase
        u.flightElapsedMs = 0
        u.animStartMs = nowMs
        u.animLoop = clip == "RUN"
        let has = getSpriteForUnit(u, clip)?.findAnim(clip, u.dir) != nil
        u.activeAnimName = has ? clip : "RUN"
    }

    /// Advances takeoff/landing; returns true while the unit must stay on its tile.
    func updateFlight(_ u: Unit, _ stepMs: Float, _ nowMs: Int64) -> Bool {
        switch u.flightPhase {
        case 1:
            u.flightElapsedMs += stepMs
            if Int(u.flightElapsedMs) >= flightClipMs(u, "JUMP1", 50) { setFlightPhase(u, 2, "JUMP2", nowMs) }
            return true
        case 2:
            u.flightElapsedMs += stepMs
            let dur = flightClipMs(u, "JUMP2", 300)
            u.flightLift = Self.ft1FlightLiftPx * min(1, u.flightElapsedMs / Float(dur))
            if Int(u.flightElapsedMs) >= dur {
                u.flightLift = Self.ft1FlightLiftPx
                setFlightPhase(u, 3, "RUN", nowMs)
            }
            return true
        case 4:
            u.flightElapsedMs += stepMs
            let dur = flightClipMs(u, "DOWN2", 300)
            u.flightLift = Self.ft1FlightLiftPx * max(0, 1 - u.flightElapsedMs / Float(dur))
            if Int(u.flightElapsedMs) >= dur {
                u.flightLift = 0
                setFlightPhase(u, 5, "DOWN1", nowMs)
            }
            return true
        case 5:
            u.flightElapsedMs += stepMs
            if Int(u.flightElapsedMs) >= flightClipMs(u, "DOWN1", 100) {
                u.flightPhase = 0
                u.flightLift = 0
                u.isWalking = false
                u.battleRun = false
                u.walkProgress = 0
                u.activeAnimName = "STAND"
                u.animLoop = true
                u.animStartMs = nowMs
            }
            return true
        default:
            return false
        }
    }

    /// Android v1.0.12: time of one battle movement tile — half of the merged RUN1+RUN2 stride (or one RUN1 clip), else 200 ms.
    func battleStepMs(_ u: Unit) -> Int {
        guard let sprite = getSpriteForUnit(u), let clip = sprite.findAnim("RUN", u.dir) else { return 200 }
        let name = clip.name.uppercased()
        let ms: Int
        if name.hasSuffix("RUN_FULL") { ms = clip.totalDurationMs / 2 }
        else if name.hasSuffix("RUN1") || name.hasSuffix("RUN2") { ms = clip.totalDurationMs }
        else { ms = 200 }
        return max(60, min(400, ms))
    }

    /// Battle runs play their clip at game speed, so footsteps stay on their tiles under fast-forward.
    /// Android v1.0.16: FT2 battle runs are faster than FT1's; optional "calm" pace slows them to the FT1 feel (0.625x).
    public func battleRunRate() -> Float { (isFt2() && config.ft2CalmRunPace) ? 0.625 : 1.0 }

    public static func runsAtGameSpeed(_ u: Unit) -> Bool {
        u.isWalking && u.battleRun && (u.activeAnimName == "RUN" || u.flightPhase != 0)
    }

    func beginNextWalkStep(_ unit: Unit) {
        if unit.walkQueue.isEmpty && unit.flightPhase == 3 {
            // Arrived: land on the destination tile before standing.
            unit.walkFromX = unit.mapX
            unit.walkFromY = unit.mapY
            unit.walkProgress = 0
            setFlightPhase(unit, 4, "DOWN2", lastUpdateNowMs)
            return
        }
        if unit.walkQueue.isEmpty {
            unit.flightPhase = 0
            unit.flightLift = 0
            unit.isWalking = false
            unit.battleRun = false
            unit.walkProgress = 0
            unit.activeAnimName = unit.spriteSuffix == "v" ? "SET" : "STAND"
            unit.animLoop = true
            revertWalkSheetToStand(unit)
            return
        }
        let step = unit.walkQueue.removeFirst()
        unit.walkFromX = unit.mapX
        unit.walkFromY = unit.mapY
        unit.dir = Pathfinder.calcDirection(unit.mapX, unit.mapY, step[0], step[1])
        unit.mapX = step[0]
        unit.mapY = step[1]
        unit.walkProgress = 0
        unit.isWalking = true
    }

    public func finishUnitWalkImmediately(_ unit: Unit?) {
        guard let unit = unit else { return }
        if !unit.walkQueue.isEmpty {
            let n = unit.walkQueue.count
            let prev = n >= 2 ? unit.walkQueue[n - 2] : [unit.mapX, unit.mapY]
            let last = unit.walkQueue[n - 1]
            if prev[0] != last[0] || prev[1] != last[1] {
                unit.dir = Pathfinder.calcDirection(prev[0], prev[1], last[0], last[1])
            }
            unit.mapX = last[0]
            unit.mapY = last[1]
            unit.walkQueue.removeAll()
        }
        unit.isWalking = false
        unit.battleRun = false
        unit.walkProgress = 0
        unit.flightPhase = 0
        unit.flightLift = 0
        unit.activeAnimName = unit.spriteSuffix == "v" ? "SET" : "STAND"
        unit.animLoop = true
        revertWalkSheetToStand(unit)
    }

    /// Android v1.0.31: when a unit finishes walking while still pointing at a combat/walk sheet (stage 10
    /// soldier's char_21b, which has no STAND/SET and falls back to looping B.ATTACK1 — spear swing
    /// battle11.wav through the King York dialogue), switch back to its 'a' sheet.
    func revertWalkSheetToStand(_ unit: Unit) {
        if let custom = unit.customApdName, !custom.isEmpty {
            let low = custom.lowercased()
            if GameEngine.isCharSheetName(low), !low.hasSuffix("a") {
                let cur = getSpriteCached(low)
                if cur == nil || (!cur!.hasExactOrPrefixedAnim("STAND") && !cur!.hasExactOrPrefixedAnim("SET")) {
                    let baseA = String(low.dropLast()) + "a"
                    if getSpriteCached(baseA) != nil {
                        unit.customApdName = baseA == String(format: "char_%02lda", unit.raceId) ? nil : baseA
                        unit.spriteSuffix = "a"
                    }
                }
            }
        } else if unit.spriteSuffix != "a" {
            let cur = getSpriteCached(unit.getSpriteAssetName())
            if cur == nil || (!cur!.hasExactOrPrefixedAnim("STAND") && !cur!.hasExactOrPrefixedAnim("SET")) {
                unit.spriteSuffix = "a"
            }
        }
    }

    // MARK: - party

    public func promoteFt1Hero(_ id: Int, _ raceId: Int, _ levels: Int) {
        guard let u = findUnitById(id), let data = data else { return }
        u.raceId = raceId
        for _ in 0..<max(0, levels) {
            _ = combat.awardExpAndLevelUp(data, u, max(100, u.level * 100 - u.exp))
        }
    }

    public func copyDoppelgangerStats(_ a: Unit?, _ b: Unit?) {
        guard let src = a, let dst = b, src.team == 0 else { return }
        dst.raceId = src.raceId
        dst.status = src.status
        dst.dir = Pathfinder.calcDirection(dst.mapX, dst.mapY, src.mapX, src.mapY)
        dst.maxHp = src.maxHp
        dst.curHp = min(dst.maxHp, dst.curHp)
        dst.maxMp = src.maxMp
        dst.curMp = src.maxMp / 2
        dst.baseAtk = src.baseAtk
        dst.baseDef = src.baseDef
        dst.baseInt = src.baseInt
        dst.baseMdef = src.baseMdef
        dst.baseAgi = src.baseAgi
        if let race = data?.getRace(dst.raceId) {
            var i = 0
            while i < 4 && i < race.defaultMagics.count {
                dst.magics[i] = race.defaultMagics[i]
                i += 1
            }
        }
    }

    public func refreshAllUnitsForTurn() {
        for u in units {
            // Android v1.0.30: event props (effect APDs like FT1 EVENT06's BURST.APD uid 4000, T.T.'s CHAR_16G
            // shadows) take no turns. Resetting them to a looping SET replayed Karin's flame burst forever.
            if let u = u, u.team == Unit.TEAM_OBJECT, u.customApdName != nil { continue }
            if let u = u, u.isActive(), u.isAlive() {
                // Android v1.0.31: a hidden hero (FT2 STAGE026 Karin/Alice, status 9 불가시, while Al duels
                // Sara) stays out of the turn — a turn refresh / OP 0x23 must not revive canMove/canAct,
                // or the duel stalls waiting for an off-map hero. Skips the SET reset too, as Android does.
                if !u.visible && u.isPlayerControlled() {
                    u.canMove = false
                    u.canAct = false
                    u.turnHeldByStatus = false
                    continue
                }
                let held = u.isPlayerControlled() ? u.isPlayerUncontrollableStatus() : u.isImmobileStatus()
                u.canMove = !held
                u.canAct = !held
                u.turnHeldByStatus = held && u.isPlayerControlled()
                u.dashSteps = 0
                u.dashDir = -1
                u.activeAnimName = "SET"
                u.animLoop = true
            }
        }
    }

    public func restPartyBetweenStages() {
        for i in 0..<10 {
            if let u = units[i], u.isActive() {
                u.status = 0
                u.curHp = u.maxHp
                u.curMp = u.maxMp
                u.buffAgi = 0
                u.buffMdef = 0
                u.buffInt = 0
                u.buffDef = 0
                u.buffAtk = 0
                u.buffElemLD = 0
                u.buffElemWE = 0
                u.buffElemFW = 0
                u.canMove = true
                u.canAct = true
            }
        }
    }

    public func giveItemToParty(_ itemId: Int, _ count: Int) -> Bool {
        guard let data = data, itemId > 0, count > 0, let item = data.getItem(itemId) else { return false }
        if item.category == 3 {
            let cap = isFt2() ? 9999 : 99
            for i in 0..<80 where bagItemIds[i] == itemId {
                if count > cap - bagItemCounts[i] { return false }
                bagItemCounts[i] += count
                return true
            }
            for i in 0..<80 where bagItemIds[i] == 0 {
                if count > cap { return false }
                bagItemIds[i] = itemId
                bagItemCounts[i] = count
                return true
            }
            return false
        }
        for i in 0..<10 {
            if units[i]!.isPlayerControlled() && units[i]!.addToBag(itemId) { return true }
        }
        return false
    }

    public func giveItemToUnitOrParty(_ unitId: Int, _ itemId: Int) -> Bool {
        guard let data = data, itemId > 0, let item = data.getItem(itemId) else { return false }
        if item.category == 3 { return giveItemToParty(itemId, 1) }
        if let u = findUnitById(unitId), u.addToBag(itemId) { return true }
        return giveItemToParty(itemId, 1)
    }

    public func consumePartyItem(_ itemId: Int, _ count: Int) -> Bool {
        for i in 0..<80 where bagItemIds[i] == itemId && bagItemCounts[i] > 0 {
            bagItemCounts[i] -= count
            if bagItemCounts[i] <= 0 {
                bagItemIds[i] = 0
                bagItemCounts[i] = 0
            }
            return true
        }
        return false
    }

    public func consumePartyBagSlot(_ slot: Int) {
        if slot < 0 || slot >= 80 || bagItemIds[slot] == 0 { return }
        bagItemCounts[slot] -= 1
        if bagItemCounts[slot] <= 0 {
            bagItemIds[slot] = 0
            bagItemCounts[slot] = 0
        }
    }

    public func openShopFromEvent(_ items: [Int]) { ui?.openShop(items) }
    public func openExpDistFromEvent(_ exp: Int) { ui?.openExpDistribution(exp) }

    // MARK: - battle start / stage flow

    public func getClearObjective() -> String {
        if let o = data?.getStageObjective(currentStage) { return o }
        return clearObjective
    }

    public func onEventStartBattle() {
        onEventStartBattle(fullRestore: true)
    }

    public func onEventStartBattle(fullRestore: Bool) {
        clearPendingCombat()
        checkCompletedTurnAfterEvent = false
        triggeredEvents.remove("complete")
        eventVm.stop()
        for i in 0..<50 {
            if let u = units[i], u.isActive() {
                if i >= 10 && (u.team == 7 || u.team == Unit.TEAM_NPC_ALLY) && u.customApdName != nil {
                    let fresh = Unit()
                    fresh.slotIndex = i
                    units[i] = fresh
                } else if u.team != 7 {
                    u.spriteSuffix = "a"
                    u.customApdName = nil
                    u.activeAnimName = "STAND"
                    u.animLoop = true
                    // Android v1.0.34 (FT.EXE 0x419a3d / FT2.EXE 0x40227e OP 0x1D): battle-start restoration
                    // curHp = maxHp, curMp = maxMp / 2, clear non-absent status, buffs, and charged state.
                    if fullRestore {
                        let absentStatus = isFt2() ? Unit.STATUS_CHARM : 10
                        u.curHp = u.maxHp
                        u.curMp = u.maxMp / 2
                        if u.status != absentStatus { u.status = Unit.STATUS_NORMAL }
                        u.buffAtk = 0; u.buffDef = 0; u.buffInt = 0; u.buffMdef = 0; u.buffAgi = 0
                        u.buffElemFW = 0; u.buffElemWE = 0; u.buffElemLD = 0
                        u.charged = 0
                    }
                }
            }
        }
        state = .battlePlayer
        battleSub = .idle
        resetPaletteTint(8.0)
        refreshAllUnitsForTurn()
        focusFirstActiveAlly()
        prewarmBattleSfx()
        if !isFt2() && currentTurn <= 1, let data = data {
            var title = data.getStageTitle(currentStage)
            if let r = title.range(of: ": ") { title = String(title[r.upperBound...]) }
            stageCardTitle = " [\(title)] "
            stageCardHeading = currentStage == 50 ? "Final Stage" : "Stage \(currentStage)  "
            stageCardUntilMs = currentNowMs() + 2500
        }
        playWav("myturn", false)
        if isFt2() && config.originalUi {                     // v1.0.66
            ft2TurnCardText = "턴\(currentTurn)"
            ft2TurnCardUntilMs = currentNowMs() + 3000
        } else {
            showBanner("아군 턴 \(currentTurn) — \(getClearObjective())", 1800)
        }
    }

    public func isFt2TurnCardVisible(_ nowMs: Int64) -> Bool {
        ft2TurnCardUntilMs > nowMs && state == .battlePlayer
    }

    public func isStageCardVisible(_ nowMs: Int64) -> Bool {
        stageCardUntilMs > nowMs && state == .battlePlayer && battleSub == .idle
    }

    public func onStageCompleted() {
        restPartyBetweenStages()
        let next = currentStage + 1
        if let vfs = vfs, vfs.exists(String(format: "data/event%02d.dat", next)) {
            startStage(next, "begin")
        } else if let data = data {
            showStoryOverlay(data.endingText + "\n\n" + data.staffText, "ENDING")
        }
    }
}
