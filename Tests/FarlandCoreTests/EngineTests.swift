import XCTest
@testable import FarlandCore

final class EngineTests: XCTestCase {
    // Vectors produced by a literal Python port of Java CombatRandom (seed 167/19960/5150).
    func testCombatRandomRawSequence() {
        let expected = [63442, 45013, 46459, 17256, 74373, 43728, 38396, 75925, 52896, 39717,
                        35345, 56350, 71157, 53485, 26187, 47907, 54644, 51874, 33047, 59044,
                        49340, 55608, 37391, 7046, 81138, 59551, 49466, 61248, 45556, 43514,
                        26507, 52353, 32537, 51572, 40903, 47000, 39493, 66562, 42705, 32825]
        let r = CombatRandom()
        XCTAssertEqual(expected.map { _ in r.nextInt(0) }, expected)
    }

    func testCombatRandomModuloAndReset() {
        let r = CombatRandom()
        XCTAssertEqual(r.nextInt(100), 63442 % 100)
        XCTAssertEqual(r.nextInt(7), 45013 % 7)
        r.reset()
        XCTAssertEqual(r.nextInt(-5), 63442)   // n <= 0 returns the raw sum
    }

    func testCalcDirectionAndManhattan() {
        XCTAssertEqual(Pathfinder.calcDirection(5, 5, 5, 8), 0)   // down
        XCTAssertEqual(Pathfinder.calcDirection(5, 5, 9, 6), 1)   // right
        XCTAssertEqual(Pathfinder.calcDirection(5, 5, 1, 6), 2)   // left
        XCTAssertEqual(Pathfinder.calcDirection(5, 5, 5, 2), 3)   // up
        XCTAssertEqual(Pathfinder.calcDirection(5, 5, 7, 7), 0)   // |dy| == |dx| falls to the vertical branch
        XCTAssertEqual(Pathfinder.manhattan(1, 2, 4, -2), 7)
        XCTAssertTrue(Pathfinder.isOnAxis(3, 3, 3, 9, 0))
        XCTAssertFalse(Pathfinder.isOnAxis(3, 3, 4, 9, 0))
        XCTAssertTrue(Pathfinder.isOnAxis(3, 3, 9, 3, 1))
    }

    func testMoveMapPathWalksParentsBackToStart() {
        let m = Pathfinder.MoveMap(4)
        m.cost[0] = 0; m.cost[1] = 3; m.cost[5] = 6
        m.parent[1] = 0; m.parent[5] = 1
        XCTAssertEqual(m.getPath(1, 1), [[0, 0], [1, 0], [1, 1]])
        XCTAssertTrue(m.getPath(2, 2).isEmpty)       // unreachable
        XCTAssertFalse(m.canReach(-1, 0))
        XCTAssertFalse(m.canReach(4, 0))
    }

    func testGameConfigDefaultsAndCycles() {
        let c = GameConfig()
        XCTAssertEqual(c.getUiScaleName(), "크게 (기본)")
        c.cycleUiScale(); XCTAssertEqual(c.uiScale, 1.15)
        c.cycleUiScale(); XCTAssertEqual(c.uiScale, 0.88)
        c.cycleUiScale(); XCTAssertEqual(c.uiScale, 1.0)
        XCTAssertEqual(c.getPadOpacityName(), "72%")
        c.cyclePadOpacity(); XCTAssertEqual(c.virtualPadOpacity, 0.9)
        c.cyclePadScale(); XCTAssertEqual(c.padScale, 1.45)
    }

    private final class MemPrefs: PlatformBridge {
        var store: [String: String] = [:]
        var audio: AudioBridge { fatalError() }
        var cacheDir: URL { URL(fileURLWithPath: NSTemporaryDirectory()) }
        var isAndroid: Bool { false }
        func getPreference(_ key: String, _ d: String) -> String { store[key] ?? d }
        func setPreference(_ key: String, _ v: String) { store[key] = v }
        func getSaveDir(_ v: GameVfs.GameVersion) -> URL { cacheDir }
        func requestExit() {}
        func requestPickGameData(_ v: GameVfs.GameVersion, _ f: Bool) {}
        func showToast(_ m: String) {}
    }

    func testGameConfigRoundTripAndClamping() {
        let p = MemPrefs()
        let a = GameConfig()
        a.gameSpeed = 3; a.zoomMode = 2; a.voiceMode = false; a.uiScale = 1.15; a.walkBeforeAction = true
        a.save(p)
        XCTAssertEqual(p.store["uiScale"], "1.15")
        XCTAssertEqual(p.store["walkBeforeAction"], "true")   // Android v1.0.37 persists it
        let b = GameConfig(); b.load(p)
        XCTAssertTrue(b.walkBeforeAction)
        XCTAssertEqual(b.gameSpeed, 3); XCTAssertEqual(b.zoomMode, 2)
        XCTAssertFalse(b.voiceMode); XCTAssertEqual(b.uiScale, 1.15)

        p.store["gameSpeed"] = "99"; p.store["r2Speed"] = "x"; p.store["padScale"] = "9.0"
        let c = GameConfig(); c.load(p)
        XCTAssertEqual(c.gameSpeed, 3)      // clamped
        XCTAssertEqual(c.r2Speed, 2)        // unparsable -> keeps default
        XCTAssertEqual(c.padScale, 1.55)    // clamped
        XCTAssertTrue(c.virtualGamepadEnabled)   // persisted as "true" by a.save(p); stored value wins over the platform default
    }
}
