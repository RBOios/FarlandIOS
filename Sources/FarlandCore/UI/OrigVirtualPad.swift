// Original-mode virtual gamepad geometry + button mapping (Java VirtualPadOverlay, Android v1.0.38).
// Pure logic only: the UIKit overlay in App/Orig draws these rects and forwards touches, so layout,
// hit-testing and the stick/d-pad math stay unit-testable here. Android lays out in device pixels;
// the proportional formulas transfer unchanged to iOS points and only the pixel minimums are scaled
// down (approx. density 2.6) so the pad keeps the same physical size.

import Foundation

/// Button ids match the Java constants (BTN_UP=1 ... BTN_END_TURN=16).
public enum OrigPadButton: Int, CaseIterable {
    case up = 1, down, left, right
    case a, b, x, y
    case l1, r1, l2, r2
    case menu, cheat, rclickPill, endTurn

    public var isDirection: Bool { rawValue >= 1 && rawValue <= 4 }
    /// Tile-step delta for the d-pad (nativeTileStep), nil for other buttons.
    public var tileDelta: (dx: Int, dy: Int)? {
        switch self {
        case .up: return (0, -1)
        case .down: return (0, 1)
        case .left: return (-1, 0)
        case .right: return (1, 0)
        default: return nil
        }
    }
}

public struct OrigPadRect: Equatable {
    public var x: Float, y: Float, w: Float, h: Float
    public init(_ x: Float, _ y: Float, _ w: Float, _ h: Float) { self.x = x; self.y = y; self.w = w; self.h = h }
    public var minX: Float { x }
    public var minY: Float { y }
    public var maxX: Float { x + w }
    public var maxY: Float { y + h }
    public var centerX: Float { x + w / 2 }
    public var centerY: Float { y + h / 2 }
    public func contains(_ px: Float, _ py: Float) -> Bool { px >= x && px <= maxX && py >= y && py <= maxY }
    public func offsetBy(_ dx: Float, _ dy: Float) -> OrigPadRect { OrigPadRect(x + dx, y + dy, w, h) }
}

public struct OrigPadLayout: Equatable {
    public var rects: [OrigPadButton: OrigPadRect] = [:]
    /// The 8 movable groups, same order as the Java GROUP_LABELS / LauncherSettings.padOffsets.
    public var groupRects: [OrigPadRect] = []
    public var dpadCenter: (x: Float, y: Float) = (0, 0)
    public var dpadArm: Float = 0
    public var abxyCenter: (x: Float, y: Float) = (0, 0)
    public var abxySpread: Float = 0
    public var abxyBtnR: Float = 0
    public var stickCenter: (x: Float, y: Float) = (0, 0)
    public var stickBaseR: Float = 0
    public var stickKnobR: Float = 0

    public static let groupNames = ["십자키", "버튼 (ABXY)", "L1 / L2", "R1 / R2", "− 치트", "+ 메뉴", "마우스 스틱", "턴종료"]

    public init() {}

    public static func == (a: OrigPadLayout, b: OrigPadLayout) -> Bool {
        a.rects == b.rects && a.groupRects == b.groupRects && a.dpadArm == b.dpadArm && a.stickBaseR == b.stickBaseR
    }

    /// Java clampDelta: shift `delta` so [minVal, maxVal] stays inside [lo, hi].
    static func clampDelta(_ minVal: Float, _ maxVal: Float, _ delta: Float, _ lo: Float, _ hi: Float) -> Float {
        var d = delta
        if minVal + d < lo { d = lo - minVal }
        if maxVal + d > hi { d = hi - maxVal }
        return d
    }

    /// Port of VirtualPadOverlay.layout (top HUD pills omitted: iOS keeps its own ☰ button and the
    /// shoulder/capsule buttons already cover those actions). `offsets` is 16 normalized values
    /// (8 groups x/y), `safeTop` the top safe-area inset in points.
    public static func compute(width w: Float, height h: Float, safeTop: Float,
                               padScale ps: Float, virtualFace: String, offsets: [Float]) -> OrigPadLayout {
        var l = OrigPadLayout()
        guard w > 0, h > 0 else { return l }
        let off: (Int) -> (x: Float, y: Float) = { g in
            guard offsets.count >= g * 2 + 2 else { return (0, 0) }
            return (GameConfig.clampPadOffset(offsets[g * 2]), GameConfig.clampPadOffset(offsets[g * 2 + 1]))
        }
        let portrait = h > w
        let aspect = w / max(1, h)
        let nearSquare = portrait && aspect >= 0.70
        let margin = max(6, min(w, h) * 0.016)

        var dpadSize: Float
        if nearSquare {
            dpadSize = min(w * 0.305, h * 0.275) * (ps / 1.25)
            dpadSize = max(84, min(min(w * 0.355, h * 0.31), dpadSize))
        } else if portrait {
            dpadSize = min(w * 0.43, h * 0.245) * (ps / 1.25)
            dpadSize = max(58, min(w * 0.465, dpadSize))
        } else {
            dpadSize = min(w * 0.23, h * 0.44) * (ps / 1.25)
            dpadSize = max(65, min(min(w * 0.28, h * 0.50), dpadSize))
        }
        let arm = dpadSize / 3
        let crossR = arm * 1.5
        l.dpadArm = arm

        let capW = max(37, dpadSize * 0.44)
        let capH = max(24, min(40, dpadSize * 0.145))
        let shW = portrait ? min(w * 0.228, dpadSize * (nearSquare ? 0.66 : 0.56)) : max(45, dpadSize * 0.50)
        let shH = max(28, min(48, dpadSize * (nearSquare ? 0.145 : 0.175)))

        var dpadCx: Float = 0, dpadCy: Float = 0
        var abxyCx: Float = 0, abxyCy: Float = 0
        var stickCx: Float = 0, stickCy: Float = 0, stickR: Float = 0
        var l1 = OrigPadRect(0, 0, 0, 0), l2 = OrigPadRect(0, 0, 0, 0)
        var r1 = OrigPadRect(0, 0, 0, 0), r2 = OrigPadRect(0, 0, 0, 0)
        var cheatCap = OrigPadRect(0, 0, 0, 0), menuCap = OrigPadRect(0, 0, 0, 0), endCap = OrigPadRect(0, 0, 0, 0)

        if portrait {
            let topBarH = safeTop + max(30, min(46, h * (nearSquare ? 0.045 : 0.055)))
            let gameH = min(w * 0.75, h * (nearSquare ? 0.54 : 0.46))
            let gameBottom = topBarH + gameH
            let bottomPad = max(margin * 2, h * (nearSquare ? 0.024 : 0.032))
            let btnR = arm * 0.56, spread = arm * 0.96, outer = spread + btnR
            l.abxyBtnR = btnR; l.abxySpread = spread
            if nearSquare {
                let deckH = shH + 8 + capH + 7 + crossR * 2 + 12
                let availH = max(deckH, (h - bottomPad) - (gameBottom + 6))
                let deckTop = gameBottom + 6 + max(0, (availH - deckH) * 0.35)
                l2 = OrigPadRect(margin, deckTop, shW, shH)
                l1 = OrigPadRect(l2.maxX + 6, deckTop, shW, shH)
                let r2W = shW * 1.06
                r2 = OrigPadRect(w - margin - r2W, deckTop, r2W, shH)
                r1 = OrigPadRect(r2.minX - 6 - shW, deckTop, shW, shH)
                let capY = deckTop + shH + 8
                dpadCx = margin + crossR + w * 0.018
                dpadCy = min(h - bottomPad - crossR - 8, capY + capH + 7 + crossR)
                abxyCx = w - margin - outer - w * 0.018
                abxyCy = dpadCy
                cheatCap = OrigPadRect(dpadCx - capW / 2, capY, capW, capH)
                menuCap = OrigPadRect(abxyCx - capW / 2, capY, capW, capH)
                let endW = min(capW * 0.94, max(37, (menuCap.minX - cheatCap.maxX) - 12))
                endCap = OrigPadRect(w / 2 - endW / 2, capY, endW, capH)
                stickR = max(23, min(w * 0.085, dpadSize * 0.22))
                stickCx = w / 2; stickCy = dpadCy
            } else {
                stickR = max(30, min(w * 0.115, dpadSize * 0.24))
                let deckH = shH + 10 + capH + 9 + crossR * 2 + 12 + stickR * 2 + 12
                let availH = max(deckH, (h - bottomPad) - (gameBottom + 8))
                let deckTop = gameBottom + 8 + min(availH * 0.18, max(0, (availH - deckH) * 0.32))
                l2 = OrigPadRect(margin, deckTop, shW, shH)
                l1 = OrigPadRect(l2.maxX + 5, deckTop, shW, shH)
                let r2W = shW * 1.06
                r2 = OrigPadRect(w - margin - r2W, deckTop, r2W, shH)
                r1 = OrigPadRect(r2.minX - 5 - shW, deckTop, shW, shH)
                let capY = deckTop + shH + min(16, max(9, (availH - deckH) * 0.14 + 9))
                dpadCx = margin + crossR + 2
                dpadCy = min(h - bottomPad - stickR * 2 - 16 - crossR, capY + capH + 9 + crossR)
                abxyCx = w - margin - outer - 2
                abxyCy = dpadCy
                cheatCap = OrigPadRect(dpadCx - capW / 2, capY, capW, capH)
                menuCap = OrigPadRect(abxyCx - capW / 2, capY, capW, capH)
                let endW = min(capW * 0.92, max(35, (menuCap.minX - cheatCap.maxX) - 12))
                endCap = OrigPadRect(w / 2 - endW / 2, capY, endW, capH)
                stickCx = w / 2
                stickCy = min(h - bottomPad - stickR - 12, dpadCy + crossR + 14 + stickR)
            }
        } else {
            let btnR = arm * 0.56, spread = arm * 0.96, outer = spread + btnR
            l.abxyBtnR = btnR; l.abxySpread = spread
            dpadCx = margin + crossR + 7
            dpadCy = h - crossR - max(margin * 2.4, h * 0.056)
            abxyCx = w - margin - outer - 7
            abxyCy = dpadCy
            let capY = dpadCy - crossR - capH - 7
            cheatCap = OrigPadRect(dpadCx - capW / 2, capY, capW, capH)
            menuCap = OrigPadRect(abxyCx - capW / 2, capY, capW, capH)
            let shY = safeTop + 10
            l2 = OrigPadRect(margin, shY, shW, shH)
            l1 = OrigPadRect(margin, shY + shH + 5, shW, shH)
            let r2W = shW * 1.12
            r2 = OrigPadRect(w - margin - r2W, shY, r2W, shH)
            r1 = OrigPadRect(w - margin - shW, shY + shH + 5, shW, shH)
            endCap = OrigPadRect(w - margin - shW, r1.maxY + 5, shW, capH)
            let stickGap = max(40, cheatCap.minY - l1.maxY - 12)
            stickR = max(24, min(stickGap * 0.42, min(dpadSize * 0.24, h * 0.088)))
            stickCx = dpadCx
            stickCy = (l1.maxY + cheatCap.minY) / 2 - 3
        }
        l.stickBaseR = stickR
        l.stickKnobR = stickR * 0.48

        // Custom offsets, clamped inside the screen (Java padEdge=8px -> 6pt).
        let edge: Float = 6
        func shift(_ g: Int, _ minX: Float, _ maxX: Float, _ minY: Float, _ maxY: Float) -> (Float, Float) {
            let o = off(g)
            return (clampDelta(minX, maxX, o.x * w, edge, w - edge),
                    clampDelta(minY, maxY, o.y * h, edge, h - edge))
        }
        var d = shift(0, dpadCx - crossR, dpadCx + crossR, dpadCy - crossR, dpadCy + crossR)
        dpadCx += d.0; dpadCy += d.1
        let outer = l.abxySpread + l.abxyBtnR
        d = shift(1, abxyCx - outer, abxyCx + outer, abxyCy - outer, abxyCy + outer)
        abxyCx += d.0; abxyCy += d.1
        d = shift(2, min(l2.minX, l1.minX), max(l2.maxX, l1.maxX), min(l2.minY, l1.minY), max(l2.maxY, l1.maxY))
        l2 = l2.offsetBy(d.0, d.1); l1 = l1.offsetBy(d.0, d.1)
        d = shift(3, min(r2.minX, r1.minX), max(r2.maxX, r1.maxX), min(r2.minY, r1.minY), max(r2.maxY, r1.maxY))
        r2 = r2.offsetBy(d.0, d.1); r1 = r1.offsetBy(d.0, d.1)
        d = shift(4, cheatCap.minX, cheatCap.maxX, cheatCap.minY, cheatCap.maxY)
        cheatCap = cheatCap.offsetBy(d.0, d.1)
        d = shift(5, menuCap.minX, menuCap.maxX, menuCap.minY, menuCap.maxY)
        menuCap = menuCap.offsetBy(d.0, d.1)
        d = shift(6, stickCx - stickR, stickCx + stickR, stickCy - stickR, stickCy + stickR)
        stickCx += d.0; stickCy += d.1
        d = shift(7, endCap.minX, endCap.maxX, endCap.minY, endCap.maxY)
        endCap = endCap.offsetBy(d.0, d.1)

        l.dpadCenter = (dpadCx, dpadCy)
        l.abxyCenter = (abxyCx, abxyCy)
        l.stickCenter = (stickCx, stickCy)
        l.groupRects = [
            OrigPadRect(dpadCx - crossR, dpadCy - crossR, crossR * 2, crossR * 2),
            OrigPadRect(abxyCx - outer, abxyCy - outer, outer * 2, outer * 2),
            OrigPadRect(min(l2.minX, l1.minX), min(l2.minY, l1.minY),
                        max(l2.maxX, l1.maxX) - min(l2.minX, l1.minX), max(l2.maxY, l1.maxY) - min(l2.minY, l1.minY)),
            OrigPadRect(min(r2.minX, r1.minX), min(r2.minY, r1.minY),
                        max(r2.maxX, r1.maxX) - min(r2.minX, r1.minX), max(r2.maxY, r1.maxY) - min(r2.minY, r1.minY)),
            cheatCap, menuCap,
            OrigPadRect(stickCx - stickR, stickCy - stickR, stickR * 2, stickR * 2),
            endCap,
        ]

        let btnR = l.abxyBtnR, spread = l.abxySpread
        let right = OrigPadRect(abxyCx + spread - btnR, abxyCy - btnR, btnR * 2, btnR * 2)
        let bottom = OrigPadRect(abxyCx - btnR, abxyCy + spread - btnR, btnR * 2, btnR * 2)
        let top = OrigPadRect(abxyCx - btnR, abxyCy - spread - btnR, btnR * 2, btnR * 2)
        let left = OrigPadRect(abxyCx - spread - btnR, abxyCy - btnR, btnR * 2, btnR * 2)
        // Android v1.0.39: positions are South/East/West/North; the letter at each is the function.
        let positions = [bottom, right, left, top]
        let buttons: [Character: OrigPadButton] = ["A": .a, "B": .b, "X": .x, "Y": .y]
        for (i, letter) in FaceLayout.valid(virtualFace, xbox: false).enumerated() {
            if let btn = buttons[letter] { l.rects[btn] = positions[i] }
        }
        l.rects[.l1] = l1; l.rects[.l2] = l2; l.rects[.r1] = r1; l.rects[.r2] = r2
        l.rects[.cheat] = cheatCap; l.rects[.menu] = menuCap; l.rects[.endTurn] = endCap
        return l
    }

    public func hitStick(_ x: Float, _ y: Float) -> Bool {
        hypot(x - stickCenter.x, y - stickCenter.y) <= stickBaseR * 1.28
    }

    /// Java hitTest order (minus the top HUD pills): capsules, face buttons, shoulders, d-pad.
    public func hitTest(_ x: Float, _ y: Float) -> OrigPadButton? {
        for btn in [OrigPadButton.menu, .cheat, .endTurn, .a, .b, .x, .y, .l1, .l2, .r1, .r2] {
            if let r = rects[btn], r.contains(x, y) { return btn }
        }
        if groupRects.count > 0, groupRects[0].contains(x, y) {
            return Self.dpadDirection(dx: x - dpadCenter.x, dy: y - dpadCenter.y, arm: dpadArm)
        }
        return nil
    }

    /// Initial d-pad direction: dead center and far corners ignored, clear axis dominance required.
    public static func dpadDirection(dx: Float, dy: Float, arm: Float) -> OrigPadButton? {
        let dist = hypot(dx, dy)
        if dist < arm * 0.34 || dist > arm * 1.65 { return nil }
        let ax = abs(dx), ay = abs(dy)
        if ax > ay * 1.15 { return dx < 0 ? .left : .right }
        if ay > ax * 1.15 { return dy < 0 ? .up : .down }
        return ax > ay ? (dx < 0 ? .left : .right) : (dy < 0 ? .up : .down)
    }

    /// Direction while sliding on the d-pad: 1.45x hysteresis so thumb jitter never zigzags
    /// (the 85ms switch cooldown lives in the touch handler).
    public static func dpadSlideDirection(current: OrigPadButton, dx: Float, dy: Float, arm: Float) -> OrigPadButton {
        guard hypot(dx, dy) >= arm * 0.48 else { return current }
        let ax = abs(dx), ay = abs(dy)
        let horiz = current == .left || current == .right
        if horiz {
            if ay > ax * 1.45 { return dy < 0 ? .up : .down }
            if ax > ay * 1.25 { return dx < 0 ? .left : .right }
        } else {
            if ax > ay * 1.45 { return dx < 0 ? .left : .right }
            if ay > ax * 1.25 { return dy < 0 ? .up : .down }
        }
        return current
    }

    /// Stick deflection normalized to -1...1 (Java updateStickPos: travel is 0.85 * base radius).
    public func stickNormalized(x: Float, y: Float) -> (x: Float, y: Float) {
        var dx = x - stickCenter.x, dy = y - stickCenter.y
        let maxDist = max(1, stickBaseR * 0.85)
        let dist = hypot(dx, dy)
        if dist > maxDist { dx *= maxDist / dist; dy *= maxDist / dist }
        return (dx / maxDist, dy / maxDist)
    }

    /// Analog mouse speed in game px/s (Java updateAnalogMouseMotion): 0.12 dead zone,
    /// 28 px/s at a subtle tilt rising quadratically to 420 px/s at full tilt.
    public static func stickMouseSpeed(magnitude mag: Float, sensitivity: Float) -> Float {
        let deadzone: Float = 0.12
        guard mag > deadzone else { return 0 }
        let t = (min(1, mag) - deadzone) / (1 - deadzone)
        return (28 + 392 * t * t) * sensitivity
    }

    /// OrigConfig.effectiveSpeed: fixed speed, raised by R2 hold (r2Speed) or the R2 toggle cycle.
    public static func effectiveSpeed(fixed: Int, r2HoldMode: Bool, r2Held: Bool,
                                      r2Speed: Int, r2ToggleSpeed: Int) -> Int {
        var spd = fixed
        if r2HoldMode {
            if r2Held && r2Speed > spd { spd = r2Speed }
        } else if r2ToggleSpeed > spd {
            spd = r2ToggleSpeed
        }
        return max(1, min(4, spd))
    }

    /// R2 toggle press: 1 -> 2 -> 3 -> 4 -> 1 (Java padListener).
    public static func nextR2ToggleSpeed(_ cur: Int) -> Int { cur >= 4 ? 1 : cur + 1 }
}
