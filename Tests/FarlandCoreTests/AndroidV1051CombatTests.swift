import XCTest
@testable import FarlandCore

/// Android v1.0.49~v1.0.51 transplant, combat/data branch.
/// v1.0.49: status tables (4=석화, 5=냉동, 7=매료, 8=마비), FT1 #53 나이트메어 sleep-only vs
/// FT2 #53 다크포스 random table, Melt (#2) cures 냉동 only, buff notes show the actual gain
/// (+N / 최대!), FT1 special status spells (#78/#82/#84~#89), flyers cross blockB obstacles
/// but cannot land on them, FLY_FULL stride synthesis + FLY/RUN animation fallbacks,
/// Unit.forceEventShadow.
/// v1.0.51: Unit.reviveToBattle — Resurrection (#41/#69), Sacrifice (#64) and revive items
/// (각성제/깨어나는 약/보드카/브랜디/엘릭서/에리쿠사) wake a knocked-out ally with pose, alpha
/// and move/action flags restored; 보드카/브랜디 thaw 냉동; Elixir cures status on the living.
final class AndroidV1051CombatTests: XCTestCase {

    /// Synthetic data: race 1 walks (terrain 0 impassable), race 2 flies (terrain 0 cost 5).
    private func makeData(ft2: Bool) throws -> GameData {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-v1051-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let dataDir = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try Data([0]).write(to: dataDir.appendingPathComponent(ft2 ? "event00.dat" : "event01.dat"))
        func put16(_ b: inout [UInt8], _ off: Int, _ v: Int) {
            b[off] = UInt8(truncatingIfNeeded: v)
            b[off + 1] = UInt8(truncatingIfNeeded: v >> 8)
        }
        var race = [UInt8](repeating: 0, count: 86 * 3)
        for i in 1...2 {
            let o = i * 86
            put16(&race, o + 58, 4)     // jumpUp (v[19])
            put16(&race, o + 60, 4)     // jumpDown (v[20])
            put16(&race, o + 62, i == 2 ? 5 : 99)   // terrain 0 cost (v[21]): flyer vs walker
            for k in 1..<8 { put16(&race, o + 62 + k * 2, 5) }
        }
        try Data(race).write(to: dataDir.appendingPathComponent("race.dat"))
        let vfs = try GameVfs(source: root, cacheDir: nil)
        let gd = GameData.load(vfs, hard: false, newData: false)
        XCTAssertEqual(gd.version, ft2 ? .ft2 : .ft1)
        return gd
    }

    private func unit(_ id: Int, _ team: Int, _ x: Int, _ y: Int) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.unitId = id; u.team = team; u.raceId = 1; u.level = 5
        u.maxHp = 50; u.curHp = 50; u.maxMp = 30; u.curMp = 30
        u.baseAtk = 20; u.baseDef = 5; u.baseInt = 200; u.baseMdef = 5; u.baseAgi = 200
        u.mapX = x; u.mapY = y; u.visible = true
        return u
    }

    /// Generic enemy (FT1 id 10 / FT2 id 8, so not boss-immune) that always fails status checks
    /// against the default caster and survives the damage.
    private func enemy(ft2: Bool, _ x: Int = 4, _ y: Int = 3) -> FarlandCore.Unit {
        let u = unit(ft2 ? 8 : 10, 2, x, y)
        u.maxHp = 9999; u.curHp = 9999; u.baseMdef = 0; u.baseDef = 0; u.baseAgi = 1
        return u
    }

    private func magic(_ id: Int, targetSide: Int = 0, aoeType: Int = 0) -> GameData.MagicDef {
        GameData.MagicDef(id: id, name: "마법\(id)", shortTag: "", desc: "", learnLevel: 1,
                          mpCost: 1, elemFW: 0, elemWE: 0, elemLD: 0,
                          minRange: 1, maxRange: 3, apdName: "", wavName: "",
                          targetSide: targetSide, aoeType: aoeType, learnMask: 0)
    }

    private func item(_ id: Int, hp: Int = 0, mp: Int = 0,
                      specialMagicId: Int = 0, specialParam2: Int = 0) -> GameData.ItemDef {
        var v = [Int](repeating: 0, count: 18)
        v[1] = hp; v[2] = mp; v[13] = 3
        v[14] = specialMagicId; v[16] = specialParam2
        return GameData.ItemDef(id: id, name: "아이템\(id)", desc: "", v: v)
    }

    private func cast(_ ce: CombatEngine, _ gd: GameData, _ caster: FarlandCore.Unit,
                      _ id: Int, _ target: FarlandCore.Unit,
                      targetSide: Int = 0) -> CombatEngine.ActionResult {
        caster.curMp = 30
        let results = ce.executeMagic(nil, gd, caster, magic(id, targetSide: targetSide),
                                      target.mapX, target.mapY, [caster, target], nil)
        XCTAssertEqual(results.count, 1, "magic \(id)")
        return results[0]
    }

    // MARK: v1.0.51 reviveToBattle / forceEventShadow

    func testReviveToBattleRestoresHeroAndClampsHp() {
        let hero = unit(1, 0, 3, 3)
        XCTAssertFalse(hero.forceEventShadow)
        hero.status = Unit.STATUS_DEAD; hero.curHp = 0; hero.visible = false
        hero.canMove = false; hero.canAct = false; hero.turnHeldByStatus = true
        hero.activeAnimName = "DOWN2"; hero.animLoop = false
        hero.dyingStartMs = 10; hero.dyingUntilMs = 20; hero.hitFlashUntilMs = 30
        hero.spriteAlpha = 0.3
        hero.reviveToBattle(999)
        XCTAssertEqual(hero.status, Unit.STATUS_NORMAL)
        XCTAssertEqual(hero.curHp, hero.maxHp)
        XCTAssertTrue(hero.visible)
        XCTAssertEqual(hero.activeAnimName, "STAND")
        XCTAssertTrue(hero.animLoop)
        XCTAssertTrue(hero.canMove); XCTAssertTrue(hero.canAct)
        XCTAssertFalse(hero.turnHeldByStatus)
        XCTAssertEqual(hero.dyingStartMs, 0); XCTAssertEqual(hero.dyingUntilMs, 0)
        XCTAssertEqual(hero.hitFlashUntilMs, 0)
        XCTAssertEqual(hero.spriteAlpha, 1)

        // Non-player units keep their spent flags (Java: only isPlayerControlled restores them).
        let foe = enemy(ft2: false)
        foe.status = Unit.STATUS_DEAD; foe.curHp = 0
        foe.canMove = false; foe.canAct = false; foe.turnHeldByStatus = true
        foe.reviveToBattle(0)
        XCTAssertEqual(foe.curHp, 1)   // clamped to at least 1
        XCTAssertFalse(foe.canMove); XCTAssertFalse(foe.canAct); XCTAssertTrue(foe.turnHeldByStatus)
    }

    func testStatusTextMatchesOriginalCodes() {
        let u = FarlandCore.Unit()
        let expected = [0: "정상", 1: "기절", 2: "독", 3: "잠", 4: "석화",
                        5: "냉동", 6: "침묵", 7: "매료", 8: "마비", 11: "비행"]
        for (code, text) in expected {
            u.status = code
            XCTAssertEqual(u.getStatusText(), text, "status \(code)")
        }
        u.status = 9; XCTAssertEqual(u.getStatusText(), "상태9")
        u.ft2Unit = true
        XCTAssertEqual(u.getStatusText(), "불가시")
        u.status = 10; XCTAssertEqual(u.getStatusText(), "준민")
    }

    // MARK: v1.0.49 Melt / buffs

    func testMeltCuresFreezeOnly() throws {
        let gd = try makeData(ft2: false)
        let ce = CombatEngine()
        let caster = unit(1, 0, 3, 3)
        let ally = unit(2, 0, 4, 3)
        ally.status = Unit.STATUS_PETRIFY   // 5 = 냉동
        ally.canMove = false; ally.canAct = false; ally.turnHeldByStatus = true
        let cured = cast(ce, gd, caster, 2, ally, targetSide: 1)
        XCTAssertEqual(ally.status, Unit.STATUS_NORMAL)
        XCTAssertEqual(cured.note, "냉동 해제!")
        XCTAssertTrue(ally.canMove); XCTAssertTrue(ally.canAct)

        ally.status = Unit.STATUS_FREEZE    // 8 = 마비: Melt must NOT cure it
        let missed = cast(ce, gd, caster, 2, ally, targetSide: 1)
        XCTAssertEqual(ally.status, Unit.STATUS_FREEZE)
        XCTAssertTrue(missed.missed)
        XCTAssertTrue(missed.grantsSupportExpOnMiss)

        // Forecast follows execution.
        let melt = magic(2, targetSide: 1)
        let fcMiss = ce.forecastMagic(nil, gd, caster, melt, ally.mapX, ally.mapY, [caster, ally], nil)
        XCTAssertEqual(fcMiss?.entries.first?.effectNote, "효과 없음")
        ally.status = Unit.STATUS_PETRIFY
        let fcCure = ce.forecastMagic(nil, gd, caster, melt, ally.mapX, ally.mapY, [caster, ally], nil)
        XCTAssertEqual(fcCure?.entries.first?.effectNote, "냉동 해제")
    }

    func testBuffNotesShowActualGainAndCap() throws {
        let gd = try makeData(ft2: false)
        let ce = CombatEngine()
        let caster = unit(1, 0, 3, 3)
        let ally = unit(2, 0, 4, 3)
        ally.baseAtk = 40; ally.buffAtk = 18        // FT1 cap 20, inc 5 -> +2 then 최대
        XCTAssertEqual(cast(ce, gd, caster, 3, ally, targetSide: 1).note, "공격력 +2")
        XCTAssertEqual(ally.buffAtk, 20)
        XCTAssertEqual(cast(ce, gd, caster, 3, ally, targetSide: 1).note, "공격력 최대!")
        ally.baseAgi = 40; ally.buffAgi = 20        // cap 20 already
        XCTAssertEqual(cast(ce, gd, caster, 21, ally, targetSide: 1).note, "민첩 최대!")
        ally.baseDef = 30                            // inc 4, cap 15
        XCTAssertEqual(cast(ce, gd, caster, 33, ally, targetSide: 1).note, "방어력 +4")
        ally.baseMdef = 30
        XCTAssertEqual(cast(ce, gd, caster, 44, ally, targetSide: 1).note, "마항력 +4")

        // FT2 Heat Blade cap is baseAtk/4.
        let gd2 = try makeData(ft2: true)
        ally.baseAtk = 40; ally.buffAtk = 9
        XCTAssertEqual(cast(ce, gd2, caster, 3, ally, targetSide: 1).note, "공격력 +1")
        XCTAssertEqual(ally.buffAtk, 10)
    }

    // MARK: v1.0.49 charm / cold / shock / secondary ailments

    func testCharm52AndFt1Canon88ButFt2CanonDamages() throws {
        let ce = CombatEngine()
        let gd1 = try makeData(ft2: false)
        let caster = unit(1, 0, 3, 3)
        let foe = enemy(ft2: false)
        XCTAssertEqual(cast(ce, gd1, caster, 52, foe).note, "매료!")
        XCTAssertEqual(foe.status, Unit.STATUS_CONFUSE)
        foe.status = Unit.STATUS_NORMAL
        XCTAssertEqual(cast(ce, gd1, caster, 88, foe).note, "매료!")
        XCTAssertEqual(foe.status, Unit.STATUS_CONFUSE)

        let gd2 = try makeData(ft2: true)
        let foe2 = enemy(ft2: true)
        let hit = cast(ce, gd2, caster, 88, foe2)
        XCTAssertGreaterThan(hit.damage, 0)
        XCTAssertNotEqual(foe2.status, Unit.STATUS_CONFUSE)

        // Forecast: FT1 #88 is a support (charm) card, FT2 #88 is a damage card.
        foe.status = Unit.STATUS_NORMAL
        let fc1 = ce.forecastMagic(nil, gd1, caster, magic(88), foe.mapX, foe.mapY, [caster, foe], nil)
        XCTAssertEqual(fc1?.entries.first?.effectNote, "매료 부여 시도")
        let fc2 = ce.forecastMagic(nil, gd2, caster, magic(88), foe2.mapX, foe2.mapY, [caster, foe2], nil)
        XCTAssertEqual(fc2?.isSupport, false)
        XCTAssertGreaterThan(fc2?.entries.first?.amount ?? 0, 0)
    }

    func testColdShockAndSecondaryStatusTables() throws {
        let ce = CombatEngine()
        let caster = unit(1, 0, 3, 3)
        let gd1 = try makeData(ft2: false)
        let foe = enemy(ft2: false)
        // (magic id, expected status, expected note) — rolls always succeed vs this foe.
        let ft1Cases: [(Int, Int, String)] = [
            (78, Unit.STATUS_PETRIFY, "냉동!"),    // FT1 cold cannon
            (84, Unit.STATUS_PETRIFY, "냉동!"),
            (86, Unit.STATUS_FREEZE, "마비!"),     // FT1 shock cannon
            (89, Unit.STATUS_FREEZE, "마비!"),
            (85, Unit.STATUS_POISON, "중독!"),     // FT1 Earth Cannon
            (87, Unit.STATUS_PARALYZE, "석화!"),   // FT1 Petro Cannon: status 4, not 5
            (50, Unit.STATUS_PARALYZE, "석화!"),   // Petro Cloud
            (5, Unit.STATUS_FREEZE, "마비!"),      // Flash
            (11, Unit.STATUS_PETRIFY, "냉동!"),    // shared cold spell
            (74, Unit.STATUS_FREEZE, "마비!"),     // shared shock spell
        ]
        for (id, status, note) in ft1Cases {
            foe.status = Unit.STATUS_NORMAL; foe.curHp = foe.maxHp
            XCTAssertEqual(cast(ce, gd1, caster, id, foe).note, note, "FT1 magic \(id)")
            XCTAssertEqual(foe.status, status, "FT1 magic \(id)")
        }
        // FT2-only cold/shock ids do nothing extra in FT1, and vice versa.
        foe.status = Unit.STATUS_NORMAL; foe.curHp = foe.maxHp
        _ = cast(ce, gd1, caster, 19, foe)
        XCTAssertEqual(foe.status, Unit.STATUS_NORMAL)

        let gd2 = try makeData(ft2: true)
        let foe2 = enemy(ft2: true)
        for (id, status, note) in [(19, Unit.STATUS_PETRIFY, "냉동!"),
                                   (26, Unit.STATUS_FREEZE, "마비!")] {
            foe2.status = Unit.STATUS_NORMAL; foe2.curHp = foe2.maxHp
            XCTAssertEqual(cast(ce, gd2, caster, id, foe2).note, note, "FT2 magic \(id)")
            XCTAssertEqual(foe2.status, status, "FT2 magic \(id)")
        }
        foe2.status = Unit.STATUS_NORMAL; foe2.curHp = foe2.maxHp
        _ = cast(ce, gd2, caster, 78, foe2)   // FT1-only cannon: damage only in FT2
        XCTAssertEqual(foe2.status, Unit.STATUS_NORMAL)
    }

    func testNightmareFt1SleepOnlyDarkForceFt2Random() throws {
        let ce = CombatEngine()
        let caster = unit(1, 0, 3, 3)
        let gd1 = try makeData(ft2: false)
        let foe = enemy(ft2: false)
        ce.resetRandom()
        for _ in 0..<20 {
            foe.status = Unit.STATUS_NORMAL; foe.curHp = foe.maxHp
            XCTAssertEqual(cast(ce, gd1, caster, 53, foe).note, "수면!")
            XCTAssertEqual(foe.status, Unit.STATUS_SLEEP)   // never 냉동(5)/마비(8)
        }

        let gd2 = try makeData(ft2: true)
        let foe2 = enemy(ft2: true)
        ce.resetRandom()
        var seen = Set<Int>()
        for _ in 0..<40 {
            foe2.status = Unit.STATUS_NORMAL; foe2.curHp = foe2.maxHp
            let r = cast(ce, gd2, caster, 53, foe2)
            seen.insert(foe2.status)
            if foe2.status != Unit.STATUS_NORMAL {
                XCTAssertEqual(r.note, foe2.getStatusText() + "!")
            }
        }
        // Deterministic RNG: the 7-way table produces every ailment within 40 casts.
        XCTAssertTrue(seen.isSuperset(of: [2, 3, 4, 5, 6, 7, 8]), "seen \(seen)")
    }

    // MARK: v1.0.51 revive magic / items

    func testResurrectionAndSacrificeReviveWithTurnFlags() throws {
        let gd = try makeData(ft2: false)
        let ce = CombatEngine()
        let caster = unit(1, 0, 3, 3)
        caster.baseInt = 40
        let dead = unit(2, 0, 4, 3)
        dead.status = Unit.STATUS_DEAD; dead.curHp = 0; dead.visible = false
        dead.canMove = false; dead.canAct = false; dead.turnHeldByStatus = true
        dead.activeAnimName = "DOWN2"; dead.spriteAlpha = 0.2
        let r = cast(ce, gd, caster, 41, dead, targetSide: 1)
        XCTAssertEqual(r.note, "부활!")
        XCTAssertEqual(dead.curHp, 20)   // effInt/2
        XCTAssertEqual(r.damage, -20)
        XCTAssertTrue(dead.canMove); XCTAssertTrue(dead.canAct)
        XCTAssertFalse(dead.turnHeldByStatus)
        XCTAssertEqual(dead.activeAnimName, "STAND")
        XCTAssertEqual(dead.spriteAlpha, 1)
        XCTAssertTrue(dead.visible)

        // Sacrifice: dead ally revives, frozen living ally is cured and gets its turn back.
        dead.status = Unit.STATUS_DEAD; dead.curHp = 0
        dead.canMove = false; dead.canAct = false; dead.turnHeldByStatus = true
        let hurt = unit(3, 0, 5, 3)
        hurt.curHp = 10; hurt.status = Unit.STATUS_PETRIFY
        hurt.canMove = false; hurt.canAct = false; hurt.turnHeldByStatus = true
        caster.curMp = 30
        let results = ce.executeMagic(nil, gd, caster, magic(64, targetSide: 1, aoeType: 4),
                                      caster.mapX, caster.mapY, [caster, dead, hurt], nil)
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(caster.curHp, 0)
        XCTAssertEqual(caster.status, Unit.STATUS_DEAD)
        XCTAssertEqual(dead.curHp, 20)
        XCTAssertTrue(dead.canMove); XCTAssertTrue(dead.canAct)
        XCTAssertEqual(hurt.status, Unit.STATUS_NORMAL)
        XCTAssertEqual(hurt.curHp, 30)
        XCTAssertTrue(hurt.canMove); XCTAssertTrue(hurt.canAct)
        XCTAssertFalse(hurt.turnHeldByStatus)
    }

    func testReviveItemsElixirAndThaw() throws {
        let gd = try makeData(ft2: false)
        let ce = CombatEngine()
        let user = unit(1, 0, 3, 3)

        // Elixir (specialParam2 == 1) revives and restores MP.
        let dead = unit(2, 0, 4, 3)
        dead.status = Unit.STATUS_DEAD; dead.curHp = 0; dead.curMp = 0
        dead.canMove = false; dead.canAct = false; dead.turnHeldByStatus = true
        let elixir = item(183, hp: 999, mp: 999, specialParam2: 1)
        let r1 = ce.executeConsumableItem(gd, user, dead, elixir)
        XCTAssertEqual(r1?.note, "부활!")
        XCTAssertEqual(dead.curHp, dead.maxHp)
        XCTAssertEqual(dead.curMp, dead.maxMp)
        XCTAssertEqual(r1?.mpRestore, 30)
        XCTAssertTrue(dead.canMove); XCTAssertTrue(dead.canAct)

        // Plain revive item still wakes with turn flags (pre-existing iOS behaviour).
        dead.status = Unit.STATUS_DEAD; dead.curHp = 0
        dead.canMove = false; dead.canAct = false
        let r2 = ce.executeConsumableItem(gd, user, dead, item(7, hp: 20, specialMagicId: 69))
        XCTAssertEqual(r2?.note, "부활!")
        XCTAssertEqual(dead.curHp, 20)
        XCTAssertTrue(dead.canMove); XCTAssertTrue(dead.canAct)

        // 보드카(#8) thaws 냉동 and still heals HP/MP.
        let frozen = unit(3, 0, 5, 3)
        frozen.status = Unit.STATUS_PETRIFY; frozen.curHp = 20; frozen.curMp = 0
        frozen.canMove = false; frozen.canAct = false; frozen.turnHeldByStatus = true
        _ = ce.executeConsumableItem(gd, user, frozen,
                                     item(8, hp: 10, mp: 5, specialMagicId: 69))
        XCTAssertEqual(frozen.status, Unit.STATUS_NORMAL)
        XCTAssertEqual(frozen.curHp, 30)
        XCTAssertEqual(frozen.curMp, 5)
        XCTAssertTrue(frozen.canMove); XCTAssertTrue(frozen.canAct)

        // 브랜디(#9) with no HP/MP bonus keeps the thaw note.
        frozen.status = Unit.STATUS_PETRIFY
        frozen.canMove = false; frozen.canAct = false; frozen.turnHeldByStatus = true
        let r4 = ce.executeConsumableItem(gd, user, frozen, item(9, specialMagicId: 69))
        XCTAssertEqual(r4?.note, "냉동 해제!")
        XCTAssertEqual(frozen.status, Unit.STATUS_NORMAL)

        // Elixir on a living poisoned ally cures the status, then heals.
        let poisoned = unit(4, 0, 6, 3)
        poisoned.status = Unit.STATUS_POISON; poisoned.curHp = 40
        _ = ce.executeConsumableItem(gd, user, poisoned, item(183, hp: 10, specialParam2: 1))
        XCTAssertEqual(poisoned.status, Unit.STATUS_NORMAL)
        XCTAssertEqual(poisoned.curHp, 50)
    }

    // MARK: v1.0.49 flyer landing / FLY animation

    func testFlyerCannotLandOnBlockBButCanCross() throws {
        let gd = try makeData(ft2: false)
        // blockB wall down x == 5, one blockA tile at (3,5).
        let map = Fm2Map.synthetic(grid: 15) { x, y in
            Fm2Map.Tile(height: 0, blockA: (x == 3 && y == 5) ? 1 : 0,
                        blockB: x == 5 ? 1 : 0, terrain: 1, parts: [])
        }
        let flyer = unit(5, 0, 3, 7)
        flyer.raceId = 2
        let mm = Pathfinder.computeMoveRange(map, gd, flyer, [flyer])
        XCTAssertFalse(mm.reachableTiles.contains([5, 7]))   // obstacle: no landing
        XCTAssertFalse(mm.canReach(5, 7))
        XCTAssertFalse(mm.reachableTiles.contains([3, 5]))   // blockA: no landing either
        XCTAssertTrue(mm.reachableTiles.contains([7, 7]))    // ...but crosses over the wall
        XCTAssertTrue(mm.canReach(7, 7))
        XCTAssertTrue(mm.getPath(7, 7).contains([5, 7]))     // path passes over blockB

        // A walker cannot cross the blockB wall at all.
        let walker = unit(1, 0, 3, 7)
        let wm = Pathfinder.computeMoveRange(map, gd, walker, [walker])
        XCTAssertFalse(wm.canReach(7, 7))
        XCTAssertFalse(wm.reachableTiles.contains([5, 7]))

        // Standing on a blockB tile already: the start tile stays reachable.
        flyer.mapX = 5; flyer.mapY = 7
        let sm = Pathfinder.computeMoveRange(map, gd, flyer, [flyer])
        XCTAssertTrue(sm.reachableTiles.contains([5, 7]))
        XCTAssertTrue(sm.canReach(5, 7))
    }

    func testFlyAnimFallbacks() {
        func anim(_ name: String) -> ApdSprite.Animation {
            ApdSprite.Animation(name: name, steps: [ApdSprite.AnimStep(0, 100, 0, 0)], triggerSfxId: 0)
        }
        func sprite(_ names: [String]) -> ApdSprite {
            var anims: [String: ApdSprite.Animation] = [:]
            for n in names { anims[n] = anim(n) }
            return ApdSprite(name: "t", bmps: [], cells: [], frames: [], anims: anims, firstAnim: nil)
        }
        // FLY prefers the synthesized full cycle, then FLY/FLY1/FLY2, then RUN.
        XCTAssertEqual(sprite(["F.FLY1", "F.FLY_FULL"]).findAnim("FLY", 0)?.name, "F.FLY_FULL")
        XCTAssertEqual(sprite(["F.FLY2", "F.FLY1"]).findAnim("FLY", 0)?.name, "F.FLY1")
        XCTAssertEqual(sprite(["F.RUN_FULL"]).findAnim("FLY", 0)?.name, "F.RUN_FULL")
        XCTAssertEqual(sprite(["B.FLY2"]).findAnim("FLY", 3)?.name, "B.FLY2")
        // RUN falls back to FLY clips before WALK (flyer sheets without RUN).
        XCTAssertEqual(sprite(["F.FLY_FULL", "F.WALK_FULL"]).findAnim("RUN", 0)?.name, "F.FLY_FULL")
        XCTAssertEqual(sprite(["F.RUN1", "F.FLY_FULL"]).findAnim("RUN", 0)?.name, "F.RUN1")
    }
}
