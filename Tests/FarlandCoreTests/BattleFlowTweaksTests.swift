import XCTest
@testable import FarlandCore

/// Port additions in 0.8.1: auto attack target after a move, and the brief map-confirm guard after a unit's turn.
final class BattleFlowTweaksTests: XCTestCase {
    private func make() -> (GameEngine, CustomUi, GameEngineTests.MockPlatform) {
        let p = GameEngineTests.MockPlatform()
        let e = GameEngine(platform: p, restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        return (e, ui, p)
    }

    private func hero() -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.unitId = 1; u.team = 0; u.curHp = 20; u.maxHp = 20; u.raceId = 1
        return u
    }

    func testAutoAttackDefaultsOnAndIsSaved() {
        let (e, _, p) = make()
        XCTAssertTrue(e.config.autoAttackAfterMove)
        e.config.autoAttackAfterMove = false
        e.config.save(p)
        XCTAssertEqual(p.store["autoAttackAfterMove"], "false")
        let again = GameConfig()
        again.load(p)
        XCTAssertFalse(again.autoAttackAfterMove)
        p.store["autoAttackAfterMove"] = "true"
        again.load(p)
        XCTAssertTrue(again.autoAttackAfterMove)
    }

    func testSettingsRowTogglesAutoAttack() {
        let (e, ui, _) = make()
        ui.openSettings()
        XCTAssertEqual(ui.overlayItemCount(), 10)            // groups collapsed
        let before = e.config.autoAttackAfterMove
        ui.toggleSetting(28)                       // the new last row
        XCTAssertEqual(e.config.autoAttackAfterMove, !before)
        ui.toggleSetting(28)
        XCTAssertEqual(e.config.autoAttackAfterMove, before)
    }

    func testConfirmGuardWindow() {
        let (e, _, _) = make()
        e.mapConfirmBlockedUntilMs = 1_000
        XCTAssertTrue(e.isMapConfirmBlocked(999))
        XCTAssertFalse(e.isMapConfirmBlocked(1_000))   // blocked only while now < until
    }

    func testFinishingAPlayerTurnStartsTheGuard() {
        let (e, _, _) = make()
        let h = hero()
        e.units[0] = h
        e.state = .battlePlayer
        XCTAssertFalse(e.isMapConfirmBlocked(e.currentNowMs()))
        e.finishUnitTurn(h)
        let now = e.currentNowMs()
        XCTAssertTrue(e.isMapConfirmBlocked(now))
        XCTAssertFalse(e.isMapConfirmBlocked(now + GameEngine.MAP_CONFIRM_GUARD_MS + 50))
    }

    func testEnemyTurnDoesNotStartTheGuard() {
        let (e, _, _) = make()
        let enemy = FarlandCore.Unit()
        enemy.unitId = 20; enemy.team = 2; enemy.curHp = 10; enemy.maxHp = 10; enemy.raceId = 1
        e.units[10] = enemy
        e.state = .battlePlayer
        e.finishUnitTurn(enemy)
        XCTAssertFalse(e.isMapConfirmBlocked(e.currentNowMs()))
    }

    func testOwnTileInMoveSelectPicksFacingAndConsumesMoveOnly() {
        // Android v1.0.31: menu "이동" -> own tile -> in-place facing; confirming consumes
        // canMove only and keeps canAct (the unit can be re-selected later in the turn).
        let (e, _, _) = make()
        let h = hero(); h.mapX = 2; h.mapY = 2; h.canMove = true; h.canAct = true
        e.units[0] = h
        e.selectedUnit = h
        e.state = .battlePlayer
        e.currentMap = Fm2Map.synthetic(grid: 6) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let moveMap = Pathfinder.MoveMap(6)
        moveMap.cost[2 * 6 + 2] = 0
        e.currentMoveMap = moveMap
        e.battleSub = .moveSelect
        e.moveOpenedFromMenu = true
        e.cursorX = 2; e.cursorY = 2
        e.selectTileAtCursor()
        XCTAssertEqual(e.battleSub, .waitDir)
        XCTAssertTrue(e.waitDirInPlaceMove)
        XCTAssertFalse(e.waitDirAfterMove)
        XCTAssertFalse(e.waitDirAfterAction)
        e.selectWaitDirection(1)
        e.confirmWaitFacing()
        XCTAssertEqual(h.dir, 1)
        XCTAssertFalse(h.canMove)
        XCTAssertTrue(h.canAct)                                 // action kept, unlike the old 대기
        XCTAssertEqual(e.battleSub, .idle)
        XCTAssertNil(e.selectedUnit)
    }

    func testPostMoveSelfTapEntersFacingAndKeepsAction() {
        // Android v1.0.34: in post-move ATTACK_SELECT, tapping self enters facing selection;
        // confirming completes the move and keeps canAct.
        let (e, _, _) = make()
        let h = hero(); h.mapX = 3; h.mapY = 2; h.canMove = true; h.canAct = true
        e.units[0] = h
        e.selectedUnit = h
        e.state = .battlePlayer
        e.currentMap = Fm2Map.synthetic(grid: 6) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let plan = GameEngine.PlayerMovePreview([[2, 2], [3, 2]])
        plan.walked = true
        e.plannedPlayerMove = plan
        e.battleSub = .attackSelect
        e.cursorX = 3; e.cursorY = 2
        e.selectTileAtCursor()
        XCTAssertEqual(e.battleSub, .waitDir)
        XCTAssertTrue(e.waitDirAfterMove)
        e.confirmWaitFacing()
        XCTAssertEqual(e.battleSub, .idle)
        XCTAssertEqual([h.mapX, h.mapY], [3, 2])
        XCTAssertFalse(h.canMove)
        XCTAssertTrue(h.canAct)
        XCTAssertNil(e.selectedUnit)
    }

    func testActingInPlaceKeepsTheMove() {
        // v1.0.33: attack / magic / item in place must not spend the move (FT1 and FT2 alike).
        let (e, _, _) = make()
        let h = hero(); h.canMove = true; h.canAct = true
        e.units[0] = h
        e.selectedUnit = h
        e.state = .battlePlayer
        e.actionInProgressUnit = h                              // set by the attack / magic / item executors
        e.finishUnitTurn(h)
        XCTAssertFalse(h.canAct)
        XCTAssertTrue(h.canMove)                                // still free to move afterwards
        XCTAssertEqual(e.countUnactedAllies(), 1)

        // Ending the turn afterwards (own-tile facing) spends the move for good.
        e.selectedUnit = h
        e.waitSelectedUnit()
        XCTAssertEqual(e.battleSub, .waitDir)
        e.confirmWaitFacing()
        XCTAssertFalse(h.canMove)
        XCTAssertFalse(h.canAct)
    }

    func testWithoutAutoAttackTheActionMenuOpensAsBefore() {
        let (e, _, _) = make()
        let h = hero()
        e.units[0] = h
        e.selectedUnit = h
        e.state = .battlePlayer
        e.config.autoAttackAfterMove = false
        h.canAct = true
        e.openActionMenuAfterMove()
        XCTAssertEqual(e.battleSub, .actionMenu)
    }
}

/// Android v1.0.31 stage 3 (report items 9 / 12): monster sprite on the unit card, high-contrast
/// move tiles, direct MOVE_SELECT entry, direct attack on in-range enemies, quick buttons, and
/// facing that consumes canMove only.
final class AndroidV1031Stage3Tests: XCTestCase {
    final class Canvas: UiCanvas {
        var width = 1280
        var height = 720
        var texts: [String] = []
        var bitmaps: [(w: Int, h: Int)] = []
        func drawBitmap(_ pixels: [UInt32], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int) {
            bitmaps.append((w, h))
        }
        func drawFramebuffer(_ pixels: [UInt32], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int) {}
        func drawLine(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, _ strokeWidth: Float, _ color: UInt32) {}
        func drawText(_ text: String, _ x: Float, _ y: Float, _ size: Float, _ color: UInt32, _ bold: Bool, _ align: Int) { texts.append(text) }
        func fillCircle(_ cx: Float, _ cy: Float, _ r: Float, _ color: UInt32) {}
        func fillGradientRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ top: UInt32, _ bottom: UInt32) {}
        func fillRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: UInt32) {}
        func fillRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ color: UInt32) {}
        func measureText(_ text: String, _ size: Float, _ bold: Bool) -> Float { Float(text.count) * size * 0.6 }
        func setCrispPixels(_ crisp: Bool) {}
        func strokeCircle(_ cx: Float, _ cy: Float, _ r: Float, _ strokeWidth: Float, _ color: UInt32) {}
        func strokeRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ strokeWidth: Float, _ color: UInt32) {}
    }

    /// Synthetic FT1 GameData: two races, walkable terrain 1 (cost 5), sky impassable (not flying).
    private func makeData() throws -> GameData {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-stage3-\(UUID().uuidString)")
        let dataDir = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try Data([0]).write(to: dataDir.appendingPathComponent("event01.dat"))
        func put16(_ b: inout [UInt8], _ off: Int, _ v: Int) {
            b[off] = UInt8(truncatingIfNeeded: v)
            b[off + 1] = UInt8(truncatingIfNeeded: v >> 8)
        }
        var race = [UInt8](repeating: 0, count: 86 * 2)
        for i in 0..<2 {
            let o = i * 86
            put16(&race, o + 22, 50)    // baseHp
            put16(&race, o + 26, 20)    // baseMp
            put16(&race, o + 30, 10)    // baseAtk
            put16(&race, o + 38, 10)    // baseInt
            put16(&race, o + 62, 99)    // terrain 0 (sky): impassable, not a flyer
            for k in 1..<8 { put16(&race, o + 62 + k * 2, 5) }
        }
        try Data(race).write(to: dataDir.appendingPathComponent("race.dat"))
        // Magics #1...#8 (learnMask 0: known only through a unit's magics[] slots) for picker tests.
        var magic = [UInt8](repeating: 0, count: 54 * 9)
        for i in 1...8 {
            let o = i * 54
            let name = Array("SPELL\(i)".utf8)
            magic.replaceSubrange(o..<(o + name.count), with: name)
            put16(&magic, o + 20, 1)    // learnLevel
            put16(&magic, o + 22, 1)    // mpCost
            put16(&magic, o + 32, 3)    // maxRange
        }
        try Data(magic).write(to: dataDir.appendingPathComponent("magic.dat"))
        return GameData.load(try GameVfs(source: root, cacheDir: nil), hard: false, newData: false)
    }

    private func mk(_ id: Int, _ team: Int, _ x: Int, _ y: Int) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.unitId = id; u.team = team; u.raceId = 1; u.level = 5
        u.maxHp = 30; u.curHp = 30; u.maxMp = 20; u.curMp = 20
        u.baseAtk = 10; u.baseDef = 5; u.baseInt = 10; u.baseMdef = 5; u.baseAgi = 10
        u.mapX = x; u.mapY = y
        u.canMove = true; u.canAct = true
        return u
    }

    private func battle() throws -> (GameEngine, CustomUi, FarlandCore.Unit, FarlandCore.Unit) {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        e.data = try makeData()
        e.state = .battlePlayer
        e.currentMap = Fm2Map.synthetic(grid: 7) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let hero = mk(1, 0, 3, 3)
        let enemy = mk(30, 2, 4, 3)                             // adjacent: in weapon range
        e.units[0] = hero
        e.units[10] = enemy
        e.cursorX = 3; e.cursorY = 3
        return (e, ui, hero, enemy)
    }

    func testDirectSelectionEntersMoveSelectWithRedEnemyAndCancelDeselects() throws {
        let (e, ui, hero, enemy) = try battle()
        e.selectTileAtCursor()                                  // tap the ally in IDLE
        XCTAssertEqual(e.battleSub, .moveSelect)                // straight to moving, no menu first
        XCTAssertFalse(e.moveOpenedFromMenu)
        XCTAssertTrue(GameEngine.isTileInList(e.moveHighlightTiles, 3, 3))
        XCTAssertTrue(GameEngine.isTileInList(e.moveHighlightTiles, 2, 3))
        XCTAssertTrue(GameEngine.isTileInList(e.actionHighlightTiles, enemy.mapX, enemy.mapY),
                      "enemy in weapon range is highlighted red in MOVE_SELECT")

        e.cancelBattleSub()                                     // direct selection: cancel deselects
        XCTAssertEqual(e.battleSub, .idle)
        XCTAssertNil(e.selectedUnit)

        e.selectTileAtCursor()                                  // re-select, then tap own tile
        XCTAssertEqual(e.battleSub, .moveSelect)
        e.selectTileAtCursor()                                  // cursor is on the hero
        XCTAssertEqual(e.battleSub, .actionMenu)                // own tile opens the command menu

        ui.executeBattleAction(0)                               // menu "이동"
        XCTAssertEqual(e.battleSub, .moveSelect)
        XCTAssertTrue(e.moveOpenedFromMenu)
        e.cancelBattleSub()                                     // menu-opened: cancel returns to the menu
        XCTAssertEqual(e.battleSub, .actionMenu)
        XCTAssertTrue(e.selectedUnit === hero)

        ui.executeBattleAction(0)
        e.selectTileAtCursor()                                  // own tile from the menu: in-place facing
        XCTAssertEqual(e.battleSub, .waitDir)
        XCTAssertTrue(e.waitDirInPlaceMove)
        e.cancelBattleSub()                                     // B: back to the menu, nothing consumed
        XCTAssertEqual(e.battleSub, .actionMenu)
        XCTAssertTrue(hero.canMove && hero.canAct)

        ui.executeBattleAction(0)
        e.selectTileAtCursor()
        e.confirmWaitFacing()                                   // confirm: canMove only is consumed
        XCTAssertEqual(e.battleSub, .idle)
        XCTAssertNil(e.selectedUnit)
        XCTAssertFalse(hero.canMove)
        XCTAssertTrue(hero.canAct)
    }

    func testSelectionWithMoveSpentOpensMenuAndDirectAttackFromMoveSelect() throws {
        let (e, _, hero, enemy) = try battle()
        hero.canMove = false
        e.selectTileAtCursor()
        XCTAssertEqual(e.battleSub, .actionMenu)                // only the action remains: menu

        hero.canMove = true
        e.selectedUnit = nil
        e.battleSub = .idle
        e.cursorX = hero.mapX; e.cursorY = hero.mapY
        e.selectTileAtCursor()
        XCTAssertEqual(e.battleSub, .moveSelect)
        e.cursorX = enemy.mapX; e.cursorY = enemy.mapY
        e.updateForecastForCursor()                             // forecast already in MOVE_SELECT
        XCTAssertTrue(e.forecastTarget === enemy)
        XCTAssertNotNil(e.activeForecast)
        e.selectTileAtCursor()                                  // tap the red enemy: immediate 평타
        XCTAssertEqual(e.state, .battleAnim)
        XCTAssertTrue(e.actionInProgressUnit === hero)
        XCTAssertTrue(e.lastCombatDefender === enemy)
    }

    func testPostMoveFacingConfirmCommitsToIdleAndBKeepsMenu() throws {
        let (e, _, hero, _) = try battle()
        hero.mapX = 3; hero.mapY = 3
        let preview = GameEngine.PlayerMovePreview([[2, 3], [3, 3]])
        preview.walked = true
        preview.unit = hero
        preview.originX = 2; preview.originY = 3
        e.selectedUnit = hero
        e.plannedPlayerMove = preview
        e.beginPostMoveFacing()
        XCTAssertTrue(e.waitDirAfterMove)
        hero.dir = 1
        e.confirmWaitFacing()                                   // confirm: move committed, back to IDLE
        XCTAssertEqual(e.battleSub, .idle)
        XCTAssertNil(e.selectedUnit)
        XCTAssertFalse(e.hasPlannedPlayerMove())
        XCTAssertEqual([hero.mapX, hero.mapY, hero.dir], [3, 3, 1])
        XCTAssertFalse(hero.canMove)
        XCTAssertTrue(hero.canAct)                              // may still act later this turn

        // B instead: facing kept, command menu opens, move stays undoable.
        hero.canMove = true
        let preview2 = GameEngine.PlayerMovePreview([[3, 3], [3, 4]])
        preview2.walked = true
        preview2.unit = hero
        preview2.originX = 3; preview2.originY = 3
        hero.mapY = 4
        e.selectedUnit = hero
        e.plannedPlayerMove = preview2
        e.beginInPlaceFacing()                                  // planned move: post-move facing
        XCTAssertTrue(e.waitDirAfterMove)
        XCTAssertFalse(e.waitDirInPlaceMove)
        e.cancelBattleSub()
        XCTAssertEqual(e.battleSub, .actionMenu)
        XCTAssertTrue(preview2.facingChosen)
        XCTAssertTrue(e.hasPlannedPlayerMove())
    }

    func testInPlaceFacingWithActionSpentEndsTurn() throws {
        let (e, _, hero, _) = try battle()
        hero.canAct = false                                     // acted first, move still left
        e.selectedUnit = hero
        e.battleSub = .moveSelect
        e.beginInPlaceFacing()
        XCTAssertTrue(e.waitDirInPlaceMove)
        e.confirmWaitFacing()
        XCTAssertFalse(hero.canMove)
        XCTAssertFalse(hero.canAct)
        XCTAssertEqual(e.battleSub, .idle)
        XCTAssertNil(e.selectedUnit)
    }

    func testQuickButtonsInMoveAndAttackSelect() throws {
        let (e, ui, hero, _) = try battle()
        e.selectedUnit = hero
        e.battleSub = .moveSelect
        var canvas = Canvas()
        ui.render(canvas, 0)
        for label in ["마법", "도구", "방향", "메뉴", "취소"] {
            XCTAssertTrue(canvas.texts.contains(label), label)
        }
        // The quick row is drawn last: [마법][도구][방향][메뉴][취소]. Tap 방향.
        let pills = ui.hitBoxes.filter { $0.id.hasPrefix("pill_") }
        XCTAssertGreaterThanOrEqual(pills.count, 5)
        let facing = pills[pills.count - 3]
        ui.onPointerDown(facing.x + facing.w / 2, facing.y + facing.h / 2)
        ui.onPointerUp(facing.x + facing.w / 2, facing.y + facing.h / 2)
        XCTAssertEqual(e.battleSub, .waitDir)
        XCTAssertTrue(e.waitDirInPlaceMove)

        e.battleSub = .attackSelect                             // no 방향 while choosing a target
        canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("마법"))
        XCTAssertFalse(canvas.texts.contains("방향"))

        // Android v1.0.35: post-move ATTACK_SELECT also gets a [대기] quick button.
        let preview = GameEngine.PlayerMovePreview([[2, 3], [3, 3]])
        preview.walked = true
        preview.unit = hero
        e.plannedPlayerMove = preview
        e.battleSub = .attackSelect
        canvas = Canvas()
        ui.render(canvas, 0)
        for label in ["마법", "도구", "방향", "대기", "메뉴", "취소"] {
            XCTAssertTrue(canvas.texts.contains(label), label)
        }
        let plannedPills = ui.hitBoxes.filter { $0.id.hasPrefix("pill_") }
        let wait = plannedPills[plannedPills.count - 3]          // quick row: ... 방향, 대기, 메뉴, 취소
        ui.onPointerDown(wait.x + wait.w / 2, wait.y + wait.h / 2)
        ui.onPointerUp(wait.x + wait.w / 2, wait.y + wait.h / 2)
        XCTAssertEqual(e.battleSub, .waitDir)
        XCTAssertFalse(e.waitDirAfterMove)
        XCTAssertFalse(e.hasPlannedPlayerMove())

        hero.status = FarlandCore.Unit.STATUS_SILENCE           // silenced: no 마법 pill
        e.battleSub = .moveSelect
        canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertFalse(canvas.texts.contains("마법"))
        XCTAssertTrue(canvas.texts.contains("도구"))
    }

    func testMagicPickerDirectionKeysScrollAndPage() throws {
        // Android v1.0.35: with more spells than fit on screen, ↓ auto-scrolls (and rendering must
        // not snap back to the first page); ←/→ jumps by one page.
        let (e, ui, hero, _) = try battle()
        for i in 0..<8 { hero.magics[i] = i + 1 }
        e.selectedUnit = hero
        e.battleSub = .magicPick
        ui.openMagicPicker(hero)
        XCTAssertEqual(ui.magicPickerVisibleRows(), 6)          // Android v1.0.38: 6 rows on the 1280x720 test surface
        var canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains { $0.contains("8개") })   // title shows the total spell count
        XCTAssertTrue(canvas.texts.contains { $0.hasPrefix("SPELL6") })   // 6th spell visible at once
        for _ in 0..<6 { XCTAssertTrue(ui.onActionDown(.down)) }
        XCTAssertEqual(ui.magicPickIdx, 6)
        XCTAssertEqual(ui.scrollOffset, 1)
        canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertEqual(ui.scrollOffset, 1)                      // render keeps the focused spell in view
        XCTAssertTrue(canvas.texts.contains { $0.hasPrefix("SPELL7") })
        XCTAssertTrue(ui.onActionDown(.left))
        XCTAssertEqual(ui.magicPickIdx, 0)
        XCTAssertEqual(ui.scrollOffset, 0)
        XCTAssertTrue(ui.onActionDown(.right))
        XCTAssertEqual(ui.magicPickIdx, 2)
        XCTAssertEqual(ui.scrollOffset, 2)
    }

    func testUnitCardShowsMonsterSprite() throws {
        let (e, ui, _, enemy) = try battle()
        let stand = ApdSprite.Animation(name: "F.STAND",
                                        steps: [ApdSprite.AnimStep(0, 100, 0, 0)],
                                        triggerSfxId: -1)
        let sheet = ApdSprite(name: "char_01a", bmps: [], cells: [],
                              frames: [ApdSprite.Frame(anchorX: 0, anchorY: 0, cellIndices: [])],
                              anims: ["F.STAND": stand], firstAnim: stand)
        e.spriteCache["char_01a"] = .some(sheet)
        e.selectedUnit = nil
        e.cursorX = enemy.mapX; e.cursorY = enemy.mapY          // monster (unitId 30): no face
        var canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.bitmaps.contains { $0.w == 96 && $0.h == 100 },
                      "monster card draws the 96x100 STAND sprite, got \(canvas.bitmaps)")

        enemy.unitId = 10                                       // FT1 generic placeholder id: no face either
        canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.bitmaps.contains { $0.w == 96 && $0.h == 100 })
    }
}
