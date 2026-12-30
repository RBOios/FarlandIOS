// CustomUi step 5b-3a — system menu, unit sheet (4 tabs), minimap, save / load.
// Port of CustomUi.java (real source, `latest_source.zip`) lines 1313-1790, 2740-2925; helpers 3354-3404.
// Colors: Java `0xAARRGGBB` literals are passed to the canvas as UInt32 directly; `Int32` parameters get `i32(...)`.

import Foundation

@inline(__always) func i32(_ v: UInt32) -> Int32 { Int32(bitPattern: v) }

extension CustomUi {
    // MARK: - helpers (Java getPartyHeroes / formatItemBrief)

    /// Authentic PC original join order rank for player heroes (Android v1.0.50, report 2026-12-27):
    /// - FT1: 레온(1) - 랄프(2) - 브라이언(4) - 팜(6) - 마시아(5) - 카린(3) - 오필리아(7) - T.T.(9) - 루루(8)
    /// - FT2: 카린(1) - 알(2) - 아리스(3) - 사라(4) - 라딧슈(5) - 루루(6) - 리안(7), i.e. unitId order.
    static func partyJoinOrderRank(_ ft2: Bool, _ unitId: Int) -> Int {
        if !ft2 {
            switch unitId {
            case 1: return 0    // 레온
            case 2: return 1    // 랄프
            case 4: return 2    // 브라이언
            case 6: return 3    // 팜
            case 5: return 4    // 마시아
            case 3: return 5    // 카린
            case 7: return 6    // 오필리아
            case 9: return 7    // T.T.
            case 8: return 8    // 루루
            default: return 100 + unitId
            }
        }
        return unitId
    }

    func getPartyHeroes() -> [Unit] {
        var list: [Unit] = []
        for i in 0..<10 {
            // Android v1.0.53: a guest ally (uid > 9) joins the party list only while placed/visible.
            if let u = eng.units[i], u.isPlayerControlled(), u.unitId <= 9 || u.visible { list.append(u) }
        }
        // Android v1.0.50: party lists follow the original join order, not slot/unitId order.
        // The slot tiebreak only matters for a duplicated unitId, which the game never produces.
        let ft2 = eng.isFt2()
        list.sort {
            let ra = CustomUi.partyJoinOrderRank(ft2, $0.unitId)
            let rb = CustomUi.partyJoinOrderRank(ft2, $1.unitId)
            return ra != rb ? ra < rb : $0.slotIndex < $1.slotIndex
        }
        return list
    }

    static func formatItemBrief(_ it: GameData.ItemDef) -> String {
        // Android v1.0.34: signed stats (ATK-2, not ATK+-2) plus elemental bonuses (e.g. 실버다가 빛+5).
        var b: [String] = []
        func signed(_ label: String, _ v: Int) {
            if v > 0 { b.append("\(label)+\(v)") } else if v < 0 { b.append("\(label)\(v)") }
        }
        signed("ATK", it.atkBonus)
        signed("DEF", it.defBonus)
        signed("INT", it.intBonus)
        signed("MDF", it.mdefBonus)
        signed("AGI", it.agiBonus)
        signed("HP", it.hpBonus)
        signed("MP", it.mpBonus)
        if it.elemFireWater > 0 { b.append("불+\(it.elemFireWater)") }
        else if it.elemFireWater < 0 { b.append("물+\(-it.elemFireWater)") }
        if it.elemWindEarth > 0 { b.append("바람+\(it.elemWindEarth)") }
        else if it.elemWindEarth < 0 { b.append("땅+\(-it.elemWindEarth)") }
        if it.elemLightDark > 0 { b.append("빛+\(it.elemLightDark)") }
        else if it.elemLightDark < 0 { b.append("어둠+\(-it.elemLightDark)") }
        return b.isEmpty ? it.name : it.name + " (" + b.joined(separator: " ") + ")"
    }

    // MARK: - system menu

    func renderSystemMenu(_ c: UiCanvas) {
        var controlMode = eng.config.virtualGamepadEnabled ? "가상패드" : "터치"
        if eng.physicalGamepadConnected { controlMode += " 기본 · 물리패드 연결" }
        let items = [
            "조작 모드 변경 · " + controlMode, "아군 턴 종료", "클리어 조건",
            "유니트 일람 · 장비", "전체 지도 (미니맵)", "저장하기", "불러오기",
            "환경 설정 (패드/UI크기)", "치트 메뉴", "BGM 사운드 테스트",
            "스테이지 선택", "타이틀 화면으로",
        ]
        let mw = modalWidth(540, 32)
        let mh = min(Float(screenH) - dp(28), dp(670))
        let mx = (Float(screenW) - mw) / 2
        let my = (Float(screenH) - mh) / 2
        drawModalFrame(c, mx, my, mw, mh, "시스템 메뉴")

        let rowH = dp(58)
        let vis = max(1, Int((mh - dp(132)) / rowH))
        clampScroll(items.count, vis)
        var i = 0
        while i < vis && scrollOffset + i < items.count {
            let idx = scrollOffset + i
            drawMenuRow(c, mx + dp(18), my + dp(76) + Float(i) * rowH, mw - dp(36), rowH - dp(8), items[idx], focusIdx == idx, { [unowned self] in
                self.focusIdx = idx
                self.executeSystemMenu(idx)
            })
            i += 1
        }
        drawScrollFooter(c, mx, my + mh - dp(48), mw, items.count, vis)
    }

    /// FT.EXE / FT2.EXE right-click menu "클리어 조건(&C)": shows the stage's victory text.
    func showClearCondition() {
        closeAllOverlays()
        eng.showBanner(eng.getClearObjective(), 2500)
    }

    func executeSystemMenu(_ idx: Int) {
        eng.playWav("click", false)
        switch idx {
        case 0: setControlMode(!eng.config.virtualGamepadEnabled)
        case 1: confirmEndTurn()
        case 2: showClearCondition()
        case 3: openUnitSheet()
        case 4: openMinimap()
        case 5: openSaveLoad(true)
        case 6: openSaveLoad(false)
        case 7: openSettings()
        case 8:
            overlay = .cheatMenu
            focusIdx = 0
            scrollOffset = 0
        case 9: openBgmPlayer()
        case 10: openStageSelect()
        case 11:
            openYesNo("타이틀로 이동", "현재 진행 상황을 종료하고 타이틀 화면으로 돌아가시겠습니까?", { [unowned self] in
                self.closeAllOverlays()
                self.eng.eventVm.stop()
                self.eng.state = .title
                self.onEnterTitle()
                self.eng.playBgm(0)
            }, { [unowned self] in self.closeAllOverlays() })
        default: break
        }
    }

    // MARK: - unit sheet

    func renderUnitSheet(_ c: UiCanvas) {
        let mw = modalWidth(1200, 24)
        let mh = min(Float(screenH) - dp(24), dp(680))
        let mx = (Float(screenW) - mw) / 2
        let my = (Float(screenH) - mh) / 2
        drawModalFrame(c, mx, my, mw, mh, "유니트 일람 · 스테이터스 / 장비 / 도구 / 마법",
                       closeAction: { [unowned self] in self.closeUnitSheet() })

        let listW = min(dp(330), mw * 0.29)
        drawSimpleBox(c, mx + dp(16), my + dp(74), listW, mh - dp(90), i32(0xDD0C1426), UiPal.rowBorder)
        let uRowH = dp(54)
        let visUnits = max(1, Int((mh - dp(104)) / uRowH))
        let uScroll = max(0, min(max(0, sheetUnits.count - visUnits), sheetUnitIdx - visUnits / 2))
        var i = 0
        while i < visUnits && uScroll + i < sheetUnits.count {
            let idx = uScroll + i
            let u = sheetUnits[idx]
            let tag = (u.isPlayerControlled() ? "★ " : "◆ ") + u.getDisplayName(eng.getData()) + " Lv.\(u.level)"
            drawMenuRow(c, mx + dp(22), my + dp(82) + Float(i) * uRowH, listW - dp(12), uRowH - dp(6), tag, idx == sheetUnitIdx, { [unowned self] in
                self.sheetUnitIdx = idx
                self.sheetRow = 0
                self.eng.playWav("click", false)
            }, .navigate)
            i += 1
        }

        let rx = mx + listW + dp(28)
        let rw = mw - listW - dp(44)
        let tabs = ["스테이터스", "장비", "공용 도구", "마법"]
        let tw = (rw - dp(24)) / 4
        for t in 0..<4 {
            drawPillButton(c, rx + Float(t) * (tw + dp(8)), my + dp(74), tw, dp(48), tabs[t], sheetTab == t, { [unowned self] in
                self.sheetTab = t
                self.sheetRow = 0
                self.eng.playWav("click", false)
            }, false, .navigate)
        }

        let bodyY = my + dp(132)
        let bodyH = mh - dp(148)
        drawSimpleBox(c, rx, bodyY, rw, bodyH, i32(0xDD0F182D), UiPal.rowBorder)

        if sheetUnits.isEmpty || eng.data == nil { return }
        let u = sheetUnits[max(0, min(sheetUnits.count - 1, sheetUnitIdx))]
        switch sheetTab {
        case 0: renderSheetStatusTab(c, u, rx, bodyY, rw, bodyH)
        case 1: renderSheetEquipTab(c, u, rx, bodyY, rw, bodyH)
        case 2: renderSheetItemTab(c, u, rx, bodyY, rw, bodyH)
        default: renderSheetMagicTab(c, u, rx, bodyY, rw, bodyH)
        }
    }

    /// Tight-cropped 320x320 STAND render of the unit's sprite (cached per sprite sheet); nil when it draws nothing.
    func unitSpritePortrait(_ u: Unit) -> (w: Int, h: Int, px: [UInt32])? {
        guard let sprite = eng.getSpriteForUnit(u, "STAND") else { return nil }
        let key = ObjectIdentifier(sprite)
        if let hit = spritePortraitCache[key] { return hit.portrait }
        var buf = [UInt32](repeating: 0, count: 320 * 320)
        sprite.drawAnimAtTime(&buf, dstW: 320, dstH: 320, x: 160, y: 250, anim: sprite.findAnim("STAND", 0),
                              timeMs: 0, loop: true, flip: false, alpha: 255)
        var minX = 320, maxX = -1, minY = 320, maxY = -1
        for yy in 0..<320 {
            for xx in 0..<320 where (buf[yy * 320 + xx] >> 24) != 0 {
                if xx < minX { minX = xx }; if xx > maxX { maxX = xx }
                if yy < minY { minY = yy }; if yy > maxY { maxY = yy }
            }
        }
        var result: (w: Int, h: Int, px: [UInt32])? = nil
        if maxX >= minX && maxY >= minY {
            let cw = maxX - minX + 1, ch = maxY - minY + 1
            var px = [UInt32](repeating: 0, count: cw * ch)
            for r in 0..<ch { for cc in 0..<cw { px[r * cw + cc] = buf[(minY + r) * 320 + minX + cc] } }
            result = (cw, ch, px)
        }
        spritePortraitCache[key] = (sprite, result)
        return result
    }

    func renderSheetStatusTab(_ c: UiCanvas, _ u: Unit, _ x: Float, _ y: Float, _ w: Float, _ h: Float) {
        let d = eng.getData()
        let face: BmpImage? = u.team <= 1 ? eng.getFaceCached(u.unitId) : nil
        let scale = min(1, h / dp(510))
        let fontScale = max(0.73, scale)
        var tx = x + dp(22)
        if let face = face {
            let pH = min(dp(146) * scale, w * 0.28)
            let pW = drawProportionalPortrait(c, face, x + dp(18), y + dp(18) * scale, pH)
            tx = x + dp(18) + pW + dp(28)
        } else if let pt = unitSpritePortrait(u) {
            // Monsters have no face bitmap: show their cropped STAND sprite in the same framed slot.
            let slot = min(dp(146) * scale, w * 0.28)
            let px0 = x + dp(18), py0 = y + dp(18) * scale
            c.fillGradientRoundRect(px0, py0, slot, slot, dp(5), 0xFF1A468E, 0xFF0A1D42)
            let k = min(min((slot - dp(12)) / Float(pt.w), (slot - dp(12)) / Float(pt.h)), dp(4))
            let dw = Float(pt.w) * k, dh = Float(pt.h) * k
            c.drawBitmap(pt.px, pt.w, pt.h, JavaMath.round(((slot - dw) / 2) + px0), JavaMath.round(((py0 + slot) - dp(6)) - dh),
                         JavaMath.round(dw), JavaMath.round(dh))
            c.strokeRoundRect(px0, py0, slot, slot, dp(4), 2.2, argb(UiPal.goldBright))
            tx = px0 + slot + dp(28)
        }
        let race = d.getRace(u.raceId)
        // Original unit list (FT.EXE capture 17): "랄프", then "권투사 L1"; 경험치 is the raw EXP value.
        // Android v1.0.12: monsters are named after their class — show the class only once.
        let sheetName = u.getDisplayName(d)
        let className = (race != nil && race!.name != sheetName) ? race!.name + " " : ""
        let textMaxW = (x + w - tx) - dp(22)
        let nameLine = sheetName + "   " + className + "L\(u.level)"
        c.drawText(nameLine, tx, y + dp(46) * scale,
                   fitTextSize(c, nameLine, sp(28) * fontScale, textMaxW, true), argb(UiPal.goldBright), true, 0)
        // Android v1.0.16: long status text no longer runs out of the window — shorter wording, then shrink to fit.
        let expSize = sp(21) * fontScale
        var expLine = "경험치 \(u.exp) / \(u.level * 100)   상태: " + u.getStatusText()
        if c.measureText(expLine, expSize, false) > textMaxW { expLine = "경험치 \(u.exp)/\(u.level * 100) · " + u.getStatusText() }
        c.drawText(expLine, tx, y + dp(80) * scale, fitTextSize(c, expLine, expSize, textMaxW, false), argb(UiPal.muted), false, 0)

        let gw = x + w - tx - dp(22)
        drawGauge(c, tx, y + dp(96) * scale, gw, dp(31) * scale, u.curHp, u.maxHp, UiPal.hpGreen, "HP  \(u.curHp) / \(u.maxHp)")
        drawGauge(c, tx, y + dp(134) * scale, gw, dp(31) * scale, u.curMp, max(1, u.maxMp), UiPal.mpBlue, "MP  \(u.curMp) / \(u.maxMp)")

        let sy = y + dp(212) * scale
        // Original names (capture 17): 지력 is INT (마력 means MP there); values read "32(+ 3)" = total and the part
        // added on top of the base stat. 이동력 is a port extra.
        let statNames = ["공격력 (ATK)", "방어력 (DEF)", "지력 (INT)", "마항력 (MDEF)", "민첩성 (AGI)", "이동력 (MOV)"]
        let statVals = [u.getEffAtk(d), u.getEffDef(d), u.getEffInt(d), u.getEffMdef(d), u.getEffAgi(d), u.getMovePoints(d)]
        let statBase = [u.baseAtk, u.baseDef, u.baseInt, u.baseMdef, u.baseAgi, -1]
        for i in 0..<statNames.count {
            let colX = x + dp(24) + Float(i % 2) * (w / 2 - dp(10))
            let rowY = sy + Float(i / 2) * dp(48) * scale
            let valueX = colX + min(dp(200), w * 0.27)
            let columnEnd = x + dp(24) + Float(i % 2 + 1) * (w / 2 - dp(10)) - dp(10)
            c.drawText(statNames[i], colX, rowY, fitTextSize(c, statNames[i], sp(22) * fontScale, valueX - colX - dp(6), false),
                       argb(UiPal.muted), false, 0)
            let value = statBase[i] < 0 ? String(statVals[i]) : CustomUi.originalStatText(statVals[i], statBase[i])
            c.drawText(value, valueX, rowY, fitTextSize(c, value, sp(26) * fontScale, columnEnd - valueX, true),
                       argb(UiPal.ivory), true, 0)
        }

        let ey = sy + dp(156) * scale
        drawElemBar(c, x + dp(24), ey, w - dp(48), "수 (Water)", "화 (Fire)", u.getEffElem(d, 0), 0xFF42A5F5, 0xFFEF5350, scale)
        drawElemBar(c, x + dp(24), ey + dp(52) * scale, w - dp(48), "지 (Earth)", "풍 (Wind)", u.getEffElem(d, 1), 0xFFA1887F, 0xFF66BB6A, scale)
        drawElemBar(c, x + dp(24), ey + dp(104) * scale, w - dp(48), "암 (Dark)", "광 (Light)", u.getEffElem(d, 2), 0xFFCE93D8, 0xFFFFEE58, scale)
    }

    /// FT.EXE unit list format: total then the bonus over the base stat, e.g. "32(+ 3)", "8(+ 0)".
    static func originalStatText(_ total: Int, _ base: Int) -> String {
        let bonus = total - base
        return "\(total)(" + (bonus < 0 ? "-" : "+") + String(format: "%2ld", abs(bonus)) + ")"
    }

    func drawElemBar(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ negLabel: String, _ posLabel: String, _ val: Int,
                     _ negCol: UInt32, _ posCol: UInt32, _ scale: Float) {
        var labelSize = sp(19) * max(0.73, scale)
        let labelMax = min(dp(136), w * 0.25) - dp(8)
        labelSize = min(fitTextSize(c, negLabel, labelSize, labelMax, true), fitTextSize(c, posLabel, labelSize, labelMax, true))
        c.drawText(negLabel, x, y + dp(22) * scale, labelSize, negCol, true, 0)
        c.drawText(posLabel, x + w, y + dp(22) * scale, labelSize, posCol, true, 2)
        let margin = min(dp(136), w * 0.25)
        let bx = x + margin
        let bw = w - margin * 2
        c.fillRoundRect(bx, y + dp(4) * scale, bw, dp(26) * scale, dp(7), 0xFF1A2236)
        let mid = bx + bw / 2
        let frac = max(-1, min(1, Float(val) / 100))
        if frac > 0 {
            c.fillRect(mid, y + dp(6) * scale, (bw / 2) * frac, dp(22) * scale, posCol)
        } else if frac < 0 {
            c.fillRect(mid + (bw / 2) * frac, y + dp(6) * scale, (bw / 2) * (-frac), dp(22) * scale, negCol)
        }
        c.fillRoundRect(mid - dp(28), y + dp(2) * scale, dp(56), dp(30) * scale, dp(9), 0xEE0D1424)
        c.drawText((val > 0 ? "+" : "") + String(val), mid, y + dp(23) * scale, labelSize, argb(UiPal.ivory), true, 1)
    }

    func renderSheetEquipTab(_ c: UiCanvas, _ u: Unit, _ x: Float, _ y: Float, _ w: Float, _ h: Float) {
        let d = eng.getData()
        let slotNames = ["무기", "방어구", "장신구 1", "장신구 2"]
        let eqIds = [u.equipWeapon, u.equipArmor, u.equipAcc1, u.equipAcc2]
        sheetRow = max(0, min(7, sheetRow))
        // Android v1.0.49 (report 2026-12-25): reserve a dedicated bordered description box below
        // (matching the Item tab) so equipment stats & descriptions stay readable without
        // shrinking or overflowing. Rows now carry the item name only; the brief + wrapped
        // description of the selected row live in the box.
        let descH = min(dp(116), max(dp(84), h * 0.24))
        let listAvail = max(dp(120), h - descH - dp(26))
        let rh = min(dp(46), max(dp(24), listAvail / 8))
        let visible = max(1, min(8, Int(listAvail / rh)))
        let start = max(0, min(8 - visible, sheetRow - visible + 1))
        for i in 0..<visible {
            let row = start + i
            let itemId = row < 4 ? eqIds[row] : u.bag[row - 4]
            let it = d.getItem(itemId)
            let label = (row < 4 ? "장착 · " + slotNames[row] : "소지 · 칸 \(row - 3)")
                + "  " + (it != nil ? it!.name : "(없음)")
            let bagActions = row >= 4 && itemId > 0 && it != nil && u.isPlayerControlled()
            // Blog report: grey out carried gear this character cannot equip.
            if row >= 4, let it = it, !it.canUnitEquip(u.unitId) { nextRowTextColor = i32(0xFF8A8A8A) }
            let btnW: Float = bagActions ? dp(76) : 0
            let rowY = y + dp(12) + Float(i) * rh
            // First tap selects the row (its description appears below); a second tap on the
            // selected row equips/unequips, like the Item tab.
            drawMenuRow(c, x + dp(16), rowY, w - dp(32) - (bagActions ? btnW * 2 + dp(12) : 0), rh - dp(4), label,
                        sheetRow == row,
                        { [unowned self] in
                            if self.sheetRow == row && u.isPlayerControlled() && itemId > 0 {
                                self.activateSheetRow(u, row)
                            } else {
                                self.sheetRow = row
                            }
                        })
            if bagActions {
                // FT.EXE / FT2.EXE unit dialog: "%d에 판다" and "Give to %s" work from the unit list, even in battle.
                let bx = x + w - dp(16) - btnW * 2 - dp(6)
                let slot = row - 4
                drawPillButton(c, bx, rowY, btnW, rh - dp(6), "팔기", false, { [unowned self] in self.sellFromUnitBag(u, slot) })
                drawPillButton(c, bx + btnW + dp(6), rowY, btnW, rh - dp(6), "주기", false, { [unowned self] in self.giveFromUnitBag(u, slot) })
            }
        }

        // Dedicated bordered equipment detail & description box (matching renderSheetItemTab).
        let boxY = y + h - descH - dp(6)
        drawSimpleBox(c, x + dp(12), boxY, w - dp(24), descH, i32(0xDD0A1222), UiPal.rowBorder)
        let focusedId = sheetRow < 4 ? eqIds[sheetRow] : u.bag[sheetRow - 4]
        if let focused = d.getItem(focusedId) {
            let brief = CustomUi.formatItemBrief(focused)
            c.drawText(brief, x + dp(24), boxY + sp(24),
                       fitTextSize(c, brief, sp(20), w - dp(48), true), UiColor.accent, true, 0)
            var desc = focused.desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "(설명 없음)" : focused.desc
            if u.isPlayerControlled() {
                if sheetRow < 4 { desc += "  ·  한 번 더 누르면(A) 해제" }
                else if focused.canUnitEquip(u.unitId) { desc += "  ·  한 번 더 누르면(A) 장착" }
                else { desc += "  ·  장착 불가" }
            }
            drawWrappedText(c, desc, x + dp(24), boxY + sp(50), w - dp(48), descH - sp(50) - dp(8), sp(19), UiPal.ivory)
        } else {
            c.drawText("빈 칸입니다.", x + dp(24), boxY + sp(32), sp(19), argb(UiPal.muted), false, 0)
        }
        if showsPadFocus && sheetRow >= 4 && u.isPlayerControlled() {
            c.drawText("Y: 팔기 · 주기", x + w - dp(20), boxY - dp(6), sp(16), argb(UiPal.muted), false, 2)
        }
    }

    func sellFromUnitBag(_ u: Unit, _ slot: Int) {
        guard let it = eng.getData().getItem(u.bag[slot]) else { return }
        openYesNo("팔기", it.name + "을(를) \(it.sellPrice())G에 팝니까?", { [unowned self] in
            self.overlay = .unitSheet
            if u.bag[slot] != it.id { return }
            u.bag[slot] = 0
            self.eng.addGold(it.sellPrice())
            self.eng.playWav("myturn", false)
            self.eng.showBanner(it.name + " 판매 (+\(it.sellPrice())G)", 1200)
        }, { [unowned self] in self.overlay = .unitSheet })
    }

    func giveFromUnitBag(_ u: Unit, _ slot: Int) {
        guard let it = eng.getData().getItem(u.bag[slot]) else { return }
        let party = getPartyHeroes()
        let inBattle = eng.isInBattleState()
        let start = max(0, party.firstIndex(where: { $0 === u }) ?? 0)
        var k = 1
        while k < party.count {
            let to = party[(start + k) % party.count]
            k += 1
            // Android v1.0.49 (report 2026-12-25): never transfer equipment to an absent/invisible
            // party member during battle (e.g. kidnapped Alice in FT2 STAGE042 Warehouse!),
            // which made the Protect Ring vanish. Charm/absent status is excluded everywhere.
            if to === u || !to.isActive() || to.status == Unit.STATUS_CHARM { continue }
            if inBattle && !to.visible { continue }
            if to.addToBag(it.id) {
                u.bag[slot] = 0
                eng.playWav("click", false)
                eng.showBanner(to.getDisplayName(eng.getData()) + "에게 " + it.name + "을(를) 주었다", 1400)
                return
            }
        }
        eng.playWav("cancel", false)
        eng.showBanner("받을 수 있는 동료의 소지품 칸이 없습니다", 1400)
    }

    func renderSheetItemTab(_ c: UiCanvas, _ u: Unit, _ x: Float, _ y: Float, _ w: Float, _ h: Float) {
        let slots = getActiveBagSlots()
        c.drawText("공용 소비 도구 가방 (" + u.getDisplayName(eng.getData()) + "에게 사용)", x + dp(18), y + dp(34), sp(21),
                   argb(UiPal.goldBright), true, 0)
        if slots.isEmpty {
            c.drawText("보유 중인 도구가 없습니다.", x + w / 2, y + h / 2, sp(23), argb(UiPal.muted), false, 1)
            return
        }
        // Android v1.0.16: rows show only "name xN"; the focused item's description sits in its own box below the list.
        sheetRow = max(0, min(sheetRow, slots.count - 1))
        let rh = dp(56)
        let descH = dp(96)
        let vis = max(1, Int(((h - dp(64)) - descH) / rh))
        let start = max(0, sheetRow - vis + 1)
        var i = 0
        while i < vis && start + i < slots.count {
            let row = start + i
            let bagIdx = slots[row]
            let it = eng.getData().getItem(eng.bagItemIds[bagIdx])
            let label = (it != nil ? it!.name : "아이템") + "  x\(eng.bagItemCounts[bagIdx])"
            let playerUnit = u.isPlayerControlled()
            // A first tap selects the row (its description appears below); a second tap on the selected row uses it.
            drawMenuRow(c, x + dp(16), y + dp(48) + Float(i) * rh, w - dp(32), rh - dp(6), label,
                        sheetRow == row,
                        { [unowned self] in
                            if playerUnit && self.sheetRow == row { self.activateSheetRow(u, row) } else { self.sheetRow = row }
                        })
            i += 1
        }
        let selIt = eng.getData().getItem(eng.bagItemIds[slots[sheetRow]])
        let boxY = (y + h) - descH - dp(6)
        drawSimpleBox(c, x + dp(12), boxY, w - dp(24), descH, -586542558, UiPal.rowBorder)
        var desc = selIt?.desc ?? ""
        if desc.isEmpty { desc = "(설명 없음)" }
        if u.isPlayerControlled() { desc += "   ▶ 한 번 더 누르면(A) " + u.getDisplayName(eng.getData()) + "에게 사용" }
        drawWrappedText(c, desc, x + dp(24), boxY + sp(26), w - dp(48), descH - sp(26) - dp(8), sp(21), UiPal.ivory)
    }

    func activateSheetRow(_ unit: Unit, _ row: Int) {
        if !unit.isPlayerControlled() { return }
        sheetRow = row
        if sheetTab == 1 {
            if row < 4 {
                // Unequip stores the item in the first free slot. Keep focus on that item.
                var freeSlot = 0
                while freeSlot < unit.bag.count && unit.bag[freeSlot] != 0 { freeSlot += 1 }
                if eng.unequipSlot(unit, row) { sheetRow = 4 + freeSlot }
            } else {
                _ = eng.equipItemFromUnitBag(unit, row - 4)
            }
        } else if sheetTab == 2 {
            let slots = getActiveBagSlots()
            if row >= slots.count { return }
            if let blocked = eng.sheetItemBlockedReason(unit) {
                eng.showBanner(blocked, 1500)
                return
            }
            guard let result = eng.useConsumableFromSheet(unit, slots[row]) else { return }
            eng.showBanner(unit.getDisplayName(eng.getData()) + ": " + result.note, 1500)
        }
    }

    func renderSheetMagicTab(_ c: UiCanvas, _ u: Unit, _ x: Float, _ y: Float, _ w: Float, _ h: Float) {
        let spells = u.getKnownMagics(eng.getData())
        c.drawText("습득 마법 및 특수기 (\(spells.count)개)", x + dp(18), y + dp(34), sp(21), argb(UiPal.goldBright), true, 0)
        if spells.isEmpty {
            c.drawText("습득한 마법이 없습니다.", x + w / 2, y + h / 2, sp(23), argb(UiPal.muted), false, 1)
            return
        }
        // Android v1.0.38: adaptive row height aiming at 8 rows, with prev/next scroll buttons when needed.
        let descH = dp(80)
        let availNoFooter = max(dp(44), h - dp(56) - descH)
        let targetRows = max(1, min(8, spells.count))
        let rh: Float = spells.count <= 5
            ? dp(54)
            : max(dp(40), min(dp(52), availNoFooter / Float(targetRows)))
        var vis = max(1, Int(availNoFooter / rh))
        let needFooter = spells.count > vis
        if needFooter {
            let availWithFooter = max(dp(44), h - dp(104) - descH)
            vis = max(1, Int(availWithFooter / rh))
        }
        sheetRow = max(0, min(sheetRow, spells.count - 1))
        let start = max(0, min(spells.count - vis, sheetRow - vis + 1))
        var i = 0
        while i < vis && start + i < spells.count {
            let m = spells[start + i]
            let row = start + i
            let label = "\(m.name)  [MP \(m.actualMpCost()) | 사거리 \(m.minRange)~\(max(1, m.maxRange))]"
            drawMenuRow(c, x + dp(16), y + dp(46) + Float(i) * rh, w - dp(32), rh - dp(5), label, start + i == sheetRow, { [unowned self] in
                self.sheetRow = row
            })
            i += 1
        }
        if needFooter {
            let fy = y + h - descH - dp(44)
            let pageVis = vis
            let curStart = start
            let total = spells.count
            drawPillButton(c, x + dp(16), fy, dp(126), dp(36), "▲ 이전", false) { [unowned self] in
                self.sheetRow = max(0, curStart - pageVis)
            }
            c.drawText("\(start + 1) - \(min(total, start + vis)) / \(total)", x + w / 2, fy + dp(24), sp(17), argb(UiPal.ivory), false, 1)
            drawPillButton(c, x + w - dp(142), fy, dp(126), dp(36), "다음 ▼", false) { [unowned self] in
                self.sheetRow = min(total - 1, curStart + pageVis)
            }
        }
        // The focused spell's full description (blog report: rows cut it with "…").
        drawWrappedText(c, spells[sheetRow].desc, x + dp(20), y + h - descH + sp(20), w - dp(40),
                        descH - sp(20) - dp(8), sp(19), UiPal.ivory)
    }

    func canActivateSheetRow() -> Bool {
        if sheetUnits.isEmpty || sheetTab < 1 || sheetTab > 2 { return false }
        let unit = sheetUnits[sheetUnitIdx]
        if !unit.isPlayerControlled() { return false }
        if sheetTab == 2 { return !getActiveBagSlots().isEmpty }
        switch sheetRow {
        case 0: return unit.equipWeapon > 0
        case 1: return unit.equipArmor > 0
        case 2: return unit.equipAcc1 > 0
        case 3: return unit.equipAcc2 > 0
        default: return unit.bag[sheetRow - 4] > 0
        }
    }

    func handleUnitSheetAction(_ action: InputAction) {
        if action == .minimap && sheetTab == 1 && sheetRow >= 4 && !sheetUnits.isEmpty {
            // Pad: Y on a carried item offers the unit window's sell / give (blog report: RIGHT only changed tabs).
            let unit = sheetUnits[sheetUnitIdx]
            let slot = sheetRow - 4
            if let it = eng.getData().getItem(unit.bag[slot]), unit.isPlayerControlled() {
                let back: () -> Void = { [unowned self] in self.overlay = .unitSheet }
                openChoice(it.name, "\(it.sellPrice())G에 팔거나 동료에게 줍니다", "팔기 (A)", { [unowned self] in
                    back()
                    self.sellFromUnitBag(unit, slot)
                }, "주기", { [unowned self] in
                    back()
                    self.giveFromUnitBag(unit, slot)
                }, back)
            }
            return
        }
        if action == .left || action == .right {
            sheetTab = (sheetTab + (action == .left ? 3 : 1)) % 4
            sheetRow = 0
            return
        }
        if sheetUnits.isEmpty { return }
        let rows = sheetTab != 0
        if action == .prevUnit || action == .nextUnit || (!rows && (action == .up || action == .down)) {
            let step = (action == .prevUnit || action == .up) ? -1 : 1
            sheetUnitIdx = (sheetUnitIdx + step + sheetUnits.count) % sheetUnits.count
            sheetRow = 0
        } else if rows {
            let unit = sheetUnits[sheetUnitIdx]
            let count = sheetTab == 1 ? 8 : sheetTab == 2 ? getActiveBagSlots().count : unit.getKnownMagics(eng.getData()).count
            if count == 0 { return }
            sheetRow = min(sheetRow, count - 1)
            if action == .up {
                sheetRow = (sheetRow + count - 1) % count
            } else if action == .down {
                sheetRow = (sheetRow + 1) % count
            } else if action == .confirm && sheetTab != 3 {
                activateSheetRow(unit, sheetRow)
            }
        }
    }

    // MARK: - minimap

    // Android v1.0.47: NPCs (incl. FT1 stage 6's river T.T.) are green squares, distinct from
    // ally/enemy circles and gold treasure diamonds; a legend row sits under the map.
    private static let mapAlly: UInt32 = 0xFF4C_A6FF
    private static let mapEnemy: UInt32 = 0xFFFF_5252
    private static let mapNpc: UInt32 = 0xFF48_EEAA

    private func drawMapMarker(_ c: UiCanvas, _ x: Float, _ y: Float, _ r: Float, _ color: UInt32) {
        if color == Self.mapNpc {
            c.fillRect(x - r - 2, y - r - 2, 2 * r + 4, 2 * r + 4, 0xFF07_1B18)
            c.fillRect(x - r, y - r, 2 * r, 2 * r, color)
        } else {
            c.fillCircle(x, y, r + 2, 0xFF000000)
            c.fillCircle(x, y, r, color)
        }
    }

    private func drawMapKey(_ c: UiCanvas, _ x: Float, _ y: Float, _ width: Float) {
        let keys = ["아군", "적군", "NPC", "보물"]
        let colors: [UInt32] = [Self.mapAlly, Self.mapEnemy, Self.mapNpc, 0xFFFF_C107]
        let step = min(dp(112), width / Float(keys.count))
        let r = min(dp(6), step / 10)
        for i in 0..<keys.count {
            let px = x + (Float(i) - 1.5) * step - r * 2.5
            if i == 3 {
                c.drawLine(px - r, y, px, y - r, dp(2), colors[i])
                c.drawLine(px, y - r, px + r, y, dp(2), colors[i])
                c.drawLine(px + r, y, px, y + r, dp(2), colors[i])
                c.drawLine(px, y + r, px - r, y, dp(2), colors[i])
            } else {
                drawMapMarker(c, px, y, r, colors[i])
            }
            let size = fitTextSize(c, keys[i], sp(18), step - 4 * r, true)
            c.drawText(keys[i], px + 2 * r, y + size * 0.36, size, argb(UiPal.ivory), true, 0)
        }
    }

    func renderMinimap(_ c: UiCanvas, _ nowMs: Int64) {
        guard let m = eng.currentMap else {
            closeAllOverlays()
            return
        }
        if minimapOverview == nil || minimapOverview!.map !== m {
            minimapOverview = SoftwareRenderer.buildMapOverview(m, 960, 720)
        }
        let ov = minimapOverview
        let mw = modalWidth(1040, 36)
        let mh = min(Float(screenH) - dp(28), dp(680))
        let mx = (Float(screenW) - mw) / 2
        let my = (Float(screenH) - mh) / 2
        drawModalFrame(c, mx, my, mw, mh, showsPadFocus ? "전체 지도 · 방향키로 위치 선택" : "전체 지도 · 터치하여 카메라 이동")
        guard let ov = ov, ov.hasArtwork else {
            let msg = "지도 그림이 없습니다" + (m.bgBmpName.isEmpty ? "" : " · \(m.bgBmpName)")
            c.drawText(msg, mx + mw / 2, my + mh / 2, fitTextSize(c, msg, sp(22), mw - dp(60), true),
                       argb(UiPal.ivory), true, 1)
            return
        }

        let availW = mw - dp(40)
        let availH = mh - dp(126)
        drawMapKey(c, mx + mw / 2, my + mh - dp(25), availW)
        let fit = min(availW / Float(ov.width), availH / Float(ov.height))
        let dw = Float(ov.width) * fit, dh = Float(ov.height) * fit
        let ox = mx + ((mw - dw) / 2)
        let oy = my + dp(76) + ((availH - dh) / 2)
        c.fillRect(ox, oy, dw, dh, 0xFF050710)
        c.drawBitmap(ov.argb, ov.width, ov.height, JavaMath.round(ox), JavaMath.round(oy), JavaMath.round(dw), JavaMath.round(dh))
        let k = ov.scale * fit                         // screen pixels per map pixel

        // current camera window
        let vx = ox + ((Float(eng.camX) - Float(ov.cropX)) * k)
        let vy = oy + ((Float(eng.camY) - Float(ov.cropY)) * k)
        let x0 = max(ox, vx), y0 = max(oy, vy)
        let x1: Float = min(ox + dw, vx + 640 * k)
        let y1: Float = min(oy + dh, vy + 480 * k)
        if x1 > x0 && y1 > y0 { c.strokeRoundRect(x0, y0, x1 - x0, y1 - y0, 1, 2, 0xCCFFFFFF) }

        let dot = max(dp(5), 9 * k)
        for u in eng.units {
            guard let u = u, u.isActive(), u.visible, u.isAlive(), u.team != 7, !u.isFt1Scenery() else { continue }
            let col: UInt32 = u.isPlayerControlled() ? Self.mapAlly : (u.isEnemy() ? Self.mapEnemy : Self.mapNpc)
            let pv = eng.getPlayerMovePreview(u)
            let p = m.tileToMapPixel(pv?.x ?? u.mapX, pv?.y ?? u.mapY)
            let px = (Float(p.x - ov.cropX) * k) + ox
            let py = (Float(p.y - ov.cropY) * k) + oy
            // Android v1.0.44: event reserves can be active at off-map coordinates; keep their
            // markers out of the HUD.
            if px < ox || px >= ox + dw || py < oy || py >= oy + dh { continue }
            drawMapMarker(c, px, py, dot, col)
        }
        // Android v1.0.43: solid gold for discovered loot, pulsing white centre for a hidden cache.
        for u in eng.units {
            guard let u = u else { continue }
            let hidden = eng.isHiddenTreasure(u)
            guard hidden || eng.isVisibleTreasure(u) else { continue }
            let p = m.tileToMapPixel(u.mapX, u.mapY)
            let px = ox + (Float(p.x - ov.cropX) * k)
            let py = oy + (Float(p.y - ov.cropY) * k)
            if px < ox || px >= ox + dw || py < oy || py >= oy + dh { continue }
            let tr = dot + dp(1) + (hidden ? dp(2) * SoftwareRenderer.treasurePulse(nowMs) : 0)
            var w = tr + 2
            while w >= tr {
                let col: UInt32 = w > tr ? 0xFF000000 : 0xFFFFC107
                c.drawLine(px - w, py, px, py - w, 3, col)
                c.drawLine(px, py - w, px + w, py, 3, col)
                c.drawLine(px + w, py, px, py + w, 3, col)
                c.drawLine(px, py + w, px - w, py, 3, col)
                w -= 2
            }
            c.fillCircle(px, py, tr * 0.45, hidden ? 0xFFFFFFFF : 0xFFFFE082)
        }
        if showsPadFocus {
            let p = m.tileToMapPixel(minimapX, minimapY)
            let cx = ox + (Float(p.x - ov.cropX) * k)
            let cy = oy + (Float(p.y - ov.cropY) * k)
            let hw = max(dp(8), 32 * k), hh = max(dp(4), 16 * k)
            c.drawLine(cx - hw, cy, cx, cy - hh, 2.5, 0xFFFFFFFF)
            c.drawLine(cx, cy - hh, cx + hw, cy, 2.5, 0xFFFFFFFF)
            c.drawLine(cx + hw, cy, cx, cy + hh, 2.5, 0xFFFFFFFF)
            c.drawLine(cx, cy + hh, cx - hw, cy, 2.5, 0xFFFFFFFF)
        }
        hitBoxes.append(HitBox(ox, oy, dw, dh, "minimap", { [unowned self] in
            let mpx = JavaMath.round((self.lastPtrX - ox) / k) + ov.cropX
            let mpy = JavaMath.round((self.lastPtrY - oy) / k) + ov.cropY
            // Android v1.0.43: real floor first; an off-floor tap only counts on an occupied or
            // highlighted tile (isCursorTile) — empty sky/decoration no longer snaps to the nearest
            // walkable tile, and the tap is ignored instead of moving the camera there.
            var tile = m.mapPixelToTile(mpx, mpy, terrainOnly: true)
            if tile == nil {
                tile = m.mapPixelToTile(mpx, mpy, terrainOnly: false)
                guard let t = tile, self.eng.isCursorTile(t.x, t.y) else { return }
            }
            if let t = tile {
                self.minimapX = self.clampMapCoordinate(t.x)
                self.minimapY = self.clampMapCoordinate(t.y)
            }
            self.confirmMinimapPosition()
        }))
    }

    func clampMapCoordinate(_ value: Int) -> Int {
        max(0, min((eng.currentMap?.gridSize ?? 1) - 1, value))
    }

    func confirmMinimapPosition() {
        if !eng.isCursorTile(minimapX, minimapY) { return }
        eng.cursorX = minimapX
        eng.cursorY = minimapY
        eng.centerCameraOnTile(minimapX, minimapY)
        eng.updateForecastForCursor()
        eng.updateAoePreviewForCursor()
        closeAllOverlays()
    }

    func handleMinimapAction(_ action: InputAction) {
        if eng.currentMap == nil {
            closeAllOverlays()
            return
        }
        switch action {
        case .up: if eng.isCursorTile(minimapX, minimapY - 1) { minimapY -= 1 }
        case .down: if eng.isCursorTile(minimapX, minimapY + 1) { minimapY += 1 }
        case .left: if eng.isCursorTile(minimapX - 1, minimapY) { minimapX -= 1 }
        case .right: if eng.isCursorTile(minimapX + 1, minimapY) { minimapX += 1 }
        case .confirm: confirmMinimapPosition()
        default: break
        }
    }

    // MARK: - save / load

    /// Java `Integer.parseInt(ts.substring(a, b))`; nil on NumberFormatException.
    private func tsInt(_ ts: String, _ a: Int, _ b: Int) -> Int? {
        let chars = Array(ts)
        guard b <= chars.count else { return nil }
        var s = String(chars[a..<b])
        if s.hasPrefix("+") { s.removeFirst() }
        return Int(s)
    }

    /// FT.EXE 0x4306e8: "%2d: Stage%2d - Turn%3d  %s" + "%2d/%2d %2d:%2d", or "%2d: Blank".
    func originalFt1SaveRow(_ slot: Int, _ info: SaveData.SlotInfo?) -> String {
        guard let info = info, info.exists else { return String(format: "%2ld: Blank", slot + 1) }
        var title = eng.data == nil ? "" : eng.getData().getStageTitle(info.stageId)
        if let r = title.range(of: ": ") { title = String(title[r.upperBound...]) }
        var row = String(format: "%2ld: Stage%2ld - Turn%3ld  ", slot + 1, info.stageId, min(999, info.turn)) + title
        let ts = info.timestamp
        if ts.count >= 16, let mo = tsInt(ts, 5, 7), let dy = tsInt(ts, 8, 10), let hr = tsInt(ts, 11, 13), let mn = tsInt(ts, 14, 16) {
            row += String(format: "   %2ld/%2ld %2ld:%2ld", mo, dy, hr, mn)
        }
        return row
    }

    /// FT2.EXE 0x4214eb: "%2d: %2d일째  Turn%-3d %s" (town saves: "%2d: %2d일째  어트랙터  %s") + "%2d/%2d %2d:%02d".
    func originalFt2SaveRow(_ slot: Int, _ info: SaveData.SlotInfo) -> String {
        let town = info.turn > 32768            // header +0x26 is negative outside battle
        let comment = info.comment
        var row = town
            ? String(format: "%2ld: %2ld일째  어트랙터  ", slot + 1, info.stageId) + comment
            : String(format: "%2ld: %2ld일째  Turn%-3ld ", slot + 1, info.stageId, min(999, info.turn)) + comment
        let ts = info.timestamp
        if ts.count >= 16, let mo = tsInt(ts, 5, 7), let dy = tsInt(ts, 8, 10), let hr = tsInt(ts, 11, 13), let mn = tsInt(ts, 14, 16) {
            row += String(format: "   %2ld/%2ld %2ld:%02ld", mo, dy, hr, mn)
        }
        return row
    }

    func renderSaveLoad(_ c: UiCanvas) {
        if saveSlots == nil { saveSlots = eng.listSaveSlots() }
        let slots = saveSlots ?? []
        let mw = modalWidth(940, 28)
        let mh = min(Float(screenH) - dp(28), dp(670))
        let mx = (Float(screenW) - mw) / 2
        let my = (Float(screenH) - mh) / 2
        let original = eng.config.originalUi
        drawModalFrame(c, mx, my, mw, mh, original ? "데이터 선택" : (saveMode ? "게임 저장 (PC SAVE00~31.DAT 호환)" : "게임 불러오기"))
        if original {
            // FT.EXE 0x453e9c.. / FT2.EXE 0x451df9, 0x4481a0: the dialog's prompt line.
            let prompt = eng.isFt2()
                ? (saveMode ? "세이브할 장소를 지정해 주십시오" : "로드할 데이터를 지정해 주십시오")
                : (saveMode ? "저장할 장소를 지정하십시오" : "불러올 데이터를 지정하십시오")
            c.drawText(prompt, mx + dp(24), my + dp(92), sp(20), argb(UiPal.ivory), false, 0)
        }
        let listTop = my + dp(76) + (original ? dp(34) : 0)

        let rowH = dp(60)
        let vis = max(1, Int((mh - dp(136) - (original ? dp(34) : 0)) / rowH))
        clampScroll(SaveData.MAX_SLOTS, vis)

        var i = 0
        while i < vis && scrollOffset + i < SaveData.MAX_SLOTS {
            let slot = scrollOffset + i
            let info: SaveData.SlotInfo? = slot < slots.count ? slots[slot] : nil
            let exists = info?.exists ?? false
            let ry = listTop + Float(i) * rowH
            let label: String
            if original && !eng.isFt2() {
                label = originalFt1SaveRow(slot, info)
            } else if original && !exists {
                label = String(format: "%2ld: 비어있음", slot + 1)            // FT2.EXE 0x448188
            } else if original, let info = info {
                label = originalFt2SaveRow(slot, info)
            } else if exists, let info = info {
                let st = !info.comment.isEmpty ? info.comment : (eng.data != nil ? eng.getData().getStageTitle(info.stageId) : "Stage \(info.stageId)")
                label = String(format: "슬롯 %02ld | ", slot + 1) + CustomUi.truncate(st, 14) + " (턴\(info.turn), \(info.gold)G) " + info.timestamp
            } else {
                label = String(format: "슬롯 %02ld | — 비어 있음 —", slot + 1)
            }
            let rowW = exists ? (mw - dp(136)) : (mw - dp(36))
            drawMenuRow(c, mx + dp(18), ry, rowW, rowH - dp(8), label, focusIdx == slot, { [unowned self] in
                self.focusIdx = slot
                if self.saveMode {
                    self.requestSaveSlot(slot)
                } else if exists {
                    self.requestLoadSlot(slot)
                }
            })
            if exists {
                drawPillButton(c, mx + mw - dp(108), ry + dp(4), dp(90), rowH - dp(16), "삭제", false, { [unowned self] in
                    _ = self.eng.deleteSaveSlot(slot)
                    self.saveSlots = self.eng.listSaveSlots()
                })
            }
            i += 1
        }
        drawScrollFooter(c, mx, my + mh - dp(50), mw, SaveData.MAX_SLOTS, vis)
    }

    /// Saving over a used slot asks FT.EXE "덮어써도 됩니까？" / FT2.EXE "덮어 써도 좋습니까?" first.
    func requestSaveSlot(_ slot: Int) {
        let info: SaveData.SlotInfo? = (saveSlots != nil && slot >= 0 && slot < saveSlots!.count) ? saveSlots![slot] : nil
        let save: () -> Void = { [unowned self] in
            self.overlay = .saveLoad
            self.focusIdx = slot
            _ = self.eng.saveGame(slot)
            self.saveSlots = self.eng.listSaveSlots()
        }
        guard let existing = info, existing.exists else {
            if !eng.config.confirmSaveLoad { save(); return }
            openYesNo("저장", "슬롯 \(slot + 1)에 저장하시겠습니까?", save, { [unowned self] in
                self.overlay = .saveLoad
                self.focusIdx = slot
            })
            return
        }
        openYesNo("저장", eng.isFt2() ? "덮어 써도 좋습니까?" : "덮어써도 됩니까？", save, { [unowned self] in
            self.overlay = .saveLoad
            self.focusIdx = slot
        })
    }

    /// Port convenience (Android v1.0.23): loading asks first, since it drops the current progress.
    func requestLoadSlot(_ slot: Int) {
        let info: SaveData.SlotInfo? = (saveSlots != nil && slot >= 0 && slot < saveSlots!.count) ? saveSlots![slot] : nil
        guard let existing = info, existing.exists else { return }
        if !eng.config.confirmSaveLoad { _ = eng.loadGame(slot); return }
        let inGame = eng.state != .title && eng.state != .launcher
        openYesNo("불러오기", "슬롯 \(slot + 1)을(를) 불러오시겠습니까?" + (inGame ? "\n지금 진행 중인 내용은 사라집니다." : ""),
                  { [unowned self] in _ = self.eng.loadGame(slot) },
                  { [unowned self] in
                      self.overlay = .saveLoad
                      self.focusIdx = slot
                  })
    }

    /// Quick save/load keys (F5 / F9) ask the same way when the confirmation option is on.
    public func requestQuickSave() {
        if !eng.config.confirmSaveLoad { _ = eng.saveGame(0); return }
        let back = overlay
        openYesNo("빠른 저장", "슬롯 1에 저장하시겠습니까?",
                  { [unowned self] in self.overlay = back; _ = self.eng.saveGame(0) },
                  { [unowned self] in self.overlay = back })
    }

    public func requestQuickLoad() {
        if !eng.config.confirmSaveLoad { _ = eng.loadGame(0); return }
        let back = overlay
        openYesNo("빠른 불러오기", "슬롯 1을 불러오시겠습니까?\n지금 진행 중인 내용은 사라집니다.",
                  { [unowned self] in _ = self.eng.loadGame(0) },
                  { [unowned self] in self.overlay = back })
    }

    func confirmDeleteSave() {
        if saveSlots == nil { saveSlots = eng.listSaveSlots() }
        let slot = focusIdx
        guard let slots = saveSlots, slot >= 0, slot < slots.count, slots[slot].exists else { return }
        let back: () -> Void = { [unowned self] in
            self.openSaveLoad(self.saveMode)
            self.focusIdx = slot
        }
        openYesNo("저장 슬롯 삭제", "슬롯 \(slot + 1)을 삭제하시겠습니까?", { [unowned self] in
            _ = self.eng.deleteSaveSlot(slot)
            back()
        }, back)
        focusIdx = 1
    }

    // MARK: - settings helpers shared with the system menu

    func setControlMode(_ virtualPad: Bool) {
        if eng.config.virtualGamepadEnabled == virtualPad { return }
        eng.config.virtualGamepadEnabled = virtualPad
        eng.clearHeldInputs()
        eng.config.save(eng.platform)
    }
}
