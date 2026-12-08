// Port of NativeBridge.CallbackHandler.rasterizeText: CP949 text -> 8-bit alpha bitmap for the guest's GDI text calls.
//
// Galmuri14 has unitsPerEm = 1800 (100 units = 1 px) and Galmuri11 has 1200, so drawing them at 18 pt / 12 pt (and 36 / 24 pt)
// lands exactly on the pixel grid and gives crisp 14 px / 11 px Hangul like the Windows 95 bitmap fonts. Hinting is not available in
// CoreText, which does not matter at integer sizes. Bold = the 1 px horizontal smear the original GDI bitmap-bold did.

import CoreGraphics
import CoreText
import Foundation
import FarlandCore

final class OrigTextRasterizer {
    private struct Glyphs { let w: Int; let h: Int; let alpha: [UInt8] }

    private let lock = NSLock()
    private var cache: [String: Glyphs] = [:]
    private let font14: CGFont?
    private let font11: CGFont?

    init() {
        func load(_ name: String) -> CGFont? {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf"),
                  let provider = CGDataProvider(url: url as CFURL) else { return nil }
            return CGFont(provider)
        }
        font14 = load("Galmuri14")
        font11 = load("Galmuri11")
    }

    /// Always returns the size; `alpha` only when `needPixels`.
    func rasterize(cp949: [UInt8], fontPx: Int, bold: Bool, needPixels: Bool) -> (w: Int, h: Int, alpha: [UInt8]?) {
        let text = TextCodec.decode(cp949[...], as: TextCodec.cp949)
        let cellH = max(10, min(48, fontPx))
        // Android v1.0.13: the game's bold requests are only honoured when the "굵게" option is on.
        let bold = bold && FontPrefs.bold
        let custom = FontPrefs.customFont
        let key = "\(FontPrefs.version)|\(cellH)\(bold ? "B" : "N"):" + text
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            return (hit.w, hit.h, needPixels ? hit.alpha : nil)
        }
        lock.unlock()

        var cg: CGFont?
        var drawSize: CGFloat
        var h: Int
        var baseline: Int
        if let c = custom {
            // Android v1.0.11: user-picked TTF/OTF — scaled to the cell like the fallback branch, no pixel-grid tricks.
            cg = c; drawSize = CGFloat(cellH) * 0.84; h = cellH; baseline = Int((CGFloat(cellH) * 0.8).rounded())
        } else if cellH <= 13, font11 != nil { cg = font11; drawSize = 12; h = max(cellH, 14); baseline = 12 }
        else if cellH <= 21, font14 != nil { cg = font14; drawSize = 18; h = max(cellH, 18); baseline = 15 }
        else if cellH <= 30, font11 != nil { cg = font11; drawSize = 24; h = max(cellH, 26); baseline = 23 }
        else if font14 != nil { cg = font14; drawSize = 36; h = max(cellH, 36); baseline = 30 }
        else { cg = nil; drawSize = CGFloat(cellH) * 0.84; h = cellH; baseline = Int((CGFloat(cellH) * 0.8).rounded()) }

        let ctFont: CTFont = cg.map { CTFontCreateWithGraphicsFont($0, drawSize, nil, nil) }
            ?? CTFontCreateWithName("Helvetica" as CFString, drawSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        let rawW = max(1, Int(CTLineGetTypographicBounds(line, nil, nil, nil).rounded(.up)))
        let gdiBold = bold && cg != nil
        let w = gdiBold ? rawW + 1 : rawW
        guard needPixels else { return (w, h, nil) }

        var alpha = [UInt8](repeating: 0, count: w * h)
        alpha.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(false)
            ctx.setShouldSubpixelPositionFonts(false)
            ctx.setShouldSubpixelQuantizeFonts(false)
            ctx.setFillColor(gray: 1, alpha: 1)
            // CoreGraphics' origin is the bottom-left corner; `baseline` counts from the top like the Android canvas.
            ctx.textPosition = CGPoint(x: 0, y: CGFloat(h - baseline))
            CTLineDraw(line, ctx)
        }
        if gdiBold && w >= 2 {
            let step = drawSize >= 24 ? 2 : 1
            for py in 0..<h {
                let row = py * w
                var px = w - 1
                while px >= step {
                    let prev = alpha[row + px - step]
                    if prev > alpha[row + px] { alpha[row + px] = prev }
                    px -= 1
                }
            }
        }
        lock.lock()
        if cache.count > 2048 { cache.removeAll(keepingCapacity: true) }
        cache[key] = Glyphs(w: w, h: h, alpha: alpha)
        lock.unlock()
        return (w, h, alpha)
    }
}
