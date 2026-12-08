import XCTest
@testable import FarlandCore

/// Unified launcher (APK v1.0.3): OrigConfig cycling rules and the sync into the remaster's preferences. No game data needed.
final class LauncherSettingsTests: XCTestCase {
    private func platform() -> GameEngineTests.MockPlatform { GameEngineTests.MockPlatform() }

    func testDefaultsMatchOrigConfig() {
        let s = LauncherSettings()
        XCTAssertEqual(s.controlMode, 0)
        XCTAssertEqual(s.padScale, 1.25)
        XCTAssertEqual(s.padOpacity, 0.72)
        XCTAssertEqual(s.r2Speed, 2)
        XCTAssertTrue(s.voiceMode && s.crispPixels && s.bgmEnabled && s.sfxEnabled && s.r2HoldMode)
        XCTAssertFalse(s.hardModeFt1 || s.newDataFt2 || s.debugMode || s.xboxLayout)
        XCTAssertEqual(s.bgmVolumePct, 80)
    }

    func testNames() {
        var s = LauncherSettings()
        XCTAssertEqual(s.controlModeName, "가상 게임패드 모드")
        s.controlMode = 1; XCTAssertEqual(s.controlModeName, "직접 터치 모드")
        s.controlMode = 2; XCTAssertEqual(s.controlModeName, "터치패드 (트랙패드)")
        s.zoomMode = 1; XCTAssertEqual(s.zoomModeName, "전체 채우기")
        s.zoomMode = 2; XCTAssertEqual(s.zoomModeName, "1.25x 확대")
        s.mouseSensitivity = 0.7; XCTAssertEqual(s.sensitivityName, "느림 (0.7x)")
        s.mouseSensitivity = 1.0; XCTAssertEqual(s.sensitivityName, "보통 (1.0x)")
        s.mouseSensitivity = 1.4; XCTAssertEqual(s.sensitivityName, "빠름 (1.4x)")
        s.mouseSensitivity = 1.8; XCTAssertEqual(s.sensitivityName, "매우 빠름 (1.8x)")
        s.hapticStrength = 0; XCTAssertEqual(s.hapticName, "끔")
        s.fixedSpeed = 1; XCTAssertEqual(s.fixedSpeedName, "해제 (1x)")
        s.fixedSpeed = 3; XCTAssertEqual(s.fixedSpeedName, "3x 고정")
    }

    /// Android v1.0.11 / v1.0.13: screen-orientation lock and the font-weight option round-trip through the preferences.
    func testOrientationAndFontBoldPersist() {
        var s = LauncherSettings()
        XCTAssertEqual(s.screenOrientationName, "자동 회전 (기본)")
        XCTAssertFalse(s.fontBold)
        s.cycleScreenOrientation(); XCTAssertEqual(s.screenOrientationName, "가로 고정 (랜드스케이프)")
        s.cycleScreenOrientation(); XCTAssertEqual(s.screenOrientationName, "세로 고정")
        s.cycleScreenOrientation(); XCTAssertEqual(s.screenOrientation, 0)
        s.screenOrientation = 1
        s.fontBold = true
        let p = platform()
        s.save(p)
        let loaded = LauncherSettings.load(p)
        XCTAssertEqual(loaded.screenOrientation, 1)
        XCTAssertTrue(loaded.fontBold)
        XCTAssertTrue(FontPrefs.bold)
        var off = loaded; off.fontBold = false; off.save(p)
        XCTAssertFalse(FontPrefs.bold)
    }

    func testPadScaleCycle() {
        var s = LauncherSettings()
        var seen: [Float] = []
        for _ in 0..<5 { s.cyclePadScale(); seen.append(s.padScale) }
        XCTAssertEqual(seen, [1.45, 0.9, 1.05, 1.25, 1.45])        // 1.25 -> 1.45 -> 0.9 -> 1.05 -> 1.25 -> 1.45
    }

    func testPadOpacityCycle() {
        var s = LauncherSettings()
        var seen: [Float] = []
        for _ in 0..<5 { s.cyclePadOpacity(); seen.append(s.padOpacity) }
        XCTAssertEqual(seen, [0.9, 0.35, 0.55, 0.72, 0.9])
    }

    func testSensitivityR2AndSpeedCycles() {
        var s = LauncherSettings()
        s.cycleMouseSensitivity(); XCTAssertEqual(s.mouseSensitivity, 1.4)
        s.cycleMouseSensitivity(); XCTAssertEqual(s.mouseSensitivity, 1.8)
        s.cycleMouseSensitivity(); XCTAssertEqual(s.mouseSensitivity, 0.7)
        s.cycleMouseSensitivity(); XCTAssertEqual(s.mouseSensitivity, 1.0)
        var seen: [Int] = []
        for _ in 0..<4 { s.cycleR2Speed(); seen.append(s.r2Speed) }
        XCTAssertEqual(seen, [3, 4, 2, 3], "Java quirk: 2 -> 3 -> 4 -> 2")
        seen = []
        for _ in 0..<5 { s.cycleFixedSpeed(); seen.append(s.fixedSpeed) }
        XCTAssertEqual(seen, [2, 3, 4, 1, 2])
        var vols: [Int] = []
        for _ in 0..<5 { s.cycleBgmVolume(); vols.append(s.bgmVolumePct) }
        XCTAssertEqual(vols, [55, 30, 100, 80, 55])
        s.zoomMode = 2; s.cycleZoomMode(); XCTAssertEqual(s.zoomMode, 0)
        s.hapticStrength = 3; s.cycleHaptic(); XCTAssertEqual(s.hapticStrength, 0)
        s.controlMode = 2; s.cycleControlMode(); XCTAssertEqual(s.controlMode, 0)
    }

    func testSaveMirrorsIntoRemasterKeysWithJavaClamps() {
        let p = platform()
        var s = LauncherSettings()
        s.controlMode = 0; s.xboxLayout = true; s.voiceMode = false; s.hardModeFt1 = true; s.newDataFt2 = true
        s.padScale = 1.55; s.r2Speed = 4; s.fixedSpeed = 4; s.zoomMode = 2; s.hapticStrength = 3; s.padOpacity = 0.35
        s.save(p)
        XCTAssertEqual(p.store["virtualGamepadEnabled"], "true")
        XCTAssertEqual(p.store["xboxControllerLayout"], "true")
        XCTAssertEqual(p.store["voiceMode"], "false")
        XCTAssertEqual(p.store["hardModeFt1"], "true")
        XCTAssertEqual(p.store["newDataFt2"], "true")
        XCTAssertEqual(p.store["padScale"], "1.45", "Java clamps the synced pad scale to 0.85...1.45")
        XCTAssertEqual(p.store["r2Speed"], "3", "remaster r2Speed is 2...3")
        XCTAssertEqual(p.store["gameSpeed"], "3", "remaster gameSpeed is 1...3")
        XCTAssertEqual(p.store["zoomMode"], "2")
        XCTAssertEqual(p.store["hapticStrength"], "3")
        XCTAssertEqual(p.store["virtualPadOpacity"], "0.35")
        XCTAssertEqual(p.store["orig.fixedSpeed"], "4", "launcher keeps its own 4x value")
        // and GameConfig reads exactly what was synced
        let cfg = GameConfig()
        cfg.load(p)
        XCTAssertTrue(cfg.virtualGamepadEnabled && cfg.xboxControllerLayout && cfg.hardModeFt1 && cfg.newDataFt2 && !cfg.voiceMode)
        XCTAssertEqual(cfg.gameSpeed, 3)
        XCTAssertEqual(cfg.r2Speed, 3)
    }

    func testControlModesOtherThanPadTurnTheRemasterPadOff() {
        let p = platform()
        var s = LauncherSettings()
        s.controlMode = 1; s.save(p)
        XCTAssertEqual(p.store["virtualGamepadEnabled"], "false")
        XCTAssertEqual(LauncherSettings.load(p).controlMode, 1)
        s.controlMode = 2; s.save(p)
        XCTAssertEqual(LauncherSettings.load(p).controlMode, 2, "touchpad is remembered although the remaster only knows pad on/off")
    }

    func testLoadFollowsInGameChanges() {
        let p = platform()
        var s = LauncherSettings()
        s.controlMode = 2; s.fixedSpeed = 4; s.r2Speed = 4; s.save(p)
        p.store["virtualGamepadEnabled"] = "true"        // turned on from the in-game settings
        p.store["gameSpeed"] = "2"
        p.store["bgmEnabled"] = "false"
        let t = LauncherSettings.load(p)
        XCTAssertEqual(t.controlMode, 0)
        XCTAssertEqual(t.fixedSpeed, 2, "in-game change wins over the launcher's saved 4x")
        XCTAssertFalse(t.bgmEnabled)
        XCTAssertEqual(t.r2Speed, 4, "unchanged remaster value keeps the launcher's 4x")
    }

    func testFirstLaunchOnIosStartsWithDirectTouchBecauseThePadDefaultIsOff() {
        let p = platform()                                // no preferences at all
        let s = LauncherSettings.load(p)
        XCTAssertEqual(s.controlMode, 1)
        XCTAssertTrue(s.voiceMode)
        XCTAssertEqual(s.padScale, 1.25)
    }
}
