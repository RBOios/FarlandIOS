// Port of com.ftport.core.data.BmpImage
// Pixels are ARGB stored in UInt32 (Java used signed int; every shift in the original is
// masked with & 255, so UInt32 gives identical results).

public final class BmpImage {
    public let width: Int
    public let height: Int
    public let bpp: Int
    /// 8-bit / 4-bit palette indices (nil for 24/32 bpp and for cropped portraits)
    public let indices: [UInt8]?
    public let palette: [UInt32]
    public var argb: [UInt32]
    public let topLeftIndex: Int

    private var ft1EventColors: [UInt32]? = nil
    private var ft1EventPaletteStep: Int = 0

    // FT1 water palette animation (Android 1.0.4): FT.EXE 0x4244D1 (flowing water) / 0x4245B2 (waterfall, map 19).
    private var waterAnimColors: [UInt32]? = nil
    private var lastWaterMode = -1
    private var lastWaterTick = -1
    private var lastWaterEventStep = -1

    /// FT.EXE 0x453020 5-step table: BMP indices 108..113 <- 116..119.
    private static let ft1WaterTable: [[Int]] = [
        [116, 117, 117, 118, 118, 119],
        [117, 116, 117, 118, 118, 119],
        [117, 116, 118, 117, 118, 119],
        [116, 117, 118, 117, 119, 118],
        [116, 117, 117, 118, 119, 118],
    ]

    private init(width: Int, height: Int, bpp: Int, indices: [UInt8]?, palette: [UInt32], argb: [UInt32], topLeftIndex: Int) {
        self.width = width
        self.height = height
        self.bpp = bpp
        self.indices = indices
        self.palette = palette
        self.argb = argb
        self.topLeftIndex = topLeftIndex
    }

    // MARK: - FT1 event palette dimming

    private func eventColors(_ step: Int) -> [UInt32]? {
        guard indices != nil, step > 0 else { return nil }
        if ft1EventColors == nil { ft1EventColors = palette }
        if step != ft1EventPaletteStep {
            for i in 32..<144 {
                let c = palette[i]
                let r = BmpImage.dimEventChannel(Int((c >> 16) & 255), step)
                let g = BmpImage.dimEventChannel(Int((c >> 8) & 255), step)
                let b = BmpImage.dimEventChannel(Int(c & 255), step)
                ft1EventColors![i] = (c & 0xFF00_0000) | UInt32(r << 16) | UInt32(g << 8) | UInt32(b)
            }
            ft1EventPaletteStep = step
        }
        return ft1EventColors
    }

    /// Java int division truncates toward zero, same as Swift `/`.
    private static func dimEventChannel(_ v: Int, _ step: Int) -> Int {
        v + ((((v * 60) / 100) - v) * step) / 128
    }

    /// Event dimming composed with the water palette animation (mode 1 = water flow, 2 = waterfall, 0 = none).
    private func resolveAnimColors(_ eventStep: Int, _ waterMode: Int, _ waterMs: Int) -> [UInt32]? {
        guard indices != nil else { return nil }
        if waterMode <= 0 { return eventColors(eventStep) }
        let tick = max(0, waterMs / 16)
        if let w = waterAnimColors, lastWaterMode == waterMode, lastWaterTick == tick, lastWaterEventStep == eventStep { return w }
        var cols = palette
        if eventStep > 0 {
            for i in 32..<min(144, cols.count) {
                let c = palette[i]
                let r = BmpImage.dimEventChannel(Int((c >> 16) & 255), eventStep)
                let g = BmpImage.dimEventChannel(Int((c >> 8) & 255), eventStep)
                let b = BmpImage.dimEventChannel(Int(c & 255), eventStep)
                cols[i] = (c & 0xFF00_0000) | UInt32(r << 16) | UInt32(g << 8) | UInt32(b)
            }
        }
        if waterMode == 1 && cols.count >= 120 {
            let cycle = ((waterMs % 640) + 640) % 640
            let step = cycle / 128
            let next = (step + 1) % 5
            let frac = cycle - step * 128
            let cur = BmpImage.ft1WaterTable[step], nxt = BmpImage.ft1WaterTable[next]
            for i in 0..<6 {
                let c0 = cols[cur[i]], c1 = cols[nxt[i]]
                let r0 = Int((c0 >> 16) & 255), g0 = Int((c0 >> 8) & 255), b0 = Int(c0 & 255)
                let r = r0 + ((Int((c1 >> 16) & 255) - r0) * frac) / 128
                let g = g0 + ((Int((c1 >> 8) & 255) - g0) * frac) / 128
                let b = b0 + ((Int(c1 & 255) - b0) * frac) / 128
                cols[108 + i] = 0xFF00_0000 | UInt32(r << 16) | UInt32(g << 8) | UInt32(b)
            }
        } else if waterMode == 2 && cols.count >= 122 {
            let rot = ((waterMs / 50) % 8 + 8) % 8
            let base = Array(cols[114..<122])
            for i in 0..<8 { cols[114 + i] = base[(i + rot) & 7] }
        }
        waterAnimColors = cols
        lastWaterMode = waterMode; lastWaterTick = tick; lastWaterEventStep = eventStep
        return cols
    }

    public func getPixel(_ i: Int, _ eventStep: Int) -> UInt32 {
        if let colors = eventColors(eventStep) {
            return colors[Int(indices![i])]
        }
        return argb[i]
    }

    // MARK: - cropPortrait

    public func cropPortrait() -> BmpImage {
        let newH = (width == 240 && height == 192) ? 176 : height
        let count = width * newH
        var out = [UInt32](repeating: 0, count: count)
        if let idx = indices, idx.count >= count {
            var key: Int
            if height == 192 {
                key = 255
            } else {
                // Original (confirmed against smali): if palette[255] is pure white AND any index == 255
                // exists in the first `count` pixels, key = 255; otherwise key = topLeftIndex.
                var found = false
                if (palette[255] & 0xFF_FFFF) == 0xFF_FFFF {
                    for p in 0..<count where Int(idx[p]) == 255 { found = true; break }
                }
                key = found ? 255 : topLeftIndex
            }
            for p in 0..<count {
                out[p] = Int(idx[p]) == key ? 0 : argb[p]
            }
        } else {
            let n = min(count, argb.count)
            for p in 0..<n { out[p] = argb[p] }
        }
        return BmpImage(width: width, height: newH, bpp: bpp, indices: nil, palette: palette, argb: out, topLeftIndex: topLeftIndex)
    }

    /// Android v1.0.47: ST35B stores the cloud horizon in progressively narrower, red-keyed strips.
    static func stormBackdrop(_ sheet: BmpImage?) -> BmpImage? {
        guard let sheet = sheet, sheet.width == 640, sheet.height == 480 else { return nil }
        var pixels = [UInt32](repeating: 0, count: 640 * 480)
        // Draw back to front so each keyed ragged lower edge reveals the next layer.
        for strip in stride(from: 10, through: 0, by: -1) {
            let width = 640 - strip * 32
            let height = strip < 5 ? 48 : 32
            let top = strip < 5 ? 48 * strip : 240 + (strip - 5) * 32
            let start = strip < 5 ? strip * 54 : 270 + (strip - 5) * 34
            for y in start..<min(480, start + 2 * height) {
                let row = (top + (strip == 10 ? (y - start) / 3 : (y - start) / 2)) * 640
                for x in 0..<640 {
                    let color = sheet.argb[row + x * width / 640]
                    if (color & 0xFF_FFFF) != 0xFF0000 { pixels[y * 640 + x] = color }
                }
            }
        }
        // At the troughs of two adjacent strips the key can span both layers.
        // Carry the last cloud sample down the same column across these short seams.
        for i in 640..<pixels.count where pixels[i] == 0 { pixels[i] = pixels[i - 640] }
        return BmpImage(width: 640, height: 480, bpp: 32, indices: nil, palette: sheet.palette,
                        argb: pixels, topLeftIndex: -1)
    }

    /// Android v1.0.44: FT2 map 54's mine-cart backdrop — the St54D canyon sheet cropped to the fixed
    /// 640x480 camera (the cart's wheels sit near (300, 280)) with the St54C trestle sheet tiled over it
    /// along the bridge slope (each 192px repeat steps 96px up), keyed on its top-left index.
    static func mineBackdrop(_ valley: BmpImage?, _ trestle: BmpImage?) -> BmpImage? {
        guard let valley = valley, let trestle = trestle,
              valley.width == 1024, valley.height == 1408,
              trestle.width == 192, trestle.height == 480 else { return nil }
        var pixels = [UInt32](repeating: 0, count: 640 * 480)
        valley.blit(&pixels, dstW: 640, dstH: 480, dx: 0, dy: 0, sx: 160, sy: 440, w: 640, h: 480,
                    keyIndex: -1, flipH: false, useTopLeft: false, alpha: 255)
        var x = 0
        while x < 640 {
            trestle.blit(&pixels, dstW: 640, dstH: 480, dx: x, dy: 284 - x / 2, sx: 0, sy: 0,
                         w: trestle.width, h: trestle.height,
                         keyIndex: -1, flipH: false, useTopLeft: true, alpha: 255)
            x += trestle.width
        }
        return BmpImage(width: 640, height: 480, bpp: 32, indices: nil, palette: valley.palette,
                        argb: pixels, topLeftIndex: -1)
    }

    // MARK: - decode

    public static func decode(_ b: [UInt8]?) -> BmpImage? {
        guard let b = b, b.count >= 54, b[0] == 66, b[1] == 77 else { return nil }
        var dataOff = Bytes.s32(b, 10)
        let hdrSize = Bytes.s32(b, 14)
        let w = Bytes.s32(b, 18)
        let hRaw = Bytes.s32(b, 22)
        let bits = Bytes.u16(b, 28)
        let compression = Bytes.s32(b, 30)
        let clrUsed = Bytes.s32(b, 46)
        let topDown = hRaw < 0
        let h = abs(hRaw)
        if w <= 0 || h <= 0 || w > 4096 || h > 4096 { return nil }

        var pal = [UInt32](repeating: 0, count: 256)
        if bits <= 8 {
            let n = clrUsed > 0 ? min(clrUsed, 256) : (1 << bits)
            let base = hdrSize + 14
            for i in 0..<n {
                let p = i * 4 + base
                if p + 3 > b.count { break }
                pal[i] = UInt32(b[p]) | (UInt32(b[p + 1]) << 8) | (UInt32(b[p + 2]) << 16) | 0xFF00_0000
            }
        }

        let total = w * h
        var px = [UInt32](repeating: 0, count: total)
        var idx: [UInt8]? = bits <= 8 ? [UInt8](repeating: 0, count: total) : nil

        @inline(__always) func rowIndex(_ y: Int) -> Int { (topDown ? y : (h - 1 - y)) * w }

        if bits == 8 && compression == 0 {
            let stride = (w + 3) & ~3
            for y in 0..<h {
                let src = y * stride + dataOff
                let dst = rowIndex(y)
                if src >= 0 && src < b.count {
                    let n = min(w, b.count - src)
                    for x in 0..<n {
                        let v = b[src + x]
                        idx![dst + x] = v
                        px[dst + x] = pal[Int(v)]
                    }
                }
            }
        } else if bits == 8 && compression == 1 {
            // RLE8
            var y = 0
            var x = 0
            while dataOff + 1 < b.count && y < h {
                let count = Int(b[dataOff])
                var pos = dataOff + 1
                let val = Int(b[pos])
                pos += 1
                if count > 0 {
                    let row = topDown ? y : (h - 1 - y)
                    var k = 0
                    while k < count && x < w {
                        let p = row * w + x
                        idx![p] = UInt8(val)
                        px[p] = pal[val]
                        k += 1
                        x += 1
                    }
                    dataOff = pos
                } else if val == 0 {
                    y += 1
                    dataOff = pos
                    x = 0
                } else if val == 1 {
                    break
                } else if val == 2 && (pos + 1) < b.count {
                    x += Int(b[pos])
                    y += Int(b[pos + 1])
                    dataOff = pos + 2
                } else {
                    // absolute mode
                    let row = topDown ? y : (h - 1 - y)
                    var k = 0
                    while k < val && pos < b.count && x < w {
                        let v = Int(b[pos])
                        pos += 1
                        let p = row * w + x
                        idx![p] = UInt8(v)
                        px[p] = pal[v]
                        k += 1
                        x += 1
                    }
                    dataOff = ((val & 1) == 0 || pos >= b.count) ? pos : pos + 1
                }
            }
        } else if bits == 4 && compression == 0 {
            let stride = (((w + 1) / 2) + 3) & ~3
            for y in 0..<h {
                let src = y * stride + dataOff
                let dst = rowIndex(y)
                for x in 0..<w {
                    let p = (x >> 1) + src
                    if p >= b.count { break }
                    let v = Int(b[p])
                    let n = (x & 1) == 0 ? v >> 4 : v & 15
                    idx![dst + x] = UInt8(n)
                    px[dst + x] = pal[n]
                }
            }
        } else if bits == 24 {
            let stride = ((w * 3) + 3) & ~3
            for y in 0..<h {
                let src = y * stride + dataOff
                let dst = rowIndex(y)
                for x in 0..<w {
                    let p = src + x * 3
                    if p + 2 >= b.count { break }
                    px[dst + x] = (UInt32(b[p + 2]) << 16) | 0xFF00_0000 | (UInt32(b[p + 1]) << 8) | UInt32(b[p])
                }
            }
        } else if bits == 32 {
            let stride = w * 4
            for y in 0..<h {
                let src = y * stride + dataOff
                let dst = rowIndex(y)
                for x in 0..<w {
                    let p = x * 4 + src
                    if p + 3 >= b.count { break }
                    px[dst + x] = UInt32(b[p]) | (UInt32(b[p + 2]) << 16) | 0xFF00_0000 | (UInt32(b[p + 1]) << 8)
                }
            }
        } else {
            return nil
        }

        let tl: Int = (idx == nil || idx!.isEmpty) ? -1 : Int(idx![0])
        return BmpImage(width: w, height: h, bpp: bits, indices: idx, palette: pal, argb: px, topLeftIndex: tl)
    }

    // MARK: - blit

    /// dst: destination ARGB buffer (dstW x dstH). Source rect (sx, sy, w, h) is drawn at (dx, dy).
    /// keyIndex: palette index treated as transparent (-1 = none). useTopLeft: use topLeftIndex as key.
    /// alpha 1...255. eventStep: FT1 event palette dimming step (0 = off).
    /// `behindTerrain` (Android v1.0.43, FT1 obstacle transparency): a same-size silhouette buffer of the
    /// units painted so far in painter order. Where it is non-zero, an opaque terrain texel is blended
    /// 3/8 silhouette + 5/8 terrain instead of covering the unit, so only map pixels actually in front
    /// of a unit reveal it. Transparent texels are skipped before the blend, as in Java.
    public func blit(_ dst: inout [UInt32], dstW: Int, dstH: Int,
                     dx: Int, dy: Int, sx: Int, sy: Int, w: Int, h: Int,
                     keyIndex: Int, flipH: Bool, useTopLeft: Bool, alpha: Int, eventStep: Int = 0,
                     waterMode: Int = 0, waterMs: Int = 0, behindTerrain: [UInt32]? = nil) {
        if w <= 0 || h <= 0 || alpha <= 0 { return }
        let key = useTopLeft ? topLeftIndex : keyIndex
        let keyColor: UInt32 = (key < 0 || key >= 256) ? 0xFFFF_FFFF : palette[key]  // -1 sentinel, as in Java
        let x0 = max(0, dx)
        var y0 = max(0, dy)
        let x1 = min(dstW, dx + w)
        let y1 = min(dstH, dy + h)
        if x0 >= x1 || y0 >= y1 { return }
        let ev = resolveAnimColors(eventStep, waterMode, waterMs)

        if behindTerrain == nil && ev == nil && key < 0 && !flipH && alpha >= 255 {
            let cx0 = max(x0, dx - sx)
            let cx1 = min(x1, width + dx - sx)
            let cy1 = min(y1, height + dy - sy)
            let n = cx1 - cx0
            if n <= 0 { return }
            let srcX = sx + cx0 - dx
            var row = max(y0, dy - sy)
            while row < cy1 {
                let s = ((sy + row - dy) * width) + srcX
                let d = row * dstW + cx0
                for k in 0..<n { dst[d + k] = argb[s + k] }
                row += 1
            }
            return
        }

        while y0 < y1 {
            let srcY = sy + (y0 - dy)
            if srcY >= 0 && srcY < height {
                let rowBase = srcY * width
                let dstBase = y0 * dstW
                var x = x0
                while x < x1 {
                    let rel = x - dx
                    let srcX = flipH ? ((sx + w) - 1) - rel : sx + rel
                    if srcX >= 0 && srcX < width {
                        let p = srcX + rowBase
                        if indices == nil || key < 0 || Int(indices![p]) != key {
                            var c: UInt32 = ev == nil ? argb[p] : ev![Int(indices![p])]
                            if indices != nil || keyColor == 0xFFFF_FFFF || c != keyColor {
                                if alpha >= 255 {
                                    if let behind = behindTerrain, behind[dstBase + x] != 0 {
                                        let actor = behind[dstBase + x]
                                        let rb = ((actor & 0xFF00FF) * 3 + (c & 0xFF00FF) * 5) >> 3
                                        let g = ((actor & 0x00FF00) * 3 + (c & 0x00FF00) * 5) >> 3
                                        c = 0xFF00_0000 | (rb & 0xFF00FF) | (g & 0x00FF00)
                                    }
                                    dst[dstBase + x] = c
                                } else {
                                    let d = dst[dstBase + x]
                                    let ia = UInt32(255 - alpha)
                                    let a = UInt32(alpha)
                                    let b = (((c & 255) * a) + ((d & 255) * ia)) >> 8
                                    let r = ((((c >> 16) & 255) * a) + (((d >> 16) & 255) * ia)) >> 8
                                    let g = ((((c >> 8) & 255) * a) + (((d >> 8) & 255) * ia)) >> 8
                                    dst[dstBase + x] = b | 0xFF00_0000 | (r << 16) | (g << 8)
                                }
                            }
                        }
                    }
                    x += 1
                }
            }
            y0 += 1
        }
    }
}
