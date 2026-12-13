import XCTest
@testable import FarlandCore

/// Step 4c-8: sfx lookup / playback and the sprite + face caches (no real game data; folder sources built on the fly).
final class GameEngineAssetsTests: XCTestCase {
    final class RecAudio: AudioBridge {
        var played: [(String, Bool)] = []
        var preloaded: [String] = []
        func playBgm(_ vfs: GameVfs, _ track: Int, _ loop: Bool) {}
        func playSfx(_ vfs: GameVfs, _ name: String, _ loop: Bool) { played.append((name, loop)) }
        func preloadSfx(_ vfs: GameVfs, _ name: String) { preloaded.append(name) }
        func setBgmVolume(_ volume: Float) {}
        func stopAll() {}
        func stopBgm() {}
        func stopLoopSfx() {}
        var stoppedVoice = 0
        func stopVoice() { stoppedVoice += 1 }
    }
    final class Platform: PlatformBridge {
        let rec = RecAudio()
        var saveDirOverride: URL? = nil
        var audio: AudioBridge { rec }
        var cacheDir: URL { URL(fileURLWithPath: NSTemporaryDirectory()) }
        var isAndroid: Bool { false }
        func getPreference(_ k: String, _ d: String) -> String { d }
        func setPreference(_ k: String, _ v: String) {}
        func getSaveDir(_ v: GameVfs.GameVersion) -> URL { saveDirOverride ?? cacheDir }
        func requestExit() {}
        func requestPickGameData(_ v: GameVfs.GameVersion, _ f: Bool) {}
        func showToast(_ m: String) {}
    }

    private var roots: [URL] = []
    override func tearDown() {
        for r in roots { try? FileManager.default.removeItem(at: r) }
        roots = []
    }

    /// A folder game source; `ft2` adds `data/vsllst.dat`, `files` are relative paths created empty-ish.
    private func makeEngine(ft2: Bool, files: [String]) throws -> (GameEngine, Platform) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("assets-\(UUID().uuidString)")
        roots.append(root)
        var all = files + [ft2 ? "data/vsllst.dat" : "data/grplist.dat", "data/race.dat"]
        all = Array(Set(all))
        for f in all {
            let url = root.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: url)
        }
        let p = Platform()
        let e = GameEngine(platform: p, restoreSources: false)
        e.vfs = try GameVfs(source: root, cacheDir: nil)
        XCTAssertEqual(e.vfs!.version, ft2 ? .ft2 : .ft1)
        return (e, p)
    }

    func testAliasesDifferBetweenFt1AndFt2() throws {
        let (e2, _) = try makeEngine(ft2: true, files: ["wave/point.wav", "wave/battle05.wav", "wave/battle08.wav", "wave/hit.wav", "wave/beat.wav", "wave/magic01.wav"])
        XCTAssertEqual(e2.resolveWavPath("click"), "wave/point.wav")
        XCTAssertEqual(e2.resolveWavPath("sword"), "wave/battle05.wav")
        XCTAssertEqual(e2.resolveWavPath("cancel"), "wave/battle08.wav")
        XCTAssertEqual(e2.resolveWavPath("hit"), "wave/hit.wav")
        XCTAssertEqual(e2.resolveWavPath("death"), "wave/beat.wav")
        XCTAssertEqual(e2.resolveWavPath("MAGIC"), "wave/magic01.wav")
        XCTAssertNil(e2.resolveWavPath("heal"))                      // magic02.wav is missing

        let (e1, _) = try makeEngine(ft2: false, files: ["wave/battle17.wav", "wave/battle06.wav", "wave/battle04.wav", "wave/battle07.wav"])
        XCTAssertEqual(e1.resolveWavPath("click"), "wave/battle17.wav")
        XCTAssertEqual(e1.resolveWavPath("sword"), "wave/battle06.wav")
        XCTAssertEqual(e1.resolveWavPath("hit"), "wave/battle04.wav")
        XCTAssertEqual(e1.resolveWavPath("cancel"), "wave/battle07.wav")
    }

    func testSearchOrderExtensionAndBackslashes() throws {
        let (e, _) = try makeEngine(ft2: false, files: ["sound/foo.wav", "voice/bar.wav", "baz.wav", "wave/dup.wav", "sound/dup.wav"])
        XCTAssertEqual(e.resolveWavPath("foo"), "sound/foo.wav")
        XCTAssertEqual(e.resolveWavPath("bar.WAV"), "voice/bar.WAV")   // caller's spelling is kept (Java: "voice/" + name); the lookup is case-insensitive
        XCTAssertEqual(e.resolveWavPath("baz"), "baz.wav")
        XCTAssertEqual(e.resolveWavPath("dup"), "wave/dup.wav")      // wave/ wins
        XCTAssertEqual(e.resolveWavPath("  foo  "), "sound/foo.wav") // trimmed
        XCTAssertEqual(e.resolveWavPath("sound\\foo"), "sound/foo.wav")   // backslashes become slashes: the path "sound/foo.wav" exists as-is
        XCTAssertNil(e.resolveWavPath(""))
        XCTAssertNil(e.resolveWavPath(nil))
        XCTAssertNil(e.resolveWavPath("nothing"))
    }

    func testFt2WhistleTypoAlias() throws {
        let (e2, _) = try makeEngine(ft2: true, files: ["wave/whistle.wav"])
        XCTAssertEqual(e2.resolveWavPath("whitsle"), "wave/whistle.wav")
        let (e1, _) = try makeEngine(ft2: false, files: ["wave/whistle.wav"])
        XCTAssertNil(e1.resolveWavPath("whitsle"))                    // FT2 only
    }

    func testPlayWavRespectsPortOnlyCuesAndSettings() throws {
        let (e, p) = try makeEngine(ft2: true, files: ["wave/point.wav", "wave/hit.wav", "wave/x.wav"])
        e.playWav("click", false)
        e.playWav("x", true)
        e.playWav("hit", false)                 // port-only cue name: never played directly
        e.playWav("", false)
        e.playWav("missing", false)
        XCTAssertEqual(p.rec.played.map { $0.0 }, ["wave/point.wav", "wave/x.wav"])
        XCTAssertEqual(p.rec.played.map { $0.1 }, [false, true])
        e.config.sfxEnabled = false
        e.playWav("click", false)
        XCTAssertEqual(p.rec.played.count, 2)
    }

    func testPrewarmPreloadsOnlyExistingFiles() throws {
        let (e, p) = try makeEngine(ft2: true, files: ["wave/point.wav", "wave/battle01.wav", "wave/myturn.wav"])
        e.prewarmBattleSfx()
        XCTAssertEqual(Set(p.rec.preloaded), ["wave/point.wav", "wave/battle01.wav", "wave/myturn.wav"])
        p.rec.preloaded.removeAll()
        e.config.sfxEnabled = false
        e.prewarmBattleSfx()
        XCTAssertTrue(p.rec.preloaded.isEmpty)
    }

    func testMissingSpriteAndFaceAreCachedAsMisses() throws {
        let (e, _) = try makeEngine(ft2: false, files: [])
        XCTAssertNil(e.getSpriteCached("Nope_Sheet"))
        XCTAssertTrue(e.spriteCache.keys.contains("nope_sheet"))     // negative cache (Java HashMap containsKey)
        XCTAssertNil(e.getFaceCached(5))
        XCTAssertTrue(e.faceCache.keys.contains("bmp/face05a.bmp"))
        XCTAssertNil(e.getFaceCached(0))                             // id <= 0 never touches the cache
        XCTAssertFalse(e.faceCache.keys.contains("bmp/face00a.bmp"))
        XCTAssertNil(e.getSpriteCached(""))
    }

    func testNoGameLoadedMeansNoSpritesFacesOrSounds() {
        let e = GameEngine(platform: Platform(), restoreSources: false)
        XCTAssertNil(e.getSpriteCached("char_01a"))
        XCTAssertTrue(e.spriteCache.isEmpty)
        XCTAssertNil(e.getFaceCached(3))
        XCTAssertNil(e.resolveWavPath("click"))
        let u = e.units[0]!
        XCTAssertNil(e.getSpriteForUnit(u))
        e.playUnitAnimationSfx(1000)            // no vfs: no-op
    }

    /// A fake sheet with the given clips (one complete frame each), for injection into the sprite cache.
    private func sheet(_ name: String, _ clips: [String: Int]) -> ApdSprite {
        var anims: [String: ApdSprite.Animation] = [:]
        for (clip, sfx) in clips {
            anims[clip] = ApdSprite.Animation(name: clip,
                                              steps: [ApdSprite.AnimStep(0, 100, 0, 0, sfx)],
                                              triggerSfxId: -1)
        }
        return ApdSprite(name: name, bmps: [], cells: [],
                         frames: [ApdSprite.Frame(anchorX: 0, anchorY: 0, cellIndices: [])],
                         anims: anims, firstAnim: anims.values.first)
    }

    func testLoopingClipSfxRepeatsInEventScenes() throws {
        // Android v1.0.31: no first-cycle-only restriction in events — the stage-10 spear loop was the
        // char_21b sheet resolving STAND to B.ATTACK1, fixed by revertWalkSheetToStand / the 'a'-sheet
        // fallback. A clip the script really loops keeps sounding every cycle, as on Android.
        let (e, p) = try makeEngine(ft2: false, files: ["wave/battle11.wav"])
        e.spriteCache["char_21b"] = .some(sheet("char_21b", ["B.ATTACK1": 11]))
        let u = e.units[15]!
        u.unitId = 30; u.team = 2; u.raceId = 21; u.maxHp = 10; u.curHp = 10
        u.customApdName = "char_21b"; u.activeAnimName = "B.ATTACK1"; u.animLoop = true; u.animStartMs = 0
        e.state = .event
        e.playUnitAnimationSfx(50)
        XCTAssertEqual(p.rec.played.map { $0.0 }, ["wave/battle11.wav"])
        e.playUnitAnimationSfx(150)                              // second cycle sounds again
        XCTAssertEqual(p.rec.played.count, 2)
        u.animLoop = false                                       // a one-shot clip still plays once
        u.animStartMs = 1000; u.sfxClockStartMs = Int64.min
        e.playUnitAnimationSfx(1050)
        e.playUnitAnimationSfx(1150)
        XCTAssertEqual(p.rec.played.count, 3)
    }

    func testWalkSheetWithoutStandRevertsToASheet() throws {
        // Android v1.0.31 (stage 10 King York dialogue): char_21b has no STAND/SET, so finishing a walk
        // on it looped B.ATTACK1 (battle11.wav). The unit returns to char_21a instead.
        let (e, _) = try makeEngine(ft2: false, files: [])
        e.spriteCache["char_21b"] = .some(sheet("char_21b", ["B.ATTACK1": 11, "B.WALK1": 0]))
        e.spriteCache["char_21a"] = .some(sheet("char_21a", ["F.STAND": 0]))
        e.spriteCache["char_22b"] = .some(sheet("char_22b", ["F.STAND": 0, "B.ATTACK1": 11]))
        let soldier = e.units[15]!
        soldier.unitId = 30; soldier.team = 2; soldier.raceId = 21; soldier.maxHp = 10; soldier.curHp = 10
        soldier.customApdName = "char_21b"; soldier.spriteSuffix = "b"
        soldier.walkQueue = [[3, 3]]; soldier.isWalking = true
        e.finishUnitWalkImmediately(soldier)
        XCTAssertEqual(soldier.activeAnimName, "STAND")
        XCTAssertNil(soldier.customApdName)                      // char_21a is his own race sheet
        XCTAssertEqual(soldier.spriteSuffix, "a")

        // Same through the suffix alone (no custom sheet name), via beginNextWalkStep's arrival branch.
        let other = e.units[16]!
        other.unitId = 30; other.team = 2; other.raceId = 21; other.maxHp = 10; other.curHp = 10
        other.spriteSuffix = "b"; other.isWalking = true
        e.beginNextWalkStep(other)
        XCTAssertEqual(other.spriteSuffix, "a")
        XCTAssertEqual(other.activeAnimName, "STAND")

        // A 'b' sheet that does carry STAND is left alone.
        let guardUnit = e.units[17]!
        guardUnit.unitId = 30; guardUnit.team = 2; guardUnit.raceId = 22; guardUnit.maxHp = 10; guardUnit.curHp = 10
        guardUnit.customApdName = "char_22b"; guardUnit.spriteSuffix = "b"
        e.finishUnitWalkImmediately(guardUnit)
        XCTAssertEqual(guardUnit.customApdName, "char_22b")
        XCTAssertEqual(guardUnit.spriteSuffix, "b")
    }

    func testStandAndSetResolveToASheetWhenWalkSheetHasNone() throws {
        // Android v1.0.31 getSpriteForUnit: even without a walk ending (placed / OP 0x23 refresh to SET),
        // STAND/SET on a STAND-less char_XX[b-z] sheet resolves to the 'a' sheet, never to B.ATTACK1.
        let (e, _) = try makeEngine(ft2: false, files: [])
        let sheetB = sheet("char_21b", ["B.ATTACK1": 11])
        let sheetA = sheet("char_21a", ["F.STAND": 0])
        e.spriteCache["char_21b"] = .some(sheetB)
        e.spriteCache["char_21a"] = .some(sheetA)
        let u = e.units[15]!
        u.unitId = 30; u.team = 2; u.raceId = 21; u.maxHp = 10; u.curHp = 10
        u.customApdName = "char_21b"
        XCTAssertTrue(e.getSpriteForUnit(u, "STAND") === sheetA)
        XCTAssertTrue(e.getSpriteForUnit(u, "SET") === sheetA)
        XCTAssertTrue(e.getSpriteForUnit(u, "B.ATTACK1") === sheetB)   // other clips keep the 'b' sheet
    }

    func testPrefixedEventClipSearchesESheetBeforeV() throws {
        // Android v1.0.31: the prefixed-clip sheet search is a/b/d/e/v (건트's f.event lives on CHAR_55V,
        // cast/event clips may live on the 'e' sheet).
        let (e, _) = try makeEngine(ft2: false, files: [])
        let sheetE = sheet("char_55e", ["F.EVENT": 0])
        let sheetV = sheet("char_55v", ["F.EVENT": 0, "B.EVENT": 0])
        e.spriteCache["char_55a"] = .some(sheet("char_55a", ["F.STAND": 0]))
        e.spriteCache["char_55e"] = .some(sheetE)
        e.spriteCache["char_55v"] = .some(sheetV)
        let gant = e.units[15]!
        gant.unitId = 15; gant.team = 2; gant.raceId = 55; gant.maxHp = 10; gant.curHp = 0
        gant.status = FarlandCore.Unit.STATUS_DEAD
        gant.startScriptedAnimation("f.event", true, 1000, false, false)
        XCTAssertTrue(e.getSpriteForUnit(gant) === sheetE)
        gant.startScriptedAnimation("b.event", true, 2000, true, false)
        XCTAssertTrue(e.getSpriteForUnit(gant) === sheetV)       // only the 'v' sheet carries b.event
    }

    func testPlacedFallenUnitIsNotEventPosedByPlacement() throws {
        // Android v1.0.31: no placement latch — a unit placed already fallen (건트 in STAGE010) stays
        // undrawn until a script poses it (SUB 21 / OP 8); loadStageUnits must not set eventPosed.
        let (e, _) = try makeEngine(ft2: false, files: [])
        e.data = GameData.load(e.vfs!, hard: false, newData: false)
        var rec = [UInt8](repeating: 0, count: 28)
        func put16(_ off: Int, _ v: Int) { rec[off] = UInt8(v & 255); rec[off + 1] = UInt8((v >> 8) & 255) }
        func put32(_ off: Int, _ v: Int) { for k in 0..<4 { rec[off + k] = UInt8((v >> (k * 8)) & 255) } }
        put16(0, 15); put16(2, 55); put16(4, 1); put16(6, 0)
        put32(8, 5); put32(12, 5)
        put16(16, 1); put16(18, 2)                               // state = STATUS_DEAD, team = enemy
        let stageFile = e.vfs!.sourceURL.appendingPathComponent("data/stage010.dat")
        try Data(rec).write(to: stageFile)
        e.loadStageUnits(10)
        let gant = try XCTUnwrap(e.findUnitById(15))
        XCTAssertEqual(gant.status, FarlandCore.Unit.STATUS_DEAD)
        XCTAssertTrue(gant.visible)
        XCTAssertFalse(gant.eventPosed)
    }

    func testMagicWithoutWavIsSilentInFt1AndFt2() throws {
        // Android v1.0.31: MAGIC.DAT +0x2e == 0 (라라바이 등) plays nothing in FT1 too — no "magic"
        // (magic01, Flame Burst) fallback. A spell with a sound number still plays it.
        for ft2 in [false, true] {
            let (e, p) = try makeEngine(ft2: ft2, files: ["wave/magic01.wav", "wave/magic03.wav"])
            let silent = GameData.MagicDef(id: 24, name: "라라바이", shortTag: "", desc: "", learnLevel: 1,
                                           mpCost: 1, elemFW: 0, elemWE: 0, elemLD: 0, minRange: 1, maxRange: 3,
                                           apdName: "", wavName: "", targetSide: 0, aoeType: 0, learnMask: 0)
            e.playMagicCastWav(silent)
            XCTAssertTrue(p.rec.played.isEmpty, "ft2=\(ft2)")
            let loud = GameData.MagicDef(id: 3, name: "x", shortTag: "", desc: "", learnLevel: 1,
                                         mpCost: 1, elemFW: 0, elemWE: 0, elemLD: 0, minRange: 1, maxRange: 3,
                                         apdName: "", wavName: "magic03", targetSide: 0, aoeType: 0, learnMask: 0)
            e.playMagicCastWav(loud)
            XCTAssertEqual(p.rec.played.map { $0.0 }, ["wave/magic03.wav"], "ft2=\(ft2)")
        }
    }

    func testLoadGameKeepsHiddenHeroOutOfTheTurn() throws {
        // Android v1.0.31: an FT2 hero saved with status 9 (불가시 — Karin/Alice during Al's STAGE026 duel)
        // loads hidden with canMove/canAct false, and a turn refresh does not revive her.
        let (e, p) = try makeEngine(ft2: true, files: [])
        e.data = GameData.load(e.vfs!, hard: false, newData: false)
        let saveDir = FileManager.default.temporaryDirectory.appendingPathComponent("ft2-load-\(UUID().uuidString)")
        roots.append(saveDir)
        p.saveDirOverride = saveDir
        let sd = SaveData()
        sd.stageId = 3; sd.turn = 1
        let karin = sd.units[0]
        karin.unitId = 1; karin.team = 0; karin.level = 1; karin.status = 9
        karin.maxHp = 30; karin.curHp = 30; karin.canMove = true; karin.canAct = true; karin.visible = true
        let al = sd.units[1]
        al.unitId = 2; al.team = 0; al.level = 1; al.status = 0
        al.maxHp = 30; al.curHp = 30; al.canMove = true; al.canAct = true; al.visible = true
        XCTAssertTrue(sd.saveToSlot(saveDir, 0, .ft2))
        XCTAssertTrue(e.loadGame(0))
        let loadedKarin = e.units[0]!
        XCTAssertFalse(loadedKarin.visible)
        XCTAssertFalse(loadedKarin.canMove)
        XCTAssertFalse(loadedKarin.canAct)
        XCTAssertTrue(e.units[1]!.visible)
        e.refreshAllUnitsForTurn()                               // OP 0x23 / next turn: still out
        XCTAssertFalse(loadedKarin.visible)
        XCTAssertFalse(loadedKarin.canMove)
        XCTAssertFalse(loadedKarin.canAct)
        XCTAssertTrue(e.units[1]!.canMove && e.units[1]!.canAct)
    }

    func testCharSheetNamePattern() {
        XCTAssertTrue(GameEngine.isCharSheetName("char_12b"))
        XCTAssertFalse(GameEngine.isCharSheetName("char_12"))
        XCTAssertFalse(GameEngine.isCharSheetName("char_1xb"))
        XCTAssertFalse(GameEngine.isCharSheetName("char_12B"))
        XCTAssertFalse(GameEngine.isCharSheetName("boss_12b"))
    }

    func testUnitWithoutSpriteResetsItsSfxClockClip() throws {
        let (e, _) = try makeEngine(ft2: false, files: [])
        let u = e.units[0]!
        u.unitId = 1; u.team = 0; u.maxHp = 10; u.curHp = 10; u.raceId = 1
        u.activeAnimName = "STAND"
        e.playUnitAnimationSfx(500)
        XCTAssertNil(u.sfxClockClip)
    }

    func testStopVoiceReachesTheAudioBridge() throws {
        let (e, p) = try makeEngine(ft2: false, files: [])
        XCTAssertEqual(p.rec.stoppedVoice, 0)
        e.stopVoice()
        XCTAssertEqual(p.rec.stoppedVoice, 1)
    }
}
