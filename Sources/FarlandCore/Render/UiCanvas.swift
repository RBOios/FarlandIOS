// Port of com.ftport.core.render.UiCanvas
// Java ARGB colors are Int32 constants; Swift keeps them as UInt32 bit patterns.

import Foundation

@inline(__always) func argb(_ v: Int32) -> UInt32 { UInt32(bitPattern: v) }

public enum UiColor {
    public static let accent = argb(-11820043)
    public static let bgDark = argb(-300935644)
    public static let border = argb(-866488418)
    public static let danger = argb(-2536886)
    public static let gold = argb(-1719958)
    public static let goldDim = argb(-1433636040)
    public static let hpGreen = argb(-12987526)
    public static let hpRed = argb(-1353897)
    public static let hpYellow = argb(-865972)
    public static let mpBlue = argb(-11753729)
    public static let panel = argb(-350937808)
    public static let panelAlt = argb(-535025856)
    public static let panelHeader = argb(-182572216)
    public static let select = argb(-869774466)
    public static let success = argb(-13125518)
    public static let text = argb(-723205)
    public static let textDim = argb(-5851956)
}

/// textAlign values used by drawText: 0 = left, 1 = center, 2 = right (see GameSurfaceView.drawText).
public protocol UiCanvas: AnyObject {
    var width: Int { get }
    var height: Int { get }

    func drawBitmap(_ pixels: [UInt32], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int)
    func drawFramebuffer(_ pixels: [UInt32], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int)
    func drawLine(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, _ strokeWidth: Float, _ color: UInt32)
    func drawText(_ text: String, _ x: Float, _ y: Float, _ size: Float, _ color: UInt32, _ bold: Bool, _ align: Int)
    func fillCircle(_ cx: Float, _ cy: Float, _ r: Float, _ color: UInt32)
    func fillGradientRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ top: UInt32, _ bottom: UInt32)
    func fillRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: UInt32)
    func fillRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ color: UInt32)
    func measureText(_ text: String, _ size: Float, _ bold: Bool) -> Float
    func setCrispPixels(_ crisp: Bool)
    func strokeCircle(_ cx: Float, _ cy: Float, _ r: Float, _ strokeWidth: Float, _ color: UInt32)
    func strokeRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ strokeWidth: Float, _ color: UInt32)
}
