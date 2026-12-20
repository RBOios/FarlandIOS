import XCTest
@testable import FarlandCore

/// Android v1.0.40/41 transplant (group A): fairy area-heal aim candidates and
/// FT1 chapter 26 save compatibility.
/// - Remaster: `Ft1NativeAI.validateHeal` also scores the AI's original area aim
///   (last, so a wounded unit's tile wins ties); no wounded ally in the area means
///   the cast is cancelled and no MP is spent. Single-target #22/#32 unchanged.
/// - Original mode: `select_heal` in win32_hle.cpp got the same extra candidate and
///   `vfs.cpp` repairs the read buffer of a confirmed chapter 26 checkpoint; the
///   native side has no unit-test target, so it is covered by a host harness
///   mirroring Android host_test.cpp plus device checks.
/// - Save: a remaster FT1 chapter 26 battle save (map 2, checkpoint a=1) records
///   variable a at PC header +8 so the original resumes the battle instead of
///   replaying the second-part introduction.
final class AndroidV1040HealSaveTests: XCTestCase {

    // MARK: helpers

    private func unit(_ team: Int, _ x: Int, _ y: Int, hp: Int = 100, maxHp: Int = 100) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.unitId = 1; u.team = team; u.raceId = 1; u.level = 5
        u.curHp = hp; u.maxHp = maxHp; u.curMp = 50; u.maxMp = 50
        u.baseInt = 16
        u.mapX = x; u.mapY = y
        return u
    }

    /// Healing #40 as in the Android boundary checks: learn level 1, so the area
    /// radius is 0/1/1/2 at caster levels 10/11/20/21, cast range up to 6, MP 6.
    private func healing() -> GameData.MagicDef {
        GameData.MagicDef(id: 40, name: "힐링", shortTag: "", desc: "", learnLevel: 1,
                          mpCost: 6, elemFW: 0, elemWE: 0, elemLD: 0,
                          minRange: 0, maxRange: 6, apdName: "", wavName: "",
                          targetSide: 1, aoeType: 1, learnMask: 0)
    }

    private func decision(_ spell: GameData.MagicDef, aimX: Int, aimY: Int = 10) -> EnemyAI.Decision {
        let d = EnemyAI.Decision()
        d.castMagic = spell
        d.magicTargetX = aimX
        d.magicTargetY = aimY
        return d
    }

    // MARK: area aim candidates (Android CoreSelfTest v1.0.40 boundaries)

    func testValidateHealAreaAimBoundaries() {
        // Caster at x=10. allyX=12 adds a second wounded ally at x=14 and aims at
        // the midpoint x=13; the other cases aim at the cast-range end x=16.
        // Cast happens exactly when allyX <= 16 + radius.
        for level in [10, 11, 20, 21] {
            let radius = (level - 1) / 10
            for allyX in [12, 17, 18, 19] {
                let caster = unit(2, 10, 10)
                caster.level = level
                let ally = unit(2, allyX, 10, hp: 2)
                let second = unit(2, 14, 10, hp: 2)
                second.visible = allyX == 12
                let foe = unit(0, 13, 10, hp: 2)
                let d = decision(healing(), aimX: allyX == 12 ? 13 : 16)
                Ft1NativeAI.validateHeal(d, caster, [caster, ally, second, foe])
                XCTAssertEqual(d.castMagic != nil, allyX <= 16 + radius,
                               "level \(level) allyX \(allyX)")
                XCTAssertEqual(caster.curMp, 50, "validateHeal itself never spends MP")
                guard d.castMagic != nil else { continue }
                let range = abs(d.magicTargetX - 10) + abs(d.magicTargetY - 10)
                XCTAssertTrue(range <= 6, "aim stays inside cast range, level \(level) allyX \(allyX)")
                if allyX == 12 && (level == 11 || level == 20) {
                    // Midpoint covers both wounded allies; either center covers one.
                    XCTAssertEqual(d.magicTargetX, 13, "midpoint aim, level \(level)")
                } else if allyX == 12 {
                    // Radius 0: no area candidate. Radius 2: a center already covers
                    // both, so the tie keeps the wounded unit's tile.
                    XCTAssertEqual(d.magicTargetX, 12, "unit tile wins, level \(level)")
                } else {
                    // Ally beyond cast range, reached only through the area aim.
                    XCTAssertEqual(d.magicTargetX, 16, "range-end aim, level \(level) allyX \(allyX)")
                }
            }
        }
    }

    func testValidateHealTiePrefersWoundedUnitTile() {
        let caster = unit(2, 10, 10); caster.level = 11   // radius 1
        let ally = unit(2, 12, 10, hp: 2)
        // Aim x=13 covers the ally exactly as well as centering on x=12 does.
        let d = decision(healing(), aimX: 13)
        Ft1NativeAI.validateHeal(d, caster, [caster, ally])
        XCTAssertNotNil(d.castMagic)
        XCTAssertEqual(d.magicTargetX, 12)
    }

    func testValidateHealCancelsWhenAreaHasNoWoundedAlly() {
        let caster = unit(2, 10, 10); caster.level = 11
        let full = unit(2, 16, 10)                        // in the area, not wounded
        let foe = unit(0, 17, 10, hp: 2)                  // wounded, wrong side
        let hidden = unit(2, 15, 10, hp: 2); hidden.status = 9
        let d = decision(healing(), aimX: 16)
        Ft1NativeAI.validateHeal(d, caster, [caster, full, foe, hidden])
        XCTAssertNil(d.castMagic, "empty area: cancel instead of wasting MP")
        XCTAssertEqual(caster.curMp, 50)
    }

    func testValidateHealRejectsOutOfRangeAndNegativeAims() {
        // Aim past cast range is not rescued by its radius covering the ally.
        let caster = unit(2, 10, 10); caster.level = 21   // radius 2
        let ally = unit(2, 18, 10, hp: 2)
        let d = decision(healing(), aimX: 17)
        Ft1NativeAI.validateHeal(d, caster, [caster, ally])
        XCTAssertNil(d.castMagic)
        // A negative (stale/unset) aim is skipped, not scored.
        let caster2 = unit(2, 10, 10); caster2.level = 11
        let ally2 = unit(2, 17, 10, hp: 2)
        let d2 = decision(healing(), aimX: -1, aimY: -1)
        Ft1NativeAI.validateHeal(d2, caster2, [caster2, ally2])
        XCTAssertNil(d2.castMagic)
    }

    func testValidateHealSingleTargetSpellsKeepUnitCentersOnly() {
        // #22/#32 have radius 0, so the empty aim tile is never a candidate and
        // the cast retargets onto the wounded ally as before.
        for (id, minRange) in [(22, 1), (32, 0)] {
            let caster = unit(2, 10, 10); caster.level = 21
            let ally = unit(2, 12, 10, hp: 2)
            let spell = GameData.MagicDef(id: id, name: "힐\(id)", shortTag: "", desc: "",
                                          learnLevel: 1, mpCost: 1, elemFW: 0, elemWE: 0, elemLD: 0,
                                          minRange: minRange, maxRange: 6, apdName: "", wavName: "",
                                          targetSide: 1, aoeType: 0, learnMask: 0)
            let d = decision(spell, aimX: 13)
            Ft1NativeAI.validateHeal(d, caster, [caster, ally])
            XCTAssertNotNil(d.castMagic, "id \(id)")
            XCTAssertEqual(d.magicTargetX, 12, "id \(id)")
        }
        // Non-heal spells are untouched, aim included.
        let caster = unit(2, 10, 10)
        let attack = GameData.MagicDef(id: 23, name: "공격", shortTag: "", desc: "",
                                       learnLevel: 1, mpCost: 1, elemFW: 0, elemWE: 0, elemLD: 0,
                                       minRange: 0, maxRange: 6, apdName: "", wavName: "",
                                       targetSide: 0, aoeType: 1, learnMask: 0)
        let d = decision(attack, aimX: 13)
        Ft1NativeAI.validateHeal(d, caster, [caster])
        XCTAssertNotNil(d.castMagic)
        XCTAssertEqual(d.magicTargetX, 13)
    }

    func testAreaHealExecutionHealsClusterAndSpendsMpOnce() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-v1040-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for f in ["data/event01.dat", "data/race.dat"] {
            let url = root.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(f == "data/race.dat" ? [UInt8](repeating: 0, count: 86 * 2) : [1, 2, 3]).write(to: url)
        }
        let gd = GameData.load(try GameVfs(source: root, cacheDir: nil), hard: false, newData: false)

        // Midpoint aim: both wounded allies recover, the foe on the aim tile does not.
        let caster = unit(2, 10, 10); caster.level = 11
        let a1 = unit(2, 12, 10, hp: 2)
        let a2 = unit(2, 14, 10, hp: 2)
        let foe = unit(0, 13, 10, hp: 2)
        let units: [FarlandCore.Unit?] = [caster, a1, a2, foe]
        let d = decision(healing(), aimX: 13)
        Ft1NativeAI.validateHeal(d, caster, units)
        let spell = try XCTUnwrap(d.castMagic)
        _ = CombatEngine().executeMagic(nil, gd, caster, spell,
                                        d.magicTargetX, d.magicTargetY, units, nil)
        XCTAssertGreaterThan(a1.curHp, 2)
        XCTAssertGreaterThan(a2.curHp, 2)
        XCTAssertEqual(foe.curHp, 2)
        XCTAssertEqual(caster.curMp, 50 - spell.actualMpCost())

        // Range-end aim: ally at x=17 recovers through the x=16 aim.
        let caster2 = unit(2, 10, 10); caster2.level = 11
        let far = unit(2, 17, 10, hp: 2)
        let units2: [FarlandCore.Unit?] = [caster2, far]
        let d2 = decision(healing(), aimX: 16)
        Ft1NativeAI.validateHeal(d2, caster2, units2)
        let spell2 = try XCTUnwrap(d2.castMagic)
        _ = CombatEngine().executeMagic(nil, gd, caster2, spell2,
                                        d2.magicTargetX, d2.magicTargetY, units2, nil)
        XCTAssertGreaterThan(far.curHp, 2)
        XCTAssertEqual(caster2.curMp, 44)

        // Out of reach entirely: cancelled before execution, MP untouched.
        let caster3 = unit(2, 10, 10); caster3.level = 11
        let unreachable = unit(2, 19, 10, hp: 2)
        let d3 = decision(healing(), aimX: 16)
        Ft1NativeAI.validateHeal(d3, caster3, [caster3, unreachable])
        XCTAssertNil(d3.castMagic)
        XCTAssertEqual(caster3.curMp, 50)
        XCTAssertEqual(unreachable.curHp, 2)
    }

    // MARK: FT1 chapter 26 save header (Android v1.0.41)

    private func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-v1040-save-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: d) }
        return d
    }

    private func chapterSave(stage: Int = 26, map: Int = 2, eventVarA: Int = 1,
                             checkpoint: Bool = true) -> SaveData {
        let sd = SaveData()
        sd.hasCheckpoint = checkpoint
        sd.stageId = stage
        sd.mapId = map
        sd.eventVars[0] = eventVarA
        sd.flags[0] = 7    // proves the +8 write replaces the flags copy only when required
        return sd
    }

    func testChapter26BattleSaveRecordsVariableAInPcHeader() throws {
        let dir = try tempDir()
        XCTAssertTrue(chapterSave().saveToSlot(dir, 30, .ft1))
        let raw = [UInt8](try Data(contentsOf: SaveData.getSlotFile(dir, 30)))
        // PC header: size 404 (0x194), stage 26, then variable a = 1 at +8.
        XCTAssertEqual(Array(raw[0..<6]), [0x94, 0x01, 0, 0, 26, 0])
        XCTAssertEqual(raw[8], 1)
        XCTAssertEqual(raw[9], 0)
        // Checkpoint trailer the original-mode read repair keys on:
        // FTC1 + town flag 0 at 404 + 50*124, eventVars[0] big-endian 1 at +13,
        // FTM2 + map 2 as the last 8 bytes.
        let cp = 404 + 50 * 124
        XCTAssertEqual(raw.count, cp + 131)
        XCTAssertEqual(Array(raw[cp..<(cp + 5)]), Array("FTC1".utf8) + [0])
        XCTAssertEqual(Array(raw[(cp + 13)..<(cp + 17)]), [0, 0, 0, 1])
        XCTAssertEqual(Array(raw.suffix(8)), Array("FTM2".utf8) + [0, 0, 0, 2])

        let loaded = try XCTUnwrap(SaveData.loadFromSlot(dir, nil, 30, .ft1))
        XCTAssertEqual(loaded.stageId, 26)
        XCTAssertEqual(loaded.mapId, 2)
        XCTAssertEqual(loaded.eventVars[0], 1)
        XCTAssertTrue(loaded.hasCheckpoint)
        XCTAssertEqual(loaded.flags[0], 1, "flags[0] reads back the recorded variable a, as on Android")
    }

    func testChapter26HeaderWriteOnlyForConfirmedBattleCheckpoint() throws {
        let dir = try tempDir()
        // Any condition off: +8 keeps the plain flags[0] copy.
        let variants: [(stage: Int, map: Int, a: Int, checkpoint: Bool)] = [
            (25, 2, 1, true),    // other chapter
            (26, 3, 1, true),    // other map
            (26, -1, 1, true),   // no battle map (town)
            (26, 2, 0, true),    // introduction not finished
            (26, 2, 2, true),    // a is not exactly 1
            (26, 2, 1, false),   // no checkpoint trailer
        ]
        for (i, v) in variants.enumerated() {
            let sd = chapterSave(stage: v.stage, map: v.map, eventVarA: v.a, checkpoint: v.checkpoint)
            XCTAssertTrue(sd.saveToSlot(dir, i, .ft1), "variant \(i)")
            let raw = [UInt8](try Data(contentsOf: SaveData.getSlotFile(dir, i)))
            XCTAssertEqual(raw[8], 7, "variant \(i) must not record variable a")
            XCTAssertEqual(raw[9], 0, "variant \(i)")
        }
        // FT2 header layout is different; the FT1-only write must not leak into it.
        XCTAssertTrue(chapterSave().saveToSlot(dir, 31, .ft2))
        let raw2 = [UInt8](try Data(contentsOf: SaveData.getSlotFile(dir, 31)))
        XCTAssertEqual(raw2[8], 0, "FT2 comment area untouched")
    }

    func testOldChapter26SaveWithoutHeaderAStillLoadsInRemaster() throws {
        // Pre-v1.0.41 remaster save: a only in the FTC1 trailer, +8 = 0. The
        // remaster never needed +8; the original mode repairs its read buffer
        // (native vfs.cpp, host-harness verified) without changing the file.
        let dir = try tempDir()
        XCTAssertTrue(chapterSave().saveToSlot(dir, 30, .ft1))
        var raw = [UInt8](try Data(contentsOf: SaveData.getSlotFile(dir, 30)))
        raw[8] = 0
        try Data(raw).write(to: SaveData.getSlotFile(dir, 30))
        let loaded = try XCTUnwrap(SaveData.loadFromSlot(dir, nil, 30, .ft1))
        XCTAssertEqual(loaded.stageId, 26)
        XCTAssertEqual(loaded.mapId, 2)
        XCTAssertEqual(loaded.eventVars[0], 1)
    }
}
