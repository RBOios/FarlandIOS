import XCTest
@testable import FarlandCore

/// Step 5b-3: system menu, unit sheet, minimap, save/load, shop, exp distribution, settings, cheats (no game data needed).
final class CustomUiMenuTests: XCTestCase {
    private func make() -> (GameEngine, CustomUi) {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        return (e, ui)
    }

    private func hero(_ slot: Int, id: Int = 1) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.unitId = id; u.team = 0; u.curHp = 10; u.maxHp = 30; u.curMp = 5; u.maxMp = 9; u.level = 3
        return u
    }

    private func item(_ id: Int, price: Int = 100, category: Int = 0, atk: Int = 0, hp: Int = 0) -> GameData.ItemDef {
        var v = [Int](repeating: 0, count: 18)
        v[0] = price; v[1] = hp; v[3] = atk; v[13] = category
        return GameData.ItemDef(id: id, name: "아이템\(id)", desc: "", v: v)
    }

    func testSystemMenuOpensAndRenders() {
        let (_, ui) = make()
        ui.openSystemMenu()
        XCTAssertEqual(ui.overlay, .systemMenu)
        let c = CustomUiBattleTests.Canvas()
        ui.render(c, 0)
        XCTAssertTrue(c.texts.contains("시스템 메뉴"))
        XCTAssertTrue(c.texts.contains(where: { $0.contains("유니트 일람") }))
        XCTAssertEqual(ui.overlayItemCount(), 12)
    }

    func testSystemMenuKeysWrapAndCancel() {
        let (_, ui) = make()
        ui.openSystemMenu()
        _ = ui.onActionDown(.up)
        XCTAssertEqual(ui.focusIdx, 11)
        _ = ui.onActionDown(.down)
        XCTAssertEqual(ui.focusIdx, 0)
        XCTAssertTrue(ui.onActionDown(.menu))                    // MENU closes the system menu
        XCTAssertEqual(ui.overlay, .none)
    }

    func testSystemMenuTitleEntryAsksFirst() {
        let (_, ui) = make()
        ui.openSystemMenu()
        ui.executeSystemMenu(11)
        XCTAssertEqual(ui.overlay, .yesNo)
        XCTAssertEqual(ui.yesNoTitle, "타이틀로 이동")
    }

    func testOriginalStatText() {
        XCTAssertEqual(CustomUi.originalStatText(32, 29), "32(+ 3)")
        XCTAssertEqual(CustomUi.originalStatText(8, 8), "8(+ 0)")
        XCTAssertEqual(CustomUi.originalStatText(5, 9), "5(- 4)")
        XCTAssertEqual(CustomUi.originalStatText(120, 10), "120(+110)")
    }

    func testFormatItemBrief() {
        XCTAssertEqual(CustomUi.formatItemBrief(item(1)), "아이템1")
        XCTAssertEqual(CustomUi.formatItemBrief(item(2, atk: 5, hp: 10)), "아이템2 (ATK+5 HP+10)")
        // Android v1.0.34: signed stats and elemental bonuses (실버다가 ATK+8 빛+5).
        var v = [Int](repeating: 0, count: 18)
        v[3] = 8; v[10] = 5
        let dagger = GameData.ItemDef(id: 71, name: "실버다가", desc: "", v: v)
        XCTAssertEqual(CustomUi.formatItemBrief(dagger), "실버다가 (ATK+8 빛+5)")
        v[3] = -2; v[8] = -3; v[9] = 4; v[10] = -1
        let cursed = GameData.ItemDef(id: 72, name: "저주검", desc: "", v: v)
        XCTAssertEqual(CustomUi.formatItemBrief(cursed), "저주검 (ATK-2 물+3 바람+4 어둠+1)")
    }

    func testUnitSheetListAndTabKeys() {
        let (e, ui) = make()
        e.units[0] = hero(0, id: 1)
        e.units[1] = hero(1, id: 2)
        let hidden = hero(2, id: 3); hidden.visible = false
        e.units[2] = hidden
        let obj = hero(3, id: 4); obj.team = 7
        e.units[3] = obj
        ui.openUnitSheetFor(e.units[1])
        XCTAssertEqual(ui.overlay, .unitSheet)
        XCTAssertEqual(ui.sheetUnits.count, 2)
        XCTAssertEqual(ui.sheetUnitIdx, 1)
        _ = ui.onActionDown(.right)
        XCTAssertEqual(ui.sheetTab, 1)
        _ = ui.onActionDown(.left); _ = ui.onActionDown(.left)
        XCTAssertEqual(ui.sheetTab, 3)                           // wraps
        ui.sheetTab = 0
        _ = ui.onActionDown(.down)                               // status tab: up/down changes unit
        XCTAssertEqual(ui.sheetUnitIdx, 0)
        ui.sheetTab = 1
        _ = ui.onActionDown(.up)                                 // equip tab: rows wrap over 8
        XCTAssertEqual(ui.sheetRow, 7)
        XCTAssertTrue(ui.onActionDown(.unitList))                // UNIT_LIST closes the sheet
        XCTAssertEqual(ui.overlay, .none)
    }

    func testCanActivateSheetRow() {
        let (e, ui) = make()
        let u = hero(0)
        u.equipWeapon = 3
        e.units[0] = u
        ui.openUnitSheetFor(u)
        ui.sheetTab = 1
        ui.sheetRow = 0
        XCTAssertTrue(ui.canActivateSheetRow())
        ui.sheetRow = 1
        XCTAssertFalse(ui.canActivateSheetRow())
        ui.sheetRow = 4
        XCTAssertFalse(ui.canActivateSheetRow())
        u.bag[0] = 5
        XCTAssertTrue(ui.canActivateSheetRow())
        ui.sheetTab = 0
        XCTAssertFalse(ui.canActivateSheetRow())
    }

    func testMinimapSelectionClamps() {
        let (e, ui) = make()
        XCTAssertEqual(ui.clampMapCoordinate(-5), 0)             // no map: grid size 1 -> only 0
        e.cursorX = 3; e.cursorY = 4
        ui.openMinimap()                                          // no map: stays closed
        XCTAssertEqual(ui.overlay, .none)
    }

    func testSaveRowFormatting() {
        let (_, ui) = make()
        XCTAssertEqual(ui.originalFt1SaveRow(0, nil), " 1: Blank")
        let info = SaveData.SlotInfo(slot: 2, exists: true, stageId: 7, turn: 1500, gold: 10, comment: "c", timestamp: "2024-03-05 09:07:11")
        XCTAssertEqual(ui.originalFt1SaveRow(2, info), " 3: Stage 7 - Turn999  " + "" + "   3/ 5  9: 7")
        XCTAssertEqual(ui.originalFt2SaveRow(2, info), " 3:  7일째  Turn999 c   3/ 5  9:07")
        let town = SaveData.SlotInfo(slot: 0, exists: true, stageId: 4, turn: 40000, gold: 0, comment: "마을", timestamp: "")
        XCTAssertEqual(ui.originalFt2SaveRow(0, town), " 1:  4일째  어트랙터  마을")
    }

    func testSaveLoadFocusAndDeleteNeedsExistingSlot() {
        let (_, ui) = make()
        ui.openSaveLoad(true)
        XCTAssertEqual(ui.overlay, .saveLoad)
        XCTAssertEqual(ui.overlayItemCount(), 32)
        ui.saveSlots = (0..<32).map { SaveData.SlotInfo(slot: $0, exists: false, stageId: 0, turn: 0, gold: 0, comment: "", timestamp: "") }
        ui.focusIdx = 3
        XCTAssertFalse(ui.isMenuConfirmation(.minimap))
        _ = ui.onActionDown(.minimap)                            // delete on an empty slot does nothing
        XCTAssertEqual(ui.overlay, .saveLoad)
        ui.saveSlots![3] = SaveData.SlotInfo(slot: 3, exists: true, stageId: 1, turn: 1, gold: 0, comment: "", timestamp: "")
        XCTAssertTrue(ui.isMenuConfirmation(.minimap))
        _ = ui.onActionDown(.minimap)
        XCTAssertEqual(ui.overlay, .yesNo)
        XCTAssertEqual(ui.focusIdx, 1)                           // "아니오" preselected
    }

    func testShopSellEntriesAndTabs() {
        let (e, ui) = make()
        let u = hero(0)
        u.bag[2] = 9
        e.units[0] = u
        e.bagItemIds[5] = 4
        e.bagItemCounts[5] = 2
        ui.openShop([1, 2, 3])
        XCTAssertEqual(ui.overlay, .shop)
        XCTAssertTrue(ui.isShopOverlayOpen)
        XCTAssertEqual(ui.getShopSellEntries(), [5, 1002])
        XCTAssertEqual(ui.sellEntryItem(1002), 9)
        XCTAssertEqual(ui.sellEntryItem(5), 4)
        _ = ui.onActionDown(.minimap)                            // MINIMAP toggles buy / sell
        XCTAssertTrue(ui.shopSellTab)
        _ = ui.onActionDown(.minimap)
        XCTAssertFalse(ui.shopSellTab)
        _ = ui.onActionDown(.down)
        XCTAssertEqual(ui.shopSelectedRow, 0)                    // no game data: list handling bails out
    }

    func testShopCancelAsksBeforeLeaving() {
        let (_, ui) = make()
        ui.openShop([1])
        XCTAssertTrue(ui.onActionDown(.cancel))
        XCTAssertEqual(ui.overlay, .yesNo)
        XCTAssertTrue(ui.onActionDown(.cancel))                  // B on the question returns to the shop
        XCTAssertEqual(ui.overlay, .shop)
    }

    func testShopBuyChecksGoldAndRoom() {
        let (e, ui) = make()
        let u = hero(0)
        e.units[0] = u
        e.gold = 50
        ui.buyShopItem(item(1, price: 100), [u])
        XCTAssertEqual(e.gold, 50)                               // not enough gold
        e.gold = 150
        ui.shopRecipientIdx = 0
        ui.buyShopItem(item(1, price: 100), [u])
        XCTAssertEqual(e.gold, 50)
        XCTAssertEqual(u.bag[0], 1)
        for i in 0..<4 { u.bag[i] = 7 }
        e.gold = 150
        ui.buyShopItem(item(2, price: 100), [u])
        XCTAssertEqual(e.gold, 150)                              // bag full: nothing charged
    }

    func testExpDistributionMath() {
        let (e, ui) = make()
        e.units[0] = hero(0, id: 1)
        e.units[1] = hero(1, id: 2)
        e.units[2] = hero(2, id: 3)
        ui.openExpDistribution(100)
        XCTAssertEqual(ui.expParty.count, 3)
        XCTAssertEqual(ui.expColumn, 2)
        ui.applyExpAction(0, 3)                                  // +10
        XCTAssertEqual(ui.expAlloc[0], 10)
        XCTAssertEqual(ui.expPoolRemain, 90)
        ui.applyExpAction(1, 4)                                  // ALL
        XCTAssertEqual(ui.expAlloc[1], 90)
        XCTAssertEqual(ui.expPoolRemain, 0)
        ui.applyExpAction(1, 0)                                  // -10
        XCTAssertEqual(ui.expAlloc[1], 80)
        ui.adjustExp(2, -10)                                     // cannot take what is not there
        XCTAssertEqual(ui.expAlloc[2], 0)
        ui.splitExpEvenly()
        XCTAssertEqual(ui.expAlloc, [34, 33, 33])                // remainder goes to the first
        XCTAssertEqual(ui.expPoolRemain, 0)
        XCTAssertEqual(ui.expColumn, 0)                          // last applyExpAction used column 0
        _ = ui.onActionDown(.left)
        XCTAssertEqual(ui.expColumn, 4)
        XCTAssertTrue(ui.isMenuConfirmation(.cancel))
    }

    func testPreviewLevel() {
        // Android v1.0.28 EXP distribution readout.
        XCTAssertEqual(CustomUi.previewLevel(16, 1518, 120), 17)
        XCTAssertEqual(CustomUi.previewLevel(16, 1518, 0), 16)
        XCTAssertEqual(CustomUi.previewLevel(1, 0, 99), 1)
        XCTAssertEqual(CustomUi.previewLevel(1, 0, 100), 2)
        XCTAssertEqual(CustomUi.previewLevel(1, 0, 350), 4)
        XCTAssertEqual(CustomUi.previewLevel(98, 9700, 100000), 99)
        XCTAssertEqual(CustomUi.previewLevel(16, 1518, -50), 16)
    }

    func testShopUnitListOpensPartyEquipSheetAndReturns() {
        // Android v1.0.29: X in the shop opens the party sheet on the equip tab; B/X returns to the shop.
        let (e, ui) = make()
        e.units[0] = hero(0, id: 1)
        let hidden = hero(1, id: 2); hidden.visible = false
        e.units[1] = hidden
        let obj = hero(2, id: 4); obj.team = 7
        e.units[2] = obj
        ui.openShop([1, 2, 3])
        ui.shopSellTab = true
        ui.shopSelectedRow = 2
        ui.scrollOffset = 3
        ui.shopQty = 5
        ui.shopRecipientIdx = 1
        XCTAssertTrue(ui.onActionDown(.unitList))
        XCTAssertEqual(ui.overlay, .unitSheet)
        XCTAssertTrue(ui.sheetFromShop)
        XCTAssertEqual(ui.sheetTab, 1)
        XCTAssertEqual(ui.sheetRow, 0)
        XCTAssertEqual(ui.sheetUnits.count, 2)                   // party only, hidden member included
        XCTAssertEqual(ui.sheetUnitIdx, 1)                       // shop recipient preselected
        XCTAssertTrue(ui.onActionDown(.cancel))
        XCTAssertEqual(ui.overlay, .shop)
        XCTAssertFalse(ui.sheetFromShop)
        XCTAssertEqual(ui.scrollOffset, 3)
        XCTAssertEqual(ui.shopSelectedRow, 2)
        XCTAssertTrue(ui.shopSellTab)
        XCTAssertEqual(ui.shopQty, 1)
        XCTAssertTrue(ui.onActionDown(.unitList))                // reopen, close with X this time
        XCTAssertEqual(ui.overlay, .unitSheet)
        XCTAssertTrue(ui.onActionDown(.unitList))
        XCTAssertEqual(ui.overlay, .shop)
        ui.openUnitSheet()                                       // non-shop entry still closes fully
        XCTAssertFalse(ui.sheetFromShop)
        XCTAssertTrue(ui.onActionDown(.cancel))
        XCTAssertEqual(ui.overlay, .none)
    }

    func testUnequippedGearAppearsInShopSellList() {
        let (e, ui) = make()
        let u = hero(0)
        u.equipWeapon = 9
        e.units[0] = u
        e.gold = 0
        ui.openShop([1])
        ui.shopSellTab = true
        XCTAssertFalse(ui.getShopSellEntries().contains(1000))   // equipped gear is not for sale
        _ = ui.onActionDown(.unitList)
        ui.activateSheetRow(u, 0)                                // unequip weapon
        XCTAssertEqual(u.equipWeapon, 0)
        XCTAssertEqual(u.bag[0], 9)
        XCTAssertEqual(ui.sheetRow, 4)
        _ = ui.onActionDown(.cancel)
        XCTAssertEqual(ui.overlay, .shop)
        XCTAssertTrue(ui.getShopSellEntries().contains(1000))    // now sellable
        ui.sellShopItem(1000, item(9, price: 100))
        XCTAssertEqual(u.bag[0], 0)
        XCTAssertEqual(e.gold, 50)
    }

    func testSettingsToggles() {
        let (e, ui) = make()
        ui.openSettings()
        XCTAssertEqual(ui.overlayItemCount(), 10)                // 6 fold-out groups (collapsed) + 4 plain rows
        let before = e.config.hapticStrength
        ui.toggleSetting(4)
        XCTAssertEqual(e.config.hapticStrength, (before + 1) % 4)
        // window style: original -> big -> big translucent -> original
        e.config.originalUi = true; e.config.translucentWindows = false
        ui.toggleSetting(5)
        XCTAssertFalse(e.config.originalUi); XCTAssertFalse(e.config.translucentWindows)
        ui.toggleSetting(5)
        XCTAssertTrue(e.config.translucentWindows)
        ui.toggleSetting(5)
        XCTAssertTrue(e.config.originalUi); XCTAssertFalse(e.config.translucentWindows)
        // indexes after the two special rows are shifted by 2
        let wipe = e.config.restartStageOnWipe
        let hud = e.config.hudCheatButton
        ui.toggleSetting(22)                                     // rows after the two special ones are shifted by 2
        XCTAssertEqual(e.config.hudCheatButton, !hud)
        ui.toggleSetting(24)
        XCTAssertEqual(e.config.restartStageOnWipe, !wipe)
        let crisp = e.config.crispPixels
        ui.toggleSetting(0)
        XCTAssertEqual(e.config.crispPixels, !crisp)
        e.config.gameSpeed = 3
        ui.toggleSetting(1)
        XCTAssertEqual(e.config.gameSpeed, 1)
        e.config.r2Speed = 2
        ui.toggleSetting(2)
        XCTAssertEqual(e.config.r2Speed, 3)
    }

    func testSettingsGroupsFoldOutAndRowsKeepWorking() {
        let (e, ui) = make()
        ui.openSettings()
        XCTAssertEqual(ui.overlayItemCount(), 10)
        // visible order: 조작 및 UI/화면, 음성 및 BGM, 연출 생략/투시, 상단 버튼, 컨트롤러, 배속/R2, 대사창, 전멸 후, 자동 공격
        XCTAssertEqual(ui.settingVisibleRows().first, .group(0))
        XCTAssertEqual(ui.settingVisibleRows()[1], .group(1))
        XCTAssertNil(ui.settingFlatIndex(1))                      // a group header is not a setting
        ui.activateSettingRow(1)                                  // unfold 음성 및 BGM, 효과음 (7 rows)
        XCTAssertEqual(ui.overlayItemCount(), 18)
        XCTAssertEqual(ui.settingFlatIndex(2), 12)                // 음성 대사 is the first member
        let voice = e.config.voiceMode
        ui.activateSettingRow(2)
        XCTAssertEqual(e.config.voiceMode, !voice)
        ui.activateSettingRow(1)                                  // fold again
        XCTAssertEqual(ui.overlayItemCount(), 10)
        ui.activateSettingRow(0)                                  // unfold 조작 및 UI, 화면: 화면 선명도 (flat 0) lives inside it
        XCTAssertEqual(ui.settingVisibleRows().last { if case .setting(0) = $0 { return true } else { return false } }, .setting(0))
        let crisp = e.config.crispPixels
        ui.activateSettingRow(4)                                  // 4th member = flat 0
        XCTAssertEqual(e.config.crispPixels, !crisp)
        for g in 0..<CustomUi.settingGroups.count { ui.settingsOpenGroups.insert(g) }
        XCTAssertEqual(ui.overlayItemCount(), 37)                 // all settings + 6 headers (incl. pad customizer row)
        XCTAssertEqual(Set(CustomUi.settingGroups.flatMap { $0.members }).count, 27)
    }

    func testSettingsRenderListsRows() {
        let (_, ui) = make()
        ui.openSettings()
        let c = CustomUiBattleTests.Canvas()
        ui.render(c, 0)
        XCTAssertTrue(c.texts.contains("환경 설정"))
        XCTAssertTrue(c.texts.contains("조작 및 UI, 화면"))
        XCTAssertFalse(c.texts.contains(where: { $0.hasPrefix("화면 선명도") }))     // folded into that group
        XCTAssertTrue(c.texts.contains("▼"))
        XCTAssertFalse(c.texts.contains(where: { $0.hasPrefix("UI 글자 크기") }))   // folded away until the group is opened
    }

    func testCheatMenuTogglesAndActions() {
        let (e, ui) = make()
        ui.toggleCheatMenu()
        XCTAssertEqual(ui.overlay, .cheatMenu)
        ui.executeCheat(0)
        XCTAssertTrue(e.cheats.godMode)
        ui.executeCheat(0)
        XCTAssertFalse(e.cheats.godMode)
        ui.executeCheat(3)
        XCTAssertTrue(e.cheats.expMultiplier5x)
        ui.executeCheat(9)
        XCTAssertEqual(ui.overlay, .stageSelect)
        ui.toggleCheatMenu()
        XCTAssertEqual(ui.overlay, .cheatMenu)
        ui.toggleCheatMenu()
        XCTAssertEqual(ui.overlay, .none)
    }

    func testControlModeToggleSaves() {
        let (e, ui) = make()
        e.config.virtualGamepadEnabled = true
        ui.setControlMode(false)
        XCTAssertFalse(e.config.virtualGamepadEnabled)
        ui.setControlMode(false)                                 // no-op
        XCTAssertFalse(e.config.virtualGamepadEnabled)
    }
}
