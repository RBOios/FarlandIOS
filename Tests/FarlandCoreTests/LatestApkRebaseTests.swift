import XCTest
@testable import FarlandCore

/// Rebase v1.0.75 -> latest unified APK: simplified tile sweep with wider vertical culling, and `onReturnToLauncher`.
final class LatestApkRebaseTests: XCTestCase {
    private let background = argb(-16117990)
    private let red: UInt32 = 0xFFFF0000

    /// 8-bit top-down BMP: index 0 (black) is the transparent key at the top-left pixel, index 1 is red everywhere else.
    private func keyedBmp(size: Int = 32) -> BmpImage {
        var b = [UInt8](repeating: 0, count: 14 + 40 + 8 + size * size)
        b[0] = 66; b[1] = 77
        func w32(_ o: Int, _ v: Int) { for i in 0..<4 { b[o + i] = UInt8((v >> (8 * i)) & 255) } }
        func w16(_ o: Int, _ v: Int) { b[o] = UInt8(v & 255); b[o + 1] = UInt8((v >> 8) & 255) }
        w32(2, b.count); w32(10, 62); w32(14, 40); w32(18, size); w32(22, -size)     // negative height = top-down
        w16(26, 1); w16(28, 8); w32(30, 0); w32(46, 2)
        b[54 + 4 + 2] = 255                                                          // palette[1] = red (B, G, R, 0)
        for i in 0..<(size * size) { b[62 + i] = 1 }
        b[62] = 0
        return BmpImage.decode(b)!
    }

    private func part(pass: Int, offX: Int, offY: Int) -> Fm2Map.TilePart {
        Fm2Map.TilePart(bmpIndex: 0, layerPass: pass, srcLeft: 1, srcTop: 0, srcRight: 32, srcBottom: 32, offX: offX, offY: offY)
    }

    /// A 6x6 map whose tile (3, 2) carries `parts`; the engine camera is placed so that tile appears at screen (sx, sy).
    private func scene(parts: [Fm2Map.TilePart], sx: Int, sy: Int, units: Bool = false) -> (GameEngine, SoftwareRenderer) {
        let bmp = keyedBmp()
        let map = Fm2Map.synthetic(grid: 6, layerBmps: [bmp]) { x, y in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: (x == 3 && y == 2) ? parts : [])
        }
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        e.currentMap = map
        e.state = .event                                   // not a battle state: no cursor, HP bars or highlights
        let p = map.tileToMapPixel(3, 2)
        e.camX = Float(p.x - sx)
        e.camY = Float(p.y - sy)
        return (e, SoftwareRenderer())
    }
    private func px(_ r: SoftwareRenderer, _ x: Int, _ y: Int) -> UInt32 { r.fb[y * 640 + x] }

    // MARK: culling

    func testVerticalCullingNowSpans360AboveTo720Below() {
        // top edge: sy = -360 is still drawn (the part sits at y = sy + 420 = 60), sy = -361 is culled
        var (e, r) = scene(parts: [part(pass: 0, offX: 0, offY: 420)], sx: 320, sy: -360)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 330, 70), red)
        (e, r) = scene(parts: [part(pass: 0, offX: 0, offY: 421)], sx: 320, sy: -361)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 330, 70), background)
        // bottom edge: sy = 720 drawn (part at y = 20), sy = 721 culled
        (e, r) = scene(parts: [part(pass: 0, offX: 0, offY: -700)], sx: 320, sy: 720)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 330, 30), red)
        (e, r) = scene(parts: [part(pass: 0, offX: 0, offY: -701)], sx: 320, sy: 721)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 330, 30), background)
    }

    func testPassOnePartsUseTheSameWiderCulling() {
        var (e, r) = scene(parts: [part(pass: 1, offX: 0, offY: 420)], sx: 320, sy: -360)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 330, 70), red)
        (e, r) = scene(parts: [part(pass: 1, offX: 0, offY: 421)], sx: 320, sy: -361)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 330, 70), background)
        (e, r) = scene(parts: [part(pass: 1, offX: 0, offY: -701)], sx: 320, sy: 721)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 330, 30), background)
    }

    func testHorizontalCullingIsUnchanged() {
        var (e, r) = scene(parts: [part(pass: 0, offX: 200, offY: 0)], sx: -160, sy: 240)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 60, 250), red)                // x = -160 + 200 = 40 ... 70
        (e, r) = scene(parts: [part(pass: 0, offX: 200, offY: 0)], sx: -161, sy: 240)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 60, 250), background)
        (e, r) = scene(parts: [part(pass: 0, offX: -200, offY: 0)], sx: 800, sy: 240)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 610, 250), red)               // x = 800 - 200 = 600 ... 630
        (e, r) = scene(parts: [part(pass: 0, offX: -200, offY: 0)], sx: 801, sy: 240)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 610, 250), background)
    }

    func testTallPartsNoLongerNeedASpecialPass() {
        // offY < -32 used to be "tall" and handled in the sweep, offY >= -32 in the ground pass; now every pass-0 part is drawn by the sweep
        for offY in [-120, -33, -32, -1, 0, 20] {
            let (e, r) = scene(parts: [part(pass: 0, offX: -10, offY: offY)], sx: 320, sy: 240)
            r.renderBattlefield(e, 1000)
            XCTAssertEqual(px(r, 325, 240 + offY + 10), red, "offY \(offY)")
        }
    }

    // MARK: layering

    func testPassZeroIsUnderUnitsAndPassOneIsOverThem() {
        let box = argb(-11753729)                          // player fallback box colour
        let p0 = part(pass: 0, offX: -10, offY: -40)       // covers x 310...340, y 200...231
        var (e, r) = scene(parts: [p0], sx: 320, sy: 240)
        let hero = FarlandCore.Unit()
        hero.slotIndex = 0; hero.unitId = 1; hero.team = 0; hero.mapX = 3; hero.mapY = 2; hero.maxHp = 30; hero.curHp = 30
        e.units[0] = hero
        r.renderBattlefield(e, 1000)
        let under = px(r, 320, 220)                        // inside the unit box (y 214..239) and inside the part
        XCTAssertNotEqual(under, red)                      // the unit box was drawn over the pass-0 part
        XCTAssertGreaterThan(under & 0xFF, (under >> 16) & 0xFF)

        (e, r) = scene(parts: [part(pass: 1, offX: -10, offY: -40)], sx: 320, sy: 240)
        e.units[0] = hero
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 320, 220), red)               // pass-1 parts are drawn after the unit
        _ = box
    }

    func testPartsOfTilesWithoutAnythingToDrawLeaveTheBackgroundAlone() {
        let (e, r) = scene(parts: [], sx: 320, sy: 240)
        r.renderBattlefield(e, 1000)
        XCTAssertEqual(px(r, 320, 240), background)
        XCTAssertEqual(px(r, 5, 5), background)
    }

    // MARK: returnToLauncher

    func testReturnToLauncherAsksThePlatformFirst() {
        let p = GameEngineTests.MockPlatform()
        let e = GameEngine(platform: p, restoreSources: false)
        let ui = GameEngineInputTests.RecordingUi()
        e.ui = ui
        e.state = .battlePlayer
        e.returnToLauncher()
        XCTAssertEqual(e.state, .launcher)
        XCTAssertEqual(ui.calls, ["onEnterLauncher"])      // default: iOS keeps its launcher inside the engine

        ui.calls.removeAll()
        p.handlesReturnToLauncher = true
        e.state = .battlePlayer
        e.returnToLauncher()
        XCTAssertEqual(e.state, .launcher)                 // the state still switches (Android finishes the activity afterwards)
        XCTAssertEqual(ui.calls, [])                       // but the UI hook is skipped when the host handled the return
    }
}
