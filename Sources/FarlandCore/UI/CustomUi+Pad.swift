// On-screen gamepad (Java CustomUi.renderVirtualGamepad + drawSleek*, CustomUi.java 2463-2655, real source).
// Drawn LAST in render() so its hit boxes sit on top of everything (Java: `if (usePad) renderVirtualGamepad(c)`).
// Colors are 0xAARRGGBB UInt32 literals exactly as in the Java; ids start with "v_" (no menu haptic on release).

import Foundation

extension CustomUi {
    private func argbWithAlpha(_ alpha: Int, _ rgb: UInt32) -> UInt32 { (UInt32(max(0, min(255, alpha))) << 24) | rgb }

    /// Android v1.0.37 pad customizer: pixel delta of group `g`, clamped so the group's base
    /// bounds stay inside the screen (dp(6) margin). Records the drawn bounds for drag picking.
    func padGroupDelta(_ g: Int, _ bx: Float, _ by: Float, _ bw: Float, _ bh: Float) -> (dx: Float, dy: Float) {
        let o = eng.config.padOffset(g)
        var dx = o.x * Float(screenW)
        var dy = o.y * Float(surfaceH)
        dx = max(dp(6) - bx, min(Float(screenW) - dp(6) - bw - bx, dx))
        dy = max(dp(6) - by, min(Float(surfaceH) - dp(6) - bh - by, dy))
        padGroupBounds[g] = [bx + dx, by + dy, bw, bh]
        return (dx, dy)
    }

    func renderVirtualGamepad(_ c: UiCanvas, editMode: Bool = false) {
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

        // Android v1.0.37: L1/L2 move as one group (group 2), R1/R2 as group 3.
        let l1BaseX: Float = portrait ? dp(22) + shW : dp(14)
        let leftShW = (portrait ? l1BaseX + shW : dp(14) + shW) - dp(14)
        let leftShH = (portrait ? shH : secondTriggerY + shH - shY)
        let lsh = padGroupDelta(2, dp(14), shY, leftShW, leftShH)
        drawSleekTrigger(c, dp(14) + lsh.dx, shY + lsh.dy, shW, shH, "L2", "화면비", glassFill, rimSub, false, "v_l2") { [unowned self] in
            self.eng.onActionDown(.zoomToggle)
        }
        drawSleekTrigger(c, l1BaseX + lsh.dx, secondTriggerY + lsh.dy, shW, shH, "L1", l1Sub, glassFill, rimSub, false, "v_l1") { [unowned self] in
            self.eng.onActionDown(.prevUnit)
        }

        let r2W = shW * 1.24
        let fastOn = eng.isFastForwardActive()
        let r2Fill = fastOn ? argbWithAlpha(min(255, a + 35), 0x7A4B0E) : glassFill
        let r2Rim: UInt32 = fastOn ? 0xFFFFD86B : rimSilver
        let r2Sub = fastOn ? "배속 \(eng.getEffectiveSpeed())x" : (eng.config.r2HoldMode ? "배속" : "배속 1x")
        let r1BaseX = Float(screenW) - dp(14) - shW - (portrait ? r2W + dp(8) : 0)
        let rightShX = min(Float(screenW) - dp(14) - r2W, r1BaseX)
        let rightShW = Float(screenW) - dp(14) - rightShX
        let rightShH = portrait ? shH : secondTriggerY + shH - shY
        let rsh = padGroupDelta(3, rightShX, shY, rightShW, rightShH)
        drawSleekHoldTrigger(c, Float(screenW) - dp(14) - r2W + rsh.dx, shY + rsh.dy, r2W, shH, "R2", r2Sub, r2Fill, r2Rim, fastOn, "v_r2", { [unowned self] in
            self.eng.onActionDown(.speedCycle)
        }, { [unowned self] in
            self.eng.onActionUp(.speedCycle)
        })
        let unactedCnt = (overlay == .none && eng.state == .battlePlayer) ? eng.countUnactedAllies() : 0
        let r1Sub = launcher ? "ZIP" : (unitSheet ? "다음 유닛" : (unactedCnt > 0 ? "미행동(\(unactedCnt))" : (fieldPad ? "다음" : "")))
        drawSleekTrigger(c, r1BaseX + rsh.dx, secondTriggerY + rsh.dy, shW, shH, "R1", r1Sub, glassFill, unactedCnt > 0 ? 0xFF66E8A0 : rimSub, false, "v_r1") { [unowned self] in
            self.eng.onActionDown(.nextUnit)
        }

        // --- bottom-left: cross D-pad + (-) capsule ---
        let arm = dp(60) * ps
        let crossR = arm * 1.5
        let baseCx = padLeftCenter(ps)
        let baseCy = Float(surfaceH) - crossR - dp(16)
        let dpad = padGroupDelta(0, baseCx - crossR, baseCy - crossR, crossR * 2, crossR * 2)
        let cx = baseCx + dpad.dx
        let cy = baseCy + dpad.dy

        let sysW = dp(82) * min(1.2, ps)
        let sysH = dp(34) * min(1.2, ps)
        let cheat = fieldPad || overlay == .cheatMenu
        // the (-) capsule moves independently of the dpad (group 4, from its default spot)
        let selBaseX = baseCx - sysW / 2
        let selBaseY = baseCy - crossR - sysH - dp(14)
        let sel = padGroupDelta(4, selBaseX, selBaseY, sysW, sysH)
        drawSleekCapsule(c, selBaseX + sel.dx, selBaseY + sel.dy, sysW, sysH, cheat ? "−  치트" : "−", glassFill, rimSub, "v_sel") { [unowned self] in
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
        let baseRx = Float(screenW) - padRightInset(ps)
        let baseRy = Float(surfaceH) - (spread + btnR) - dp(22)
        let abxyR = spread + btnR
        let abxy = padGroupDelta(1, baseRx - abxyR, baseRy - abxyR, abxyR * 2, abxyR * 2)
        let rx = baseRx + abxy.dx
        let ry = baseRy + abxy.dy

        // the (+) capsule moves independently of ABXY (group 5, from its default spot)
        let staBaseX = baseRx - sysW / 2
        let staBaseY = baseRy - spread - btnR - sysH - dp(14)
        let sta = padGroupDelta(5, staBaseX, staBaseY, sysW, sysH)
        drawSleekCapsule(c, staBaseX + sta.dx, staBaseY + sta.dy, sysW, sysH, "+  메뉴", glassFill, rimSub, "v_sta") { [unowned self] in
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
        if editMode { hitBoxes.removeAll { $0.id.hasPrefix("v_") } }
    }

    // MARK: - Android v1.0.37 pad position customizer

    static let padGroupNames = ["십자키", "버튼 (ABXY)", "L1 / L2", "R1 / R2", "− 치트", "+ 메뉴"]

    func openPadCustomizer() {
        cancelPointer()
        eng.clearHeldInputs()
        overlay = .padCustomize
    }

    /// Drag delta in pixels -> normalized offset (x by screen width, y by surface height), clamped to +-0.45.
    func applyPadGroupDragDelta(_ g: Int, _ dxPx: Float, _ dyPx: Float) {
        let o = eng.config.padOffset(g)
        eng.config.setPadOffset(g, o.x + dxPx / max(1, Float(screenW)), o.y + dyPx / max(1, Float(surfaceH)))
    }

    func renderPadCustomizerOverlay(_ c: UiCanvas) {
        c.fillRect(0, 0, Float(screenW), Float(surfaceH), 0x66000000)
        for g in 0..<6 {
            let b = padGroupBounds[g]
            let active = draggingPadGroup == g
            c.strokeRoundRect(b[0] - dp(4), b[1] - dp(4), b[2] + dp(8), b[3] + dp(8), dp(12),
                              active ? 3 : 1.8, active ? 0xFFFFD86B : 0xCC7AC1FF)
            c.drawText(Self.padGroupNames[g], b[0] + b[2] / 2, b[1] - dp(10), sp(15), 0xFFFFFFFF, true, 1)
        }
        // toolbar: guidance + [위치 초기화] [저장 · 완료]
        let barH = dp(58)
        c.fillRoundRect(dp(10), dp(10), Float(screenW) - dp(20), barH, dp(14), 0xE61A2233)
        c.strokeRoundRect(dp(10), dp(10), Float(screenW) - dp(20), barH, dp(14), 1.4, 0xFF8BA0C4)
        c.drawText("버튼 그룹을 드래그해 위치를 옮기세요", dp(24), dp(10) + barH * 0.62, sp(17), 0xFFFFFFFF, false, 0)
        let btnW = dp(132), btnH = dp(40), btnY = dp(10) + (barH - btnH) / 2
        drawPillButton(c, Float(screenW) - dp(20) - btnW * 2 - dp(10), btnY, btnW, btnH, "위치 초기화", false) { [unowned self] in
            self.eng.config.resetPadLayout()
            self.eng.config.save(self.eng.platform)
            self.eng.playWav("click", false)
        }
        drawPillButton(c, Float(screenW) - dp(20) - btnW, btnY, btnW, btnH, "저장 · 완료", true) { [unowned self] in
            self.eng.config.save(self.eng.platform)
            self.eng.playWav("click", false)
            self.overlay = .settings
        }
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
