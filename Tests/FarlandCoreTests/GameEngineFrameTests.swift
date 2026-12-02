import XCTest
@testable import FarlandCore

/// Step 4c-9: frame update, ally cycling, fast-forward flags (no game data needed).
final class GameEngineFrameTests: XCTestCase {
    private func make() -> GameEngine {
        GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
    }
    @discardableResult
    private func hero(_ e: GameEngine, _ slot: Int, id: Int, x: Int, y: Int) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot; u.unitId = id; u.team = 0; u.mapX = x; u.mapY = y
        u.maxHp = 30; u.curHp = 30
        u.canMove = true; u.canAct = true
        e.units[slot] = u
        return u
    }

    func testFrameDeltaIsClamped() {
        let e = make()
        e.state = .storyScroll
        e.update(1000)                                    // first call only primes lastTickMs (dt clamps to 0.001)
        XCTAssertEqual(e.storyScrollY, 0.001 * 34.0, accuracy: 1e-5)
        e.storyScrollY = 0
        e.update(1100)                                    // 100 ms -> 0.1 s
        XCTAssertEqual(e.storyScrollY, 3.4, accuracy: 1e-4)
        e.storyScrollY = 0
        e.update(9000)                                    // long stall clamps to 0.1 s
        XCTAssertEqual(e.storyScrollY, 3.4, accuracy: 1e-4)
    }

    func testStoryScrollScalesWithGameSpeed() {
        let e = make()
        e.config.gameSpeed = 3
        e.state = .storyScroll
        e.update(1000); e.storyScrollY = 0
        e.update(1100)
        XCTAssertEqual(e.storyScrollY, 0.1 * 3 * 34.0, accuracy: 1e-4)
    }

    func testCameraPanUsesSmoothstep() {
        let e = make()
        e.update(1000)
        e.camPanning = true
        e.camPanFromX = 0; e.camTargetX = 100
        e.camPanFromY = 0; e.camTargetY = 40
        e.camPanStartMs = 1000; e.camPanDurMs = 1000
        e.update(1250)                                    // t = 0.25 -> 0.25^2 * (3 - 0.5) = 0.15625
        XCTAssertEqual(e.camX, 15.625, accuracy: 1e-3)
        XCTAssertEqual(e.camY, 6.25, accuracy: 1e-3)
        XCTAssertTrue(e.camPanning)
        e.update(2500)
        XCTAssertEqual(e.camX, 100, accuracy: 1e-3)
        XCTAssertFalse(e.camPanning)
    }

    func testFadeToBlackAndBackRespectsSpeedAndClamps() {
        let e = make()
        e.update(1000)
        e.fading = true; e.fadeToBlack = true; e.fadeSpeed = 1; e.fadeAlpha = 0.95
        e.update(1100)
        XCTAssertEqual(e.fadeAlpha, 1.0, accuracy: 1e-6)
        XCTAssertFalse(e.fading)
        e.fading = true; e.fadeToBlack = false; e.fadeAlpha = 0.05
        e.update(1200)
        XCTAssertEqual(e.fadeAlpha, 0.0, accuracy: 1e-6)
        XCTAssertFalse(e.fading)
    }

    func testPaletteStepsTowardTarget() {
        let e = make()
        e.update(1000)
        e.palR = 1; e.palTargetR = 0.5; e.palSpeed = 1
        e.update(1100)
        XCTAssertEqual(e.palR, 0.9, accuracy: 1e-5)
        e.update(1200); e.update(1300); e.update(1400); e.update(1500); e.update(1600)
        XCTAssertEqual(e.palR, 0.5, accuracy: 1e-5)       // never overshoots
    }

    func testWalkingAdvancesAndRollsOverBetweenSteps() {
        let e = make()
        let u = hero(e, 0, id: 1, x: 2, y: 2)
        e.update(1000)
        u.walkQueue = [[3, 2], [4, 2]]
        e.beginNextWalkStepForTest(u)
        XCTAssertTrue(u.isWalking)
        e.update(1100)                                    // + 0.1 s * 5 tiles/s = 0.5
        XCTAssertEqual(u.walkProgress, 0.5, accuracy: 1e-4)
        e.update(1200)
        XCTAssertEqual(u.walkProgress, 0, accuracy: 1e-3)        // crossed into the second step, remainder carried
        XCTAssertEqual(u.mapX, 4)
        e.update(1400); e.update(1500)
        XCTAssertFalse(u.isWalking)
        XCTAssertEqual(u.activeAnimName, "STAND")
    }

    func testPopupsExpire() {
        let e = make()
        e.popups = [GameEngine.FloatingPopup(0, 0, "a", 0, 0, 100, nil, 1),
                    GameEngine.FloatingPopup(0, 0, "b", 0, 1900, 500, nil, 1)]
        e.update(2000)
        XCTAssertEqual(e.popups.map { $0.text }, ["b"])
    }

    func testBattleAnimCallbackWaitsForWalkersAndTimer() {
        let e = make()
        e.state = .battleAnim
        var calls = 0
        e.pendingAnimCallback = { calls += 1 }
        e.animResumeAtMs = 5000
        e.update(1000)
        XCTAssertEqual(calls, 0)                           // timer not reached
        let u = hero(e, 0, id: 1, x: 0, y: 0)
        u.isWalking = true
        e.update(6000)
        XCTAssertEqual(calls, 0)                           // someone is still walking
        u.isWalking = false
        e.update(6100)
        XCTAssertEqual(calls, 1)
        XCTAssertNil(e.pendingAnimCallback)
        e.update(6200)
        XCTAssertEqual(calls, 1)                           // one-shot
    }

    func testStickPansCameraInBattleOnly() {
        let e = make()
        e.update(1000)
        e.stickCamDx = 1
        e.state = .title
        e.update(1100)
        XCTAssertEqual(e.camX, 0, accuracy: 1e-5)
        e.state = .battlePlayer
        e.update(1200)
        XCTAssertEqual(e.camX, 36, accuracy: 1e-3)         // 1.0 * 360 px/s * 0.1 s
    }

    func testFastForwardFlags() {
        let e = make()
        XCTAssertFalse(e.isFastForwardActive())
        e.config.gameSpeed = 2
        XCTAssertTrue(e.isFastForwardActive())
        XCTAssertFalse(e.isR2FastForwardHeld())
        e.config.gameSpeed = 1
        e.fastForwardHeld = true
        XCTAssertTrue(e.isFastForwardActive()); XCTAssertTrue(e.isR2FastForwardHeld())
        e.stickCamDx = 1; e.stickCamDy = -1
        e.clearHeldInputs()
        XCTAssertFalse(e.fastForwardHeld)
        XCTAssertEqual(e.stickCamDx, 0); XCTAssertEqual(e.stickCamDy, 0)
    }

    func testExpWindowOnlyVisibleInBattle() {
        let e = make()
        e.expWindowUntilMs = 5000
        e.state = .battlePlayer
        XCTAssertTrue(e.isExpWindowVisible(4000))
        XCTAssertFalse(e.isExpWindowVisible(5000))
        e.state = .town
        XCTAssertFalse(e.isExpWindowVisible(4000))
    }

    func testCycleActiveAllyWrapsBothWays() {
        let e = make()
        e.state = .battlePlayer
        hero(e, 0, id: 1, x: 1, y: 1)
        hero(e, 1, id: 2, x: 2, y: 2)
        hero(e, 2, id: 3, x: 3, y: 3)
        e.cursorX = 1; e.cursorY = 1
        e.cycleActiveAlly(1)
        XCTAssertEqual([e.cursorX, e.cursorY], [2, 2])
        e.cycleActiveAlly(-1); e.cycleActiveAlly(-1)
        XCTAssertEqual([e.cursorX, e.cursorY], [3, 3])     // wrapped from the first hero to the last
        e.cursorX = 9; e.cursorY = 9                       // cursor on no ally: jumps to the first one
        e.cycleActiveAlly(1)
        XCTAssertEqual([e.cursorX, e.cursorY], [1, 1])
    }

    func testCycleActiveAllyFallsBackToEveryLivingAllyWhenSpent() {
        let e = make()
        e.state = .battlePlayer
        let a = hero(e, 0, id: 1, x: 1, y: 1)
        let b = hero(e, 1, id: 2, x: 2, y: 2)
        for u in [a, b] { u.canMove = false; u.canAct = false }
        e.cursorX = 1; e.cursorY = 1
        e.cycleActiveAlly(1)
        XCTAssertEqual([e.cursorX, e.cursorY], [2, 2])
        e.state = .battleEnemy
        e.cycleActiveAlly(1)                               // ignored outside the player phase
        XCTAssertEqual([e.cursorX, e.cursorY], [2, 2])
    }

    func testFocusNextUnactedAllySkipsSpentAndReportsWhenNoneLeft() {
        let e = make()
        e.state = .battlePlayer
        let a = hero(e, 0, id: 1, x: 1, y: 1)
        let b = hero(e, 1, id: 2, x: 2, y: 2)
        a.canMove = true; a.canAct = true
        b.canMove = false; b.canAct = false
        e.cursorX = 9; e.cursorY = 9
        XCTAssertTrue(e.focusNextUnactedAlly())
        XCTAssertEqual([e.cursorX, e.cursorY], [1, 1])
        XCTAssertTrue(e.focusNextUnactedAlly())            // only one candidate: stays on it
        XCTAssertEqual([e.cursorX, e.cursorY], [1, 1])
        a.canMove = false; a.canAct = false
        XCTAssertFalse(e.focusNextUnactedAlly())
        XCTAssertEqual(e.banner.text, "행동할 수 있는 유니트는 남아있지 않습니다")
        e.state = .event
        XCTAssertFalse(e.focusNextUnactedAlly())
    }

    func testFocusNextUnactedAllyLeavesSubMenuState() {
        let e = make()
        e.state = .battlePlayer
        let a = hero(e, 0, id: 1, x: 1, y: 1)
        e.selectedUnit = a
        e.battleSub = .moveSelect
        XCTAssertTrue(e.focusNextUnactedAlly())
        XCTAssertNil(e.selectedUnit)
        XCTAssertEqual(e.battleSub, .idle)
    }

    func testEquipmentCallsNeedDataAndValidSlots() {
        let e = make()
        let u = hero(e, 0, id: 1, x: 0, y: 0)
        u.bag[0] = 5
        XCTAssertFalse(e.equipItemFromUnitBag(u, 0))       // no game data loaded
        XCTAssertFalse(e.equipItemFromUnitBag(u, 4))
        XCTAssertFalse(e.equipItemFromUnitBag(nil, 0))
        XCTAssertFalse(e.unequipSlot(u, 0))                // nothing equipped
        u.equipArmor = 7
        XCTAssertTrue(e.unequipSlot(u, 1))
        XCTAssertEqual(u.equipArmor, 0)
        XCTAssertTrue(u.bag.contains(7))
        u.equipAcc2 = 9
        XCTAssertTrue(e.unequipSlot(u, 3))
        XCTAssertEqual(u.equipAcc2, 0)
        XCTAssertFalse(e.unequipSlot(u, 9))
    }
}

extension GameEngine {
    /// Test shim: `beginNextWalkStep` is internal already, this just keeps the call site readable.
    func beginNextWalkStepForTest(_ u: FarlandCore.Unit) { beginNextWalkStep(u) }
}
