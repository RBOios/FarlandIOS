// CustomUi step 5b-3b — shop, FT2 exp distribution, settings, cheat menu.
// Port of CustomUi.java (real source, `latest_source.zip`) lines 1821-2150 (shop, exp), 2152-2322 (settings, cheats).

import Foundation

extension CustomUi {
    static let hapticSetting = 4
    static let windowStyleSetting = 5
    /// Voice / BGM / SFX volume rows sit right after "효과음 (SFX)" (row 15): rows 16, 17, 18.
    static let volumeSettingFirst = 16
    static let volumeSettingCount = 3

    // MARK: - shop

    func renderShop(_ c: UiCanvas) {
        guard eng.data != nil else {
            closeShop()
            return
        }
        let d = eng.getData()
        let mw = modalWidth(1080, 28)
        let mh = min(Float(screenH) - dp(28), dp(660))
        let mx = (Float(screenW) - mw) / 2
        let my = (Float(screenH) - mh) / 2
        // Window titles: FT1 "상점" (capture 25), FT2 "물품목록" (FT2 capture 11).
        drawModalFrame(c, mx, my, mw, mh, (eng.isFt2() ? "물품목록" : "상점") + "   |   소지금: \(eng.gold) Gold",
                       closeAction: { [unowned self] in self.requestCloseShop() })

        // Android v1.0.29: three header tabs; on narrow screens they share the width equally.
        let tabGap = dp(14)
        let tabW = min(dp(190), (mw - dp(40) - tabGap * 2) / 3)
        let tabFit = tabW < dp(170)
        drawPillButton(c, mx + dp(20), my + dp(74), tabW, dp(48), "사기 (Buy)", !shopSellTab, { [unowned self] in
            self.shopSellTab = false; self.shopSelectedRow = 0; self.scrollOffset = 0; self.shopQty = 1
        }, tabFit, .navigate)
        drawPillButton(c, mx + dp(20) + tabW + tabGap, my + dp(74), tabW, dp(48), "팔기 (Sell)", shopSellTab, { [unowned self] in
            self.shopSellTab = true; self.shopSelectedRow = 0; self.scrollOffset = 0; self.shopQty = 1
        }, tabFit, .navigate)
        let equipW = max(tabW, min(dp(210), mw - dp(40) - (tabW + tabGap) * 2))
        drawPillButton(c, mx + mw - dp(20) - equipW, my + dp(74), equipW, dp(48), "유닛 · 장비", false,
                       { [unowned self] in self.openUnitSheetFromShop() }, equipW < dp(180), .navigate)

        let listY = my + dp(134)
        let listW = mw * 0.54
        let listH = mh - dp(198)
        shopListLeft = mx + dp(18)
        shopListTop = listY
        shopListRight = shopListLeft + listW
        shopListBottom = listY + listH
        drawSimpleBox(c, mx + dp(18), listY, listW, listH, i32(0xDD0C1426), UiPal.rowBorder)

        let rowH = dp(58)
        let vis = max(1, Int((listH - dp(16)) / rowH))
        let slots = shopSellTab ? getShopSellEntries() : shopItemIds
        shopSelectedRow = min(shopSelectedRow, max(0, slots.count - 1))
        clampScroll(shopSelectedRow, slots.count, vis)
        let start = scrollOffset
        drawScrollFooter(c, mx, my + mh - dp(50), mw, slots.count, vis, { [unowned self] pageStart in
            self.shopSelectedRow = pageStart
            self.shopQty = 1
        })

        let party = getPartyHeroes()
        shopRecipientIdx = max(0, min(party.count - 1, shopRecipientIdx))

        if !shopSellTab {
            var i = 0
            while i < vis && start + i < shopItemIds.count {
                let idx = start + i
                i += 1
                guard let it = d.getItem(shopItemIds[idx]) else { continue }
                let row = "\(it.name)  —  \(it.price) G"
                drawMenuRow(c, mx + dp(24), listY + dp(10) + Float(i - 1) * rowH, listW - dp(12), rowH - dp(6), row, shopSelectedRow == idx, { [unowned self] in
                    self.shopSelectedRow = idx; self.shopQty = 1
                }, .navigate)
            }

            let rx = mx + listW + dp(28)
            let rw = mw - listW - dp(46)
            drawSimpleBox(c, rx, listY, rw, listH, i32(0xDD0F182D), UiPal.rowBorder)
            if shopSelectedRow >= 0 && shopSelectedRow < shopItemIds.count, let it = d.getItem(shopItemIds[shopSelectedRow]) {
                let detail = min(1, listH / dp(390))
                let detailFont = max(0.78, detail)
                let gap = dp(6)
                let controlW = (rw - dp(40) - gap * 2) / 3
                // Android v1.0.49: quantity/recipient controls and the buy button anchor to the
                // bottom of the panel; the description gets its own bordered box in between.
                let buyHeight = min(dp(58), listH * 0.16)
                let buyY = listY + listH - buyHeight - dp(10)
                let controlH = min(dp(44), listH * 0.13)
                let controlY = buyY - controlH - dp(10)
                let qtyLabelY = controlY - dp(10)
                let statsY = listY + dp(112) * detail
                let descBoxTop = statsY + dp(14)
                let descBoxH = max(dp(64), (qtyLabelY - sp(24) * detailFont) - descBoxTop - dp(6))

                c.drawText(it.name, rx + dp(20), listY + dp(40) * detail, sp(26) * detailFont, argb(UiPal.goldBright), true, 0)
                let textWidth = rw - dp(40)
                let recipient: Unit? = party.isEmpty ? nil : party[shopRecipientIdx]
                // Original wording (FT1 capture 26 "약초은 0개 가지고 있습니다", FT2.EXE "%s(은)는%d개 가지고 있습니다.").
                let owned = countShopItem(it, recipient)
                let price = "\(it.price)G  ·  " + (eng.isFt2() ? it.name + "(은)는\(owned)개 가지고 있습니다."
                                                    : it.name + "은 \(owned)개 가지고 있습니다")
                c.drawText(price, rx + dp(20), listY + dp(76) * detail,
                           fitTextSize(c, price, sp(21) * detailFont, textWidth, false), argb(UiPal.ivory), false, 0)
                let stats = CustomUi.formatItemBrief(it)
                c.drawText(stats, rx + dp(20), statsY,
                           fitTextSize(c, stats, sp(20) * detailFont, textWidth, true), UiColor.accent, true, 0)

                // Dedicated bordered description box with wrapped readable font (no squished overflow).
                drawSimpleBox(c, rx + dp(14), descBoxTop, rw - dp(28), descBoxH, i32(0xDD0A1222), UiPal.rowBorder)
                let shopDesc = it.desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "(설명 없음)" : it.desc
                drawWrappedText(c, shopDesc, rx + dp(24), descBoxTop + sp(24) * detailFont,
                                rw - dp(48), descBoxH - sp(24) * detailFont - dp(8), sp(19) * detailFont, UiPal.ivory)

                if it.category == GameData.ItemDef.CAT_CONSUMABLE {
                    c.drawText("수량: \(shopQty) (합계 \(it.price * shopQty)G)", rx + dp(20), qtyLabelY,
                               sp(21) * detailFont, argb(UiPal.ivory), true, 0)
                    drawPillButton(c, rx + dp(20), controlY, controlW, controlH, "-1", false, { [unowned self] in
                        self.shopQty = max(1, self.shopQty - 1)
                    })
                    drawPillButton(c, rx + dp(20) + controlW + gap, controlY, controlW, controlH, "+1", false, { [unowned self] in
                        self.shopQty = min(20, self.shopQty + 1)
                    })
                    drawPillButton(c, rx + dp(20) + 2 * (controlW + gap), controlY, controlW, controlH, "+5", false, { [unowned self] in
                        self.shopQty = min(20, self.shopQty + 5)
                    })
                } else if let recipient = recipient {
                    let canEq = it.canUnitEquip(recipient.unitId)
                    c.drawText("수령: " + recipient.getDisplayName(d) + (canEq ? " (가능)" : " (불가)"),
                               rx + dp(20), qtyLabelY, sp(21) * detailFont, canEq ? argb(UiPal.hpGreen) : argb(UiPal.muted), true, 0)
                    drawPillButton(c, rx + dp(20), controlY, controlW, controlH, "◀ 이전", false, { [unowned self] in
                        self.shopRecipientIdx = (self.shopRecipientIdx - 1 + party.count) % party.count
                    })
                    drawPillButton(c, rx + dp(20) + controlW + gap, controlY, controlW, controlH, "다음 ▶", false, { [unowned self] in
                        self.shopRecipientIdx = (self.shopRecipientIdx + 1) % party.count
                    })
                }

                let cost = it.price * (it.category == GameData.ItemDef.CAT_CONSUMABLE ? shopQty : 1)
                let afford = eng.gold >= cost
                drawButton(c, rx + dp(20), buyY, rw - dp(40), buyHeight,
                           afford ? "구입하기 (\(cost) G)" : "소지금 부족", afford, { [unowned self] in
                    self.buyShopItem(it, party)
                })
            }
        } else {
            var i = 0
            while i < vis && start + i < slots.count {
                let rowIndex = start + i
                let entry = slots[rowIndex]
                i += 1
                guard let it = d.getItem(sellEntryItem(entry)) else { continue }
                let row: String
                if entry < 1000 {
                    row = "\(it.name) x\(eng.bagItemCounts[entry])  —  \(it.sellPrice()) G"
                } else {
                    let owner = eng.units[(entry - 1000) / 4]?.getDisplayName(d) ?? ""
                    row = "\(it.name) · \(owner)  —  \(it.sellPrice()) G"
                }
                // Android v1.0.50: tapping a row only selects it (detail panel on the right);
                // selling happens from the panel button so a quantity can be chosen first.
                drawMenuRow(c, mx + dp(24), listY + dp(10) + Float(i - 1) * rowH, listW - dp(12), rowH - dp(6), row,
                            shopSelectedRow == rowIndex, { [unowned self] in
                    self.shopSelectedRow = rowIndex
                    self.shopQty = 1
                }, .navigate)
            }
            if slots.isEmpty {
                c.drawText("판매할 물건이 없습니다.", mx + dp(34), listY + dp(54), sp(22), argb(UiPal.muted), false, 0)
            }

            // Right detail/description panel with quantity selection (Android v1.0.50),
            // mirroring the Buy panel layout.
            let rx = mx + listW + dp(28)
            let rw = mw - listW - dp(46)
            drawSimpleBox(c, rx, listY, rw, listH, i32(0xDD0F182D), UiPal.rowBorder)
            if !slots.isEmpty && shopSelectedRow >= 0 && shopSelectedRow < slots.count {
                let entry = slots[shopSelectedRow]
                if let it = d.getItem(sellEntryItem(entry)) {
                    let stackable = entry < 1000
                    let maxQty = stackable ? max(1, eng.bagItemCounts[entry]) : 1
                    shopQty = max(1, min(maxQty, shopQty))

                    let detail = min(1, listH / dp(390))
                    let detailFont = max(0.78, detail)
                    let gap = dp(6)
                    let buyHeight = min(dp(58), listH * 0.16)
                    let buyY = listY + listH - buyHeight - dp(10)
                    let controlH = min(dp(44), listH * 0.13)
                    let controlY = buyY - controlH - dp(10)
                    let qtyLabelY = controlY - dp(10)
                    let statsY = listY + dp(112) * detail
                    let descBoxTop = statsY + dp(14)
                    let descBoxH = max(dp(64), (qtyLabelY - sp(24) * detailFont) - descBoxTop - dp(6))

                    c.drawText(it.name, rx + dp(20), listY + dp(40) * detail, sp(26) * detailFont, argb(UiPal.goldBright), true, 0)
                    let textWidth = rw - dp(40)
                    let ownerInfo = stackable
                        ? "판매가 \(it.sellPrice())G  ·  보유 \(maxQty)개"
                        : "판매가 \(it.sellPrice())G  ·  소지: " + (eng.units[(entry - 1000) / 4]?.getDisplayName(d) ?? "")
                    c.drawText(ownerInfo, rx + dp(20), listY + dp(76) * detail,
                               fitTextSize(c, ownerInfo, sp(21) * detailFont, textWidth, false), argb(UiPal.ivory), false, 0)
                    let stats = CustomUi.formatItemBrief(it)
                    c.drawText(stats, rx + dp(20), statsY,
                               fitTextSize(c, stats, sp(20) * detailFont, textWidth, true), UiColor.accent, true, 0)

                    drawSimpleBox(c, rx + dp(14), descBoxTop, rw - dp(28), descBoxH, i32(0xDD0A1222), UiPal.rowBorder)
                    let shopDesc = it.desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "(설명 없음)" : it.desc
                    drawWrappedText(c, shopDesc, rx + dp(24), descBoxTop + sp(24) * detailFont,
                                    rw - dp(48), descBoxH - sp(24) * detailFont - dp(8), sp(19) * detailFont, UiPal.ivory)

                    let totalSellGold = it.sellPrice() * shopQty
                    if stackable {
                        let qtyText = "판매 수량: \(shopQty) / \(maxQty) (+\(totalSellGold)G)"
                        c.drawText(qtyText, rx + dp(20), qtyLabelY,
                                   fitTextSize(c, qtyText, sp(21) * detailFont, textWidth, true), argb(UiPal.ivory), true, 0)
                        let qBtnW = (rw - dp(40) - gap * 3) / 4
                        drawPillButton(c, rx + dp(20), controlY, qBtnW, controlH, "-1", false, { [unowned self] in
                            self.shopQty = max(1, self.shopQty - 1)
                        })
                        drawPillButton(c, rx + dp(20) + (qBtnW + gap), controlY, qBtnW, controlH, "+1", false, { [unowned self] in
                            self.shopQty = min(maxQty, self.shopQty + 1)
                        })
                        drawPillButton(c, rx + dp(20) + 2 * (qBtnW + gap), controlY, qBtnW, controlH, "+5", false, { [unowned self] in
                            self.shopQty = min(maxQty, self.shopQty + 5)
                        })
                        drawPillButton(c, rx + dp(20) + 3 * (qBtnW + gap), controlY, qBtnW, controlH, "전부", false, { [unowned self] in
                            self.shopQty = maxQty
                        })
                    } else {
                        c.drawText("판매 수량: 1개 (+\(totalSellGold)G)", rx + dp(20), qtyLabelY,
                                   sp(21) * detailFont, argb(UiPal.ivory), true, 0)
                    }

                    let sellCount = shopQty
                    let sellBtnLabel = stackable
                        ? "판매하기 (\(sellCount)개, +\(totalSellGold) G)"
                        : "판매하기 (+\(totalSellGold) G)"
                    drawButton(c, rx + dp(20), buyY, rw - dp(40), buyHeight, sellBtnLabel, true, { [unowned self] in
                        self.sellShopItem(entry, it, sellCount)
                    })
                }
            }
        }
    }

    func countShopItem(_ item: GameData.ItemDef, _ recipient: Unit?) -> Int {
        var count = 0
        if item.category == GameData.ItemDef.CAT_CONSUMABLE {
            for i in 0..<eng.bagItemIds.count where eng.bagItemIds[i] == item.id { count += eng.bagItemCounts[i] }
        } else if let r = recipient {
            for id in r.bag where id == item.id { count += 1 }
            if r.equipWeapon == item.id { count += 1 }
            if r.equipArmor == item.id { count += 1 }
            if r.equipAcc1 == item.id { count += 1 }
            if r.equipAcc2 == item.id { count += 1 }
        }
        return count
    }

    func handleShopAction(_ action: InputAction) {
        if action == .unitList {
            openUnitSheetFromShop()
            return
        }
        if action == .minimap {
            shopSellTab.toggle()
            shopSelectedRow = 0
            scrollOffset = 0
            shopQty = 1
            return
        }
        let slots = shopSellTab ? getShopSellEntries() : shopItemIds
        if slots.isEmpty || eng.data == nil { return }
        shopSelectedRow = min(shopSelectedRow, slots.count - 1)
        if action == .up || action == .down {
            shopSelectedRow = (shopSelectedRow + slots.count + (action == .up ? -1 : 1)) % slots.count
            shopQty = 1
            return
        }
        let selected = slots[shopSelectedRow]
        guard let item = eng.getData().getItem(shopSellTab ? sellEntryItem(selected) : selected) else { return }
        if shopSellTab {
            // Android v1.0.50: left/right adjust the sell quantity of a stacked consumable.
            let maxQty = selected < 1000 ? max(1, eng.bagItemCounts[selected]) : 1
            shopQty = max(1, min(maxQty, shopQty))
            if action == .confirm {
                sellShopItem(selected, item, shopQty)
            } else if (action == .left || action == .right) && selected < 1000 {
                let step = action == .left ? -1 : 1
                shopQty = max(1, min(maxQty, shopQty + step))
            }
            return
        }
        let party = getPartyHeroes()
        if action == .confirm {
            buyShopItem(item, party)
        } else if action == .left || action == .right {
            let step = action == .left ? -1 : 1
            if item.category == GameData.ItemDef.CAT_CONSUMABLE {
                shopQty = max(1, min(20, shopQty + step))
            } else if !party.isEmpty {
                shopRecipientIdx = (shopRecipientIdx + party.count + step) % party.count
            }
        }
    }

    func buyShopItem(_ item: GameData.ItemDef, _ party: [Unit]) {
        let consumable = item.category == GameData.ItemDef.CAT_CONSUMABLE
        let cost = item.price * (consumable ? shopQty : 1)
        if eng.gold < cost { return }
        let ok = consumable ? eng.giveItemToParty(item.id, shopQty)
                            : (!party.isEmpty && party[min(shopRecipientIdx, party.count - 1)].addToBag(item.id))
        if ok {
            eng.addGold(-cost)
            eng.playWav("myturn", false)
            eng.showBanner(item.name + " 구입 완료!", 1400)
        } else {
            eng.showBanner("소지품 칸이 부족합니다!", 1400)
        }
    }

    /// Shop sell list: party consumables (bag index) and each hero's carried gear (1000 + slot*4 + bag slot).
    func getShopSellEntries() -> [Int] {
        var list = getActiveBagSlots()
        for i in 0..<10 {
            guard let u = eng.units[i], u.isPlayerControlled(), u.isActive() else { continue }
            var b = 0
            while b < u.bag.count && b < 4 {
                if u.bag[b] > 0 { list.append(1000 + i * 4 + b) }
                b += 1
            }
        }
        return list
    }

    func sellEntryItem(_ entry: Int) -> Int {
        if entry < 1000 { return eng.bagItemIds[entry] }
        guard let u = eng.units[(entry - 1000) / 4] else { return 0 }
        return u.bag[(entry - 1000) % 4]
    }

    /// Android v1.0.50: `qty` stacked consumables sell in one go (clamped to what is held);
    /// carried gear (entry >= 1000) is always a single piece. The default keeps the old
    /// two-argument call sites selling exactly one.
    func sellShopItem(_ entry: Int, _ item: GameData.ItemDef, _ qty: Int = 1) {
        if entry >= 1000 {
            guard let u = eng.units[(entry - 1000) / 4] else { return }
            let b = (entry - 1000) % 4
            if u.bag[b] != item.id { return }
            u.bag[b] = 0
            eng.addGold(item.sellPrice())
            eng.playWav("myturn", false)
            eng.showBanner(item.name + " 판매 (+\(item.sellPrice())G)", 1200)
            shopQty = 1
            return
        }
        // Java consumePartyBagSlot(bagIdx, qty) returns how many were actually taken.
        // The GameEngine quantity overload is another branch's file, so take them one by
        // one through the existing single-consume API with the same clamping.
        var sold = 0
        let want = max(1, qty)
        while sold < want && entry >= 0 && entry < eng.bagItemIds.count
                && eng.bagItemIds[entry] == item.id && eng.bagItemCounts[entry] > 0 {
            eng.consumePartyBagSlot(entry)
            sold += 1
        }
        if sold <= 0 { return }
        let earned = item.sellPrice() * sold
        eng.addGold(earned)
        eng.playWav("myturn", false)
        let label = sold > 1 ? item.name + " x\(sold)" : item.name
        eng.showBanner(label + " 판매 (+\(earned)G)", 1200)
        shopQty = 1
    }

    /// FT.EXE "상점을 나갑니까?" / FT2.EXE "가게를 나갑니까?" before leaving.
    func requestCloseShop() {
        openYesNo("상점", eng.isFt2() ? "가게를 나갑니까?" : "상점을 나갑니까?", { [unowned self] in self.closeShop() },
                  { [unowned self] in self.overlay = .shop })
    }

    func closeShop() {
        closeAllOverlays()
        eng.eventVm.onShopClosed()
    }

    // MARK: - FT2 exp distribution

    func renderExpDistribution(_ c: UiCanvas) {
        let mw = modalWidth(960, 28)
        let mh = min(Float(screenH) - dp(28), dp(640))
        let mx = (Float(screenW) - mw) / 2
        let my = (Float(screenH) - mh) / 2
        drawModalFrame(c, mx, my, mw, mh, "경험치 배분   |   남은 EXP: \(expPoolRemain) / \(expPoolTotal)", closeAction: nil)

        let labels = ["-10", "-1", "+1", "+10", "ALL"]
        let rh = min(dp(64), max(dp(36), (mh - dp(160)) / Float(max(1, expParty.count))))
        let vis = max(1, Int((mh - dp(160) + 1) / rh))
        clampScroll(expParty.count, vis)
        var i = 0
        while i < vis && scrollOffset + i < expParty.count {
            let idx = scrollOffset + i
            let u = expParty[idx]
            let ry = my + dp(76) + Float(i) * rh
            let focused = showsPadFocus && focusIdx == idx
            let bx = mx + mw * 0.43
            let gap = dp(5)
            let bw = (mx + mw - dp(18) - bx - gap * 4) / 5
            let textSize = min(sp(20), rh * 0.32)
            drawExpRow(c, u, expAlloc[idx], mx + dp(24), ry, bx - gap * 2 - (mx + dp(24)), rh, textSize)
            for j in 0..<labels.count {
                drawPillButton(c, bx + Float(j) * (bw + gap), ry + dp(3), bw, min(dp(48), rh - dp(6)), labels[j],
                               focused && expColumn == j, { [unowned self] in self.applyExpAction(idx, j) }, true)
            }
            i += 1
        }

        let by = my + mh - dp(72)
        let bw = min(dp(220), (mw - dp(54)) / 2)
        drawButton(c, mx + dp(18), by, bw, dp(54), "균등 배분", false, { [unowned self] in self.splitExpEvenly() })
        drawButton(c, mx + mw - dp(18) - bw, by, bw, dp(54), "배분 확정 ✓", true, { [unowned self] in self.commitExpDistribution() })
        if vis < expParty.count && mw >= dp(390) {
            let center = mx + mw / 2
            let navWidth = min(dp(54), (mw - bw * 2 - dp(54)) / 2)
            drawPillButton(c, center - navWidth - dp(2), by, navWidth, dp(54), "▲", false, { [unowned self] in self.handleExpAction(.up) })
            drawPillButton(c, center + dp(2), by, navWidth, dp(54), "▼", false, { [unowned self] in self.handleExpAction(.down) })
        }
    }

    /// Level reached after adding `gain`; same threshold as CombatEngine.awardExpAndLevelUp (exp >= level*100).
    static func previewLevel(_ level: Int, _ exp: Int, _ gain: Int) -> Int {
        var lv = level
        let e = Int64(exp) + Int64(max(0, gain))
        while lv < 99 && e >= Int64(lv) * 100 { lv += 1 }
        return lv
    }

    /// Per-character EXP readout for the guild reward split (Android v1.0.28): the bar carries
    /// "current / next (+allotted)" and the name line previews the level the allotment reaches.
    func drawExpRow(_ c: UiCanvas, _ u: Unit, _ alloc: Int, _ x: Float, _ ry: Float, _ w: Float, _ rh: Float, _ textSize: Float) {
        let after = Self.previewLevel(u.level, u.exp, alloc)
        let head = u.getDisplayName(eng.getData()) + "  Lv.\(u.level)" + (after > u.level ? " → \(after)" : "")
        c.drawText(head, x, ry + rh * 0.36, textSize, argb(after > u.level ? UiPal.goldBright : UiPal.ivory), true, 0)

        let lo = max(0, (u.level - 1) * 100)
        let hi = max(lo + 1, u.level * 100)
        let bw = max(dp(60), w)
        let bh = max(dp(14), min(dp(24), rh * 0.34))
        let by = ry + rh * 0.50
        let cur = max(0, min(1, Float(u.exp - lo) / Float(hi - lo)))
        let add = max(0, min(1, Float(u.exp + alloc - lo) / Float(hi - lo)))
        c.fillRoundRect(x, by, bw, bh, bh / 2, 0xC008_1A3C)
        if add > cur { c.fillRoundRect(x, by, max(bh, bw * add), bh, bh / 2, 0xFF3F_D27A) }
        if cur > 0 { c.fillRoundRect(x, by, max(bh, bw * cur), bh, bh / 2, argb(UiPal.goldMid)) }
        c.strokeRoundRect(x, by, bw, bh, bh / 2, dp(1.2), argb(UiPal.rowBorder))
        let nums = "\(u.exp) / \(hi)" + (alloc > 0 ? "  (+\(alloc))" : "")
        let ts = min(textSize * 0.86, bh * 0.82)
        c.drawText(nums, x + bw / 2, by + bh / 2 + ts * 0.36, ts, argb(UiPal.ivory), true, 1)
    }

    func handleExpAction(_ action: InputAction) {
        let count = expParty.count
        if count == 0 { return }
        switch action {
        case .up: focusIdx = (focusIdx + count - 1) % count
        case .down: focusIdx = (focusIdx + 1) % count
        case .left: expColumn = (expColumn + 4) % 5
        case .right: expColumn = (expColumn + 1) % 5
        case .confirm: applyExpAction(focusIdx, expColumn)
        case .minimap: splitExpEvenly()
        default: break
        }
    }

    func applyExpAction(_ row: Int, _ column: Int) {
        let amounts = [-10, -1, 1, 10, expPoolRemain]
        focusIdx = row
        expColumn = column
        adjustExp(row, amounts[column])
    }

    func splitExpEvenly() {
        if expParty.isEmpty { return }
        let each = expPoolTotal / expParty.count
        let remainder = expPoolTotal % expParty.count
        for i in 0..<expParty.count { expAlloc[i] = each + (i == 0 ? remainder : 0) }
        expPoolRemain = 0
    }

    func adjustExp(_ idx: Int, _ delta: Int) {
        if delta > 0 {
            let give = min(delta, expPoolRemain)
            expAlloc[idx] += give
            expPoolRemain -= give
        } else {
            let take = min(-delta, expAlloc[idx])
            expAlloc[idx] -= take
            expPoolRemain += take
        }
    }

    /// Android v1.0.16: confirming with EXP left over asks first (leftover points are lost).
    func commitExpDistribution() {
        if expPoolRemain > 0 && !expParty.isEmpty {
            eng.playWav("click", false)
            let keepFocus = focusIdx
            openYesNo("경험치 배분", "아직 \(expPoolRemain) EXP가 남아 있습니다.\n배분하지 않은 경험치는 사라집니다.\n이대로 확정할까요?",
                      { [unowned self] in self.finishExpDistribution() },
                      { [unowned self] in self.overlay = .expDist; self.focusIdx = keepFocus })
            focusIdx = 1
            return
        }
        finishExpDistribution()
    }

    /// Android v1.0.48: pay the guild EXP once, then show each levelled character's name and
    /// before/after level in turn; EventVm stays held until the last acknowledgement.
    /// No level-up means no fanfare and no window.
    func finishExpDistribution() {
        var results: [String] = []
        for i in 0..<expParty.count where expAlloc[i] > 0 {
            let u = expParty[i]
            let before = u.level
            _ = eng.combat.awardExpAndLevelUp(eng.getData(), u, expAlloc[i])
            if u.level > before {
                results.append("\(u.getDisplayName(eng.getData()))\n레벨 \(before) → \(u.level)")
            }
        }
        nextLevelNotice(results)
    }

    private func nextLevelNotice(_ results: [String]) {
        guard let first = results.first else {
            closeAllOverlays()
            yesAction = nil
            choiceCancel = nil
            eng.eventVm.onExpDistClosed()
            return
        }
        let rest = Array(results.dropFirst())
        openYesNo("레벨 업", first, { [unowned self] in self.nextLevelNotice(rest) }, nil)
        overlay = .levelNotice
        yesLabel = "확인"
        noLabel = nil
        eng.playWav("levelup", false)
    }

    // MARK: - settings

    func renderSettings(_ c: UiCanvas) {
        let mw = modalWidth(700, 28)
        // The window is only as tall as its rows (no empty strip at the bottom); it stops growing at `maxH` and then scrolls.
        let rows = settingVisibleRows()
        let rowH = dp(48)   // 9 collapsed rows (9 * 48 + 86 = 518) fit under maxH, so the folded screen needs no scrolling
        let maxH = min(Float(screenH) - dp(48), dp(540))
        let mh = min(maxH, dp(76) + Float(rows.count) * rowH + dp(10))
        let mx = (Float(screenW) - mw) / 2
        let my = (Float(screenH) - mh) / 2
        drawModalFrame(c, mx, my, mw, mh, "환경 설정")

        let cfg = eng.config
        let zoomLabels = ["4:3 맞춤", "전체 채우기", "1.25x 확대"]
        func onOff(_ b: Bool) -> String { b ? "ON" : "OFF" }
        func shown(_ b: Bool) -> String { b ? "표시" : "숨김" }
        // Text of every setting, indexed by the flat setting index (the same index `toggleSetting` takes).
        let texts: [String] = [
            "화면 선명도 (필터): " + cfg.getPixelFilterName(),
            "배속 고정 (상시 배속): " + cfg.getFixedSpeedName(),
            "R2 가속 속도: \(cfg.r2Speed)x (대사는 직접 넘김)",
            "R2 버튼 동작: " + cfg.getR2ModeName(),
            "진동 세기: " + cfg.getHapticStrengthName(),
            "대사창: " + (cfg.originalUi ? "원본 그대로" : (cfg.translucentWindows ? "크게 · 반투명" : "크게 · 기본")),
            "컨트롤러 배열: " + cfg.getControllerLayoutName(),
            "가상 패드 크기: " + cfg.getPadScaleName(),
            "가상 패드 투명도: " + cfg.getPadOpacityName(),
            eng.physicalGamepadConnected
                ? ("조작 모드: 물리패드 + 화면터치 (자동 | 기본: " + (cfg.virtualGamepadEnabled ? "가상패드" : "화면터치") + ")")
                : ("조작 모드: " + (cfg.virtualGamepadEnabled ? "가상패드 모드 (타일 터치 차단)" : "화면터치 모드 (가상패드 숨김)")),
            "UI 글자 크기: " + cfg.getUiScaleName(),
            "화면 비율 (L2 버튼): " + zoomLabels[cfg.zoomMode],
            "음성 대사 (Voice): " + onOff(cfg.voiceMode),
            "BGM 음악: " + onOff(cfg.bgmEnabled),
            "BGM 음원: " + (cfg.preferMidi ? "MIDI" : "MP3 / OGG 고음질"),
            "효과음 (SFX): " + onOff(cfg.sfxEnabled),
            "음성 볼륨: " + GameConfig.levelName(cfg.voiceLevel),
            "BGM 볼륨: " + GameConfig.levelName(cfg.bgmLevel),
            "효과음 볼륨: " + GameConfig.levelName(cfg.sfxLevel),
            "아군 전투 연출 생략: " + onOff(cfg.skipAllyBattleAnim),
            "적군 전투 연출 생략: " + onOff(cfg.skipEnemyBattleAnim),
            "장애물 뒤 유닛 투시: " + onOff(cfg.showHiddenBehindObstacles),
            "상단 버튼 · 유닛: " + shown(cfg.hudUnitButton),
            "상단 버튼 · 지도: " + shown(cfg.hudMapButton),
            "상단 버튼 · 저장: " + shown(cfg.hudSaveButton),
            "상단 버튼 · 치트: " + shown(cfg.hudCheatButton),
            "상단 버튼 · 메뉴: " + (cfg.hudMenuButton ? "표시 (빈 칸 터치로도 열림)" : "숨김 (빈 칸 터치로 열림)"),
            "전멸 후: " + (cfg.restartStageOnWipe ? "스테이지 재시작 (편의)" : "타이틀로 (원작)"),
            "이동 후 자동 공격 지정: " + (cfg.autoAttackAfterMove ? "켜짐 (원작처럼 바로 대상 선택)" : "꺼짐 (행동 메뉴부터)"),
            "FT2 전투 이동 속도: " + (cfg.ft2CalmRunPace ? "FT1과 같게 (편의)" : "원작 그대로"),
            "저장·불러오기 확인: " + (cfg.confirmSaveLoad ? "항상 묻기 (편의)" : "덮어쓸 때만 (원작)"),
            "가상 패드 위치 커스텀: " + (cfg.hasCustomPadLayout() ? "사용자 지정 (터치 편집 ▶)" : "기본 위치 (터치 편집 ▶)"),
        ]
        let vis = max(1, Int((mh - dp(76) - dp(10)) / rowH + 0.0001))
        clampScroll(rows.count, vis)
        let needsBar = rows.count > vis
        let rw = mw - dp(36) - (needsBar ? dp(40) : 0)      // rows leave room for the scrollbar on the right
        var i = 0
        while i < vis && scrollOffset + i < rows.count {
            let idx = scrollOffset + i
            let ry = my + dp(76) + Float(i) * rowH
            switch rows[idx] {
            case .group(let g):
                let open = settingsOpenGroups.contains(g)
                drawMenuRow(c, mx + dp(18), ry, rw, rowH - dp(8), Self.settingGroups[g].title, focusIdx == idx, { [unowned self] in
                    self.focusIdx = idx
                    self.activateSettingRow(idx)
                })
                c.drawText(open ? "▲" : "▼", mx + dp(18) + rw - dp(36), ry + (rowH - dp(8)) * 0.67, sp(22), argb(UiPal.goldBright), true, 1)
            case .setting(let flat):
                let inGroup = Self.settingGroups.contains { $0.members.contains(flat) }
                let ind = inGroup ? dp(22) : 0
                drawMenuRow(c, mx + dp(18) + ind, ry, rw - ind, rowH - dp(8), texts[flat], focusIdx == idx, { [unowned self] in
                    self.focusIdx = idx
                    self.toggleSetting(flat)
                })
                if let volumeIndex = Self.volumeRow(flat) {
                    drawLevelControl(c, mx + dp(18) + ind, ry, rw - ind, rowH - dp(8), volumeIndex)
                }
            }
            i += 1
        }
        // Scrollbar on the right edge of the window (drag or tap the track).
        if needsBar {
            let trackX = mx + mw - dp(30), trackW = dp(12)
            let trackY = my + dp(76), trackH = Float(vis) * rowH - dp(8)
            let thumbH = max(dp(34), trackH * Float(vis) / Float(rows.count))
            let maxOff = max(1, rows.count - vis)
            let thumbY = trackY + (trackH - thumbH) * Float(scrollOffset) / Float(maxOff)
            c.fillRoundRect(trackX, trackY, trackW, trackH, trackW / 2, argb(-15458728))
            c.fillRoundRect(trackX, thumbY, trackW, thumbH, trackW / 2, argb(draggingSettingsBar ? UiPal.goldBright : UiPal.goldMid))
            settingsBar = (trackX, trackY, trackW, trackH, thumbH, rows.count, vis)
        } else {
            settingsBar = nil
        }
    }

    /// Scrollbar drag / tap on the settings window: puts the thumb centre at `y`.
    func scrollSettings(toY y: Float) {
        guard let bar = settingsBar else { return }
        let travel = max(1, bar.h - bar.thumbH)
        let frac = max(0, min(1, (y - bar.y - bar.thumbH / 2) / travel))
        let maxOff = max(0, bar.total - bar.perPage)
        scrollOffset = Int((frac * Float(maxOff)).rounded())
        // keep the focused row on the visible page, otherwise the next frame would scroll back to it
        focusIdx = max(scrollOffset, min(scrollOffset + bar.perPage - 1, focusIdx))
    }

    // MARK: settings groups (fold-out sections)

    enum SettingRow: Equatable {
        case setting(Int)   // flat setting index, the one `toggleSetting` takes
        case group(Int)     // index into `settingGroups`
    }

    /// Fold-out sections of the settings screen. `members` are flat setting indexes, in display order.
    static let settingGroups: [(title: String, members: [Int])] = [
        ("조작 및 UI, 화면", [9, 10, 11, 0]),
        ("음성 및 BGM, 효과음", [12, 13, 14, 15, 16, 17, 18]),
        ("아군 및 적군 연출 생략, 장애물 유닛 투시", [19, 20, 21]),
        ("상단 버튼", [22, 23, 24, 25, 26]),
        ("컨트롤러 및 가상패드", [6, 7, 8, 4, 31]),
        ("배속 및 R2 가속 버튼 동작", [1, 2, 3]),
    ]

    /// Top-level order of the settings screen: a flat index is a plain row, `-n-1` stands for group n.
    private static let settingTopLevel: [Int] = [-1, -2, -3, -4, -5, -6, 5, 27, 28, 29, 30]

    /// Rows currently on screen (a group's members only while it is unfolded).
    func settingVisibleRows() -> [SettingRow] {
        var out: [SettingRow] = []
        for t in Self.settingTopLevel {
            if t >= 0 { out.append(.setting(t)); continue }
            let g = -t - 1
            out.append(.group(g))
            if settingsOpenGroups.contains(g) { for m in Self.settingGroups[g].members { out.append(.setting(m)) } }
        }
        return out
    }

    /// Flat setting index of a visible row, nil for a group header.
    func settingFlatIndex(_ visibleIdx: Int) -> Int? {
        let rows = settingVisibleRows()
        guard visibleIdx >= 0, visibleIdx < rows.count, case .setting(let f) = rows[visibleIdx] else { return nil }
        return f
    }

    /// Confirm / tap on a visible row: fold or unfold a group, or change a setting.
    func activateSettingRow(_ visibleIdx: Int) {
        let rows = settingVisibleRows()
        guard visibleIdx >= 0, visibleIdx < rows.count else { return }
        switch rows[visibleIdx] {
        case .group(let g):
            eng.playWav("click", false)
            if settingsOpenGroups.contains(g) { settingsOpenGroups.remove(g) } else { settingsOpenGroups.insert(g) }
        case .setting(let f):
            toggleSetting(f)
        }
    }

    /// Display order of the three volume rows: 음성 (voice) -> BGM -> 효과음 (SFX). Values are the `which` codes used by
    /// `volumeLevel` / `setVolumeLevel` (0 = BGM, 1 = SFX, 2 = voice), so only this table and the row texts decide the order.
    static let volumeRowOrder = [2, 0, 1]

    /// `which` code (0 = BGM, 1 = SFX, 2 = voice) for the three volume rows, nil for every other row.
    static func volumeRow(_ idx: Int) -> Int? {
        idx >= volumeSettingFirst && idx < volumeSettingFirst + volumeSettingCount ? volumeRowOrder[idx - volumeSettingFirst] : nil
    }

    func volumeLevel(_ which: Int) -> Int {
        which == 0 ? eng.config.bgmLevel : (which == 1 ? eng.config.sfxLevel : eng.config.voiceLevel)
    }

    /// Sets one of the three levels, saves, and (for BGM) lets the engine push the new level on the next frame.
    func setVolumeLevel(_ which: Int, _ pct: Int, click: Bool = true) {
        let v = max(0, min(100, pct))
        if which == 0 { eng.config.bgmLevel = v } else if which == 1 { eng.config.sfxLevel = v } else { eng.config.voiceLevel = v }
        eng.config.save(eng.platform)
        if click { eng.pushMixLevelsIfChanged(); eng.playWav("click", false) }   // audible feedback at the new SFX level
    }

    /// "− [bar] +" on the right side of a volume row; tapping the bar sets the level by position.
    func drawLevelControl(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ which: Int) {
        let level = volumeLevel(which)
        let btnW = dp(52)
        let btnH = h - dp(14)
        let by = y + dp(7)
        var right = x + w - dp(8)
        drawPillButton(c, right - btnW, by, btnW, btnH, "+", false, { [unowned self] in
            self.setVolumeLevel(which, GameConfig.stepLevel(self.volumeLevel(which), 10))
        })
        right -= btnW + dp(6)
        drawPillButton(c, right - btnW, by, btnW, btnH, "−", false, { [unowned self] in
            self.setVolumeLevel(which, GameConfig.stepLevel(self.volumeLevel(which), -10))
        })
        right -= btnW + dp(10)
        let barW = min(dp(170), right - (x + w * 0.45))
        if barW < dp(60) { return }                       // narrow (phone portrait): buttons only
        let bx = right - barW
        let barH = dp(12)
        let barY = y + (h - barH) / 2
        c.fillRoundRect(bx, barY, barW, barH, barH / 2, argb(-15458728))
        let fillW = max(0, barW * Float(level) / 100)
        if fillW > 0 { c.fillRoundRect(bx, barY, fillW, barH, barH / 2, argb(level == 0 ? UiPal.muted : UiPal.goldBright)) }
        c.strokeRoundRect(bx, barY, barW, barH, barH / 2, 1.2, argb(UiPal.goldMid))
        hitBoxes.append(HitBox(bx - dp(6), y, barW + dp(12), h, "vol_bar_\(which)", { [unowned self] in
            let rel = (self.lastPtrX - bx) / barW
            self.setVolumeLevel(which, GameConfig.stepLevel(Int((max(0, min(1, rel)) * 100).rounded()), 0))
        }))
    }

    func toggleSetting(_ idx: Int) {
        eng.playWav("click", false)
        let cfg = eng.config
        if idx == 31 {   // Android v1.0.37: virtual-pad position customizer
            openPadCustomizer()
            return
        }
        if let which = Self.volumeRow(idx) {
            setVolumeLevel(which, GameConfig.cycleLevel(volumeLevel(which)), click: false)
            return
        }
        if idx == Self.hapticSetting {
            cfg.hapticStrength = (cfg.hapticStrength + 1) % 4
            cfg.save(eng.platform)
            return
        }
        if idx == Self.windowStyleSetting {
            // 원본 그대로 -> 크게·기본 -> 크게·반투명 -> 원본 그대로
            if cfg.originalUi {
                cfg.originalUi = false
                cfg.translucentWindows = false
            } else if !cfg.translucentWindows {
                cfg.translucentWindows = true
            } else {
                cfg.originalUi = true
                cfg.translucentWindows = false
            }
            cfg.save(eng.platform)
            return
        }
        let base = idx >= Self.volumeSettingFirst + Self.volumeSettingCount ? idx - Self.volumeSettingCount : idx
        switch base > Self.windowStyleSetting ? base - 2 : base {
        case 0: cfg.crispPixels.toggle()
        case 1: cfg.gameSpeed = (cfg.gameSpeed % 3) + 1
        case 2: cfg.r2Speed = cfg.r2Speed == 2 ? 3 : 2
        case 3:
            cfg.r2HoldMode.toggle()
            eng.clearHeldInputs()
        case 4:
            if eng.platform.editFaces() { return }
            cfg.setFaces(virtual: cfg.virtualFace() == FaceLayout.xbox ? FaceLayout.nintendo : FaceLayout.xbox,
                         physical: cfg.physicalFace() == FaceLayout.xbox ? FaceLayout.nintendo : FaceLayout.xbox)
        case 5: cfg.cyclePadScale()
        case 6: cfg.cyclePadOpacity()
        case 7:
            setControlMode(!cfg.virtualGamepadEnabled)
            return
        case 8: cfg.cycleUiScale()
        case 9: cfg.zoomMode = (cfg.zoomMode + 1) % 3
        case 10: cfg.voiceMode.toggle()
        case 11:
            cfg.bgmEnabled.toggle()
            if !cfg.bgmEnabled {
                eng.stopBgm()
            } else if eng.currentBgmId >= 0 {
                eng.playBgm(eng.currentBgmId)
            }
        case 12:
            cfg.preferMidi.toggle()
            if cfg.bgmEnabled && eng.currentBgmId >= 0 { eng.playBgm(eng.currentBgmId) }
        case 13: cfg.sfxEnabled.toggle()
        case 14: cfg.skipAllyBattleAnim.toggle()
        case 15: cfg.skipEnemyBattleAnim.toggle()
        case 16: cfg.showHiddenBehindObstacles.toggle()
        case 17: cfg.hudUnitButton.toggle()
        case 18: cfg.hudMapButton.toggle()
        case 19: cfg.hudSaveButton.toggle()
        case 20: cfg.hudCheatButton.toggle()
        case 21: cfg.hudMenuButton.toggle()
        case 22: cfg.restartStageOnWipe.toggle()
        case 23: cfg.autoAttackAfterMove.toggle()
        case 24: cfg.ft2CalmRunPace.toggle()
        case 25: cfg.confirmSaveLoad.toggle()
        default: break
        }
        cfg.save(eng.platform)
    }

    // MARK: - cheat menu

    func renderCheatMenu(_ c: UiCanvas) {
        let mw = modalWidth(820, 28)
        let mh = min(Float(screenH) - dp(24), dp(670))
        let mx = (Float(screenW) - mw) / 2
        let my = (Float(screenH) - mh) / 2
        drawModalFrame(c, mx, my, mw, mh, "치트 & 편의 기능")

        let ch = eng.cheats
        func onOff(_ b: Bool) -> String { b ? "ON" : "OFF" }
        let rows = [
            "[토글] 무적 모드 (피해 0 + MP 무제한): " + onOff(ch.godMode),
            "[토글] 일격 필살 (아군 공격 999 데미지): " + onOff(ch.oneHitKill),
            "[토글] 무한 행동 (이동/공격 후 턴 유지): " + onOff(ch.infiniteActions),
            "[토글] 획득 경험치 5배: " + onOff(ch.expMultiplier5x),
            "[토글] 맵 타일 좌표/고도 디버그: " + onOff(ch.showMapDebug),
            "[실행] 소지금을 999,999 Gold로 채우기",
            "[실행] 아군 전원 HP/MP/상태/행동 완전 회복",
            "[실행] 아군 전원 레벨 +1",
            "[실행] 현재 스테이지 즉시 클리어",
            "[이동] 스테이지 워프 (선택 화면)",
        ]
        let rowH = dp(58)
        let vis = max(1, Int((mh - dp(136)) / rowH))
        clampScroll(rows.count, vis)
        var i = 0
        while i < vis && scrollOffset + i < rows.count {
            let idx = scrollOffset + i
            drawMenuRow(c, mx + dp(18), my + dp(76) + Float(i) * rowH, mw - dp(36), rowH - dp(8), rows[idx], focusIdx == idx, { [unowned self] in
                self.focusIdx = idx
                self.executeCheat(idx)
            })
            i += 1
        }
        drawScrollFooter(c, mx, my + mh - dp(50), mw, rows.count, vis)
    }

    func executeCheat(_ idx: Int) {
        let ch = eng.cheats
        switch idx {
        case 0: ch.godMode.toggle()
        case 1: ch.oneHitKill.toggle()
        case 2: ch.infiniteActions.toggle()
        case 3: ch.expMultiplier5x.toggle()
        case 4: ch.showMapDebug.toggle()
        case 5: eng.cheatAddGold()
        case 6: eng.cheatFullRestoreParty()
        case 7: eng.cheatLevelUpParty()
        case 8: eng.triggerStageClear()
        case 9: openStageSelect()
        default: break
        }
    }
}
