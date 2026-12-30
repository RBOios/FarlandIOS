// Port of com.ftport.core.data.Fm2Map
// Java out-parameter arrays (int[] out) became tuple returns.

import Foundation

public final class Fm2Map {
    /// Framebuffer size from SoftwareRenderer.FB_W / FB_H (moved to the Render module in step 3).
    public static let fbW = 640
    public static let fbH = 480

    public struct TilePart {
        public let bmpIndex: Int
        public let layerPass: Int
        public let srcLeft: Int, srcTop: Int, srcRight: Int, srcBottom: Int
        public let offX: Int, offY: Int
    }

    public final class Tile {
        public let height: Int
        public let blockA: Int
        public let blockB: Int
        public let terrain: Int
        public let parts: [TilePart]
        /// Pixel bounds of every part relative to the tile anchor (Java `Tile.minDx` etc.), seeded with
        /// the 64x32 ground diamond so a part-less tile still has its diamond.
        public let minDx: Int, minDy: Int, maxDx: Int, maxDy: Int
        init(height: Int, blockA: Int, blockB: Int, terrain: Int, parts: [TilePart]) {
            self.height = height; self.blockA = blockA; self.blockB = blockB
            self.terrain = terrain; self.parts = parts
            var x0 = 0, y0 = 0, x1 = 64, y1 = 32
            for p in parts {
                x0 = min(x0, p.offX)
                y0 = min(y0, p.offY)
                x1 = max(x1, p.offX + p.srcRight - p.srcLeft)
                y1 = max(y1, p.offY + p.srcBottom - p.srcTop)
            }
            minDx = x0; minDy = y0; maxDx = x1; maxDy = y1
        }
        public func isWalkableBase() -> Bool { blockA == 0 && blockB == 0 && terrain > 0 }

        /// True when no part of this tile can reach the frame (Java `Tile.offScreen`). FT2 STAGE26 hangs
        /// its four 480x368 ground sheets on single anchor tiles, so fixed culling margins dropped whole
        /// quarters of the field; the overview chunk sweep uses this since Android v1.0.44.
        public func offScreen(_ tx: Int, _ ty: Int, _ fbW: Int, _ fbH: Int) -> Bool {
            tx + maxDx < 0 || tx + minDx > fbW || ty + maxDy < 0 || ty + minDy > fbH
        }
    }

    public let mapId: Int
    public let w: Int
    public let h: Int
    public let gridSize: Int
    public let bgBmpName: String
    public let layerBmpNames: [String]
    public let bgBmp: BmpImage?
    /// Android v1.0.47: some FT2 maps reference their animated sea or cloud sheets outside the FM2 layer list.
    public let seaFrames: [BmpImage]?
    public let stormSky: Bool
    /// Android v1.0.53: FT2 STAGE54 minecart live-scrolling sheets (St54D valley, St54C trestle, St54B wheels).
    public let mineValley: BmpImage?
    public let mineTrestle: BmpImage?
    public let mineWheel: BmpImage?
    public let layerBmps: [BmpImage?]
    public let tiles: [Tile?]
    public let gridToTile: [Int]

    public let originX: Int
    public let originY: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let bgScrollX: Int, bgScrollY: Int, bgOffTileX: Int, bgOffTileY: Int
    public let boundMinX: Int, boundMinY: Int, boundMaxX: Int, boundMaxY: Int
    public let camMinX: Int, camMinY: Int, camMaxX: Int, camMaxY: Int
    public let hasExplicitCamBounds: Bool

    private init(mapId: Int, w: Int, h: Int, bgBmpName: String, layerBmpNames: [String],
                 bgBmp: BmpImage?, seaFrames: [BmpImage]? = nil, stormSky: Bool = false,
                 mineValley: BmpImage? = nil, mineTrestle: BmpImage? = nil, mineWheel: BmpImage? = nil,
                 layerBmps: [BmpImage?], tiles: [Tile?], gridToTile: [Int], hdr: [Int]) {
        self.mapId = mapId
        self.w = w
        self.h = h
        let grid = (w + h) - 1
        self.gridSize = grid
        self.bgBmpName = bgBmpName
        self.layerBmpNames = layerBmpNames
        self.bgBmp = bgBmp
        self.seaFrames = seaFrames
        self.stormSky = stormSky
        self.mineValley = mineValley
        self.mineTrestle = mineTrestle
        self.mineWheel = mineWheel
        self.layerBmps = layerBmps
        self.tiles = tiles
        self.gridToTile = gridToTile

        // Java Integer.MIN_VALUE / MAX_VALUE
        var maxX = Int(Int32.min), maxY = Int(Int32.min)
        var minX = Int(Int32.max), minY = Int(Int32.max)
        for gy in 0..<max(0, grid) {
            for gx in 0..<max(0, grid) {
                if gx >= 0 && gy >= 0 && gx < grid && gy < grid {
                    let ti = gridToTile[gy * grid + gx]
                    if ti >= 0, let tile = tiles[ti] {
                        let px = (gx - gy) * 32
                        let py = ((gx + gy) * 16) - (tile.height * 8)
                        minX = min(minX, px - 32)
                        maxX = max(maxX, px + 32)
                        minY = min(minY, py - 32)
                        maxY = max(maxY, py + 32)
                        for part in tile.parts {
                            let pw = part.srcRight - part.srcLeft
                            let ph = part.srcBottom - part.srcTop
                            minX = min(minX, part.offX + px)
                            maxX = max(maxX, part.offX + px + pw)
                            minY = min(minY, part.offY + py)
                            maxY = max(maxY, part.offY + py + ph)
                        }
                    }
                }
            }
        }
        if minX == Int(Int32.max) {
            maxX = Fm2Map.fbW
            maxY = Fm2Map.fbH
            minX = 0
            minY = 0
        }
        let ox = (-minX) + 64
        let oy = (-minY) + 80
        let pw = max(Fm2Map.fbW, (maxX - minX) + 128)
        let ph = max(Fm2Map.fbH, (maxY - minY) + 160)
        originX = ox
        originY = oy
        pixelWidth = pw
        pixelHeight = ph
        bgScrollX = hdr[0]; bgScrollY = hdr[1]; bgOffTileX = hdr[2]; bgOffTileY = hdr[3]
        boundMinX = hdr[4]; boundMinY = hdr[5]; boundMaxX = hdr[6]; boundMaxY = hdr[7]

        let x0 = ((hdr[4] - hdr[5]) * 32) + ox
        let y0 = ((hdr[4] + hdr[5]) * 16) + oy
        let x1 = ((hdr[6] - hdr[7]) * 32) + ox
        let y1 = ((hdr[6] + hdr[7]) * 16) + oy
        if x1 - x0 < 320 || y1 - y0 < 240 {
            camMinX = 0; camMinY = 0; camMaxX = pw; camMaxY = ph
            hasExplicitCamBounds = false
        } else {
            camMinX = x0; camMinY = y0; camMaxX = x1; camMaxY = y1
            hasExplicitCamBounds = true
        }
    }

    // MARK: - load

    public static func load(_ vfs: GameVfs, _ mapId: Int) -> Fm2Map? {
        guard let d = vfs.readDecompressed(String(format: "map/stage%02ld.map", mapId)) else { return nil }
        if d.count < 64 || d[0] != 70 || d[1] != 77 || d[2] != 50 || d[3] != 0 { return nil }

        let mw = Bytes.s32(d, 4)
        let mh = Bytes.s32(d, 8)
        let layerCount = Bytes.s32(d, 12)
        let bgName = cleanMapBmpName(TextCodec.decodeAsciiZ(d, 16, 16))
        var hdr = [Int](repeating: 0, count: 8)
        for k in 0..<8 { hdr[k] = Bytes.s32(d, k * 4 + 32) }

        let nLayers = max(0, layerCount)
        var layerNames = [String](repeating: "", count: nLayers)
        var tableBase = 64
        for k in 0..<max(0, layerCount) {
            layerNames[k] = cleanMapBmpName(TextCodec.decodeAsciiZ(d, tableBase, 16))
            tableBase += 16
        }

        let tileCount = max(0, (mw * mh) + ((mw - 1) * (mh - 1)))
        var tiles = [Tile?](repeating: nil, count: tileCount)
        var ti = 0
        while ti < tileCount {
            let entry = ti * 4 + tableBase
            if entry + 4 > d.count { break }
            let off = Bytes.s32(d, entry)
            if off >= 0 && off + 6 <= d.count {
                var p = off + 6
                let height = Bytes.s16(d, off)
                let blockA = Bytes.u8(d, off + 2)
                let blockB = Bytes.u8(d, off + 3)
                let terrain = Bytes.u8(d, off + 4)
                let partCount = Bytes.u8(d, off + 5)
                var parts: [TilePart] = []
                parts.reserveCapacity(partCount)
                for _ in 0..<partCount {
                    let next = p + 14
                    if next > d.count {
                        parts.append(TilePart(bmpIndex: 0, layerPass: 0, srcLeft: 0, srcTop: 0,
                                              srcRight: 0, srcBottom: 0, offX: 0, offY: 0))
                    } else {
                        parts.append(TilePart(bmpIndex: Bytes.u8(d, p), layerPass: Bytes.u8(d, p + 1),
                                              srcLeft: Bytes.s16(d, p + 2), srcTop: Bytes.s16(d, p + 4),
                                              srcRight: Bytes.s16(d, p + 6), srcBottom: Bytes.s16(d, p + 8),
                                              offX: Bytes.s16(d, p + 10), offY: Bytes.s16(d, p + 12)))
                        p = next
                    }
                }
                tiles[ti] = Tile(height: height, blockA: blockA, blockB: blockB, terrain: terrain, parts: parts)
            }
            ti += 1
        }

        let grid = (mw + mh) - 1
        var gridToTile = [Int](repeating: -1, count: max(0, grid * grid))
        if grid > 0 {
            for gy in 0..<grid {
                for gx in 0..<grid {
                    let idx = computeDiamondIndex1Based(mw, mh, gx, gy)
                    gridToTile[gy * grid + gx] = (idx <= 0 || idx > tileCount) ? -1 : idx - 1
                }
            }
        }

        var bg: BmpImage? = bgName.isEmpty ? nil : loadMapBmp(vfs, bgName)
        // Android v1.0.47: FT2 sea maps (33/42/48/57) animate six 340x170 sheets and the
        // storm map (St35A layer) composes its cloud horizon from St35B; neither is in the FM2 layers.
        var seaFrames: [BmpImage]? = nil
        var stormSky = false
        if bgName.isEmpty && vfs.version == .ft2 {
            if mapId == 33 || mapId == 42 || mapId == 48 || mapId == 57 {
                let first: UInt8 = mapId == 57 ? 70 : 67   // 'F' / 'C'
                var frames: [BmpImage] = []
                for i in 0..<6 {
                    let name = "St\(mapId)\(Character(UnicodeScalar(first + UInt8(i)))).bmp"
                    if let b = loadMapBmp(vfs, name), b.width == 340, b.height == 170 { frames.append(b) }
                }
                if !frames.isEmpty {
                    seaFrames = frames
                    bg = frames[0]
                }
            } else if layerNames.count == 1 && layerNames[0].lowercased() == "st35a.bmp" {
                bg = BmpImage.stormBackdrop(loadMapBmp(vfs, "St35B.bmp"))
                stormSky = bg != nil
            }
        }
        // Android v1.0.53: STAGE54 defines the cart only. Its separate canyon, trestle, and animated
        // wheel sheets have no FM2 layers and scroll live (FT2.EXE 0x43320c); the composed backdrop
        // stays as bgBmp for the overview, pinned to the camera origin.
        var mineValley: BmpImage? = nil
        var mineTrestle: BmpImage? = nil
        var mineWheel: BmpImage? = nil
        if mapId == 54 && bg == nil && vfs.version == .ft2
            && layerNames.count == 1 && layerNames[0].lowercased() == "st54a.bmp" {
            mineValley = loadMapBmp(vfs, "St54D.bmp")
            mineTrestle = loadMapBmp(vfs, "St54C.bmp")
            mineWheel = loadMapBmp(vfs, "St54B.bmp")
            bg = BmpImage.mineBackdrop(mineValley, mineTrestle)
            if bg != nil {
                hdr[2] = 0
                hdr[3] = 0
            }
        }
        var layerBmps = [BmpImage?](repeating: nil, count: nLayers)
        for k in 0..<nLayers { layerBmps[k] = loadMapBmp(vfs, layerNames[k]) }

        return Fm2Map(mapId: mapId, w: mw, h: mh, bgBmpName: bgName, layerBmpNames: layerNames,
                      bgBmp: bg, seaFrames: seaFrames, stormSky: stormSky,
                      mineValley: mineValley, mineTrestle: mineTrestle, mineWheel: mineWheel,
                      layerBmps: layerBmps, tiles: tiles, gridToTile: gridToTile, hdr: hdr)
    }

    private static func cleanMapBmpName(_ s: String) -> String {
        let t = TextCodec.javaTrim(s)
        let lower = Array(t.lowercased().utf16)
        let pat = Array(".bmp".utf16)
        if lower.count >= pat.count {
            for i in 0...(lower.count - pat.count) where Array(lower[i..<(i + pat.count)]) == pat {
                let u = Array(t.utf16)
                return String(decoding: u[0..<min(u.count, i + 4)], as: UTF16.self)
            }
        }
        return t
    }

    private static func loadMapBmp(_ vfs: GameVfs, _ name: String) -> BmpImage? {
        if name.isEmpty { return nil }
        guard let raw = vfs.readDecompressed("map/" + name) ?? vfs.readDecompressed("bmp/" + name) else { return nil }
        return BmpImage.decode(raw)
    }

    public static func computeDiamondIndex1Based(_ w: Int, _ h: Int, _ gx: Int, _ gy: Int) -> Int {
        let cap = (min(w, h) * 2) - 1
        let sum = gx + gy
        let wm1 = w - 1
        if sum < wm1 || sum > ((h * 2) + w) - 3 || abs(gx - gy) > wm1 { return 0 }
        var acc = 1
        var k = 0
        while k < gx {
            acc += min((min((((w + h) - 1) - k) - 1, k) * 2) + 1, cap)
            k += 1
        }
        let within = gx >= w ? (wm1 - gx) + gy : sum - wm1
        return acc + within
    }

    // MARK: - queries

    public func inBounds(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < gridSize && y < gridSize && gridToTile[y * gridSize + x] >= 0
    }

    public func getTile(_ x: Int, _ y: Int) -> Tile? {
        if x < 0 || y < 0 || x >= gridSize || y >= gridSize { return nil }
        let i = gridToTile[y * gridSize + x]
        return i < 0 ? nil : tiles[i]
    }

    public func getTileHeight(_ x: Int, _ y: Int) -> Int {
        getTile(x, y)?.height ?? 0
    }

    /// Java: tileToMapPixel(x, y, int[] out) -> out[0], out[1]
    public func tileToMapPixel(_ x: Int, _ y: Int) -> (x: Int, y: Int) {
        let px = ((x - y) * 32) + originX
        var py = ((x + y) * 16) + originY
        if let t = getTile(x, y) { py -= t.height * 8 }
        return (px, py)
    }

    /// Java: mapPixelToTile(px, py, int[] out) -> Bool + out[0], out[1]
    public func mapPixelToTile(_ px: Int, _ py: Int) -> (x: Int, y: Int)? {
        mapPixelToTile(px, py, terrainOnly: false)
    }

    /// Java: mapPixelToTile(px, py, out, boolean z). `terrainOnly` (z) skips tiles whose terrain is 0 (non-walkable ground),
    /// which the touch picker tries first so taps land on real floor before falling back to any tile.
    public func mapPixelToTile(_ px: Int, _ py: Int, terrainOnly: Bool) -> (x: Int, y: Int)? {
        var diag = (gridSize * 2) - 2
        while diag >= 0 {
            for gx in 0..<max(0, gridSize) {
                let gy = diag - gx
                if gy >= 0 && gy < gridSize, let tile = getTile(gx, gy), tile.blockA == 0, !terrainOnly || tile.terrain != 0 {
                    let dx = abs(px - (((gx - gy) * 32) + originX))
                    let dy = abs(py - ((((gx + gy) * 16) + originY) - (tile.height * 8)))
                    if dx + dy * 2 <= 32 { return (gx, gy) }
                }
            }
            diag -= 1
        }
        return nil
    }

    /// Test seam (not used by the game): a synthetic `grid` x `grid` map. `tile(x, y)` returns nil for holes.
    /// `mapId` / `bgBmpName` / `bgBmp` / `hdr` default to the old empty-background map; the v1.0.43/44
    /// overview tests pass a backdrop and header to reach the projection paths.
    static func synthetic(grid g: Int, layerBmps: [BmpImage?] = [], mapId: Int = 0, bgBmpName: String = "",
                          bgBmp: BmpImage? = nil, seaFrames: [BmpImage]? = nil, stormSky: Bool = false,
                          mineValley: BmpImage? = nil, mineTrestle: BmpImage? = nil, mineWheel: BmpImage? = nil,
                          hdr: [Int] = [Int](repeating: 0, count: 8),
                          _ tile: (Int, Int) -> Tile?) -> Fm2Map {
        var tiles: [Tile?] = []
        var index = [Int](repeating: -1, count: g * g)
        for y in 0..<g {
            for x in 0..<g {
                if let t = tile(x, y) {
                    index[y * g + x] = tiles.count
                    tiles.append(t)
                }
            }
        }
        return Fm2Map(mapId: mapId, w: g, h: 1, bgBmpName: bgBmpName, layerBmpNames: [], bgBmp: bgBmp,
                      seaFrames: seaFrames, stormSky: stormSky,
                      mineValley: mineValley, mineTrestle: mineTrestle, mineWheel: mineWheel,
                      layerBmps: layerBmps, tiles: tiles, gridToTile: index, hdr: hdr)
    }
}
