import XCTest
@testable import FarlandCore

/// Step 4c-4a: turn flow, status ticks, drops, treasure, event-finish routing (no game data needed).
final class GameEngineTurnsTests: XCTestCase {
    private func make() -> GameEngine {
        GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
    }
    @discardableResult
    private func put(_ e: GameEngine, _ slot: Int, id: Int, team: Int, x: Int = 0, y: Int = 0) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot; u.unitId = id; u.team = team; u.mapX = x; u.mapY = y
        u.maxHp = 30; u.curHp = 30; u.maxMp = 8; u.curMp = 8
        e.units[slot] = u
        return u
    }

    func testDecayBuffMovesTowardZero() {
        XCTAssertEqual(GameEngine.decayBuff(3), 2)
        XCTAssertEqual(GameEngine.decayBuff(-3), -2)
        XCTAssertEqual(GameEngine.decayBuff(1), 0)
        XCTAssertEqual(GameEngine.decayBuff(-1), 0)
        XCTAssertEqual(GameEngine.decayBuff(0), 0)
    }

    func testStepTowardAndJavaColor() {
        XCTAssertEqual(GameEngine.stepToward(0, 10, 3), 3)
        XCTAssertEqual(GameEngine.stepToward(10, 0, 3), 7)
        XCTAssertEqual(GameEngine.stepToward(9, 10, 3), 10)
        XCTAssertEqual(GameEngine.javaColor(UiColor.gold), -1719958)
        XCTAssertEqual(GameEngine.javaColor(UiColor.hpGreen), -12987526)
    }

    func testFt1RoundRecoveryRegeneratesMpAndDecaysBuffs() {
        let e = make()
        let a = put(e, 0, id: 1, team: 0)
        a.curMp = 0; a.maxMp = 25; a.buffAtk = 3; a.buffDef = -2; a.buffAgi = 1
        e.applyFt1RoundRecovery()
        XCTAssertEqual(a.curMp, 3)                        // (25 + 9) / 10
        XCTAssertEqual(a.buffAtk, 2); XCTAssertEqual(a.buffDef, -1); XCTAssertEqual(a.buffAgi, 0)
    }

    func testPoisonTicksOnlyTheRequestedSide() {
        let e = make()
        let ally = put(e, 0, id: 1, team: 0)
        let foe = put(e, 12, id: 30, team: 2)
        ally.status = 2; foe.status = 2
        e.processTurnStartStatuses(true)
        XCTAssertEqual(ally.curHp, 26)                    // min(30, 30/10 + 1) = 4
        XCTAssertEqual(foe.curHp, 30)
        e.cheats.godMode = true
        e.processTurnStartStatuses(true)
        XCTAssertEqual(ally.curHp, 26)                    // god mode protects the party
        e.processTurnStartStatuses(false)
        XCTAssertEqual(foe.curHp, 26)
    }

    func testPoisonKillTurnsLootingEnemyIntoAnObject() {
        let e = make()
        let foe = put(e, 12, id: 30, team: 2)
        foe.status = 2; foe.curHp = 3; foe.bag[0] = 5
        e.processTurnStartStatuses(false)
        XCTAssertEqual(foe.team, 7)                       // FT1: chest race 69
        XCTAssertEqual(foe.raceId, 69)
        XCTAssertEqual(foe.curHp, 1)
        XCTAssertTrue(foe.visible)
        XCTAssertEqual(foe.activeAnimName, "STAND")
    }

    func testGoldDropUsesRace70AndPlainKillStaysDead() {
        let e = make()
        let rich = put(e, 12, id: 30, team: 2, x: 4, y: 4)
        rich.curHp = 0; rich.status = 1; rich.bag[1] = 50
        rich.equipWeapon = 71; rich.equipArmor = 72; rich.equipAcc1 = 73; rich.equipAcc2 = 74
        XCTAssertTrue(e.handleEnemyDeathDrop(rich))
        XCTAssertEqual(rich.raceId, 70)
        // Android v1.0.34: equipped gear is cleared so the gold drop never hands over the 실버다가.
        XCTAssertEqual([rich.equipWeapon, rich.equipArmor, rich.equipAcc1, rich.equipAcc2], [0, 0, 0, 0])
        let hero = put(e, 0, id: 1, team: 0, x: 4, y: 4)
        let goldBefore = e.gold
        e.checkTreasureAt(hero)
        XCTAssertEqual(e.gold, goldBefore + 50)
        XCTAssertFalse(hero.bag.contains(71))
        let poor = put(e, 13, id: 31, team: 2)
        poor.curHp = 0; poor.status = 1
        XCTAssertFalse(e.handleEnemyDeathDrop(poor))
        let hero = put(e, 1, id: 2, team: 0)
        hero.curHp = 0; hero.status = 1; hero.bag[1] = 10
        XCTAssertFalse(e.handleEnemyDeathDrop(hero))      // party members never drop loot
    }

    func testSleepRecoversOnFirstRollWhenCounterIsZero() {
        let e = make()
        let u = put(e, 12, id: 30, team: 2)
        u.status = 3; u.aiState = 0
        e.processTurnStartStatuses(false)                 // first RNG draw is 42 > 0
        XCTAssertEqual(u.status, 0)
        XCTAssertEqual(u.aiState, 0)
    }

    func testStrongStatusStaysWhenCounterIsHigh() {
        let e = make()
        let u = put(e, 12, id: 30, team: 2)
        u.status = 8; u.aiState = 100                     // freeze: counter drops by 10 -> 90, draw 42 is not > 90
        e.processTurnStartStatuses(false)
        XCTAssertEqual(u.status, 8)
        XCTAssertEqual(u.aiState, 90)
    }

    func testCuredAllyActsAgainSameTurnButActedUnitDoesNot() {
        // Report 2026-12-13: status cure must restore the turn for a unit held by status at turn start.
        let e = make()
        let held = put(e, 0, id: 1, team: 0)
        held.status = 3
        let acted = put(e, 1, id: 2, team: 0)
        e.refreshAllUnitsForTurn()
        XCTAssertTrue(held.turnHeldByStatus)
        XCTAssertFalse(held.canMove || held.canAct)
        acted.canMove = false; acted.canAct = false; acted.status = 3   // acted, then put to sleep
        held.status = 0; acted.status = 0                               // both cured
        e.restoreCuredAllies()
        XCTAssertTrue(held.canMove && held.canAct)
        XCTAssertFalse(acted.canMove || acted.canAct)                   // no extra turn
    }

    func testEndPlayerTurnQueuesConfusedPartyMembersBeforeEnemies() {
        let e = make()
        e.state = .battlePlayer
        let hero = put(e, 0, id: 1, team: 0)
        let confused = put(e, 1, id: 2, team: 0)
        confused.status = 7; confused.dashSteps = 5; confused.dashDir = 2
        let foeA = put(e, 12, id: 30, team: 2)
        let foeB = put(e, 15, id: 31, team: 2)
        e.endPlayerTurn()
        XCTAssertEqual(e.state, .battleEnemy)
        XCTAssertEqual(e.enemyQueue.count, 3)
        XCTAssertTrue(e.enemyQueue[0] === confused)
        XCTAssertTrue(e.enemyQueue[1] === foeA)
        XCTAssertTrue(e.enemyQueue[2] === foeB)
        XCTAssertEqual(confused.dashSteps, 0); XCTAssertEqual(confused.dashDir, -1)
        XCTAssertFalse(e.enemyQueue.contains { $0 === hero })
        XCTAssertEqual(e.enemyStepPhase, 0)
    }

    func testEndPlayerTurnIsIgnoredOutsidePlayerPhase() {
        let e = make()
        e.state = .battleEnemy
        put(e, 12, id: 30, team: 2)
        e.endPlayerTurn()
        XCTAssertTrue(e.enemyQueue.isEmpty)
        XCTAssertEqual(e.state, .battleEnemy)
    }

    func testKeepsMoveAfterActionConsumesTheMarker() {
        let e = make()
        let u = put(e, 0, id: 1, team: 0)
        e.actionInProgressUnit = u
        XCTAssertTrue(e.keepsMoveAfterAction(u))          // FT1 (no data loaded counts as FT1)
        XCTAssertNil(e.actionInProgressUnit)
        XCTAssertFalse(e.keepsMoveAfterAction(u))
    }

    func testFinishUnitTurnSpendsActionsUnlessInfinite() {
        let e = make()
        let u = put(e, 0, id: 1, team: 0)
        u.dashSteps = 4; u.dashDir = 1
        e.selectedUnit = u; e.waitDirAfterAction = true
        e.finishUnitTurn(u)
        XCTAssertFalse(u.canMove); XCTAssertFalse(u.canAct)
        XCTAssertEqual(u.dashSteps, 0); XCTAssertEqual(u.dashDir, -1)
        XCTAssertNil(e.selectedUnit); XCTAssertFalse(e.waitDirAfterAction)
        XCTAssertEqual(e.state, .battlePlayer); XCTAssertEqual(e.battleSub, .idle)

        e.cheats.infiniteActions = true
        u.canMove = true; u.canAct = true
        e.finishUnitTurn(u)
        XCTAssertTrue(u.canMove); XCTAssertTrue(u.canAct)
    }

    func testFinishUnitTurnKeepStateFlagsTurnCheckDuringEvents() {
        let e = make()
        let u = put(e, 0, id: 1, team: 0)
        e.state = .event
        e.finishUnitTurnKeepState(u)
        XCTAssertTrue(e.checkCompletedTurnAfterEvent)
        XCTAssertEqual(e.state, .event)
    }

    func testPostActionFacingSelectsUnitAndWaitsForDirection() {
        let e = make()
        let u = put(e, 0, id: 1, team: 0, x: 6, y: 4)
        e.beginPostActionFacing(u)
        XCTAssertTrue(e.selectedUnit === u)
        XCTAssertEqual([e.cursorX, e.cursorY], [6, 4])
        XCTAssertEqual(e.battleSub, .waitDir)
        XCTAssertEqual(e.state, .battlePlayer)
        e.selectWaitDirection(2)
        XCTAssertEqual(u.dir, 2)
        e.confirmWaitFacing()
        XCTAssertFalse(u.canAct)
        XCTAssertEqual(e.battleSub, .idle)
    }

    func testDashFromPathResetsWithoutMap() {
        let e = make()
        let u = put(e, 0, id: 1, team: 0)
        u.dashSteps = 3; u.dashDir = 1
        e.updateUnitDashFromPath(u, [[0, 0], [1, 0], [2, 0], [3, 0]])
        XCTAssertEqual(u.dashSteps, 0)                    // no current map: nothing to measure heights on
        XCTAssertEqual(u.dashDir, -1)
    }

    func testHiddenTreasureIsRevealedByAnAdjacentHero() {
        let e = make()
        let hero = put(e, 0, id: 1, team: 0, x: 4, y: 4)
        let chest = put(e, 12, id: 80, team: 7, x: 5, y: 4)
        chest.visible = false; chest.hiddenUntilFound = true
        e.checkTreasureAt(hero)
        XCTAssertTrue(chest.visible)
        XCTAssertFalse(chest.hiddenUntilFound)
        XCTAssertEqual(e.banner.text, "뭔가 찾았다！")      // FT1 uses the full-width exclamation mark
    }

    func testTreasureNeedsAnActivePlayerUnit() {
        let e = make()
        let foe = put(e, 12, id: 30, team: 2, x: 4, y: 4)
        let chest = put(e, 13, id: 80, team: 7, x: 5, y: 4)
        chest.visible = false; chest.hiddenUntilFound = true
        e.checkTreasureAt(foe)
        XCTAssertFalse(chest.visible)
        e.checkTreasureAt(nil)
    }

    func testOnEventFinishedIgnoresOtherStates() {
        let e = make()
        e.state = .battlePlayer
        e.checkCompletedTurnAfterEvent = true
        e.onEventFinished()
        XCTAssertEqual(e.state, .battlePlayer)
        XCTAssertTrue(e.checkCompletedTurnAfterEvent)     // untouched
    }

    func testOnEventFinishedWithoutMapReturnsToTitleInFt1() {
        let e = make()
        e.state = .event
        e.currentMap = nil
        e.onEventFinished()
        XCTAssertEqual(e.state, .title)
    }

    func testOnEventFinishedAlwaysConsumesTheResumeCallback() {
        let e = make()
        e.state = .event
        e.resumeCombatAfterEvent = { false }
        e.currentMap = nil
        e.onEventFinished()
        XCTAssertNil(e.resumeCombatAfterEvent)
    }

    func testEventTriggersNeedGameData() {
        let e = make()
        XCTAssertFalse(e.tryTriggerStageEvent("start"))
        XCTAssertFalse(e.tryTriggerStageEventRepeatable("after01"))
        XCTAssertFalse(e.tryTriggerEventInFile(99, "signboard"))
        XCTAssertFalse(e.tryTriggerStageOrGlobalEvent("levelup01", true))
        XCTAssertEqual(e.state, .launcher)
    }

    func testCheatsHealAndBanner() {
        let e = make()
        let u = put(e, 0, id: 1, team: 0)
        u.curHp = 0; u.status = 1; u.curMp = 0
        e.cheatFullRestoreParty()
        XCTAssertEqual(u.curHp, 30); XCTAssertEqual(u.curMp, 8); XCTAssertEqual(u.status, 0)
        XCTAssertEqual(u.activeAnimName, "STAND")
        e.cheatAddGold()
        XCTAssertEqual(e.gold, 999999)
    }
}
