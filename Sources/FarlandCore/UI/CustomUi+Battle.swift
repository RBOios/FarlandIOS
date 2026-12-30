// CustomUi step 5b-2 (APK v1.0.75): battle HUD, action menu, magic / item pickers, attack forecast, hint banners,
// the "original UI" unit window, town HUD and the town spot menu, plus the input handling of the battle sub-menus.
//
// Verified against smali where jadx was unclear:
//  * `drawProportionalPortrait`: the aspect ratio is a FLOAT division (`int-to-float` + `div-float`); jadx printed
//    `width / height` as if it were an int division.
//  * Android v1.0.35 restored menu entry 5 "대기" (entry 6 is "스테이터스"), while move+facing and
//    in-place actions remain independent; in `battleActionEnabled` the entry-2 (magic) check really
//    is `status != STATUS_SILENCE` (silence is 6 since v1.0.57).
//  * `renderBattleSubUi` has two "Code duplicated" jadx warnings; they only concern the tail (hint banner) and the logic
//    is unchanged by the duplication.
//
// Not here (5b-3): unit sheet, shop, settings, system menu, save/load, minimap, exp distribution, cheat menu. The HUD
// buttons that open them still call the 5b-1 "not implemented yet" stubs.

import Foundation

extension CustomUi {
    // MARK: - helpers

    func getActiveBagSlots() -> [Int] {
        (0..<80).filter { eng.bagItemIds[$0] > 0 && eng.bagItemCounts[$0] > 0 }
    }

    /// Android v1.0.38: tighter reserves so 6 spells show at once (the 6th, e.g. Cheering, was hidden).
    func magicPickerVisibleRows() -> Int {
        let mh = min(Float(screenH) - dp(32), dp(600))
        let availH = max(dp(58), mh - dp(72) - dp(54) - dp(78))
        return max(1, Int(availH / dp(58)))
    }

    func itemPickerVisibleRows() -> Int {
        let mh = min(Float(screenH) - dp(32), dp(580))
        return max(1, Int((mh - dp(204)) / dp(58)))
    }

    func battleActionEnabled(_ unit: Unit?, _ index: Int) -> Bool {
        guard let unit = unit else { return false }
        switch index {
        // Android v1.0.35: "대기" is back, so "이동" is again only for an unspent, unplanned move;
        // ending the turn after moving (or in place) goes through entry 5.
        case 0: return unit.canMove && !eng.hasPlannedPlayerMove()
        case 1, 3: return unit.canAct
        case 2: return unit.canAct && unit.status != Unit.STATUS_SILENCE
        case 5: return unit.canMove || unit.canAct || eng.hasPlannedPlayerMove()
        default: return true
        }
    }

    /// Moves the action-menu focus to the next enabled entry (floorMod over 7 entries).
    func moveBattleActionFocus(_ delta: Int, _ unit: Unit?) {
        guard let unit = unit else { return }
        repeat {
            actionMenuIdx = (((actionMenuIdx + delta) % 7) + 7) % 7
        } while !battleActionEnabled(unit, actionMenuIdx)
    }

    func executeBattleAction(_ index: Int) {
        guard battleActionEnabled(eng.selectedUnit, index) else { return }
        eng.playWav("click", false)
        switch index {
        case 0:
            // Android v1.0.31: menu "이동" enters MOVE_SELECT as menu-opened (own tile = in-place
            // facing, cancel = back to this menu).
            eng.beginMoveSelectFromMenu()
        case 1: eng.beginAttackSelect()
        case 2: eng.beginMagicPick()
        case 3: eng.beginItemPick()
        case 4:
            if let u = eng.selectedUnit { openUnitSheetFor(u) }
            sheetTab = 1
        case 5: eng.waitSelectedUnit()
        case 6:
            if let u = eng.selectedUnit { openUnitSheetFor(u) }
            sheetTab = 0
        default: break
        }
    }

    private var unitName: (Unit) -> String {
        { [unowned self] u in self.eng.data.map { u.getDisplayName($0) } ?? "" }
    }

    // MARK: - input for the battle sub-menus (Java handleMenuAction, bottom part)

    /// Returns false when the action is not consumed (the engine then handles it, e.g. map cursor keys).
    func handleBattleSubAction(_ a: InputAction) -> Bool {
        switch eng.battleSub {
        case .actionMenu:
            if a == .up {
                moveBattleActionFocus(-1, eng.selectedUnit)
            } else if a == .down {
                moveBattleActionFocus(1, eng.selectedUnit)
            } else if a == .confirm {
                executeBattleAction(actionMenuIdx)
            } else if a == .cancel {
                eng.cancelBattleSub()
            }
            return true

        case .magicPick:
            guard let unit = eng.selectedUnit else { return false }
            let list = eng.data.map { unit.getKnownMagics($0) } ?? []
            let perPage = magicPickerVisibleRows()
            if (a == .up || a == .down) && !list.isEmpty {
                let direction = a == .up ? -1 : 1
                magicPickIdx = (((magicPickIdx + direction) % list.count) + list.count) % list.count
                clampScroll(magicPickIdx, list.count, perPage)
            } else if (a == .left || a == .right) && list.count > perPage {
                scrollOffset = a == .left
                    ? max(0, scrollOffset - perPage)
                    : min(max(0, list.count - perPage), scrollOffset + perPage)
                magicPickIdx = scrollOffset
            } else if a == .confirm && !list.isEmpty {
                if magicPickIdx >= 0 && magicPickIdx < list.count { eng.beginMagicTarget(list[magicPickIdx]) }
            } else if a == .cancel {
                eng.cancelBattleSub()
            }
            return true

        case .itemPick:
            let slots = getActiveBagSlots()
            let perPage = itemPickerVisibleRows()
            if (a == .up || a == .down) && !slots.isEmpty {
                let n = slots.count
                itemPickIdx = (((itemPickIdx + (a == .up ? -1 : 1)) % n) + n) % n
                clampScroll(itemPickIdx, slots.count, perPage)
            } else if (a == .left || a == .right) && slots.count > perPage {
                scrollOffset = a == .left
                    ? max(0, scrollOffset - perPage)
                    : min(max(0, slots.count - perPage), scrollOffset + perPage)
                itemPickIdx = scrollOffset
            } else if a == .confirm && !slots.isEmpty {
                if itemPickIdx >= 0 && itemPickIdx < slots.count { eng.beginItemTarget(slots[itemPickIdx]) }
            } else if a == .cancel {
                eng.cancelBattleSub()
            }
            return true

        default:
            return false
        }
    }

    /// Java isMenuConfirmation, overlay == NONE inside a player battle turn.
    func battleMenuConfirmation() -> Bool {
        switch eng.battleSub {
        case .actionMenu:
            return battleActionEnabled(eng.selectedUnit, actionMenuIdx)
        case .magicPick:
            guard let unit = eng.selectedUnit, let gd = eng.data else { return false }
            return !unit.getKnownMagics(gd).isEmpty
        case .itemPick:
            return !getActiveBagSlots().isEmpty
        default:
            return false
        }
    }

    // MARK: - town

    func renderTownHud(_ c: UiCanvas) {
        let timeIdx = max(0, min(2, eng.townTimeOfDay))
        let text = "아트랏트 마을 [\(["낮", "저녁", "밤"][timeIdx])]  |  \(eng.gold) G"
        drawRpgWindow(c, dp(12), dp(10), c.measureText(text, sp(21), true) + dp(38), dp(48), -569502167, UiPal.goldBright)
        c.drawText(text, dp(31), dp(41), sp(21), argb(UiPal.goldBright), true, 0)

        let by = isPortrait ? dp(64) : dp(10)
        // Portrait: five buttons share the width so none runs off the left edge.
        let fit = min(1, (Float(screenW) - dp(20)) / dp(98 + 94 + 120 + 126 + 126 + 30))
        let bh = dp(46)
        let f = fit < 1
        var rx = Float(screenW) - dp(10)
        rx -= dp(104) * fit; drawPillButton(c, rx, by, dp(98) * fit, bh, "메뉴", false, { [unowned self] in self.openSystemMenu() }, f)
        rx -= dp(100) * fit; drawPillButton(c, rx, by, dp(94) * fit, bh, "치트", false, { [unowned self] in self.toggleCheatMenu() }, f)
        rx -= dp(126) * fit; drawPillButton(c, rx, by, dp(120) * fit, bh, "파티정보", false, { [unowned self] in self.openUnitSheet() }, f)
        rx -= dp(132) * fit; drawPillButton(c, rx, by, dp(126) * fit, bh, "장소 목록", true, { [unowned self] in self.openTownMenu() }, f)
        // FT2.EXE town menu "갈 수 있는 장소 표시".
        rx -= dp(132) * fit
        drawPillButton(c, rx, by, dp(126) * fit, bh, "장소 표시", eng.config.townShowPlaces, { [unowned self] in
            self.eng.config.townShowPlaces.toggle()
            self.eng.config.save(self.eng.platform)
        }, f)

        if eng.isTownSpotAvailable(eng.townHoverSpot) && eng.townOverlayBmps[timeIdx][0] == nil {
            let name = GameData.FT2_TOWN_SPOTS[eng.townHoverSpot].koreanName
            let w = c.measureText(name, sp(24), true) + dp(54)
            drawRpgWindow(c, (Float(screenW) - w) / 2, Float(screenH) - dp(68), w, dp(52), UiPal.winHdr, UiPal.goldBright)
            c.drawText(name, Float(screenW) / 2, Float(screenH) - dp(34), sp(24), argb(UiPal.goldBright), true, 1)
        }
    }

    func renderTownMenu(_ c: UiCanvas) {
        let spots = GameData.FT2_TOWN_SPOTS
        let mw = modalWidth(580, 36)
        let mh = min(Float(screenH) - dp(32), dp(660))
        let x = (Float(screenW) - mw) / 2
        let y = (Float(screenH) - mh) / 2
        drawModalFrame(c, x, y, mw, mh, "이동할 장소")
        let rowH = dp(58)
        let perPage = max(1, Int((mh - dp(132)) / rowH))
        clampScroll(townMenuSpots.count, perPage)
        var i = 0
        while i < perPage && scrollOffset + i < townMenuSpots.count {
            let idx = scrollOffset + i
            let spot = townMenuSpots[idx]
            let rx = dp(18) + x
            let ry = dp(76) + y + Float(i) * rowH
            let rw = mw - dp(36)
            let rh = rowH - dp(8)
            let focused = focusIdx == idx
            c.fillRoundRect(rx, ry, rw, rh, dp(8), argb(focused ? -14398603 : -15456447))
            if focused {
                c.fillRoundRect(rx + dp(8), ry + dp(12), dp(3), rh - dp(24), dp(2), argb(UiPal.goldBright))
            }
            c.drawText(spots[spot].koreanName, rx + dp(23), ry + 0.66 * rh, sp(23),
                       argb(focused ? -1 : UiPal.ivory), false, 0)
            hitBoxes.append(HitBox(rx, ry, rw, rh, "town_\(spot)", { [unowned self] in self.eng.triggerTownSpot(spot) }))
            i += 1
        }
        drawScrollFooter(c, x, (y + mh) - dp(50), mw, townMenuSpots.count, perPage)
    }

    // MARK: - portrait / "original UI" unit window

    /// Returns the width actually used (the aspect ratio is a float division, see the file header).
    @discardableResult
    func drawProportionalPortrait(_ c: UiCanvas, _ bmp: BmpImage, _ x: Float, _ y: Float, _ h: Float) -> Float {
        let w = h * (bmp.height > 0 ? Float(bmp.width) / Float(bmp.height) : 1.3636)
        c.fillGradientRoundRect(x, y, w, h, dp(5), argb(-15055218), argb(-16114366))
        c.drawBitmap(bmp.argb, bmp.width, bmp.height, JavaMath.round(x), JavaMath.round(y), JavaMath.round(w), JavaMath.round(h))
        c.strokeRoundRect(x - 1, y - 1, w + 2, h + 2, dp(5), 3.2, argb(UiPal.goldShadow))
        c.strokeRoundRect(x, y, w, h, dp(4), 2.2, argb(UiPal.goldBright))
        c.strokeRoundRect(x + 2.5, y + 2.5, w - 5, h - 5, dp(3), 1, argb(UiPal.goldInner))
        let r = dp(2.4)
        c.fillCircle(x + dp(3), y + dp(3), r, argb(UiPal.goldBright))
        let right = x + w
        c.fillCircle(right - dp(3), y + dp(3), r, argb(UiPal.goldBright))
        let bottom = y + h
        c.fillCircle(x + dp(3), bottom - dp(3), r, argb(UiPal.goldBright))
        c.fillCircle(right - dp(3), bottom - dp(3), r, argb(UiPal.goldBright))
        return w
    }

    /// Unit shown on the remaster info card (v1.0.33: the original-style unit window was unified into this card).
    /// The cursor unit wins; with no unit under the cursor the selected unit is shown, as the old window did.
    /// An object under the cursor returns nil so its own card (name / gold) is shown instead.
    func unitCardUnit() -> Unit? {
        guard eng.state == .battlePlayer, overlay == .none, eng.currentMap != nil else { return nil }
        var unit = eng.findUnitAt(eng.cursorX, eng.cursorY)
        if let selected = eng.selectedUnit, let preview = eng.getPlayerMovePreview(selected),
           preview.x == eng.cursorX, preview.y == eng.cursorY {
            unit = selected
        }
        if let unit = unit {
            guard unit.isActive(), unit.team != 7 else { return nil }
            return unit
        }
        guard let selected = eng.selectedUnit, selected.isActive(), selected.team != 7 else { return nil }
        return selected
    }

    // MARK: - battle HUD

    func renderBattleHud(_ c: UiCanvas) {
        let portrait = isPortrait
        let sw = Float(screenW)
        let title = eng.data.map { $0.getStageTitle(eng.currentStage) } ?? "Stage \(eng.currentStage)"
        let text = "\(title)  |  턴 \(eng.currentTurn)  |  \(eng.gold) G"
        let boxW = min(portrait ? sw - dp(176) : sw * 0.37, c.measureText(text, sp(19), true) + dp(30))
        drawRpgWindow(c, dp(12), dp(10), boxW, dp(46), -603056599, UiPal.goldBright)
        c.drawText(text, dp(27), dp(40), portrait ? fitTextSize(c, text, sp(19), boxW - dp(30), true) : sp(19),
                   argb(UiPal.goldBright), true, 0)

        let buttonY = portrait ? dp(64) : dp(10)
        var right = sw - dp(10)
        let cfg = eng.config
        if cfg.hudMenuButton {
            right -= dp(88)
            drawPillButton(c, right, buttonY, dp(82), dp(46), "메뉴", false, { [unowned self] in self.openSystemMenu() })
        }
        if cfg.hudCheatButton {
            right -= dp(86)
            drawPillButton(c, right, buttonY, dp(80), dp(46), "치트", eng.cheats.godMode || eng.cheats.oneHitKill,
                           { [unowned self] in self.toggleCheatMenu() })
        }
        if cfg.hudSaveButton {
            right -= dp(88)
            drawPillButton(c, right, buttonY, dp(82), dp(46), "저장", false, { [unowned self] in self.openSaveLoad(true) })
        }
        if cfg.hudMapButton {
            right -= dp(88)
            drawPillButton(c, right, buttonY, dp(82), dp(46), "지도", false, { [unowned self] in self.openMinimap() })
        }
        if cfg.hudUnitButton {
            right -= dp(88)
            drawPillButton(c, right, buttonY, dp(82), dp(46), "유닛", false, { [unowned self] in self.openUnitSheet() })
        }

        let unacted = eng.countUnactedAllies()
        if eng.state == .battlePlayer {
            let endY: Float
            var endRight = right
            if portrait {
                endY = dp(10)
                endRight = sw - dp(4)
            } else {
                endY = buttonY
            }
            if unacted > 0 {
                let label = "▶ 미행동(\(unacted))"
                let w = max(dp(136), c.measureText(label, sp(18), true) + dp(26))
                drawPillButton(c, endRight - (dp(6) + w), endY, w, dp(46), label, true,
                               { [unowned self] in _ = self.eng.focusNextUnactedAlly() })
            } else {
                let label = "턴 종료 ✓"
                let w = max(dp(118), c.measureText(label, sp(18), true) + dp(26))
                drawPillButton(c, endRight - (dp(6) + w), endY, w, dp(46), label, true,
                               { [unowned self] in self.confirmEndTurn() })
            }
        }

        // Info card for the tile under the cursor (v1.0.33: unified unit window; selected unit as fallback).
        guard let map = eng.currentMap, map.inBounds(eng.cursorX, eng.cursorY) else { return }
        let hovered = unitCardUnit() ?? eng.findAnyUnitOrObjectAt(eng.cursorX, eng.cursorY)
        let tile = map.getTile(eng.cursorX, eng.cursorY)
        let padLayout = eng.isVirtualPadModeActive() && !portrait
        let preferredX: Float = padLayout ? (dp(210) * max(0.85, cfg.padScale)) + dp(18) : dp(16)
        let isObject = hovered?.team == 7
        let isUnit = hovered != nil && !isObject
        // Android v1.0.47: an enemy under the cursor grows the card with a range legend.
        let danger = isUnit && (hovered?.isEnemy() ?? false) && eng.hoveredEnemyRange() != nil
        let cardW = dp(isUnit ? 450 : 350)
        let cardH = isUnit ? dp(danger ? 171 : 136) : dp(62)
        let limited = min((sw - cardW) - dp(16), preferredX)
        let cardX: Float = (padLayout && limited + cardW > sw - (dp(220) * cfg.padScale)) ? (sw - cardW) / 2 : limited
        let cardY = (Float(screenH) - cardH) - dp(14)
        drawRpgWindow(c, cardX, cardY, cardW, cardH, -368175575, UiPal.goldBright)

        if isObject, let gd = eng.data, let obj = hovered {
            var name = obj.getDisplayName(gd)
            if obj.bag[1] > 0 { name += "   \(obj.bag[1]) G" }
            c.drawText(name, cardX + dp(20), cardY + dp(39), sp(22), argb(UiPal.goldBright), true, 0)
        } else if !isUnit || eng.data == nil {
            if let t = tile {
                let terrain = (t.terrain < 0 || t.terrain >= GameData.TERRAIN_NAMES.count) ? "지형" : GameData.TERRAIN_NAMES[t.terrain]
                c.drawText("(\(eng.cursorX), \(eng.cursorY)) \(terrain)  고도:\(t.height)",
                           cardX + dp(20), cardY + dp(39), sp(21), argb(UiPal.ivory), true, 0)
            }
        } else if let u = hovered, let gd = eng.data {
            // Android v1.0.31 unified card: named units (unitId 1..<30, except the generic
            // placeholder id) show their face portrait — enemies/NPCs included; everyone else
            // (monsters) shows the STAND map sprite in the same framed slot.
            let genericId = eng.isFt2() ? 8 : 10
            let face: BmpImage? = (u.unitId >= 1 && u.unitId < 30 && u.unitId != genericId)
                ? eng.getFaceCached(u.unitId) : nil
            var textX = cardX + dp(16)
            if let face = face {
                textX = cardX + dp(12) + drawProportionalPortrait(c, face, cardX + dp(12), cardY + dp(12), dp(112)) + dp(18)
            } else if let apd = eng.getSpriteForUnitPose(u, "STAND") {
                let key = ObjectIdentifier(apd)
                let buf: [UInt32]
                if let hit = unitWindowSprites[key] {
                    buf = hit.buf
                } else {
                    var fresh = [UInt32](repeating: 0, count: 96 * 100)
                    apd.drawAnimAtTime(&fresh, dstW: 96, dstH: 100, x: 48, y: 92,
                                       anim: apd.findAnim("STAND", 0), timeMs: 0, loop: false,
                                       flip: false, alpha: 255)
                    unitWindowSprites[key] = (apd, fresh)
                    buf = fresh
                }
                let pH = dp(112)
                let pW = pH * 0.96
                c.fillRoundRect(cardX + dp(12), cardY + dp(12), pW, pH, dp(8), 0x8814_2038)
                c.strokeRoundRect(cardX + dp(12), cardY + dp(12), pW, pH, dp(8), 1.5, argb(UiPal.goldBright))
                c.drawBitmap(buf, 96, 100, JavaMath.round(cardX + dp(12)), JavaMath.round(cardY + dp(12)),
                             JavaMath.round(pW), JavaMath.round(pH))
                textX = cardX + dp(12) + pW + dp(18)
            }
            let nameColor: Int32 = u.isPlayerControlled() ? -8732161 : (u.isEnemy() ? -30070 : UiPal.goldBright)
            var line = "\(u.getDisplayName(gd))  Lv.\(u.level)"
            if u.status != 0 { line += " [\(u.getStatusText())]" }
            c.drawText(line, textX, cardY + dp(35),
                       fitTextSize(c, line, sp(22), (cardX + cardW) - textX - dp(16), true),
                       argb(nameColor), true, 0)
            let gaugeW = ((cardX + cardW) - textX) - dp(16)
            drawGauge(c, textX, cardY + dp(49), gaugeW, dp(31), u.curHp, u.maxHp, UiPal.hpGreen, "HP \(u.curHp) / \(u.maxHp)")
            drawGauge(c, textX, cardY + dp(88), gaugeW, dp(31), u.curMp, max(1, u.maxMp), UiPal.mpBlue, "MP \(u.curMp) / \(u.maxMp)")
            if danger {
                let row = cardY + dp(148)
                c.fillRoundRect(cardX + dp(17), row - dp(12), dp(17), dp(17), dp(4), 0xFF39_9FFF)
                c.drawText("이동", cardX + dp(43), row + dp(3), sp(19), 0xFF9B_DFFF, true, 0)
                c.fillRoundRect(cardX + dp(123), row - dp(12), dp(17), dp(17), dp(4), 0xFFFF_565D)
                c.drawText("기본 공격 (이동 후 포함)", cardX + dp(149), row + dp(3),
                           fitTextSize(c, "기본 공격 (이동 후 포함)", sp(19), cardW - dp(165), true),
                           0xFFFF_B3A5, true, 0)
            }
        }
        if eng.cheats.showMapDebug, let t = tile {
            c.drawText("DBG (\(eng.cursorX),\(eng.cursorY)) h=\(t.height) bA=\(t.blockA) bB=\(t.blockB) ter=\(t.terrain) map=\(map.mapId) st=\(eng.currentStage)",
                       dp(16), dp(78), sp(16), argb(-8323152), true, 0)
        }
    }

    // MARK: - battle sub-menus (action menu, magic / item pickers, forecast, hints)

    func renderBattleSubUi(_ c: UiCanvas) {
        guard eng.state == .battlePlayer else { return }
        let sw = Float(screenW)
        let sh = Float(screenH)
        let portrait = isPortrait
        let padRight: Float = (!eng.isVirtualPadModeActive() || portrait) ? dp(20) : dp(160) * max(0.85, eng.config.padScale)

        // action menu
        if eng.battleSub == .actionMenu, let unit = eng.selectedUnit {
            let labels = ["이동", "공격", "마법", "도구", "장비", "대기", "스테이터스"]
            let w = dp(276)
            let top = portrait ? dp(124) : dp(72)
            let rowH = portrait ? min(dp(56), ((sh - top) - dp(74)) / Float(labels.count)) : dp(56)
            let h = (Float(labels.count) * rowH) + dp(66)
            let x = max(dp(16), (sw - w) - padRight)
            drawRpgWindow(c, x, top, w, h, -267446226, UiPal.goldBright)
            c.fillRoundRect(x + 4, top + 4, w - 8, dp(48), dp(8), argb(UiPal.winHdr))
            c.drawText(unitName(unit), x + w / 2, top + dp(36), sp(23), argb(UiPal.goldBright), true, 1)
            for i in labels.indices {
                let enabled = battleActionEnabled(unit, i)
                var onTap: (() -> Void)? = nil
                if enabled {
                    onTap = { [unowned self] in
                        self.actionMenuIdx = i
                        self.executeBattleAction(i)
                    }
                }
                drawMenuRow(c, x + dp(12), top + dp(58) + Float(i) * rowH, w - dp(24), rowH - dp(6),
                            enabled ? labels[i] : labels[i] + " (불가)", enabled && actionMenuIdx == i, onTap)
            }
        }

        // magic picker
        if eng.battleSub == .magicPick, let unit = eng.selectedUnit, let gd = eng.data {
            let list = unit.getKnownMagics(gd)
            let mw = modalWidth(720, 32)   // Android v1.0.38: keep clear of the virtual pad
            let mh = min(sh - dp(32), dp(600))
            let x = (sw - mw) / 2
            let y = (sh - mh) / 2
            drawModalFrame(c, x, y, mw, mh, "마법 선택 (\(list.count)개 · MP \(unit.curMp) / \(unit.maxMp))",
                           closeAction: { [unowned self] in self.eng.cancelBattleSub() })
            if list.isEmpty {
                c.drawText("사용 가능한 마법이 없습니다.", x + mw / 2, y + mh / 2, sp(24), argb(UiPal.muted), false, 1)
            } else {
                let rowH = dp(58)
                let descH = dp(78)
                let listTop = y + dp(72)
                let perPage = magicPickerVisibleRows()
                magicListLeft = x + dp(14)
                magicListRight = x + mw - dp(14)
                magicListTop = listTop
                magicListBottom = listTop + Float(perPage) * rowH
                magicPickIdx = max(0, min(magicPickIdx, list.count - 1))
                clampScroll(magicPickIdx, list.count, perPage)
                var i = 0
                while i < perPage && scrollOffset + i < list.count {
                    let idx = scrollOffset + i
                    let magic = list[idx]
                    let usable = eng.cheats.godMode || unit.curMp >= magic.actualMpCost()
                    let range: String
                    if magic.isSelfChargeSkill() {
                        range = "자신 [기합]"
                    } else if magic.aoeType == 4 {
                        range = "맵 전체"
                    } else {
                        range = "\(magic.minRange)~\(max(magic.minRange, magic.maxRange))" + (magic.isAoeFor(unit) ? " [범위]" : "")
                    }
                    var onTap: (() -> Void)? = nil
                    if usable {
                        onTap = { [unowned self] in
                            self.magicPickIdx = idx
                            self.eng.beginMagicTarget(magic)
                        }
                    }
                    drawMenuRow(c, x + dp(18), listTop + Float(i) * rowH, mw - dp(36), rowH - dp(5),
                                "\(magic.name)   MP:\(magic.actualMpCost())  사거리:\(range)", magicPickIdx == idx, onTap)
                    i += 1
                }
                if magicPickIdx >= 0 && magicPickIdx < list.count {
                    // Android v1.0.53: full description wrapped strictly inside the reserved footer height.
                    let footerReserve: Float = list.count > perPage ? dp(54) : dp(12)
                    let descTop = y + mh - footerReserve - descH
                    drawWrappedText(c, list[magicPickIdx].desc, x + dp(22), descTop + sp(20),
                                    mw - dp(44), descH - sp(20) - dp(6), sp(19), UiPal.goldBright)
                }
                drawScrollFooter(c, x, (y + mh) - dp(48), mw, list.count, perPage,
                                 { [unowned self] in self.magicPickIdx = $0 })
            }
        }

        // item picker
        if eng.battleSub == .itemPick, let gd = eng.data {
            let slots = getActiveBagSlots()
            let mw = min(sw - dp(32), dp(660))
            let mh = min(sh - dp(32), dp(580))
            let x = (sw - mw) / 2
            let y = (sh - mh) / 2
            drawModalFrame(c, x, y, mw, mh, "소모품 도구 선택", closeAction: { [unowned self] in self.eng.cancelBattleSub() })
            if slots.isEmpty {
                c.drawText("보유 중인 소비 도구가 없습니다.", x + mw / 2, y + mh / 2, sp(24), argb(UiPal.muted), false, 1)
            } else {
                let rowH = dp(58)
                let perPage = itemPickerVisibleRows()
                itemPickIdx = max(0, min(itemPickIdx, slots.count - 1))
                clampScroll(itemPickIdx, slots.count, perPage)
                var i = 0
                while i < perPage && scrollOffset + i < slots.count {
                    let idx = scrollOffset + i
                    let slot = slots[idx]
                    let item = gd.getItem(eng.bagItemIds[slot])
                    drawMenuRow(c, x + dp(18), y + dp(76) + Float(i) * rowH, mw - dp(36), rowH - dp(6),
                                (item?.name ?? "도구") + "  x\(eng.bagItemCounts[slot])", itemPickIdx == idx,
                                { [unowned self] in
                                    self.itemPickIdx = idx
                                    self.eng.beginItemTarget(slot)
                                })
                    i += 1
                }
                if let item = gd.getItem(eng.bagItemIds[slots[max(0, itemPickIdx)]]) {
                    // Android v1.0.53: bordered description box; long text shrinks/clips inside it.
                    let boxY = y + mh - dp(124)
                    let boxH = dp(70)
                    drawSimpleBox(c, x + dp(14), boxY, mw - dp(28), boxH, i32(0xDD0A1222), UiPal.rowBorder)
                    let desc = item.desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "(설명 없음)" : item.desc
                    drawWrappedText(c, desc, x + dp(24), boxY + sp(22), mw - dp(48),
                                    boxH - sp(22) - dp(6), sp(19), UiPal.ivory)
                }
                drawScrollFooter(c, x, (y + mh) - dp(48), mw, slots.count, perPage,
                                 { [unowned self] in self.itemPickIdx = $0 })
            }
        }

        // Attack forecast (Android v1.0.36: also while hovering a directly attackable enemy in
        // MOVE_SELECT, before the unit has moved).
        if (eng.battleSub == .attackSelect || eng.battleSub == .moveSelect),
           let forecast = eng.activeForecast, let target = eng.forecastTarget {
            let w = min(dp(390), max(dp(240), sw - dp(32)))
            let h = dp(224)
            let x = max(dp(16), min(sw - w - dp(16), (sw - w) - padRight))
            let y = portrait ? dp(124) : dp(72)
            drawRpgWindow(c, x, y, w, h, -199748826, UiPal.goldBright)
            c.drawText("전투 예측 — " + unitName(target), dp(18) + x, y + dp(38), sp(22), argb(UiPal.goldBright), true, 0)
            c.drawText("예상 피해: \(forecast.predictedDamage) (\(forecast.facingLabel ?? "null"))",
                       dp(18) + x, y + dp(80), sp(25), argb(-30080), true, 0)
            c.drawText("명중 \(forecast.hitPercent)%  |  크리티컬 \(forecast.critPercent)%",
                       dp(18) + x, y + dp(118), sp(20), argb(UiPal.ivory), false, 0)
            let elem = forecast.elemModPercent
            c.drawText(elem == 0 ? "속성 보정: 없음" : "속성 보정: " + (elem > 0 ? "+" : "") + "\(elem)%",
                       dp(18) + x, y + dp(154), sp(20), argb(elem >= 0 ? UiPal.hpGreen : -21615), false, 0)
            let remaining = max(0, target.curHp - forecast.predictedDamage)
            c.drawText(remaining <= 0 ? "★ 일격 처치 가능! (HP → 0)" : "적 예상 잔여 HP: \(remaining) / \(target.maxHp)",
                       dp(18) + x, y + dp(192), sp(21), argb(remaining <= 0 ? -10929 : UiPal.hpGreen), true, 0)
        }


        // Magic / heal forecast (Android v1.0.36), including the compact multi-target summary card.
        if eng.battleSub == .magicTarget, let mf = eng.activeMagicForecast {
            let w = min(dp(400), max(dp(240), sw - dp(32)))
            let x = max(dp(16), min(sw - w - dp(16), (sw - w) - padRight))
            let y = portrait ? dp(124) : dp(72)
            let textW = w - dp(36)
            if mf.isSelfCharge {
                drawRpgWindow(c, x, y, w, dp(112), -200008402, UiPal.goldBright)
                let title = "마법 예측 — " + mf.magic.name
                c.drawText(title, x + dp(18), y + dp(38),
                           fitTextSize(c, title, sp(22), textW, true), argb(UiPal.goldBright), true, 0)
                c.drawText(mf.summaryNote, x + dp(18), y + dp(82),
                           fitTextSize(c, mf.summaryNote, sp(20), textW, true), argb(UiPal.hpGreen), true, 0)
            } else if mf.entries.count == 1, let e = mf.entries.first {
                let tName = unitName(e.target)
                if mf.isHeal {
                    drawRpgWindow(c, x, y, w, dp(164), -200137694, UiPal.hpGreen)
                    let title = "회복 예측 — " + tName
                    c.drawText(title, x + dp(18), y + dp(38),
                               fitTextSize(c, title, sp(22), textW, true), argb(UiPal.goldBright), true, 0)
                    let main = e.amount > 0 ? "예상 회복: +\(e.amount) HP" : e.effectNote
                    c.drawText(main, x + dp(18), y + dp(82),
                               fitTextSize(c, main, sp(24), textW, true),
                               argb(e.amount > 0 ? UiPal.hpGreen : UiPal.muted), true, 0)
                    let afterHp = min(e.target.maxHp, e.target.curHp + e.amount)
                    var after = "회복 후 HP: \(afterHp) / \(e.target.maxHp)"
                    if !mf.summaryNote.isEmpty { after += " · " + mf.summaryNote }
                    c.drawText(after, x + dp(18), y + dp(126),
                               fitTextSize(c, after, sp(21), textW, false), argb(UiPal.ivory), false, 0)
                } else if mf.isSupport {
                    drawRpgWindow(c, x, y, w, dp(118), -200008402, UiPal.goldBright)
                    let title = "마법 예측 — " + tName
                    c.drawText(title, x + dp(18), y + dp(38),
                               fitTextSize(c, title, sp(22), textW, true), argb(UiPal.goldBright), true, 0)
                    let effect = "효과: " + e.effectNote
                    c.drawText(effect, x + dp(18), y + dp(84),
                               fitTextSize(c, effect, sp(22), textW, true), argb(UiPal.hpGreen), true, 0)
                } else {
                    drawRpgWindow(c, x, y, w, dp(194), -199748826, UiPal.goldBright)
                    let title = "마법 예측 — " + tName
                    c.drawText(title, x + dp(18), y + dp(38),
                               fitTextSize(c, title, sp(22), textW, true), argb(UiPal.goldBright), true, 0)
                    let main = "예상 피해: \(e.amount) (\(mf.magic.name))"
                    c.drawText(main, x + dp(18), y + dp(80),
                               fitTextSize(c, main, sp(24), textW, true), argb(-30080), true, 0)
                    let elem = e.elemModPercent == 0 ? "속성 보정: 없음"
                        : "속성 보정: " + (e.elemModPercent > 0 ? "+" : "") + "\(e.elemModPercent)%"
                    c.drawText(elem, x + dp(18), y + dp(118), sp(20),
                               argb(e.elemModPercent >= 0 ? UiPal.hpGreen : -21615), false, 0)
                    let remHp = max(0, e.target.curHp - e.amount)
                    let hpLine = e.killed ? "★ 일격 처치 가능! (HP → 0)"
                        : "예상 잔여 HP: \(remHp) / \(e.target.maxHp)"
                    c.drawText(hpLine, x + dp(18), y + dp(158),
                               fitTextSize(c, hpLine, sp(21), textW, true),
                               argb(e.killed ? -10929 : UiPal.hpGreen), true, 0)
                }
            } else if !mf.entries.isEmpty {
                let previewCount = min(3, mf.entries.count)
                let hasMore = mf.entries.count > previewCount
                let h = dp(Float(104 + previewCount * 30 + (hasMore ? 26 : 0)))
                drawRpgWindow(c, x, y, w, h, mf.isHeal ? -200137694 : -199748826,
                              mf.isHeal ? UiPal.hpGreen : UiPal.goldBright)
                let header = (mf.isHeal ? "범위 회복 예측 — 대상 " : "범위 마법 예측 — 대상 ")
                    + "\(mf.entries.count)명"
                c.drawText(header, x + dp(18), y + dp(36),
                           fitTextSize(c, header, sp(21), textW, true), argb(UiPal.goldBright), true, 0)
                let summary: String
                let summaryColor: Int32
                if mf.isHeal {
                    summary = mf.maxAmount <= 0 ? "회복 대상 모두 최대 HP"
                        : (mf.minAmount == mf.maxAmount ? "예상 회복: +\(mf.maxAmount) HP"
                           : "예상 회복: +\(mf.minAmount) ~ +\(mf.maxAmount) HP")
                    summaryColor = mf.maxAmount > 0 ? UiPal.hpGreen : UiPal.muted
                } else if mf.isSupport {
                    summary = "효과: " + mf.summaryNote
                    summaryColor = UiPal.hpGreen
                } else {
                    let range = mf.minAmount == mf.maxAmount ? "\(mf.maxAmount)"
                        : "\(mf.minAmount)~\(mf.maxAmount)"
                    summary = "예상 피해: " + range + (mf.killCount > 0 ? "  (처치 \(mf.killCount)명)" : "")
                    summaryColor = mf.killCount > 0 ? -10929 : -30080
                }
                let summaryLine = mf.summaryNote == "시전자 희생" ? summary + " · 시전자 희생" : summary
                c.drawText(summaryLine, x + dp(18), y + dp(74),
                           fitTextSize(c, summaryLine, sp(21), textW, true), argb(summaryColor), true, 0)
                for i in 0..<previewCount {
                    let e = mf.entries[i]
                    let nm = CustomUi.truncate(unitName(e.target), 8)
                    let line: String
                    let lineColor: Int32
                    if mf.isHeal {
                        let afterHp = min(e.target.maxHp, e.target.curHp + e.amount)
                        line = "• " + nm + ": " + (e.amount > 0
                            ? "+\(e.amount) → \(afterHp)/\(e.target.maxHp)" : "최대 HP")
                        lineColor = e.amount > 0 ? UiPal.hpGreen : UiPal.muted
                    } else if mf.isSupport {
                        line = "• " + nm + ": " + e.effectNote
                        lineColor = UiPal.ivory
                    } else {
                        let rem = max(0, e.target.curHp - e.amount)
                        line = "• " + nm + ": -\(e.amount)"
                            + (e.killed ? " (처치!)" : " → \(rem)/\(e.target.maxHp)")
                        lineColor = e.killed ? -10929 : UiPal.ivory
                    }
                    c.drawText(line, x + dp(18), y + dp(Float(108 + i * 30)),
                               fitTextSize(c, line, sp(18), textW, false), argb(lineColor), false, 0)
                }
                if hasMore {
                    c.drawText("외 \(mf.entries.count - previewCount)명", x + dp(18),
                               y + dp(Float(108 + previewCount * 30)), sp(17), argb(UiPal.muted), false, 0)
                }
            }
        }

        // Hint line for the current targeting mode (Android v1.0.31 wording: blue = move,
        // red = attack now, own tile = menu or in-place facing depending on how MOVE_SELECT opened).
        var hint: String?
        switch eng.battleSub {
        case .moveSelect:
            let hasDirectAttack = !(eng.actionHighlightTiles?.isEmpty ?? true)
            if eng.moveOpenedFromMenu || !(eng.selectedUnit?.canAct ?? true) {
                hint = "이동(파랑) · 제자리 탭: 방향 지정 (B 취소)"
            } else if hasDirectAttack {
                hint = "이동(파랑) · 바로 공격(빨강) · 제자리: 메뉴"
            } else {
                hint = "이동할 파란 타일 선택 · 제자리 탭: 메뉴 (B 취소)"
            }
        case .attackSelect:
            hint = eng.hasPlannedPlayerMove() ? "공격할 빨간 적 선택 · 자신 탭: 방향 지정 후 이동 (B 취소)" : "공격할 적을 선택하세요 (B 취소)"
        case .magicTarget:
            hint = eng.selectedMagic.map { "[\($0.name)] 대상 선택 (B 취소)" }
        case .itemTarget:
            hint = "도구를 사용할 아군 선택 (B 취소)"
        case .waitDir:
            if eng.waitDirAfterMove {
                hint = "방향 지정 (확인: 이동 완료 · B: 마법·도구·대기 메뉴)"
            } else if eng.waitDirInPlaceMove {
                hint = "제자리 방향 지정 (확인: 완료 · B: 취소)"
            } else if eng.waitDirAfterAction || !(eng.selectedUnit?.canAct ?? false) {
                hint = "바라볼 방향 선택 (화살표 선택 · 확인)"
            } else {
                hint = "바라볼 방향 선택 (확인: 완료 · B: 메뉴)"
            }
        default:
            hint = nil
        }

        if hint != nil && eng.config.originalUi && !portrait {
            let ft2 = eng.isFt2()
            let planned = eng.hasPlannedPlayerMove()
            var original: String?
            switch eng.battleSub {
            case .moveSelect:
                // Android v1.0.31: with a directly-attackable enemy highlighted, the original
                // prompt names both choices ("이동할 곳또는공격할 상대…").
                let directAttack = !(eng.actionHighlightTiles?.isEmpty ?? true)
                if ft2 {
                    original = directAttack ? "이동할 곳또는공격할 상대(을)를 클릭해 주십시오." : "이동할 곳(을)를 클릭해 주십시오."
                } else {
                    original = directAttack ? "이동지또는공격하는 상대의 블럭을 클릭 하십시오" : "이동지의 블럭을 클릭 하십시오"
                }
            case .attackSelect:
                if ft2 {
                    original = planned ? "이동할 곳또는공격할 상대(을)를 클릭해 주십시오." : "공격할 상대(을)를 클릭해 주십시오."
                } else {
                    original = planned ? "이동지또는공격하는 상대의 블럭을 클릭 하십시오" : "공격하는 상대의 블럭을 클릭 하십시오"
                }
            case .magicTarget:
                original = ft2 ? "마법을 걸 장소를 지정해 주십시오." : "마법을 쓰는 장소를 지정하십시오"
            case .itemTarget:
                original = ft2 ? "사용할 상대를 지정해 주십시오" : "사용하는 상대를 지정하십시오"
            case .waitDir:
                original = ft2 ? "방향을 지정해 주십시오." : "방향을 지정하십시오"
            default:
                original = nil
            }
            if let line = original {
                let f = Float(vpW) / 640
                let size = f * 17
                let w = c.measureText(line, size, false) + (f * 24)
                let inset = 4 * f
                let x = Float(vpX) + inset
                let y = Float(vpY) + inset
                let h = f * 40
                c.fillRect(x, y, w, h, argb(-1726205279))
                let r = f * 2
                c.strokeRoundRect(x, y, w, h, r, f * 3, argb(-10864104))
                c.strokeRoundRect(x + f, y + f, w - r, h - r, r, f * 1.6, argb(-3630512))
                c.drawText(line, x + (12 * f), y + (f * 27), size, argb(-986896), false, 0)
                hint = nil
            }
        }

        if let line = hint {
            let w = c.measureText(line, sp(21), true) + dp(48)
            let y = dp(72)
            drawRpgWindow(c, (sw - w) / 2, y, w, dp(46), UiPal.winHdr, -11820043)
            c.drawText(line, sw / 2, y + dp(31), sp(21), argb(UiPal.ivory), true, 1)
        }

        // Android v1.0.31 quick-access pills during MOVE_SELECT / ATTACK_SELECT:
        // [마법][도구][방향][메뉴][취소] (방향 only while choosing a move; 마법 hidden when silenced).
        // Android v1.0.35 adds [대기] after [방향] in post-move ATTACK_SELECT.
        if eng.battleSub == .moveSelect || eng.battleSub == .attackSelect, let u = eng.selectedUnit {
            var labels: [String] = []
            var actions: [() -> Void] = []
            if u.canAct && u.status != Unit.STATUS_SILENCE {
                labels.append("마법"); actions.append { [unowned self] in self.eng.beginMagicPick() }
            }
            if u.canAct {
                labels.append("도구"); actions.append { [unowned self] in self.eng.beginItemPick() }
            }
            if eng.battleSub == .moveSelect {
                labels.append("방향"); actions.append { [unowned self] in self.eng.beginInPlaceFacing() }
            } else if eng.battleSub == .attackSelect && eng.hasPlannedPlayerMove() {
                labels.append("방향"); actions.append { [unowned self] in self.eng.beginPostMoveFacingFromAttack() }
                labels.append("대기"); actions.append { [unowned self] in self.eng.waitSelectedUnit() }
            }
            labels.append("메뉴"); actions.append { [unowned self] in self.eng.openActionMenuFromSub() }
            labels.append("취소"); actions.append { [unowned self] in self.eng.cancelBattleSub() }

            let btnH = dp(44)
            var gap = dp(8)
            var widths = labels.map { max(dp(74), c.measureText($0, sp(18), true) + dp(28)) }
            var totalW = widths.reduce(0, +) + gap * Float(max(0, labels.count - 1))
            // iOS portrait phones can be narrower than Android's row: shrink to fit instead of
            // running off both edges (labels stay tappable; text is fitted by drawPillButton).
            var fitText = false
            if totalW > sw - dp(16) {
                let k = (sw - dp(16)) / totalW
                widths = widths.map { $0 * k }
                gap *= k
                totalW = sw - dp(16)
                fitText = true
            }
            let qy = portrait ? dp(126) : (hint != nil ? dp(126) : dp(72))
            var qx = (sw - totalW) / 2
            for i in labels.indices {
                drawPillButton(c, qx, qy, widths[i], btnH, labels[i], i == 0 && u.canAct, actions[i], fitText)
                qx += widths[i] + gap
            }
        }

        if eng.battleSub == .waitDir && !eng.waitDirAfterAction, let su = eng.selectedUnit, su.canAct {
            // B keeps the chosen facing and goes back to a state where the unit can still act.
            let label = eng.waitDirAfterMove ? "마법·도구·대기 메뉴 열기 (B)" : "이 방향으로 공격·마법 하기 (B)"
            let w = c.measureText(label, sp(20), true) + dp(44)
            let y = dp(72) + (hint != nil ? dp(54) : 0)
            drawPillButton(c, (sw - w) / 2, y, w, dp(48), label, false, { [unowned self] in self.eng.cancelBattleSub() }, true)
        }
    }
}
