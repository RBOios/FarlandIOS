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
        // Report 2026-12-13: Aid/Earth/Healing on a full-HP target earns no EXP, as in the original.
        for id in [22, 32, 40] {
            XCTAssertFalse(GameEngine.spellResultEarnsExp(magicId: id, damage: 0, missed: false))
            XCTAssertTrue(GameEngine.spellResultEarnsExp(magicId: id, damage: -12, missed: false))
        }
        XCTAssertTrue(GameEngine.spellResultEarnsExp(magicId: 3, damage: 0, missed: false))   // buffs still earn
        XCTAssertFalse(GameEngine.spellResultEarnsExp(magicId: 40, damage: -12, missed: true))
    }

    func testOrderMayTargetAlliesButNotCaster() {
        // Report 2026-12-13: 오더 (id 31) was unusable with only allies present.
        let e = make()
        let caster = put(e, 0, id: 9, team: 0)
        let ally = put(e, 1, id: 1, team: 0)
        let enemy = put(e, 10, id: 30, team: 2)
        let order = GameData.MagicDef(id: 31, name: "오더", shortTag: "", desc: "", learnLevel: 1, mpCost: 1,
                                      elemFW: 0, elemWE: 0, elemLD: 0, minRange: 1, maxRange: 3,
                                      apdName: "", wavName: "", targetSide: 0, aoeType: 0, learnMask: 0)
        XCTAssertTrue(GameEngine.spellEffectTargetFilter(order, caster, ally))
        XCTAssertTrue(GameEngine.spellEffectTargetFilter(order, caster, enemy))
        XCTAssertFalse(GameEngine.spellEffectTargetFilter(order, caster, caster))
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
