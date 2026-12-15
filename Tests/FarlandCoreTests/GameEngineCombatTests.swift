import XCTest
@testable import FarlandCore

/// Step 4c-6: combat executors and their helpers (no game data needed; the data-dependent strike/cast paths are covered by the real-data tests).
final class GameEngineCombatTests: XCTestCase {
    private func make() -> GameEngine {
        GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
    }
    @discardableResult
    private func put(_ e: GameEngine, _ slot: Int, id: Int, team: Int) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot; u.unitId = id; u.team = team
        u.maxHp = 30; u.curHp = 30; u.maxMp = 8; u.curMp = 8
        e.units[slot] = u
        return u
    }

    func testDeathFadeWithSkippedAnimationUsesTheFixed180msDelay() {
        let e = make()
        let u = put(e, 0, id: 30, team: 2)
        e.startUnitDeathFade(u, 1000, true)
        XCTAssertEqual(u.activeAnimName, "DAMAGE")
        XCTAssertFalse(u.animLoop)
        XCTAssertEqual(u.animStartMs, 1000)
        XCTAssertEqual(u.hitFlashUntilMs, 1220)
        XCTAssertEqual(u.dyingStartMs, 1000)
        XCTAssertEqual(u.dyingUntilMs, 1180)
        e.startUnitDeathFade(nil, 1000, true)               // nil target is a no-op
    }

    func testHealWithNoRecoveryEarnsNoExp() {
        // Android v1.0.31: EXP is missed-driven. applySupportMagic marks a 0-recovery heal (and
        // any other no-effect support cast) missed, so it earns no EXP, as in the original;
        // buffs / successful cures (damage 0, not missed) still earn their support EXP.
        for id in [22, 32, 40] {
            XCTAssertFalse(GameEngine.spellResultEarnsExp(magicId: id, damage: 0, missed: true))
            XCTAssertTrue(GameEngine.spellResultEarnsExp(magicId: id, damage: -12, missed: false))
        }
        XCTAssertTrue(GameEngine.spellResultEarnsExp(magicId: 3, damage: 0, missed: false))   // buffs still earn
        XCTAssertTrue(GameEngine.spellResultEarnsExp(magicId: 13, damage: 0, missed: false))  // successful cure earns
        XCTAssertFalse(GameEngine.spellResultEarnsExp(magicId: 13, damage: 0, missed: true))  // nothing to cure: no EXP
        XCTAssertFalse(GameEngine.spellResultEarnsExp(magicId: 40, damage: -12, missed: true))
    }

    func testOrderMayTargetAlliesButNotCaster() {
        // Android v1.0.31: 오더 (#31) is a both-sides spell (targetSide == 2), so allies are valid
        // targets with no id-31 special case; hostile-only spells (targetSide == 0) still skip them.
        let e = make()
        let caster = put(e, 0, id: 9, team: 0)
        let ally = put(e, 1, id: 1, team: 0)
        let enemy = put(e, 10, id: 30, team: 2)
        let order = GameData.MagicDef(id: 31, name: "오더", shortTag: "", desc: "", learnLevel: 1, mpCost: 1,
                                      elemFW: 0, elemWE: 0, elemLD: 0, minRange: 1, maxRange: 3,
                                      apdName: "", wavName: "", targetSide: 2, aoeType: 3, learnMask: 0)
        XCTAssertTrue(GameEngine.spellEffectTargetFilter(order, caster, ally))
        XCTAssertTrue(GameEngine.spellEffectTargetFilter(order, caster, enemy))
        XCTAssertFalse(GameEngine.spellEffectTargetFilter(order, caster, caster))
        let hostileOnly = GameData.MagicDef(id: 31, name: "오더", shortTag: "", desc: "", learnLevel: 1, mpCost: 1,
                                            elemFW: 0, elemWE: 0, elemLD: 0, minRange: 1, maxRange: 3,
                                            apdName: "", wavName: "", targetSide: 0, aoeType: 0, learnMask: 0)
        XCTAssertFalse(GameEngine.spellEffectTargetFilter(hostileOnly, caster, ally))
        XCTAssertTrue(GameEngine.spellEffectTargetFilter(hostileOnly, caster, enemy))
    }

    func testSpellTargetStateRestoresHpStatusAndRecovery() {
        let e = make()
        let u = put(e, 0, id: 1, team: 0)
        u.curHp = 17; u.status = 2; u.aiState = 9
        let s = GameEngine.SpellTargetState(u)
        u.curHp = 0; u.status = 1; u.aiState = 0
        s.apply()
        XCTAssertEqual(u.curHp, 17)
        XCTAssertEqual(u.status, 2)
        XCTAssertEqual(u.aiState, 9)
    }

    func testSkippedAnimationRunsTheFollowupDirectlyAtTheScheduledTime() {
        let e = make()
        var ran = false
        e.schedulePlayerCombatResults([], 4242, true) { ran = true }
        XCTAssertEqual(e.animResumeAtMs, 4242)
        e.pendingAnimCallback?()
        XCTAssertTrue(ran)
    }

    func testTextPopupsDoNotDelayTheFollowup() {
        let e = make()
        let u = put(e, 0, id: 30, team: 2)
        var ran = false
        e.schedulePlayerCombatResults([CombatEngine.ActionResult(u)], 100, false) { ran = true }
        XCTAssertEqual(e.animResumeAtMs, 100)
        XCTAssertFalse(ran)                                 // not before the resume time
        e.pendingAnimCallback?()                            // no map / no digit sprites -> popup duration 0 -> follow-up runs at once
        XCTAssertTrue(ran)
    }

    func testShowCombatResultsWithoutMapIsZero() {
        let e = make()
        let u = put(e, 0, id: 30, team: 2)
        XCTAssertEqual(e.showCombatResults([CombatEngine.ActionResult(u)]), 0)
        XCTAssertEqual(e.showCombatResults([]), 0)
    }

    func testPartyConsumableNeedsLoadedData() {
        let e = make()
        let u = put(e, 0, id: 1, team: 0)
        XCTAssertNil(e.usePartyConsumable(u, u, 0))
        XCTAssertNil(e.usePartyConsumable(u, nil, 0))
        XCTAssertNil(e.usePartyConsumable(u, u, -1))
        XCTAssertNil(e.useConsumableFromSheet(u, 0))
    }

    func testSheetItemIsOnlyBlockedDuringThePlayerPhase() {
        let e = make()
        let u = put(e, 0, id: 1, team: 0)
        XCTAssertNil(e.sheetItemBlockedReason(nil))
        e.state = .town
        XCTAssertNil(e.sheetItemBlockedReason(u))
    }

    func testUnitOnBattleMapRequiresTheSlotAndVisibility() {
        let e = make()
        let u = put(e, 0, id: 1, team: 0)
        u.visible = true
        XCTAssertTrue(e.isUnitOnBattleMap(u))
        u.visible = false
        XCTAssertFalse(e.isUnitOnBattleMap(u))
        let stranger = FarlandCore.Unit()
        stranger.visible = true
        XCTAssertFalse(e.isUnitOnBattleMap(stranger))
    }

    func testAwardExpWithoutDataIsEmptyAndTransferEffectNeedsASprite() {
        let e = make()
        let u = put(e, 0, id: 1, team: 0)
        XCTAssertTrue(e.awardExpWithWindow(u, 50).isEmpty)
        XCTAssertFalse(GameEngine.isTransferEffect(nil))
        XCTAssertEqual(GameEngine.effectNoLimit, 2147483647)
    }

    func testPrimaryBattleEffectIsShownWithoutASequence() {
        let e = make()
        XCTAssertTrue(e.showPrimaryBattleEffect())
    }
}

/// Android v1.0.31 stage 2 (report items 4 / 8 / 10 / 11): both-sides magic targeting, no-effect
/// support casts earning no EXP, status cure restoring the turn, and level-learned skills.
final class AndroidV1031Stage2Tests: XCTestCase {
    private struct MagicSpec {
        var name = "MAGIC"
        var learnLevel = 1
        var mpCost = 1
        var minRange = 0
        var maxRange = 3
        var targetSide = 1
        var aoeType = 0
        var learnMask = 0
    }

    /// Builds a GameData from synthetic race.dat / magic.dat records (index == id).
    /// `raceDefaults[i]` is race i's RACE.DAT defaultMagics (slots 0..3).
    private func makeData(ft2: Bool, raceDefaults: [[Int]], magics: [MagicSpec]) throws -> GameData {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-stage2-\(UUID().uuidString)")
        let dataDir = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        // Version markers GameVfs looks for.
        try Data([0]).write(to: dataDir.appendingPathComponent(ft2 ? "vsllst.dat" : "event01.dat"))
        func put16(_ b: inout [UInt8], _ off: Int, _ v: Int) {
            b[off] = UInt8(truncatingIfNeeded: v)
            b[off + 1] = UInt8(truncatingIfNeeded: v >> 8)
        }
        var race = [UInt8](repeating: 0, count: 86 * raceDefaults.count)
        for (i, defaults) in raceDefaults.enumerated() {
            let o = i * 86
            put16(&race, o + 22, 50)    // baseHp   (v[1])
            put16(&race, o + 26, 20)    // baseMp   (v[3])
            put16(&race, o + 30, 10)    // baseAtk  (v[5])
            put16(&race, o + 38, 10)    // baseInt  (v[9])
            for k in 0..<8 { put16(&race, o + 62 + k * 2, 99) }   // terrainCosts: not flying
            for (k, mid) in defaults.enumerated() where k < 4 { put16(&race, o + 78 + k * 2, mid) }
        }
        try Data(race).write(to: dataDir.appendingPathComponent("race.dat"))
        let recSize = ft2 ? 64 : 54
        var magic = [UInt8](repeating: 0, count: recSize * magics.count)
        for (i, m) in magics.enumerated() {
            let o = i * recSize
            magic.replaceSubrange(o..<(o + m.name.utf8.count), with: Array(m.name.utf8))
            put16(&magic, o + 20, m.learnLevel)
            put16(&magic, o + 22, m.mpCost)
            put16(&magic, o + 30, m.minRange)
            put16(&magic, o + 32, m.maxRange)
            put16(&magic, o + 48, m.targetSide)
            put16(&magic, o + 50, m.aoeType)
            put16(&magic, o + 52, m.learnMask)
        }
        try Data(magic).write(to: dataDir.appendingPathComponent("magic.dat"))
        // Items: #1 sword (range 1), #2 bow (specialParam1 == 3, range 2...3).
        var item = [UInt8](repeating: 0, count: 56 * 3)
        put16(&item, 56 + 20 + 11 * 2, 1); put16(&item, 56 + 20 + 12 * 2, 1)
        put16(&item, 112 + 20 + 11 * 2, 2); put16(&item, 112 + 20 + 12 * 2, 3)
        put16(&item, 112 + 20 + 15 * 2, 3)
        try Data(item).write(to: dataDir.appendingPathComponent("item.dat"))
        let gd = GameData.load(try GameVfs(source: root, cacheDir: nil), hard: false, newData: false)
        XCTAssertEqual(gd.version, ft2 ? .ft2 : .ft1)
        return gd
    }

    private func mk(_ id: Int, _ team: Int, _ x: Int = 0, _ y: Int = 0) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.unitId = id; u.team = team; u.raceId = 1; u.level = 5
        u.maxHp = 30; u.curHp = 30; u.maxMp = 99; u.curMp = 99
        u.baseAtk = 10; u.baseDef = 5; u.baseInt = 10; u.baseMdef = 5; u.baseAgi = 10
        u.mapX = x; u.mapY = y
        return u
    }

    // MARK: item 4 — targetSide == 2 snap, aoeType == 3 self confirm

    func testBothSidesMagicSnapsToAllyAndRingSelfConfirmKeepsFacing() throws {
        var specs = [MagicSpec](repeating: MagicSpec(), count: 32)
        specs[31] = MagicSpec(name: "ORDER", learnLevel: 1, minRange: 1, maxRange: 3,
                              targetSide: 2, aoeType: 3, learnMask: 1 << 8)
        let gd = try makeData(ft2: false, raceDefaults: [[], []], magics: specs)
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        e.data = gd
        e.state = .battlePlayer
        e.currentMap = Fm2Map.synthetic(grid: 7) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let caster = mk(9, 0, 3, 3)
        caster.dir = 2
        let ally = mk(1, 0, 4, 3)
        let farEnemy = mk(30, 2, 0, 0)
        e.units[8] = caster; e.units[0] = ally; e.units[10] = farEnemy
        e.selectedUnit = caster
        e.cursorX = 3; e.cursorY = 3
        e.beginMagicTarget(gd.getMagic(31))
        XCTAssertEqual(e.battleSub, .magicTarget)
        XCTAssertEqual(e.cursorX, 4)   // snapped onto the ally: no enemy in range, still castable
        XCTAssertEqual(e.cursorY, 3)
        // Confirming on the caster's own tile (outside the ring highlights) opens the cast prompt…
        e.cursorX = 3; e.cursorY = 3
        e.selectTileAtCursor()
        XCTAssertEqual(ui.overlay, .yesNo)
        ui.yesAction?()
        // …and the cast keeps the caster's facing.
        XCTAssertEqual(caster.dir, 2)
        XCTAssertEqual(caster.activeAnimName, "CAST1A")
    }

    func testMagicTargetCursorFallsBackToInRangeTile() throws {
        var specs = [MagicSpec](repeating: MagicSpec(), count: 6)
        specs[5] = MagicSpec(name: "BOLT", minRange: 2, maxRange: 3, targetSide: 0, aoeType: 0)
        let gd = try makeData(ft2: false, raceDefaults: [[], []], magics: specs)
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        e.data = gd
        e.state = .battlePlayer
        e.currentMap = Fm2Map.synthetic(grid: 7) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let caster = mk(1, 0, 3, 3)
        e.units[0] = caster
        e.selectedUnit = caster
        e.cursorX = 3; e.cursorY = 3   // own tile is outside minRange 2, and nobody is in range
        e.beginMagicTarget(gd.getMagic(5))
        XCTAssertEqual(e.battleSub, .magicTarget)
        XCTAssertTrue(GameEngine.isTileInList(e.actionHighlightTiles, e.cursorX, e.cursorY))
        XCTAssertFalse(e.cursorX == 3 && e.cursorY == 3)
    }

    func testBothSidesMagicAffectsAllyNotCaster() throws {
        var specs = [MagicSpec](repeating: MagicSpec(), count: 32)
        specs[31] = MagicSpec(name: "ORDER", minRange: 1, maxRange: 3, targetSide: 2, aoeType: 3)
        let gd = try makeData(ft2: false, raceDefaults: [[], []], magics: specs)
        let caster = mk(9, 0, 3, 3)
        let ally = mk(1, 0, 4, 3)
        let results = CombatEngine().executeMagic(nil, gd, caster, gd.getMagic(31), 4, 3,
                                                  [caster, ally], nil)
        XCTAssertEqual(results.count, 1)              // the ally is a real target, caster excluded
        XCTAssertTrue(results.first?.target === ally)
    }

    // MARK: items 8 + 10 — no-effect support casts, cure restores the turn

    func testNoEffectSupportMagicIsMissedAndCureRestoresTurn() throws {
        var specs = [MagicSpec](repeating: MagicSpec(), count: 48)
        for id in [2, 10, 13, 32, 35, 45, 47] { specs[id].targetSide = 1 }
        let gd = try makeData(ft2: false, raceDefaults: [[], []], magics: specs)
        let ce = CombatEngine()
        let caster = mk(9, 0, 3, 3)
        let ally = mk(1, 0, 4, 3)
        func cast(_ id: Int) -> CombatEngine.ActionResult {
            let r = ce.executeMagic(nil, gd, caster, gd.getMagic(id), 4, 3, [caster, ally], nil)
            XCTAssertEqual(r.count, 1, "magic \(id)")
            return r[0]
        }
        // 0-recovery heal: missed, no EXP (item 8).
        var r = cast(32)
        XCTAssertTrue(r.missed); XCTAssertEqual(r.damage, 0); XCTAssertEqual(r.note, "효과 없음")
        ally.curHp = 20
        r = cast(32)
        XCTAssertFalse(r.missed); XCTAssertEqual(r.damage, -10); XCTAssertEqual(ally.curHp, 30)
        // Nothing to cure: missed. Curing sleep restores move/action even with turnHeldByStatus
        // lost (the save/load case, item 10).
        r = cast(13)
        XCTAssertTrue(r.missed)
        ally.status = Unit.STATUS_SLEEP; ally.canMove = false; ally.canAct = false
        ally.turnHeldByStatus = false
        r = cast(13)
        XCTAssertFalse(r.missed)
        XCTAssertEqual(ally.status, Unit.STATUS_NORMAL)
        XCTAssertTrue(ally.canMove); XCTAssertTrue(ally.canAct)
        XCTAssertEqual(ally.activeAnimName, "STAND")
        // Melt only cures petrify/freeze; a poison target is a no-effect miss.
        ally.status = Unit.STATUS_POISON
        r = cast(2)
        XCTAssertTrue(r.missed); XCTAssertEqual(ally.status, Unit.STATUS_POISON)
        ally.status = Unit.STATUS_PETRIFY; ally.canMove = false; ally.canAct = false
        r = cast(2)
        XCTAssertFalse(r.missed); XCTAssertTrue(ally.canMove); XCTAssertTrue(ally.canAct)
        // Purify on a healthy target misses; curing poison does not restore a spent turn
        // (poison is not incapacitating).
        r = cast(10)
        XCTAssertTrue(r.missed)
        ally.status = Unit.STATUS_POISON; ally.canMove = false; ally.canAct = false
        r = cast(10)
        XCTAssertFalse(r.missed)
        XCTAssertFalse(ally.canMove); XCTAssertFalse(ally.canAct)
        // Levitate applies once; the second cast has no effect and misses.
        ally.status = Unit.STATUS_NORMAL
        r = cast(35)
        XCTAssertFalse(r.missed); XCTAssertEqual(ally.status, Unit.STATUS_LEVITATE)
        r = cast(35)
        XCTAssertTrue(r.missed)
        // Full heal (47): full HP + healthy misses; full HP + asleep still counts (and cures).
        ally.status = Unit.STATUS_NORMAL; ally.curHp = ally.maxHp
        r = cast(47)
        XCTAssertTrue(r.missed)
        ally.status = Unit.STATUS_SLEEP; ally.canMove = false; ally.canAct = false
        r = cast(47)
        XCTAssertFalse(r.missed); XCTAssertEqual(r.damage, 0)
        XCTAssertTrue(ally.canMove); XCTAssertTrue(ally.canAct)
    }

    func testStatusCureBoundaryConditions() {
        // Acted in place (move kept, action spent, not status-held): no extra turn.
        let acted = mk(1, 0)
        acted.canMove = true; acted.canAct = false; acted.turnHeldByStatus = false
        acted.onStatusCured(true)
        XCTAssertTrue(acted.canMove); XCTAssertFalse(acted.canAct)
        // Moved only (action kept): unchanged.
        let moved = mk(1, 0)
        moved.canMove = false; moved.canAct = true; moved.turnHeldByStatus = false
        moved.onStatusCured(true)
        XCTAssertFalse(moved.canMove); XCTAssertTrue(moved.canAct)
        // Status-held restores both even if one flag was somehow still set.
        let held = mk(1, 0)
        held.canMove = true; held.canAct = false; held.turnHeldByStatus = true
        held.onStatusCured(true)
        XCTAssertTrue(held.canMove); XCTAssertTrue(held.canAct); XCTAssertFalse(held.turnHeldByStatus)
        // Both flags spent with no held flag (save/load loss) restores, per Android.
        let loaded = mk(1, 0)
        loaded.canMove = false; loaded.canAct = false; loaded.turnHeldByStatus = false
        loaded.onStatusCured(true)
        XCTAssertTrue(loaded.canMove); XCTAssertTrue(loaded.canAct)
        // Not incapacitating before the cure: nothing changes.
        let poisoned = mk(1, 0)
        poisoned.canMove = false; poisoned.canAct = false
        poisoned.onStatusCured(false)
        XCTAssertFalse(poisoned.canMove); XCTAssertFalse(poisoned.canAct)
        // Enemies, the dead, and the still-immobile are never restored.
        let enemy = mk(30, 2)
        enemy.canMove = false; enemy.canAct = false
        enemy.onStatusCured(true)
        XCTAssertFalse(enemy.canMove); XCTAssertFalse(enemy.canAct)
        let dead = mk(1, 0)
        dead.status = Unit.STATUS_DEAD; dead.curHp = 0; dead.canMove = false; dead.canAct = false
        dead.onStatusCured(true)
        XCTAssertFalse(dead.canMove); XCTAssertFalse(dead.canAct)
        let stillAsleep = mk(1, 0)
        stillAsleep.status = Unit.STATUS_SLEEP; stillAsleep.canMove = false; stillAsleep.canAct = false
        stillAsleep.onStatusCured(true)
        XCTAssertFalse(stillAsleep.canMove); XCTAssertFalse(stillAsleep.canAct)
    }

    func testMeleeHeightLimitAndBowException() throws {
        // Android v1.0.34: non-bow physical attacks need |h1-h2| <= 4; bows ignore height.
        let gd = try makeData(ft2: false, raceDefaults: [[], []],
                              magics: [MagicSpec](repeating: MagicSpec(), count: 2))
        let map = Fm2Map.synthetic(grid: 7) { x, _ in
            Fm2Map.Tile(height: x == 3 ? 10 : 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let actor = mk(1, 0, 2, 2)
        let foe = mk(30, 2, 3, 2)                       // adjacent, height diff 10
        actor.equipWeapon = 1                           // sword
        XCTAssertFalse(CombatEngine.isPhysicalTargetInRange(map, gd, actor, 2, 2, foe))
        foe.mapX = 2; foe.mapY = 3                      // same height
        XCTAssertTrue(CombatEngine.isPhysicalTargetInRange(map, gd, actor, 2, 2, foe))
        actor.equipWeapon = 2                           // bow, range 2...3
        foe.mapX = 3; foe.mapY = 4                      // distance 3, height diff 10
        XCTAssertTrue(CombatEngine.isBowWeapon(gd, actor))
        XCTAssertTrue(CombatEngine.isPhysicalTargetInRange(map, gd, actor, 2, 2, foe))
    }

    func testItemCureRestoresTurn() throws {
        let gd = try makeData(ft2: false, raceDefaults: [[], []],
                              magics: [MagicSpec](repeating: MagicSpec(), count: 2))
        let ce = CombatEngine()
        let user = mk(9, 0)
        func item(_ special: Int) -> GameData.ItemDef {
            var v = [Int](repeating: 0, count: 18)
            v[14] = special
            return GameData.ItemDef(id: 1, name: "ITEM", desc: "", v: v)
        }
        let sleeper = mk(1, 0)
        sleeper.status = Unit.STATUS_SLEEP; sleeper.canMove = false; sleeper.canAct = false
        var r = ce.executeConsumableItem(gd, user, sleeper, item(69))
        XCTAssertEqual(r?.note, "기상!")
        XCTAssertTrue(sleeper.canMove); XCTAssertTrue(sleeper.canAct)
        let frozen = mk(1, 0)
        frozen.status = Unit.STATUS_FREEZE; frozen.canMove = false; frozen.canAct = false
        r = ce.executeConsumableItem(gd, user, frozen, item(68))
        XCTAssertEqual(r?.note, "상태회복!")
        XCTAssertTrue(frozen.canMove); XCTAssertTrue(frozen.canAct)
        // Curing poison with the same item does not hand back a spent turn.
        let poisoned = mk(1, 0)
        poisoned.status = Unit.STATUS_POISON; poisoned.canMove = false; poisoned.canAct = false
        _ = ce.executeConsumableItem(gd, user, poisoned, item(70))
        XCTAssertEqual(poisoned.status, Unit.STATUS_NORMAL)
        XCTAssertFalse(poisoned.canMove); XCTAssertFalse(poisoned.canAct)
    }

    // MARK: item 11 — level-learned skills

    func testPlayerLearnsByLevelNotRaceDefaults() throws {
        var specs = [MagicSpec](repeating: MagicSpec(), count: 5)
        specs[1] = MagicSpec(name: "FLAME", learnLevel: 1, learnMask: 1)
        specs[4] = MagicSpec(name: "EXPLOSION", learnLevel: 12, learnMask: 1)
        // FT2 Karin: her race's defaultMagics carry the Lv.12 Explosion.
        let gd = try makeData(ft2: true, raceDefaults: [[], [4]], magics: specs)
        let karin = mk(1, 0)
        karin.level = 2
        karin.syncPlayerLearnedMagics(gd, true)
        XCTAssertTrue(karin.magics.contains(1))
        XCTAssertFalse(karin.magics.contains(4))
        XCTAssertEqual(karin.getKnownMagics(gd).map { $0.id }, [1])
        karin.level = 12
        karin.syncPlayerLearnedMagics(gd, false)
        XCTAssertTrue(karin.magics.contains(4))
        XCTAssertEqual(Set(karin.getKnownMagics(gd).map { $0.id }), [1, 4])
        // Enemies keep the RACE.DAT defaults through initUnitStatsFromRace; players do not.
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        e.data = gd
        let hero = mk(1, 0); hero.level = 2; hero.magics[0] = 4; hero.magics[5] = 4
        e.initUnitStatsFromRace(hero)
        XCTAssertTrue(hero.magics.contains(1))
        XCTAssertFalse(hero.magics.contains(4))
        let mob = mk(20, 2); mob.level = 2
        e.initUnitStatsFromRace(mob)
        XCTAssertEqual(mob.magics[0], 4)
    }

    func testLoadCleanupStripsPrematureDefaultsOnly() throws {
        var specs = [MagicSpec](repeating: MagicSpec(), count: 5)
        specs[1] = MagicSpec(name: "FLAME", learnLevel: 1, learnMask: 1)
        specs[4] = MagicSpec(name: "EXPLOSION", learnLevel: 12, learnMask: 1)
        let gd = try makeData(ft2: true, raceDefaults: [[], [4]], magics: specs)
        let karin = mk(1, 0)
        karin.level = 2
        karin.magics[0] = 4    // leaked default in slot 0: stripped
        karin.magics[2] = 4    // not the default for slot 2: kept
        karin.magics[9] = 4    // explicit imported slot: kept
        karin.stripPrematureDefaultMagics(gd)
        XCTAssertEqual(karin.magics[0], 0)
        XCTAssertEqual(karin.magics[2], 4)
        XCTAssertEqual(karin.magics[9], 4)
        karin.syncPlayerLearnedMagics(gd, false)   // loadGame then syncs level-learned spells
        XCTAssertEqual(karin.magics[0], 1)
        // Once she is actually Lv.12 the same slot is no longer premature.
        karin.level = 12
        karin.magics[0] = 4
        karin.stripPrematureDefaultMagics(gd)
        XCTAssertEqual(karin.magics[0], 4)
    }

    func testLevelUpSyncsMagicsAndLearnMessage() throws {
        var specs = [MagicSpec](repeating: MagicSpec(), count: 61)
        specs[60] = MagicSpec(name: "SLASHER", learnLevel: 12, learnMask: 1)
        let gd = try makeData(ft2: false, raceDefaults: [[], []], magics: specs)
        let leon = mk(1, 0)
        leon.level = 11; leon.exp = 1090
        let msgs = CombatEngine().awardExpAndLevelUp(gd, leon, 20)
        XCTAssertEqual(leon.level, 12)
        XCTAssertTrue(leon.magics.contains(60))
        XCTAssertTrue(leon.getKnownMagics(gd).contains { $0.id == 60 })
        XCTAssertEqual(msgs.count, 2)
        XCTAssertTrue(msgs[1].contains("SLASHER"))
        XCTAssertTrue(msgs[1].contains("배웠다"))
    }

    func testFt1LianLearnsNothingBeforePromotion() throws {
        var specs = [MagicSpec](repeating: MagicSpec(), count: 8)
        specs[5] = MagicSpec(name: "SPELL", learnLevel: 1, learnMask: 1 << 6)   // unitId 7
        var races = [[Int]](repeating: [], count: 14)
        races[12] = [5]
        let gd = try makeData(ft2: false, raceDefaults: races, magics: specs)
        let lian = mk(7, 0)
        lian.raceId = 12; lian.level = 5; lian.exp = 400
        XCTAssertFalse(lian.canLearnLevelMagics(gd))
        lian.magics[0] = 5
        lian.syncPlayerLearnedMagics(gd, true)
        XCTAssertTrue(lian.magics.allSatisfy { $0 == 0 })
        XCTAssertTrue(lian.getKnownMagics(gd).isEmpty)
        let msgs = CombatEngine().awardExpAndLevelUp(gd, lian, 100)
        XCTAssertEqual(lian.level, 6)
        XCTAssertFalse(lian.magics.contains(5))
        XCTAssertFalse(msgs.contains { $0.contains("배웠다") })
        // After promotion the same hero learns by level as usual.
        lian.raceId = 13
        XCTAssertTrue(lian.canLearnLevelMagics(gd))
        lian.syncPlayerLearnedMagics(gd, false)
        XCTAssertTrue(lian.magics.contains(5))
        XCTAssertTrue(lian.getKnownMagics(gd).contains { $0.id == 5 })
    }
}
