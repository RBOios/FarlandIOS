import XCTest
@testable import FarlandCore

/// APK v1.0.75 deltas: impact markers, bow flight math, config flags, GameUi.showNotice default.
final class GameEngineV75Tests: XCTestCase {
    private func parse(_ s: String) -> [ApdSprite.AnimStep] {
        var sfx = -1
        return ApdSprite.parseAnimScript(s, 10, &sfx, nil, 0, true)
    }

    func testImpactMarkerOutsideParentheses() {
        let steps = parse("S50 1,2A,3")
        XCTAssertEqual(steps.map { $0.frameIndex }, [1, 2, 3])
        XCTAssertEqual(steps.map { $0.impact }, [false, true, false])
        let anim = ApdSprite.Animation(name: "X", steps: steps, triggerSfxId: -1)
        XCTAssertEqual(anim.impactMs, 100)
        XCTAssertEqual(anim.totalDurationMs, 150)
    }

    func testImpactIgnoredInsideParenthesesAndAbsent() {
        let steps = parse("S40 1(7A),2")
        XCTAssertTrue(steps.allSatisfy { !$0.impact })
        XCTAssertEqual(ApdSprite.Animation(name: "X", steps: steps, triggerSfxId: -1).impactMs, -1)
    }

    func testImpactSurvivesMoveRescale() {
        let steps = parse("S50 1,2A M10,0")
        XCTAssertEqual(steps.map { $0.impact }, [false, true])
        XCTAssertEqual(steps.last?.moveX, 10)
    }

    func testRoundHalfAway() {
        XCTAssertEqual(GameEngine.roundHalfAway(2.4), 2)
        XCTAssertEqual(GameEngine.roundHalfAway(2.5), 3)
        XCTAssertEqual(GameEngine.roundHalfAway(-2.5), -3)
        XCTAssertEqual(GameEngine.roundHalfAway(0.49), 0)
    }

    func testBowSampleCountBounds() {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        XCTAssertEqual(e.bowSampleCount(0, 0, 1, 0), 11)      // floor of 2.3 clamps up to 11
        XCTAssertEqual(e.bowSampleCount(0, 0, 3, 4), 11)      // 5 * 2.3 = 11.5
        XCTAssertEqual(e.bowSampleCount(0, 0, 10, 0), 23)
        XCTAssertEqual(e.bowSampleCount(0, 0, 200, 0), 255)
        XCTAssertEqual(e.bowAimClip(0, 0, 3, 3), 0)           // no map: straight shot
    }

    func testArrowFlightRequiresBowAndAnimations() {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        let a = FarlandCore.Unit(), b = FarlandCore.Unit()
        XCTAssertEqual(e.startArrowFlight(a, b, 0, false), -1)
        XCTAssertNil(e.arrowFlight)
    }

    func testConfigDefaults() {
        let c = GameConfig()
        XCTAssertTrue(c.hudUnitButton && c.hudMapButton && c.hudSaveButton && c.hudCheatButton && c.hudMenuButton)
        XCTAssertFalse(c.restartStageOnWipe)
    }

    /// Regression: "\r\n" is a single Character in Swift. Real APD scripts separate tokens with CRLF.
    func testCrLfSeparatedScriptMatchesJava() {
        var sfx = -1
        let kick = "S50 P9,10,11\r\nM6,-6\r\nS50  P12-15\r\nS100 P15\r\nN4\r\nM2,0\r\nS100 P15-17\r\nM-2,4\r\nP9"
        let steps = ApdSprite.parseAnimScript(kick, 37, &sfx, nil, 0, true)
        XCTAssertEqual(steps.map { $0.frameIndex }, [9, 10, 11, 12, 13, 14, 15, 15, 15, 16, 17, 9])
        XCTAssertEqual(ApdSprite.Animation(name: "B.KICK", steps: steps, triggerSfxId: -1).totalDurationMs, 850)
        let lf = ApdSprite.parseAnimScript(kick.replacingOccurrences(of: "\r\n", with: "\n"), 37, &sfx, nil, 0, true)
        XCTAssertEqual(lf.map { $0.frameIndex }, steps.map { $0.frameIndex })
        XCTAssertEqual(lf.map { $0.durationMs }, steps.map { $0.durationMs })
        XCTAssertEqual(lf.map { $0.moveX }, steps.map { $0.moveX })
    }
}
