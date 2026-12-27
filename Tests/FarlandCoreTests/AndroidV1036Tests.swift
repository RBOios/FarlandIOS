import XCTest
@testable import FarlandCore

/// Android v1.0.36 transplant: FT2 Karin staff residue, Elizabeth palette restore (EventVmTests),
/// voice loudness normalization + separate voice/SFX gates, and magic/heal forecast cards.
/// BGM ducking itself lives in the App target (IosAudio) and is not reachable from FarlandCore tests.
final class AndroidV1036Tests: XCTestCase {
    final class RecAudio: AudioBridge {
        var played: [(String, Bool)] = []
        func playBgm(_ vfs: GameVfs, _ track: Int, _ loop: Bool) {}
        func playSfx(_ vfs: GameVfs, _ name: String, _ loop: Bool) { played.append((name, loop)) }
        func setBgmVolume(_ volume: Float) {}
        func stopAll() {}
        func stopBgm() {}
        func stopLoopSfx() {}
    }
    final class Platform: PlatformBridge {
        let rec = RecAudio()
        var audio: AudioBridge { rec }
        var cacheDir: URL { URL(fileURLWithPath: NSTemporaryDirectory()) }
        var isAndroid: Bool { false }
        func getPreference(_ k: String, _ d: String) -> String { d }
        func setPreference(_ k: String, _ v: String) {}
        func getSaveDir(_ v: GameVfs.GameVersion) -> URL { cacheDir }
        func requestExit() {}
        func requestPickGameData(_ v: GameVfs.GameVersion, _ f: Bool) {}
        func showToast(_ m: String) {}
    }

    private func makeWorld(ft2: Bool, files: [String] = []) throws -> (GameEngine, Platform, GameData) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-v1036-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var all = files + [ft2 ? "data/vsllst.dat" : "data/event01.dat", "data/race.dat"]
        all = Array(Set(all))
        for f in all {
            let url = root.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            if f == "data/race.dat" {
                try Data([UInt8](repeating: 0, count: 86 * 2)).write(to: url)
            } else {
                try Data([1, 2, 3]).write(to: url)
            }
        }
        let p = Platform()
        let e = GameEngine(platform: p, restoreSources: false)
        e.vfs = try GameVfs(source: root, cacheDir: nil)
        XCTAssertEqual(e.vfs!.version, ft2 ? .ft2 : .ft1)
        let gd = GameData.load(e.vfs!, hard: false, newData: false)
        e.data = gd
        return (e, p, gd)
    }

    private func unit(_ slot: Int, _ id: Int, _ team: Int, _ x: Int, _ y: Int,
                      hp: Int = 30, maxHp: Int = 30) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot
        u.unitId = id; u.team = team; u.raceId = 1; u.level = 5
        u.curHp = hp; u.maxHp = maxHp; u.curMp = 20; u.maxMp = 20
        u.baseAtk = 20; u.baseDef = 5; u.baseInt = 20; u.baseMdef = 5; u.baseAgi = 10
        u.mapX = x; u.mapY = y
        u.canMove = true; u.canAct = true
        return u
    }

    private func magic(_ id: Int, name: String = "마법", mpCost: Int = 1,
                       elemFW: Int = 0, targetSide: Int = 0, aoeType: Int = 0,
                       minRange: Int = 1, maxRange: Int = 3) -> GameData.MagicDef {
        GameData.MagicDef(id: id, name: name, shortTag: "", desc: "", learnLevel: 1,
                          mpCost: mpCost, elemFW: elemFW, elemWE: 0, elemLD: 0,
                          minRange: minRange, maxRange: maxRange, apdName: "", wavName: "",
                          targetSide: targetSide, aoeType: aoeType, learnMask: 0)
    }

    private func sheet(_ name: String, _ clips: [String]) -> ApdSprite {
        var anims: [String: ApdSprite.Animation] = [:]
        for clip in clips {
            anims[clip] = ApdSprite.Animation(name: clip,
                                              steps: [ApdSprite.AnimStep(0, 100, 0, 0, 0)],
                                              triggerSfxId: -1)
        }
        return ApdSprite(name: name, bmps: [], cells: [],
                         frames: [ApdSprite.Frame(anchorX: 0, anchorY: 0, cellIndices: [])],
                         anims: anims, firstAnim: anims.values.first)
    }

    // MARK: Karin staff residue

    func testFt2ScriptedWalkSwitchesToVSheetAndArrivesInSet() throws {
        let (e, _, _) = try makeWorld(ft2: true)
        e.spriteCache["char_00a"] = .some(sheet("char_00a", ["F.STAND"]))
        e.spriteCache["char_00v"] = .some(sheet("char_00v", ["DRAGGED", "SET"]))
        let karin = e.units[0]!
        karin.unitId = 2; karin.team = 0; karin.raceId = 0
        karin.curHp = 30; karin.maxHp = 30; karin.mapX = 9; karin.mapY = 22
        karin.spriteSuffix = "a"

        e.startScriptWalk(karin, "dragged", "e", 1000)
        XCTAssertEqual(karin.spriteSuffix, "v")                 // event sheet, no battle staff
        XCTAssertEqual(karin.activeAnimName, "dragged")

        e.finishUnitWalkImmediately(karin)
        XCTAssertEqual(karin.spriteSuffix, "v")
        XCTAssertEqual(karin.activeAnimName, "SET")             // not STAND (the staff pose)

        // Same arrival pose through the normal walk-step path.
        karin.activeAnimName = "dragged"
        karin.isWalking = true
        karin.walkQueue = []
        e.beginNextWalkStep(karin)
        XCTAssertEqual(karin.spriteSuffix, "v")
        XCTAssertEqual(karin.activeAnimName, "SET")
    }

    func testFt1ScriptedWalkDoesNotSwitchSheets() throws {
        let (e, _, _) = try makeWorld(ft2: false)
        e.spriteCache["char_00a"] = .some(sheet("char_00a", ["F.STAND"]))
        e.spriteCache["char_00v"] = .some(sheet("char_00v", ["DRAGGED", "SET"]))
        let u = e.units[0]!
        u.unitId = 2; u.team = 0; u.raceId = 0; u.curHp = 30; u.maxHp = 30
        e.startScriptWalk(u, "dragged", "e", 1000)
        XCTAssertEqual(u.spriteSuffix, "a")                     // Android fix is FT2-only
    }

    func testTownReturnRestoresDimmedPalette() throws {
        let (e, _, _) = try makeWorld(ft2: true)
        e.dimFt2MapPalette(0)
        XCTAssertTrue(e.ft2MapPaletteDimmed)
        XCTAssertEqual(e.palR, 0.6, accuracy: 0.001)
        e.enterTownMode()
        XCTAssertFalse(e.ft2MapPaletteDimmed)
        XCTAssertEqual(e.palR, 1.0, accuracy: 0.001)
    }

    // MARK: voice paths / normalization / gates

    func testVoicePathRecognition() {
        for path in ["wave/stage01/line.wav", "wave/open/op.wav", "wave/ending/ed.wav",
                     "wave/final/last.wav", "wave/voice01.wav", "voice/bar.wav"] {
            XCTAssertTrue(VoiceAudioNormalizer.isVoicePath(path, false), path)
        }
        XCTAssertFalse(VoiceAudioNormalizer.isVoicePath("wave/battle01.wav", false))
        XCTAssertFalse(VoiceAudioNormalizer.isVoicePath("wave/point.wav", false))
        XCTAssertFalse(VoiceAudioNormalizer.isVoicePath("wave/open/op.wav", true))   // looping = effect
    }

    func testVoiceNormalizationBoostsQuietSpeechWithSoftLimiting() {
        // Quiet speech: active RMS 0.05 -> gain capped at 4.5 (v1.0.49 threshold relaxation), peaks soft-limited below 1.
        var left = [Float](repeating: 0.05, count: 400)
        left[0] = 0.9
        let right = [Float](repeating: -0.05, count: 400)
        let r = VoiceAudioNormalizer.normalize(left: left, right: right)
        XCTAssertEqual(r.gain, 4.5, accuracy: 0.001)
        XCTAssertGreaterThan(r.left[1], 0.17)
        XCTAssertLessThan(r.left[0], 1.0)                       // soft limiter, no clipping
        XCTAssertGreaterThan(r.left[0], 28000.0 / 32768.0)
        XCTAssertLessThan(r.right[1], -0.17)

        // Normalizing the original again gives the identical result (no compounding),
        // and normalizing the boosted copy is a no-op.
        let again = VoiceAudioNormalizer.normalize(left: left, right: right)
        XCTAssertEqual(again.left, r.left)
        let twice = VoiceAudioNormalizer.normalize(left: r.left, right: r.right)
        XCTAssertEqual(twice.gain, 1)

        // Loud clip: unchanged. Silence / too few active samples: unchanged.
        let loud = [Float](repeating: 0.4, count: 400)
        XCTAssertEqual(VoiceAudioNormalizer.normalize(left: loud, right: loud).gain, 1)
        let quiet = [Float](repeating: 0.001, count: 400)
        XCTAssertEqual(VoiceAudioNormalizer.normalize(left: quiet, right: quiet).gain, 1)
        let short = [Float](repeating: 0.05, count: 10)
        XCTAssertEqual(VoiceAudioNormalizer.normalize(left: short, right: short).gain, 1)
    }

    func testVoiceAndSfxGatesAreSeparate() throws {
        let (e, p, _) = try makeWorld(ft2: true,
                                      files: ["wave/open/line.wav", "wave/point.wav"])
        e.config.sfxEnabled = false
        e.config.sfxLevel = 0
        e.playWav("wave/open/line.wav", false)                  // effects off must not mute dialogue
        e.playWav("click", false)
        XCTAssertEqual(p.rec.played.map { $0.0 }, ["wave/open/line.wav"])

        e.config.sfxEnabled = true
        e.config.sfxLevel = 100
        e.config.voiceMode = false
        e.playWav("wave/open/line.wav", false)                  // voice off must not mute effects
        e.playWav("click", false)
        XCTAssertEqual(p.rec.played.map { $0.0 }, ["wave/open/line.wav", "wave/point.wav"])

        e.config.voiceMode = true
        e.config.voiceLevel = 0
        e.playWav("wave/open/line.wav", false)
        XCTAssertEqual(p.rec.played.count, 2)
    }

    // MARK: magic forecast model

    func testAttackMagicForecastMatchesExecutionFormula() throws {
        let (_, _, gd) = try makeWorld(ft2: true)
        let caster = unit(0, 1, 0, 3, 3)
        caster.baseInt = 30
        let enemy = unit(10, 30, 2, 4, 3, hp: 20)
        enemy.baseMdef = 5
        let fire = magic(1, name: "파이어", elemFW: 10)
        let mf = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, fire, 4, 3,
                                                            [caster, enemy], nil))
        XCTAssertFalse(mf.isHeal)
        XCTAssertEqual(mf.entries.count, 1)
        XCTAssertEqual(mf.entries[0].amount, 35)                // 30 + 10 - 5, no elemental modifier
        XCTAssertTrue(mf.entries[0].killed)
        XCTAssertEqual(mf.killCount, 1)
        XCTAssertEqual([mf.minAmount, mf.maxAmount], [35, 35])

        // God mode / one-hit-kill follow applyOffensiveMagic order.
        let cheats = CheatState()
        cheats.godMode = true
        let ally = unit(1, 2, 0, 4, 3)
        let bothSides = magic(60, targetSide: 2)
        let god = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, bothSides, 4, 3,
                                                             [caster, ally], cheats))
        XCTAssertEqual(god.entries[0].amount, 0)
        XCTAssertEqual(god.entries[0].effectNote, "무적!")
        cheats.godMode = false
        cheats.oneHitKill = true
        let oneHit = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, fire, 4, 3,
                                                                [caster, enemy], cheats))
        XCTAssertEqual(oneHit.entries[0].amount, 999)
        XCTAssertTrue(oneHit.entries[0].killed)
    }

    func testHealForecastCapsAtMissingHpAndFlagsFullHp() throws {
        let (_, _, gd) = try makeWorld(ft2: true)
        let caster = unit(0, 1, 0, 3, 3)
        caster.baseInt = 18
        let ally = unit(1, 2, 0, 4, 3, hp: 10)
        let heal = magic(40, name: "힐링", targetSide: 1)
        let mf = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, heal, 4, 3,
                                                            [caster, ally], nil))
        XCTAssertTrue(mf.isHeal)
        XCTAssertEqual(mf.entries[0].amount, 18)

        ally.curHp = 25
        let capped = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, heal, 4, 3,
                                                                [caster, ally], nil))
        XCTAssertEqual(capped.entries[0].amount, 5)
        ally.curHp = 30
        let full = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, heal, 4, 3,
                                                              [caster, ally], nil))
        XCTAssertEqual(full.entries[0].amount, 0)
        XCTAssertEqual(full.entries[0].effectNote, "이미 최대 HP (EXP 0)")
    }

    func testMapWideAoeSummaryOrdersHoveredFirstAndCountsKills() throws {
        let (_, _, gd) = try makeWorld(ft2: true)
        let caster = unit(0, 1, 0, 3, 3)
        caster.baseInt = 30
        let e1 = unit(10, 30, 2, 5, 5, hp: 100, maxHp: 100)
        let e2 = unit(11, 31, 2, 6, 6, hp: 10, maxHp: 100)
        let e3 = unit(12, 32, 2, 7, 7, hp: 100, maxHp: 100)
        e3.baseMdef = 25
        let meteor = magic(9, name: "메테오", aoeType: 4)
        let mf = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, meteor, 6, 6,
                                                            [caster, e1, e2, e3], nil))
        XCTAssertEqual(mf.entries.count, 3)
        XCTAssertTrue(mf.entries[0].target === e2)              // hovered first
        XCTAssertEqual(mf.killCount, 1)
        XCTAssertEqual(mf.minAmount, 5)                         // 30 - 25
        XCTAssertEqual(mf.maxAmount, 25)                        // 30 - 5
    }

    func testReviveSacrificeSupportAndSelfChargeForecasts() throws {
        let (_, _, gd) = try makeWorld(ft2: true)
        let caster = unit(0, 1, 0, 3, 3)
        caster.baseInt = 30

        // Revive HP is effInt/2 in execution (Android forecast said maxHp/2).
        let fallen = unit(1, 2, 0, 4, 3, hp: 0, maxHp: 80)
        fallen.status = FarlandCore.Unit.STATUS_DEAD
        let revive = magic(41, name: "리바이브", targetSide: 1)
        let rf = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, revive, 4, 3,
                                                            [caster, fallen], nil))
        XCTAssertEqual(rf.entries[0].amount, 15)
        XCTAssertEqual(rf.entries[0].effectNote, "부활 (HP 15)")

        // Sacrifice (#64): same-side allies except the caster, effInt/2, caster dies.
        let ally = unit(2, 3, 0, 5, 3, hp: 10)
        let sacrifice = magic(64, name: "희생", targetSide: 1, aoeType: 4)
        let sf = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, sacrifice, 3, 3,
                                                            [caster, fallen, ally], nil))
        XCTAssertTrue(sf.isHeal)
        XCTAssertEqual(sf.summaryNote, "시전자 희생")
        XCTAssertEqual(sf.entries.count, 2)
        XCTAssertFalse(sf.entries.contains { $0.target === caster })
        XCTAssertEqual(sf.entries.first { $0.target === ally }?.amount, 15)

        // Buff forecast respects the FT2 cap (baseAtk/4).
        let buffTarget = unit(3, 4, 0, 4, 3)
        buffTarget.baseAtk = 40
        buffTarget.buffAtk = 10
        let atkUp = magic(3, name: "공격력 상승", targetSide: 1)
        let capped = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, atkUp, 4, 3,
                                                                [caster, buffTarget], nil))
        XCTAssertEqual(capped.entries[0].effectNote, "효과 없음 (최대)")
        buffTarget.buffAtk = 9
        let oneLeft = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, atkUp, 4, 3,
                                                                 [caster, buffTarget], nil))
        XCTAssertEqual(oneLeft.entries[0].effectNote, "공격력 UP (+1)")

        // Status-only silence (#23) is support, not damage; immobile targets cannot receive it.
        let enemy = unit(10, 30, 2, 4, 3)
        let silence = magic(23, name: "사일런스")
        let sil = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, silence, 4, 3,
                                                             [caster, enemy], nil))
        XCTAssertTrue(sil.isSupport)
        XCTAssertEqual(sil.entries[0].amount, 0)
        XCTAssertEqual(sil.entries[0].effectNote, "침묵 부여 시도")
        enemy.status = FarlandCore.Unit.STATUS_SLEEP
        let immobile = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, silence, 4, 3,
                                                                  [caster, enemy], nil))
        XCTAssertEqual(immobile.entries[0].effectNote, "효과 없음")

        // Self-charge.
        let charge = magic(66, name: "기합", mpCost: -1, targetSide: 1)
        let cf = try XCTUnwrap(CombatEngine().forecastMagic(nil, gd, caster, charge, 3, 3,
                                                            [caster], nil))
        XCTAssertTrue(cf.isSelfCharge)
        XCTAssertEqual(cf.summaryNote, "다음 물리 공격 피해 300% (명중 100%)")
    }

    // MARK: engine forecast state

    func testMagicForecastAppearsOnBeginAndClearsOnCursorLeaveAndCancel() throws {
        let (e, _, _) = try makeWorld(ft2: true)
        let caster = unit(0, 1, 0, 3, 3)
        let enemy = unit(10, 30, 2, 4, 3)
        e.units[0] = caster
        e.units[10] = enemy
        e.currentMap = Fm2Map.synthetic(grid: 8) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        e.state = .battlePlayer
        e.selectedUnit = caster
        e.cursorX = 3; e.cursorY = 3

        e.beginMagicTarget(magic(1, name: "파이어", elemFW: 10))
        XCTAssertEqual(e.battleSub, .magicTarget)
        XCTAssertNotNil(e.activeMagicForecast)                   // shown immediately, before moving

        e.cursorX = 0; e.cursorY = 0                            // outside the highlights
        e.updateForecastForCursor()
        XCTAssertNil(e.activeMagicForecast)

        e.cursorX = enemy.mapX; e.cursorY = enemy.mapY
        e.updateForecastForCursor()
        XCTAssertNotNil(e.activeMagicForecast)
        e.cancelBattleSub()
        XCTAssertNil(e.activeMagicForecast)
        XCTAssertNil(e.activeForecast)
    }
}
