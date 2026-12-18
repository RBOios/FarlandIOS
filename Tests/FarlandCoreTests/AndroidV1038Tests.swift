import XCTest
@testable import FarlandCore

/// Android v1.0.37/38 transplant: settings persistence (walkBeforeAction, pad offsets),
/// virtual-pad position customizer, status/support MISS EXP, ally-only magic block,
/// magic picker drag scroll. The original-mode virtual pad itself is covered by
/// OrigVirtualPadTests; here only the shared 6-group offsets + stick/end storage are covered.
final class AndroidV1038Tests: XCTestCase {
    private func makeWorld() throws -> (GameEngine, GameEngineTests.MockPlatform, GameData) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-v1038-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for f in ["data/event01.dat", "data/race.dat"] {
            let url = root.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(f == "data/race.dat" ? [UInt8](repeating: 0, count: 86 * 2) : [1, 2, 3]).write(to: url)
        }
        let p = GameEngineTests.MockPlatform()
        let e = GameEngine(platform: p, restoreSources: false)
        e.vfs = try GameVfs(source: root, cacheDir: nil)
        let gd = GameData.load(e.vfs!, hard: false, newData: false)
        e.data = gd
        return (e, p, gd)
    }

    private func unit(_ slot: Int, _ id: Int, _ team: Int, _ x: Int, _ y: Int) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot; u.unitId = id; u.team = team; u.raceId = 1; u.level = 5
        u.curHp = 30; u.maxHp = 30; u.curMp = 20; u.maxMp = 20
        u.baseAtk = 20; u.baseDef = 5; u.baseInt = 20; u.baseMdef = 5; u.baseAgi = 10
        u.mapX = x; u.mapY = y; u.canMove = true; u.canAct = true
        return u
    }

    private func magic(_ id: Int, mpCost: Int = 1, targetSide: Int = 0, aoeType: Int = 0) -> GameData.MagicDef {
        GameData.MagicDef(id: id, name: "마법\(id)", shortTag: "", desc: "", learnLevel: 1,
                          mpCost: mpCost, elemFW: 0, elemWE: 0, elemLD: 0,
                          minRange: 1, maxRange: 3, apdName: "", wavName: "",
                          targetSide: targetSide, aoeType: aoeType, learnMask: 0)
    }

    // MARK: settings persistence

    func testPadOffsetsRoundTripClampAndReset() {
        let p = GameEngineTests.MockPlatform()
        let a = GameConfig()
        a.setPadOffset(0, 0.1, -0.2)
        a.setPadOffset(5, 9, -9)                    // clamped to +-0.45
        XCTAssertTrue(a.hasCustomPadLayout())
        a.save(p)
        let b = GameConfig(); b.load(p)
        XCTAssertEqual(b.padOffset(0).x, 0.1, accuracy: 0.0001)
        XCTAssertEqual(b.padOffset(0).y, -0.2, accuracy: 0.0001)
        XCTAssertEqual(b.padOffset(5).x, 0.45, accuracy: 0.0001)
        XCTAssertEqual(b.padOffset(5).y, -0.45, accuracy: 0.0001)
        b.resetPadLayout()
        XCTAssertFalse(b.hasCustomPadLayout())
        p.store["padDpadOffX"] = "nan"
        let c = GameConfig(); c.load(p)
        XCTAssertEqual(c.padOffset(0).x, 0)         // NaN -> 0
    }

    func testLauncherSettingsSharePadOffsetsWithRemaster() {
        let p = GameEngineTests.MockPlatform()
        let cfg = GameConfig()
        cfg.setPadOffset(1, 0.12, 0.05)
        cfg.save(p)
        var s = LauncherSettings.load(p)            // remaster-written offsets are read back
        XCTAssertEqual(s.padOffsets[2], 0.12, accuracy: 0.0001)
        XCTAssertEqual(s.padOffsets[3], 0.05, accuracy: 0.0001)
        s.padOffsets[12] = 0.2                      // original-only mouse stick
        s.padOffsets[14] = -0.1                     // original-only turn end
        s.save(p)
        let cfg2 = GameConfig(); cfg2.load(p)
        XCTAssertEqual(cfg2.padOffset(1).x, 0.12, accuracy: 0.0001)
        cfg2.resetPadLayout()                       // remaster reset touches only the shared 6 groups
        cfg2.save(p)
        let s2 = LauncherSettings.load(p)
        XCTAssertEqual(s2.padOffsets[2], 0, accuracy: 0.0001)
        XCTAssertEqual(s2.padOffsets[12], 0.2, accuracy: 0.0001)
        XCTAssertEqual(s2.padOffsets[14], -0.1, accuracy: 0.0001)
    }

    // MARK: pad customizer

    func testPadCustomizerDragSaveAndCancel() {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        e.config.virtualGamepadEnabled = false      // customizer forces the pad visible anyway
        let ui = CustomUi(e)
        e.ui = ui
        e.state = .title
        ui.openPadCustomizer()
        XCTAssertEqual(ui.overlay, .padCustomize)
        let canvas = CustomUiTests.RecordingCanvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("위치 초기화"))
        XCTAssertTrue(canvas.texts.contains("저장 · 완료"))
        XCTAssertTrue(canvas.texts.contains("십자키"))
        XCTAssertNil(ui.hitBoxes.first { $0.id.hasPrefix("v_") })   // pad buttons take no touches while editing
        let b = ui.padGroupBounds[0]
        XCTAssertGreaterThan(b[2], 0)
        ui.onPointerDown(b[0] + b[2] / 2, b[1] + b[3] / 2)
        XCTAssertEqual(ui.draggingPadGroup, 0)
        ui.onPointerMove(b[0] + b[2] / 2 + 128, b[1] + b[3] / 2, true)
        XCTAssertEqual(e.config.padOffset(0).x, 0.1, accuracy: 0.001)   // 128px / 1280 width
        ui.onPointerUp(b[0] + b[2] / 2 + 128, b[1] + b[3] / 2)
        XCTAssertEqual(ui.draggingPadGroup, -1)
        XCTAssertTrue(ui.onActionDown(.up))         // swallowed while customizing
        XCTAssertEqual(ui.overlay, .padCustomize)
        XCTAssertTrue(ui.onActionDown(.cancel))     // cancel saves and returns to settings
        XCTAssertEqual(ui.overlay, .settings)
    }

    func testPadOffsetMovesHitBoxesAndClampsToScreen() {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        e.config.virtualGamepadEnabled = true
        let ui = CustomUi(e)
        e.ui = ui
        e.state = .title
        let canvas = CustomUiTests.RecordingCanvas()
        ui.render(canvas, 0)
        let before = ui.hitBoxes.first { $0.id == "v_up" }!
        e.config.setPadOffset(0, 0.1, 0)
        ui.render(canvas, 0)
        let after = ui.hitBoxes.first { $0.id == "v_up" }!
        XCTAssertEqual(after.x - before.x, 128, accuracy: 1)
        e.config.setPadOffset(0, 0.45, 0.45)       // extreme offset still keeps the group on screen
        ui.render(canvas, 0)
        let b = ui.padGroupBounds[0]
        XCTAssertLessThanOrEqual(b[0] + b[2], 1280)
        XCTAssertLessThanOrEqual(b[1] + b[3], 720)
        XCTAssertGreaterThanOrEqual(b[0], 0)
        XCTAssertGreaterThanOrEqual(b[1], 0)
    }

    // MARK: MISS EXP

    func testStatusCureMissStillGrantsSupportExp() throws {
        let (e, _, gd) = try makeWorld()
        let caster = unit(0, 1, 0, 3, 3)
        let ally = unit(1, 2, 0, 4, 3)             // normal status, full HP
        e.units[0] = caster; e.units[1] = ally
        let recovery = e.combat.executeMagic(nil, gd, caster, magic(45, targetSide: 1), 4, 3, e.units, nil)
        XCTAssertEqual(recovery.count, 1)
        XCTAssertTrue(recovery[0].missed)
        XCTAssertTrue(recovery[0].grantsSupportExpOnMiss)
        XCTAssertTrue(recovery[0].usesSupportExp)
        let aid = e.combat.executeMagic(nil, gd, caster, magic(22, targetSide: 1), 4, 3, e.units, nil)
        XCTAssertTrue(aid[0].missed)                // 0 HP healed
        XCTAssertFalse(aid[0].grantsSupportExpOnMiss)
        let elysia = e.combat.executeMagic(nil, gd, caster, magic(47, targetSide: 1), 4, 3, e.units, nil)
        XCTAssertTrue(elysia[0].missed)             // full HP and nothing to cure
        XCTAssertFalse(elysia[0].grantsSupportExpOnMiss)
        ally.status = 3                             // asleep, still full HP
        let elysia2 = e.combat.executeMagic(nil, gd, caster, magic(47, targetSide: 1), 4, 3, e.units, nil)
        XCTAssertFalse(elysia2[0].missed)           // curing at full HP still earns
    }

    func testEnemyStatusMissAndSuccessUseSupportExp() throws {
        let (e, _, gd) = try makeWorld()
        let caster = unit(0, 1, 0, 3, 3)
        let enemy = unit(10, 30, 2, 4, 3)
        enemy.status = 3                            // already asleep: Lullaby must MISS
        e.units[0] = caster; e.units[10] = enemy
        let lullaby = e.combat.executeMagic(nil, gd, caster, magic(24), 4, 3, e.units, nil)
        XCTAssertTrue(lullaby[0].missed)
        XCTAssertTrue(lullaby[0].grantsSupportExpOnMiss)
        XCTAssertTrue(lullaby[0].usesSupportExp)
        let angel = e.combat.executeMagic(nil, gd, caster, magic(82), 4, 3, e.units, nil)
        XCTAssertFalse(angel[0].missed)
        XCTAssertTrue(angel[0].usesSupportExp)
    }

    // MARK: ally-only block

    func testAllyOnlyMagicBlockMessages() throws {
        let (e, _, _) = try makeWorld()
        let caster = unit(0, 1, 0, 3, 3)
        let ally = unit(1, 2, 0, 3, 4)
        let enemy = unit(10, 30, 2, 4, 3)
        e.units[0] = caster; e.units[1] = ally; e.units[10] = enemy
        let heal = magic(22, targetSide: 1)
        e.cursorX = 4; e.cursorY = 3               // enemy tile
        XCTAssertEqual(e.allyOnlyMagicBlockMessage(caster, heal), "아군에게만 사용할 수 있는 마법입니다!")
        e.cursorX = 5; e.cursorY = 5               // empty tile
        XCTAssertEqual(e.allyOnlyMagicBlockMessage(caster, heal), "대상 아군을 선택하세요!")
        e.cursorX = 3; e.cursorY = 4               // ally tile
        XCTAssertNil(e.allyOnlyMagicBlockMessage(caster, heal))
        e.cursorX = 4; e.cursorY = 3
        XCTAssertNil(e.allyOnlyMagicBlockMessage(caster, magic(31, targetSide: 2)))   // Order: both sides
        XCTAssertNil(e.allyOnlyMagicBlockMessage(caster, magic(14, mpCost: -1, targetSide: 1)))   // self charge
        let revive = magic(41, targetSide: 1)
        e.cursorX = 3; e.cursorY = 4               // living ally cannot be revived
        XCTAssertEqual(e.allyOnlyMagicBlockMessage(caster, revive), "범위 내에 부활시킬 아군이 없습니다!")
        ally.curHp = 0; ally.status = 1
        XCTAssertNil(e.allyOnlyMagicBlockMessage(caster, revive))
    }

    // MARK: magic picker drag

    func testMagicPickerDragScroll() throws {
        let (e, _, gd) = try makeWorld()
        gd.magics = (0...8).map { magic($0) }
        let ui = CustomUi(e)
        e.ui = ui
        e.state = .battlePlayer
        e.currentMap = Fm2Map.synthetic(grid: 7) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let hero = unit(0, 1, 0, 3, 3)
        for i in 0..<8 { hero.magics[i] = i + 1 }
        e.units[0] = hero
        e.selectedUnit = hero
        e.battleSub = .magicPick
        ui.openMagicPicker(hero)
        let canvas = CustomUiTests.RecordingCanvas()
        ui.render(canvas, 0)
        XCTAssertEqual(ui.magicPickIdx, 0)
        let midX = (ui.magicListLeft + ui.magicListRight) / 2
        let startY = ui.magicListTop + 100
        ui.onPointerDown(midX, startY)
        XCTAssertTrue(ui.draggingMagicList)
        ui.onPointerMove(midX, startY - 70, true)   // drag up two steps (dp(34) each at scale 1)
        XCTAssertEqual(ui.magicPickIdx, 2)
        ui.onPointerUp(midX, startY - 70)
        XCTAssertEqual(e.battleSub, .magicPick)     // release after a drag does not cast
        ui.onPointerDown(midX, startY)
        ui.onPointerMove(midX, startY + 200, true)  // drag down past the top: clamps, no wrap
        XCTAssertEqual(ui.magicPickIdx, 0)
        ui.onPointerUp(midX, startY + 200)
    }
}
