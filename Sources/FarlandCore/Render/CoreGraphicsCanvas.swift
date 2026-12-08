// iOS/macOS implementation of UiCanvas on top of CGContext + CoreText.
// Port target: GameSurfaceView's inner canvas (Paint/Canvas calls). Not compiled on Linux.

#if canImport(CoreGraphics) && canImport(CoreText)
import Foundation
import CoreGraphics
import CoreText

public enum PixelImage {
    /// Opaque framebuffer (alpha ignored), ARGB UInt32 -> CGImage. Little-endian 0xAARRGGBB == BGRA bytes.
    public static func opaque(_ pixels: [UInt32], _ w: Int, _ h: Int) -> CGImage? {
        guard w > 0, h > 0, pixels.count >= w * h else { return nil }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Straight-alpha ARGB -> premultiplied CGImage (Android Bitmap.createBitmap(int[]) semantics).
    public static func withAlpha(_ pixels: [UInt32], _ w: Int, _ h: Int) -> CGImage? {
        guard w > 0, h > 0, pixels.count >= w * h else { return nil }
        var out = pixels
        for i in 0..<(w * h) {
            let p = out[i]
            let a = p >> 24
            if a == 255 { continue }
            let r = ((p >> 16) & 255) * a / 255
            let g = ((p >> 8) & 255) * a / 255
            let b = (p & 255) * a / 255
            out[i] = (a << 24) | (r << 16) | (g << 8) | b
        }
        let data = out.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

public final class CoreGraphicsCanvas: UiCanvas {
    private let ctx: CGContext
    public let width: Int
    public let height: Int
    private var crisp = false

    /// `context` must already be in a top-left-origin coordinate system (see GameView: translate + scale(1, -1)).
    public init(context: CGContext, width: Int, height: Int) {
        self.ctx = context; self.width = width; self.height = height
    }

    private static func cg(_ c: UInt32) -> CGColor {
        CGColor(red: CGFloat((c >> 16) & 255) / 255, green: CGFloat((c >> 8) & 255) / 255,
                blue: CGFloat(c & 255) / 255, alpha: CGFloat(c >> 24) / 255)
    }

    public func setCrispPixels(_ crisp: Bool) { self.crisp = crisp }

    private func draw(_ image: CGImage?, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int) {
        guard let image = image else { return }
        ctx.saveGState()
        ctx.interpolationQuality = crisp ? .none : .medium
        // The context is y-down; CGContext.draw expects y-up, so flip locally around the destination rect.
        ctx.translateBy(x: CGFloat(dx), y: CGFloat(dy + dh))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: dw, height: dh))
        ctx.restoreGState()
    }

    public func drawFramebuffer(_ p: [UInt32], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int) {
        draw(PixelImage.opaque(p, w, h), dx, dy, dw, dh)
    }

    public func drawBitmap(_ p: [UInt32], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int) {
        draw(PixelImage.withAlpha(p, w, h), dx, dy, dw, dh)
    }

    public func fillRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ c: UInt32) {
        ctx.setFillColor(Self.cg(c))
        ctx.fill(CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(w), height: CGFloat(h)))
    }

    private func roundPath(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float) -> CGPath {
        let rect = CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(w), height: CGFloat(h))
        let rr = CGFloat(min(r, min(w, h) / 2))
        return CGPath(roundedRect: rect, cornerWidth: rr, cornerHeight: rr, transform: nil)
    }

    public func fillRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ c: UInt32) {
        ctx.addPath(roundPath(x, y, w, h, r))
        ctx.setFillColor(Self.cg(c))
        ctx.fillPath()
    }

    public func strokeRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ sw: Float, _ c: UInt32) {
        ctx.addPath(roundPath(x, y, w, h, r))
        ctx.setStrokeColor(Self.cg(c))
        ctx.setLineWidth(CGFloat(sw))
        ctx.strokePath()
    }

    public func fillGradientRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ top: UInt32, _ bottom: UInt32) {
        ctx.saveGState()
        ctx.addPath(roundPath(x, y, w, h, r))
        ctx.clip()
        let colors = [Self.cg(top), Self.cg(bottom)] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: CGFloat(y)), end: CGPoint(x: 0, y: CGFloat(y + h)), options: [])
        }
        ctx.restoreGState()
    }

    public func fillCircle(_ cx: Float, _ cy: Float, _ r: Float, _ c: UInt32) {
        ctx.setFillColor(Self.cg(c))
        ctx.fillEllipse(in: CGRect(x: CGFloat(cx - r), y: CGFloat(cy - r), width: CGFloat(r * 2), height: CGFloat(r * 2)))
    }

    public func strokeCircle(_ cx: Float, _ cy: Float, _ r: Float, _ sw: Float, _ c: UInt32) {
        ctx.setStrokeColor(Self.cg(c))
        ctx.setLineWidth(CGFloat(sw))
        ctx.strokeEllipse(in: CGRect(x: CGFloat(cx - r), y: CGFloat(cy - r), width: CGFloat(r * 2), height: CGFloat(r * 2)))
    }

    public func drawLine(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, _ sw: Float, _ c: UInt32) {
        ctx.setStrokeColor(Self.cg(c))
        ctx.setLineWidth(CGFloat(sw))
        ctx.move(to: CGPoint(x: CGFloat(x1), y: CGFloat(y1)))
        ctx.addLine(to: CGPoint(x: CGFloat(x2), y: CGFloat(y2)))
        ctx.strokePath()
    }

    // MARK: Text (GameSurfaceView.drawText: words drawn one by one, size >= 10, soft shadow for opaque colours)

    private func font(_ size: Float, _ bold: Bool) -> CTFont {
        let s = CGFloat(max(10, size))
        // Android v1.0.13: bold requests are only honoured when the "굵게" option is on.
        let wantBold = bold && FontPrefs.bold
        if let custom = FontPrefs.customFont {
            // Android v1.0.11: user-picked TTF/OTF; glyphs it lacks fall back to the system font inside CTLine.
            let f = CTFontCreateWithGraphicsFont(custom, s, nil, nil)
            if wantBold, let b = CTFontCreateCopyWithSymbolicTraits(f, s, nil, .traitBold, .traitBold) { return b }
            return f
        }
        let base = CTFontCreateUIFontForLanguage(wantBold ? .emphasizedSystem : .system, s, nil)
        return base ?? CTFontCreateWithName("Helvetica" as CFString, s, nil)
    }

    private func normalize(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{3000}", with: " ")
    }

    private func line(_ s: String, _ f: CTFont, _ color: CGColor) -> CTLine {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): f,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
    }

    public func measureText(_ text: String, _ size: Float, _ bold: Bool) -> Float {
        let t = normalize(text)
        if t.isEmpty { return 0 }
        let f = font(size, bold)
        return Float(CTLineGetTypographicBounds(line(t, f, CGColor(gray: 0, alpha: 1)), nil, nil, nil))
    }

    public func drawText(_ text: String, _ x: Float, _ y: Float, _ size: Float, _ color: UInt32, _ bold: Bool, _ align: Int) {
        let t = normalize(text)
        if t.isEmpty { return }
        let f = font(size, bold)
        let total = measureText(t, size, bold)
        var cursor: Float = align == 1 ? x - total / 2 : (align == 2 ? x - total : x)
        let gap = max(2.5, size * 0.21)
        let alpha = Int((color >> 24) & 255)
        let shadow = alpha >= 190 && (color & 0x00FF_FFFF) != 0
        let shadowColor = (UInt32(min(185, alpha)) << 24)
        for word in t.split(separator: " ", omittingEmptySubsequences: true) {
            let w = String(word)
            let width = Float(CTLineGetTypographicBounds(line(w, f, CGColor(gray: 0, alpha: 1)), nil, nil, nil))
            if shadow { drawGlyphs(w, f, cursor + 1.4, y + 1.6, Self.cg(shadowColor)) }
            drawGlyphs(w, f, cursor, y, Self.cg(color))
            cursor += width + gap
        }
    }

    private func drawGlyphs(_ s: String, _ f: CTFont, _ x: Float, _ baseline: Float, _ color: CGColor) {
        ctx.saveGState()
        // y-down context: flip text so glyphs are upright, baseline at `baseline`.
        ctx.translateBy(x: CGFloat(x), y: CGFloat(baseline))
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line(s, f, color), ctx)
        ctx.restoreGState()
    }
}
#endif
