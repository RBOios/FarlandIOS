import XCTest
@testable import FarlandCore

/// BGM / SFX / voice volume settings (iOS addition): config persistence, launcher sharing, engine -> audio push,
/// in-game settings rows (index shift!) and the +/- / left-right controls. Not compiled where this was written.
final class VolumeLevelTests: XCTestCase {
    final class LevelAudio: AudioBridge {
        var levels: [(Float, Float, Float)] = []
        func playBgm(_ vfs: GameVfs, _ track: Int, _ loop: Bool) {}
        func playSfx(_ vfs: GameVfs, _ name: String, _ loop: Bool) {}
        func setBgmVolume(_ v: Float) {}
        func stopAll() {}
        func stopBgm() {}
        func stopLoopSfx() {}
        func setMixLevels(bgm: Float, sfx: Float, voice: Float) { levels.append((bgm, sfx, voice)) }
    }

    final class LevelPlatform: PlatformBridge {
        let rec = LevelAudio()
        var store: [String: String] = [:]
        var audio: AudioBridge { rec }
        var cacheDir: URL { URL(fileURLWithPath: NSTemporaryDirectory()) }
        var isAndroid: Bool { false }
        func getPreference(_ k: String, _ d: String) -> String { store[k] ?? d }
        func setPreference(_ k: String, _ v: String) { store[k] = v }
        func getSaveDir(_ v: GameVfs.GameVersion) -> URL { cacheDir }
        func requestExit() {}
        func onReturnToLauncher() -> Bool { false }
        func requestPickGameData(_ v: GameVfs.GameVersion, _ f: Bool) {}
        func showToast(_ m: String) {}
        func vibrate(_ a: Int, _ b: Int) {}
    }

    private func make() -> (GameEngine, LevelPlatform, CustomUi) {
        let p = LevelPlatform()
        let e = GameEngine(platform: p, restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        return (e, p, ui)
    }

    // MARK: config

    func testDefaultsAreFullVolume() {
        let c = GameConfig()
        XCTAssertEqual([c.bgmLevel, c.sfxLevel, c.voiceLevel], [100, 100, 100])
        let (_, p, _) = make()
        let loaded = GameConfig()
        loaded.load(p)
        XCTAssertEqual([loaded.bgmLevel, loaded.sfxLevel, loaded.voiceLevel], [100, 100, 100])
    }

    func testConfigRoundTripAndClamp() {
        let p = LevelPlatform()
        let c = GameConfig()
        c.bgmLevel = 35; c.sfxLevel = 0; c.voiceLevel = 100
        c.save(p)
        XCTAssertEqual(p.store["bgmLevel"], "35")
        XCTAssertEqual(p.store["sfxLevel"], "0")
        let d = GameConfig()
        d.load(p)
        XCTAssertEqual([d.bgmLevel, d.sfxLevel, d.voiceLevel], [35, 0, 100])
        p.store["bgmLevel"] = "250"; p.store["sfxLevel"] = "-5"; p.store["voiceLevel"] = "abc"
        d.load(p)
        XCTAssertEqual([d.bgmLevel, d.sfxLevel, d.voiceLevel], [100, 0, 100])
    }

    func testStepAndCycle() {
        XCTAssertEqual(GameConfig.stepLevel(100, 10), 100)
        XCTAssertEqual(GameConfig.stepLevel(100, -10), 90)
        XCTAssertEqual(GameConfig.stepLevel(5, -10), 0)
        XCTAssertEqual(GameConfig.stepLevel(47, 0), 45)            // bar taps snap to 5 %
        var v = 100
        var seen: [Int] = []
        for _ in 0..<7 { v = GameConfig.cycleLevel(v); seen.append(v) }
        XCTAssertEqual(seen, [80, 60, 40, 20, 0, 100, 80])
        XCTAssertEqual(GameConfig.cycleLevel(35), 20)
        XCTAssertEqual(GameConfig.levelName(0), "꺼짐 (0%)")
        XCTAssertEqual(GameConfig.levelName(65), "65%")
    }

    // MARK: launcher settings share the remaster keys

    func testLauncherSettingsReadAndWriteTheSameKeys() {
        let p = LevelPlatform()
        p.store["bgmLevel"] = "60"; p.store["sfxLevel"] = "30"; p.store["voiceLevel"] = "90"
        var s = LauncherSettings.load(p)
        XCTAssertEqual([s.bgmLevel, s.sfxLevel, s.voiceLevel], [60, 30, 90])
        s.sfxLevel = 55
        s.save(p)
        XCTAssertEqual(p.store["sfxLevel"], "55")
        let cfg = GameConfig()
        cfg.load(p)
        XCTAssertEqual(cfg.sfxLevel, 55)
    }

    // MARK: engine -> audio

    func testEnginePushesLevelsOnlyWhenTheyChange() {
        let (e, p, _) = make()
        e.update(1000)
        XCTAssertEqual(p.rec.levels.count, 1)
        XCTAssertEqual(p.rec.levels[0].0, 1.0); XCTAssertEqual(p.rec.levels[0].1, 1.0); XCTAssertEqual(p.rec.levels[0].2, 1.0)
        e.update(1016)
        XCTAssertEqual(p.rec.levels.count, 1)                      // unchanged -> nothing sent
        e.config.bgmLevel = 40; e.config.voiceLevel = 0
        e.update(1032)
        XCTAssertEqual(p.rec.levels.count, 2)
        XCTAssertEqual(p.rec.levels[1].0, 0.4, accuracy: 1e-6)
        XCTAssertEqual(p.rec.levels[1].1, 1.0)
        XCTAssertEqual(p.rec.levels[1].2, 0.0)
    }

    // MARK: in-game settings screen

    func testVolumeRowsDoNotShiftTheOldRows() {
        let (e, _, ui) = make()
        // row 15 is still 효과음 (SFX) on/off, row 19 (was 16) is still 아군 전투 연출 생략, 27 (was 24) is 전멸 후
        let sfx = e.config.sfxEnabled
        ui.toggleSetting(15)
        XCTAssertEqual(e.config.sfxEnabled, !sfx)
        let ally = e.config.skipAllyBattleAnim
        ui.toggleSetting(19)
        XCTAssertEqual(e.config.skipAllyBattleAnim, !ally)
        let wipe = e.config.restartStageOnWipe
        ui.toggleSetting(27)
        XCTAssertEqual(e.config.restartStageOnWipe, !wipe)
        ui.overlay = .settings
        XCTAssertEqual(ui.overlayItemCount(), 10)             // groups collapsed
    }

    func testTappingAVolumeRowCyclesAndSaves() {
        let (e, p, ui) = make()
        // rows are 16 = 음성, 17 = BGM, 18 = 효과음
        ui.toggleSetting(16)
        XCTAssertEqual(e.config.voiceLevel, 80)
        XCTAssertEqual(p.store["voiceLevel"], "80")
        ui.toggleSetting(17)
        XCTAssertEqual(e.config.bgmLevel, 80)
        ui.toggleSetting(18); ui.toggleSetting(18)
        XCTAssertEqual(e.config.sfxLevel, 60)
        XCTAssertEqual(e.config.voiceLevel, 80)                    // other levels untouched
        XCTAssertEqual(e.config.bgmLevel, 80)
    }

    func testLeftRightAdjustsTheFocusedVolumeRow() {
        let (e, _, ui) = make()
        ui.overlay = .settings
        ui.focusIdx = 16                                             // 음성 볼륨
        XCTAssertTrue(ui.onActionDown(.left))
        XCTAssertEqual(e.config.voiceLevel, 90)
        XCTAssertTrue(ui.onActionDown(.left))
        XCTAssertEqual(e.config.voiceLevel, 80)
        XCTAssertTrue(ui.onActionDown(.right))
        XCTAssertEqual(e.config.voiceLevel, 90)
        ui.focusIdx = 3                                              // a normal row: left/right do nothing to the levels
        XCTAssertTrue(ui.onActionDown(.left))
        XCTAssertEqual(e.config.voiceLevel, 90)
    }

    func testVolumeRowsAreVoiceThenBgmThenSfx() {
        XCTAssertEqual(CustomUi.volumeRow(15), nil)                  // 효과음 (SFX) on/off
        XCTAssertEqual(CustomUi.volumeRow(16), 2)                    // 음성
        XCTAssertEqual(CustomUi.volumeRow(17), 0)                    // BGM
        XCTAssertEqual(CustomUi.volumeRow(18), 1)                    // 효과음
        XCTAssertEqual(CustomUi.volumeRow(19), nil)
        let (e, _, ui) = make()
        e.state = .title
        ui.overlay = .settings
        ui.focusIdx = 17
        let canvas = CustomUiTests.RecordingCanvas()
        ui.render(canvas, 0)
        let order = canvas.texts.filter { $0.hasSuffix("볼륨: 100%") }
        XCTAssertEqual(order, ["음성 볼륨: 100%", "BGM 볼륨: 100%", "효과음 볼륨: 100%"])
    }

    func testSettingsScreenDrawsLevelControls() {
        let (e, _, ui) = make()
        e.state = .title
        ui.overlay = .settings
        ui.focusIdx = 18
        let canvas = CustomUiTests.RecordingCanvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("효과음 볼륨: 100%"))
        XCTAssertTrue(canvas.texts.contains("+") && canvas.texts.contains("−"))
        XCTAssertNotNil(ui.hitBoxes.first { $0.id == "vol_bar_1" })
        // tapping "−" on the focused SFX row lowers it by 10
        let minus = ui.hitBoxes.filter { $0.id.hasPrefix("pill_") }.first
        XCTAssertNotNil(minus)
    }
}
