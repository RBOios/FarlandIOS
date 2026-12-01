import XCTest
@testable import FarlandCore

/// Optional: runs only when you point it at the real game data on your own machine.
///   FT1_ZIP=/path/FT1_Win_260819.zip FT2_ZIP=/path/FT2_Win_261004.zip swift test --filter RealDataSmokeTests
/// Skipped in CI (the game data is never committed).
final class RealDataSmokeTests: XCTestCase {
    private func check(envKey: String, expected: GameVfs.GameVersion) throws {
        guard let path = ProcessInfo.processInfo.environment[envKey] else {
            throw XCTSkip("\(envKey) not set")
        }
        let url = URL(fileURLWithPath: path)
        XCTAssertEqual(GameVfs.probeSource(url), expected)

        let vfs = try GameVfs(source: url, cacheDir: nil)
        XCTAssertEqual(vfs.version, expected)
        XCTAssertGreaterThan(vfs.fileCount, 3000)

        // Every entry must inflate to its declared size (also exercises SZDD on all .bmp).
        var szddCount = 0
        for p in vfs.listFiles("", nil) {
            let raw = try XCTUnwrap(vfs.readRaw(p), "readRaw failed: \(p)")
            if SzddDecompressor.isSzdd(raw) {
                szddCount += 1
                let declared = Bytes.s32(raw, 10)
                XCTAssertEqual(SzddDecompressor.decompress(raw).count, declared, p)
            }
        }
        XCTAssertGreaterThan(szddCount, 900)   // FT1: 980, FT2: 1078 in the reference archives

        // Step 2: data layer.
        let gd = GameData.load(vfs, hard: false, newData: false)
        XCTAssertGreaterThan(gd.races.count, 60)
        XCTAssertGreaterThan(gd.items.count, 100)
        XCTAssertGreaterThan(gd.magics.count, 50)
        XCTAssertFalse(gd.openingText.isEmpty)

        var maps = 0
        for p in vfs.listFiles("map", ".map") {
            let name = (p as NSString).lastPathComponent          // stageNN.map
            guard let n = Int(name.dropFirst(5).prefix(2)) else { continue }
            let m = try XCTUnwrap(Fm2Map.load(vfs, n), p)
            XCTAssertGreaterThan(m.pixelWidth, 0)
            maps += 1
        }
        XCTAssertGreaterThan(maps, 30)

        var sprites = 0
        for p in vfs.listFiles("sprite", ".apd") {
            let a = try XCTUnwrap(ApdSprite.load(vfs, p), p)
            sprites += 1
        }
        XCTAssertGreaterThan(sprites, 100)
    }

    func testFT1() throws { try check(envKey: "FT1_ZIP", expected: .ft1) }
    func testFT2() throws { try check(envKey: "FT2_ZIP", expected: .ft2) }
}


/// Step 3: the first visual milestone, checked headlessly on real data.
final class RealDataRenderSmokeTests: XCTestCase {
    private func run(_ envKey: String) throws {
        guard let path = ProcessInfo.processInfo.environment[envKey] else { throw XCTSkip("\(envKey) not set") }
        let vfs = try GameVfs(source: URL(fileURLWithPath: path), cacheDir: nil)
        let r = SoftwareRenderer()

        let title = try XCTUnwrap(BmpImage.decode(vfs.readDecompressed("bmp/title.bmp")))
        r.renderTitle(title, fade: 0)
        XCTAssertGreaterThan(Set(r.fb).count, 16, "title should not be a flat colour")

        var rendered = 0
        for p in vfs.listFiles("map", ".map") {
            let name = (p as NSString).lastPathComponent
            guard let id = Int(name.dropFirst(5).dropLast(4)), let map = Fm2Map.load(vfs, id) else { continue }
            r.renderMap(map, camX: max(map.camMinX, map.originX - 320), camY: max(map.camMinY, map.originY))
            XCTAssertGreaterThan(Set(r.fb).count, 4, "map \(id) rendered flat")
            rendered += 1
            if rendered >= 12 { break }
        }
        XCTAssertGreaterThan(rendered, 0)
    }
    func testFT1() throws { try run("FT1_ZIP") }
    func testFT2() throws { try run("FT2_ZIP") }
}

/// Pathfinder sanity on real maps: for each map, a synthetic player unit on every walkable tile must
/// reach itself, never exceed its move points, and every reachable tile must have a connected path.
final class RealDataPathfinderTests: XCTestCase {
    func testMoveRangeInvariantsOnRealMaps() throws {
        if ProcessInfo.processInfo.environment["FT1_ZIP"] == nil && ProcessInfo.processInfo.environment["FT2_ZIP"] == nil {
            throw XCTSkip("FT1_ZIP / FT2_ZIP not set")
        }
        for key in ["FT1_ZIP", "FT2_ZIP"] {
            guard let path = ProcessInfo.processInfo.environment[key] else { continue }
            let vfs = try GameVfs(source: URL(fileURLWithPath: path), cacheDir: nil)
            let gd = GameData.load(vfs, hard: false, newData: false)
            for id in 1...20 {
                guard let map = Fm2Map.load(vfs, id) else { continue }
                var tried = 0
                outer: for y in 0..<map.gridSize { for x in 0..<map.gridSize {
                    guard let t = map.getTile(x, y), t.blockA == 0, t.terrain > 0 else { continue }
                    let u = FarlandCore.Unit()
                    u.unitId = 1; u.curHp = 10; u.maxHp = 10; u.mapX = x; u.mapY = y; u.raceId = 1
                    let mm = Pathfinder.computeMoveRange(map, gd, u, [u])
                    XCTAssertTrue(mm.canReach(x, y), "\(key) map \(id) start not reachable")
                    for tile in mm.reachableTiles {
                        XCTAssertLessThanOrEqual(mm.cost[tile[1] * map.gridSize + tile[0]], u.getMovePoints(gd))
                        let p = mm.getPath(tile[0], tile[1])
                        XCTAssertEqual(p.first, [x, y])
                        XCTAssertEqual(p.last, tile)
                        for (a, b) in zip(p, p.dropFirst()) { XCTAssertEqual(Pathfinder.manhattan(a[0], a[1], b[0], b[1]), 1) }
                    }
                    tried += 1
                    if tried >= 5 { break outer }
                } }
            }
        }
    }
}
