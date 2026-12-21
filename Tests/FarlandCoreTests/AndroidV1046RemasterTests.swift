import XCTest
@testable import FarlandCore

/// Android v1.0.43/v1.0.44 remaster transplant (the v1.0.45/v1.0.46 changes are original-mode only).
/// v1.0.43: FT1 stage-02 overview sky, stage-03 guard (99) stops at (13, 22) instead of stepping on
/// Palm, obstacle transparency in FT1 as well (default ON, a stored OFF stays OFF), hidden-treasure
/// sparkle + pulsing overview diamond + hidden-state restore from older saves, empty sky/decoration
/// excluded from cursor/touch/minimap selection (occupied and flight-landing tiles kept), and the
/// revive item restoring a KO'd ally's move/action.
/// v1.0.44: FT2 map-69 arena fills the battle window and the overview, map-26 lake / map-52 sky in
/// the overview, off-map waiting enemies kept out of the overview, map-54 mine-cart backdrop
/// (St54C trestle over St54D canyon), and the overview downscale no longer punching holes.
/// Every expected value below is hand-computed from the Android formulas; no game data is needed.
final class AndroidV1046RemasterTests: XCTestCase {

    // MARK: helpers

    final class Audio: AudioBridge {
        func playBgm(_ vfs: GameVfs, _ track: Int, _ loop: Bool) {}
        func playSfx(_ vfs: GameVfs, _ name: String, _ loop: Bool) {}
        func setBgmVolume(_ volume: Float) {}
        func stopAll() {}
        func stopBgm() {}
        func stopLoopSfx() {}
    }
    final class Platform: PlatformBridge {
        let rec = Audio()
        var store: [String: String] = [:]
        var saveDirOverride: URL? = nil
        var audio: AudioBridge { rec }
        var cacheDir: URL { URL(fileURLWithPath: NSTemporaryDirectory()) }
        var isAndroid: Bool { false }
        func getPreference(_ k: String, _ d: String) -> String { store[k] ?? d }
        func setPreference(_ k: String, _ v: String) { store[k] = v }
        func getSaveDir(_ v: GameVfs.GameVersion) -> URL { saveDirOverride ?? cacheDir }
        func requestExit() {}
        func requestPickGameData(_ v: GameVfs.GameVersion, _ f: Bool) {}
        func showToast(_ m: String) {}
    }

    private var roots: [URL] = []
    override func tearDown() {
        for r in roots { try? FileManager.default.removeItem(at: r) }
        roots = []
    }

    private func makeEngine() -> (GameEngine, Platform) {
        let p = Platform()
        return (GameEngine(platform: p, restoreSources: false), p)
    }

    private func unit(_ e: GameEngine, slot: Int, id: Int, team: Int, x: Int = 0, y: Int = 0) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot; u.unitId = id; u.team = team; u.mapX = x; u.mapY = y
        u.maxHp = 30; u.curHp = 30; u.maxMp = 8; u.curMp = 8; u.level = 1
        e.units[slot] = u
        return u
    }

    /// 8-bit top-down BMP. `palette[i]` is ARGB; `index(x, y)` is the palette index per pixel.
    private func bmp8(_ w: Int, _ h: Int, palette: [UInt32], index: (Int, Int) -> UInt8) -> BmpImage {
        let stride = (w + 3) & ~3
        let dataOff = 14 + 40 + 256 * 4
        var b = [UInt8](repeating: 0, count: dataOff + stride * h)
        b[0] = 66; b[1] = 77
        func w32(_ o: Int, _ v: Int) { for i in 0..<4 { b[o + i] = UInt8((v >> (8 * i)) & 255) } }
        func w16(_ o: Int, _ v: Int) { b[o] = UInt8(v & 255); b[o + 1] = UInt8((v >> 8) & 255) }
        w32(2, b.count); w32(10, dataOff); w32(14, 40); w32(18, w); w32(22, -h)
        w16(26, 1); w16(28, 8); w32(30, 0); w32(46, 256)
        for (i, c) in palette.enumerated() {
            b[54 + i * 4] = UInt8(c & 255)
            b[54 + i * 4 + 1] = UInt8((c >> 8) & 255)
            b[54 + i * 4 + 2] = UInt8((c >> 16) & 255)
        }
        for y in 0..<h {
            for x in 0..<w { b[dataOff + y * stride + x] = index(x, y) }
        }
        return BmpImage.decode(b)!
    }

    private let blue: UInt32 = 0xFF00_00C8     // B = 200
    private let red: UInt32 = 0xFFFF_0000
    private let green: UInt32 = 0xFF00_FF00

    /// 12x12 all-floor map. Hand-computed geometry: origin (448, 112), overview crop (56, 56),
    /// source 784x436 (tile centres x 96...800, y 112...464, padded -40/+40 and -56/+28).
    private func overviewMap(mapId: Int, bgName: String, bg: BmpImage?,
                             hdr: [Int] = [2, 2, 0, 0, 0, 0, 0, 0]) -> Fm2Map {
        Fm2Map.synthetic(grid: 12, mapId: mapId, bgBmpName: bgName, bgBmp: bg, hdr: hdr) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
    }

    // MARK: v1.0.43 — guard (99) stops at (13, 22)

    func testGuardWalkStopsBeforePalmOnlyInFt1Stage3Office() {
        let (e, _) = makeEngine()
        e.currentStage = 3
        e.currentMap = Fm2Map.synthetic(grid: 30, mapId: 92) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let guardUnit = unit(e, slot: 20, id: 99, team: 2, x: 13, y: 21)
        e.startScriptWalk(guardUnit, nil, "ssse", 1000)
        // First step (13, 22) is consumed at once; the next south step to (13, 23) breaks the walk,
        // so nothing (not even the trailing 'e') is queued.
        XCTAssertEqual([guardUnit.mapX, guardUnit.mapY], [13, 22])
        XCTAssertTrue(guardUnit.walkQueue.isEmpty)
        XCTAssertTrue(guardUnit.isWalking)

        // Control: another unit on the same map/stage walks through (13, 23).
        let other = unit(e, slot: 21, id: 98, team: 2, x: 13, y: 21)
        e.startScriptWalk(other, nil, "sss", 1000)
        XCTAssertEqual([other.mapX, other.mapY], [13, 22])
        XCTAssertEqual(other.walkQueue, [[13, 23], [13, 24]])

        // Control: the guard outside stage 3 also walks through.
        e.currentStage = 4
        let guardAgain = unit(e, slot: 22, id: 99, team: 2, x: 13, y: 21)
        e.startScriptWalk(guardAgain, nil, "sss", 1000)
        XCTAssertEqual(guardAgain.walkQueue, [[13, 23], [13, 24]])
    }

    // MARK: v1.0.43 — cursor tiles (empty sky / decoration excluded)

    private func cursorScene() -> GameEngine {
        let (e, _) = makeEngine()
        e.currentMap = Fm2Map.synthetic(grid: 6) { x, y in
            if x == 2 && y == 2 { return Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 0, parts: []) }  // sky
            if x == 3 && y == 3 { return Fm2Map.Tile(height: 0, blockA: 1, blockB: 0, terrain: 0, parts: []) }  // decoration
            if x == 4 && y == 4 { return Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 0, parts: []) }  // sky, occupied
            return Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        _ = unit(e, slot: 10, id: 80, team: 7, x: 4, y: 4)
        return e
    }

    func testIsCursorTileExcludesEmptySkyAndDecoration() {
        let e = cursorScene()
        XCTAssertTrue(e.isCursorTile(1, 1))          // real floor
        XCTAssertFalse(e.isCursorTile(2, 2))         // empty sky
        XCTAssertFalse(e.isCursorTile(3, 3))         // decoration
        XCTAssertTrue(e.isCursorTile(4, 4))          // occupied sky tile stays selectable
        XCTAssertFalse(e.isCursorTile(-1, 0))
        XCTAssertFalse(e.isCursorTile(6, 0))
        // A highlighted move destination (flight landing over sky) is kept.
        e.battleSub = .moveSelect
        e.moveHighlightTiles = [[2, 2]]
        XCTAssertTrue(e.isCursorTile(2, 2))
        e.battleSub = .idle
        XCTAssertFalse(e.isCursorTile(2, 2))
    }

    func testMoveCursorRefusesSkyStep() {
        let e = cursorScene()
        e.cursorX = 1; e.cursorY = 2
        e.moveCursor(1, 0)                            // into the sky tile (2, 2): refused
        XCTAssertEqual([e.cursorX, e.cursorY], [1, 2])
        e.moveCursor(0, 1)                            // floor (1, 3): moves
        XCTAssertEqual([e.cursorX, e.cursorY], [1, 3])
    }

    func testPickGroundTileIgnoresSkyTapButKeepsFlightLanding() {
        let e = cursorScene()
        e.camX = 0; e.camY = 0
        let sky = e.currentMap!.tileToMapPixel(2, 2)
        XCTAssertNil(e.pickGroundTile(sky.x, sky.y))
        let floor = e.currentMap!.tileToMapPixel(1, 2)
        let picked = e.pickGroundTile(floor.x, floor.y)
        XCTAssertEqual(picked?.x, 1); XCTAssertEqual(picked?.y, 2)
        e.battleSub = .moveSelect
        e.moveHighlightTiles = [[2, 2]]
        let landing = e.pickGroundTile(sky.x, sky.y)
        XCTAssertEqual(landing?.x, 2); XCTAssertEqual(landing?.y, 2)
    }

    func testMinimapOpenFallsBackToAllyAndArrowsSkipSky() {
        let e = cursorScene()
        _ = unit(e, slot: 0, id: 1, team: 0, x: 1, y: 1)
        let ui = CustomUi(e)
        e.cursorX = 2; e.cursorY = 2                  // cursor resting on sky
        ui.openMinimap()
        XCTAssertEqual(ui.overlay, .minimap)
        XCTAssertEqual([ui.minimapX, ui.minimapY], [1, 1])
        ui.handleMinimapAction(.right)                // (2, 1) floor
        XCTAssertEqual([ui.minimapX, ui.minimapY], [2, 1])
        ui.handleMinimapAction(.down)                 // (2, 2) sky: refused
        XCTAssertEqual([ui.minimapX, ui.minimapY], [2, 1])
        ui.confirmMinimapPosition()
        XCTAssertEqual([e.cursorX, e.cursorY], [2, 1])
        XCTAssertEqual(ui.overlay, .none)
        // Confirming a sky position directly is refused and keeps the map open.
        ui.openMinimap()
        ui.minimapX = 2; ui.minimapY = 2
        ui.confirmMinimapPosition()
        XCTAssertEqual([e.cursorX, e.cursorY], [2, 1])
        XCTAssertEqual(ui.overlay, .minimap)
    }

    // MARK: v1.0.43 — hidden treasure state

    func testHiddenTreasurePredicate() {
        let (e, _) = makeEngine()
        let chest = unit(e, slot: 10, id: 80, team: 7, x: 3, y: 3)
        chest.bag[0] = 5
        chest.hiddenUntilFound = true
        chest.visible = false
        XCTAssertTrue(e.isHiddenTreasure(chest))
        XCTAssertFalse(e.isVisibleTreasure(chest))    // a sparkle is not a discovered chest
        chest.hiddenUntilFound = false
        chest.visible = true
        XCTAssertFalse(e.isHiddenTreasure(chest))
        XCTAssertTrue(e.isVisibleTreasure(chest))
        // Collected / empty / dead / non-object never hint.
        chest.bag[0] = 0
        chest.hiddenUntilFound = true
        chest.visible = false
        XCTAssertFalse(e.isHiddenTreasure(chest))
        chest.equipWeapon = 9                          // Android counts a weapon in the equip slot
        XCTAssertTrue(e.isHiddenTreasure(chest))
        chest.status = Unit.STATUS_DEAD
        XCTAssertFalse(e.isHiddenTreasure(chest))
        chest.status = Unit.STATUS_NORMAL
        chest.team = 0
        XCTAssertFalse(e.isHiddenTreasure(chest))
        XCTAssertFalse(e.isHiddenTreasure(nil))
    }

    func testTreasurePulseShape() {
        XCTAssertEqual(SoftwareRenderer.treasurePulse(0), 0)
        XCTAssertEqual(SoftwareRenderer.treasurePulse(300), 0.5)
        XCTAssertEqual(SoftwareRenderer.treasurePulse(600), 1)
        XCTAssertEqual(SoftwareRenderer.treasurePulse(900), 0.5)
        XCTAssertEqual(SoftwareRenderer.treasurePulse(1200), 0)
        XCTAssertEqual(SoftwareRenderer.treasurePulse(1800), 1)
    }

    func testHiddenTreasureSparklesOnBattlefieldOnlyInBattle() {
        let (e, _) = makeEngine()
        e.currentMap = Fm2Map.synthetic(grid: 8) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let chest = unit(e, slot: 10, id: 80, team: 7, x: 3, y: 3)
        chest.bag[0] = 5
        chest.hiddenUntilFound = true
        chest.visible = false
        let p = e.currentMap!.tileToMapPixel(3, 3)
        e.camX = Float(p.x - 320); e.camY = Float(p.y - 240)
        e.cursorX = 0; e.cursorY = 0
        let r = SoftwareRenderer()
        e.state = .battlePlayer
        // Pulse offset for (3, 3) is 3*97 + 3*53 = 450, so t=150 peaks (radius 9); the glint centre
        // is white at alpha 255, which blends to (255*255)>>8 = 254 per channel.
        r.renderBattlefield(e, 150)
        XCTAssertEqual(r.fb[240 * 640 + 320], 0xFFFE_FEFE)
        e.state = .event
        r.renderBattlefield(e, 150)
        XCTAssertEqual(r.fb[240 * 640 + 320], argb(-16117990))   // clear colour: no hint outside battle
    }

    func testLoadRestoresHiddenTreasureFromOlderSaves() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ft1046-\(UUID().uuidString)")
        roots.append(root)
        for f in ["data/grplist.dat", "data/race.dat"] {
            let url = root.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: url)
        }
        let (e, p) = makeEngine()
        e.vfs = try GameVfs(source: root, cacheDir: nil)
        XCTAssertEqual(e.vfs!.version, .ft1)
        e.data = GameData.load(e.vfs!, hard: false, newData: false)
        let saveDir = root.appendingPathComponent("saves")
        p.saveDirOverride = saveDir

        let sd = SaveData()
        sd.hasCheckpoint = true
        sd.townCheckpoint = true                       // FT1: loads to the title, no map needed
        sd.stageId = 3; sd.turn = 1
        let hero = sd.units[0]
        hero.unitId = 1; hero.team = 0; hero.level = 1
        hero.maxHp = 30; hero.curHp = 30; hero.visible = true
        // Remaster save: visibility retained, hiddenUntilFound lost.
        let chest = sd.units[10]
        chest.unitId = 80; chest.team = 7; chest.raceId = 69
        chest.maxHp = 10; chest.curHp = 10; chest.mapX = 3; chest.mapY = 3
        chest.bag[0] = 5; chest.visible = false; chest.status = Unit.STATUS_NORMAL
        // Original save: hidden encoded with the FT1 placement status (10), still flagged visible.
        let orig = sd.units[11]
        orig.unitId = 81; orig.team = 7; orig.raceId = 70
        orig.maxHp = 10; orig.curHp = 10; orig.mapX = 4; orig.mapY = 4
        orig.bag[1] = 100; orig.visible = true; orig.status = 10
        // Collected chest and an empty invisible object must not come back as hints.
        let collected = sd.units[12]
        collected.unitId = 82; collected.team = 7
        collected.maxHp = 10; collected.curHp = 10
        collected.visible = false; collected.status = Unit.STATUS_DEAD
        let empty = sd.units[13]
        empty.unitId = 83; empty.team = 7
        empty.maxHp = 10; empty.curHp = 10
        empty.visible = false; empty.status = Unit.STATUS_NORMAL

        XCTAssertTrue(sd.saveToSlot(saveDir, 0, .ft1))
        XCTAssertTrue(e.loadGame(0))
        XCTAssertTrue(e.isHiddenTreasure(e.units[10]))
        XCTAssertFalse(e.units[10]!.visible)
        XCTAssertTrue(e.isHiddenTreasure(e.units[11]))
        XCTAssertEqual(e.units[11]!.status, Unit.STATUS_NORMAL)
        XCTAssertFalse(e.units[11]!.visible)
        XCTAssertFalse(e.isHiddenTreasure(e.units[12]))
        XCTAssertFalse(e.isHiddenTreasure(e.units[13]))
        XCTAssertFalse(e.units[13]!.hiddenUntilFound)
    }

    // MARK: v1.0.43 — revive item restores the turn

    func testReviveItemRestoresMoveAndAction() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ft1046-gd-\(UUID().uuidString)")
        roots.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let gd = GameData.load(try GameVfs(source: root, cacheDir: nil), hard: false, newData: false)
        var v = [Int](repeating: 0, count: 18)
        v[14] = 69                                     // 각성제 / 깨어나는 약
        let item = GameData.ItemDef(id: 7, name: "ITEM", desc: "", v: v)
        let ce = CombatEngine()
        let (e, _) = makeEngine()
        let user = unit(e, slot: 0, id: 2, team: 0)
        let ko = unit(e, slot: 1, id: 1, team: 0)
        ko.curHp = 0; ko.status = Unit.STATUS_DEAD; ko.visible = false
        ko.canMove = false; ko.canAct = false; ko.turnHeldByStatus = true
        ko.dyingUntilMs = 9999
        let r = ce.executeConsumableItem(gd, user, ko, item)
        XCTAssertEqual(r?.note, "부활!")
        XCTAssertEqual(r?.damage, -20)                 // max(20, hpBonus 0), capped by maxHp 30
        XCTAssertEqual(ko.curHp, 20)
        XCTAssertEqual(ko.status, Unit.STATUS_NORMAL)
        XCTAssertTrue(ko.visible)
        XCTAssertTrue(ko.canMove); XCTAssertTrue(ko.canAct)
        XCTAssertFalse(ko.turnHeldByStatus)
        XCTAssertEqual(ko.dyingUntilMs, 0)
        // An enemy revived the same way does not gain the player-turn flags.
        let foe = unit(e, slot: 12, id: 10, team: 2)
        foe.curHp = 0; foe.status = Unit.STATUS_DEAD
        foe.canMove = false; foe.canAct = false; foe.dyingUntilMs = 9999
        _ = ce.executeConsumableItem(gd, user, foe, item)
        XCTAssertEqual(foe.curHp, 20)
        XCTAssertFalse(foe.canMove); XCTAssertFalse(foe.canAct)
        XCTAssertEqual(foe.dyingUntilMs, 0)
    }

    // MARK: v1.0.43 — FT1 obstacle transparency

    func testObstacleTransparencyDefaultOnAndStoredOffKept() {
        XCTAssertTrue(GameConfig().showHiddenBehindObstacles)
        let p = Platform()
        let cfg = GameConfig()
        cfg.load(p)                                    // no stored value: default ON for both games
        XCTAssertTrue(cfg.showHiddenBehindObstacles)
        p.store["showHiddenBehindObstacles"] = "false"
        cfg.load(p)                                    // an existing OFF stays OFF
        XCTAssertFalse(cfg.showHiddenBehindObstacles)
    }

    func testBehindTerrainBlendIsThreeEighthsActor() {
        // 2x1: red texel, then a transparent (key index 0) texel.
        let img = bmp8(2, 1, palette: [0xFF00_0000, red]) { x, _ in x == 0 ? 1 : 0 }
        var dst: [UInt32] = [0xFFFF_FFFF, 0xFFFF_FFFF]
        img.blit(&dst, dstW: 2, dstH: 1, dx: 0, dy: 0, sx: 0, sy: 0, w: 2, h: 1,
                 keyIndex: 0, flipH: false, useTopLeft: false, alpha: 255,
                 behindTerrain: [green, green])
        // 3/8 green + 5/8 red: R = 255*5/8 = 159 (0x9F), G = 255*3/8 = 95 (0x5F), B = 0.
        XCTAssertEqual(dst[0], 0xFF9F_5F00)
        XCTAssertEqual(dst[1], 0xFFFF_FFFF)            // transparent texel skipped before the blend
        var plain: [UInt32] = [0xFFFF_FFFF, 0xFFFF_FFFF]
        img.blit(&plain, dstW: 2, dstH: 1, dx: 0, dy: 0, sx: 0, sy: 0, w: 2, h: 1,
                 keyIndex: 0, flipH: false, useTopLeft: false, alpha: 255)
        XCTAssertEqual(plain[0], red)                  // no silhouette: terrain covers as before
    }

    // MARK: v1.0.43/44 — overview backdrop projection

    func testOverviewProjectsFullSizeSky() {
        // FT1 stage-02 shape: a 640x480 parallax sky over a 784x436 crop.
        let bg = bmp8(640, 480, palette: [0xFF00_0000, blue]) { _, _ in 1 }
        let ov = SoftwareRenderer.buildMapOverview(overviewMap(mapId: 2, bgName: "St02a.bmp", bg: bg), 960, 720)!
        XCTAssertEqual([ov.width, ov.height], [784, 436])   // scale 1 (960/784 and 720/436 both > 1)
        XCTAssertEqual([ov.cropX, ov.cropY], [56, 56])
        XCTAssertTrue(ov.argb.allSatisfy { ($0 >> 24) == 255 })
        XCTAssertGreaterThan(ov.argb[10 * ov.width + 10] & 255, 60)
    }

    func testOverviewDownscaleHasNoHolesOnProjectedBackground() {
        let bg = bmp8(640, 480, palette: [0xFF00_0000, blue]) { _, _ in 1 }
        // scale = 480/784 = 0.612; out = round(784*scale) x round(436*scale) = 480 x 267.
        let ov = SoftwareRenderer.buildMapOverview(overviewMap(mapId: 2, bgName: "St02a.bmp", bg: bg), 480, 720)!
        XCTAssertEqual([ov.width, ov.height], [480, 267])
        XCTAssertTrue(ov.argb.allSatisfy { ($0 >> 24) == 255 })
    }

    func testOverviewLakeBottomAlignedAndSkyTopAligned() {
        let bg = bmp8(640, 240, palette: [0xFF00_0000, blue]) { _, _ in 1 }
        // Map 26 with explicit camera bounds hdr[4...7] = (0,10)-(20,10): cam x 128...768 clamps the
        // crop to 640 wide; ratio 1, top = 240 - 436 = -196, so only the bottom 240 rows are lake.
        let lake = SoftwareRenderer.buildMapOverview(
            overviewMap(mapId: 26, bgName: "St26b.bmp", bg: bg, hdr: [2, 2, 0, 0, 0, 10, 20, 10]), 960, 720)!
        XCTAssertEqual([lake.width, lake.height], [640, 436])
        XCTAssertEqual(lake.cropX, 128)
        XCTAssertEqual(lake.argb[5 * lake.width + 10] >> 24, 0)
        XCTAssertGreaterThan(lake.argb[430 * lake.width + 10] & 255, 64)
        // Map 52 sky: ratio 640/784, top 0; source rows run out at y = 240/0.816 = 294.
        let sky = SoftwareRenderer.buildMapOverview(
            overviewMap(mapId: 52, bgName: "St52e.bmp", bg: bg), 960, 720)!
        XCTAssertEqual([sky.width, sky.height], [784, 436])
        XCTAssertGreaterThan(sky.argb[5 * sky.width + 10] & 255, 64)
        XCTAssertEqual(sky.argb[430 * sky.width + 10] >> 24, 0)
        // Map 69 finale: ratio min(640/784, 240/436) fills every row.
        let finale = SoftwareRenderer.buildMapOverview(
            overviewMap(mapId: 69, bgName: "St69a.bmp", bg: bg), 960, 720)!
        XCTAssertTrue(finale.argb.allSatisfy { ($0 >> 24) == 255 })
    }

    func testOverviewMineCartCropsToCameraBounds() {
        // Composed 640x480 backdrop, empty bg name, explicit bounds (128, 272)-(768, 592).
        let bg = bmp8(640, 480, palette: [0xFF00_0000, blue]) { _, _ in 1 }
        let ov = SoftwareRenderer.buildMapOverview(
            overviewMap(mapId: 54, bgName: "", bg: bg, hdr: [2, 2, 0, 0, 0, 10, 20, 10]), 960, 720)!
        XCTAssertEqual([ov.cropX, ov.cropY], [128, 272])
        XCTAssertEqual([ov.width, ov.height], [640, 320])
        XCTAssertTrue(ov.argb.allSatisfy { ($0 >> 24) == 255 })
    }

    // MARK: v1.0.44 — mine backdrop composition

    func testMineBackdropComposition() {
        // Canyon: blue everywhere, one red marker at valley (170, 460) -> backdrop (10, 20).
        let valley = bmp8(1024, 1408, palette: [0xFF00_0000, blue, red]) { x, y in
            (x == 170 && y == 460) ? 2 : 1
        }
        // Trestle: index 0 (the top-left key) only at its own (0, 0), green elsewhere.
        let trestle = bmp8(192, 480, palette: [0xFF00_0000, green]) { x, y in
            (x == 0 && y == 0) ? 0 : 1
        }
        let bg = BmpImage.mineBackdrop(valley, trestle)!
        XCTAssertEqual([bg.width, bg.height], [640, 480])
        XCTAssertEqual(bg.argb[20 * 640 + 10], red)          // valley crop offset (160, 440)
        XCTAssertEqual(bg.argb[284 * 640 + 0], blue)         // trestle key texel: canyon shows through
        XCTAssertEqual(bg.argb[284 * 640 + 1], green)
        XCTAssertEqual(bg.argb[188 * 640 + 192], blue)       // second repeat at (192, 284-96): key again
        XCTAssertEqual(bg.argb[188 * 640 + 193], green)
        XCTAssertEqual(bg.argb[0 * 640 + 576], green)        // fourth repeat at (576, -4): local (0, 4)
        XCTAssertNil(BmpImage.mineBackdrop(valley, valley))  // wrong trestle size
        XCTAssertNil(BmpImage.mineBackdrop(nil, trestle))
        XCTAssertNil(BmpImage.mineBackdrop(valley, nil))
    }

    // MARK: v1.0.44 — battle-window backdrops (map 69 fill, map 26 lake pin)

    func testFinaleBackdropFillsBattleWindow() {
        // 640x240 arena, red bottom row. span = 640*240/480 = 320, left = (640-320)/2 = 160 at camMin.
        let bg = bmp8(640, 240, palette: [0xFF00_0000, blue, red]) { _, y in y == 239 ? 2 : 1 }
        let map = overviewMap(mapId: 69, bgName: "St69a.bmp", bg: bg)
        let r = SoftwareRenderer()
        r.beginMap(map, camX: map.camMinX, camY: map.camMinY, ft1Step: 0, isFt2: true)
        XCTAssertEqual(r.fb[0], blue)
        XCTAssertEqual(r.fb[479 * 640], red)                 // no black band below the arena
        r.beginMap(map, camX: map.camMinX, camY: map.camMinY, ft1Step: 0, isFt2: false)
        XCTAssertEqual(r.fb[479 * 640], argb(-16117990))     // FT1 map 69 keeps the plain blit
    }

    func testLakeBackdropPinnedToBottom() {
        let bg = bmp8(640, 240, palette: [0xFF00_0000, blue, red]) { _, y in y == 239 ? 2 : 1 }
        let map = overviewMap(mapId: 26, bgName: "St26b.bmp", bg: bg)
        let r = SoftwareRenderer()
        r.beginMap(map, camX: map.camMinX, camY: map.camMinY, ft1Step: 0, isFt2: true)
        XCTAssertEqual(r.fb[0], argb(-16117990))             // lake starts at y = 480 - 240
        XCTAssertEqual(r.fb[479 * 640], red)
    }

    // MARK: tile part bounds (overview chunk culling)

    func testTileOffScreenUsesPartBounds() {
        // One 480x368 ground sheet hanging left/up from its anchor (FT2 stage-26 shape).
        let part = Fm2Map.TilePart(bmpIndex: 0, layerPass: 0, srcLeft: 0, srcTop: 0,
                                   srcRight: 480, srcBottom: 368, offX: -480, offY: -368)
        let tile = Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [part])
        XCTAssertEqual([tile.minDx, tile.minDy, tile.maxDx, tile.maxDy], [-480, -368, 64, 32])
        XCTAssertFalse(tile.offScreen(480, 368, 512, 512))   // sheet exactly reaches the chunk origin
        XCTAssertTrue(tile.offScreen(993, 368, 512, 512))    // 993 - 480 = 513 > 512: fully right
        XCTAssertTrue(tile.offScreen(-65, 368, 512, 512))    // -65 + 64 = -1 < 0: fully left
        XCTAssertTrue(tile.offScreen(480, -33, 512, 512))    // -33 + 32 = -1 < 0: fully above
        XCTAssertTrue(tile.offScreen(480, 881, 512, 512))    // 881 - 368 = 513 > 512: fully below
    }
}
