// Physical controllers and hardware keyboards (Java: RemasterActivity.dispatchKeyEvent / dispatchGenericMotionEvent /
// refreshPhysicalGamepadState / mapAndroidKey).
//
//  * MFi / Xbox / PlayStation / Switch Pro controllers via GameController: buttons, d-pad, shoulders, triggers
//    (L2 = 화면비, R2 = 배속, both press/release like the Java), sticks -> engine.onAnalogSticks (dead zone 0.18, Y flipped
//    because Android's AXIS_Y grows downwards and GameController's grows upwards).
//  * While at least one extended gamepad is connected, `engine.setPhysicalGamepadConnected(true)` hides the on-screen pad and
//    lets taps reach the field again (isVirtualPadModeActive / isWorldTouchAllowed).
//  * Hardware keyboard via GCKeyboard with the same key table as mapAndroidKey. GCKeyboard does not auto-repeat, so held
//    direction keys are repeated by `tick()` (Android delivers repeat events for directional keys only).
// All handlers run on the main queue (GameController's default), the same thread as the display link.

import Foundation
import GameController
import FarlandCore

final class GamepadInput {
    private weak var engine: GameEngine?
    private var observers: [NSObjectProtocol] = []
    private var lx: Float = 0, ly: Float = 0, rx: Float = 0, ry: Float = 0
    private var heldKeys: [GCKeyCode: (action: InputAction, next: TimeInterval)] = [:]
    /// Android v1.0.39: face position -> action chosen at press time, so a remap mid-press still releases the same action.
    private var heldFace: [Int: InputAction] = [:]

    private static let repeatDelay: TimeInterval = 0.35
    private static let repeatInterval: TimeInterval = 0.08

    init(engine: GameEngine) {
        self.engine = engine
        let nc = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshControllers() })
        }
        observers.append(nc.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in self?.attachKeyboard() })
        observers.append(nc.addObserver(forName: .GCKeyboardDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            // Android v1.0.40: last-device disconnect resets held direction/trigger state.
            self?.heldKeys.removeAll()
            self?.engine?.clearHeldInputs()
        })
        refreshControllers()
        attachKeyboard()
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    /// Called every frame by GameUIView (key repeat for held direction keys).
    func tick(_ now: TimeInterval) {
        guard let engine = engine, !heldKeys.isEmpty else { return }
        for (code, held) in heldKeys where now >= held.next {
            engine.onActionDown(held.action)
            heldKeys[code] = (held.action, now + Self.repeatInterval)
        }
    }

    /// App went to the background: release everything (Java: clearHeldInputs on pause).
    func releaseAll() {
        heldKeys.removeAll()
        heldFace.removeAll()
        lx = 0; ly = 0; rx = 0; ry = 0
        engine?.onAnalogSticks(0, 0, 0, 0)
    }

    // MARK: controllers

    private func refreshControllers() {
        let pads = GCController.controllers().compactMap { $0.extendedGamepad }
        engine?.setPhysicalGamepadConnected(!pads.isEmpty)
        if pads.isEmpty {
            // Last physical pad gone (Java RemasterActivity: prevHat/prevL2/prevR2 reset
            // + clearHeldInputs). heldFace is the iOS prev-trigger state.
            heldFace.removeAll()
            lx = 0; ly = 0; rx = 0; ry = 0
            engine?.onAnalogSticks(0, 0, 0, 0)
            engine?.clearHeldInputs()
        }
        for pad in pads { attach(pad) }
    }

    private func bind(_ button: GCControllerButtonInput?, _ action: InputAction) {
        button?.pressedChangedHandler = { [weak self] _, _, pressed in
            guard let engine = self?.engine else { return }
            if pressed { engine.onActionDown(action) } else { engine.onActionUp(action) }
        }
    }

    /// GameController normalizes by position (A below, B right, X left, Y above), matching
    /// Android's reported-key positions; `physicalFace` decides which function each position runs.
    private func bindFace(_ button: GCControllerButtonInput?, position: Int) {
        button?.pressedChangedHandler = { [weak self] _, _, pressed in
            guard let self = self, let engine = self.engine else { return }
            if pressed {
                let action: InputAction
                switch FaceLayout.action(at: position, in: engine.config.physicalFace()) {
                case "B": action = .cancel
                case "X": action = .unitList
                case "Y": action = .minimap
                default: action = .confirm
                }
                self.heldFace[position] = action
                engine.onActionDown(action)
            } else if let action = self.heldFace.removeValue(forKey: position) {
                engine.onActionUp(action)
            }
        }
    }

    private func attach(_ pad: GCExtendedGamepad) {
        bindFace(pad.buttonA, position: 0)
        bindFace(pad.buttonB, position: 1)
        bindFace(pad.buttonX, position: 2)
        bindFace(pad.buttonY, position: 3)
        bind(pad.leftShoulder, .prevUnit)
        bind(pad.rightShoulder, .nextUnit)
        bind(pad.leftTrigger, .zoomToggle)
        bind(pad.rightTrigger, .speedCycle)
        bind(pad.buttonMenu, .menu)
        bind(pad.buttonOptions, .cheatMenu)
        bind(pad.dpad.up, .up)
        bind(pad.dpad.down, .down)
        bind(pad.dpad.left, .left)
        bind(pad.dpad.right, .right)
        pad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            self?.lx = Self.deadzone(x)
            self?.ly = Self.deadzone(-y)
            self?.pushSticks()
        }
        pad.rightThumbstick.valueChangedHandler = { [weak self] _, x, y in
            self?.rx = Self.deadzone(x)
            self?.ry = Self.deadzone(-y)
            self?.pushSticks()
        }
    }

    private func pushSticks() { engine?.onAnalogSticks(lx, ly, rx, ry) }
    private static func deadzone(_ v: Float) -> Float { abs(v) < 0.18 ? 0 : v }

    // MARK: keyboard

    private func attachKeyboard() {
        guard let input = GCKeyboard.coalesced?.keyboardInput else { return }
        input.keyChangedHandler = { [weak self] _, _, code, pressed in self?.key(code, pressed) }
    }

    private func key(_ code: GCKeyCode, _ pressed: Bool) {
        guard let engine = engine, let action = Self.map(code) else { return }
        if pressed {
            if heldKeys[code] != nil { return }
            engine.onActionDown(action)
            if Self.isDirectional(action) {
                heldKeys[code] = (action, ProcessInfo.processInfo.systemUptime + Self.repeatDelay)
            }
        } else {
            heldKeys[code] = nil
            engine.onActionUp(action)
        }
    }

    private static func isDirectional(_ a: InputAction) -> Bool { a == .up || a == .down || a == .left || a == .right }

    /// RemasterActivity.mapAndroidKey (keyboard part).
    static func map(_ code: GCKeyCode) -> InputAction? {
        switch code {
        case .upArrow, .keyW: return .up
        case .downArrow, .keyS: return .down
        case .leftArrow, .keyA: return .left
        case .rightArrow, .keyD: return .right
        case .returnOrEnter, .keyZ, .spacebar: return .confirm
        case .escape, .keyX, .deleteOrBackspace: return .cancel
        case .keyU, .F2: return .unitList
        case .keyM, .F3: return .minimap
        case .keyQ, .pageUp: return .prevUnit
        case .keyE, .pageDown: return .nextUnit
        case .keyV: return .zoomToggle
        case .keyR: return .speedCycle
        case .leftShift, .rightShift: return .fastForward
        case .tab: return .menu
        case .keyC, .F12: return .cheatMenu
        case .F5: return .quickSave
        case .F1: return .quickLoad
        case .F10: return .endTurn
        case .F11: return .settings
        default: return nil
        }
    }
}
