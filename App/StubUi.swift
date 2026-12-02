// TEMPORARY GameUi for step 5a. The real one (Java `CustomUi`, 5.8k lines) arrives in step 5b and replaces this file.
//
// What it does (the parts of CustomUi.render / computeViewport / onPointer* that the engine needs to be visible and tappable):
//   * draws `engine.renderer.fb` (640x480) into the canvas with the same viewport maths as CustomUi.computeViewport
//   * draws the banner text on top
//   * pointer: tap on EVENT / STORY_SCROLL -> CONFIRM; tap on TITLE -> start a new game; tap in the field -> onWorldTap;
//              hover / drag -> onWorldHover / panCameraBy (battle states), thresholds as in CustomUi (drag > 12 dp)
// Menus, dialogue windows, shop, unit sheet, settings: not drawn yet (the engine calls are no-ops that show a banner).

import Foundation
import FarlandCore

final class StubUi: GameUi {
    private unowned let eng: GameEngine
    private var vpX = 0, vpY = 0, vpW = 0, vpH = 0
    private var screenW = 0, screenH = 0

    private var pointerDown = false
    private var dragged = false
    private var startX: Float = 0, startY: Float = 0
    private var lastX: Float = 0, lastY: Float = 0

    init(_ eng: GameEngine) { self.eng = eng }

    // MARK: overlays / lifecycle
    func closeAllOverlays() {}
    func hasOverlay() -> Bool { false }
    var isShopOverlayOpen: Bool { false }
    func onEnterTitle() {}
    func onEnterLauncher() {}

    // MARK: menus (not implemented until 5b)
    private func todo(_ name: String) { eng.showBanner(name + " — UI 미구현 (5b 예정)", 1200) }
    func openSystemMenu() { todo("시스템 메뉴") }
    func openActionMenu(_ unit: FarlandCore.Unit) { todo("행동 메뉴") }
    func openTownMenu() { todo("마을 메뉴") }
    func openMagicPicker(_ unit: FarlandCore.Unit) { todo("마법 선택") }
    func openItemPicker() { todo("아이템 선택") }
    func toggleCheatMenu() { todo("치트 메뉴") }
    func openUnitSheetFor(_ unit: FarlandCore.Unit) { todo("유닛 정보") }
    func openUnitSheet() { todo("유닛 정보") }
    func openShop(_ items: [Int]) { todo("상점") }
    func openSettings() { todo("설정") }
    func openMinimap() { todo("미니맵") }
    func openExpDistribution(_ exp: Int) { todo("경험치 분배") }
    func confirmMagicCast(_ onConfirm: @escaping () -> Void) { onConfirm() }
    func confirmEndTurn() { todo("턴 종료 확인") }
    func confirmCompletedPlayerTurn() { todo("턴 종료 확인") }

    // MARK: drawing (CustomUi.render, launcher/story/event/HUD parts omitted)
    func render(_ canvas: UiCanvas, _ nowMs: Int64) {
        screenW = canvas.width
        screenH = canvas.height
        canvas.fillRect(0, 0, Float(screenW), Float(screenH), UInt32(bitPattern: -16315628))
        if eng.state == .launcher || eng.state == .storyScroll { return }
        computeViewport()
        canvas.setCrispPixels(eng.config.crispPixels)
        canvas.drawFramebuffer(eng.renderer.fb, SoftwareRenderer.fbW, SoftwareRenderer.fbH, vpX, vpY, vpW, vpH)
        if let text = eng.banner.text, !text.isEmpty, nowMs < eng.banner.endMs {
            let size = max(14, Float(screenH) * 0.045)
            canvas.drawText(text, Float(screenW) / 2, Float(vpY) + size * 1.6, size, UiColor.gold, true, 1)
        }
    }

    /// Java `CustomUi.computeViewport` (landscape and portrait branches).
    private func computeViewport() {
        let w = Float(screenW), h = Float(screenH)
        let zoom = eng.config.zoomMode
        if screenW < screenH {
            var f = min(w / 640, h / 480)
            if zoom != 0 { f = min(h / 480, f * (zoom == 1 ? 1.5 : 1.25)) }
            vpW = Int((Double(640 * f) + 0.5).rounded(.down))
            vpH = Int((Double(f * 480) + 0.5).rounded(.down))
        } else if zoom == 1 {
            let f = max(w / 640, h / 480)
            vpW = Int(640 * f); vpH = Int(f * 480)
        } else if zoom == 2 {
            let f = min(w / 640, h / 480) * 1.25
            vpW = Int(640 * f); vpH = Int(f * 480)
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

    // MARK: pointer (CustomUi.onPointerDown/Move/Up, hit boxes omitted)
    private func dragThreshold() -> Float { max(12, Float(min(screenW, screenH)) * 0.012) }

    private func toWorld(_ x: Float, _ y: Float) -> (Int, Int)? {
        guard vpW > 0, vpH > 0 else { return nil }
        let wx = Int((x - Float(vpX)) * 640 / Float(vpW))
        let wy = Int((y - Float(vpY)) * 480 / Float(vpH))
        return (wx >= 0 && wx < 640 && wy >= 0 && wy < 480) ? (wx, wy) : nil
    }

    func onPointerDown(_ x: Float, _ y: Float) {
        pointerDown = true
        dragged = false
        startX = x; startY = y; lastX = x; lastY = y
    }

    func onPointerMove(_ x: Float, _ y: Float, _ dragging: Bool) {
        if pointerDown {
            if !dragged && hypot(x - startX, y - startY) > dragThreshold() { dragged = true }
            if dragged && eng.isWorldTouchAllowed() && eng.isInBattleState() && vpW > 0 && vpH > 0 {
                eng.panCameraBy(-(x - lastX) * 640 / Float(vpW), -(y - lastY) * 480 / Float(vpH))
            }
        } else if eng.isWorldTouchAllowed(), let (wx, wy) = toWorld(x, y) {
            eng.onWorldHover(wx, wy)
        }
        lastX = x; lastY = y
    }

    func onPointerUp(_ x: Float, _ y: Float) {
        guard pointerDown else { return }
        let wasDrag = dragged
        cancelPointer()
        if wasDrag { return }
        switch eng.state {
        case .launcher:
            return
        case .title:
            eng.startNewGame()
        case .event, .storyScroll:
            eng.onActionDown(.confirm)
        default:
            if eng.isWorldTouchAllowed(), let (wx, wy) = toWorld(x, y) { eng.onWorldTap(wx, wy) }
        }
    }

    func onRightClick(_ x: Float, _ y: Float) {}

    func cancelPointer() {
        pointerDown = false
        dragged = false
    }

    func onActionDown(_ action: InputAction) -> Bool { false }
}
