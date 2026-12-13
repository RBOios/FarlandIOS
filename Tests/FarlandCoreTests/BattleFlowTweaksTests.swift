import XCTest
@testable import FarlandCore

/// Port additions in 0.8.1: auto attack target after a move, and the brief map-confirm guard after a unit's turn.
final class BattleFlowTweaksTests: XCTestCase {
    private func make() -> (GameEngine, CustomUi, GameEngineTests.MockPlatform) {
        let p = GameEngineTests.MockPlatform()
        let e = GameEngine(platform: p, restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        return (e, ui, p)
    }

    private func hero() -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.unitId = 1; u.team = 0; u.curHp = 20; u.maxHp = 20; u.raceId = 1
        return u
    }

    func testAutoAttackDefaultsOnAndIsSaved() {
        let (e, _, p) = make()
        XCTAssertTrue(e.config.autoAttackAfterMove)
        e.config.autoAttackAfterMove = false
        e.config.save(p)
        XCTAssertEqual(p.store["autoAttackAfterMove"], "false")
        let again = GameConfig()
        again.load(p)
        XCTAssertFalse(again.autoAttackAfterMove)
        p.store["autoAttackAfterMove"] = "true"
        again.load(p)
        XCTAssertTrue(again.autoAttackAfterMove)
    }

    func testSettingsRowTogglesAutoAttack() {
        let (e, ui, _) = make()
        ui.openSettings()
        XCTAssertEqual(ui.overlayItemCount(), 10)            // groups collapsed
        let before = e.config.autoAttackAfterMove
        ui.toggleSetting(28)                       // the new last row
        XCTAssertEqual(e.config.autoAttackAfterMove, !before)
        ui.toggleSetting(28)
        XCTAssertEqual(e.config.autoAttackAfterMove, before)
    }

    func testConfirmGuardWindow() {
        let (e, _, _) = make()
        e.mapConfirmBlockedUntilMs = 1_000
        XCTAssertTrue(e.isMapConfirmBlocked(999))
        XCTAssertFalse(e.isMapConfirmBlocked(1_000))   // blocked only while now < until
    }

    func testFinishingAPlayerTurnStartsTheGuard() {
        let (e, _, _) = make()
        let h = hero()
        e.units[0] = h
        e.state = .battlePlayer
        XCTAssertFalse(e.isMapConfirmBlocked(e.currentNowMs()))
        e.finishUnitTurn(h)
        let now = e.currentNowMs()
        XCTAssertTrue(e.isMapConfirmBlocked(now))
        XCTAssertFalse(e.isMapConfirmBlocked(now + GameEngine.MAP_CONFIRM_GUARD_MS + 50))
    }

    func testEnemyTurnDoesNotStartTheGuard() {
        let (e, _, _) = make()
        let enemy = FarlandCore.Unit()
        enemy.unitId = 20; enemy.team = 2; enemy.curHp = 10; enemy.maxHp = 10; enemy.raceId = 1
        e.units[10] = enemy
        e.state = .battlePlayer
        e.finishUnitTurn(enemy)
        XCTAssertFalse(e.isMapConfirmBlocked(e.currentNowMs()))
    }

    func testOwnTileInMoveSelectPicksFacingAndEndsTurn() {
        // v1.0.33: "이동" -> own tile -> facing choice -> turn ends (replaces the "대기" menu entry).
        let (e, _, _) = make()
        let h = hero(); h.mapX = 2; h.mapY = 2; h.canMove = true; h.canAct = true
        e.units[0] = h
        e.selectedUnit = h
        e.state = .battlePlayer
        e.currentMap = Fm2Map.synthetic(grid: 6) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let moveMap = Pathfinder.MoveMap(6)
        moveMap.cost[2 * 6 + 2] = 0
        e.currentMoveMap = moveMap
        e.battleSub = .moveSelect
        e.cursorX = 2; e.cursorY = 2
        e.selectTileAtCursor()
        XCTAssertEqual(e.battleSub, .waitDir)
        XCTAssertFalse(e.waitDirAfterMove)
        XCTAssertFalse(e.waitDirAfterAction)
        e.selectWaitDirection(1)
        e.confirmWaitFacing()
        XCTAssertEqual(h.dir, 1)
        XCTAssertFalse(h.canMove)
        XCTAssertFalse(h.canAct)
        XCTAssertEqual(e.battleSub, .idle)
        XCTAssertNil(e.selectedUnit)
    }

    func testActingInPlaceKeepsTheMove() {
        // v1.0.33: attack / magic / item in place must not spend the move (FT1 and FT2 alike).
        let (e, _, _) = make()
        let h = hero(); h.canMove = true; h.canAct = true
        e.units[0] = h
        e.selectedUnit = h
        e.state = .battlePlayer
        e.actionInProgressUnit = h                              // set by the attack / magic / item executors
        e.finishUnitTurn(h)
        XCTAssertFalse(h.canAct)
        XCTAssertTrue(h.canMove)                                // still free to move afterwards
        XCTAssertEqual(e.countUnactedAllies(), 1)

        // Ending the turn afterwards (own-tile facing) spends the move for good.
        e.selectedUnit = h
        e.waitSelectedUnit()
        XCTAssertEqual(e.battleSub, .waitDir)
        e.confirmWaitFacing()
        XCTAssertFalse(h.canMove)
        XCTAssertFalse(h.canAct)
    }

    func testWithoutAutoAttackTheActionMenuOpensAsBefore() {
        let (e, _, _) = make()
        let h = hero()
        e.units[0] = h
        e.selectedUnit = h
        e.state = .battlePlayer
        e.config.autoAttackAfterMove = false
        h.canAct = true
        e.openActionMenuAfterMove()
        XCTAssertEqual(e.battleSub, .actionMenu)
    }
}
