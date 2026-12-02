import XCTest
@testable import FarlandCore

/// Step 5b-1: CustomUi skeleton and widgets (no game data needed).
final class CustomUiTests: XCTestCase {
    /// Records every draw call so layout / hit-box behaviour can be checked without pixels.
    final class RecordingCanvas: UiCanvas {
        var width = 1280
        var height = 720
        var texts: [String] = []
        var rects = 0
        func drawBitmap(_ pixels: [UInt32], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int) {}
        func drawFramebuffer(_ pixels: [UInt32], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int) {}
        func drawLine(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, _ strokeWidth: Float, _ color: UInt32) {}
        func drawText(_ text: String, _ x: Float, _ y: Float, _ size: Float, _ color: UInt32, _ bold: Bool, _ align: Int) { texts.append(text) }
        func fillCircle(_ cx: Float, _ cy: Float, _ r: Float, _ color: UInt32) {}
        func fillGradientRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ top: UInt32, _ bottom: UInt32) { rects += 1 }
        func fillRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: UInt32) { rects += 1 }
        func fillRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ color: UInt32) { rects += 1 }
        func measureText(_ text: String, _ size: Float, _ bold: Bool) -> Float { Float(text.count) * size * 0.6 }
        func setCrispPixels(_ crisp: Bool) {}
        func strokeCircle(_ cx: Float, _ cy: Float, _ r: Float, _ strokeWidth: Float, _ color: UInt32) {}
        func strokeRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ strokeWidth: Float, _ color: UInt32) {}
    }

    private func make() -> (GameEngine, CustomUi) {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        return (e, ui)
    }

    func testDarkenArgbMatchesJava() {
        // Java: darkenArgb(0xFF204080, 0.5) -> alpha kept, channels (int)(c * 0.5)
        let out = UInt32(bitPattern: CustomUi.darkenArgb(Int32(bitPattern: 0xFF204080), 0.5))
        XCTAssertEqual(out, 0xFF102040)
    }

    func testCleanStoryLineStripsLayoutTags() {
        XCTAssertEqual(CustomUi.cleanStoryLine("/C 제목"), "제목")
        XCTAssertEqual(CustomUi.cleanStoryLine("  /l왼쪽 "), "왼쪽")
        XCTAssertEqual(CustomUi.cleanStoryLine("/X 그대로"), "/X 그대로")
        XCTAssertEqual(CustomUi.cleanStoryLine(""), "")
    }

    func testTruncate() {
        XCTAssertEqual(CustomUi.truncate("abcdef", 6), "abcdef")
        XCTAssertEqual(CustomUi.truncate("abcdefg", 6), "abcde…")
        XCTAssertEqual(CustomUi.truncate(nil, 6), "")
    }

    func testNoticeOpensYesNoOverlayWithSingleButton() {
        let (e, ui) = make()
        e.state = .title
        ui.showNotice("끝")
        XCTAssertEqual(ui.overlay, .yesNo)
        XCTAssertNil(ui.noLabel)
        XCTAssertTrue(ui.hasOverlay())
        let canvas = RecordingCanvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("끝"))
        XCTAssertTrue(canvas.texts.contains("확인"))
        // CONFIRM closes it
        XCTAssertTrue(ui.onActionDown(.confirm))
        XCTAssertEqual(ui.overlay, .none)
    }

    func testTitleMenuNavigationWraps() {
        let (e, ui) = make()
        e.state = .title
        XCTAssertTrue(ui.onActionDown(.up))
        XCTAssertEqual(ui.titleIdx, 5)
        XCTAssertTrue(ui.onActionDown(.down))
        XCTAssertEqual(ui.titleIdx, 0)
    }

    func testTitleMenuRendersAndRowsAreTappable() {
        let (e, ui) = make()
        e.state = .title
        let canvas = RecordingCanvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("스테이지 선택"))
        XCTAssertGreaterThanOrEqual(ui.hitBoxes.count, 6)
    }

    func testYesNoLeftRightMovesFocusAndCancelRunsNo() {
        let (e, ui) = make()
        e.state = .battlePlayer
        var no = 0
        ui.openYesNo("t", "m", {}, { no += 1 })
        XCTAssertTrue(ui.onActionDown(.right))
        XCTAssertEqual(ui.focusIdx, 1)
        XCTAssertTrue(ui.onActionDown(.cancel))
        XCTAssertEqual(no, 1)
    }

    func testClampScrollKeepsFocusVisible() {
        let (_, ui) = make()
        ui.scrollOffset = 0
        ui.clampScroll(9, 20, 5)
        XCTAssertEqual(ui.scrollOffset, 5)
        ui.clampScroll(0, 20, 5)
        XCTAssertEqual(ui.scrollOffset, 0)
        ui.clampScroll(19, 20, 5)
        XCTAssertEqual(ui.scrollOffset, 15)
    }
}
