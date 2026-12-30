// CustomUi common widgets (step 5b-1) — Java: drawRpgWindow .. truncate (CustomUi.java 5453-5860, 2259 drawWrappedText).
// Colors are Java ARGB ints (Int32) and converted with `argb()` at draw time, so the constants read exactly like the Java.

import Foundation

enum UiPal {
    static let goldBright: Int32 = -533628
    static let goldInner: Int32 = -1140856408
    static let goldMid: Int32 = -2842042
    static let goldShadow: Int32 = -297128693
    static let hdrBot: Int32 = -99204981
    static let hdrTop: Int32 = -97617442
    static let ivory: Int32 = -132107
    static let muted: Int32 = -4664075
    static let rowBorder: Int32 = -865426200
    static let rowFocus: Int32 = -198476058
    static let rowFocusBt: Int32 = -199864413
    static let rowIdle: Int32 = -568969102
    static let rowIdleBot: Int32 = -435280560
    static let winBg: Int32 = -300663940
    static let winBot: Int32 = -183819954
    static let winHdr: Int32 = -98278210
    static let winInner: Int32 = -266712174
    static let winTop: Int32 = -266579298
    static let hpGreen: Int32 = -12987526
    static let mpBlue: Int32 = -11753729
}

extension CustomUi {
    // MARK: color helpers

    static func darkenArgb(_ color: Int32, _ f: Float) -> Int32 {
        let u = UInt32(bitPattern: color)
        let b = min(255, Int(Float(u & 255) * f))
        let g = min(255, Int(Float((u >> 8) & 255) * f))
        let r = min(255, Int(Float((u >> 16) & 255) * f))
        let a = Int((u >> 24) & 255)
        return Int32(bitPattern: UInt32(b | (g << 8) | (r << 16) | (a << 24)))
    }

    /// Java `windowBackground`: translucent windows keep 3/5 of the alpha.
    func windowBackground(_ color: Int32) -> UInt32 {
        if !eng.config.translucentWindows { return argb(color) }
        let u = UInt32(bitPattern: color)
        return (u & 0x00FF_FFFF) | (((u >> 24) * 3 / 5) << 24)
    }

    // MARK: windows

    func drawRpgWindow(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ fill: Int32, _ border: Int32) {
        let r = dp(8)
        c.fillRoundRect(x + 3, y + 4, w, h, r, windowBackground(-2147284972))
        let top: Int32
        let bottom: Int32
        if fill == -199748826 {
            top = -196534980
            bottom = -165737436
        } else if fill == UiPal.winHdr {
            top = UiPal.hdrTop
            bottom = UiPal.hdrBot
        } else {
            let rgb = fill & 0x00FF_FFFF
            if rgb == 2059846 || rgb == 2634311 {
                top = fill
                bottom = Self.darkenArgb(fill, 0.68)
            } else {
                top = UiPal.winTop
                bottom = UiPal.winBot
            }
        }
        c.fillGradientRoundRect(x, y, w, h, r, windowBackground(top), windowBackground(bottom))
        let gloss = min(dp(18), 0.28 * h)
        if gloss >= 4 {
            c.fillGradientRoundRect(x + 4, y + 3, w - 8, gloss, max(2, r - 3), argb(816373503), argb(11067135))
        }
        if h >= dp(100) {
            let right = x + w
            c.drawLine(x + dp(14), y + dp(9), right - dp(14), y + dp(9), 1, argb(648601343))
            let bottomY = y + h
            c.drawLine(x + dp(14), bottomY - dp(9), right - dp(14), bottomY - dp(9), 1, argb(648601343))
        }
        c.strokeRoundRect(x - 1, y - 1, w + 2, h + 2, r + 1, 3.4, argb(UiPal.goldShadow))
        c.strokeRoundRect(x, y, w, h, r, 2.5, argb(border))
        c.strokeRoundRect(x + 3.2, y + 3.2, w - 6.4, h - 6.4, max(3, r - 3), 1.1, argb(UiPal.goldInner))
        if w >= dp(80) && h >= dp(42) {
            let arm = dp(6.5)
            let stud = dp(2.6)
            let l = x + 2
            let t = y + 2
            drawCornerBracket(c, l, t, arm, 1, 1, border)
            let rr = x + w
            let r2 = rr - 2
            drawCornerBracket(c, r2, t, arm, -1, 1, border)
            let bb = y + h
            let b2 = bb - 2
            drawCornerBracket(c, l, b2, arm, 1, -1, border)
            drawCornerBracket(c, r2, b2, arm, -1, -1, border)
            drawCornerStud(c, x + dp(4.5), y + dp(4.5), stud, border)
            drawCornerStud(c, rr - dp(4.5), y + dp(4.5), stud, border)
            drawCornerStud(c, x + dp(4.5), bb - dp(4.5), stud, border)
            drawCornerStud(c, rr - dp(4.5), bb - dp(4.5), stud, border)
        }
    }

    func drawCornerBracket(_ c: UiCanvas, _ x: Float, _ y: Float, _ len: Float, _ dx: Int, _ dy: Int, _ color: Int32) {
        c.drawLine(x, y, x + Float(dx) * len, y, 2.4, argb(color))
        c.drawLine(x, y, x, y + Float(dy) * len, 2.4, argb(color))
    }

    func drawCornerStud(_ c: UiCanvas, _ x: Float, _ y: Float, _ r: Float, _ color: Int32) {
        c.fillCircle(x, y, r + 1, argb(UiPal.goldShadow))
        c.fillCircle(x, y, r, argb(color))
        let o = 0.28 * r
        c.fillCircle(x - o, y - o, max(1, r * 0.42), argb(-1828))
    }

    func drawSimpleBox(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ fill: Int32, _ border: Int32) {
        c.fillGradientRoundRect(x, y, w, h, dp(7), windowBackground(fill), windowBackground(Self.darkenArgb(fill, 0.75)))
        c.strokeRoundRect(x, y, w, h, dp(7), 1.6, argb(border))
    }

    /// Modal with the default "닫기 ✕" button (closes every overlay).
    func drawModalFrame(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ title: String) {
        drawModalFrame(c, x, y, w, h, title, closeAction: { [unowned self] in self.closeAllOverlays() })
    }

    /// `closeAction == nil` -> no close button (Java passes a null Runnable).
    func drawModalFrame(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ title: String,
                        closeAction: (() -> Void)?) {
        c.fillRect(0, 0, Float(screenW), Float(screenH), windowBackground(-1476064488))
        drawRpgWindow(c, x, y, w, h, UiPal.winBg, UiPal.goldBright)
        let header = dp(60)
        c.fillGradientRoundRect(x + 4, y + 4, w - 8, header, dp(6), windowBackground(UiPal.hdrTop), windowBackground(UiPal.hdrBot))
        c.fillGradientRoundRect(x + 6, y + 5, w - 12, dp(16), dp(4), argb(952429567), argb(12905471))
        let lineL = x + 8
        let headerBottom = y + header
        let line1 = headerBottom + 4
        let right = x + w
        let lineR = right - 8
        c.drawLine(lineL, line1, lineR, line1, 2, argb(UiPal.goldBright))
        let line2 = headerBottom + 6.5
        c.drawLine(lineL, line2, lineR, line2, 1, argb(UiPal.goldShadow))
        let text = "◆ " + title
        let size = fitTextSize(c, text, sp(24), w - dp(closeAction == nil ? 36 : 158), true)
        c.drawText(text, x + dp(22), y + dp(42), size, argb(UiPal.goldBright), true, 0)
        if let close = closeAction {
            drawPillButton(c, right - dp(122), y + dp(10), dp(108), dp(44), "닫기 ✕", false, close)
        }
    }

    // MARK: rows and buttons

    func addHapticHitBox(_ box: HitBox, _ cue: GameEngine.HapticCue) {
        box.hapticCue = cue
        hitBoxes.append(box)
    }

    func drawMenuRow(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ text: String,
                     _ focused: Bool, _ onClick: (() -> Void)?, _ haptic: GameEngine.HapticCue = .confirm) {
        let top = focused ? UiPal.rowFocus : UiPal.rowIdle
        let bottom = focused ? UiPal.rowFocusBt : UiPal.rowIdleBot
        let border = focused ? UiPal.goldBright : UiPal.rowBorder
        var textColor: Int32
        if onClick != nil || focused {
            textColor = focused ? -1 : UiPal.ivory
        } else {
            textColor = UiPal.muted
        }
        if nextRowTextColor != 0 {
            textColor = nextRowTextColor
            nextRowTextColor = 0
        }
        let r = dp(7)
        c.fillGradientRoundRect(x, y, w, h, r, windowBackground(top), windowBackground(bottom))
        if focused {
            c.fillGradientRoundRect(x + 2, y + 2, w - 4, h * 0.42, max(2, r - 2), argb(1153362175), argb(12511487))
        }
        c.strokeRoundRect(x, y, w, h, r, focused ? 2.4 : 1.3, argb(border))
        let hasMarker = text.hasPrefix("◆") || text.hasPrefix("★") || text.hasPrefix("▶")
        let indent = dp(focused ? 36 : 20)
        var label = text
        if focused {
            let marker = hasMarker ? String(text.prefix(1)) : "◆"
            c.drawText(marker, x + dp(14), y + h * 0.67, sp(18), argb(UiPal.goldBright), true, 0)
            if hasMarker { label = String(text.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        let size = fitTextSize(c, label, sp(22), (w - indent) - dp(10), focused)
        c.drawText(label, x + indent, y + h * 0.67, size, argb(textColor), focused, 0)
        if let click = onClick {
            addHapticHitBox(HitBox(x, y, w, h, "row_\(JavaMath.round(y))", click), haptic)
        }
    }

    func drawButton(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ text: String,
                    _ focused: Bool, _ onClick: (() -> Void)?) {
        let top: Int32 = focused ? -13794586 : -350401902
        let bottom: Int32 = focused ? -15250016 : -300995746
        let border = focused ? UiPal.goldBright : UiPal.rowBorder
        let r = dp(8)
        c.fillGradientRoundRect(x, y, w, h, r, argb(top), argb(bottom))
        c.fillGradientRoundRect(x + 2, y + 2, w - 4, h * 0.4, max(2, r - 2), argb(951641855), argb(12117759))
        c.strokeRoundRect(x, y, w, h, r, focused ? 2.4 : 1.6, argb(border))
        let size = isPortrait ? fitTextSize(c, text, sp(22), w - dp(10), true) : sp(22)
        c.drawText(text, x + w / 2, y + 0.66 * h, size, argb(focused ? UiPal.goldBright : UiPal.ivory), true, 1)
        if let click = onClick {
            hitBoxes.append(HitBox(x, y, w, h, "btn_\(JavaMath.round(x))_\(JavaMath.round(y))", click))
        }
    }

    func drawPillButton(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ text: String,
                        _ focused: Bool, _ onClick: (() -> Void)?, _ fit: Bool = false,
                        _ haptic: GameEngine.HapticCue = .confirm) {
        let top = focused ? UiPal.rowFocus : -350665334
        let bottom: Int32 = focused ? -199865698 : -301128108
        let border = focused ? UiPal.goldBright : UiPal.goldMid
        let r = dp(8)
        let ox = x + 2
        let oy = y + 2
        c.fillRoundRect(ox, oy, w, h, r, argb(1711276032))
        c.fillGradientRoundRect(x, y, w, h, r, argb(top), argb(bottom))
        c.fillGradientRoundRect(ox, oy, w - 4, h * 0.38, max(2, r - 2), argb(1019538687), argb(12905727))
        c.strokeRoundRect(x, y, w, h, r, focused ? 2.2 : 1.6, argb(border))
        var size = sp(19)
        if fit {
            size *= min(1, (w - dp(8)) / max(1, c.measureText(text, size, true)))
        }
        c.drawText(text, x + w / 2, y + 0.67 * h, size, argb(focused ? UiPal.goldBright : UiPal.ivory), true, 1)
        if let click = onClick {
            addHapticHitBox(HitBox(x, y, w, h, "pill_\(JavaMath.round(x))_\(JavaMath.round(y))", click), haptic)
        }
    }

    /// Press / release button (fast-forward). `id` is also used to show the pressed state.
    func drawHoldPillButton(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ text: String,
                            _ active: Bool, _ id: String, _ onPress: @escaping () -> Void, _ onRelease: @escaping () -> Void) {
        let lit = active || id == pressedId
        let top: Int32 = lit ? -188580838 : -350665334
        let bottom: Int32 = lit ? -193445368 : -301128108
        let border = lit ? UiPal.goldBright : UiPal.goldMid
        let r = dp(8)
        let ox = x + 2
        let oy = y + 2
        c.fillRoundRect(ox, oy, w, h, r, argb(1711276032))
        c.fillGradientRoundRect(x, y, w, h, r, argb(top), argb(bottom))
        c.fillGradientRoundRect(ox, oy, w - 4, h * 0.38, max(2, r - 2), argb(1023403696), argb(16770736))
        c.strokeRoundRect(x, y, w, h, r, lit ? 2.2 : 1.6, argb(border))
        c.drawText(text, x + w / 2, y + 0.67 * h, sp(19), argb(lit ? UiPal.goldBright : UiPal.ivory), true, 1)
        hitBoxes.append(HitBox(x, y, w, h, id, press: onPress, release: onRelease))
    }

    func drawGauge(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ value: Int, _ maxValue: Int,
                   _ color: Int32, _ label: String) {
        let r = dp(5)
        c.fillGradientRoundRect(x, y, w, h, r, argb(-16314594), argb(-15457214))
        let ratio: Float = maxValue > 0 ? max(0, min(1, Float(value) / Float(maxValue))) : 0
        if ratio > 0 {
            let light: Int32
            let dark: Int32
            if color == UiPal.hpGreen {
                if ratio <= 0.25 {
                    light = -41378; dark = -6745582
                } else if ratio <= 0.5 {
                    light = -11187; dark = -5216248
                } else {
                    light = -11081096; dark = -15107532
                }
            } else if color == UiPal.mpBlue {
                light = -11082497; dark = -15704392
            } else {
                light = color; dark = Self.darkenArgb(color, 0.55)
            }
            let fillW = max(dp(6), (w - 2) * ratio)
            c.fillGradientRoundRect(x + 1, y + 1, fillW, h - 2, max(2, r - 1), argb(light), argb(dark))
            c.fillGradientRoundRect(x + 2, y + 2, max(2, fillW - 2), max(3, (h - 4) * 0.34), max(1, r - 2),
                                    argb(-1426063361), argb(587202559))
        }
        c.strokeRoundRect(x, y, w, h, r, 1.8, argb(-2298881))
        c.strokeRoundRect(x + 1, y + 1, w - 2, h - 2, max(2, r - 1), 1, argb(-2012209094))
        c.drawText(label, x + w / 2, y + 0.73 * h, sp(18), argb(-1), true, 1)
    }

    // MARK: scrolling lists

    /// "▲ 이전 / n - m / total / 다음 ▼" footer. `onScroll` defaults to moving the focus to the new offset (Java).
    func drawScrollFooter(_ c: UiCanvas, _ x: Float, _ y: Float, _ w: Float, _ total: Int, _ perPage: Int,
                          _ onScroll: ((Int) -> Void)? = nil) {
        if total <= perPage { return }
        let notify: (Int) -> Void = onScroll ?? { [unowned self] in self.focusIdx = $0 }
        drawPillButton(c, x + dp(18), y, dp(136), dp(40), "▲ 이전", false, { [unowned self] in
            self.scrollOffset = max(0, self.scrollOffset - perPage)
            notify(self.scrollOffset)
        }, false, .navigate)
        c.drawText("\(scrollOffset + 1) - \(min(total, scrollOffset + perPage)) / \(total)", x + w / 2, y + dp(28), sp(19),
                   argb(UiPal.muted), true, 1)
        drawPillButton(c, (x + w) - dp(154), y, dp(136), dp(40), "다음 ▼", false, { [unowned self] in
            self.scrollOffset = min(max(0, total - perPage), self.scrollOffset + perPage)
            notify(self.scrollOffset)
        }, false, .navigate)
    }

    func clampScroll(_ total: Int, _ perPage: Int) { clampScroll(focusIdx, total, perPage) }

    func clampScroll(_ index: Int, _ total: Int, _ perPage: Int) {
        if index < scrollOffset {
            scrollOffset = index
        } else if index >= scrollOffset + perPage {
            scrollOffset = (index - perPage) + 1
        }
        scrollOffset = max(0, min(max(0, total - perPage), scrollOffset))
    }

    // MARK: text helpers

    private func collapseSpaces(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Android v1.0.53 `drawWrappedText`: wraps strictly inside (width, maxBelowBaseline) —
    /// shrinks the font smoothly until every line stays inside the box bottom, and clips the
    /// last visible line with "…" if an extreme description still exceeds the remaining height.
    func drawWrappedText(_ c: UiCanvas, _ text: String?, _ x: Float, _ y: Float, _ w: Float, _ h: Float,
                         _ size: Float, _ color: Int32) {
        guard let text = text, w > 4 else { return }
        let flat = collapseSpaces(text)
        if flat.isEmpty { return }
        let avail = max(Float(0), h)
        let minSz = max(dp(10.5), size * 0.45)
        let step = max(Float(0.5), size * 0.06)
        var chosenLines: [String] = []
        var chosenSz = minSz
        var sz = size
        while true {
            let lastTry = sz - step < minSz
            let curSz = lastTry ? minSz : sz
            let lines = CustomUi.wrapLines(c, flat, w, curSz)
            let lineH = curSz * 1.24
            let neededBelow = Float(lines.count - 1) * lineH + curSz * 0.25
            if neededBelow <= avail || lastTry {
                chosenLines = lines
                chosenSz = curSz
                break
            }
            sz -= step
        }
        let lineH = chosenSz * 1.24
        let maxLines = max(1, Int(((max(Float(0), avail - chosenSz * 0.25)) / lineH).rounded(.down)) + 1)
        let count = min(chosenLines.count, maxLines)
        for i in 0..<count {
            var line = chosenLines[i]
            if i == count - 1 && chosenLines.count > maxLines {
                line = CustomUi.ellipsizeToWidth(c, line, w, chosenSz)
            }
            c.drawText(line, x, y + Float(i) * lineH, chosenSz, argb(color), false, 0)
        }
    }

    private static func wrapLines(_ c: UiCanvas, _ flat: String, _ width: Float, _ sz: Float) -> [String] {
        var lines: [String] = []
        var rest = Array(flat)
        while !rest.isEmpty {
            var len = rest.count
            while len > 1 && c.measureText(String(rest[0..<len]), sz, false) > width { len -= 1 }
            if len < rest.count {
                var spaceIdx = len
                while spaceIdx >= 0 && (spaceIdx >= rest.count || rest[spaceIdx] != " ") { spaceIdx -= 1 }
                if spaceIdx > len / 2 { len = spaceIdx }
            }
            lines.append(String(rest[0..<len]).trimmingCharacters(in: .whitespacesAndNewlines))
            rest = Array(String(rest[len...]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return lines
    }

    private static func ellipsizeToWidth(_ c: UiCanvas, _ line: String, _ width: Float, _ sz: Float) -> String {
        var s = line
        while s.last == " " { s.removeLast() }
        while !s.isEmpty && c.measureText(s + "…", sz, false) > width { s.removeLast() }
        return s + "…"
    }

    /// Java `drawItemDescription`: at most two muted lines.
    func drawItemDescription(_ c: UiCanvas, _ text: String?, _ x: Float, _ y: Float, _ w: Float, _ size: Float) {
        guard let text = text else { return }
        let normalized = collapseSpaces(text)
        if normalized.isEmpty { return }
        let chars = Array(normalized)
        var cut = chars.count
        if c.measureText(normalized, size, false) > w {
            while cut > 1 && c.measureText(String(chars[0..<cut]), size, false) > w { cut -= 1 }
            var spaceIdx = cut
            while spaceIdx >= 0 && (spaceIdx >= chars.count || chars[spaceIdx] != " ") { spaceIdx -= 1 }
            if spaceIdx > cut / 2 { cut = spaceIdx }
        }
        c.drawText(String(chars[0..<cut]).trimmingCharacters(in: .whitespacesAndNewlines), x, y, size, argb(UiPal.muted), false, 0)
        if cut < chars.count {
            let second = String(chars[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
            c.drawText(second, x, y + 1.25 * size, fitTextSize(c, second, size, w, false), argb(UiPal.muted), false, 0)
        }
    }

    static func truncate(_ s: String?, _ n: Int) -> String {
        guard let s = s else { return "" }
        if s.count <= n { return s }
        return String(s.prefix(n - 1)) + "…"
    }
}
