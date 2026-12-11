import XCTest
@testable import FarlandCore

/// Step 5a-2: engine-free checks for the battlefield renderer (no sprite sheets or game data needed).
final class RendererBattlefieldTests: XCTestCase {
    private func make() -> GameEngine {
        GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
    }

    func testNoMapClearsToBackgroundColourAndSetsWorldOrigin() {
        let e = make()
        e.camX = 123.9
        e.camY = 45.2
        let r = SoftwareRenderer()
        r.fb = [UInt32](repeating: 0x12345678, count: 640 * 480)
        r.renderBattlefield(e, 0)
        XCTAssertEqual(r.fb[0], argb(-16117990))
        XCTAssertEqual(r.fb[640 * 480 - 1], argb(-16117990))
        XCTAssertEqual(r.worldLeft, 123)            // Java (int) cast truncates
        XCTAssertEqual(r.worldTop, 45)
        XCTAssertEqual(r.worldScaleX, 1)
        XCTAssertNil(r.dash)
    }

    func testKnockedOutAllyPredicate() {
        let u = FarlandCore.Unit()
        u.team = 0; u.unitId = 3; u.status = 1
        XCTAssertTrue(SoftwareRenderer.isKnockedOutAlly(u))
        u.unitId = 10
        XCTAssertFalse(SoftwareRenderer.isKnockedOutAlly(u), "only party members 1...9 lie down instead of vanishing")
        u.unitId = 3; u.status = 0
        XCTAssertFalse(SoftwareRenderer.isKnockedOutAlly(u))
        u.status = 1; u.team = 1
        XCTAssertFalse(SoftwareRenderer.isKnockedOutAlly(u))
    }

    func testEventPosedFallenPredicate() {
        // Android v1.0.28: FT1 chapter 8 T.T. is knocked out but script-posed, so it stays drawn outside battle.
        let e = make()
        let u = FarlandCore.Unit()
        u.team = 2; u.unitId = 9; u.status = FarlandCore.Unit.STATUS_DEAD
        e.state = .event
        XCTAssertFalse(SoftwareRenderer.isEventPosedFallen(e, u), "not posed by a script yet")
        u.startScriptedAnimation("DOWN_DAMAGE", false, 1000, false, false)
        XCTAssertTrue(u.eventPosed)
        XCTAssertTrue(SoftwareRenderer.isEventPosedFallen(e, u))
        for battle in [GameEngine.MasterState.battlePlayer, .battleAnim, .battleEnemy] {
            e.state = battle
            XCTAssertFalse(SoftwareRenderer.isEventPosedFallen(e, u), "battle corpses still vanish")
        }
        e.state = .event
        u.status = 0
        XCTAssertFalse(SoftwareRenderer.isEventPosedFallen(e, u))
        u.status = FarlandCore.Unit.STATUS_DEAD
        e.startUnitDeathFade(u, 2000, false)                     // a fresh battle death clears the latch
        XCTAssertFalse(u.eventPosed)
        XCTAssertFalse(SoftwareRenderer.isEventPosedFallen(e, u))
    }

    func testFullyFadedFrameIsBlackAfterNoMapRender() {
        let e = make()
        e.fadeAlpha = 1
        let r = SoftwareRenderer()
        r.renderBattlefield(e, 0)
        XCTAssertEqual(r.fb[100] & 0x00FF_FFFF, 0)
    }
}
