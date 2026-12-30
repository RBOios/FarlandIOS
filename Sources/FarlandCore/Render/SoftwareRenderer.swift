// Port of com.ftport.core.render.SoftwareRenderer (engine-independent part).
//
// Step 3 covers everything that does not need GameEngine: framebuffer ops, title/town/CG screens,
// palette/fade overlays, map background + tile passes, iso diamonds, cursor, shadows.
// renderBattlefield()'s units / combat numbers / turn arrows need GameEngine and arrive in step 4
// as an extension of this class (renderMap below is the engine-free subset it will call).
//
// Java int[] fb (ARGB) -> [UInt32]. All arithmetic keeps Java's int semantics (Int, >> on non-negative values).

import Foundation

public final class SoftwareRenderer {
    public static let fbW = 640
    public static let fbH = 480
    public static let waitDirArrowOffsetY = 24

    public var fb = [UInt32](repeating: 0, count: 640 * 480)
    public internal(set) var ft1PaletteStep = 0
    var mapWaterMode = 0
    var mapWaterMs = 0
    /// Dash presentation of the current frame (Java field `dash`, set at the top of renderBattlefield).
    var dash: GameEngine.DashPresentation? = nil
    /// Frame time for depth ordering of displacement script clips (Android v1.0.30 `depthNowMs`).
    var depthNowMs: Int64 = 0
    /// Per-tile highlight bits: 1 move, 2 action, 4 AoE preview, 8 cursor, 16 enemy move, 32 enemy attack (Android v1.0.47).
    var highlightMask = [UInt8]()
    /// Android v1.0.43 FT1 obstacle transparency: silhouette of the ally/enemy sprites painted so far
    /// this frame (Java reuses its zoom scratch frame; iOS keeps a dedicated buffer). Active only
    /// during the FT1 battlefield diagonal sweep, cleared before the treasure hints / FT2 ghosts.
    var behindTerrain = [UInt32](repeating: 0, count: 640 * 480)
    var behindTerrainActive = false
    public var worldLeft: Float = 0
    public var worldTop: Float = 0
    public var worldScaleX: Float = 1
    public var worldScaleY: Float = 1

    private static let townLabels: [[Int]] = [
        [SaveData.FT2_HEADER_SIZE, 170, 44], [297, 181, 54], [159, 221, 57], [299, 411, 57], [412, 68, 43],
        [488, 1, 43], [542, 328, 39], [68, 306, 142], [169, 25, 92], [28, 227, 57],
        [420, 281, 44], [571, 262, 43], [409, 131, 39], [533, 41, 73], [248, 169, 46]
    ]

    public init() {}

    // MARK: - Basics

    public func worldToFrameX(_ x: Float) -> Float { (x - worldLeft) * worldScaleX }
    public func worldToFrameY(_ y: Float) -> Float { (y - worldTop) * worldScaleY }

    public func clear(_ color: UInt32) {
        for i in 0..<fb.count { fb[i] = color }
    }

    // MARK: - Simple screens

    public func renderTitle(_ bmp: BmpImage?, fade: Float) {
        clear(argb(-16118248))
        if let b = bmp {
            b.blit(&fb, dstW: 640, dstH: 480, dx: (640 - b.width) / 2, dy: (480 - b.height) / 2,
                   sx: 0, sy: 0, w: b.width, h: b.height, keyIndex: -1, flipH: false, useTopLeft: false, alpha: 255)
        }
        applyFadeOverlay(fade)
    }

    public func renderTown(_ bmp: BmpImage?, _ labels: [BmpImage?]?, _ townIndex: Int, shownSpots: Int = 0, fade: Float) {
        clear(argb(-16052197))
        if let b = bmp {
            b.blit(&fb, dstW: 640, dstH: 480, dx: 0, dy: 0, sx: 0, sy: 0, w: b.width, h: b.height,
                   keyIndex: -1, flipH: false, useTopLeft: false, alpha: 255)
        }
        let table = SoftwareRenderer.townLabels
        // The original label sheet holds every place: draw the hovered bubble and, with the place display on, every reachable one.
        if let img = labels?.first ?? nil {
            for i in 0..<table.count where i == townIndex || (shownSpots & (1 << i)) != 0 {
                let l = table[i]
                img.blit(&fb, dstW: 640, dstH: 480, dx: l[0], dy: l[1], sx: l[0], sy: l[1], w: l[2], h: 32,
                         keyIndex: -1, flipH: false, useTopLeft: true, alpha: 255)
            }
        }
        applyFadeOverlay(fade)
    }

    public struct CgLayer {
        public let img: BmpImage?
        public let dstX: Int, dstY: Int, srcX: Int, srcY: Int, w: Int, h: Int, transIndex: Int
        public init(img: BmpImage?, dstX: Int, dstY: Int, srcX: Int, srcY: Int, w: Int, h: Int, transIndex: Int) {
            self.img = img; self.dstX = dstX; self.dstY = dstY; self.srcX = srcX; self.srcY = srcY
            self.w = w; self.h = h; self.transIndex = transIndex
        }
    }

    public func renderCg(_ bmp: BmpImage?, fade: Float) {
        renderCompositeCg(bmp, nil, "", 0, 1, 1, 1, 0, fade)
    }

    public func renderCgLayers(_ layers: [CgLayer?]?, _ r: Float, _ g: Float, _ b: Float, _ white: Float, _ fade: Float) {
        clear(argb(-16777216))
        if let layers = layers {
            for case let layer? in layers {
                guard let img = layer.img else { continue }
                let w = layer.w > 0 ? layer.w : min(img.width - layer.srcX, 640)
                let h = layer.h > 0 ? layer.h : min(img.height - layer.srcY, 480)
                if w > 0 && h > 0 {
                    img.blit(&fb, dstW: 640, dstH: 480, dx: layer.dstX, dy: layer.dstY, sx: layer.srcX, sy: layer.srcY,
                             w: w, h: h, keyIndex: layer.transIndex, flipH: false, useTopLeft: false, alpha: 255)
                }
            }
        }
        applyPaletteAndFade(r, g, b, white, fade)
    }

    public func renderCompositeCg(_ base: BmpImage?, _ overlay: BmpImage?, _ overlayName: String,
                                  _ scroll: Float, _ r: Float, _ g: Float, _ b: Float, _ white: Float, _ fade: Float) {
        clear(argb(-16777216))
        let t = max(0, min(1, scroll))
        if let base = base { blitCgLayer(base, t, false, -1, -1) }
        if let ov = overlay, ov !== base {
            let transparent = base != nil
            var ox = -1, oy = -1
            if base != nil && !overlayName.isEmpty {
                let u = overlayName.uppercased()
                if u.hasPrefix("V09B") { ox = 0; oy = 27 }
                else if u.hasPrefix("V_021_0") { ox = 0; oy = 217 }
                else if u.hasPrefix("V_021_1") { ox = 220; oy = 0 }
                else if u == "V03B" { ox = 166; oy = 2 }
            }
            blitCgLayer(ov, t, transparent, ox, oy)
        }
        applyPaletteAndFade(r, g, b, white, fade)
    }

    private func blitCgLayer(_ img: BmpImage, _ t: Float, _ useTopLeft: Bool, _ x: Int, _ y: Int) {
        let sx = img.width > 640 ? max(0, min(img.width - 640, Int(Float(img.width - 640) * t))) : 0
        let sy = img.height > 480 ? max(0, min(img.height - 480, Int(Float(img.height - 480) * t))) : 0
        let w = min(img.width, 640)
        let h = min(img.height, 480)
        img.blit(&fb, dstW: 640, dstH: 480, dx: x >= 0 ? x : (640 - w) / 2, dy: y >= 0 ? y : (480 - h) / 2,
                 sx: sx, sy: sy, w: w, h: h, keyIndex: -1, flipH: false, useTopLeft: useTopLeft, alpha: 255)
    }

    // MARK: - Map (engine-free subset of renderBattlefield)

    /// Background + all tiles of `map` with the camera at (camX, camY). Returns nothing; draws into fb.
    /// Mirrors renderBattlefield: back layer, tile pass 1 (parts with offY >= -32), tile pass 2 (tall parts).
    /// Step 4 inserts highlights and units between the two tile passes.
    public func renderMap(_ map: Fm2Map, camX: Int, camY: Int, ft1Step: Int = 0, isFt2: Bool = false) {
        beginMap(map, camX: camX, camY: camY, ft1Step: ft1Step, isFt2: isFt2)
        drawMapTiles(map, camX: camX, camY: camY, tallParts: false)
        drawMapTiles(map, camX: camX, camY: camY, tallParts: true)
    }

    public func beginMap(_ map: Fm2Map, camX: Int, camY: Int, ft1Step: Int, isFt2: Bool = false,
                         nowMs: Int64 = 0, blackoutMapOnly: Bool = false) {
        ft1PaletteStep = ft1Step
        behindTerrainActive = false
        // Android v1.0.51: on bounded sea-background maps the margin outside the room is pure black,
        // matching the room walls, so combat shake cannot flash bright sea at the edges.
        // Android v1.0.53: FT2 SUB 30 sprites-only blackout also clears to pitch-black, no background.
        clear(blackoutMapOnly || (map.seaFrames != nil && map.hasExplicitCamBounds) ? argb(-16777216) : argb(-16117990))
        worldScaleX = 1; worldScaleY = 1
        worldLeft = Float(camX); worldTop = Float(camY)
        if blackoutMapOnly { return }
        // Android v1.0.53: STAGE54's valley/trestle/wheel sheets scroll live instead of the
        // static composed backdrop (which the overview still uses).
        if let valley = map.mineValley, let trestle = map.mineTrestle {
            renderStage54MinecartBackdrop(valley, trestle, map.mineWheel, nowMs)
            return
        }
        drawMapBackground(map, camX: camX, camY: camY, isFt2: isFt2, nowMs: nowMs)
    }

    /// Android v1.0.53: exact FT2.EXE 0x433322..0x433540 live-scrolling STAGE54 minecart backdrop
    /// (valley + trestle + 4-frame wheels, one step every 50 ms).
    func renderStage54MinecartBackdrop(_ valley: BmpImage, _ trestle: BmpImage, _ wheel: BmpImage?, _ nowMs: Int64) {
        let ticks = max(Int64(0), nowMs / 50)
        let vStep = Int(ticks % 512)
        let cx = 384 - 2 * vStep
        let cy = 320 + vStep
        blitClippedBackdrop(valley, cx, cy)
        if cx < 0 {
            blitClippedBackdrop(valley, cx + 1024, cy - 512)
        }
        let rStep = Int(ticks % 8)
        let rx = rStep == 0 ? 0 : rStep * 24 - 192
        let ry = rStep == 0 ? 288 : 288 - rStep * 12 + 96
        var x = rx
        var y = ry
        while x < SoftwareRenderer.fbW {
            trestle.blit(&fb, dstW: SoftwareRenderer.fbW, dstH: SoftwareRenderer.fbH, dx: x, dy: y,
                         sx: 0, sy: 0, w: trestle.width, h: trestle.height,
                         keyIndex: -1, flipH: false, useTopLeft: true, alpha: 255)
            x += 192
            y -= 96
        }
        if let wheel = wheel {
            let frame = Int(ticks & 3)
            wheel.blit(&fb, dstW: SoftwareRenderer.fbW, dstH: SoftwareRenderer.fbH, dx: 224, dy: 184,
                       sx: (frame & 1) * 176, sy: (frame >> 1) * 112, w: 176, h: 112,
                       keyIndex: -1, flipH: false, useTopLeft: true, alpha: 255)
        }
    }

    private func blitClippedBackdrop(_ img: BmpImage, _ srcOriginX: Int, _ srcOriginY: Int) {
        let sx0 = max(0, srcOriginX)
        let sy0 = max(0, srcOriginY)
        let sx1 = min(img.width, srcOriginX + SoftwareRenderer.fbW)
        let sy1 = min(img.height, srcOriginY + SoftwareRenderer.fbH)
        if sx1 <= sx0 || sy1 <= sy0 { return }
        img.blit(&fb, dstW: SoftwareRenderer.fbW, dstH: SoftwareRenderer.fbH,
                 dx: sx0 - srcOriginX, dy: sy0 - srcOriginY, sx: sx0, sy: sy0,
                 w: sx1 - sx0, h: sy1 - sy0, keyIndex: -1, flipH: false, useTopLeft: false, alpha: 255)
    }

    @inline(__always) private func floorMod(_ a: Int, _ b: Int) -> Int { ((a % b) + b) % b }

    private func drawMapBackground(_ map: Fm2Map, camX i: Int, camY i2: Int, isFt2: Bool, nowMs: Int64 = 0) {
        // Android v1.0.47: FT2 sea maps cycle their six sheets every 160 ms, tiled.
        let bg: BmpImage?
        if let frames = map.seaFrames, !frames.isEmpty {
            bg = frames[Int((nowMs / 160) % Int64(frames.count))]
        } else {
            bg = map.bgBmp
        }
        guard let bg = bg else { return }
        let w = bg.width, h = bg.height
        let rx = i - map.camMinX
        let ry = i2 - map.camMinY
        let step = ft1PaletteStep
        if w == 1 && h == 1 {
            clear(bg.getPixel(0, step))
        } else if map.seaFrames != nil || (w <= 64 && h <= 64) {
            // Tiny seamless backdrop tile (FT1 STAGE24/76/77) or FT2 sea backdrop (STAGE33/42/48/57).
            // Android v1.0.51: on bounded FT2 indoor maps (STAGE42 boathouse) clip sea tiling to the
            // room rectangle so screen shake can never flash sea water outside the black room walls.
            let boundedSea = map.seaFrames != nil && map.hasExplicitCamBounds
            let clipX0 = boundedSea ? max(0, map.camMinX - i) : 0
            let clipY0 = boundedSea ? max(0, map.camMinY - i2) : 0
            let clipX1 = boundedSea ? min(640, map.camMaxX - i) : 640
            let clipY1 = boundedSea ? min(480, map.camMaxY - i2) : 480
            var y = -floorMod(i2, h)
            while y < clipY1 {
                let sy0 = max(0, clipY0 - y)
                let sy1 = min(h, clipY1 - y)
                if sy1 > sy0 {
                    var x = -floorMod(i, w)
                    while x < clipX1 {
                        let sx0 = max(0, clipX0 - x)
                        let sx1 = min(w, clipX1 - x)
                        if sx1 > sx0 {
                            bg.blit(&fb, dstW: 640, dstH: 480, dx: x + sx0, dy: y + sy0, sx: sx0, sy: sy0,
                                    w: sx1 - sx0, h: sy1 - sy0, keyIndex: -1, flipH: false,
                                    useTopLeft: false, alpha: 255, eventStep: step)
                        }
                        x += w
                    }
                }
                y += h
            }
        } else if !map.stormSky && map.bgScrollX == 1 && map.bgScrollY == 1 {
            bg.blit(&fb, dstW: 640, dstH: 480, dx: map.bgOffTileX * 32 - rx, dy: map.bgOffTileY * 16 - ry,
                    sx: 0, sy: 0, w: w, h: h, keyIndex: -1, flipH: false, useTopLeft: false, alpha: 255, eventStep: step)
        } else {
            let px = map.bgScrollX > 0 ? rx / map.bgScrollX : 0
            let py = map.bgScrollY > 0 ? ry / map.bgScrollY : 0
            if isFt2 && map.mapId == 69 && h < 480 && w >= 640 && h > 0 {
                // Android v1.0.44: St69A is the entire final arena, shorter than the battle window.
                // Preserve its aspect ratio while covering the full window (no black band below),
                // keeping the original horizontal parallax at the centre.
                let span = max(1, 640 * h / 480)
                let left = max(0, min(w - span, px + (640 - span) / 2))
                for y in 0..<480 {
                    let src = (y * h / 480) * w + left
                    let dst = y * 640
                    for x in 0..<640 { fb[dst + x] = bg.argb[src + x * span / 640] }
                }
            } else if w >= 640 && h >= 480 {
                bg.blit(&fb, dstW: 640, dstH: 480, dx: 0, dy: 0,
                        sx: max(0, min(w - 640, px)), sy: max(0, min(h - 480, py)), w: 640, h: 480,
                        keyIndex: -1, flipH: false, useTopLeft: false, alpha: 255, eventStep: step)
            } else {
                let dx = w < 640 ? (640 - w) / 2 : -max(0, min(w - 640, px))
                var dy = h < 480 ? 0 : -max(0, min(h - 480, py))
                // FT2.EXE 0x42c64f (map 26): St26B is pinned to the BOTTOM of the view; the lake cut
                // out of St26E shows it. Drawing it at the top left the lake black. (Android had this
                // before v1.0.42; iOS was missing it — found while porting the v1.0.44 map-26 overview.)
                if isFt2 && map.mapId == 26 && h < 480 { dy = 480 - h }
                bg.blit(&fb, dstW: 640, dstH: 480, dx: dx, dy: dy, sx: 0, sy: 0, w: w, h: h,
                        keyIndex: -1, flipH: false, useTopLeft: false, alpha: 255, eventStep: step)
            }
        }
    }

    /// One diagonal sweep over the iso grid. tallParts=false: parts with offY >= -32 (ground),
    /// tallParts=true: parts with offY < -32 (drawn over units).
    public func drawMapTiles(_ map: Fm2Map, camX: Int, camY: Int, tallParts: Bool) {
        let grid = map.gridSize
        let last = grid * 2 - 2
        var d = 0
        while d <= last {
            var gx = max(0, d - grid + 1)
            let gxEnd = min(grid - 1, d)
            while gx <= gxEnd {
                let gy = d - gx
                if let tile = map.getTile(gx, gy) {
                    let sx = ((gx - gy) * 32 + map.originX) - camX
                    let sy = (((gy + gx) * 16 + map.originY) - tile.height * 8) - camY
                    if !tallParts {
                        if sx >= -128 && sx <= 768 && sy >= -160 && sy <= 640 {
                            drawTilePartsFiltered(map, tile, sx, sy, pass: 0, tall: false, alpha: 255)
                        }
                    } else if !(sx < -160 || sx > 800 || sy < -280 || sy > 660) {
                        drawTilePartsFiltered(map, tile, sx, sy, pass: 0, tall: true, alpha: 255)
                    }
                }
                gx += 1
            }
            d += 1
        }
    }

    /// Map-viewer only (`renderMap`): the battlefield renderer no longer splits ground / tall parts (see SoftwareRenderer+Battlefield.swift).
    public func drawTilePartsFiltered(_ map: Fm2Map, _ tile: Fm2Map.Tile, _ x: Int, _ y: Int,
                                      pass: Int, tall: Bool, alpha: Int) {
        for p in tile.parts where p.layerPass == pass {
            if (p.offY < -32) == tall, p.bmpIndex >= 0, p.bmpIndex < map.layerBmps.count,
               let img = map.layerBmps[p.bmpIndex] {
                img.blit(&fb, dstW: 640, dstH: 480, dx: x + p.offX, dy: y + p.offY, sx: p.srcLeft, sy: p.srcTop,
                         w: p.srcRight - p.srcLeft, h: p.srcBottom - p.srcTop, keyIndex: -1, flipH: false,
                         useTopLeft: true, alpha: alpha, eventStep: ft1PaletteStep)
            }
        }
    }

    public func drawTileParts(_ map: Fm2Map, _ tile: Fm2Map.Tile, _ x: Int, _ y: Int, pass: Int, alpha: Int) {
        for p in tile.parts where p.layerPass == pass {
            if p.bmpIndex >= 0, p.bmpIndex < map.layerBmps.count, let img = map.layerBmps[p.bmpIndex] {
                img.blit(&fb, dstW: 640, dstH: 480, dx: x + p.offX, dy: y + p.offY, sx: p.srcLeft, sy: p.srcTop,
                         w: p.srcRight - p.srcLeft, h: p.srcBottom - p.srcTop, keyIndex: -1, flipH: false,
                         useTopLeft: true, alpha: alpha, eventStep: ft1PaletteStep,
                         waterMode: mapWaterMode, waterMs: mapWaterMs,
                         behindTerrain: behindTerrainActive ? behindTerrain : nil)
            }
        }
    }

    // MARK: - Overlays / primitives

    public func drawOriginalMoveDiamond(_ x: Int, _ y: Int) {
        // Remaster readability: a stronger blue tint than the original's (586,71 / 587,72 / 335,115, which washes out on light
        // stone) plus a bright 2px blue outline so reachable tiles stay visible on any floor.
        drawOriginalTintDiamond(x, y, 480, 20, 560, 70, 420, 150)
        for dy in -15...15 {
            let yy = y + dy
            if yy < 0 || yy >= 480 { continue }
            let half = (16 - abs(dy)) * 2
            for ex in [x - half, x - half + 1, x + half - 1, x + half] where ex >= 0 && ex < 640 {
                blendPixel(yy * 640 + ex, argb(-12604939), 235)
            }
        }
    }

    public func drawOriginalTintDiamond(_ cx: Int, _ cy: Int, _ rm: Int, _ ra: Int, _ gm: Int, _ ga: Int, _ bm: Int, _ ba: Int) {
        for dy in -15...15 {
            let y = cy + dy
            if y < 0 || y >= 480 { continue }
            let half = (16 - abs(dy)) * 2
            let xEnd = min(639, half + cx)
            var x = max(0, cx - half)
            let row = y * 640
            while x <= xEnd {
                let p = Int(fb[row + x])
                let r = min(255, (((p >> 16) & 255) * rm) / 1000 + ra)
                let g = min(255, (((p >> 8) & 255) * gm) / 1000 + ga)
                let b = min(255, ((p & 255) * bm) / 1000 + ba)
                fb[row + x] = UInt32(b | (r << 16) | (g << 8)) | 0xFF00_0000
                x += 1
            }
        }
    }

    public func drawIsoDiamond(_ cx: Int, _ cy: Int, _ color: UInt32, _ alpha: Int, _ edge: UInt32) {
        for dy in -15...15 {
            let y = cy + dy
            if y < 0 || y >= 480 { continue }
            let half = (16 - abs(dy)) * 2
            let left = cx - half
            let right = cx + half
            let row = y * 640
            var x = max(0, left)
            let xEnd = min(639, right)
            while x <= xEnd {
                let isEdge = x == left || x == right || x == left + 1 || x == right - 1
                blendPixel(row + x, isEdge ? edge : color, isEdge ? min(240, alpha + 90) : alpha)
                x += 1
            }
        }
    }

    public func drawAlphaRect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32, _ alpha: Int) {
        let x0 = max(0, x), x1 = min(640, x + w)
        let y1 = min(480, y + h)
        var yy = max(0, y)
        while yy < y1 {
            let row = yy * 640
            var xx = x0
            while xx < x1 { blendPixel(row + xx, color, alpha); xx += 1 }
            yy += 1
        }
    }

    public func drawOutlineRect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) {
        let right = x + w
        var xx = x
        while xx < right {
            if xx >= 0 && xx < 640 {
                if y >= 0 && y < 480 { fb[y * 640 + xx] = color }
                let by = y + h - 1
                if by >= 0 && by < 480 { fb[by * 640 + xx] = color }
            }
            xx += 1
        }
        var yy = y
        while yy < y + h {
            if yy >= 0 && yy < 480 {
                if x >= 0 && x < 640 { fb[yy * 640 + x] = color }
                if right - 1 >= 0 && right - 1 < 640 { fb[yy * 640 + x + w - 1] = color }
            }
            yy += 1
        }
    }

    public func drawUnitShadow(_ cx: Int, _ cy: Int, _ rx: Int, _ ry: Int, _ alpha: Int) {
        let inner = alpha / 2
        let rx2 = rx * rx, ry2 = ry * ry
        let limit = rx2 * ry2
        let core = (limit * 55) / 100
        if ry < 0 { return }
        for dy in -ry...ry {
            let y = cy + dy
            if y < 0 || y >= 480 { continue }
            let rowTerm = dy * dy * rx2
            let row = y * 640
            if rx < 0 { continue }
            for dx in -rx...rx {
                let x = cx + dx
                if x >= 0 && x < 640 {
                    let v = dx * dx * ry2 + rowTerm
                    if v <= limit { blendPixel(row + x, argb(-16381936), v <= core ? alpha : inner) }
                }
            }
        }
    }

    public func drawCursorDiamondBase(_ cx: Int, _ cy: Int, timeMs: Int64) {
        let s = (sin(Double(timeMs) * 0.009) + 1.0) * 0.5
        let pulse = Int(55.0 * s) + 105
        let edge = s > 0.5 ? argb(-1) : argb(-3722)
        for dy in -16...16 {
            let y = cy + dy
            if y < 0 || y >= 480 { continue }
            let half = (16 - abs(dy)) * 2
            let xEnd = min(639, cx + half + 1)
            var x = max(0, cx - half - 1)
            let row = y * 640
            while x <= xEnd {
                let ax = abs(x - cx)
                if ax > half { blendPixel(row + x, argb(-16249832), 220) }
                else if ax >= half - 3 || abs(dy) >= 15 { blendPixel(row + x, edge, 248) }
                else if ax >= half - 5 { blendPixel(row + x, argb(-16121), 210) }
                else { blendPixel(row + x, argb(-10929), pulse) }
                x += 1
            }
        }
    }

    public func drawCursorBracketsOverlay(_ cx: Int, _ cy: Int, timeMs: Int64) {
        let o = Int((sin(Double(timeMs) * 0.009) * 1.5).rounded(.toNearestOrAwayFromZero))
        let corners: [[Int]] = [
            [cx, cy - 16 - o, 1, 1],
            [cx, cy + 16 + o, 1, -1],
            [cx - 32 - o * 2, cy, 1, 1],
            [cx + 32 + o * 2, cy, -1, 1]
        ]
        let fg = argb(-115), bg = argb(-16117990)
        for k in 0..<2 {
            let px = corners[k][0], py = corners[k][1], dir = corners[k][3]
            for i in 0...5 {
                let y = i * dir + py
                let dx = i * 2
                plotCursorTick(px - dx, y, fg, bg)
                plotCursorTick(px - dx - 1, y, fg, bg)
                plotCursorTick(px + dx, y, fg, bg)
                plotCursorTick(px + dx + 1, y, fg, bg)
            }
        }
        for k in 2..<4 {
            let px = corners[k][0], py = corners[k][1], dir = corners[k][2]
            for i in 0...5 {
                let x = i * 2 * dir + px
                let y1 = py - i
                plotCursorTick(x, y1, fg, bg)
                plotCursorTick(x + dir, y1, fg, bg)
                let y2 = py + i
                plotCursorTick(x, y2, fg, bg)
                plotCursorTick(x + dir, y2, fg, bg)
            }
        }
    }

    private func plotCursorTick(_ x: Int, _ y: Int, _ color: UInt32, _ shadow: UInt32) {
        if x < 1 || x >= 639 || y < 1 || y >= 479 { return }
        fb[(y + 1) * 640 + x] = shadow
        fb[y * 640 + x] = color
    }

    @inline(__always)
    public func blendPixel(_ index: Int, _ color: UInt32, _ alpha: Int) {
        let d = Int(fb[index])
        let c = Int(color)
        let ia = 255 - alpha
        let r = ((((c >> 16) & 255) * alpha) + (((d >> 16) & 255) * ia)) >> 8
        let g = ((((c >> 8) & 255) * alpha) + (((d >> 8) & 255) * ia)) >> 8
        let b = (((c & 255) * alpha) + ((d & 255) * ia)) >> 8
        fb[index] = UInt32(b | (r << 16) | (g << 8)) | 0xFF00_0000
    }

    public func applyFadeOverlay(_ fade: Float) { applyPaletteAndFade(1, 1, 1, 0, fade) }

    public func applyPaletteAndFade(_ pr: Float, _ pg: Float, _ pb: Float, _ white: Float, _ fade: Float) {
        let palette = abs(pr - 1) > 0.01 || abs(pg - 1) > 0.01 || abs(pb - 1) > 0.01
        let flash = white > 0.01
        let fading = fade > 0.01
        if !(palette || flash || fading) { return }
        let level = fading ? max(0, min(255, Int((1 - fade) * 255))) : 255
        if level == 0 {
            clear(argb(-16777216))
            return
        }
        let mr = max(0, min(512, Int(pr * 256)))
        let mg = max(0, min(512, Int(pg * 256)))
        let mb = max(0, min(512, Int(pb * 256)))
        let wf = flash ? max(0, min(256, Int(white * 256))) : 0
        for i in 0..<fb.count {
            let p = Int(fb[i])
            var r = (p >> 16) & 255, g = (p >> 8) & 255, b = p & 255
            if palette {
                r = min(255, (r * mr) >> 8)
                g = min(255, (g * mg) >> 8)
                b = min(255, (b * mb) >> 8)
            }
            if wf > 0 {
                r += ((255 - r) * wf) >> 8
                g += ((255 - g) * wf) >> 8
                b += ((255 - b) * wf) >> 8
            }
            if level < 255 {
                r = (r * level) >> 8
                g = (g * level) >> 8
                b = (b * level) >> 8
            }
            fb[i] = UInt32(b | (r << 16) | (g << 8)) | 0xFF00_0000
        }
    }
}
