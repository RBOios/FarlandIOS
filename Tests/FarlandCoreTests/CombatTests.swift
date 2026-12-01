import XCTest
@testable import FarlandCore

/// Needs real data: FT1_ZIP=... FT2_ZIP=... swift test --filter CombatRealDataTests
final class CombatRealDataTests: XCTestCase {
    private func world(_ key: String) throws -> (GameData, Fm2Map, GameVfs) {
        guard let path = ProcessInfo.processInfo.environment[key] else { throw XCTSkip("\(key) not set") }
        let vfs = try GameVfs(source: URL(fileURLWithPath: path), cacheDir: nil)
        let gd = GameData.load(vfs, hard: false, newData: false)
        let map = try XCTUnwrap(Fm2Map.load(vfs, 1))
        return (gd, map, vfs)
    }

    /// Two adjacent walkable tiles on the same level.
    private func adjacentPair(_ map: Fm2Map) -> (Int, Int, Int, Int)? {
        for y in 0..<map.gridSize { for x in 0..<(map.gridSize - 1) {
            if let a = map.getTile(x, y), let b = map.getTile(x + 1, y),
               a.blockA == 0, b.blockA == 0, a.terrain > 0, b.terrain > 0, a.height == b.height { return (x, y, x + 1, y) }
        } }
        return nil
    }

    private func mk(_ id: Int, _ team: Int, _ x: Int, _ y: Int, hp: Int = 60) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.unitId = id; u.team = team; u.raceId = 1; u.level = 5
        u.maxHp = hp; u.curHp = hp; u.maxMp = 20; u.curMp = 20
        u.baseAtk = 30; u.baseDef = 10; u.baseInt = 10; u.baseMdef = 10; u.baseAgi = 20
        u.mapX = x; u.mapY = y
        return u
    }

    func testPhysicalIsDeterministicAfterReset() throws {
        for key in ["FT1_ZIP", "FT2_ZIP"] {
            guard ProcessInfo.processInfo.environment[key] != nil else { continue }
            let (gd, map, _) = try world(key)
            let (ax, ay, bx, by) = try XCTUnwrap(adjacentPair(map))
            var outcomes: [[Int]] = []
            for _ in 0..<2 {
                let ce = CombatEngine()
                ce.resetRandom()
                let a = mk(1, 0, ax, ay), b = mk(20, 2, bx, by)
                let r = ce.executePhysical(map, gd, a, b, nil, false)
                outcomes.append([r.damage, r.missed ? 1 : 0, r.critical ? 1 : 0, b.curHp, b.dir, a.dir])
            }
            XCTAssertEqual(outcomes[0], outcomes[1], key)
        }
    }

    func testForecastBounds() throws {
        for key in ["FT1_ZIP", "FT2_ZIP"] {
            guard ProcessInfo.processInfo.environment[key] != nil else { continue }
            let (gd, map, _) = try world(key)
            let (ax, ay, bx, by) = try XCTUnwrap(adjacentPair(map))
            let a = mk(1, 0, ax, ay), b = mk(20, 2, bx, by)
            let f = CombatEngine().forecastPhysical(map, gd, a, b, nil)
            XCTAssertGreaterThanOrEqual(f.predictedDamage, 1)
            XCTAssertTrue((0...100).contains(f.hitPercent))
            XCTAssertTrue((0...100).contains(f.critPercent))
            XCTAssertNotNil(f.facingLabel)
        }
    }

    func testEnemyAIAttacksAdjacentPlayer() throws {
        for key in ["FT1_ZIP", "FT2_ZIP"] {
            guard ProcessInfo.processInfo.environment[key] != nil else { continue }
            let (gd, map, _) = try world(key)
            let (ax, ay, bx, by) = try XCTUnwrap(adjacentPair(map))
            let player = mk(1, 0, ax, ay), enemy = mk(20, 2, bx, by)
            let d = EnemyAI().decide(map, gd, enemy, [player, enemy], CombatEngine(), nil)
            XCTAssertTrue(d.attackTarget === player || d.castMagic != nil, "enemy should act on the adjacent player")
        }
    }

    func testLevelUpConsumesRngAndRaisesLevel() throws {
        for key in ["FT1_ZIP", "FT2_ZIP"] {
            guard ProcessInfo.processInfo.environment[key] != nil else { continue }
            let (gd, _, _) = try world(key)
            let p = mk(1, 0, 0, 0)
            p.level = 1; p.exp = 0
            let msgs = CombatEngine().awardExpAndLevelUp(gd, p, 100)
            XCTAssertEqual(p.level, 2)
            XCTAssertTrue(msgs.first?.contains("레벨 2") == true)
        }
    }
}

final class CombatPureTests: XCTestCase {
    func testClamp() {
        XCTAssertEqual(CombatEngine.clamp(150, 1, 100), 100)
        XCTAssertEqual(CombatEngine.clamp(-4, 1, 100), 1)
        XCTAssertEqual(CombatEngine.clamp(42, 1, 100), 42)
    }

    func testExpGainFormulaWithoutGameData() {
        // Uses the gd == nil path: baseExp 15, boss id 10 (so ordinary units get x2), level diff 0.
        let p = FarlandCore.Unit(); p.unitId = 1; p.team = 0; p.level = 5
        let e = FarlandCore.Unit(); e.unitId = 20; e.team = 2; e.level = 5; e.maxHp = 100; e.raceId = 1
        let ce = CombatEngine()
        // damage 50 of 100 -> 7 (50*15/100); x2 = 14; level factor max(10,100)=100 -> 14
        XCTAssertEqual(ce.calculateExpGain(nil, p, e, 50, false, false, 0, nil), 14)
        // kill adds baseExp before the doubling: (7+15)*2 = 44
        XCTAssertEqual(ce.calculateExpGain(nil, p, e, 50, true, false, 0, nil), 44)
        // minimal path: 7 halved twice -> 3 then 1
        XCTAssertEqual(ce.calculateExpGain(nil, p, e, 50, false, true, 2, nil), 1)
        let cheat = CheatState(); cheat.expMultiplier5x = true
        XCTAssertEqual(ce.calculateExpGain(nil, p, e, 50, false, false, 0, cheat), 70)
    }
}

final class SpellEffectPureTests: XCTestCase {
    func testUsesBattleRandomTables() {
        for id in [12, 19, 26, 83] { XCTAssertTrue(SpellEffectSequence.usesBattleRandom(true, id), "FT2 \(id)") }
        for id in [12, 19, 35, 47, 64] { XCTAssertTrue(SpellEffectSequence.usesBattleRandom(false, id), "FT1 \(id)") }
        XCTAssertFalse(SpellEffectSequence.usesBattleRandom(true, 35))
        XCTAssertFalse(SpellEffectSequence.usesBattleRandom(false, 26))
        XCTAssertFalse(SpellEffectSequence.usesBattleRandom(false, 1))
    }
}
