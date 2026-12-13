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

    func testAnimationSfxLoopsOnlyInBattle() {
        // Report 2026-12-13: a background soldier's spear swing kept sounding through dialogue.
        XCTAssertTrue(GameEngine.animationSfxLoops(animLoop: true, inBattle: true))
        XCTAssertFalse(GameEngine.animationSfxLoops(animLoop: true, inBattle: false))
        XCTAssertFalse(GameEngine.animationSfxLoops(animLoop: false, inBattle: true))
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
