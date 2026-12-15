import XCTest
@testable import FarlandCore

/// Step 4c-3 (GameEngine drop 2): unit lookup, walking, party upkeep, stage placement.
final class GameEngineUnitsTests: XCTestCase {
    private func make() -> GameEngine {
        GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
    }
    private func unit(_ e: GameEngine, slot: Int, id: Int, team: Int = 0, x: Int = 0, y: Int = 0) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot; u.unitId = id; u.team = team; u.mapX = x; u.mapY = y
        u.maxHp = 30; u.curHp = 30; u.maxMp = 8; u.curMp = 8
        e.units[slot] = u
        return u
    }

    func testStartScriptWalkIgnoresUnknownCharactersAndStartsFirstStep() {
        let e = make()
        let u = unit(e, slot: 0, id: 1, x: 5, y: 5)
        e.startScriptWalk(u, nil, "s?e", 1234)
        // 's' -> (5,6) is consumed immediately, '?' queues nothing, 'e' -> (6,6) stays queued
        XCTAssertEqual(u.mapX, 5); XCTAssertEqual(u.mapY, 6)
        XCTAssertEqual(u.walkQueue, [[6, 6]])
        XCTAssertEqual(u.walkFromX, 5); XCTAssertEqual(u.walkFromY, 5)
        XCTAssertEqual(u.dir, 0)
        XCTAssertTrue(u.isWalking)
        XCTAssertEqual(u.activeAnimName, "WALK")
        XCTAssertEqual(u.animStartMs, 1234)

        e.startScriptWalk(u, "RUN", "zzz", 1)          // nothing valid: no state change beyond clearing the queue
        XCTAssertTrue(u.walkQueue.isEmpty)
        XCTAssertEqual(u.activeAnimName, "WALK")
    }

    func testFinishUnitWalkImmediatelyJumpsToLastStepAndFacesIt() {
        let e = make()
        let u = unit(e, slot: 0, id: 1, x: 2, y: 2)
        u.walkQueue = [[3, 2], [4, 2], [4, 1]]
        u.isWalking = true
        e.finishUnitWalkImmediately(u)
        XCTAssertEqual([u.mapX, u.mapY], [4, 1])
        XCTAssertEqual(u.dir, 3)                          // last segment (4,2)->(4,1) points north
        XCTAssertFalse(u.isWalking)
        XCTAssertEqual(u.activeAnimName, "STAND")
    }

    func testFindUnitByIdPrefersVisibleOverHidden() {
        let e = make()
        let hidden = unit(e, slot: 12, id: 44, team: 2)
        hidden.visible = false
        XCTAssertTrue(e.findUnitById(44) === hidden)
        let shown = unit(e, slot: 20, id: 44, team: 2)
        XCTAssertTrue(e.findUnitById(44) === shown)
        XCTAssertNil(e.findUnitById(99))
    }

    func testFindUnitAtPrefersRealUnitsOverObjects() {
        let e = make()
        let prop = unit(e, slot: 11, id: 80, team: 7, x: 3, y: 3)
        XCTAssertTrue(e.findUnitAt(3, 3) === prop)         // fallback to an object when nothing else is there
        let enemy = unit(e, slot: 15, id: 20, team: 2, x: 3, y: 3)
        XCTAssertTrue(e.findUnitAt(3, 3) === enemy)
        XCTAssertNil(e.findUnitAt(0, 0))
    }

    func testRemoveUnitByIdHidesPartyButClearsOtherSlots() {
        let e = make()
        let ally = unit(e, slot: 3, id: 4)
        _ = unit(e, slot: 14, id: 30, team: 2)
        e.removeUnitById(4)
        XCTAssertTrue(e.units[3] === ally)
        XCTAssertFalse(ally.visible)
        e.removeUnitById(30)
        XCTAssertFalse(e.units[14]!.isActive())
        XCTAssertEqual(e.units[14]!.slotIndex, 14)
    }

    func testClearNonPartyUnitsKeepsFirstTenSlots() {
        let e = make()
        let ally = unit(e, slot: 9, id: 9)
        _ = unit(e, slot: 10, id: 30, team: 2)
        _ = unit(e, slot: 49, id: 31, team: 2)
        e.clearNonPartyUnits()
        XCTAssertTrue(e.units[9] === ally)
        XCTAssertFalse(e.units[10]!.isActive())
        XCTAssertFalse(e.units[49]!.isActive())
        e.clearAllUnits()
        XCTAssertFalse(e.units[9]!.isActive())
        XCTAssertEqual(e.units[9]!.slotIndex, 9)
    }

    func testSpawnEventPropReusesExistingUnitAndPicksFreeSlot() {
        let e = make()
        e.spawnEventProp(70, "TREE", 4, 5)
        let p = e.findUnitById(70)!
        XCTAssertEqual(p.slotIndex, 10)
        XCTAssertEqual(p.team, 7); XCTAssertEqual(p.maxHp, 10)
        XCTAssertEqual(p.customApdName, "TREE")
        XCTAssertFalse(p.visible)
        e.spawnEventProp(70, nil, 6, 7)
        XCTAssertTrue(e.findUnitById(70) === p)
        XCTAssertEqual([p.mapX, p.mapY], [6, 7])
        XCTAssertNil(p.customApdName)
    }

    func testRestPartyAndRefreshForTurn() {
        let e = make()
        let a = unit(e, slot: 0, id: 1)
        a.status = 2; a.curHp = 3; a.curMp = 0; a.buffAtk = 5; a.buffElemFW = 2; a.canMove = false; a.canAct = false
        e.restPartyBetweenStages()
        XCTAssertEqual(a.status, 0); XCTAssertEqual(a.curHp, 30); XCTAssertEqual(a.curMp, 8)
        XCTAssertEqual(a.buffAtk, 0); XCTAssertEqual(a.buffElemFW, 0)
        XCTAssertTrue(a.canMove && a.canAct)

        a.status = 3; a.dashSteps = 4; a.dashDir = 2
        e.refreshAllUnitsForTurn()
        XCTAssertFalse(a.canMove); XCTAssertFalse(a.canAct)   // sleeping units cannot act
        XCTAssertEqual(a.dashSteps, 0); XCTAssertEqual(a.dashDir, -1)
        XCTAssertEqual(a.activeAnimName, "SET")
    }

    func testRefreshSkipsEventProps() {
        // Android v1.0.30: op 0x23 refresh must not turn Karin's BURST.APD prop into a looping SET.
        let e = make()
        let burst = unit(e, slot: 20, id: 4000, team: 7, x: 11, y: 24)
        burst.customApdName = "burst"
        burst.startScriptedAnimation("f.effect", false, 1000, false, true)
        burst.visible = true
        let hero = unit(e, slot: 0, id: 1)
        hero.activeAnimName = "WALK"
        e.refreshAllUnitsForTurn()
        XCTAssertEqual(burst.activeAnimName, "f.effect")
        XCTAssertFalse(burst.animLoop)
        XCTAssertEqual(hero.activeAnimName, "SET")              // ordinary units still refresh
        XCTAssertTrue(hero.animLoop)
    }

    func testRefreshKeepsHiddenHeroOutOfTheTurn() {
        // Android v1.0.31: FT2 STAGE026 Karin/Alice (status 9 불가시) stay hidden and unacted through a
        // turn refresh / OP 0x23, so Al's duel with Sara does not stall on an off-map hero.
        let e = make()
        let karin = unit(e, slot: 0, id: 1)
        karin.status = 9; karin.visible = false
        karin.canMove = true; karin.canAct = true; karin.turnHeldByStatus = true
        karin.activeAnimName = "WALK"; karin.dashSteps = 3
        let al = unit(e, slot: 1, id: 2)
        al.canMove = false; al.canAct = false
        e.refreshAllUnitsForTurn()
        XCTAssertFalse(karin.visible)
        XCTAssertFalse(karin.canMove)
        XCTAssertFalse(karin.canAct)
        XCTAssertFalse(karin.turnHeldByStatus)
        XCTAssertEqual(karin.activeAnimName, "WALK")             // skipped entirely, no SET reset
        XCTAssertEqual(karin.dashSteps, 3)
        XCTAssertTrue(al.canMove && al.canAct)                   // visible heroes refresh as before
        XCTAssertEqual(e.countUnactedAllies(), 1)                // Al alone
    }

    func testCharmedAllyHeldUntilCured() {
        // Android v1.0.33: a charmed (매료, status 7) ally is held on the player turn, excluded from
        // unacted allies, and regains control immediately when cured mid-turn.
        let e = make()
        let charmed = unit(e, slot: 0, id: 1, x: 3, y: 3)
        charmed.status = FarlandCore.Unit.STATUS_CONFUSE
        charmed.visible = true
        let ally = unit(e, slot: 1, id: 2, x: 4, y: 4)
        ally.visible = true
        e.refreshAllUnitsForTurn()
        XCTAssertFalse(charmed.canMove)
        XCTAssertFalse(charmed.canAct)
        XCTAssertTrue(charmed.turnHeldByStatus)
        XCTAssertEqual(e.countUnactedAllies(), 1)
        e.focusFirstActiveAlly()
        XCTAssertEqual([e.cursorX, e.cursorY], [4, 4])          // focus skips the charmed ally
        charmed.status = 0
        charmed.onStatusCured(true)
        XCTAssertTrue(charmed.canMove && charmed.canAct)
        XCTAssertEqual(e.countUnactedAllies(), 2)
    }

    func testEventStartBattleRestoresPartyAndPurgesCutsceneProps() {
        // Android v1.0.34: OP 0x1D battle start restores HP/MP/status/buffs and purges
        // TEAM_NPC_ALLY cutscene props (innkeeper) as well as TEAM_OBJECT ones.
        let e = make()
        let hero = unit(e, slot: 0, id: 1)
        hero.curHp = 5; hero.curMp = 1; hero.status = 2; hero.buffAtk = 3; hero.charged = 1
        let innkeeper = unit(e, slot: 15, id: 15, team: Unit.TEAM_NPC_ALLY)
        innkeeper.customApdName = "npc_02"
        e.onEventStartBattle()
        XCTAssertEqual(hero.curHp, hero.maxHp)
        XCTAssertEqual(hero.curMp, hero.maxMp / 2)
        XCTAssertEqual(hero.status, 0)
        XCTAssertEqual(hero.buffAtk, 0)
        XCTAssertEqual(hero.charged, 0)
        XCTAssertNotEqual(e.units[15]?.unitId, 15)      // prop slot reset
        XCTAssertEqual(e.state, .battlePlayer)
    }

    func testLivingChecksAndFocus() {
        let e = make()
        XCTAssertFalse(e.hasLivingAllies())
        XCTAssertFalse(e.hasLivingEnemies())
        let ally = unit(e, slot: 2, id: 3, x: 7, y: 8)
        _ = unit(e, slot: 12, id: 30, team: 2, x: 1, y: 1)
        XCTAssertTrue(e.hasLivingAllies())
        XCTAssertTrue(e.hasLivingEnemies())
        XCTAssertEqual(e.countUnactedAllies(), 1)
        ally.status = 5                                       // petrified: counts as defeated
        XCTAssertFalse(e.hasLivingAllies())
        ally.status = 0
        e.focusFirstActiveAlly()
        XCTAssertEqual([e.cursorX, e.cursorY], [7, 8])
    }

    func testPartyInventoryNeedsGameData() {
        let e = make()
        XCTAssertFalse(e.giveItemToParty(1, 1))               // no data loaded
        XCTAssertFalse(e.consumePartyItem(1, 1))
        e.bagItemIds[0] = 5; e.bagItemCounts[0] = 2
        XCTAssertTrue(e.consumePartyItem(5, 1))
        XCTAssertEqual(e.bagItemCounts[0], 1)
        e.consumePartyBagSlot(0)
        XCTAssertEqual(e.bagItemIds[0], 0); XCTAssertEqual(e.bagItemCounts[0], 0)
    }

    // MARK: real data

    private func launch(_ key: String, _ version: GameVfs.GameVersion) throws -> GameEngine {
        guard let path = ProcessInfo.processInfo.environment[key] else { throw XCTSkip("\(key) not set") }
        let e = make()
        XCTAssertTrue(e.registerGameSource(URL(fileURLWithPath: path), version, false))
        XCTAssertTrue(e.launchGame(version))
        return e
    }

    func testFt2Stage1PlacesTheTwoStartingHeroes() throws {
        let e = try launch("FT2_ZIP", .ft2)
        e.loadStageUnits(1)
        let a = e.units[0]!, b = e.units[1]!
        XCTAssertEqual(a.unitId, 1); XCTAssertEqual([a.mapX, a.mapY], [14, 21])
        XCTAssertEqual(a.equipWeapon, 30); XCTAssertEqual(a.equipArmor, 112)     // taken from the record
        XCTAssertEqual(b.unitId, 2); XCTAssertEqual([b.mapX, b.mapY], [13, 21])
        XCTAssertTrue(a.visible && b.visible)
        XCTAssertGreaterThan(a.maxHp, 0); XCTAssertEqual(a.curHp, a.maxHp)
        XCTAssertEqual(a.team, 0); XCTAssertEqual(a.activeAnimName, "SET")
        XCTAssertFalse(e.units[10]!.isActive())
    }

    func testFt2Stage26HiddenHeroesStayOutOfDuel() throws {
        // Android v1.0.31: STAGE026 Karin (status 9 at 0,0) must stay out of Al's duel,
        // and FT2 라라바이 (magic 24) has no cast sound while magic 1 is magic01.
        let e = try launch("FT2_ZIP", .ft2)
        e.loadStageUnits(26)
        let karin = try XCTUnwrap(e.findUnitById(1))
        XCTAssertFalse(karin.visible)
        XCTAssertFalse(karin.canMove)
        XCTAssertFalse(karin.canAct)
        e.refreshAllUnitsForTurn()                               // OP 0x23 / next turn must not revive her
        XCTAssertFalse(karin.visible)
        XCTAssertFalse(karin.canMove)
        XCTAssertFalse(karin.canAct)
        XCTAssertEqual(e.getData().getMagic(24)?.wavName, "")
        XCTAssertEqual(e.getData().getMagic(1)?.wavName, "magic01")
    }

    func testFt1Stage1PlacesPartyAndEnemiesInsideTheMap() throws {
        let e = try launch("FT1_ZIP", .ft1)
        e.loadMap(1)
        let map = try XCTUnwrap(e.currentMap)
        e.loadStageUnits(1)
        let active = e.units.compactMap { $0 }.filter { $0.isActive() }
        XCTAssertFalse(active.isEmpty)
        for u in active { XCTAssertTrue(map.inBounds(u.mapX, u.mapY), "unit \(u.unitId) at \(u.mapX),\(u.mapY)") }
        XCTAssertTrue(e.units[0]!.isActive() && e.units[0]!.team == 0)
        XCTAssertTrue(e.units.dropFirst(10).contains { $0!.isActive() && $0!.team != 0 })
        // loading again must reuse the party slots instead of duplicating heroes
        let heroesBefore = e.units.prefix(10).compactMap { $0 }.filter { $0.isActive() }.count
        e.loadStageUnits(1)
        XCTAssertEqual(e.units.prefix(10).compactMap { $0 }.filter { $0.isActive() }.count, heroesBefore)
    }
}
