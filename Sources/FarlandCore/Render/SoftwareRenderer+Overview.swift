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
    /// Android v1.0.47: false when no tile/background pixel was painted (e.g. STAGE90 has no artwork).
    public let hasArtwork: Bool

    init(map: Fm2Map, width: Int, height: Int, argb: [UInt32], cropX: Int, cropY: Int, scale: Float) {
        self.map = map; self.width = width; self.height = height; self.argb = argb
        self.cropX = cropX; self.cropY = cropY; self.scale = scale
        self.hasArtwork = argb.contains { ($0 >> 24) != 0 }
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
        minX = max(0, minX); minY = max(0, minY)
        // Android v1.0.43/44: a parallax backdrop shorter than a battle window still fills the overview.
        // St26B is the reflection below the shore (bottom-aligned), St52E is sky above the terrain
        // (top-aligned), St69A fills the entire arena (centred); a full-size backdrop (FT1 stage 02's
        // sky) projects the same way. Map 54's composed mine backdrop is cropped to the camera bounds.
        let bg = map.bgBmp
        let lake = map.mapId == 26 && map.bgBmpName.lowercased() == "st26b.bmp"
        let sky = map.mapId == 52 && map.bgBmpName.lowercased() == "st52e.bmp"
        // Android v1.0.47: the storm sky projects too, and world-locked maps use the live
        // camera rectangle (negative origins included) instead of the tile bounding box,
        // which included off-camera filler tiles and scenery.
        let project = bg != nil && bg!.width >= 640
            && (map.stormSky || map.bgScrollX != 1 || map.bgScrollY != 1)
        if map.hasExplicitCamBounds && (!project || map.stormSky || lake || sky) {
            minX = map.camMinX; minY = map.camMinY
            maxX = map.camMaxX; maxY = map.camMaxY
        }
        let cropX = minX, cropY = minY
        let srcW = max(1, maxX - minX), srcH = max(1, maxY - minY)
        // A single projection spans all chunks, with the lake bottom-aligned and the sky top-aligned.
        var ratio: Float = project ? Float(bg!.width) / Float(srcW) : 0
        if project && !lake && !sky { ratio = min(ratio, Float(bg!.height) / Float(srcH)) }
        let projLeft: Float = project ? (Float(bg!.width) - Float(srcW) * ratio) * 0.5 : 0
        let projTop: Float = project
            ? (Float(bg!.height) - Float(srcH) * ratio) * (lake ? 1.0 : sky ? 0.0 : 0.5) : 0
        let scale = min(1.0, min(Float(maxW) / Float(srcW), Float(maxH) / Float(srcH)))
        // Android v1.0.47: use the final rounded size for both axes; a single floating-point
        // scale could leave the entire last row/column empty (e.g. FT1 map 06).
        let outW = max(1, min(maxW, Int((Float(srcW) * scale).rounded())))
        let outH = max(1, min(maxH, Int((Float(srcH) * scale).rounded())))
        let n = outW * outH
        var sum = [Int64](repeating: 0, count: n * 3)
        var cnt = [Int](repeating: 0, count: n)
        var column = [Int](repeating: 0, count: srcW)
        for x in 0..<srcW { column[x] = x * outW / srcW }
        var chunk = [UInt32](repeating: 0, count: 512 * 512)
        var cy = cropY
        while cy < maxY {
            var cx = cropX
            while cx < maxX {
                for i in 0..<chunk.count { chunk[i] = 0 }
                if project, let bg = bg {
                    for y in 0..<512 where cy + y < maxY {
                        let sy = projTop + Float(cy + y - cropY) * ratio
                        let row = min(bg.height - 1, max(0, Int(sy))) * bg.width
                        for x in 0..<512 where cx + x < maxX {
                            let sx = min(bg.width - 1, max(0, Int(projLeft + Float(cx + x - cropX) * ratio)))
                            chunk[y * 512 + x] = bg.argb[row + sx]
                        }
                    }
                }
                drawMapChunk(map, &chunk, 512, cx, cy)
                let cw = min(512, maxX - cx), ch = min(512, maxY - cy)
                for yy in 0..<ch {
                    let oy = ((cy - cropY) + yy) * outH / srcH
                    for xx in 0..<cw {
                        let px = chunk[yy * 512 + xx]
                        if (px >> 24) != 0 {
                            let o = oy * outW + column[(cx - cropX) + xx]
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
        // Android v1.0.47: non-integral scales mix one- and multi-pixel bins; a single painted
        // sample is real terrain even on a map without sky, so every bin is opaque.
        for i in 0..<n where cnt[i] != 0 {
            let c = Int64(cnt[i])
            let r = UInt32(sum[i * 3] / c), gg = UInt32(sum[i * 3 + 1] / c), b = UInt32(sum[i * 3 + 2] / c)
            out[i] = 0xFF000000 | (r << 16) | (gg << 8) | b
        }
        // A few original keyed tile seams leave a single uncovered pixel. Repair only fully
        // enclosed holes, never extend the contour of the playfield.
        if outW > 2 && outH > 2 {
            for y in 1..<(outH - 1) {
                for x in 1..<(outW - 1) {
                    let i = y * outW + x
                    if cnt[i] == 0 && cnt[i - 1] != 0 && cnt[i + 1] != 0
                        && cnt[i - outW] != 0 && cnt[i + outW] != 0 {
                        out[i] = out[i - 1]
                    }
                }
            }
        }
        return MapOverview(map: map, width: outW, height: outH, argb: out, cropX: cropX, cropY: cropY, scale: scale)
    }

    /// Draws the map's tiles (background, then layer passes 0 and 1) into a square `size` x `size` buffer whose top-left is map pixel (ox, oy).
    private static func drawMapChunk(_ map: Fm2Map, _ buf: inout [UInt32], _ size: Int, _ ox: Int, _ oy: Int) {
        if let bg = map.bgBmp, !map.stormSky {
            if bg.width == 1 && bg.height == 1 {
                for i in 0..<buf.count { buf[i] = bg.argb[0] }
            } else if map.seaFrames != nil || (bg.width <= 64 && bg.height <= 64) {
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
        // Android v1.0.47: diagonal-major order (both passes per diagonal) so tall parts
        // overlap neighbouring ground the same way as the battlefield sweep.
        var diag = 0
        while diag <= (g * 2) - 2 {
            for pass in 0...1 {
                var x = max(0, (diag - g) + 1)
                while x <= min(g - 1, diag) {
                    let y = diag - x
                    if let tile = map.getTile(x, y) {
                        let sx = (((x - y) * 32) + map.originX) - ox
                        let sy = ((((y + x) * 16) + map.originY) - (tile.height * 8)) - oy
                        if !tile.offScreen(sx, sy, size, size) {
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
