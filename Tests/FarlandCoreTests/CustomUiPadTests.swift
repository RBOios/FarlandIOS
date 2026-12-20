import XCTest
@testable import FarlandCore

/// Step 5b-4: on-screen gamepad (CustomUi+Pad.swift). Not compiled where this was written; run the CI.
final class CustomUiPadTests: XCTestCase {
    private func make(pad: Bool = true) -> (GameEngine, CustomUi, CustomUiTests.RecordingCanvas) {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        e.config.virtualGamepadEnabled = pad
        let ui = CustomUi(e)
        e.ui = ui
        e.state = .title
        return (e, ui, CustomUiTests.RecordingCanvas())
    }

    private func box(_ ui: CustomUi, _ id: String) -> CustomUi.HitBox? { ui.hitBoxes.first { $0.id == id } }

    func testPadHasAllButtonsInSwitchLayout() {
        let (_, ui, canvas) = make()
        ui.render(canvas, 0)
        for id in ["v_l2", "v_l1", "v_r2", "v_r1", "v_up", "v_dn", "v_lt", "v_rt", "v_a", "v_b", "v_x", "v_y", "v_sel", "v_sta"] {
            XCTAssertNotNil(box(ui, id), id)
        }
        XCTAssertTrue(canvas.texts.contains("닌텐도"))
        XCTAssertTrue(canvas.texts.contains("A"))
    }

    func testPadOffDrawsNothing() {
        let (_, ui, canvas) = make(pad: false)
        ui.render(canvas, 0)
        XCTAssertNil(box(ui, "v_a"))
        XCTAssertFalse(canvas.texts.contains("닌텐도"))
    }

    func testXboxLayoutSwapsAAndB() {
        let (e, ui, canvas) = make()
        ui.render(canvas, 0)
        let switchA = box(ui, "v_a")!
        e.config.setFaces(virtual: FaceLayout.xbox, physical: FaceLayout.xbox)
        ui.render(canvas, 0)
        let xboxA = box(ui, "v_a")!
        XCTAssertTrue(canvas.texts.contains("Xbox"))
        XCTAssertGreaterThan(switchA.x, xboxA.x)      // Switch: A on the right; Xbox: A at the bottom (same x as the centre)
        XCTAssertLessThan(switchA.y, xboxA.y)
    }

    func testDpadTapMovesTitleMenuSelection() {
        let (_, ui, canvas) = make()
        ui.render(canvas, 0)
        let down = box(ui, "v_dn")!
        let x = down.x + down.w / 2, y = down.y + down.h / 2
        ui.onPointerDown(x, y)
        XCTAssertEqual(ui.pressedId, "v_dn")
        ui.onPointerUp(x, y)
        XCTAssertEqual(ui.titleIdx, 1)
    }

    func testPortraitReservesControlArea() {
        let (_, ui, canvas) = make()
        canvas.width = 720
        canvas.height = 1280
        ui.render(canvas, 0)
        XCTAssertLessThan(ui.screenH, ui.surfaceH)
        XCTAssertEqual(ui.surfaceH, 1280)
    }

    func testLandscapeKeepsFullHeight() {
        let (_, ui, canvas) = make()
        ui.render(canvas, 0)
        XCTAssertEqual(ui.screenH, ui.surfaceH)
    }

    func testR2HoldIsPressReleaseBox() {
        let (e, ui, canvas) = make()
        ui.render(canvas, 0)
        let r2 = box(ui, "v_r2")!
        XCTAssertNil(r2.onClick)
        XCTAssertNotNil(r2.onPress)
        XCTAssertNotNil(r2.onRelease)
        let x = r2.x + r2.w / 2, y = r2.y + r2.h / 2
        ui.onPointerDown(x, y)
        ui.onPointerUp(x, y)
        _ = e
    }
}
