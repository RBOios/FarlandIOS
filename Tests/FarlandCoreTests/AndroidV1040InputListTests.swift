import XCTest
@testable import FarlandCore

/// Android v1.0.40 transplant (B group): original-mode overlay list pad navigation,
/// per-source virtual/physical press tracking across modal transitions, pause /
/// disconnect release, and staged ZIP tmp-folder exclusion. The SwiftUI rendering,
/// ScrollViewReader reveal and GameController wiring have no unit-test target and
/// need device checks; the pure decisions they call are covered here.
final class AndroidV1040InputListTests: XCTestCase {

    // MARK: press tracking (EmuSurfaceView.PadListener)

    func testOverlayPressNeverReleasesToGame() {
        var t = OrigPadPressTracker()
        // Pressed while the menu is open, released after it closed: no game release.
        XCTAssertEqual(t.press(.physical, .a, overlayOpen: true), .overlay)
        XCTAssertFalse(t.release(.physical, .a))
        // Same for the virtual pad.
        XCTAssertEqual(t.press(.virtual, .b, overlayOpen: true), .overlay)
        XCTAssertFalse(t.release(.virtual, .b))
    }

    func testForwardedPressReleasesEvenInsideOverlay() {
        var t = OrigPadPressTracker()
        XCTAssertEqual(t.press(.virtual, .a, overlayOpen: false), .forward)
        // Menu opens while A is held; the release still reaches the game exactly once.
        XCTAssertTrue(t.release(.virtual, .a))
        XCTAssertFalse(t.release(.virtual, .a))
    }

    func testDuplicatePressFromSameSourceIgnored() {
        var t = OrigPadPressTracker()
        XCTAssertEqual(t.press(.physical, .up, overlayOpen: false), .forward)
        XCTAssertEqual(t.press(.physical, .up, overlayOpen: false), .ignore)
        XCTAssertTrue(t.release(.physical, .up))
    }

    func testVirtualAndPhysicalShareOneButton() {
        var t = OrigPadPressTracker()
        XCTAssertEqual(t.press(.virtual, .a, overlayOpen: false), .forward)
        XCTAssertEqual(t.press(.physical, .a, overlayOpen: false), .ignore)
        // Virtual lets go first: physical still holds A, so no release yet.
        XCTAssertFalse(t.release(.virtual, .a))
        XCTAssertTrue(t.isHeld(.a))
        XCTAssertTrue(t.release(.physical, .a))
    }

    func testRightClickPillSharesGroupWithB() {
        var t = OrigPadPressTracker()
        XCTAssertEqual(t.press(.virtual, .rclickPill, overlayOpen: false), .forward)
        XCTAssertEqual(t.press(.physical, .b, overlayOpen: false), .ignore)
        XCTAssertFalse(t.release(.virtual, .rclickPill))
        XCTAssertTrue(t.release(.physical, .b))
    }

    func testOverlayPressDoesNotBlockForwardedRelease() {
        var t = OrigPadPressTracker()
        XCTAssertEqual(t.press(.virtual, .r2, overlayOpen: false), .forward)
        // Physical R2 pressed inside the overlay is navigation only; releasing it
        // must not clear the virtual pad's forwarded R2 (배속) state.
        XCTAssertEqual(t.press(.physical, .r2, overlayOpen: true), .overlay)
        XCTAssertFalse(t.release(.physical, .r2))
        XCTAssertTrue(t.release(.virtual, .r2))
    }

    func testReleaseAllOnlyForwardsForwardedPresses() {
        var t = OrigPadPressTracker()
        _ = t.press(.physical, .a, overlayOpen: false)      // forwarded
        _ = t.press(.physical, .down, overlayOpen: true)    // overlay only
        _ = t.press(.virtual, .b, overlayOpen: false)       // other source, untouched
        XCTAssertEqual(t.releaseAll(.physical), [.a])
        XCTAssertFalse(t.isHeld(.a))
        XCTAssertFalse(t.isHeld(.down))
        XCTAssertTrue(t.isHeld(.b))
        XCTAssertEqual(t.releaseAll(.virtual), [.b])
    }

    // MARK: dialog focus (RpgOverlayUi WIN_DIALOG)

    func testDialogFocusSkipsInstructionRowIn143() {
        // DLG 143: save slots (kind 3) then a trailing instruction (kind 0).
        let kinds = [3, 3, 3, 0]
        var f = OrigOverlayFocus(focus: 2)
        f.moveDialog(step: 1, rowKinds: kinds, dlgId: 143)
        XCTAssertEqual(f.focus, 2, "focus must not land on the 안내문")
        f.moveDialog(step: -1, rowKinds: kinds, dlgId: 143)
        XCTAssertEqual(f.focus, 1)
        // Other dialogs may focus header rows, and neither wraps.
        var g = OrigOverlayFocus(focus: 2)
        g.moveDialog(step: 1, rowKinds: kinds, dlgId: 107)
        XCTAssertEqual(g.focus, 3)
        g.moveDialog(step: 1, rowKinds: kinds, dlgId: 107)
        XCTAssertEqual(g.focus, 3)
        var h = OrigOverlayFocus(focus: 0)
        h.moveDialog(step: -1, rowKinds: kinds, dlgId: 143)
        XCTAssertEqual(h.focus, 0)
    }

    func testDialogMoveResetsSubCol() {
        var f = OrigOverlayFocus(focus: 0, subCol: 2)
        f.moveDialog(step: 1, rowKinds: [3, 3], dlgId: 143)
        XCTAssertEqual(f.focus, 1)
        XCTAssertEqual(f.subCol, 0)
    }

    func testInitialDialogFocusPrefersSelectionThenStepper() {
        XCTAssertEqual(OrigOverlayFocus.initialDialogFocus(
            rowKinds: [0, 3, 3, 4], selected: [false, false, true, false]), 2)
        XCTAssertEqual(OrigOverlayFocus.initialDialogFocus(
            rowKinds: [0, 3, 4], selected: [false, false, false]), 2)
        XCTAssertEqual(OrigOverlayFocus.initialDialogFocus(
            rowKinds: [0, 3], selected: [false, false]), 0)
        XCTAssertEqual(OrigOverlayFocus.initialDialogFocus(rowKinds: [], selected: []), 0)
    }

    func testDialogConfirmFooterChosenByLeftRightWins() {
        // subCol 0 on an enabled list item: select/execute the row.
        XCTAssertEqual(OrigOverlayFocus(focus: 1, subCol: 0)
            .dialogConfirm(rowKind: 3, rowEnabled: true, footerEnabled: [true, true]), .row)
        // Left/right moved to the second footer button: A presses that, not the row.
        XCTAssertEqual(OrigOverlayFocus(focus: 1, subCol: 1)
            .dialogConfirm(rowKind: 3, rowEnabled: true, footerEnabled: [true, true]), .footer(1))
        // Header row / disabled row falls through to the primary footer button.
        XCTAssertEqual(OrigOverlayFocus(focus: 0, subCol: 0)
            .dialogConfirm(rowKind: 0, rowEnabled: false, footerEnabled: [true, true]), .footer(0))
        XCTAssertEqual(OrigOverlayFocus(focus: 0, subCol: 0)
            .dialogConfirm(rowKind: 2, rowEnabled: false, footerEnabled: [true]), .footer(0))
        // Disabled footer button: nothing happens.
        XCTAssertEqual(OrigOverlayFocus(focus: 0, subCol: 1)
            .dialogConfirm(rowKind: 0, rowEnabled: false, footerEnabled: [true, false]), .none)
        // No footer buttons at all: A closes.
        XCTAssertEqual(OrigOverlayFocus(focus: 0, subCol: 0)
            .dialogConfirm(rowKind: 0, rowEnabled: false, footerEnabled: []), .close)
    }

    func testSubColClamps() {
        var f = OrigOverlayFocus()
        f.moveSubCol(step: -1, count: 3)
        XCTAssertEqual(f.subCol, 0)
        f.moveSubCol(step: 1, count: 3)
        f.moveSubCol(step: 1, count: 3)
        f.moveSubCol(step: 1, count: 3)
        XCTAssertEqual(f.subCol, 2)
        f.moveSubCol(step: 1, count: 0)
        XCTAssertEqual(f.subCol, 0)
    }

    // MARK: system menu / popup focus

    func testWrappedFocus() {
        var f = OrigOverlayFocus(focus: 13)
        f.moveWrapped(step: 1, count: 14)
        XCTAssertEqual(f.focus, 0)
        f.moveWrapped(step: -1, count: 14)
        XCTAssertEqual(f.focus, 13)
        f.moveWrapped(step: 1, count: 0)
        XCTAssertEqual(f.focus, 13)
    }

    func testPopupFocusSkipsSeparatorsAndDisabled() {
        // back row, item, separator, disabled, item
        let selectable = [true, true, false, false, true]
        var f = OrigOverlayFocus(focus: 1)
        f.movePopup(step: 1, selectable: selectable)
        XCTAssertEqual(f.focus, 4)
        f.movePopup(step: 1, selectable: selectable)
        XCTAssertEqual(f.focus, 0, "wraps to the back row")
        f.movePopup(step: -1, selectable: selectable)
        XCTAssertEqual(f.focus, 4)
        XCTAssertEqual(OrigOverlayFocus.firstSelectable([false, false, true]), 2)
        XCTAssertEqual(OrigOverlayFocus.firstSelectable([false]), 0)
    }

    // MARK: double tap

    func testRowTapDoubleClickWindow() {
        var t = OrigRowTapTracker()
        XCTAssertFalse(t.tap(row: 5, now: 100.0, wasSelected: false))
        XCTAssertTrue(t.tap(row: 5, now: 100.4, wasSelected: false), "within 450 ms")
        // The execute action (type 3) forgets the tap.
        t.noteAction(type: 3)
        XCTAssertFalse(t.tap(row: 5, now: 100.5, wasSelected: false))
        // A plain select (type 2) keeps it, so select-then-tap still executes.
        t.noteAction(type: 2)
        XCTAssertTrue(t.tap(row: 5, now: 100.8, wasSelected: false))
    }

    func testRowTapSelectedRowAndWindowReset() {
        var t = OrigRowTapTracker()
        XCTAssertTrue(t.tap(row: 2, now: 0, wasSelected: true))
        // A new dialog resets: the previous window's tap must not carry over.
        t.reset()
        XCTAssertFalse(t.tap(row: 2, now: 0.1, wasSelected: false))
        // Different row / expired window are single taps.
        XCTAssertFalse(t.tap(row: 3, now: 0.2, wasSelected: false))
        XCTAssertFalse(t.tap(row: 3, now: 1.0, wasSelected: false))
    }

    // MARK: staged ZIP tmp folders

    func testStagedTmpExclusion() {
        let gd = "/data/gamedata"
        XCTAssertTrue(OrigStagedGamePath.isStaged(path: gd + "/ft1_unpacked_tmp", gameData: gd))
        XCTAssertTrue(OrigStagedGamePath.isStaged(path: gd + "/ft2_unpacked_tmp/DATA", gameData: gd))
        XCTAssertFalse(OrigStagedGamePath.isStaged(path: gd + "/FT2_Win_261004", gameData: gd))
        XCTAssertFalse(OrigStagedGamePath.isStaged(path: gd, gameData: gd))
        // Same folder name outside the app gamedata is the user's own copy.
        XCTAssertFalse(OrigStagedGamePath.isStaged(path: "/sdcard/ft2_unpacked_tmp", gameData: gd))
        XCTAssertFalse(OrigStagedGamePath.isStaged(path: gd + "2/ft2_unpacked_tmp", gameData: gd))
        // Saved-path restore variant.
        XCTAssertTrue(OrigStagedGamePath.hasStagedComponent(path: "/docs/ft2_unpacked_tmp"))
        XCTAssertTrue(OrigStagedGamePath.hasStagedComponent(path: "/docs/ft1_unpacked_tmp/sub"))
        XCTAssertFalse(OrigStagedGamePath.hasStagedComponent(path: "/docs/FT2_Win_261004"))
        XCTAssertFalse(OrigStagedGamePath.hasStagedComponent(path: "/docs/ft2_unpacked_tmp2"))
    }
}
