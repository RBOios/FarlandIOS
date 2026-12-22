import XCTest
@testable import FarlandCore

/// Android v1.0.47/v1.0.48 transplant.
/// v1.0.47: enemy move/attack range on hover (blue/red, legend on the unit card), FT2 sea-frame
/// animation and storm-sky backdrop, overview camera-rectangle crop / rounded-size bins / enclosed
/// hole repair / no-artwork notice, NPC green-square markers + legend + white pad cursor.
/// v1.0.48: common selection sound = METER.WAV restart at gain 0.48, guild EXP level-up notices
/// in turn, EXP window acknowledgement before the end-turn question.
/// (The AndroidAudio first-resume guard has no iOS counterpart: IosAudio.recoverPlayback already
/// no-ops before anything played and only restarts a stopped engine.)
final class AndroidV1048Tests: XCTestCase {

    final class Audio: AudioBridge {
        var restarts: [(String, Float)] = []
        func playBgm(_ vfs: GameVfs, _ track: Int, _ loop: Bool) {}
        func playSfx(_ vfs: GameVfs, _ name: String, _ loop: Bool) {}
        func playSfxRestart(_ vfs: GameVfs, _ name: String, _ gain01: Float) { restarts.append((name, gain01)) }
        func setBgmVolume(_ volume: Float) {}
        func stopAll() {}
        func stopBgm() {}
        func stopLoopSfx() {}
    }
    final class Platform: PlatformBridge {
        let rec = Audio()
        var store: [String: String] = [:]
        var audio: AudioBridge { rec }
        var cacheDir: URL { URL(fileURLWithPath: NSTemporaryDirectory()) }
        var isAndroid: Bool { false }
        func getPreference(_ k: String, _ d: String) -> String { store[k] ?? d }
        func setPreference(_ k: String, _ v: String) { store[k] = v }
        func getSaveDir(_ v: GameVfs.GameVersion) -> URL { cacheDir }
        func requestExit() {}
        func requestPickGameData(_ v: GameVfs.GameVersion, _ f: Bool) {}
        func showToast(_ m: String) {}
    }

    /// Synthetic FT1 data: race 1 walks terrain 1 at cost 5; item 1 is a range-1 weapon.
    private func makeWorld() throws -> (GameEngine, Platform, CustomUi) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-v1048-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let dataDir = root.appendingPathComponent("data")
        let waveDir = root.appendingPathComponent("wave")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: waveDir, withIntermediateDirectories: true)
        try Data([0]).write(to: dataDir.appendingPathComponent("event01.dat"))
        try Data([0]).write(to: waveDir.appendingPathComponent("meter.wav"))
        func put16(_ b: inout [UInt8], _ off: Int, _ v: Int) {
            b[off] = UInt8(truncatingIfNeeded: v)
            b[off + 1] = UInt8(truncatingIfNeeded: v >> 8)
        }
        var race = [UInt8](repeating: 0, count: 86 * 2)
        for i in 0..<2 {
            let o = i * 86
            put16(&race, o + 22, 50)    // baseHp
            put16(&race, o + 26, 20)    // baseMp
            put16(&race, o + 62, 99)    // terrain 0 impassable
            for k in 1..<8 { put16(&race, o + 62 + k * 2, 5) }
        }
        try Data(race).write(to: dataDir.appendingPathComponent("race.dat"))
        var item = [UInt8](repeating: 0, count: 56 * 2)
        put16(&item, 56 + 42, 1)        // item 1 minRange (v[11])
        put16(&item, 56 + 44, 1)        // item 1 maxRange (v[12])
        try Data(item).write(to: dataDir.appendingPathComponent("item.dat"))

        let p = Platform()
        let e = GameEngine(platform: p, restoreSources: false)
        e.vfs = try GameVfs(source: root, cacheDir: nil)
        e.data = GameData.load(e.vfs!, hard: false, newData: false)
        let ui = CustomUi(e)
        e.ui = ui
        e.state = .battlePlayer
        e.battleSub = .idle
        e.currentMap = Fm2Map.synthetic(grid: 15) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        return (e, p, ui)
    }

    private func unit(_ e: GameEngine, slot: Int, id: Int, team: Int, x: Int, y: Int) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot; u.unitId = id; u.team = team; u.raceId = 1; u.level = 1
        u.maxHp = 30; u.curHp = 30; u.maxMp = 8; u.curMp = 8
        u.mapX = x; u.mapY = y; u.visible = true
        e.units[slot] = u
        return u
    }

    // MARK: v1.0.47 enemy range

    func testHoveredEnemyRangeMoveAndAttack() throws {
        let (e, _, _) = try makeWorld()
        let hero = unit(e, slot: 0, id: 1, team: 0, x: 7, y: 5)
        let enemy = unit(e, slot: 10, id: 30, team: 2, x: 7, y: 7)
        enemy.equipWeapon = 1
        e.cursorX = 7; e.cursorY = 7
        let range = try XCTUnwrap(e.hoveredEnemyRange())
        var mask = [UInt8](repeating: 0, count: 15 * 15)
        range.copyTo(&mask)
        func bit(_ x: Int, _ y: Int, _ b: UInt8) -> Bool { mask[y * 15 + x] & b != 0 }
        XCTAssertTrue(bit(7, 6, EnemyRange.move))       // can step next to the hero
        XCTAssertTrue(bit(hero.mapX, hero.mapY, EnemyRange.attack))  // and hit him after moving
        XCTAssertFalse(bit(7, 7, EnemyRange.move))      // own tile is not a move tile
        XCTAssertFalse(bit(7, 7, EnemyRange.attack))    // nor its own attack target
        XCTAssertFalse(bit(0, 0, EnemyRange.move))      // far corner out of reach
        XCTAssertFalse(bit(0, 0, EnemyRange.attack))

        // Not while an ally action is being chosen, and not over a non-enemy.
        e.battleSub = .moveSelect
        XCTAssertNil(e.hoveredEnemyRange())
        e.battleSub = .idle
        e.cursorX = hero.mapX; e.cursorY = hero.mapY
        XCTAssertNil(e.hoveredEnemyRange())
    }

    // MARK: v1.0.47 storm backdrop / overview artwork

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
        for y in 0..<h { for x in 0..<w { b[dataOff + y * stride + x] = index(x, y) } }
        return BmpImage.decode(b)!
    }

    func testStormBackdropKeysRedAndFillsSeams() {
        let blue: UInt32 = 0xFF00_00C8
        let sheet = bmp8(640, 480, palette: [0xFFFF_0000, blue]) { _, _ in 1 }
        let sky = BmpImage.stormBackdrop(sheet)
        XCTAssertNotNil(sky)
        XCTAssertEqual(sky?.width, 640)
        XCTAssertEqual(sky?.height, 480)
        XCTAssertTrue(sky!.argb.allSatisfy { $0 == blue })
        XCTAssertNil(BmpImage.stormBackdrop(bmp8(320, 240, palette: [blue]) { _, _ in 0 }))
        XCTAssertNil(BmpImage.stormBackdrop(nil))
    }

    func testOverviewWithoutArtworkReportsHasArtworkFalse() {
        let map = Fm2Map.synthetic(grid: 6) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 0, parts: [])
        }
        let ov = SoftwareRenderer.buildMapOverview(map, 960, 720)
        XCTAssertNotNil(ov)
        XCTAssertEqual(ov?.hasArtwork, false)
    }

    // MARK: v1.0.48 selection sound

    func testClickResolvesToMeterAndRestartsAtGain048() throws {
        let (e, p, _) = try makeWorld()
        XCTAssertEqual(e.resolveWavPath("click"), "wave/meter.wav")
        e.playWav("click", false)
        XCTAssertEqual(p.rec.restarts.count, 1)
        XCTAssertEqual(p.rec.restarts.first?.0, "wave/meter.wav")
        XCTAssertEqual(p.rec.restarts.first?.1 ?? 0, 0.48, accuracy: 0.0001)
    }

    // MARK: v1.0.48 EXP acknowledgement before end-turn question

    func testExpAckPrecedesCompletedTurnQuestion() throws {
        let (e, _, ui) = try makeWorld()
        let hero = unit(e, slot: 0, id: 1, team: 0, x: 3, y: 3)
        hero.canMove = false; hero.canAct = false
        _ = unit(e, slot: 10, id: 30, team: 2, x: 7, y: 7)
        e.lastTickMs = 100_000
        e.expWindowUntilMs = 101_000
        e.offerCompletedPlayerTurn()
        XCTAssertEqual(ui.overlay, .expAck)              // question not opened yet
        e.onActionDown(.confirm)
        XCTAssertEqual(ui.overlay, .yesNo)               // now the end-turn question
        XCTAssertEqual(e.expWindowUntilMs, 0)
        e.onActionDown(.cancel)                          // decline: back to the field
        XCTAssertEqual(ui.overlay, .none)
    }

    func testCompletedTurnQuestionDirectWhenNoExpWindow() throws {
        let (e, _, ui) = try makeWorld()
        let hero = unit(e, slot: 0, id: 1, team: 0, x: 3, y: 3)
        hero.canMove = false; hero.canAct = false
        _ = unit(e, slot: 10, id: 30, team: 2, x: 7, y: 7)
        e.lastTickMs = 100_000
        e.expWindowUntilMs = 0
        e.offerCompletedPlayerTurn()
        XCTAssertEqual(ui.overlay, .yesNo)
    }

    // MARK: v1.0.48 guild EXP level-up notices

    func testGuildExpLevelNoticePerCharacter() throws {
        let (e, _, ui) = try makeWorld()
        let a = unit(e, slot: 0, id: 1, team: 0, x: 3, y: 3)
        a.exp = 90                                       // +20 crosses into level 2
        let b = unit(e, slot: 1, id: 2, team: 0, x: 4, y: 3)
        b.exp = 0                                        // +10: no level-up, no notice
        ui.expParty = [a, b]
        ui.expAlloc = [20, 10] + [Int](repeating: 0, count: 8)
        ui.overlay = .expDist
        ui.finishExpDistribution()
        XCTAssertEqual(a.level, 2)
        XCTAssertEqual(b.level, 1)
        XCTAssertEqual(ui.overlay, .levelNotice)
        XCTAssertTrue(ui.yesNoMessage.contains("레벨 1 → 2"))
        e.onActionDown(.confirm)                         // last acknowledgement closes the flow
        XCTAssertEqual(ui.overlay, .none)
    }

    func testGuildExpWithoutLevelUpShowsNoNotice() throws {
        let (e, _, ui) = try makeWorld()
        let a = unit(e, slot: 0, id: 1, team: 0, x: 3, y: 3)
        a.exp = 0
        ui.expParty = [a]
        ui.expAlloc = [10] + [Int](repeating: 0, count: 9)
        ui.overlay = .expDist
        ui.finishExpDistribution()
        XCTAssertEqual(a.level, 1)
        XCTAssertEqual(ui.overlay, .none)
    }
}
