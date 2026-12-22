// CustomUi screens that exist from step 5b-1: title menu, event dialogue, stage / turn / exp cards, story scroll,
// floating popups, banner, yes-no modal, stage select and BGM test.
// Java line references: renderTitleMenu 825, renderEventDialogue 891, drawOriginalDialogueBox 934, renderExpWindow 1074,
// drawDialogueBox 1123, renderYesNo 3417, renderStoryScroll 3476, renderFloatingPopups 4716, banner = tail of render().

import Foundation

extension CustomUi {
    // MARK: - title

    func renderTitleMenu(_ c: UiCanvas) {
        let items = ["새 게임 시작", "이어하기 (불러오기)", "스테이지 선택", "BGM 사운드 테스트", "환경 설정", "게임 선택으로"]
        let w = dp(360)
        let count: Float = 6
        let rowH = min(dp(56), (Float(screenH) - dp(56)) / count)
        let h = count * rowH + dp(30)
        let preferred = min((Float(screenW) - w) - dp(24), (Float(vpX + vpW) - w) - dp(20))
        let y = max(dp(6), (min(Float(screenH), Float(vpY + vpH)) - h) - dp(12))
        var x = min(preferred, ((Float(screenW) + padSafeContentWidth()) / 2) - w)
        if x < ((Float(screenW) - padSafeContentWidth()) / 2) + dp(8) { x = (Float(screenW) - w) / 2 }
        drawRpgWindow(c, x, y, w, h, -368109523, UiPal.goldBright)
        for i in 0..<6 {
            drawMenuRow(c, x + dp(14), dp(15) + y + Float(i) * rowH, w - dp(28), rowH - dp(6), items[i], titleIdx == i, { [unowned self] in
                self.titleIdx = i
                self.executeTitleMenu(i)
            })
        }
        let name = eng.isFt2() ? "파랜드 택틱스 2" : "파랜드 택틱스 1"
        let voice = eng.config.voiceMode ? " [음성]" : ""
        let hard = (eng.isFt2() || !eng.config.hardModeFt1) ? "" : " [하드]"
        let newData = (eng.isFt2() && eng.config.newDataFt2) ? " [뉴데이터]" : ""
        let label = name + voice + hard + newData
        drawRpgWindow(c, dp(16) + Float(vpX), Float(vpY) + dp(16), c.measureText(label, sp(21), true) + dp(40), dp(48), -368043728, UiPal.goldBright)
        c.drawText(label, Float(vpX) + dp(36), Float(vpY) + dp(47), sp(21), argb(UiPal.goldBright), true, 0)
    }

    func executeTitleMenu(_ index: Int) {
        eng.playWav("click", false)
        switch index {
        case 0: eng.startNewGame()
        case 1: openSaveLoad(false)
        case 2: openStageSelect()
        case 3: openBgmPlayer()
        case 4: openSettings()
        case 5: eng.returnToLauncher()
        default: break
        }
    }

    // MARK: - event dialogue

    func renderEventDialogue(_ c: UiCanvas) {
        if eng.eventVm.topBox.active { drawDialogueBox(c, eng.eventVm.topBox, true) }
        if eng.eventVm.bottomBox.active { drawDialogueBox(c, eng.eventVm.bottomBox, false) }
        if padModeActive { return }
        let right = Float(screenW) - dp(14)
        let fast = eng.isFastForwardActive()
        let text = fast ? "R2 배속 \(eng.getEffectiveSpeed())x" : "R2 배속"
        let x = right - dp(146)
        drawHoldPillButton(c, x, dp(10), dp(140), dp(46), text, fast, "ev_r2", { [unowned self] in
            self.eng.onActionDown(.speedCycle)
        }, { [unowned self] in
            self.eng.onActionUp(.speedCycle)
        })
        drawPillButton(c, x - dp(110), dp(10), dp(102), dp(46), "메뉴", false, { [unowned self] in self.openSystemMenu() })
    }

    private func dialogueHeight(_ lines: Int) -> Float { dp(Float(max(0, lines - 3) * 42 + 188)) }

    func drawDialogueBox(_ c: UiCanvas, _ box: EventVm.DialogueBox, _ isTop: Bool) {
        if eng.config.originalUi && !isPortrait {
            drawOriginalDialogueBox(c, box, isTop)
            return
        }
        let boxW = min(padSafeContentWidth(), min(Float(screenW) - dp(32), max(Float(vpW) * 0.98, dp(880))))
        let other = isTop ? eng.eventVm.bottomBox : eng.eventVm.topBox
        let lineCount = box.lines.count
        let fullH = dialogueHeight(lineCount)
        let maxH = Float(screenH) - dp(92)
        let h: Float
        if other.active {
            h = fullH * min(1, (maxH - dp(28)) / (dialogueHeight(other.lines.count) + fullH))
        } else {
            h = min(fullH, maxH)
        }
        let x = (Float(screenW) - boxW) / 2
        let y = isTop ? dp(74) : (Float(screenH) - h) - dp(18)
        drawRpgWindow(c, x, y, boxW, h, -233892053, UiPal.goldBright)
        var textX = dp(26) + x
        if let p = box.portrait {
            let aspect: Float = p.height > 0 ? Float(p.width) / Float(p.height) : 1.3636
            var ph = min(dp(228), (0.36 * boxW) / aspect)
            var pw = ph * aspect
            let px = dp(8) + x
            let bottom = y + h
            var py = (bottom - dp(4)) - ph
            if py < dp(6) {
                py = dp(6)
                ph = (bottom - dp(4)) - py
                pw = ph * aspect
            }
            c.drawBitmap(p.argb, p.width, p.height, JavaMath.round(px), JavaMath.round(py), JavaMath.round(pw), JavaMath.round(ph))
            textX = dp(18) + px + pw
        }
        if !box.speakerName.isEmpty {
            drawRpgWindow(c, textX - dp(8), y - dp(22), c.measureText(box.speakerName, sp(23), true) + dp(40), dp(42),
                          UiPal.winHdr, UiPal.goldBright)
            c.drawText(box.speakerName, textX + dp(12), y + dp(7), sp(23), argb(UiPal.goldBright), true, 0)
        }
        let headGap = min(dp(56), 0.35 * h)
        let lineH = min(dp(42), ((h - headGap) - dp(34)) / Float(max(1, lineCount - 1)))
        var ly = y + headGap
        var fontSize = sp(27)
        if lineCount > 1 { fontSize = min(fontSize, 0.82 * lineH) }
        for line in box.lines {
            c.drawText(line, textX, ly, fitTextSize(c, line, fontSize, ((x + boxW) - dp(18)) - textX, false),
                       argb(UiPal.ivory), false, 0)
            ly += lineH
        }
        if eng.eventVm.isWaitingForClick() && isTop == eng.eventVm.isActiveBoxTop() {
            c.drawText("▼ A 확인 / 터치", (x + boxW) - dp(22), (y + h) - dp(16), sp(19), argb(UiPal.goldBright), true, 2)
        }
        hitBoxes.append(HitBox(x, y, boxW, h, "v_dialogue", { [unowned self] in self.eng.onActionDown(.confirm) }))
    }

    /// The dialogue box of the original game (616x142 in the 640x480 frame), scaled to the viewport.
    func drawOriginalDialogueBox(_ c: UiCanvas, _ box: EventVm.DialogueBox, _ isTop: Bool) {
        let areaX = Float(max(vpX, 0))
        let areaY = Float(max(vpY, 0))
        let areaW = Float(min(vpX + vpW, screenW)) - areaX
        let areaH = Float(min(vpY + vpH, screenH)) - areaY
        let k = min(min(areaW / 640, areaH / 480) * eng.config.uiScale, min((areaW - 8) / 616, ((areaH - 8) / 2) / 142))
        let bw = 616 * k
        let bh = 142 * k
        let bx = areaX + ((areaW - bw) / 2)
        let by = isTop ? (24 * k) + areaY : (areaY + areaH) - (148 * k)
        c.fillRect(bx, by, bw, bh, argb(-1726205279))
        let corner = k * 2
        c.strokeRoundRect(bx, by, bw, bh, corner, k * 3, argb(-10864104))
        c.strokeRoundRect(bx + k, by + k, bw - corner, bh - corner, corner, k * 1.6, argb(-3630512))
        let pad = 14 * k
        var textX = bx + pad
        let right = bx + bw
        var textRight = right - pad
        if let p = box.portrait {
            let ph = Float(min(p.height, 176)) * k
            let pw = (Float(p.width) * ph) / max(1, Float(p.height))
            let py = (!eng.isFt2() || isTop) ? (by + bh) - ph : (areaY + areaH) - ph
            let inset = 6 * k
            let px = isTop ? inset + bx : (right - inset) - pw
            c.drawBitmap(p.argb, p.width, p.height, JavaMath.round(px), JavaMath.round(py), JavaMath.round(pw), JavaMath.round(ph))
            if isTop {
                textX = px + pw + pad
            } else {
                textRight = px - (10 * k)
            }
        }
        let fontSize = k * 16
        var ty = by + (26 * k)
        let hasName = !box.speakerName.isEmpty
        if hasName {
            // Android v1.0.13: the original draws the speaker's name in yellow over white speech (FT2 capture 08: ~240,220,168).
            c.drawText(box.speakerName, textX + (8 * k), ty, fontSize, argb(-992088), false, 0)
            ty += k * 22
        }
        let open = eng.isFt2() ? "「" : "["
        let close = eng.isFt2() ? "」" : "]"
        for (i, raw) in box.lines.enumerated() {
            var line = raw
            if hasName {
                line = i == 0 ? open + line : " " + line
                if i == box.lines.count - 1 && !line.hasSuffix(close) { line += close }
            }
            c.drawText(line, textX, ty, fitTextSize(c, line, fontSize, textRight - textX, false), argb(-986896), false, 0)
            ty += k * 22
        }
        hitBoxes.append(HitBox(bx, by, bw, bh, "v_dialogue", { [unowned self] in self.eng.onActionDown(.confirm) }))
    }

    // MARK: - cards drawn over the field

    func renderExpWindow(_ c: UiCanvas, _ nowMs: Int64) {
        let k = Float(vpW) / 640
        let x = Float(vpX) + 166 * k
        let barW = k * 302
        let y = Float(vpY) + barW
        let w = k * 332
        let h = k * 95
        c.fillRect(x, y, w, h, argb(-1726205279))
        let corner = k * 2
        c.strokeRoundRect(x, y, w, h, corner, k * 3, argb(-10864104))
        c.strokeRoundRect(x + k, y + k, w - corner, h - corner, corner, k * 1.6, argb(-3630512))
        c.drawText(eng.expWindowText, x + 34 * k, y + 32 * k, k * 17, argb(-986896), false, 0)
        if overlay == .expAck {
            c.drawText("확인", x + w / 2, y + 90 * k, k * 14, argb(UiPal.goldBright), true, 1)
        }
        let progress = eng.expWindowFrom + ((eng.expWindowTo - eng.expWindowFrom) * min(1, Float(nowMs - eng.expWindowStartMs) / Float(max(1, eng.expWindowFillMs))))
        let bx = Float(vpX) + 182 * k
        let by = Float(vpY) + 365 * k
        let bh = k * 10
        c.fillRect(bx, by, barW, bh, argb(-15458728))
        c.fillRect(bx, by, barW * progress, bh, argb(-10966792))
        c.strokeRoundRect(bx, by, barW, bh, k * 1, k * 1.2, argb(-6242064))
    }

    func renderFt2TurnCard(_ c: UiCanvas) {
        let k = Float(vpW) / 640
        let w = 84 * k
        let h = k * 46
        let x = Float(vpX) + ((Float(vpW) - w) / 2)
        let y = Float(vpY) + 215 * k
        c.fillRect(x, y, w, h, argb(-1726205279))
        let corner = k * 2
        c.strokeRoundRect(x, y, w, h, corner, k * 3, argb(-10864104))
        c.strokeRoundRect(x + k, y + k, w - corner, h - corner, corner, k * 1.6, argb(-3630512))
        c.drawText(eng.ft2TurnCardText, x + 16 * k, y + 30 * k, k * 17, argb(-986896), false, 0)
    }

    func renderStageCard(_ c: UiCanvas) {
        let k = Float(vpW) / 640
        c.fillRect(Float(vpX), Float(vpY), Float(vpW), Float(vpH), argb(1711276032))
        let headSize = 48 * k
        let titleSize = k * 60
        let headY = k * 160
        let shadow = k * 2
        c.drawText(eng.stageCardHeading, 102 * k + Float(vpX), Float(vpY) + headY + shadow, headSize, argb(-1073741824), false, 0)
        c.drawText(eng.stageCardHeading, Float(vpX) + k * 100, Float(vpY) + headY, headSize, argb(-1), false, 0)
        let tx = Float(vpX) + ((Float(vpW) - c.measureText(eng.stageCardTitle, titleSize, false)) / 2)
        let ty = Float(vpY) + (Float(vpH) / 2) + 0.35 * titleSize
        c.drawText(eng.stageCardTitle, tx + shadow, ty + shadow, titleSize, argb(-1073741824), false, 0)
        c.drawText(eng.stageCardTitle, tx, ty, titleSize, argb(-1), false, 0)
    }

    /// Damage / heal numbers that are plain text (sprite-digit popups are drawn by the renderer).
    func renderFloatingPopups(_ c: UiCanvas, _ nowMs: Int64) {
        let sx = Float(vpW) / 640
        let sy = Float(vpH) / 480
        for p in eng.popups where p.glyphs == nil {
            // jadx prints `(j - startMs) / Math.max(1L, durationMs)` without a cast; the number is a 0...1 progress, so it is a float division.
            let progress = Float(nowMs - p.startMs) / Float(max(1, p.durationMs))
            let x = Float(vpX) + (eng.renderer.worldToFrameX(p.mapX) * sx)
            let y = Float(vpY) + (eng.renderer.worldToFrameY(p.mapY - (progress * 34)) * sy)
            c.drawText(p.text, x + 2, y + 2, sp(26), argb(-16777216), true, 1)
            c.drawText(p.text, x, y, sp(26), argb(Int32(truncatingIfNeeded: p.color)), true, 1)
        }
    }

    // MARK: - story scroll

    func renderStoryScroll(_ c: UiCanvas) {
        c.fillRect(0, 0, Float(screenW), Float(screenH), argb(-16315886))
        c.drawText(eng.storyTitle, Float(screenW) / 2, dp(60), sp(32), argb(UiPal.goldBright), true, 1)
        var lines = eng.storyText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let last = lines.last, last.isEmpty { lines.removeLast() }     // Java String.split drops trailing empties
        var y = (Float(screenH) * 0.72) - eng.storyScrollY
        for raw in lines {
            let line = Self.cleanStoryLine(raw)
            if y > dp(78) && y < Float(screenH) - dp(68) {
                c.drawText(line, Float(screenW) / 2, y, fitTextSize(c, line, sp(25), padSafeContentWidth(), false),
                           argb(UiPal.ivory), false, 1)
            }
            y += dp(40)
        }
        c.drawText("화면을 터치하거나 A / ESC 버튼을 눌러 계속", Float(screenW) / 2, Float(screenH) - dp(26), sp(20),
                   argb(UiPal.muted), false, 1)
    }

    static func cleanStoryLine(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(t)
        if chars.count >= 2 && chars[0] == "/" {
            let tag = String(chars[1]).uppercased()
            if tag == "L" || tag == "C" || tag == "R" || tag == "S" || tag == "N" {
                return String(chars[2...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return t
    }

    // MARK: - banner

    func renderBanner(_ c: UiCanvas, _ nowMs: Int64) {
        guard overlay == .none, let text = eng.banner.text, nowMs < eng.banner.endMs else { return }
        var aiming = false
        if eng.state == .battlePlayer {
            switch eng.battleSub {
            case .moveSelect, .attackSelect, .magicTarget, .itemTarget, .waitDir: aiming = true
            default: break
            }
        }
        let w = min(Float(screenW) * 0.84, max(dp(380), c.measureText(text, sp(24), true) + dp(72)))
        let h = dp(54)
        let x = (Float(screenW) - w) / 2
        let y: Float = isPortrait ? dp(aiming ? 176 : 124) : dp(aiming ? 126 : 72)
        drawRpgWindow(c, x, y, w, h, UiPal.winHdr, UiPal.goldBright)
        c.drawText(text, Float(screenW) / 2, y + h * 0.67, sp(24), argb(UiPal.goldBright), true, 1)
    }

    // MARK: - yes / no / notice / choice

    func renderYesNo(_ c: UiCanvas) {
        let w = modalWidth(680, 28)
        let h = dp(276)
        let x = (Float(screenW) - w) / 2
        let y = (Float(screenH) - h) / 2
        drawModalFrame(c, x, y, w, h, yesNoTitle, closeAction: noAction)
        let lines = yesNoMessage.components(separatedBy: "\n")
        var size = sp(lines.count > 1 ? 22 : 24)
        for line in lines {
            let textW = c.measureText(line, size, false)
            if textW > w - dp(36) { size *= (w - dp(36)) / textW }
        }
        let cx = x + (w / 2)
        let lineH = size * 1.3
        let firstY = y + dp(134) - lineH * Float(lines.count - 1) / 2
        for (i, line) in lines.enumerated() {
            c.drawText(line, cx, firstY + Float(i) * lineH, size, argb(UiPal.ivory), false, 1)
        }
        let buttonW = min(dp(220), (w - dp(72)) / 2)
        let buttonY = (y + h) - dp(84)
        if let noText = noLabel {
            drawButton(c, (cx - buttonW) - dp(20), buttonY, buttonW, dp(62), yesLabel, focusIdx == 0, { [unowned self] in self.yesAction?() })
            drawButton(c, cx + dp(20), buttonY, buttonW, dp(62), noText, focusIdx == 1, { [unowned self] in self.noAction?() })
        } else {
            drawButton(c, x + ((w - buttonW) / 2), buttonY, buttonW, dp(62), yesLabel, true, { [unowned self] in self.yesAction?() })
        }
    }

    // MARK: - stage select / BGM test

    func renderStageSelect(_ c: UiCanvas) {
        guard let data = eng.data else {
            closeAllOverlays()
            return
        }
        let list = stageSelectEntries()
        let w = modalWidth(700, 28)
        let h = min(Float(screenH) - dp(24), dp(670))
        let x = (Float(screenW) - w) / 2
        let y = (Float(screenH) - h) / 2
        drawModalFrame(c, x, y, w, h, "스테이지 선택")
        let rowH = dp(58)
        let perPage = max(1, Int((h - dp(136)) / rowH))
        clampScroll(list.count, perPage)
        var i = 0
        while i < perPage && scrollOffset + i < list.count {
            let index = scrollOffset + i
            let stage = list[index]
            drawMenuRow(c, dp(18) + x, y + dp(76) + Float(i) * rowH, w - dp(36), rowH - dp(8), data.getStageTitle(stage), focusIdx == index, { [unowned self] in
                self.focusIdx = index
                self.eng.warpToStage(stage)
            })
            i += 1
        }
        drawScrollFooter(c, x, (y + h) - dp(50), w, list.count, perPage)
    }

    func renderBgmPlayer(_ c: UiCanvas) {
        let total = bgmTrackCount()
        let w = modalWidth(660, 28)
        let h = min(Float(screenH) - dp(24), dp(650))
        let x = (Float(screenW) - w) / 2
        let y = (Float(screenH) - h) / 2
        drawModalFrame(c, x, y, w, h, "BGM 사운드 테스트")
        let rowH = dp(58)
        let perPage = max(1, Int((h - dp(136)) / rowH))
        clampScroll(total, perPage)
        var i = 0
        while i < perPage && scrollOffset + i < total {
            let index = scrollOffset + i
            let playing = eng.currentBgmId == index ? "  ♪ 재생중" : ""
            let label = String(format: "BGM %02ld  (Track%02ld)", index, index + 2) + playing
            drawMenuRow(c, x + dp(18), Float(i) * rowH + dp(76) + y, w - dp(36), rowH - dp(8), label, focusIdx == index, { [unowned self] in
                self.focusIdx = index
                self.eng.playBgm(index)
            })
            i += 1
        }
        drawScrollFooter(c, x, (y + h) - dp(50), w, total, perPage)
    }
}
