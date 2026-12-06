import XCTest
@testable import FarlandCore

/// Settings screen of 0.8.4: fold-out groups + a draggable scrollbar (no more "이전 / 다음" pages).
final class SettingsScrollbarTests: XCTestCase {
    private func make() -> (GameEngine, CustomUi) {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        e.state = .title
        return (e, ui)
    }

    func testFoldedScreenFitsWithoutScrollbar() {
        let (_, ui) = make()
        ui.openSettings()
        ui.render(CustomUiBattleTests.Canvas(), 0)
        XCTAssertNil(ui.settingsBar, "9 folded rows fit in the window, so there is nothing to scroll")
    }

    func testUnfoldingEverythingShowsAScrollbarAndNoPageButtons() {
        let (_, ui) = make()
        ui.openSettings()
        for g in 0..<CustomUi.settingGroups.count { ui.settingsOpenGroups.insert(g) }
        let c = CustomUiBattleTests.Canvas()
        ui.render(c, 0)
        let bar = try! XCTUnwrap(ui.settingsBar)
        XCTAssertEqual(bar.total, 35)
        XCTAssertLessThan(bar.perPage, 35)
        XCTAssertGreaterThan(bar.h, bar.thumbH)
        XCTAssertFalse(c.texts.contains("▲ 이전") || c.texts.contains("다음 ▼"))      // the old page buttons are gone
    }

    func testDraggingTheThumbScrollsAndKeepsFocusOnScreen() {
        let (_, ui) = make()
        ui.openSettings()
        for g in 0..<CustomUi.settingGroups.count { ui.settingsOpenGroups.insert(g) }
        ui.render(CustomUiBattleTests.Canvas(), 0)
        let bar = try! XCTUnwrap(ui.settingsBar)
        ui.focusIdx = 0
        ui.onPointerDown(bar.x + bar.w / 2, bar.y + bar.h - 1)          // grab the bottom of the track
        XCTAssertTrue(ui.draggingSettingsBar)
        XCTAssertEqual(ui.scrollOffset, bar.total - bar.perPage)        // thumb at the very end -> last page
        XCTAssertGreaterThanOrEqual(ui.focusIdx, ui.scrollOffset)       // focus follows, otherwise the next frame scrolls back
        ui.onPointerMove(bar.x + bar.w / 2, bar.y, true)                // drag back to the top
        XCTAssertEqual(ui.scrollOffset, 0)
        ui.onPointerUp(bar.x, bar.y)
        XCTAssertFalse(ui.draggingSettingsBar)
        ui.render(CustomUiBattleTests.Canvas(), 1)
        XCTAssertEqual(ui.scrollOffset, 0, "rendering after the drag must not undo it")
    }

    func testTappingTheTrackDoesNotToggleTheRowUnderneath() {
        let (e, ui) = make()
        ui.openSettings()
        for g in 0..<CustomUi.settingGroups.count { ui.settingsOpenGroups.insert(g) }
        ui.render(CustomUiBattleTests.Canvas(), 0)
        let bar = try! XCTUnwrap(ui.settingsBar)
        let before = e.config.crispPixels
        ui.onPointerDown(bar.x + bar.w / 2, bar.y + bar.h / 2)
        ui.onPointerUp(bar.x + bar.w / 2, bar.y + bar.h / 2)
        XCTAssertEqual(e.config.crispPixels, before)
        XCTAssertGreaterThan(ui.scrollOffset, 0)                        // jumped towards the middle
    }

    func testClosingTheScreenOrFoldingBackRemovesTheBar() {
        let (_, ui) = make()
        ui.openSettings()
        for g in 0..<CustomUi.settingGroups.count { ui.settingsOpenGroups.insert(g) }
        ui.render(CustomUiBattleTests.Canvas(), 0)
        XCTAssertNotNil(ui.settingsBar)
        ui.settingsOpenGroups.removeAll()
        ui.scrollOffset = 3
        ui.render(CustomUiBattleTests.Canvas(), 1)
        XCTAssertNil(ui.settingsBar)
        XCTAssertEqual(ui.scrollOffset, 0, "everything fits again, so the scroll position is reset")
    }
}
