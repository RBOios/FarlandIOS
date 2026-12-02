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
