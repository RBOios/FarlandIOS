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
        // Android v1.0.53: the predicate is isPlayerControlled(), so a team-0 guest ally
        // (uid > 9) knocked out in a party slot lies down too, but not outside the slots.
        u.unitId = 23; u.slotIndex = 5
        XCTAssertTrue(SoftwareRenderer.isKnockedOutAlly(u), "guest ally in a party slot")
        u.slotIndex = 15
        XCTAssertFalse(SoftwareRenderer.isKnockedOutAlly(u), "guest outside the party slots")
        u.unitId = 3
        u.unitId = 3; u.status = 0
        XCTAssertFalse(SoftwareRenderer.isKnockedOutAlly(u))
        u.status = 1; u.team = 1
        XCTAssertFalse(SoftwareRenderer.isKnockedOutAlly(u))
    }

    func testEventFallenUnitPredicate() {
        // Android v1.0.28: FT1 chapter 8 T.T. is knocked out but script-posed, so it stays drawn outside battle.
        let e = make()
        let u = FarlandCore.Unit()
        u.team = 2; u.unitId = 10; u.status = FarlandCore.Unit.STATUS_DEAD
        e.state = .event
        XCTAssertFalse(SoftwareRenderer.isEventFallenUnit(e, u), "not posed by a script yet")
        u.startScriptedAnimation("DOWN_DAMAGE", false, 1000, false, false)
        XCTAssertTrue(u.eventPosed)
        XCTAssertTrue(SoftwareRenderer.isEventFallenUnit(e, u))
        for battle in [GameEngine.MasterState.battlePlayer, .battleAnim, .battleEnemy] {
            e.state = battle
            XCTAssertFalse(SoftwareRenderer.isEventFallenUnit(e, u), "battle corpses still vanish")
        }
        e.state = .event
        u.status = 0; u.curHp = 10
        XCTAssertFalse(SoftwareRenderer.isEventFallenUnit(e, u))
        u.curHp = 0                                              // HP 0 without the dead status still counts as fallen
        XCTAssertTrue(SoftwareRenderer.isEventFallenUnit(e, u))
        u.status = FarlandCore.Unit.STATUS_DEAD
        e.startUnitDeathFade(u, 2000, false)                     // a fresh battle death clears the latch
        XCTAssertFalse(u.eventPosed)
        XCTAssertFalse(SoftwareRenderer.isEventFallenUnit(e, u))
        // Android v1.0.32: a fallen named boss (FT1 Gant, uid 15) stays drawn in the cutscene even before SUB 21 poses it.
        let gant = FarlandCore.Unit()
        gant.team = 2; gant.unitId = 15; gant.status = FarlandCore.Unit.STATUS_DEAD
        XCTAssertFalse(gant.eventPosed)
        XCTAssertTrue(SoftwareRenderer.isEventFallenUnit(e, gant))
        e.state = .battlePlayer
        XCTAssertFalse(SoftwareRenderer.isEventFallenUnit(e, gant), "still vanishes in battle")
    }

    func testMoveYAtInterpolatesDisplacement() {
        // Android v1.0.30: T.T. clone depth follows the scripted clip's forward displacement.
        let anim = ApdSprite.Animation(name: "SHADOW1", steps: [
            ApdSprite.AnimStep(0, 100, 0, 0),
            ApdSprite.AnimStep(1, 100, 0, 64),
            ApdSprite.AnimStep(2, 100, 0, 64),
        ], triggerSfxId: -1)
        XCTAssertEqual(ApdSprite.moveYAt(nil, 50, false), 0)
        XCTAssertEqual(ApdSprite.moveYAt(anim, 0, false), 0)
        XCTAssertEqual(ApdSprite.moveYAt(anim, 50, false), 0)
        XCTAssertEqual(ApdSprite.moveYAt(anim, 150, false), 32)
        XCTAssertEqual(ApdSprite.moveYAt(anim, 200, false), 64)
        XCTAssertEqual(ApdSprite.moveYAt(anim, 10000, false), 64)   // holds the last step
        XCTAssertEqual(ApdSprite.moveYAt(anim, 450, true), 32)      // loops over totalDurationMs
    }

    func testMoveAndDirectAttackHighlightsAreHighContrast() {
        // Android v1.0.31: vivid blue move tiles (0xFF1E88FF @155) and vivid red directly-
        // attackable enemies (0xFFFF3333 @175) in MOVE_SELECT, originalUi or not; in
        // ATTACK_SELECT enemy tiles stay vivid red and empty reach tiles are lighter red.
        let e = make()
        let map = Fm2Map.synthetic(grid: 7) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        e.currentMap = map
        e.state = .battlePlayer
        e.config.originalUi = true
        let p = map.tileToMapPixel(2, 2)
        e.camX = Float(p.x - 320)
        e.camY = Float(p.y - 240)
        e.cursorX = 6; e.cursorY = 6
        e.moveHighlightTiles = [[2, 2]]
        e.actionHighlightTiles = [[3, 2]]
        e.battleSub = .moveSelect
        let r = SoftwareRenderer()
        r.renderBattlefield(e, 0)
        // Blended over the background 0xFF0A0F1A by drawIsoDiamond's alpha formula.
        XCTAssertEqual(r.fb[240 * 640 + 320], 0xFF16_58A4)     // blue move tile centre
        XCTAssertEqual(r.fb[256 * 640 + 352], 0xFFB1_272A)     // red enemy tile centre (+32, +16)

        let enemy = FarlandCore.Unit()
        enemy.unitId = 30; enemy.team = 2; enemy.curHp = 10; enemy.maxHp = 10
        enemy.mapX = 3; enemy.mapY = 2
        e.units[10] = enemy
        e.moveHighlightTiles = nil
        e.actionHighlightTiles = [[3, 2], [4, 2]]
        e.battleSub = .attackSelect
        r.renderBattlefield(e, 0)
        XCTAssertEqual(r.fb[256 * 640 + 352], 0xFFB1_272A)     // enemy tile: vivid red
        XCTAssertEqual(r.fb[272 * 640 + 384], 0xFF73_2B31)     // empty reach tile: 0xFFFF5252 @110
    }

    func testFullyFadedFrameIsBlackAfterNoMapRender() {
        let e = make()
        e.fadeAlpha = 1
        let r = SoftwareRenderer()
        r.renderBattlefield(e, 0)
        XCTAssertEqual(r.fb[100] & 0x00FF_FFFF, 0)
    }
}
