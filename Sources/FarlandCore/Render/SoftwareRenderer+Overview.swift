import Foundation

/// Android v1.0.16: the "전체 지도" (map overview) shows the real terrain picture — the map's own tiles drawn
/// iso-projected exactly like the battlefield (background + layer passes 0 and 1), reduced to fit — instead of coloured squares.
public final class MapOverview {
    public let map: Fm2Map
    public let width: Int
    public let height: Int
    /// ARGB pixels, width * height.
    public let argb: [UInt32]
    public let cropX: Int
    public let cropY: Int
    public let scale: Float

    init(map: Fm2Map, width: Int, height: Int, argb: [UInt32], cropX: Int, cropY: Int, scale: Float) {
        self.map = map; self.width = width; self.height = height; self.argb = argb
        self.cropX = cropX; self.cropY = cropY; self.scale = scale
    }
}

extension SoftwareRenderer {
    @inline(__always) private static func floorModInt(_ a: Int, _ b: Int) -> Int { ((a % b) + b) % b }

    /// Java `SoftwareRenderer.buildMapOverview(map, maxW, maxH)`. Returns nil for an empty map.
    public static func buildMapOverview(_ map: Fm2Map?, _ maxW: Int, _ maxH: Int) -> MapOverview? {
        guard let map = map else { return nil }
        let g = map.gridSize
        var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
        for y in 0..<g {
            for x in 0..<g {
                guard let t = map.getTile(x, y), t.blockA == 0 || !t.parts.isEmpty else { continue }
                let sx = ((x - y) * 32) + map.originX
                let sy = (((x + y) * 16) + map.originY) - (t.height * 8)
                minX = min(minX, sx - 40); maxX = max(maxX, sx + 40)
                minY = min(minY, sy - 56); maxY = max(maxY, sy + 28)
            }
        }
        if minX == Int.max { return nil }
        let cropX = max(0, minX), cropY = max(0, minY)
        let fullW = Float(max(1, maxX - cropX)), fullH = Float(max(1, maxY - cropY))
        let scale = min(1.0, min(Float(maxW) / fullW, Float(maxH) / fullH))
        let outW = max(1, Int((fullW * scale).rounded(.up)))
        let outH = max(1, Int((fullH * scale).rounded(.up)))
        let n = outW * outH
        var sum = [Int64](repeating: 0, count: n * 3)
        var cnt = [Int](repeating: 0, count: n)
        var chunk = [UInt32](repeating: 0, count: 512 * 512)
        var cy = cropY
        while cy < maxY {
            var cx = cropX
            while cx < maxX {
                for i in 0..<chunk.count { chunk[i] = 0 }
                drawMapChunk(map, &chunk, 512, cx, cy)
                let cw = min(512, maxX - cx), ch = min(512, maxY - cy)
                for yy in 0..<ch {
                    let oy = min(outH - 1, Int(Float((cy - cropY) + yy) * scale))
                    for xx in 0..<cw {
                        let px = chunk[yy * 512 + xx]
                        if (px >> 24) != 0 {
                            let o = oy * outW + min(outW - 1, Int(Float((cx - cropX) + xx) * scale))
                            sum[o * 3] += Int64((px >> 16) & 255)
                            sum[o * 3 + 1] += Int64((px >> 8) & 255)
                            sum[o * 3 + 2] += Int64(px & 255)
                            cnt[o] += 1
                        }
                    }
                }
                cx += 512
            }
            cy += 512
        }
        var out = [UInt32](repeating: 0, count: n)
        let fullCover = 1.0 / max(1.0e-6, scale * scale)      // source pixels that fall in one output pixel
        for i in 0..<n where cnt[i] != 0 {
            let a = min(255, Int((Float(cnt[i]) * 255.0 / fullCover).rounded()))
            if a >= 96 {
                let c = Int64(cnt[i])
                let r = UInt32(sum[i * 3] / c), gg = UInt32(sum[i * 3 + 1] / c), b = UInt32(sum[i * 3 + 2] / c)
                out[i] = 0xFF000000 | (r << 16) | (gg << 8) | b
            }
        }
        return MapOverview(map: map, width: outW, height: outH, argb: out, cropX: cropX, cropY: cropY, scale: scale)
    }

    /// Draws the map's tiles (background, then layer passes 0 and 1) into a square `size` x `size` buffer whose top-left is map pixel (ox, oy).
    private static func drawMapChunk(_ map: Fm2Map, _ buf: inout [UInt32], _ size: Int, _ ox: Int, _ oy: Int) {
        if let bg = map.bgBmp, bg.width > 1, bg.height > 1 {
            if bg.width <= 64 && bg.height <= 64 {
                var y = -floorModInt(oy, bg.height)
                while y < size {
                    var x = -floorModInt(ox, bg.width)
                    while x < size {
                        bg.blit(&buf, dstW: size, dstH: size, dx: x, dy: y, sx: 0, sy: 0, w: bg.width, h: bg.height,
                                keyIndex: -1, flipH: false, useTopLeft: false, alpha: 255)
                        x += bg.width
                    }
                    y += bg.height
                }
            } else if map.bgScrollX == 1 && map.bgScrollY == 1 {
                bg.blit(&buf, dstW: size, dstH: size, dx: (map.bgOffTileX * 32) - (ox - map.camMinX),
                        dy: (map.bgOffTileY * 16) - (oy - map.camMinY), sx: 0, sy: 0, w: bg.width, h: bg.height,
                        keyIndex: -1, flipH: false, useTopLeft: false, alpha: 255)
            }
        }
        let g = map.gridSize
        for pass in 0...1 {
            var diag = 0
            while diag <= (g * 2) - 2 {
                var x = max(0, (diag - g) + 1)
                while x <= min(g - 1, diag) {
                    let y = diag - x
                    if let tile = map.getTile(x, y) {
                        let sx = (((x - y) * 32) + map.originX) - ox
                        let sy = ((((y + x) * 16) + map.originY) - (tile.height * 8)) - oy
                        if sx >= -200 && sx <= size + 200 && sy >= -400 && sy <= size + 260 {
                            for p in tile.parts where p.layerPass == pass && p.bmpIndex >= 0 {
                                if p.bmpIndex < map.layerBmps.count, let img = map.layerBmps[p.bmpIndex] {
                                    img.blit(&buf, dstW: size, dstH: size, dx: p.offX + sx, dy: p.offY + sy,
                                             sx: p.srcLeft, sy: p.srcTop, w: p.srcRight - p.srcLeft, h: p.srcBottom - p.srcTop,
                                             keyIndex: -1, flipH: false, useTopLeft: true, alpha: 255)
                                }
                            }
                        }
                    }
                    x += 1
                }
                diag += 1
            }
        }
    }
}
