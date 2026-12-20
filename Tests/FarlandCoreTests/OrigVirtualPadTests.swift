import XCTest
@testable import FarlandCore

/// Original-mode virtual pad (Android VirtualPadOverlay): layout, hit-testing, stick math,
/// R2 speed rules. The UIKit overlay itself is not unit-testable here.
final class OrigVirtualPadTests: XCTestCase {
    private func layout(_ w: Float, _ h: Float, offsets: [Float] = [Float](repeating: 0, count: 16),
                        xbox: Bool = false, scale: Float = 1.25) -> OrigPadLayout {
        OrigPadLayout.compute(width: w, height: h, safeTop: 0, padScale: scale,
                              virtualFace: xbox ? FaceLayout.xbox : FaceLayout.nintendo, offsets: offsets)
    }

    func testLandscapeLayoutHasAllGroupsInsideScreen() {
        let l = layout(844, 390)
        XCTAssertEqual(l.groupRects.count, 8)
        for r in l.groupRects {
            XCTAssertGreaterThanOrEqual(r.minX, 0)
            XCTAssertGreaterThanOrEqual(r.minY, 0)
            XCTAssertLessThanOrEqual(r.maxX, 844)
            XCTAssertLessThanOrEqual(r.maxY, 390)
        }
        for btn in [OrigPadButton.a, .b, .x, .y, .l1, .l2, .r1, .r2, .menu, .cheat, .endTurn] {
            XCTAssertNotNil(l.rects[btn], "missing rect for \(btn)")
        }
        // D-pad bottom-left, ABXY bottom-right, stick above the d-pad in landscape.
        XCTAssertLessThan(l.dpadCenter.x, 422)
        XCTAssertGreaterThan(l.abxyCenter.x, 422)
        XCTAssertLessThan(l.stickCenter.y, l.dpadCenter.y)
    }

    func testPortraitLayoutStickBelowDpad() {
        let l = layout(390, 844)
        XCTAssertEqual(l.groupRects.count, 8)
        for r in l.groupRects {
            XCTAssertGreaterThanOrEqual(r.minX, 0)
            XCTAssertLessThanOrEqual(r.maxX, 390)
            XCTAssertLessThanOrEqual(r.maxY, 844)
        }
        XCTAssertGreaterThan(l.stickCenter.y, l.dpadCenter.y)
        XCTAssertEqual(l.stickCenter.x, 195, accuracy: 1)
    }

    func testHitTestButtonsAndDpad() {
        let l = layout(844, 390)
        let a = l.rects[.a]!
        XCTAssertEqual(l.hitTest(a.centerX, a.centerY), .a)
        let end = l.rects[.endTurn]!
        XCTAssertEqual(l.hitTest(end.centerX, end.centerY), .endTurn)
        XCTAssertEqual(l.hitTest(l.dpadCenter.x, l.dpadCenter.y - l.dpadArm), .up)
        XCTAssertEqual(l.hitTest(l.dpadCenter.x + l.dpadArm, l.dpadCenter.y), .right)
        XCTAssertNil(l.hitTest(l.dpadCenter.x, l.dpadCenter.y))          // dead center
        XCTAssertNil(l.hitTest(422, 195))                                  // middle of the screen
        XCTAssertTrue(l.hitStick(l.stickCenter.x, l.stickCenter.y))
        XCTAssertFalse(l.hitStick(l.stickCenter.x + l.stickBaseR * 2, l.stickCenter.y))
    }

    func testXboxLayoutSwapsFaceButtons() {
        let sw = layout(844, 390, xbox: false)
        let xb = layout(844, 390, xbox: true)
        // Switch: A right / B bottom. Xbox: A bottom / B right.
        XCTAssertGreaterThan(sw.rects[.a]!.centerX, sw.abxyCenter.x)
        XCTAssertEqual(xb.rects[.a]!.centerX, xb.abxyCenter.x, accuracy: 0.01)
        XCTAssertGreaterThan(xb.rects[.b]!.centerX, xb.abxyCenter.x)
    }

    func testOffsetsMoveGroupsAndClampInsideScreen() {
        var offsets = [Float](repeating: 0, count: 16)
        offsets[0] = 0.1; offsets[1] = -0.1          // d-pad right/up
        offsets[12] = 0.45; offsets[13] = 0.45       // stick far corner, must clamp on screen
        let base = layout(844, 390)
        let moved = layout(844, 390, offsets: offsets)
        XCTAssertEqual(moved.dpadCenter.x - base.dpadCenter.x, 84.4, accuracy: 0.5)
        XCTAssertEqual(moved.dpadCenter.y - base.dpadCenter.y, -39, accuracy: 0.5)
        XCTAssertLessThanOrEqual(moved.groupRects[6].maxX, 844 - 6 + 0.01)
        XCTAssertLessThanOrEqual(moved.groupRects[6].maxY, 390 - 6 + 0.01)
        // NaN offsets read as zero.
        var nan = [Float](repeating: 0, count: 16)
        nan[0] = .nan
        XCTAssertEqual(layout(844, 390, offsets: nan).dpadCenter.x, base.dpadCenter.x, accuracy: 0.01)
    }

    func testDpadDirectionRules() {
        let arm: Float = 60
        XCTAssertNil(OrigPadLayout.dpadDirection(dx: 5, dy: 0, arm: arm))        // dead zone
        XCTAssertNil(OrigPadLayout.dpadDirection(dx: 100, dy: 100, arm: arm))    // corner cut
        XCTAssertEqual(OrigPadLayout.dpadDirection(dx: 60, dy: 10, arm: arm), .right)
        XCTAssertEqual(OrigPadLayout.dpadDirection(dx: 10, dy: -60, arm: arm), .up)
        XCTAssertEqual(OrigPadLayout.dpadDirection(dx: 50, dy: 45, arm: arm), .right)  // diagonal forced
        // Slide hysteresis: small vertical bias does not flip a horizontal hold.
        XCTAssertEqual(OrigPadLayout.dpadSlideDirection(current: .right, dx: 50, dy: 55, arm: arm), .right)
        XCTAssertEqual(OrigPadLayout.dpadSlideDirection(current: .right, dx: 30, dy: 60, arm: arm), .down)
        XCTAssertEqual(OrigPadLayout.dpadSlideDirection(current: .right, dx: -60, dy: 10, arm: arm), .left)
        XCTAssertEqual(OrigPadLayout.dpadSlideDirection(current: .up, dx: 5, dy: -10, arm: arm), .up)
    }

    func testStickNormalizationAndSpeed() {
        let l = layout(844, 390)
        let full = l.stickNormalized(x: l.stickCenter.x + l.stickBaseR * 3, y: l.stickCenter.y)
        XCTAssertEqual(full.x, 1, accuracy: 0.001)
        XCTAssertEqual(full.y, 0, accuracy: 0.001)
        let half = l.stickNormalized(x: l.stickCenter.x + l.stickBaseR * 0.85 / 2, y: l.stickCenter.y)
        XCTAssertEqual(half.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(OrigPadLayout.stickMouseSpeed(magnitude: 0.1, sensitivity: 1), 0)   // dead zone
        XCTAssertEqual(OrigPadLayout.stickMouseSpeed(magnitude: 1, sensitivity: 1), 420, accuracy: 0.01)
        XCTAssertEqual(OrigPadLayout.stickMouseSpeed(magnitude: 1, sensitivity: 1.4), 588, accuracy: 0.01)
        let mid = OrigPadLayout.stickMouseSpeed(magnitude: 0.56, sensitivity: 1)
        XCTAssertGreaterThan(mid, 28)
        XCTAssertLessThan(mid, 420)
    }

    func testR2SpeedRules() {
        // Hold mode: R2 raises to r2Speed only while held, fixed speed is the floor.
        XCTAssertEqual(OrigPadLayout.effectiveSpeed(fixed: 1, r2HoldMode: true, r2Held: false, r2Speed: 3, r2ToggleSpeed: 1), 1)
        XCTAssertEqual(OrigPadLayout.effectiveSpeed(fixed: 1, r2HoldMode: true, r2Held: true, r2Speed: 3, r2ToggleSpeed: 1), 3)
        XCTAssertEqual(OrigPadLayout.effectiveSpeed(fixed: 4, r2HoldMode: true, r2Held: true, r2Speed: 2, r2ToggleSpeed: 1), 4)
        // Toggle mode cycles 1->2->3->4->1 regardless of r2Speed.
        XCTAssertEqual(OrigPadLayout.effectiveSpeed(fixed: 1, r2HoldMode: false, r2Held: false, r2Speed: 2, r2ToggleSpeed: 2), 2)
        XCTAssertEqual(OrigPadLayout.nextR2ToggleSpeed(1), 2)
        XCTAssertEqual(OrigPadLayout.nextR2ToggleSpeed(4), 1)
    }

    func testButtonConstantsMatchJava() {
        XCTAssertEqual(OrigPadButton.up.rawValue, 1)
        XCTAssertEqual(OrigPadButton.a.rawValue, 5)
        XCTAssertEqual(OrigPadButton.menu.rawValue, 13)
        XCTAssertEqual(OrigPadButton.endTurn.rawValue, 16)
        XCTAssertEqual(OrigPadButton.up.tileDelta?.dy, -1)
        XCTAssertNil(OrigPadButton.a.tileDelta)
        XCTAssertEqual(OrigPadLayout.groupNames.count, 8)
    }
}
