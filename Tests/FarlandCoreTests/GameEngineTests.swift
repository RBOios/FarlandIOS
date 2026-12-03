import XCTest
@testable import FarlandCore

final class GameEngineTests: XCTestCase {
    final class MockAudio: AudioBridge {
        var volumes: [Float] = []
        var stoppedLoop = 0, stoppedBgm = 0
        func playBgm(_ vfs: GameVfs, _ track: Int, _ loop: Bool) {}
        func playSfx(_ vfs: GameVfs, _ name: String, _ loop: Bool) {}
        func setBgmVolume(_ v: Float) { volumes.append(v) }
        func stopAll() {}
        func stopBgm() { stoppedBgm += 1 }
        func stopLoopSfx() { stoppedLoop += 1 }
    }
    final class MockPlatform: PlatformBridge {
        let mock = MockAudio()
        var store: [String: String] = [:]
        var vibrations: [(Int, Int)] = []
        var toasts: [String] = []
        var handlesReturnToLauncher = false
        var audio: AudioBridge { mock }
        var cacheDir: URL { URL(fileURLWithPath: NSTemporaryDirectory()) }
        var isAndroid: Bool { false }
        func getPreference(_ k: String, _ d: String) -> String { store[k] ?? d }
        func setPreference(_ k: String, _ v: String) { store[k] = v }
        func getSaveDir(_ v: GameVfs.GameVersion) -> URL { cacheDir }
        func requestExit() {}
        func onReturnToLauncher() -> Bool { handlesReturnToLauncher }
        func requestPickGameData(_ v: GameVfs.GameVersion, _ f: Bool) {}
        func showToast(_ m: String) { toasts.append(m) }
        func vibrate(_ a: Int, _ b: Int) { vibrations.append((a, b)) }
    }

    private func make() -> (GameEngine, MockPlatform) {
        let p = MockPlatform()
        return (GameEngine(platform: p, restoreSources: false), p)
    }

    func testInitialState() {
        let (e, _) = make()
        XCTAssertEqual(e.state, .launcher)
        XCTAssertEqual(e.gold, 200)
        XCTAssertEqual(e.units.count, 50)
        XCTAssertEqual(e.units[7]!.slotIndex, 7)
        XCTAssertEqual(e.clearObjective, "적 전멸")
        XCTAssertEqual(e.savedEventLabel, "restart")
        XCTAssertEqual(GameEngine.ALL_TOWN_ACCESS, (1 << GameData.FT2_TOWN_SPOTS.count) - 1)
        XCTAssertFalse(e.isFt2())
    }

    func testPaletteTintClampAndSnap() {
        let (e, _) = make()
        e.setPaletteTint(2.0, -1.0, 0.5, 0.1)
        XCTAssertEqual(e.palTargetR, 1.6); XCTAssertEqual(e.palTargetG, 0); XCTAssertEqual(e.palTargetB, 0.5)
        XCTAssertEqual(e.palSpeed, 0.5)
        XCTAssertEqual(e.palR, 1.0)                       // no snap
        e.setPaletteTint(0.2, 0.3, 0.4, 50)
        XCTAssertEqual(e.palR, 0.2); XCTAssertEqual(e.palG, 0.3); XCTAssertEqual(e.palB, 0.4)
        e.resetPaletteTint(60)
        XCTAssertEqual(e.palR, 1.0); XCTAssertEqual(e.whiteFlash, 0)
    }

    func testWhiteFlashAndWhiteOut() {
        let (e, _) = make()
        e.triggerWhiteFlash(3, 0.1)
        XCTAssertEqual(e.whiteFlash, 1.0); XCTAssertEqual(e.whiteFlashSpeed, 0.8)
        e.setWhiteOut(0.5, 100)
        XCTAssertEqual(e.whiteFlash, 0.5); XCTAssertEqual(e.whiteFlashTarget, 0.5)
    }

    func testFadeAndFt1Palette() {
        let (e, _) = make()
        e.startFade(false, 12)
        XCTAssertFalse(e.isFading())                      // already clear
        e.startFade(true, 12)
        XCTAssertTrue(e.isFading()); XCTAssertEqual(e.fadeSpeed, 2.16, accuracy: 1e-5)
        e.finishFadeImmediately()
        XCTAssertEqual(e.getFadeAlpha(), 1.0); XCTAssertFalse(e.isFading())
        e.startFt1EventPalette(1000)
        XCTAssertEqual(e.getFt1EventPaletteStep(1160), 10)    // 160ms * speed1 / 16
        XCTAssertEqual(e.getFt1EventPaletteStep(999_999), 128)
    }

    func testUnitAlphaFade() {
        let (e, _) = make()
        let u = e.units[0]!
        e.setUnitAlphaFade(u, 0.2, 2.0, 1)
        XCTAssertEqual(u.spriteAlpha, 0.2); XCTAssertEqual(u.spriteAlphaTarget, 1.0); XCTAssertEqual(u.spriteAlphaSpeed, 1.0)
        e.setUnitAlphaFade(u, -1, 0, 99)
        XCTAssertEqual(u.spriteAlpha, 0)
    }

    func testTownAccessMapping() {
        let (e, _) = make()
        e.townAccessMask = 0
        e.setTownAccess(3, true)
        XCTAssertEqual(e.townAccessMask, 1 << 3)          // setTownAccess uses the raw bit (1 << index)
        e.setTownAccess(3, false)
        XCTAssertEqual(e.townAccessMask, 0)
        e.setTownAccess(-1, true); e.setTownAccess(99, true)
        XCTAssertEqual(e.townAccessMask, 0)               // out of range ignored
        e.townAccessMask = 1 << 14                        // spot 13 -> bit 0, spots >= 14 -> bit 14
        XCTAssertTrue(e.isTownSpotAvailable(14))
        XCTAssertFalse(e.isTownSpotAvailable(13))
        e.townAccessMask = 1
        XCTAssertTrue(e.isTownSpotAvailable(13))
        e.townAccessMask = 1 << 1
        XCTAssertTrue(e.isTownSpotAvailable(0))           // index < 13 -> bit index + 1
        e.setTownTime(3); XCTAssertEqual(e.townTimeOfDay, 2)
        e.setTownTime(0); XCTAssertEqual(e.townTimeOfDay, 2)   // out of range ignored
    }

    func testResetCampaignState() {
        let (e, _) = make()
        e.gold = 5; e.currentStage = 9; e.episodeTitle = "x"; e.bagItemIds[3] = 4; e.flags[2] = 1
        e.ft2ExtraTail = [1, 2]; e.triggeredEvents.insert("a")
        e.resetCampaignState()
        XCTAssertEqual(e.gold, 200); XCTAssertEqual(e.currentStage, 1); XCTAssertEqual(e.episodeTitle, "")
        XCTAssertEqual(e.bagItemIds[3], 0); XCTAssertEqual(e.flags[2], 0)
        XCTAssertNil(e.ft2ExtraTail); XCTAssertEqual(e.triggeredEvents.count, 0)
    }

    func testAddGoldClamps() {
        let (e, _) = make()
        e.addGold(5_000_000); XCTAssertEqual(e.gold, 999_999)
        e.addGold(-9_999_999); XCTAssertEqual(e.gold, 0)
    }

    func testEffectiveSpeed() {
        let (e, _) = make()
        e.config.gameSpeed = 1; e.config.r2Speed = 3
        XCTAssertEqual(e.getEffectiveSpeed(), 1)
        e.fastForwardHeld = true
        XCTAssertEqual(e.getEffectiveSpeed(), 3)
        e.config.gameSpeed = 3; e.config.r2Speed = 1
        XCTAssertEqual(e.getEffectiveSpeed(), 3)
    }

    func testDashProgressIsFloatDivision() {
        let e = make().0
        let d = GameEngine.DashPresentation(e.units[0]!, 1000, 300, 0, 0)
        XCTAssertEqual(d.progress(1100), Float(100) / Float(300), accuracy: 1e-6)
        XCTAssertEqual(d.progress(5000), 1.0); XCTAssertEqual(d.progress(0), 0)
    }

    func testHapticScaling() {
        let (e, p) = make()
        e.config.hapticStrength = 0
        e.playHaptic(.hit); XCTAssertEqual(p.vibrations.count, 0)
        e.config.hapticStrength = 1
        e.playHaptic(.hit)
        XCTAssertEqual(p.vibrations[0].0, 37); XCTAssertEqual(p.vibrations[0].1, 101)      // 46*0.8=36.8, 184*0.55=101.2
        e.config.hapticStrength = 3
        e.playHaptic(.defeat)
        XCTAssertEqual(p.vibrations[1].0, 84); XCTAssertEqual(p.vibrations[1].1, 255)      // 70*1.2, min(255, 235*1.28)
        e.config.hapticStrength = 2
        e.playHaptic(.confirm)
        XCTAssertEqual(p.vibrations[2].0, 25); XCTAssertEqual(p.vibrations[2].1, 115)
    }

    func testBgmFadeUsesFloatMath() {
        let (e, p) = make()
        e.vfs = nil
        e.currentBgmId = 3
        e.config.bgmEnabled = true
        e.config.gameSpeed = 1
        e.bgmVolume = 0.85
        e.fadeBgm(1000, 1000, 0)
        XCTAssertTrue(e.isBgmFading())
        e.updateBgmFade(1500)
        XCTAssertEqual(e.bgmVolume, 0.85 * 0.5, accuracy: 1e-5)
        e.updateBgmFade(2500)
        XCTAssertFalse(e.isBgmFading())
        XCTAssertEqual(e.currentBgmId, -1)                // target 0 -> stopBgm
        XCTAssertGreaterThan(p.mock.stoppedBgm, 0)
    }

    func testShowStoryOverlayRules() {
        let (e, _) = make()
        e.state = .event
        e.showStoryOverlay("  ", "ENDING")
        XCTAssertEqual(e.storyText, "Fin."); XCTAssertEqual(e.state, .storyScroll); XCTAssertEqual(e.stateAfterStory, .title)
        e.state = .event
        e.showStoryOverlay("hi", "")
        XCTAssertEqual(e.stateAfterStory, .event)
    }

    func testGotMessagesFt1() {
        let e = make().0
        XCTAssertEqual(e.gotGoldMessage(50), "50Gold를(을) 손에 넣었다")
        XCTAssertEqual(e.gotItemMessage(nil, "검"), "검를(을) 손에 넣었다")
    }

    func testRegisterSourceRejectsMissing() {
        let (e, p) = make()
        XCTAssertFalse(e.registerGameSource(URL(fileURLWithPath: "/nonexistent/zzz"), .ft1, true))
        XCTAssertNil(e.ft1Source)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("empty-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertFalse(e.registerGameSource(dir, .ft2, true))
        XCTAssertEqual(p.toasts.count, 1)
        XCTAssertNil(p.store["ft2_path"])
    }

    func testFt2FinalePhaseMapping() {
        XCTAssertEqual(GameEngine.ft2FinalePhaseForMap(35), 0)
        XCTAssertEqual(GameEngine.ft2FinalePhaseForMap(69), 3)
        XCTAssertEqual(GameEngine.ft2FinalePhaseForMap(1), -1)
    }
}
