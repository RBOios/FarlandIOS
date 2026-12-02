// Port of com.ftport.core.ui.CustomUi (APK v1.0.75) — step 5b-1: skeleton + common widgets.
//
// CustomUi lives in the FarlandCore module (not in the app target) because it reads a lot of engine state that is
// module-internal, and so that it can be unit-tested against a recording UiCanvas.
//
// Split of the 5.8k-line Java class across files:
//   CustomUi.swift          fields, GameUi conformance, render() dispatcher, viewport / metrics, pointer + action input   (5b-1)
//   CustomUi+Widgets.swift  drawRpgWindow, modal frame, menu row, buttons, gauge, scroll footer, text helpers             (5b-1)
//   CustomUi+Scenes.swift   title menu, event dialogue, stage / turn / exp cards, story scroll, popups, banner,
//                           yes-no / notice / choice, stage select, BGM test                                              (5b-1)
//   (5b-2) battle HUD + action menu, town HUD            (5b-3) unit sheet, shop, settings, system menu, save/load, minimap, exp distribution, cheat menu
//
// Not ported on purpose: `renderLauncher` (the launcher is a SwiftUI screen, see App/GameHost.swift) and, for now,
// `renderVirtualGamepad` (`virtualPadImplemented` = false => pad metrics behave as "pad off"; iOS defaults to pad off anyway).
//
// Colors: Java ARGB ints -> `argb(Int32)`; sizes: `dp()` / `sp()` scale with the surface exactly like Java.

import Foundation

public final class CustomUi: GameUi {
    /// Flip to true when `renderVirtualGamepad` is ported (until then the pad never changes layout metrics).
    static let virtualPadImplemented = false

    enum Overlay {
        case none, systemMenu, unitSheet, minimap, saveLoad, shop, expDist, settings, cheatMenu, stageSelect, bgmPlayer, yesNo, townMenu
    }

    final class HitBox {
        let x: Float, y: Float, w: Float, h: Float
        let id: String
        let onClick: (() -> Void)?
        let onPress: (() -> Void)?
        let onRelease: (() -> Void)?
        var hapticCue: GameEngine.HapticCue = .confirm

        init(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ id: String, _ onClick: @escaping () -> Void) {
            self.x = x; self.y = y; self.w = w; self.h = h; self.id = id
            self.onClick = onClick; self.onPress = nil; self.onRelease = nil
        }

        init(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ id: String,
             press: @escaping () -> Void, release: @escaping () -> Void) {
            self.x = x; self.y = y; self.w = w; self.h = h; self.id = id
            self.onClick = nil; self.onPress = press; self.onRelease = release
        }

        func contains(_ px: Float, _ py: Float) -> Bool { px >= x && py >= y && px <= x + w && py <= y + h }
    }

    // MARK: state (names follow the Java fields)

    unowned let eng: GameEngine
    var hitBoxes: [HitBox] = []
    var overlay: Overlay = .none
    var focusIdx = 0
    var scrollOffset = 0
    var screenW = 1280
    var screenH = 720
    var surfaceH = 720
    var vpX = 0, vpY = 0, vpW = 0, vpH = 0

    var pointerDown = false
    var pointerDragged = false
    var pressedId: String? = nil
    var pressedHitBox: HitBox? = nil
    var dragStartX: Float = 0, dragStartY: Float = 0
    var lastPtrX: Float = 0, lastPtrY: Float = 0

    var titleIdx = 0
    var nextRowTextColor: Int32 = 0

    var yesNoTitle = ""
    var yesNoMessage = ""
    var yesLabel = "예 (A)"
    var noLabel: String? = "아니오 (B)"
    var yesAction: (() -> Void)? = nil
    var noAction: (() -> Void)? = nil
    var choiceCancel: (() -> Void)? = nil

    public init(_ engine: GameEngine) {
        self.eng = engine
    }

    // MARK: - GameUi: lifecycle

    public var isShopOverlayOpen: Bool { overlay == .shop }

    public func hasOverlay() -> Bool {
        overlay != .none || eng.state == .launcher || eng.state == .title || eng.eventVm.isWaitingForYesNo()
    }

    public func closeAllOverlays() {
        overlay = .none
        focusIdx = 0
        scrollOffset = 0
    }

    public func onEnterLauncher() { closeAllOverlays() }

    public func onEnterTitle() {
        closeAllOverlays()
        titleIdx = 0
    }

    // MARK: - GameUi: windows

    /// Menus that belong to 5b-2 / 5b-3 are not drawn yet: say so instead of silently doing nothing.
    func notYet(_ name: String) {
        eng.showBanner(name + " — UI 미구현 (5b 다음 단계)", 1500)
    }

    public func openSystemMenu() { notYet("시스템 메뉴") }
    public func openActionMenu(_ unit: Unit) { notYet("행동 메뉴") }
    public func openTownMenu() { notYet("마을 메뉴") }
    public func openMagicPicker(_ unit: Unit) { notYet("마법 선택") }
    public func openItemPicker() { notYet("아이템 선택") }
    public func openUnitSheetFor(_ unit: Unit) { notYet("유닛 정보") }
    public func openUnitSheet() { notYet("유닛 정보") }
    public func openShop(_ items: [Int]) { notYet("상점") }
    public func openSettings() { notYet("환경 설정") }
    public func openMinimap() { notYet("미니맵") }
    public func openExpDistribution(_ exp: Int) { notYet("경험치 분배") }
    public func toggleCheatMenu() { notYet("치트 메뉴") }

    func openSaveLoad(_ saveMode: Bool) { notYet(saveMode ? "저장" : "불러오기") }

    func openStageSelect() {
        overlay = .stageSelect
        focusIdx = 0
        scrollOffset = 0
    }

    func openBgmPlayer() {
        overlay = .bgmPlayer
        focusIdx = 0
        scrollOffset = 0
    }

    // MARK: - GameUi: confirmations

    private func originalEndTurnQuestion() -> String {
        eng.isFt2() ? "턴을 종료해도 좋습니까?" : "턴을 종료해도 됩니까？"
    }

    public func confirmEndTurn() {
        openYesNo("턴 종료", originalEndTurnQuestion(), { [unowned self] in self.eng.endPlayerTurn() },
                  { [unowned self] in self.closeAllOverlays() })
    }

    public func confirmCompletedPlayerTurn() {
        openYesNo("턴 종료", originalEndTurnQuestion(), { [unowned self] in self.eng.endPlayerTurn() },
                  { [unowned self] in self.closeAllOverlays() })
    }

    public func confirmMagicCast(_ onConfirm: @escaping () -> Void) {
        openYesNo("마법", eng.isFt2() ? "여기에서 마법을 겁니까?" : "여기에서 마법을 씁니까?", { [unowned self] in
            self.closeAllOverlays()
            onConfirm()
        }, { [unowned self] in self.closeAllOverlays() })
    }

    func openYesNo(_ title: String, _ message: String, _ yes: (() -> Void)?, _ no: (() -> Void)?) {
        yesNoTitle = title
        yesNoMessage = message
        yesAction = yes
        noAction = no
        yesLabel = "예 (A)"
        noLabel = "아니오 (B)"
        choiceCancel = nil
        focusIdx = 0
        overlay = .yesNo
    }

    public func showNotice(_ message: String) {
        let close: () -> Void = { [unowned self] in
            self.overlay = .none
            self.eng.playWav("click", false)
        }
        openYesNo("", message, close, nil)
        yesLabel = "확인"
        noLabel = nil
        choiceCancel = close
    }

    func openChoice(_ title: String, _ message: String, _ yesText: String, _ yes: (() -> Void)?,
                    _ noText: String, _ no: (() -> Void)?, _ cancel: (() -> Void)?) {
        openYesNo(title, message, yes, no)
        yesLabel = yesText
        noLabel = noText
        choiceCancel = cancel
    }

    // MARK: - metrics

    var padModeActive: Bool { Self.virtualPadImplemented && eng.isVirtualPadModeActive() }
    var isPortrait: Bool { screenW < surfaceH }

    func layoutScale() -> Float {
        isPortrait ? min(Float(screenW) / 540, Float(surfaceH) / 940)
                   : max(0.7, min(Float(screenW) / 1280, Float(surfaceH) / 720))
    }

    func dp(_ f: Float) -> Float { f * layoutScale() }
    func sp(_ f: Float) -> Float { max(0.7 * f, f * layoutScale() * eng.config.uiScale) }

    func fitTextSize(_ c: UiCanvas, _ s: String, _ size: Float, _ maxWidth: Float, _ bold: Bool) -> Float {
        size * min(1, max(1, maxWidth) / max(1, c.measureText(s, size, bold)))
    }

    var showsPadFocus: Bool { eng.physicalGamepadConnected || padModeActive }

    func padScale() -> Float {
        !isPortrait ? eng.config.padScale
                    : min(eng.config.padScale, min(Float(screenW) / dp(440), ((Float(surfaceH) / 2) - dp(156)) / dp(180)))
    }

    func padLeftCenter(_ f: Float) -> Float { max(dp(90) * f + dp(14), dp(122) * f) }
    func padRightInset(_ f: Float) -> Float { max(dp(95) * f + dp(14), dp(126) * f) }

    func padSafeContentWidth() -> Float {
        if !padModeActive || isPortrait { return Float(screenW) }
        let f = eng.config.padScale
        let w = Float(screenW) - (max(padLeftCenter(f) + dp(90) * f, padRightInset(f) + dp(98) * f) + dp(8)) * 2
        return w >= dp(420) ? w : Float(screenW)
    }

    func modalWidth(_ f: Float, _ margin: Float) -> Float {
        min(min(Float(screenW) - dp(margin), dp(f)), padSafeContentWidth())
    }

    func computeViewport() {
        let w = Float(screenW), h = Float(screenH)
        if isPortrait {
            var f = min(w / 640, h / 480)
            if eng.config.zoomMode != 0 {
                f = min(h / 480, f * (eng.config.zoomMode == 1 ? 1.5 : 1.25))
            }
            vpW = JavaMath.round(640 * f)
            vpH = JavaMath.round(f * 480)
        } else if eng.config.zoomMode == 1 {
            let f = max(w / 640, h / 480)
            vpW = Int(640 * f)
            vpH = Int(f * 480)
        } else if eng.config.zoomMode == 2 {
            let f = min(w / 640, h / 480) * 1.25
            vpW = Int(640 * f)
            vpH = Int(f * 480)
        } else if w / h > 1.3333334 {
            vpH = screenH
            vpW = Int(Float(vpH) * 1.3333334)
        } else {
            vpW = screenW
            vpH = Int(Float(vpW) / 1.3333334)
        }
        vpX = (screenW - vpW) / 2
        vpY = (screenH - vpH) / 2
    }

    // MARK: - render (Java CustomUi.render)

    public func render(_ canvas: UiCanvas, _ nowMs: Int64) {
        let w = max(1, canvas.width)
        let h = max(1, canvas.height)
        if w != screenW || h != surfaceH { cancelPointer() }
        screenW = w
        surfaceH = h
        screenH = surfaceH
        if padModeActive && isPortrait {
            screenH -= min(JavaMath.round(dp(180) * padScale() + dp(156)), surfaceH / 2)
        }
        canvas.setCrispPixels(eng.config.crispPixels)
        hitBoxes.removeAll()

        if eng.eventVm.isWaitingForYesNo() && overlay != .yesNo {
            let prompt = eng.eventVm.yesNoPrompt.isEmpty ? "진행하시겠습니까?" : eng.eventVm.yesNoPrompt
            openYesNo("선택", prompt, { [unowned self] in
                self.closeAllOverlays()
                self.eng.eventVm.onYesNoAnswer(true)
            }, { [unowned self] in
                self.closeAllOverlays()
                self.eng.eventVm.onYesNoAnswer(false)
            })
        }

        canvas.fillRect(0, 0, Float(screenW), Float(surfaceH), argb(-16315628))
        if eng.state == .launcher { return }          // SwiftUI launcher draws itself
        if eng.state == .storyScroll {
            renderStoryScroll(canvas)
            return
        }

        computeViewport()
        canvas.drawFramebuffer(eng.renderer.fb, SoftwareRenderer.fbW, SoftwareRenderer.fbH, vpX, vpY, vpW, vpH)
        if eng.isInBattleState() { renderFloatingPopups(canvas, nowMs) }
        if eng.isStageCardVisible(nowMs) { renderStageCard(canvas) }
        if eng.isFt2TurnCardVisible(nowMs) { renderFt2TurnCard(canvas) }
        if eng.isExpWindowVisible(nowMs) { renderExpWindow(canvas, nowMs) }

        if eng.state == .title {
            if overlay == .none { renderTitleMenu(canvas) }
        } else if eng.state == .event {
            renderEventDialogue(canvas)
        }
        // 5b-2: .town -> renderTownHud; battle states -> renderBattleHud / renderOriginalUnitWindow / renderBattleSubUi

        if overlay != .none { hitBoxes.removeAll() }
        switch overlay {
        case .stageSelect: renderStageSelect(canvas)
        case .bgmPlayer: renderBgmPlayer(canvas)
        case .yesNo: renderYesNo(canvas)
        default: break                                  // 5b-3: system menu, unit sheet, minimap, save/load, shop, exp, settings, cheat, town menu
        }

        renderBanner(canvas, nowMs)
    }

    // MARK: - pointer (Java onPointerDown / Move / Up)

    public func onPointerDown(_ x: Float, _ y: Float) {
        pointerDown = true
        pointerDragged = false
        lastPtrX = x; dragStartX = x
        lastPtrY = y; dragStartY = y
        pressedId = nil
        pressedHitBox = nil
        for box in hitBoxes.reversed() where box.contains(x, y) {
            pressedId = box.id
            if box.onPress != nil || box.onRelease != nil {
                pressedHitBox = box
                box.onPress?()
            }
            break
        }
        // 5b-3: draggingShopList (shop list drag-scroll)
    }

    public func onPointerMove(_ x: Float, _ y: Float, _ dragging: Bool) {
        if dragging && pointerDown {
            let dx = x - lastPtrX
            let dy = y - lastPtrY
            // 5b-3: shop list drag branch goes here
            if pressedId == nil && hypot(x - dragStartX, y - dragStartY) > dp(12) {
                pointerDragged = true
                if eng.isWorldTouchAllowed() && overlay == .none && eng.isInBattleState() && vpW > 0 && vpH > 0 {
                    eng.panCameraBy((-dx * 640) / Float(vpW), (-dy * 480) / Float(vpH))
                }
            }
        } else if !dragging && eng.isWorldTouchAllowed() && overlay == .none && vpW > 0 && vpH > 0 {
            let wx = Int(((x - Float(vpX)) * 640) / Float(vpW))
            let wy = Int(((y - Float(vpY)) * 480) / Float(vpH))
            if wx >= 0 && wx < 640 && wy >= 0 && wy < 480 { eng.onWorldHover(wx, wy) }
        }
        lastPtrX = x
        lastPtrY = y
    }

    public func onPointerUp(_ x: Float, _ y: Float) {
        guard pointerDown else { return }
        lastPtrX = x
        lastPtrY = y
        let dragged = pointerDragged
        let hadPressedId = pressedId != nil
        let held = pressedHitBox
        cancelPointer()
        if held != nil || dragged { return }
        for box in hitBoxes.reversed() where box.contains(x, y) {
            if let click = box.onClick {
                click()
                if !box.id.hasPrefix("v_") { eng.playHaptic(box.hapticCue) }
            }
            return
        }
        if !hadPressedId && overlay == .none && (eng.state == .event || eng.state == .storyScroll) {
            eng.onActionDown(.confirm)
            return
        }
        if !hadPressedId && eng.isWorldTouchAllowed() && overlay == .none && eng.state != .launcher
            && eng.state != .title && vpW > 0 && vpH > 0 {
            let wx = Int(((x - Float(vpX)) * 640) / Float(vpW))
            let wy = Int(((y - Float(vpY)) * 480) / Float(vpH))
            if wx >= 0 && wx < 640 && wy >= 0 && wy < 480 { eng.onWorldTap(wx, wy) }
        }
    }

    public func cancelPointer() {
        let held = pressedHitBox
        pointerDown = false
        pointerDragged = false
        pressedId = nil
        pressedHitBox = nil
        held?.onRelease?()
    }

    public func onRightClick(_ x: Float, _ y: Float) {
        if overlay == .none {
            if eng.state == .battlePlayer {
                eng.cancelBattleSub()
            } else if eng.state == .town {
                openSystemMenu()
            }
            return
        }
        _ = onActionDown(.cancel)
    }

    // MARK: - actions (Java onActionDown / handleMenuAction, 5b-1 subset: title, yes/no, stage select, BGM test)

    private static func isNavigationAction(_ a: InputAction) -> Bool {
        switch a {
        case .up, .down, .left, .right, .minimap, .prevUnit, .nextUnit: return true
        default: return false
        }
    }

    func menuSelection() -> Int {
        switch overlay {
        case .none:
            return eng.state == .title ? titleIdx : 0     // 5b-2 adds battle sub-menus here
        default:
            return focusIdx
        }
    }

    private func isMenuConfirmation(_ a: InputAction) -> Bool {
        if a == .cancel { return overlay == .expDist || overlay == .yesNo }
        if a == .menu { return overlay == .townMenu }
        if eng.state == .launcher { return false }
        if a != .confirm { return false }
        switch overlay {
        case .stageSelect: return overlayItemCount() > 0
        case .none: return eng.state == .title
        default: return true
        }
    }

    public func onActionDown(_ action: InputAction) -> Bool {
        let before = menuSelection()
        let confirmation = isMenuConfirmation(action)
        let handled = handleMenuAction(action)
        if handled {
            if confirmation {
                eng.playHaptic(.confirm)
            } else if before != menuSelection() && Self.isNavigationAction(action) {
                eng.playHaptic(.navigate)
            }
        }
        return handled
    }

    private func handleMenuAction(_ a: InputAction) -> Bool {
        if eng.state == .launcher { return true }        // launcher input is SwiftUI; swallow pad actions like Java
        if overlay != .none {
            if a == .cancel || (overlay == .systemMenu && a == .menu) || (overlay == .minimap && a == .minimap)
                || (overlay == .settings && a == .settings) || (overlay == .cheatMenu && a == .cheatMenu) {
                if overlay == .yesNo, let cancel = choiceCancel {
                    cancel()
                } else if overlay == .yesNo, let no = noAction {
                    no()
                } else {
                    closeAllOverlays()
                }
                return true
            }
            if overlay == .yesNo {
                if (a == .left || a == .right) && noLabel != nil {
                    focusIdx = 1 - focusIdx
                } else if a == .confirm {
                    if focusIdx == 0, let yes = yesAction { yes() }
                    else if focusIdx == 1, let no = noAction { no() }
                }
                return true
            }
            let count = overlayItemCount()
            if a == .up && count > 0 {
                focusIdx = ((focusIdx - 1) + count) % count
            } else if a == .down && count > 0 {
                focusIdx = (focusIdx + 1) % count
            } else if a == .confirm {
                executeFocusedOverlayItem()
            }
            return true
        }
        if eng.state == .title {
            if a == .up {
                titleIdx = (titleIdx + 5) % 6
            } else if a == .down {
                titleIdx = (titleIdx + 1) % 6
            } else if a == .confirm {
                executeTitleMenu(titleIdx)
            }
            return true
        }
        return false                                      // 5b-2: battle action menu / magic / item pick
    }

    func stageSelectEntries() -> [Int] {
        var list: [Int] = []
        if eng.isFt2() { list.append(0) }
        if let d = eng.data { list.append(contentsOf: d.availableStages) }
        return list
    }

    func bgmTrackCount() -> Int { eng.isFt2() ? 25 : 26 }

    func overlayItemCount() -> Int {
        switch overlay {
        case .stageSelect: return stageSelectEntries().count
        case .bgmPlayer: return bgmTrackCount()
        case .systemMenu: return 12
        case .saveLoad: return 32
        case .settings: return 25
        case .cheatMenu: return 10
        default: return 0
        }
    }

    private func executeFocusedOverlayItem() {
        switch overlay {
        case .stageSelect:
            let list = stageSelectEntries()
            if focusIdx >= 0 && focusIdx < list.count { eng.warpToStage(list[focusIdx]) }
        case .bgmPlayer:
            eng.playBgm(focusIdx)
        default:
            break                                         // 5b-3 overlays
        }
    }
}
