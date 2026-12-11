// On-screen gamepad (Java CustomUi.renderVirtualGamepad + drawSleek*, CustomUi.java 2463-2655, real source).
// Drawn LAST in render() so its hit boxes sit on top of everything (Java: `if (usePad) renderVirtualGamepad(c)`).
// Colors are 0xAARRGGBB UInt32 literals exactly as in the Java; ids start with "v_" (no menu haptic on release).

import Foundation

extension CustomUi {
    private func argbWithAlpha(_ alpha: Int, _ rgb: UInt32) -> UInt32 { (UInt32(max(0, min(255, alpha))) << 24) | rgb }

    func renderVirtualGamepad(_ c: UiCanvas) {
        let ps = padScale()
        let portrait = isPortrait
        let a = max(70, min(235, Int(eng.config.virtualPadOpacity * 255)))
        let aSoft = max(45, a - 40)
        let glassFill = argbWithAlpha(a, 0x101521)
        let glassInner = argbWithAlpha(aSoft, 0x222C42)
        let rimSilver = argbWithAlpha(min(255, a + 35), 0xDCE6FA)
        let rimSub = argbWithAlpha(min(255, a - 10), 0x8BA0C4)

        let launcher = eng.state == .launcher
        let story = eng.state == .storyScroll
        let event = eng.state == .event
        let battle = eng.isInBattleState()
        let unitSheet = overlay == .unitSheet
        let fieldPad = overlay == .none && (battle || eng.state == .town)
        let l1Sub = launcher ? "폴더" : (unitSheet ? "이전 유닛" : (fieldPad ? "이전" : ""))
        let aRole = overlay == .minimap ? "이동" : ((overlay == .none && (story || event)) ? "계속" : "확인")
        let bRole = overlay == .expDist ? "배분 확정" : (overlay != .none ? "뒤로" : "취소")
        let xRole = unitSheet ? (sheetFromShop ? "상점" : "닫기") : ((fieldPad || overlay == .shop) ? "유닛" : "")
        let yRole: String
        switch overlay {
        case .minimap: yRole = "닫기"
        case .shop: yRole = "사기/팔기"
        case .expDist: yRole = "균등 배분"
        case .saveLoad: yRole = "슬롯 삭제"
        default: yRole = (fieldPad && battle) ? "지도" : ""
        }

        // --- shoulder triggers ---
        let shScale = min(1.22, max(0.9, ps * 0.92))
        let shW = dp(104) * shScale
        let shH = dp(44) * shScale
        let shY: Float = portrait ? Float(screenH) + dp(10) : dp(72)
        let secondTriggerY: Float = portrait ? shY : shY + shH + dp(10)

        drawSleekTrigger(c, dp(14), shY, shW, shH, "L2", "화면비", glassFill, rimSub, false, "v_l2") { [unowned self] in
            self.eng.onActionDown(.zoomToggle)
        }
        drawSleekTrigger(c, portrait ? dp(22) + shW : dp(14), secondTriggerY, shW, shH, "L1", l1Sub, glassFill, rimSub, false, "v_l1") { [unowned self] in
            self.eng.onActionDown(.prevUnit)
        }

        let r2W = shW * 1.24
        let fastOn = eng.isFastForwardActive()
        let r2Fill = fastOn ? argbWithAlpha(min(255, a + 35), 0x7A4B0E) : glassFill
        let r2Rim: UInt32 = fastOn ? 0xFFFFD86B : rimSilver
        let r2Sub = fastOn ? "배속 \(eng.getEffectiveSpeed())x" : (eng.config.r2HoldMode ? "배속" : "배속 1x")
        drawSleekHoldTrigger(c, Float(screenW) - dp(14) - r2W, shY, r2W, shH, "R2", r2Sub, r2Fill, r2Rim, fastOn, "v_r2", { [unowned self] in
            self.eng.onActionDown(.speedCycle)
        }, { [unowned self] in
            self.eng.onActionUp(.speedCycle)
        })
        let unactedCnt = (overlay == .none && eng.state == .battlePlayer) ? eng.countUnactedAllies() : 0
        let r1Sub = launcher ? "ZIP" : (unitSheet ? "다음 유닛" : (unactedCnt > 0 ? "미행동(\(unactedCnt))" : (fieldPad ? "다음" : "")))
        let r1X = Float(screenW) - dp(14) - shW - (portrait ? r2W + dp(8) : 0)
        drawSleekTrigger(c, r1X, secondTriggerY, shW, shH, "R1", r1Sub, glassFill, unactedCnt > 0 ? 0xFF66E8A0 : rimSub, false, "v_r1") { [unowned self] in
            self.eng.onActionDown(.nextUnit)
        }

        // --- bottom-left: cross D-pad + (-) capsule ---
        let arm = dp(60) * ps
        let crossR = arm * 1.5
        let cx = padLeftCenter(ps)
        let cy = Float(surfaceH) - crossR - dp(16)

        let sysW = dp(82) * min(1.2, ps)
        let sysH = dp(34) * min(1.2, ps)
        let cheat = fieldPad || overlay == .cheatMenu
        drawSleekCapsule(c, cx - sysW / 2, cy - crossR - sysH - dp(14), sysW, sysH, cheat ? "−  치트" : "−", glassFill, rimSub, "v_sel") { [unowned self] in
            if cheat { self.eng.onActionDown(.cheatMenu) }
        }

        c.fillCircle(cx, cy, crossR * 1.04, argbWithAlpha(a / 3, 0x090D18))
        c.strokeCircle(cx, cy, crossR * 1.04, 1.2, argbWithAlpha(a / 2, 0x7F95BA))

        let barLen = arm * 2.95
        let barRad = arm * 0.24
        c.fillRoundRect(cx - arm / 2, cy - barLen / 2, arm, barLen, barRad, glassFill)
        c.fillRoundRect(cx - barLen / 2, cy - arm / 2, barLen, arm, barRad, glassFill)
        c.strokeRoundRect(cx - arm / 2, cy - barLen / 2, arm, barLen, barRad, 1.6, rimSilver)
        c.strokeRoundRect(cx - barLen / 2, cy - arm / 2, barLen, arm, barRad, 1.6, rimSilver)
        c.fillRect(cx - arm * 0.48, cy - arm * 0.48, arm * 0.96, arm * 0.96, glassFill)
        c.fillCircle(cx, cy, arm * 0.26, glassInner)
        c.strokeCircle(cx, cy, arm * 0.26, 1.0, rimSub)

        let chevSz = sp(19) * min(1.25, ps * 0.92)
        drawDpadArmHit(c, cx, cy - arm * 0.98, arm, arm * 1.05, "▲", chevSz, "v_up") { [unowned self] in self.eng.onActionDown(.up) }
        drawDpadArmHit(c, cx, cy + arm * 0.98, arm, arm * 1.05, "▼", chevSz, "v_dn") { [unowned self] in self.eng.onActionDown(.down) }
        drawDpadArmHit(c, cx - arm * 0.98, cy, arm * 1.05, arm, "◀", chevSz, "v_lt") { [unowned self] in self.eng.onActionDown(.left) }
        drawDpadArmHit(c, cx + arm * 0.98, cy, arm * 1.05, arm, "▶", chevSz, "v_rt") { [unowned self] in self.eng.onActionDown(.right) }

        // --- bottom-right: ABXY diamond ---
        let btnR = dp(35) * ps
        let spread = dp(60) * ps
        let rx = Float(screenW) - padRightInset(ps)
        let ry = Float(surfaceH) - (spread + btnR) - dp(22)

        drawSleekCapsule(c, rx - sysW / 2, ry - spread - btnR - sysH - dp(14), sysW, sysH, "+  메뉴", glassFill, rimSub, "v_sta") { [unowned self] in
            self.eng.onActionDown(.menu)
        }

        c.fillCircle(rx, ry, spread + btnR * 1.04, argbWithAlpha(a / 3, 0x090D18))
        c.strokeCircle(rx, ry, spread + btnR * 1.04, 1.2, argbWithAlpha(a / 2, 0x7F95BA))

        let ringA: UInt32 = 0xEE3CE088   // emerald  = confirm
        let ringB: UInt32 = 0xEEFF5C6C   // coral    = cancel
        let ringX: UInt32 = 0xEE58A6FF   // cobalt   = unit sheet
        let ringY: UInt32 = 0xEEFFCB52   // amber    = minimap

        if !eng.config.xboxControllerLayout {
            // Switch layout: right=A, bottom=B, top=X, left=Y
            drawSleekFaceBtn(c, rx + spread, ry, btnR, "A", aRole, glassFill, ringA, ps, "v_a") { [unowned self] in self.eng.onActionDown(.confirm) }
            drawSleekFaceBtn(c, rx, ry + spread, btnR, "B", bRole, glassFill, ringB, ps, "v_b") { [unowned self] in self.eng.onActionDown(.cancel) }
            drawSleekFaceBtn(c, rx, ry - spread, btnR, "X", xRole, glassFill, ringX, ps, "v_x") { [unowned self] in self.eng.onActionDown(.unitList) }
            drawSleekFaceBtn(c, rx - spread, ry, btnR, "Y", yRole, glassFill, ringY, ps, "v_y") { [unowned self] in self.eng.onActionDown(.minimap) }
        } else {
            // Xbox layout: bottom=A, right=B, left=X, top=Y
            drawSleekFaceBtn(c, rx, ry + spread, btnR, "A", aRole, glassFill, ringA, ps, "v_a") { [unowned self] in self.eng.onActionDown(.confirm) }
            drawSleekFaceBtn(c, rx + spread, ry, btnR, "B", bRole, glassFill, ringB, ps, "v_b") { [unowned self] in self.eng.onActionDown(.cancel) }
            drawSleekFaceBtn(c, rx - spread, ry, btnR, "X", xRole, glassFill, ringX, ps, "v_x") { [unowned self] in self.eng.onActionDown(.unitList) }
            drawSleekFaceBtn(c, rx, ry - spread, btnR, "Y", yRole, glassFill, ringY, ps, "v_y") { [unowned self] in self.eng.onActionDown(.minimap) }
        }

        c.drawText(eng.config.xboxControllerLayout ? "XBOX" : "SWITCH", rx, Float(surfaceH) - dp(6), sp(11), 0x88A8BCDF, true, 1)
    }

    func drawSleekTrigger(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ code: String, _ sub: String,
                          _ fill: UInt32, _ rim: UInt32, _ active: Bool, _ id: String, _ act: @escaping () -> Void) {
        let pressed = id == pressedId
        let bg: UInt32 = pressed ? 0xDD2E497A : fill
        c.fillRoundRect(x, y, w, h, h * 0.46, bg)
        c.strokeRoundRect(x, y, w, h, h * 0.46, (active || pressed) ? 2.2 : 1.4, pressed ? 0xFFFFFFFF : rim)
        let text = sub.isEmpty ? code : code + " " + sub
        c.drawText(text, x + w / 2, y + h * 0.67, sp(16), active ? 0xFFFFF4BD : argb(UiPal.ivory), true, 1)
        hitBoxes.append(HitBox(x, y, w, h, id, act))
    }

    func drawSleekHoldTrigger(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ code: String, _ sub: String,
                              _ fill: UInt32, _ rim: UInt32, _ active: Bool, _ id: String,
                              _ onPress: @escaping () -> Void, _ onRelease: @escaping () -> Void) {
        let pressed = id == pressedId
        let bg: UInt32 = pressed ? 0xDD8C560D : fill
        c.fillRoundRect(x, y, w, h, h * 0.46, bg)
        c.strokeRoundRect(x, y, w, h, h * 0.46, (active || pressed) ? 2.2 : 1.4, pressed ? 0xFFFFFFFF : rim)
        let text = sub.isEmpty ? code : code + " " + sub
        c.drawText(text, x + w / 2, y + h * 0.67, sp(16), (active || pressed) ? 0xFFFFF4BD : argb(UiPal.ivory), true, 1)
        hitBoxes.append(HitBox(x, y, w, h, id, press: onPress, release: onRelease))
    }

    func drawSleekCapsule(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ label: String,
                          _ fill: UInt32, _ rim: UInt32, _ id: String, _ act: @escaping () -> Void) {
        let pressed = id == pressedId
        c.fillRoundRect(x, y, w, h, h * 0.5, pressed ? 0xDD2C4673 : fill)
        c.strokeRoundRect(x, y, w, h, h * 0.5, pressed ? 1.8 : 1.2, pressed ? 0xFFFFFFFF : rim)
        c.drawText(label, x + w / 2, y + h * 0.68, sp(14), argb(UiPal.ivory), true, 1)
        hitBoxes.append(HitBox(x, y, w, h, id, act))
    }

    func drawDpadArmHit(_ c: UiCanvas, _ cx: Float, _ cy: Float, _ w: Float, _ h: Float, _ glyph: String,
                        _ fontSize: Float, _ id: String, _ act: @escaping () -> Void) {
        let pressed = id == pressedId
        if pressed { c.fillCircle(cx, cy, min(w, h) * 0.44, 0x557AC1FF) }
        c.drawText(glyph, cx, cy + fontSize * 0.36, fontSize, pressed ? 0xFFFFFFFF : 0xD8D4E2FA, true, 1)
        hitBoxes.append(HitBox(cx - w / 2, cy - h / 2, w, h, id, act))
    }

    func drawSleekFaceBtn(_ c: UiCanvas, _ cx: Float, _ cy: Float, _ r: Float, _ letter: String, _ role: String,
                          _ glassFill: UInt32, _ accentRing: UInt32, _ ps: Float, _ id: String, _ act: @escaping () -> Void) {
        let pressed = id == pressedId
        c.fillCircle(cx, cy, r, pressed ? ((0xCC << 24) | (accentRing & 0x00FF_FFFF)) : glassFill)
        c.strokeCircle(cx, cy, r - 2.5, 1.2, 0x33FFFFFF)
        c.strokeCircle(cx, cy, r, pressed ? 3.2 : 2.3, pressed ? 0xFFFFFFFF : accentRing)

        let letterSz = sp(24) * min(1.22, max(0.88, ps * 0.92))
        var roleSz = sp(12) * min(1.20, max(0.88, ps * 0.92))
        c.drawText(letter, cx, cy + letterSz * 0.14, letterSz, 0xFFFFFFFF, true, 1)
        if !role.isEmpty {
            roleSz = fitTextSize(c, role, roleSz, r * 1.6, false)
            c.drawText(role, cx, cy + r * 0.66, roleSz, 0xDCE2EEFF, true, 1)
        }
        hitBoxes.append(HitBox(cx - r * 1.08, cy - r * 1.08, r * 2.16, r * 2.16, id, act))
    }
}
