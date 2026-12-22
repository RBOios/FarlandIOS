// The part of Java `CustomUi` that `GameEngine` talks to.
//
// Java's GameEngine owned a concrete `CustomUi` (`new CustomUi(this)` in the constructor). The Swift port keeps the engine
// independent of the 5.3k-line UI: `GameEngine.ui` is assigned by the app after both objects exist
// (`engine.ui = CustomUi(engine)`), and CustomUi (step 5) must conform to this protocol. Member names are the Java names.
//
// `CustomUi.overlay == Overlay.SHOP` (a public field read by GameEngine.onActionDown) is exposed as `isShopOverlayOpen`.

import Foundation

public protocol GameUi: AnyObject {
    // overlay / screen lifecycle
    func closeAllOverlays()
    func hasOverlay() -> Bool
    var isShopOverlayOpen: Bool { get }
    /// True while no overlay window is open (`CustomUi.overlay == .none`); GameEngine.onAction* reads it.
    var isNoOverlay: Bool { get }
    func onEnterTitle()
    func onEnterLauncher()

    // menus and windows
    func openSystemMenu()
    func openActionMenu(_ unit: Unit)
    func openTownMenu()
    func openMagicPicker(_ unit: Unit)
    func openItemPicker()
    func toggleCheatMenu()
    func openUnitSheetFor(_ unit: Unit)
    func openUnitSheet()
    func openShop(_ items: [Int])
    func openSettings()
    /// Quick save / load keys ask first when `confirmSaveLoad` is on (Android v1.0.23).
    func requestQuickSave()
    func requestQuickLoad()
    func openMinimap()
    func openExpDistribution(_ exp: Int)

    // confirmations (the closure is Java's Runnable)
    func confirmMagicCast(_ onConfirm: @escaping () -> Void)
    func confirmEndTurn()
    func confirmCompletedPlayerTurn()
    /// Android v1.0.48: EXP window acknowledgement before the end-turn question.
    func openExpAck()
    var isExpAckOpen: Bool { get }
    /// Android v1.0.48: level notice / EXP distribution / its leftover confirmation own the input
    /// (global shortcuts must not interrupt the guild EXP flow).
    var isExpFlowOverlayOpen: Bool { get }

    // drawing and input
    func render(_ canvas: UiCanvas, _ nowMs: Int64)
    func onPointerDown(_ x: Float, _ y: Float)
    func onPointerMove(_ x: Float, _ y: Float, _ dragging: Bool)
    func onPointerUp(_ x: Float, _ y: Float)
    func onRightClick(_ x: Float, _ y: Float)
    /// Java `CustomUi.cancelPointer()`: abandon an in-flight touch (surface resize, insets change, app backgrounded).
    func cancelPointer()
    /// v1.0.75: show a modal notice. Java `GameUi.showNotice(String)`.
    func showNotice(_ message: String)
    /// Returns true when the UI consumed the action.
    func onActionDown(_ action: InputAction) -> Bool
}

public extension GameUi {
    /// Default so existing conformers keep compiling.
    var isNoOverlay: Bool { !hasOverlay() }
    /// Default so existing conformers (tests) keep compiling.
    func cancelPointer() {}
    /// v1.0.75: modal notice (e.g. after the ending credits). Default no-op.
    func showNotice(_ message: String) {}
    public func openExpAck() {}
    public var isExpAckOpen: Bool { false }
    public var isExpFlowOverlayOpen: Bool { false }
}

extension GameUi {
    /// Defaults so test/stub UIs need not implement the save/load confirmation (Android v1.0.23).
    public func requestQuickSave() {}
    public func requestQuickLoad() {}
}
