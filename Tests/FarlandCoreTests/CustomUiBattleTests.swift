import XCTest
@testable import FarlandCore

/// Step 5b-2: battle HUD, action menu, pickers, forecast, hint banners, town HUD/menu (no game data needed).
final class CustomUiBattleTests: XCTestCase {
    /// Records text and bitmap draws.
    final class Canvas: UiCanvas {
        var width = 1280
        var height = 720
        var texts: [String] = []
        var bitmaps: [(w: Int, h: Int, dx: Int, dy: Int, dw: Int, dh: Int)] = []
        func drawBitmap(_ pixels: [UInt32], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int) {
            bitmaps.append((w, h, dx, dy, dw, dh))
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

    private func make() -> (GameEngine, CustomUi) {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        return (e, ui)
    }

    private func hero(canMove: Bool = true, canAct: Bool = true, status: Int = 0) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.unitId = 1; u.team = 0; u.curHp = 10; u.maxHp = 30; u.curMp = 5; u.maxMp = 9
        u.canMove = canMove; u.canAct = canAct; u.status = status
        return u
    }

    private func battle(_ sub: GameEngine.BattleSub, unit: FarlandCore.Unit? = nil) -> (GameEngine, CustomUi) {
        let (e, ui) = make()
        e.state = .battlePlayer
        e.battleSub = sub
        e.selectedUnit = unit
        return (e, ui)
    }

    // MARK: action menu rules

    func testActionEnabledRules() {
        let (_, ui) = make()
        let normal = hero()
        for i in 0..<7 { XCTAssertTrue(ui.battleActionEnabled(normal, i), "entry \(i)") }
        XCTAssertFalse(ui.battleActionEnabled(nil, 5))
        XCTAssertFalse(ui.battleActionEnabled(nil, 6))

        let silenced = hero(status: Unit.STATUS_SILENCE)
        XCTAssertFalse(ui.battleActionEnabled(silenced, 2))             // magic needs a voice
        XCTAssertTrue(ui.battleActionEnabled(silenced, 1))
        XCTAssertTrue(ui.battleActionEnabled(hero(status: Unit.STATUS_CONFUSE), 2))   // confuse (7) does not block magic here

        let spent = hero(canMove: false, canAct: false)
        XCTAssertEqual((0..<7).filter { ui.battleActionEnabled(spent, $0) }, [4, 6])   // only equip / status remain
    }

    func testOpenActionMenuSkipsDisabledFirstEntry() {
        let (_, ui) = make()
        ui.openActionMenu(hero())
        XCTAssertEqual(ui.actionMenuIdx, 0)
        ui.openActionMenu(hero(canMove: false))
        XCTAssertEqual(ui.actionMenuIdx, 1)
        ui.openActionMenu(hero(canMove: false, canAct: false))
        XCTAssertEqual(ui.actionMenuIdx, 4)
    }

    func testFocusMovementWrapsAndSkipsDisabled() {
        let (_, ui) = make()
        let spent = hero(canMove: false, canAct: false)         // enabled: 4, 6 (대기 is disabled too)
        ui.actionMenuIdx = 4
        ui.moveBattleActionFocus(1, spent); XCTAssertEqual(ui.actionMenuIdx, 6)
        ui.moveBattleActionFocus(1, spent); XCTAssertEqual(ui.actionMenuIdx, 4)    // wrapped over 0..3, 5
        ui.moveBattleActionFocus(-1, spent); XCTAssertEqual(ui.actionMenuIdx, 6)   // and backwards
    }

    // MARK: rendering + taps

    func testActionMenuRendersAndTappingARowRunsItsAction() {
        let u = hero(canMove: false, canAct: false)
        let (e, ui) = battle(.actionMenu, unit: u)
        let canvas = Canvas()
        ui.render(canvas, 0)
        for t in ["공격 (불가)", "마법 (불가)", "도구 (불가)", "이동 (불가)", "장비", "대기 (불가)", "스테이터스"] {
            XCTAssertTrue(canvas.texts.contains(t), t)
        }
        let rows = ui.hitBoxes.filter { $0.id.hasPrefix("row_") }
        XCTAssertEqual(rows.count, 2)                           // disabled rows are not tappable

        let box = rows[0]                                       // "장비" -> unit sheet tab 1
        ui.onPointerDown(box.x + box.w / 2, box.y + box.h / 2)
        ui.onPointerUp(box.x + box.w / 2, box.y + box.h / 2)
        XCTAssertEqual(ui.actionMenuIdx, 4)
        XCTAssertEqual(ui.sheetTab, 1)
        XCTAssertNotNil(e.banner.text)                          // unit sheet is a 5b-3 stub for now
    }

    func testActionMenuKeys() {
        let u = hero()
        let (e, ui) = battle(.actionMenu, unit: u)
        ui.openActionMenu(u)
        XCTAssertTrue(ui.onActionDown(.down)); XCTAssertEqual(ui.actionMenuIdx, 1)
        XCTAssertTrue(ui.onActionDown(.up)); XCTAssertEqual(ui.actionMenuIdx, 0)
        XCTAssertTrue(ui.onActionDown(.up)); XCTAssertEqual(ui.actionMenuIdx, 6)
        // keys the engine must still see
        for a in [InputAction.menu, .unitList, .minimap, .nextUnit, .prevUnit] {
            XCTAssertFalse(ui.onActionDown(a), "\(a)")
        }
        // cancel with no planned move deselects the unit
        XCTAssertTrue(ui.onActionDown(.cancel))
        XCTAssertEqual(e.battleSub, .idle)
        XCTAssertNil(e.selectedUnit)
    }

    func testBattleKeysAreIgnoredOutsidePlayerTurnAndTargeting() {
        let (e, ui) = make()
        e.state = .town
        XCTAssertFalse(ui.onActionDown(.down))
        e.state = .battlePlayer
        e.battleSub = .idle
        XCTAssertFalse(ui.onActionDown(.confirm))               // plain map: engine handles it
        e.battleSub = .moveSelect
        XCTAssertFalse(ui.onActionDown(.down))
    }

    func testItemPickerNavigationAndCancel() {
        let u = hero()
        let (e, ui) = battle(.itemPick, unit: u)
        e.bagItemIds[3] = 5;  e.bagItemCounts[3] = 2
        e.bagItemIds[10] = 7; e.bagItemCounts[10] = 1
        e.bagItemIds[11] = 9; e.bagItemCounts[11] = 0           // empty stacks are not listed
        XCTAssertEqual(ui.getActiveBagSlots(), [3, 10])
        ui.openItemPicker()
        XCTAssertEqual(ui.itemPickIdx, 0)
        XCTAssertTrue(ui.onActionDown(.down)); XCTAssertEqual(ui.itemPickIdx, 1)
        XCTAssertTrue(ui.onActionDown(.down)); XCTAssertEqual(ui.itemPickIdx, 0)   // wraps
        XCTAssertTrue(ui.onActionDown(.up)); XCTAssertEqual(ui.itemPickIdx, 1)
        XCTAssertTrue(ui.onActionDown(.cancel))
        XCTAssertEqual(e.battleSub, .actionMenu)                // back to the action menu
    }

    func testItemPickerDirectionKeysScrollAndPage() {
        // Android v1.0.35: ↑/↓ keeps the focused row in view and ←/→ jumps by one page.
        let u = hero()
        let (e, ui) = battle(.itemPick, unit: u)
        for i in 0..<12 { e.bagItemIds[i] = i + 1; e.bagItemCounts[i] = 1 }
        ui.openItemPicker()
        XCTAssertEqual(ui.itemPickerVisibleRows(), 6)           // default 1280x720 test surface
        for _ in 0..<7 { XCTAssertTrue(ui.onActionDown(.down)) }
        XCTAssertEqual(ui.itemPickIdx, 7)
        XCTAssertEqual(ui.scrollOffset, 2)
        XCTAssertTrue(ui.onActionDown(.left))
        XCTAssertEqual(ui.itemPickIdx, 0)
        XCTAssertEqual(ui.scrollOffset, 0)
        XCTAssertTrue(ui.onActionDown(.right))
        XCTAssertEqual(ui.itemPickIdx, 6)
        XCTAssertEqual(ui.scrollOffset, 6)
        XCTAssertTrue(ui.onActionDown(.right))                  // already on the last page: clamped
        XCTAssertEqual(ui.itemPickIdx, 6)
        XCTAssertEqual(ui.scrollOffset, 6)
    }

    func testMagicPickerWithoutDataHasNothingToPick() {
        let u = hero()
        let (e, ui) = battle(.magicPick, unit: u)
        ui.openMagicPicker(u)
        XCTAssertTrue(ui.onActionDown(.down))                   // consumed, nothing to move
        XCTAssertEqual(ui.magicPickIdx, 0)
        XCTAssertTrue(ui.onActionDown(.cancel))
        XCTAssertEqual(e.battleSub, .actionMenu)
        XCTAssertFalse(ui.battleMenuConfirmation())             // confirm sound only when there is something to cast
    }

    // MARK: hints and forecast

    func testPlainHintBannerWhenOriginalUiIsOff() {
        let (e, ui) = battle(.moveSelect, unit: hero())
        e.config.originalUi = false
        let canvas = Canvas()
        ui.render(canvas, 0)
        // Direct selection (not menu-opened), no enemy in range: own tile opens the menu.
        XCTAssertTrue(canvas.texts.contains("이동할 파란 타일 선택 · 제자리 탭: 메뉴 (B 취소)"))
    }

    func testOriginalStyleHintReplacesPlainBannerInLandscape() {
        let (e, ui) = battle(.moveSelect, unit: hero())
        e.config.originalUi = true
        let canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("이동지의 블럭을 클릭 하십시오"))        // FT1 wording (no data => FT1)
        XCTAssertFalse(canvas.texts.contains("이동할 파란 타일 선택 · 제자리 탭: 메뉴 (B 취소)"))
    }

    func testForecastCardTexts() {
        let (e, ui) = battle(.attackSelect, unit: hero())
        e.config.originalUi = false
        let f = CombatEngine.Forecast()
        f.predictedDamage = 12; f.hitPercent = 85; f.critPercent = 5; f.elemModPercent = -10
        let target = hero(); target.team = 2; target.curHp = 10; target.maxHp = 30
        e.activeForecast = f
        e.forecastTarget = target
        let canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("예상 피해: 12 (null)"))             // facingLabel is nil here; Java prints "null"
        XCTAssertTrue(canvas.texts.contains("명중 85%  |  크리티컬 5%"))
        XCTAssertTrue(canvas.texts.contains("속성 보정: -10%"))
        XCTAssertTrue(canvas.texts.contains("★ 일격 처치 가능! (HP → 0)"))        // 12 >= 10 hp
        f.predictedDamage = 4
        let again = Canvas()
        ui.render(again, 0)
        XCTAssertTrue(again.texts.contains("적 예상 잔여 HP: 6 / 30"))
    }

    func testForecastCardAlsoShowsInMoveSelect() {
        // Android v1.0.36: direct-attack forecast before moving.
        let (e, ui) = battle(.moveSelect, unit: hero())
        e.config.originalUi = false
        let f = CombatEngine.Forecast()
        f.predictedDamage = 7; f.hitPercent = 90; f.critPercent = 3
        let target = hero(); target.team = 2
        e.activeForecast = f
        e.forecastTarget = target
        let canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("예상 피해: 7 (null)"))
        XCTAssertTrue(canvas.texts.contains("적 예상 잔여 HP: 3 / 30"))
    }

    private func magicDef(_ id: Int, _ name: String) -> GameData.MagicDef {
        GameData.MagicDef(id: id, name: name, shortTag: "", desc: "", learnLevel: 1, mpCost: 1,
                          elemFW: 0, elemWE: 0, elemLD: 0, minRange: 1, maxRange: 3,
                          apdName: "", wavName: "", targetSide: 0, aoeType: 0, learnMask: 0)
    }

    func testMagicForecastCardsRender() {
        let (e, ui) = battle(.magicTarget, unit: hero())
        e.config.originalUi = false
        let target = hero(); target.team = 2; target.curHp = 10; target.maxHp = 30

        // Single-target attack magic.
        var mf = CombatEngine.MagicForecast(magicDef(1, "파이어"), false, false, false)
        mf.entries = [CombatEngine.MagicTargetForecast(target, 12, 20, true, "")]
        mf.minAmount = 12; mf.maxAmount = 12; mf.killCount = 1
        e.activeMagicForecast = mf
        var canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("예상 피해: 12 (파이어)"))
        XCTAssertTrue(canvas.texts.contains("속성 보정: +20%"))
        XCTAssertTrue(canvas.texts.contains("★ 일격 처치 가능! (HP → 0)"))

        // Single-target heal.
        mf = CombatEngine.MagicForecast(magicDef(40, "힐링"), true, true, false)
        mf.entries = [CombatEngine.MagicTargetForecast(target, 8, 0, false, "+8 HP")]
        mf.minAmount = 8; mf.maxAmount = 8
        e.activeMagicForecast = mf
        canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("예상 회복: +8 HP"))
        XCTAssertTrue(canvas.texts.contains("회복 후 HP: 18 / 30"))

        // Support effect.
        mf = CombatEngine.MagicForecast(magicDef(3, "공격력 상승"), false, true, false)
        mf.entries = [CombatEngine.MagicTargetForecast(target, 0, 0, false, "공격력 UP (+3)")]
        mf.summaryNote = "공격력 UP (+3)"
        e.activeMagicForecast = mf
        canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("효과: 공격력 UP (+3)"))

        // Self-charge.
        mf = CombatEngine.MagicForecast(magicDef(66, "기합"), false, true, true)
        mf.summaryNote = "다음 물리 공격 피해 300% (명중 100%)"
        e.activeMagicForecast = mf
        canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("다음 물리 공격 피해 300% (명중 100%)"))

        // Multi-target summary: 3 preview rows + "외 N명", also in portrait.
        mf = CombatEngine.MagicForecast(magicDef(9, "메테오"), false, false, false)
        mf.entries = (0..<5).map { i in
            let t = hero(); t.team = 2; t.curHp = 20; t.maxHp = 30
            return CombatEngine.MagicTargetForecast(t, 5 + i, 0, i == 4, "")
        }
        mf.minAmount = 5; mf.maxAmount = 9; mf.killCount = 1
        e.activeMagicForecast = mf
        canvas = Canvas()
        canvas.width = 540; canvas.height = 940
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("범위 마법 예측 — 대상 5명"))
        XCTAssertTrue(canvas.texts.contains("예상 피해: 5~9  (처치 1명)"))
        XCTAssertTrue(canvas.texts.contains("외 2명"))
    }

    // MARK: HUD

    func testBattleHudButtonsFollowSettings() {
        let (e, ui) = battle(.idle)
        var canvas = Canvas()
        ui.render(canvas, 0)
        for t in ["메뉴", "치트", "저장", "지도", "유닛", "턴 종료 ✓"] { XCTAssertTrue(canvas.texts.contains(t), t) }
        e.config.hudMenuButton = false
        e.config.hudCheatButton = false
        e.config.hudSaveButton = false
        canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertFalse(canvas.texts.contains("메뉴"))
        XCTAssertFalse(canvas.texts.contains("저장"))
        XCTAssertTrue(canvas.texts.contains("지도"))
        XCTAssertTrue(canvas.texts.contains("턴 종료 ✓"))
    }

    func testStageRibbonShowsTurnAndGold() {
        let (e, ui) = battle(.idle)
        e.currentStage = 7; e.currentTurn = 3; e.gold = 1234
        let canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("Stage 7  |  턴 3  |  1234 G"))     // no GameData => plain "Stage N"
    }

    func testUnitCardUnitNeedsAMap() {
        let (_, ui) = battle(.idle, unit: hero())
        XCTAssertNil(ui.unitCardUnit())
    }

    func testUnitCardUnitFallsBackToSelectedAndCursorWins() {
        // v1.0.33: one remaster card for every unit window situation, originalUi on or off.
        let selected = hero(); selected.mapX = 1; selected.mapY = 1
        let (e, ui) = battle(.actionMenu, unit: selected)
        e.units[0] = selected
        e.currentMap = Fm2Map.synthetic(grid: 6) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        e.cursorX = 4; e.cursorY = 4                            // empty tile: selected unit card
        e.config.originalUi = true
        XCTAssertTrue(ui.unitCardUnit() === selected)
        e.config.originalUi = false
        XCTAssertTrue(ui.unitCardUnit() === selected)

        let enemy = hero(); enemy.unitId = 20; enemy.team = 2; enemy.mapX = 4; enemy.mapY = 4
        e.units[10] = enemy
        XCTAssertTrue(ui.unitCardUnit() === enemy)              // cursor unit wins

        let chest = hero(); chest.unitId = 80; chest.team = 7; chest.mapX = 3; chest.mapY = 3
        e.units[11] = chest
        e.cursorX = 3; e.cursorY = 3
        XCTAssertNil(ui.unitCardUnit())                         // object card instead of the selected fallback
    }

    func testWaitEntryRestoredAndMoveDisabledAfterMoveSpent() {
        // Android v1.0.35: "대기" (entry 5) ends the turn again, so "이동" is disabled once the
        // move is spent or merely planned; a planned move alone still enables "대기".
        let moved = hero(canMove: false, canAct: true)
        let (e, ui) = battle(.actionMenu, unit: moved)
        e.units[0] = moved
        XCTAssertFalse(ui.battleActionEnabled(moved, 0))
        XCTAssertTrue(ui.battleActionEnabled(moved, 5))
        XCTAssertFalse(ui.battleActionEnabled(hero(canMove: false, canAct: false), 5))
        XCTAssertTrue(ui.battleActionEnabled(hero(canMove: true, canAct: false), 5))

        let (plannedEngine, plannedUi) = make()
        plannedEngine.plannedPlayerMove = GameEngine.PlayerMovePreview([[0, 0], [1, 0]])
        let plannedOnly = hero(canMove: false, canAct: false)
        XCTAssertFalse(plannedUi.battleActionEnabled(plannedOnly, 0))
        XCTAssertTrue(plannedUi.battleActionEnabled(plannedOnly, 5))

        ui.executeBattleAction(5)
        XCTAssertEqual(e.battleSub, .waitDir)
        XCTAssertFalse(e.waitDirAfterMove)
        e.confirmWaitFacing()
        XCTAssertEqual(e.battleSub, .idle)
        XCTAssertFalse(moved.canMove)
        XCTAssertFalse(moved.canAct)
    }

    // MARK: portrait

    /// 24-bit BMP, `w` x `h`, all pixels blue.
    private func bmp(_ w: Int, _ h: Int) -> BmpImage? {
        let stride = (w * 3 + 3) & ~3
        var b = [UInt8](repeating: 0, count: 54 + stride * h)
        func put32(_ o: Int, _ v: Int) { for i in 0..<4 { b[o + i] = UInt8((v >> (8 * i)) & 255) } }
        b[0] = 0x42; b[1] = 0x4D
        put32(2, b.count); put32(10, 54); put32(14, 40); put32(18, w); put32(22, h)
        b[26] = 1; b[28] = 24
        for y in 0..<h { for x in 0..<w { b[54 + y * stride + x * 3] = 255 } }
        return BmpImage.decode(b)
    }

    func testPortraitAspectIsAFloatDivision() throws {
        let (_, ui) = make()
        let canvas = Canvas()
        let image = try XCTUnwrap(bmp(5, 2))                    // aspect 2.5 (an int division would give 2)
        let width = ui.drawProportionalPortrait(canvas, image, 10, 10, 100)
        XCTAssertEqual(width, 250, accuracy: 0.001)
        XCTAssertEqual(canvas.bitmaps.last?.dw, 250)
        XCTAssertEqual(canvas.bitmaps.last?.dh, 100)
    }

    // MARK: town

    func testTownHudAndSpotMenu() {
        let (e, ui) = make()
        e.state = .town
        e.townTimeOfDay = 1
        e.gold = 50
        var canvas = Canvas()
        ui.render(canvas, 0)
        for t in ["아트랏트 마을 [저녁]  |  50 G", "메뉴", "치트", "파티정보", "장소 목록"] {
            XCTAssertTrue(canvas.texts.contains(t), t)
        }

        ui.townMenuSpots = [0, 2]
        ui.overlay = .townMenu
        ui.focusIdx = 0
        canvas = Canvas()
        ui.render(canvas, 0)
        XCTAssertTrue(canvas.texts.contains("◆ 이동할 장소"))
        XCTAssertTrue(canvas.texts.contains("여관"))
        XCTAssertTrue(canvas.texts.contains("무기상점"))
        // render() clears the HUD's hit boxes before drawing an overlay, so only the menu rows remain tappable
        XCTAssertTrue(ui.hitBoxes.contains { $0.id == "town_0" })
        XCTAssertTrue(ui.hitBoxes.contains { $0.id == "town_2" })
    }

    func testTownMenuKeys() {
        let (e, ui) = make()
        e.state = .town
        ui.townMenuSpots = [0, 2, 3]
        ui.overlay = .townMenu
        XCTAssertEqual(ui.overlayItemCount(), 3)
        XCTAssertTrue(ui.onActionDown(.down)); XCTAssertEqual(ui.focusIdx, 1)
        XCTAssertTrue(ui.onActionDown(.up)); XCTAssertTrue(ui.onActionDown(.up)); XCTAssertEqual(ui.focusIdx, 2)   // wraps
        XCTAssertTrue(ui.onActionDown(.menu))                   // MENU in the town list opens the system menu
        XCTAssertNotNil(e.banner.text)                          // (system menu is a 5b-3 stub: it banners)
        XCTAssertTrue(ui.onActionDown(.cancel))
        XCTAssertEqual(ui.overlay, .none)
    }
}
