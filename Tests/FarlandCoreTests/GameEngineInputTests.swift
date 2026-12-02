import XCTest
@testable import FarlandCore

/// Step 4c-10: input routing (no game data needed) + picking helpers on real maps (FT1_ZIP / FT2_ZIP).
final class GameEngineInputTests: XCTestCase {
    /// Records every GameUi call the engine makes.
    final class RecordingUi: GameUi {
        var calls: [String] = []
        var consume = false
        var shopOpen = false
        var overlay = false
        func closeAllOverlays() { calls.append("closeAllOverlays") }
        func hasOverlay() -> Bool { overlay }
        var isShopOverlayOpen: Bool { shopOpen }
        func onEnterTitle() { calls.append("onEnterTitle") }
        func onEnterLauncher() { calls.append("onEnterLauncher") }
        func openSystemMenu() { calls.append("openSystemMenu") }
        func openActionMenu(_ unit: FarlandCore.Unit) { calls.append("openActionMenu") }
        func openTownMenu() { calls.append("openTownMenu") }
        func openMagicPicker(_ unit: FarlandCore.Unit) { calls.append("openMagicPicker") }
        func openItemPicker() { calls.append("openItemPicker") }
        func toggleCheatMenu() { calls.append("toggleCheatMenu") }
        func openUnitSheetFor(_ unit: FarlandCore.Unit) { calls.append("openUnitSheetFor") }
        func openUnitSheet() { calls.append("openUnitSheet") }
        func openShop(_ items: [Int]) { calls.append("openShop") }
        func openSettings() { calls.append("openSettings") }
        func openMinimap() { calls.append("openMinimap") }
        func openExpDistribution(_ exp: Int) { calls.append("openExpDistribution") }
        func confirmMagicCast(_ onConfirm: @escaping () -> Void) { calls.append("confirmMagicCast") }
        func confirmEndTurn() { calls.append("confirmEndTurn") }
        func confirmCompletedPlayerTurn() { calls.append("confirmCompletedPlayerTurn") }
        func render(_ canvas: UiCanvas, _ nowMs: Int64) {}
        func onPointerDown(_ x: Float, _ y: Float) { calls.append("down \(x),\(y)") }
        func onPointerMove(_ x: Float, _ y: Float, _ dragging: Bool) { calls.append("move \(x),\(y),\(dragging)") }
        func onPointerUp(_ x: Float, _ y: Float) { calls.append("up \(x),\(y)") }
        func onRightClick(_ x: Float, _ y: Float) { calls.append("right \(x),\(y)") }
        func onActionDown(_ action: InputAction) -> Bool { calls.append("action \(action)"); return consume }
    }

    private func make() -> (GameEngine, RecordingUi, GameEngineTests.MockPlatform) {
        let p = GameEngineTests.MockPlatform()
        let e = GameEngine(platform: p, restoreSources: false)
        let ui = RecordingUi()
        e.ui = ui
        return (e, ui, p)
    }
    private func hero(_ e: GameEngine, _ slot: Int, id: Int, x: Int, y: Int) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot; u.unitId = id; u.team = 0; u.mapX = x; u.mapY = y
        u.maxHp = 30; u.curHp = 30
        e.units[slot] = u
        return u
    }
    private func other(_ ui: RecordingUi) -> [String] { ui.calls.filter { !$0.hasPrefix("action ") } }

    // MARK: speed / zoom

    func testFastForwardHoldAndRelease() {
        let (e, _, _) = make()
        e.onActionDown(.fastForward)
        XCTAssertTrue(e.isR2FastForwardHeld())
        e.onActionUp(.fastForward)
        XCTAssertFalse(e.isR2FastForwardHeld())
    }

    func testSpeedCycleInHoldModeActsAsFastForward() {
        let (e, _, _) = make()
        e.config.r2HoldMode = true
        e.onActionDown(.speedCycle)
        XCTAssertTrue(e.isR2FastForwardHeld())
        e.onActionUp(.speedCycle)
        XCTAssertFalse(e.isR2FastForwardHeld())
    }

    func testSpeedCycleInToggleModeSteps1To3AndSaves() {
        let (e, _, p) = make()
        e.config.r2HoldMode = false
        e.onActionDown(.speedCycle)
        XCTAssertEqual(e.config.gameSpeed, 2)
        XCTAssertEqual(e.banner.text, "배속 고정: 2x 고정")
        XCTAssertEqual(p.store["gameSpeed"], "2")
        e.onActionDown(.speedCycle); XCTAssertEqual(e.config.gameSpeed, 3)
        e.onActionDown(.speedCycle); XCTAssertEqual(e.config.gameSpeed, 1)
        e.fastForwardHeld = true
        e.onActionUp(.speedCycle)                            // toggle mode: release does not clear the hold
        XCTAssertTrue(e.fastForwardHeld)
    }

    func testZoomToggleCyclesThreeModes() {
        let (e, _, p) = make()
        e.onActionDown(.zoomToggle)
        XCTAssertEqual(e.config.zoomMode, 1)
        XCTAssertEqual(e.banner.text, "화면 모드: 전체 채우기")
        e.onActionDown(.zoomToggle); XCTAssertEqual(e.banner.text, "화면 모드: 확대 (1.25x)")
        e.onActionDown(.zoomToggle); XCTAssertEqual(e.banner.text, "화면 모드: 화면 맞춤 (4:3)")
        XCTAssertEqual(p.store["zoomMode"], "0")
    }

    // MARK: story / event / town

    func testStoryScrollConfirmReturnsToTheStoredState() {
        let (e, ui, _) = make()
        e.state = .storyScroll
        e.stateAfterStory = .title
        e.onActionDown(.up)                                  // ignored
        XCTAssertEqual(e.state, .storyScroll)
        e.onActionDown(.confirm)
        XCTAssertEqual(e.state, .title)
        XCTAssertEqual(ui.calls, ["onEnterTitle"])           // the UI never saw the action
    }

    func testEventStateRoutesConfirmAndMenu() {
        let (e, ui, _) = make()
        e.state = .event
        e.onActionDown(.menu)
        XCTAssertEqual(other(ui), ["openSystemMenu"])
        ui.calls.removeAll()
        e.onActionDown(.up)
        XCTAssertEqual(other(ui), [])                        // nothing else is handled during events
    }

    func testTownMenuUnitListAndConfirm() {
        let (e, ui, _) = make()
        e.state = .town
        e.onActionDown(.menu); e.onActionDown(.unitList)
        e.townHoverSpot = -1
        e.onActionDown(.confirm)
        XCTAssertEqual(other(ui), ["openSystemMenu", "openUnitSheet", "openTownMenu"])
    }

    // MARK: global hot keys

    func testCheatMenuAndSettingsOnlyOutsideTitle() {
        let (e, ui, _) = make()
        e.state = .title
        e.onActionDown(.cheatMenu); e.onActionDown(.settings)
        XCTAssertEqual(other(ui), [])
        e.state = .battlePlayer
        e.onActionDown(.cheatMenu); e.onActionDown(.settings)
        XCTAssertEqual(other(ui), ["toggleCheatMenu", "openSettings"])
    }

    func testShopOverlayBlocksCheatSettingsAndQuickLoad() {
        let (e, ui, _) = make()
        e.state = .battlePlayer
        ui.shopOpen = true
        e.onActionDown(.cheatMenu); e.onActionDown(.settings); e.onActionDown(.quickLoad)
        XCTAssertEqual(ui.calls, [])
    }

    func testQuickSaveOutsideBattleFallsThroughToTheUi() {
        let (e, ui, _) = make()
        e.state = .town
        e.onActionDown(.quickSave)
        XCTAssertEqual(ui.calls, ["action quickSave"])
    }

    func testUiConsumingAnActionStopsTheEngine() {
        let (e, ui, _) = make()
        e.state = .battlePlayer
        ui.consume = true
        e.onActionDown(.endTurn)
        XCTAssertEqual(ui.calls, ["action endTurn"])
    }

    // MARK: battle

    func testBattleKeysEndTurnMenuAndCycling() {
        let (e, ui, _) = make()
        e.state = .battlePlayer
        _ = hero(e, 0, id: 1, x: 1, y: 1)
        _ = hero(e, 1, id: 2, x: 2, y: 2)
        e.cursorX = 1; e.cursorY = 1
        e.onActionDown(.nextUnit)
        XCTAssertEqual([e.cursorX, e.cursorY], [2, 2])
        e.onActionDown(.prevUnit)
        XCTAssertEqual([e.cursorX, e.cursorY], [1, 1])
        e.onActionDown(.endTurn)
        e.onActionDown(.menu)
        e.onActionDown(.unitList)
        e.onActionDown(.minimap)                             // no map loaded: ignored
        XCTAssertEqual(other(ui), ["confirmEndTurn", "openSystemMenu", "openUnitSheet"])
    }

    func testWaitDirectionBlockReturnsAfterEveryCase() {
        let (e, ui, _) = make()
        e.state = .battlePlayer
        let u = hero(e, 0, id: 1, x: 3, y: 3)
        e.selectedUnit = u
        e.battleSub = .waitDir
        e.onActionDown(.up);    XCTAssertEqual(u.dir, 3)
        e.onActionDown(.down);  XCTAssertEqual(u.dir, 0)
        e.onActionDown(.left);  XCTAssertEqual(u.dir, 2)
        e.onActionDown(.right); XCTAssertEqual(u.dir, 1)
        e.onActionDown(.endTurn)                             // smali: ignored while choosing a facing
        e.onActionDown(.nextUnit)
        XCTAssertEqual(other(ui), [])
        e.onActionDown(.confirm)
        XCTAssertFalse(u.canAct)                             // confirmWaitFacing -> finishUnitTurn
        XCTAssertEqual(e.battleSub, .idle)
    }

    // MARK: sticks

    func testSticksSetCameraAndThrottleCursorSteps() {
        let (e, ui, _) = make()
        e.state = .battlePlayer
        e.onAnalogSticks(0, -1, 0.5, -0.25)
        XCTAssertEqual(e.stickCamDx, 0.5); XCTAssertEqual(e.stickCamDy, -0.25)
        XCTAssertEqual(ui.calls, ["action up"])
        let first = e.lastStickCursorMs
        XCTAssertGreaterThan(first, 0)
        e.onAnalogSticks(0, 1, 0, 0)                         // inside the 145 ms window: no step
        XCTAssertEqual(ui.calls, ["action up"])
        XCTAssertEqual(e.lastStickCursorMs, first)
        e.lastStickCursorMs = 0
        e.onAnalogSticks(-1, 0.2, 0, 0)
        XCTAssertEqual(ui.calls, ["action up", "action left"])
        e.lastStickCursorMs = 0
        e.onAnalogSticks(0.3, 0.3, 0, 0)                     // inside the dead zone
        XCTAssertEqual(ui.calls.count, 2)
    }

    func testStickVerticalWinsOverHorizontal() {
        let (e, ui, _) = make()
        e.state = .battlePlayer
        e.onAnalogSticks(1, 1, 0, 0)
        XCTAssertEqual(ui.calls, ["action down"])
    }

    // MARK: pointer forwarding and taps without a map

    func testPointerEventsAreForwardedToTheUi() {
        let (e, ui, _) = make()
        e.onPointerDown(1, 2); e.onPointerMove(3, 4, true); e.onPointerUp(5, 6); e.onRightClick(7, 8)
        XCTAssertEqual(ui.calls, ["down 1.0,2.0", "move 3.0,4.0,true", "up 5.0,6.0", "right 7.0,8.0"])
    }

    func testWorldTapDuringEventActsAsConfirm() {
        let (e, ui, _) = make()
        e.state = .event
        e.onWorldTap(10, 10)
        XCTAssertEqual(ui.calls, ["action confirm"])
    }

    func testWorldTapInTownOpensMenuWhenNoSpotIsHit() {
        let (e, ui, _) = make()
        e.state = .town
        e.onWorldTap(0, 0)
        XCTAssertEqual(other(ui), ["openTownMenu"])
    }

    func testBattleTapAndHoverWithoutMapDoNothing() {
        let (e, ui, _) = make()
        e.state = .battlePlayer
        e.onWorldTap(100, 100); e.onWorldHover(100, 100)
        XCTAssertEqual(e.cursorX, 5)              // Java constructor: cursorX = cursorY = 5; untouched without a map
        XCTAssertEqual(e.cursorY, 5)
        XCTAssertEqual(ui.calls, [])
    }

    // MARK: real maps

    private func launch(_ key: String, _ version: GameVfs.GameVersion) throws -> GameEngine {
        guard let path = ProcessInfo.processInfo.environment[key] else { throw XCTSkip("\(key) not set") }
        let p = GameEngineTests.MockPlatform()
        let e = GameEngine(platform: p, restoreSources: false)
        e.ui = RecordingUi()
        XCTAssertTrue(e.registerGameSource(URL(fileURLWithPath: path), version, false))
        XCTAssertTrue(e.launchGame(version))
        return e
    }

    private func firstWalkableTile(_ map: Fm2Map) -> (Int, Int)? {
        for y in 0..<map.gridSize {
            for x in 0..<map.gridSize {
                if let t = map.getTile(x, y), t.blockA == 0, t.terrain != 0 { return (x, y) }
            }
        }
        return nil
    }

    func testTerrainOnlyPickingNeverReturnsTerrainZeroTiles() throws {
        let e = try launch("FT1_ZIP", .ft1)
        e.loadMap(1)
        let map = try XCTUnwrap(e.currentMap)
        var hits = 0
        var y = -40
        while y < 700 {
            var x = -80
            while x < 900 {
                if let t = map.mapPixelToTile(x, y, terrainOnly: true) {
                    XCTAssertNotEqual(map.getTile(t.x, t.y)?.terrain ?? 0, 0)
                    XCTAssertEqual(map.getTile(t.x, t.y)?.blockA, 0)
                    hits += 1
                }
                if let a = map.mapPixelToTile(x, y), let b = map.mapPixelToTile(x, y, terrainOnly: false) {
                    XCTAssertTrue(a == b)                    // the two-argument form is terrainOnly: false
                }
                x += 24
            }
            y += 24
        }
        XCTAssertGreaterThan(hits, 0)
    }

    func testTapOnATileCentreMovesTheCursorThere() throws {
        let e = try launch("FT1_ZIP", .ft1)
        e.loadMap(1)
        e.state = .battlePlayer
        let map = try XCTUnwrap(e.currentMap)
        let (tx, ty) = try XCTUnwrap(firstWalkableTile(map))
        e.centerCameraOnTile(tx, ty)
        let p = map.tileToMapPixel(tx, ty)
        let sx = p.x - Int(e.camX), sy = p.y - Int(e.camY)
        let picked = try XCTUnwrap(e.pickGroundTile(sx, sy))
        // overlapping tiles at different heights may win; the pick must at least be a walkable tile near the target
        XCTAssertLessThanOrEqual(abs(picked.x - tx) + abs(picked.y - ty), 2)
        e.onWorldHover(sx, sy)
        XCTAssertEqual([e.cursorX, e.cursorY], [picked.x, picked.y])
    }

    func testUnitBoxPickingPrefersTheNearestUnit() throws {
        let e = try launch("FT1_ZIP", .ft1)
        e.loadMap(1)
        e.state = .battlePlayer
        let map = try XCTUnwrap(e.currentMap)
        let (tx, ty) = try XCTUnwrap(firstWalkableTile(map))
        e.centerCameraOnTile(tx, ty)
        let a = hero(e, 0, id: 1, x: tx, y: ty)
        let b = hero(e, 1, id: 2, x: tx, y: ty)              // same tile: either is fine, but a unit must be found
        _ = (a, b)
        let p = map.tileToMapPixel(tx, ty)
        let hit = try XCTUnwrap(e.unitTileAtScreen(p.x - Int(e.camX), p.y - Int(e.camY) - 20))
        XCTAssertEqual([hit.x, hit.y], [tx, ty])
        XCTAssertNil(e.unitTileAtScreen(p.x - Int(e.camX) + 40, p.y - Int(e.camY) - 20))   // outside the 16 px box
        a.isWalking = true; b.isWalking = true
        XCTAssertNil(e.unitTileAtScreen(p.x - Int(e.camX), p.y - Int(e.camY) - 20))        // walking units cannot be picked
    }
}
