// Original-mode virtual gamepad overlay (Java VirtualPadOverlay + EmuSurfaceView.padListener,
// Android v1.0.38). Geometry/hit-testing live in FarlandCore.OrigPadLayout; this view draws the
// frosted-glass pad, tracks multi-touch pointers, and forwards button/stick events to OrigRunner.
// The top HUD pills of the Android original are not drawn: iOS keeps its own ☰ button and the
// shoulder/capsule buttons already cover 강제저장/메뉴/미행동/R2. The touchpad-mode 우클릭 pill is kept.

import SwiftUI
import UIKit
import GameController
import FarlandCore

struct OrigVirtualPadRep: UIViewRepresentable {
    let runner: OrigRunner
    var customize: Bool
    /// 0 = system menu, 1 = savestate slots, 2 = cheats (OrigGameScreen page numbers).
    var onOpenPage: (Int) -> Void
    var onCustomizeDone: () -> Void

    func makeUIView(context: Context) -> OrigVirtualPadView {
        let v = OrigVirtualPadView(runner: runner)
        v.onOpenPage = onOpenPage
        v.onCustomizeDone = onCustomizeDone
        v.customize = customize
        return v
    }
    func updateUIView(_ uiView: OrigVirtualPadView, context: Context) {
        uiView.onOpenPage = onOpenPage
        uiView.onCustomizeDone = onCustomizeDone
        if uiView.customize != customize { uiView.customize = customize }
        uiView.refresh()
    }
}

final class OrigVirtualPadView: UIView {
    private let runner: OrigRunner
    var onOpenPage: ((Int) -> Void)?
    var onCustomizeDone: (() -> Void)?
    var customize = false {
        didSet { if customize != oldValue { clearAll(); setNeedsDisplay() } }
    }

    private var layout = OrigPadLayout()
    private var pointerButtons: [ObjectIdentifier: OrigPadButton] = [:]
    private var held: Set<OrigPadButton> = []
    private var stickTouch: ObjectIdentifier?
    private var stickNorm: (x: Float, y: Float) = (0, 0)
    private var stickDownTime: TimeInterval = 0
    private var stickDragged = false
    private var cursorPos: (x: Double, y: Double)?
    private var lastStickTick: TimeInterval = 0
    private var stickTicking = false
    private var redrawTimer: Timer?
    private var repeatTimer: Timer?
    private var heldDirection: OrigPadButton?
    private var lastDpadSwitch: TimeInterval = 0
    private var dragGroup = -1
    private var dragTouch: ObjectIdentifier?
    private var dragLast = CGPoint.zero
    private var observers: [NSObjectProtocol] = []
    /// Android v1.0.39: physical pad routing (was connection detection only).
    private var physicalHeld: [String: OrigPadButton] = [:]
    private var physicalStick = false
    /// Android v1.0.40: virtual and physical presses are tracked separately, and a
    /// release reaches the game only when its press was forwarded there (Java
    /// EmuSurfaceView.PadListener), so opening/closing an overlay mid-press can
    /// neither stick a button nor invent a release.
    private var tracker = OrigPadPressTracker()

    init(runner: OrigRunner) {
        self.runner = runner
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        contentMode = .redraw
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshPhysicalPad()
            })
        }
        // Android v1.0.40 OrigActivity.onPause: release both pads and clear the
        // direction/trigger state so nothing sticks across a background trip.
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.pauseRelease()
        })
        refreshPhysicalPad()
        // Keep dynamic labels (R1 미행동 count, R2 speed) fresh like the Java render loop.
        redrawTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self, self.padVisible || self.pillVisible else { return }
            self.setNeedsDisplay()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        repeatTimer?.invalidate()
        redrawTimer?.invalidate()
    }

    private func refreshPhysicalPad() {
        let pads = GCController.controllers().compactMap { $0.extendedGamepad }
        let connected = !pads.isEmpty
        if runner.physicalGamepadConnected != connected {
            runner.physicalGamepadConnected = connected
            if connected { clearAll() } else { releasePhysical() }
            setNeedsDisplay()
        }
        for pad in pads { attachPhysical(pad) }
    }

    private func releasePhysical() {
        for btn in physicalHeld.values { releaseButton(.physical, btn) }
        physicalHeld.removeAll()
        physicalStick = false
        if stickTouch == nil { stickNorm = (0, 0) }
        if !held.contains(.r2) { runner.r2Held = false }
    }

    /// Java EmuSurfaceView.setActivityPaused(true).
    private func pauseRelease() {
        releasePhysical()
        clearAll()
        heldDirection = nil
        repeatTimer?.invalidate(); repeatTimer = nil
        runner.r2Held = false
        stickNorm = (0, 0)
    }

    private func pressButton(_ source: OrigPadSource, _ btn: OrigPadButton) {
        switch tracker.press(source, btn, overlayOpen: overlayOpen) {
        case .ignore:
            break
        case .overlay:
            haptic(false)
            if btn.isDirection { heldDirection = btn; startRepeat() }
            runner.overlayPad(btn)
        case .forward:
            buttonDown(btn)
        }
    }

    private func releaseButton(_ source: OrigPadSource, _ btn: OrigPadButton) {
        let sendUp = tracker.release(source, btn)
        if btn.isDirection && heldDirection == btn && !tracker.isHeld(btn) {
            heldDirection = nil
            repeatTimer?.invalidate(); repeatTimer = nil
        }
        if sendUp { buttonUp(btn) }
    }

    /// Java OrigActivity.mapKeyToPadButton: face positions follow `physicalFace`, the rest is fixed.
    /// GameController reports positions (A below, B right, X left, Y above), like Android key codes.
    private func attachPhysical(_ pad: GCExtendedGamepad) {
        func bind(_ button: GCControllerButtonInput?, _ key: String, _ resolve: @escaping () -> OrigPadButton) {
            button?.pressedChangedHandler = { [weak self] _, _, pressed in
                guard let self = self else { return }
                if pressed {
                    guard self.runner.phase == .running, !self.customize,
                          self.physicalHeld[key] == nil else { return }
                    let btn = resolve()
                    self.physicalHeld[key] = btn
                    // Overlay open: pressButton routes to list navigation (v1.0.40).
                    self.pressButton(.physical, btn)
                } else if let btn = self.physicalHeld.removeValue(forKey: key) {
                    self.releaseButton(.physical, btn)
                }
            }
        }
        func face(_ position: Int) -> OrigPadButton {
            switch FaceLayout.action(at: position, in: runner.settings.physicalFace) {
            case "B": return .b
            case "X": return .x
            case "Y": return .y
            default: return .a
            }
        }
        bind(pad.buttonA, "a") { face(0) }
        bind(pad.buttonB, "b") { face(1) }
        bind(pad.buttonX, "x") { face(2) }
        bind(pad.buttonY, "y") { face(3) }
        bind(pad.dpad.up, "up") { .up }
        bind(pad.dpad.down, "down") { .down }
        bind(pad.dpad.left, "left") { .left }
        bind(pad.dpad.right, "right") { .right }
        bind(pad.leftShoulder, "l1") { .l1 }
        bind(pad.rightShoulder, "r1") { .r1 }
        bind(pad.leftTrigger, "l2") { .l2 }
        bind(pad.rightTrigger, "r2") { .r2 }
        bind(pad.buttonOptions, "select") { .cheat }
        bind(pad.buttonMenu, "start") { .menu }
        pad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            guard let self = self, self.runner.phase == .running, !self.overlayOpen, !self.customize else { return }
            self.physicalStick = hypot(x, y) > 0.12
            if self.stickTouch == nil {
                self.stickNorm = (x, -y)   // GameController Y grows up, the mouse stick grows down
                if self.physicalStick {
                    if self.cursorPos == nil {
                        let c = self.runner.cursor
                        self.cursorPos = (Double(c.0), Double(c.1))
                        self.lastStickTick = ProcessInfo.processInfo.systemUptime
                    }
                    if !self.stickTicking { self.tickStick() }
                }
            }
        }
    }

    /// Pad is drawn in virtual-pad mode, or forced while customizing (Java: customize ignores mode).
    private var padVisible: Bool { customize || runner.showsVirtualPad }
    /// Touchpad mode keeps only the 우클릭 pill (Java BTN_RCLICK_PILL).
    private var pillVisible: Bool { !customize && runner.settings.controlMode == 2 && !runner.physicalGamepadConnected }
    private var pillRect: CGRect {
        let w: CGFloat = 92, h: CGFloat = 44
        return CGRect(x: 12, y: bounds.height - 12 - h, width: w, height: h)
    }
    private var overlayOpen: Bool {
        runner.menuOpen || runner.dialog != nil || runner.popup != nil || runner.messageBox != nil
    }

    func refresh() {
        relayout()
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        relayout()
    }

    private func relayout() {
        let s = runner.settings
        layout = OrigPadLayout.compute(width: Float(bounds.width), height: Float(bounds.height),
                                       safeTop: Float(safeAreaInsets.top), padScale: s.padScale,
                                       virtualFace: s.virtualFace, offsets: s.padOffsets)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // The pad stays usable over an open overlay for list navigation (v1.0.40);
        // only the pad controls themselves take touches, the rest reaches the overlay.
        guard runner.phase == .running else { return nil }
        if customize { return self }
        if padVisible {
            let x = Float(point.x), y = Float(point.y)
            if layout.hitStick(x, y) || layout.hitTest(x, y) != nil { return self }
            return nil   // let other touches reach the game view below
        }
        if pillVisible && pillRect.contains(point) { return self }
        return nil
    }

    // MARK: touch handling (Java VirtualPadOverlay.onTouchEvent)

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let p = t.location(in: self)
            let id = ObjectIdentifier(t)
            if customize {
                if dragTouch == nil { beginCustomizeTouch(p, id) }
                continue
            }
            if pillVisible && pillRect.contains(p) {
                pointerButtons[id] = .rclickPill
                updateHeld()
                continue
            }
            guard padVisible else { continue }
            if stickTouch == nil && layout.hitStick(Float(p.x), Float(p.y)) {
                stickTouch = id
                stickDownTime = t.timestamp
                stickDragged = false
                updateStick(p)
                continue
            }
            if let btn = layout.hitTest(Float(p.x), Float(p.y)) {
                pointerButtons[id] = btn
                updateHeld()
            }
        }
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            let p = t.location(in: self)
            let id = ObjectIdentifier(t)
            if customize {
                if id == dragTouch && dragGroup >= 0 {
                    let dx = Float(p.x - dragLast.x) / max(1, Float(bounds.width))
                    let dy = Float(p.y - dragLast.y) / max(1, Float(bounds.height))
                    var offsets = runner.settings.padOffsets
                    offsets[dragGroup * 2] = GameConfig.clampPadOffset(offsets[dragGroup * 2] + dx)
                    offsets[dragGroup * 2 + 1] = GameConfig.clampPadOffset(offsets[dragGroup * 2 + 1] + dy)
                    runner.updatePadOffsets(offsets)
                    relayout()
                }
                dragLast = p
                continue
            }
            if id == stickTouch {
                updateStick(p)
                continue
            }
            if let cur = pointerButtons[id], cur.isDirection, padVisible {
                let dx = Float(p.x) - layout.dpadCenter.x
                let dy = Float(p.y) - layout.dpadCenter.y
                let nd = OrigPadLayout.dpadSlideDirection(current: cur, dx: dx, dy: dy, arm: layout.dpadArm)
                if nd != cur && t.timestamp - lastDpadSwitch >= 0.085 {
                    lastDpadSwitch = t.timestamp
                    pointerButtons[id] = nd
                    updateHeld()
                }
            }
        }
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        endTouches(touches, cancelled: false)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        endTouches(touches, cancelled: true)
    }

    private func endTouches(_ touches: Set<UITouch>, cancelled: Bool) {
        if cancelled { clearAll(); setNeedsDisplay(); return }
        for t in touches {
            let id = ObjectIdentifier(t)
            if customize {
                if id == dragTouch {
                    dragTouch = nil
                    if dragGroup >= 0 { runner.updatePadOffsets(runner.settings.padOffsets) }  // save on release
                    dragGroup = -1
                }
                continue
            }
            if id == stickTouch {
                let isTap = !stickDragged && (t.timestamp - stickDownTime < 0.230)
                stickTouch = nil
                stickNorm = (0, 0)
                if isTap {
                    let c = runner.cursor
                    runner.click(c.0, c.1)
                }
                continue
            }
            if pointerButtons.removeValue(forKey: id) != nil { updateHeld() }
        }
        setNeedsDisplay()
    }

    func clearAll() {
        pointerButtons.removeAll()
        stickTouch = nil
        stickNorm = (0, 0)
        dragTouch = nil
        dragGroup = -1
        updateHeld()
    }

    private func updateHeld() {
        let now = Set(pointerButtons.values)
        for btn in OrigPadButton.allCases {
            if now.contains(btn) && !held.contains(btn) {
                held.insert(btn)
                pressButton(.virtual, btn)
            } else if !now.contains(btn) && held.contains(btn) {
                held.remove(btn)
                releaseButton(.virtual, btn)
            }
        }
        setNeedsDisplay()
    }

    private func haptic(_ strong: Bool) {
        let level = runner.settings.hapticStrength
        guard level > 0 else { return }
        let style: UIImpactFeedbackGenerator.FeedbackStyle = strong || level >= 3 ? .medium : .light
        UIImpactFeedbackGenerator(style: style).impactOccurred(intensity: level == 1 ? 0.5 : 1.0)
    }

    // MARK: button mapping (Java EmuSurfaceView.padListener)

    private func buttonDown(_ btn: OrigPadButton) {
        switch btn {
        case .up, .down, .left, .right:
            heldDirection = btn
            if let d = btn.tileDelta { runner.tileStep(d.dx, d.dy) }
            haptic(false)
            startRepeat()
        case .a:
            haptic(false); runner.mouseButton(0, down: true)
        case .b, .rclickPill:
            haptic(false); runner.mouseButton(1, down: true)
        case .x:
            haptic(false); runner.menuCommand(40010)
        case .y:
            haptic(false); runner.menuCommand(40030)
        case .l1:
            haptic(false); runner.keyDown(0x1B)
        case .r1:
            haptic(false); runner.padNextUnacted()
        case .l2:
            haptic(true); onOpenPage?(1)
        case .r2:
            haptic(false)
            if runner.settings.r2HoldMode {
                runner.r2Held = true
            } else {
                runner.r2ToggleSpeed = OrigPadLayout.nextR2ToggleSpeed(runner.r2ToggleSpeed)
            }
        case .menu:
            haptic(true); onOpenPage?(0)
        case .cheat:
            haptic(true); onOpenPage?(2)
        case .endTurn:
            haptic(true); runner.menuCommand(40009)
        }
    }

    private func buttonUp(_ btn: OrigPadButton) {
        switch btn {
        case .up, .down, .left, .right:
            // Keep repeating while the other source still holds the direction.
            if heldDirection == btn && !tracker.isHeld(btn) {
                heldDirection = nil
                repeatTimer?.invalidate(); repeatTimer = nil
            }
        case .a:
            runner.mouseButton(0, down: false)
        case .b, .rclickPill:
            runner.mouseButton(1, down: false)
        case .l1:
            runner.keyUp(0x1B)
        case .r2:
            runner.r2Held = false   // Android v1.0.40: unconditional
        default:
            break
        }
    }

    /// D-pad auto-repeat: first repeat after 260ms, then every 135ms (Java emuLoop).
    /// While an overlay is open the repeat drives list navigation, otherwise tile
    /// steps — including when the overlay opens/closes mid-hold, like the Java loop.
    private func startRepeat() {
        repeatTimer?.invalidate()
        let first = Timer(timeInterval: 0.260, repeats: false) { [weak self] _ in
            guard let self = self, let dir = self.heldDirection else { return }
            self.repeatDirection(dir)
            self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.135, repeats: true) { [weak self] _ in
                guard let self = self, let dir = self.heldDirection else { return }
                self.repeatDirection(dir)
            }
        }
        RunLoop.main.add(first, forMode: .common)
        repeatTimer = first
    }

    private func repeatDirection(_ dir: OrigPadButton) {
        if overlayOpen {
            runner.overlayPad(dir)
        } else if let d = dir.tileDelta {
            runner.tileStep(d.dx, d.dy)
        }
    }

    // MARK: analog stick mouse (Java updateAnalogMouseMotion, driven by a display timer)

    private func updateStick(_ p: CGPoint) {
        stickNorm = layout.stickNormalized(x: Float(p.x), y: Float(p.y))
        if hypot(stickNorm.x, stickNorm.y) > 0.22 { stickDragged = true }
        if cursorPos == nil {
            let c = runner.cursor
            cursorPos = (Double(c.0), Double(c.1))
            lastStickTick = ProcessInfo.processInfo.systemUptime
        }
        if !stickTicking { tickStick() }
    }

    private func tickStick() {
        guard stickTouch != nil || physicalStick else { cursorPos = nil; stickTicking = false; return }
        stickTicking = true
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.05, max(0.001, now - lastStickTick))
        lastStickTick = now
        let mag = hypot(stickNorm.x, stickNorm.y)
        let speed = OrigPadLayout.stickMouseSpeed(magnitude: mag, sensitivity: runner.settings.mouseSensitivity)
        if speed > 0, var pos = cursorPos {
            pos.x = max(0, min(639, pos.x + Double(stickNorm.x / mag) * Double(speed) * dt))
            pos.y = max(0, min(479, pos.y + Double(stickNorm.y / mag) * Double(speed) * dt))
            cursorPos = pos
            runner.pointerMove(Int(pos.x.rounded()), Int(pos.y.rounded()))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { [weak self] in
            self?.tickStick()
            self?.setNeedsDisplay()
        }
    }

    // MARK: position customizer (Java customize mode)

    private var toolbarRect: CGRect {
        let w = min(bounds.width - 24, 440)
        return CGRect(x: (bounds.width - w) / 2, y: safeAreaInsets.top + 10, width: w, height: 92)
    }
    private var resetRect: CGRect {
        let bar = toolbarRect
        return CGRect(x: bar.midX - 132 - 6, y: bar.maxY - 48, width: 132, height: 40)
    }
    private var doneRect: CGRect {
        let bar = toolbarRect
        return CGRect(x: bar.midX + 6, y: bar.maxY - 48, width: 132, height: 40)
    }

    private func beginCustomizeTouch(_ p: CGPoint, _ id: ObjectIdentifier) {
        if resetRect.contains(p) {
            runner.updatePadOffsets([Float](repeating: 0, count: 16))
            relayout()
            return
        }
        if doneRect.contains(p) {
            runner.updatePadOffsets(runner.settings.padOffsets)
            onCustomizeDone?()
            return
        }
        // Reverse order so later groups win overlaps; 14pt slop like the Java 14px.
        for g in stride(from: 7, through: 0, by: -1) where g < layout.groupRects.count {
            let r = layout.groupRects[g]
            if p.x >= CGFloat(r.minX) - 14 && p.x <= CGFloat(r.maxX) + 14 &&
               p.y >= CGFloat(r.minY) - 14 && p.y <= CGFloat(r.maxY) + 14 {
                dragGroup = g
                dragTouch = id
                dragLast = p
                return
            }
        }
    }

    // MARK: drawing (frosted glass, remaster palette)

    override func draw(_ rect: CGRect) {
        guard runner.phase == .running, let ctx = UIGraphicsGetCurrentContext() else { return }
        if pillVisible && !padVisible {
            drawTrigger(ctx, pillRect, "우클릭", held: held.contains(.rclickPill), accent: nil)
            return
        }
        guard padVisible else { return }
        let a = CGFloat(max(70, min(235, Int(runner.settings.padOpacity * 255)))) / 255
        let glass = UIColor(red: 0x10 / 255, green: 0x15 / 255, blue: 0x21 / 255, alpha: a)
        let glassInner = UIColor(red: 0x22 / 255, green: 0x2C / 255, blue: 0x42 / 255, alpha: max(0.18, a - 0.16))
        let rim = UIColor(red: 0xDC / 255, green: 0xE6 / 255, blue: 0xFA / 255, alpha: min(1, a + 0.14))
        let rimSub = UIColor(red: 0x8B / 255, green: 0xA0 / 255, blue: 0xC4 / 255, alpha: max(0.2, a - 0.04))

        func cg(_ r: OrigPadRect) -> CGRect { CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.w), height: CGFloat(r.h)) }
        let unacted = runner.unactedAllies
        let r1Label = unacted > 0 ? "R1 미행동(\(unacted))" : (unacted == 0 ? "R1 턴종료" : "R1")
        let fast = runner.effectiveSpeed > 1 || held.contains(.r2)

        if let r = layout.rects[.l2] { drawTrigger(ctx, cg(r), "L2 강제저장", held: held.contains(.l2), accent: nil, fill: glass, rim: rimSub) }
        if let r = layout.rects[.l1] { drawTrigger(ctx, cg(r), "L1 ESC", held: held.contains(.l1), accent: nil, fill: glass, rim: rimSub) }
        if let r = layout.rects[.r1] {
            drawTrigger(ctx, cg(r), r1Label, held: held.contains(.r1),
                        accent: unacted > 0 ? UIColor(red: 0x66 / 255, green: 0xE8 / 255, blue: 0xA0 / 255, alpha: 1) : nil,
                        fill: glass, rim: rimSub)
        }
        if let r = layout.rects[.r2] {
            drawTrigger(ctx, cg(r), "R2 배속 \(runner.effectiveSpeed)x", held: held.contains(.r2),
                        accent: fast ? UIColor(red: 1, green: 0xD8 / 255, blue: 0x6B / 255, alpha: 1) : nil,
                        fill: fast ? UIColor(red: 0x7A / 255, green: 0x4B / 255, blue: 0x0E / 255, alpha: min(1, a + 0.14)) : glass,
                        rim: rim)
        }
        if let r = layout.rects[.cheat] { drawTrigger(ctx, cg(r), "−  치트", held: held.contains(.cheat), accent: nil, fill: glass, rim: rimSub) }
        if let r = layout.rects[.endTurn] {
            drawTrigger(ctx, cg(r), "턴종료", held: held.contains(.endTurn),
                        accent: UIColor(red: 0xD4 / 255, green: 0xA2 / 255, blue: 0x46 / 255, alpha: 1), fill: glass, rim: rimSub)
        }
        if let r = layout.rects[.menu] { drawTrigger(ctx, cg(r), "+  메뉴", held: held.contains(.menu), accent: nil, fill: glass, rim: rimSub) }

        // D-pad cross
        let cx = CGFloat(layout.dpadCenter.x), cy = CGFloat(layout.dpadCenter.y), arm = CGFloat(layout.dpadArm)
        let crossR = arm * 1.5
        ctx.setFillColor(UIColor(red: 0x09 / 255, green: 0x0D / 255, blue: 0x18 / 255, alpha: a / 3).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - crossR * 1.04, y: cy - crossR * 1.04, width: crossR * 2.08, height: crossR * 2.08))
        let halfA = arm * 0.5, halfL = arm * 1.48, cr = arm * 0.2
        let cross = UIBezierPath()
        cross.move(to: CGPoint(x: cx - halfA + cr, y: cy - halfL))
        cross.addLine(to: CGPoint(x: cx + halfA - cr, y: cy - halfL))
        cross.addQuadCurve(to: CGPoint(x: cx + halfA, y: cy - halfL + cr), controlPoint: CGPoint(x: cx + halfA, y: cy - halfL))
        cross.addLine(to: CGPoint(x: cx + halfA, y: cy - halfA))
        cross.addLine(to: CGPoint(x: cx + halfL - cr, y: cy - halfA))
        cross.addQuadCurve(to: CGPoint(x: cx + halfL, y: cy - halfA + cr), controlPoint: CGPoint(x: cx + halfL, y: cy - halfA))
        cross.addLine(to: CGPoint(x: cx + halfL, y: cy + halfA - cr))
        cross.addQuadCurve(to: CGPoint(x: cx + halfL - cr, y: cy + halfA), controlPoint: CGPoint(x: cx + halfL, y: cy + halfA))
        cross.addLine(to: CGPoint(x: cx + halfA, y: cy + halfA))
        cross.addLine(to: CGPoint(x: cx + halfA, y: cy + halfL - cr))
        cross.addQuadCurve(to: CGPoint(x: cx + halfA - cr, y: cy + halfL), controlPoint: CGPoint(x: cx + halfA, y: cy + halfL))
        cross.addLine(to: CGPoint(x: cx - halfA + cr, y: cy + halfL))
        cross.addQuadCurve(to: CGPoint(x: cx - halfA, y: cy + halfL - cr), controlPoint: CGPoint(x: cx - halfA, y: cy + halfL))
        cross.addLine(to: CGPoint(x: cx - halfA, y: cy + halfA))
        cross.addLine(to: CGPoint(x: cx - halfL + cr, y: cy + halfA))
        cross.addQuadCurve(to: CGPoint(x: cx - halfL, y: cy + halfA - cr), controlPoint: CGPoint(x: cx - halfL, y: cy + halfA))
        cross.addLine(to: CGPoint(x: cx - halfL, y: cy - halfA + cr))
        cross.addQuadCurve(to: CGPoint(x: cx - halfL + cr, y: cy - halfA), controlPoint: CGPoint(x: cx - halfL, y: cy - halfA))
        cross.addLine(to: CGPoint(x: cx - halfA, y: cy - halfA))
        cross.addLine(to: CGPoint(x: cx - halfA, y: cy - halfL + cr))
        cross.addQuadCurve(to: CGPoint(x: cx - halfA + cr, y: cy - halfL), controlPoint: CGPoint(x: cx - halfA, y: cy - halfL))
        cross.close()
        glass.setFill(); cross.fill()
        rim.setStroke(); cross.lineWidth = 1.4; cross.stroke()
        glassInner.setFill()
        ctx.fillEllipse(in: CGRect(x: cx - arm * 0.26, y: cy - arm * 0.26, width: arm * 0.52, height: arm * 0.52))
        drawChevron(ctx, "▲", cx, cy - arm * 0.96, arm, held.contains(.up))
        drawChevron(ctx, "▼", cx, cy + arm * 0.96, arm, held.contains(.down))
        drawChevron(ctx, "◀", cx - arm * 0.96, cy, arm, held.contains(.left))
        drawChevron(ctx, "▶", cx + arm * 0.96, cy, arm, held.contains(.right))
        drawLabel(ctx, "칸 이동", cx, cy + crossR + 12, 11, UIColor(red: 0xB8 / 255, green: 0xD4 / 255, blue: 0xF5 / 255, alpha: 0.6))

        // Mouse stick
        let sx = CGFloat(layout.stickCenter.x), sy = CGFloat(layout.stickCenter.y), sr = CGFloat(layout.stickBaseR)
        let stickActive = stickTouch != nil
        let gold = UIColor(red: 0xF7 / 255, green: 0xDB / 255, blue: 0x84 / 255, alpha: 1)
        ctx.setFillColor(UIColor(red: 0x0B / 255, green: 0x11 / 255, blue: 0x20 / 255, alpha: a / 2).cgColor)
        ctx.fillEllipse(in: CGRect(x: sx - sr, y: sy - sr, width: sr * 2, height: sr * 2))
        (stickActive ? gold : rimSub).setStroke()
        ctx.setLineWidth(stickActive ? 2 : 1.4)
        ctx.strokeEllipse(in: CGRect(x: sx - sr, y: sy - sr, width: sr * 2, height: sr * 2))
        ctx.setLineWidth(0.8)
        rimSub.withAlphaComponent(a / 3).setStroke()
        ctx.strokeEllipse(in: CGRect(x: sx - sr * 0.55, y: sy - sr * 0.55, width: sr * 1.1, height: sr * 1.1))
        let kx = sx + CGFloat(stickNorm.x) * sr * 0.62
        let ky = sy + CGFloat(stickNorm.y) * sr * 0.62
        let kr = CGFloat(layout.stickKnobR)
        (stickActive ? UIColor(red: 0x2E / 255, green: 0x60 / 255, blue: 0xAA / 255, alpha: 0.87) : glass).setFill()
        ctx.fillEllipse(in: CGRect(x: kx - kr, y: ky - kr, width: kr * 2, height: kr * 2))
        (stickActive ? gold : rim).setStroke()
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: CGRect(x: kx - kr, y: ky - kr, width: kr * 2, height: kr * 2))
        drawLabel(ctx, "마우스", sx, sy + sr + 12, 11, UIColor(red: 0xBF / 255, green: 0xD6 / 255, blue: 0xF5 / 255, alpha: 0.8))

        // ABXY diamond
        let rx = CGFloat(layout.abxyCenter.x), ry = CGFloat(layout.abxyCenter.y)
        let outer = CGFloat(layout.abxySpread + layout.abxyBtnR)
        ctx.setFillColor(UIColor(red: 0x09 / 255, green: 0x0D / 255, blue: 0x18 / 255, alpha: a / 3).cgColor)
        ctx.fillEllipse(in: CGRect(x: rx - outer * 1.02, y: ry - outer * 1.02, width: outer * 2.04, height: outer * 2.04))
        drawFace(ctx, .a, "A", "확인", UIColor(red: 0x3C / 255, green: 0xE0 / 255, blue: 0x88 / 255, alpha: 0.93), glass)
        drawFace(ctx, .b, "B", "우클릭", UIColor(red: 1, green: 0x5C / 255, blue: 0x6C / 255, alpha: 0.93), glass)
        drawFace(ctx, .x, "X", "유닛", UIColor(red: 0x58 / 255, green: 0xA6 / 255, blue: 1, alpha: 0.93), glass)
        drawFace(ctx, .y, "Y", "지도", UIColor(red: 1, green: 0xCB / 255, blue: 0x52 / 255, alpha: 0.93), glass)
        drawLabel(ctx, FaceLayout.name(runner.settings.virtualFace), rx, ry + outer + 12, 10,
                  UIColor(red: 0xA8 / 255, green: 0xBC / 255, blue: 0xDF / 255, alpha: 0.53))

        if customize { drawCustomizer(ctx) }
    }

    private func drawCustomizer(_ ctx: CGContext) {
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.4).cgColor)
        ctx.fill(bounds)
        for g in 0..<min(8, layout.groupRects.count) {
            let r = layout.groupRects[g]
            let box = CGRect(x: CGFloat(r.minX) - 4, y: CGFloat(r.minY) - 4,
                             width: CGFloat(r.w) + 8, height: CGFloat(r.h) + 8)
            let active = dragGroup == g
            (active ? UIColor(red: 1, green: 0xD8 / 255, blue: 0x6B / 255, alpha: 1)
                    : UIColor(red: 0x7A / 255, green: 0xC1 / 255, blue: 1, alpha: 0.8)).setStroke()
            let path = UIBezierPath(roundedRect: box, cornerRadius: 10)
            path.lineWidth = active ? 2.4 : 1.4
            path.stroke()
            let labelY = box.minY > toolbarRect.maxY + 16 ? box.minY - 10 : box.maxY + 14
            drawLabel(ctx, OrigPadLayout.groupNames[g], box.midX, labelY, 13, .white)
        }
        let bar = toolbarRect
        UIColor(red: 0x1A / 255, green: 0x22 / 255, blue: 0x33 / 255, alpha: 0.9).setFill()
        UIBezierPath(roundedRect: bar, cornerRadius: 14).fill()
        drawLabel(ctx, "패드·버튼을 드래그해 위치를 조절하세요", bar.midX, bar.minY + 24, 14, .white)
        drawTrigger(ctx, resetRect, "위치 초기화", held: false, accent: nil)
        drawTrigger(ctx, doneRect, "저장 · 완료", held: false,
                    accent: UIColor(red: 0xF7 / 255, green: 0xDB / 255, blue: 0x84 / 255, alpha: 1))
    }

    private func drawTrigger(_ ctx: CGContext, _ r: CGRect, _ label: String, held isHeld: Bool, accent: UIColor?,
                             fill: UIColor? = nil, rim: UIColor? = nil) {
        let a = CGFloat(max(70, min(235, Int(runner.settings.padOpacity * 255)))) / 255
        let bg = isHeld ? UIColor(red: 0x2E / 255, green: 0x49 / 255, blue: 0x7A / 255, alpha: 0.87)
                        : (fill ?? UIColor(red: 0x10 / 255, green: 0x15 / 255, blue: 0x21 / 255, alpha: a))
        let path = UIBezierPath(roundedRect: r, cornerRadius: r.height * 0.46)
        bg.setFill(); path.fill()
        (isHeld ? UIColor.white : (accent ?? rim ?? UIColor(red: 0x8B / 255, green: 0xA0 / 255, blue: 0xC4 / 255, alpha: a))).setStroke()
        path.lineWidth = isHeld || accent != nil ? 1.6 : 1.1
        path.stroke()
        drawLabel(ctx, label, r.midX, r.midY + 1, min(15, r.height * 0.42),
                  accent != nil && !isHeld ? UIColor(red: 1, green: 0xF4 / 255, blue: 0xBD / 255, alpha: 1) : .white)
    }

    private func drawFace(_ ctx: CGContext, _ btn: OrigPadButton, _ letter: String, _ role: String,
                          _ ring: UIColor, _ glass: UIColor) {
        guard let r = layout.rects[btn] else { return }
        let rect = CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.w), height: CGFloat(r.h))
        let isHeld = held.contains(btn)
        (isHeld ? ring.withAlphaComponent(0.8) : glass).setFill()
        ctx.fillEllipse(in: rect)
        (isHeld ? UIColor.white : ring).setStroke()
        ctx.setLineWidth(isHeld ? 2.4 : 1.8)
        ctx.strokeEllipse(in: rect.insetBy(dx: 1, dy: 1))
        drawLabel(ctx, letter, rect.midX, rect.midY - rect.height * 0.08, rect.height * 0.34, .white)
        drawLabel(ctx, role, rect.midX, rect.midY + rect.height * 0.24, rect.height * 0.17,
                  UIColor(red: 0xDC / 255, green: 0xE2 / 255, blue: 1, alpha: 0.87))
    }

    private func drawChevron(_ ctx: CGContext, _ glyph: String, _ x: CGFloat, _ y: CGFloat, _ arm: CGFloat, _ active: Bool) {
        if active {
            ctx.setFillColor(UIColor(red: 0xF7 / 255, green: 0xDB / 255, blue: 0x84 / 255, alpha: 0.4).cgColor)
            let r = arm * 0.44
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        drawLabel(ctx, glyph, x, y + 1, arm * 0.42,
                  active ? .white : UIColor(red: 0xD4 / 255, green: 0xE2 / 255, blue: 0xFA / 255, alpha: 0.85))
    }

    private func drawLabel(_ ctx: CGContext, _ text: String, _ cx: CGFloat, _ cy: CGFloat, _ size: CGFloat, _ color: UIColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.boldSystemFont(ofSize: max(9, size)),
            .foregroundColor: color,
        ]
        let s = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: cx - s.width / 2, y: cy - s.height / 2), withAttributes: attrs)
    }
}
