import XCTest
@testable import FarlandCore

/// Step 4c-7: enemy-turn state machine (the data-dependent decide / strike / cast phases are covered by real-data runs).
final class GameEngineEnemyTurnTests: XCTestCase {
    private func make() -> GameEngine {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        e.state = .battleEnemy
        return e
    }
    @discardableResult
    private func put(_ e: GameEngine, _ slot: Int, id: Int, team: Int) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot; u.unitId = id; u.team = team
        u.maxHp = 30; u.curHp = 30
        e.units[slot] = u
        return u
    }

    func testDeadQueuedUnitIsDroppedWithoutNeedingData() {
        let e = make()
        let u = put(e, 10, id: 30, team: 2)
        u.curHp = 0
        e.enemyQueue = [u]
        e.stepEnemyTurn(1000)
        XCTAssertTrue(e.enemyQueue.isEmpty)
        XCTAssertTrue(e.activeEnemyUnit === u)
        XCTAssertEqual(e.enemyStepPhase, 0)
    }

    func testWalkingPhaseWaits120msAfterArrival() {
        let e = make()
        let u = put(e, 10, id: 30, team: 2)
        e.activeEnemyUnit = u
        e.enemyStepPhase = 1
        u.isWalking = true
        e.stepEnemyTurn(500)
        XCTAssertEqual(e.enemyStepPhase, 1)
        u.isWalking = false
        e.stepEnemyTurn(600)
        XCTAssertEqual(e.enemyStepPhase, 2)
        XCTAssertEqual(e.animResumeAtMs, 720)
    }

    func testPendingCallbackRunsOnlyAfterItsTimeAndOnlyOnce() {
        let e = make()
        var n = 0
        e.enemyStepPhase = 28
        e.animResumeAtMs = 1000
        e.pendingAnimCallback = { n += 1 }
        e.stepEnemyTurn(999)
        XCTAssertEqual(n, 0)
        e.stepEnemyTurn(1000)
        XCTAssertEqual(n, 1)
        XCTAssertNil(e.pendingAnimCallback)
        e.stepEnemyTurn(1001)
        XCTAssertEqual(n, 1)
    }

    func testScheduleResultsSkippedGoesStraightToPhase3() {
        let e = make()
        e.config.skipEnemyBattleAnim = true
        e.scheduleEnemyCombatResults([], 100, 9999, 110)
        XCTAssertEqual(e.enemyStepPhase, 3)
        XCTAssertEqual(e.animResumeAtMs, 210)
        XCTAssertNil(e.pendingEnemyResults)
    }

    func testScheduleResultsAnimatedWaitsForEffectEnd() {
        let e = make()
        e.config.skipEnemyBattleAnim = false
        e.activeEffectEndMs = 5000
        e.scheduleEnemyCombatResults([], 100, 1200, 110)
        XCTAssertEqual(e.enemyStepPhase, 27)
        XCTAssertEqual(e.animResumeAtMs, 5000)
        XCTAssertNotNil(e.pendingEnemyResults)
        e.activeEffectEndMs = 0
        e.scheduleEnemyCombatResults([], 100, 1200, 110)
        XCTAssertEqual(e.animResumeAtMs, 1200)
    }

    func testRestoreTargetsResetsDamageAnimation() {
        let e = make()
        let t = put(e, 0, id: 1, team: 0)
        t.activeAnimName = "DAMAGE"; t.animLoop = false
        e.activeEnemyDecision = EnemyAI.Decision()
        e.restoreEnemyActionTargets([CombatEngine.ActionResult(t)])
        XCTAssertEqual(t.activeAnimName, "STAND")
        XCTAssertTrue(t.animLoop)
    }

    func testEnemySpellImpactFlashesAndUsesSpeedScaledWait() {
        let e = make()
        e.config.skipEnemyBattleAnim = false
        e.config.gameSpeed = 2
        let t = put(e, 0, id: 1, team: 0)
        let r = CombatEngine.ActionResult(t)
        r.damage = 5
        e.lastTickMs = 10_000
        e.presentEnemySpellImpact([r])
        XCTAssertEqual(t.hitFlashUntilMs, 10_200)
        XCTAssertEqual(t.activeAnimName, "DAMAGE")
        XCTAssertEqual(t.animStartMs, 10_000)
        XCTAssertEqual(e.enemyStepPhase, 27)
        XCTAssertEqual(e.animResumeAtMs, 10_000 + 320 / 2)       // nobody died: 320 / speed
    }

    func testRequeueFt1EnemyMovedButNotActedGetsASecondStep() {
        let e = make()
        let u = put(e, 10, id: 30, team: 2)
        e.activeEnemyUnit = u
        e.activeEnemyDecision = EnemyAI.Decision()
        e.ft1EnemyFlags[ObjectIdentifier(u)] = [false, false]
        e.ft1DecisionOriginX = 1; e.ft1DecisionOriginY = 1
        u.mapX = 4; u.mapY = 1
        e.requeueFt1EnemyIfNeeded()
        XCTAssertEqual(e.ft1EnemyFlags[ObjectIdentifier(u)]!, [true, false])
        XCTAssertEqual(e.enemyQueue.count, 1)
        // second pass: it already moved and did not act, so it is not queued again
        e.enemyQueue.removeAll()
        e.ft1DecisionOriginX = 4
        e.requeueFt1EnemyIfNeeded()
        XCTAssertTrue(e.enemyQueue.isEmpty)
    }

    func testRequeueFt1EnemyAppliesFaceDirWhenItDidNotAct() {
        let e = make()
        let u = put(e, 10, id: 30, team: 2)
        let d = EnemyAI.Decision()
        d.faceDir = 3
        e.activeEnemyUnit = u
        e.activeEnemyDecision = d
        e.ft1EnemyFlags[ObjectIdentifier(u)] = [false, false]
        e.ft1DecisionOriginX = u.mapX; e.ft1DecisionOriginY = u.mapY
        e.requeueFt1EnemyIfNeeded()
        XCTAssertEqual(u.dir, 3)
        XCTAssertTrue(e.enemyQueue.isEmpty)
    }

    func testRequeueIgnoresUnitsWithoutFt1Flags() {
        let e = make()
        let u = put(e, 10, id: 30, team: 2)
        e.activeEnemyUnit = u
        e.activeEnemyDecision = EnemyAI.Decision()
        u.mapX = 9
        e.requeueFt1EnemyIfNeeded()
        XCTAssertTrue(e.enemyQueue.isEmpty)
    }
}
