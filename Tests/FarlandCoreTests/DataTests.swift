import XCTest
@testable import FarlandCore

final class BmpImageTests: XCTestCase {
    /// 4x2 8-bit uncompressed BMP, bottom-up, 2-entry palette (index 0 = blue, 1 = red).
    private func makeBmp8(topDown: Bool = false) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 54 + 1024 + 8)
        b[0] = 66; b[1] = 77
        func put32(_ i: Int, _ v: Int) { for k in 0..<4 { b[i + k] = UInt8((v >> (8 * k)) & 255) } }
        put32(10, 54 + 1024)          // pixel data offset
        put32(14, 40)                 // header size
        put32(18, 4)                  // width
        put32(22, topDown ? -2 : 2)   // height
        b[28] = 8                     // bpp
        put32(30, 0)                  // compression
        put32(46, 2)                  // colors used
        // palette entries are B,G,R,0
        b[54 + 0] = 255; b[54 + 1] = 0; b[54 + 2] = 0       // idx 0: blue
        b[54 + 4] = 0;   b[54 + 5] = 0; b[54 + 6] = 255     // idx 1: red
        let data = 54 + 1024
        // file rows: first row stored = bottom row when bottom-up
        b[data + 0] = 0; b[data + 1] = 0; b[data + 2] = 0; b[data + 3] = 0   // row A: all idx 0
        b[data + 4] = 1; b[data + 5] = 1; b[data + 6] = 1; b[data + 7] = 1   // row B: all idx 1
        return b
    }

    func testDecode8BitBottomUp() throws {
        let img = try XCTUnwrap(BmpImage.decode(makeBmp8()))
        XCTAssertEqual(img.width, 4)
        XCTAssertEqual(img.height, 2)
        XCTAssertEqual(img.argb[0], 0xFFFF0000)        // top row = last stored row = idx 1 = red
        XCTAssertEqual(img.argb[4], 0xFF0000FF)        // bottom row = idx 0 = blue
        XCTAssertEqual(img.topLeftIndex, 1)
    }

    func testDecode8BitTopDown() throws {
        let img = try XCTUnwrap(BmpImage.decode(makeBmp8(topDown: true)))
        XCTAssertEqual(img.argb[0], 0xFF0000FF)        // top row = first stored row
        XCTAssertEqual(img.topLeftIndex, 0)
    }

    func testRejectsGarbage() {
        XCTAssertNil(BmpImage.decode(nil))
        XCTAssertNil(BmpImage.decode([UInt8](repeating: 0, count: 100)))
    }

    func testBlitOpaqueFastPathAndClipping() throws {
        let img = try XCTUnwrap(BmpImage.decode(makeBmp8()))
        var dst = [UInt32](repeating: 0, count: 6 * 4)
        img.blit(&dst, dstW: 6, dstH: 4, dx: 1, dy: 1, sx: 0, sy: 0, w: 4, h: 2,
                 keyIndex: -1, flipH: false, useTopLeft: false, alpha: 255)
        XCTAssertEqual(dst[1 * 6 + 1], 0xFFFF0000)
        XCTAssertEqual(dst[2 * 6 + 4], 0xFF0000FF)
        XCTAssertEqual(dst[0], 0)
        // fully off-screen: no crash, no change
        img.blit(&dst, dstW: 6, dstH: 4, dx: 100, dy: 100, sx: 0, sy: 0, w: 4, h: 2,
                 keyIndex: -1, flipH: false, useTopLeft: false, alpha: 255)
    }

    func testBlitColorKeyAndFlip() throws {
        let img = try XCTUnwrap(BmpImage.decode(makeBmp8()))
        var dst = [UInt32](repeating: 0x11111111, count: 4 * 2)
        // index 1 (red, top row) is transparent
        img.blit(&dst, dstW: 4, dstH: 2, dx: 0, dy: 0, sx: 0, sy: 0, w: 4, h: 2,
                 keyIndex: 1, flipH: true, useTopLeft: false, alpha: 255)
        XCTAssertEqual(dst[0], 0x11111111)
        XCTAssertEqual(dst[4], 0xFF0000FF)
    }

    func testBlitAlphaBlend() throws {
        let img = try XCTUnwrap(BmpImage.decode(makeBmp8(topDown: true)))   // top row blue
        var dst = [UInt32](repeating: 0xFF000000, count: 4 * 2)
        img.blit(&dst, dstW: 4, dstH: 2, dx: 0, dy: 0, sx: 0, sy: 0, w: 4, h: 2,
                 keyIndex: -1, flipH: false, useTopLeft: false, alpha: 128)
        // blue channel: (255*128 + 0*127) >> 8 = 127
        XCTAssertEqual(dst[0] & 255, 127)
        XCTAssertEqual(dst[0] >> 24, 255)
    }
}

final class Fm2MapTests: XCTestCase {
    func testDiamondIndexCoversEveryTileExactlyOnce() {
        for (w, h) in [(1, 1), (2, 2), (3, 2), (2, 3), (5, 4), (8, 8)] {
            let n = w * h + (w - 1) * (h - 1)
            let g = w + h - 1
            var seen = [Int: Int]()
            for gy in 0..<g {
                for gx in 0..<g {
                    let i = Fm2Map.computeDiamondIndex1Based(w, h, gx, gy)
                    if i > 0 && i <= n { seen[i, default: 0] += 1 }
                }
            }
            XCTAssertEqual(seen.count, n, "\(w)x\(h)")
            XCTAssertTrue(seen.values.allSatisfy { $0 == 1 }, "\(w)x\(h)")
        }
    }
}

final class GameDataDefTests: XCTestCase {
    private func magic(aoe: Int, learnLevel: Int = 5, maxRange: Int = 2, mask: Int = 0b11) -> GameData.MagicDef {
        GameData.MagicDef(id: 1, name: "m", shortTag: "", desc: "", learnLevel: learnLevel, mpCost: 3,
                          elemFW: 0, elemWE: 0, elemLD: 0, minRange: 1, maxRange: maxRange,
                          apdName: "", wavName: "", targetSide: 0, aoeType: aoe, learnMask: mask)
    }

    func testAoeRadiusGrowsWithLevel() {
        let m = magic(aoe: 1)
        let u = FarlandCore.Unit()
        u.level = 5;  XCTAssertEqual(m.aoeRadiusFor(u), 0)
        u.level = 15; XCTAssertEqual(m.aoeRadiusFor(u), 1)
        u.level = 25; XCTAssertEqual(m.aoeRadiusFor(u), 2)
        XCTAssertFalse(m.isAoe())
    }

    func testLearnMask() {
        let m = magic(aoe: 0, learnLevel: 5, mask: 0b10)
        XCTAssertFalse(m.canUnitLearn(1, 10))
        XCTAssertTrue(m.canUnitLearn(2, 5))
        XCTAssertFalse(m.canUnitLearn(2, 4))
        XCTAssertFalse(m.canUnitLearn(17, 99))
    }

    func testTownSpotContains() {
        let inn = GameData.FT2_TOWN_SPOTS[0]
        XCTAssertEqual(inn.x1, 468)
        XCTAssertTrue(inn.contains(500, 190))
        XCTAssertFalse(inn.contains(100, 190))
    }

    func testNamedEnemyDisplayName() throws {
        // Report 2026-12-13: FT1 건트 (unitId 15, enemy team) showed as his race name 타이탄 in the unit list.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ft-name-\(UUID().uuidString)")
        let dataDir = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var race = [UInt8](repeating: 0, count: 86 * 2)
        race.replaceSubrange(86..<(86 + 5), with: Array("TITAN".utf8))
        try Data(race).write(to: dataDir.appendingPathComponent("race.dat"))
        let gd = GameData.load(try GameVfs(source: root, cacheDir: nil), hard: false, newData: false)
        let gant = FarlandCore.Unit(); gant.unitId = 15; gant.team = 2; gant.raceId = 1; gant.curHp = 10
        XCTAssertEqual(gant.getDisplayName(gd), "건트")
        let mob = FarlandCore.Unit(); mob.unitId = 10; mob.team = 2; mob.raceId = 1; mob.curHp = 10
        XCTAssertEqual(mob.getDisplayName(gd), "TITAN")          // generic monsters keep the race name
        // Android v1.0.31: the rule is unitId != genericId && unitId < 30, team does not matter — a named
        // NPC on the object team or with a cutscene sheet still shows the character name, and a generic-id
        // unit on an ally team still shows the race name.
        let npc = FarlandCore.Unit(); npc.unitId = 22; npc.team = 7; npc.raceId = 1; npc.curHp = 10
        XCTAssertEqual(npc.getDisplayName(gd), "요크 국왕")
        let posed = FarlandCore.Unit(); posed.unitId = 15; posed.team = 2; posed.raceId = 1; posed.curHp = 10
        posed.customApdName = "char_55v"
        XCTAssertEqual(posed.getDisplayName(gd), "건트")
        let allyMob = FarlandCore.Unit(); allyMob.unitId = 10; allyMob.team = 1; allyMob.raceId = 1; allyMob.curHp = 10
        XCTAssertEqual(allyMob.getDisplayName(gd), "TITAN")
        let oph = FarlandCore.Unit(); oph.unitId = 8; oph.team = 2; oph.raceId = 1; oph.curHp = 10
        XCTAssertEqual(oph.getDisplayName(gd), "오필리아")       // 8 is only the generic id in FT2, named in FT1
    }

    func testNamedDisplayNameFt2GenericId() throws {
        // FT2's generic-enemy id is 8 (FT2.EXE 0x41d1b0): 사라 (4) is named on any team, uid 8 is a mob.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ft2-name-\(UUID().uuidString)")
        let dataDir = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try Data([1, 2, 3]).write(to: dataDir.appendingPathComponent("vsllst.dat"))
        var race = [UInt8](repeating: 0, count: 86 * 2)
        race.replaceSubrange(86..<(86 + 5), with: Array("TITAN".utf8))
        try Data(race).write(to: dataDir.appendingPathComponent("race.dat"))
        let gd = GameData.load(try GameVfs(source: root, cacheDir: nil), hard: false, newData: false)
        XCTAssertEqual(gd.version, .ft2)
        let sara = FarlandCore.Unit(); sara.unitId = 4; sara.team = 2; sara.raceId = 1; sara.curHp = 10
        XCTAssertEqual(sara.getDisplayName(gd), "사라")
        let mob = FarlandCore.Unit(); mob.unitId = 8; mob.team = 0; mob.raceId = 1; mob.curHp = 10
        XCTAssertEqual(mob.getDisplayName(gd), "TITAN")
        let tt = FarlandCore.Unit(); tt.unitId = 10; tt.team = 2; tt.raceId = 1; tt.curHp = 10
        XCTAssertEqual(tt.getDisplayName(gd), "Ｔ.Ｔ.")          // 10 is only the generic id in FT1
    }

    func testStringTableSizes() {
        XCTAssertEqual(GameData.FT1_CHAR_NAMES.count, 30)
        XCTAssertEqual(GameData.FT2_CHAR_NAMES.count, 30)
        XCTAssertEqual(GameData.FT1_STAGE_TITLES.count, 51)
        XCTAssertEqual(GameData.FT2_STAGE_TITLES.count, 18)
        XCTAssertEqual(GameData.FT1_STAGE_OBJECTIVES.count, 50)
    }
}

final class UnitTests: XCTestCase {
    func testSidesAndStatus() {
        let p = FarlandCore.Unit(); p.unitId = 1; p.team = 0; p.curHp = 10
        let e = FarlandCore.Unit(); e.unitId = 20; e.team = 2; e.curHp = 10
        XCTAssertTrue(p.isPlayerControlled())
        XCTAssertTrue(p.isHostileTo(e))
        XCTAssertFalse(p.isSameSide(e))
        e.status = 1
        XCTAssertFalse(e.isAlive())
        XCTAssertEqual(e.getStatusText(), "전투불능")
        XCTAssertEqual(FarlandCore.Unit().getSpriteAssetName(), "char_00a")
    }

    func testBag() {
        let u = FarlandCore.Unit()
        for i in 1...4 { XCTAssertTrue(u.addToBag(i)) }
        XCTAssertFalse(u.addToBag(5))
    }
}

final class SaveDataTests: XCTestCase {
    private func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ft-save-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func fill(_ s: SaveData) {
        s.stageId = 7; s.turn = 12; s.gold = 4321; s.bgmId = 5; s.mapId = 9
        s.flags[0] = 3; s.flags[23] = 77
        s.bagItemIds[0] = 11; s.bagItemCounts[0] = 2
        let u = s.units[0]
        u.unitId = 1; u.raceId = 4; u.level = 20; u.mapX = -3; u.mapY = 8
        u.maxHp = 300; u.curHp = 250; u.baseAtk = -5; u.magics[2] = 9; u.canMove = false
        u.bag[1] = 6
        s.units[1].unitId = 2
        s.units[1].visible = false
        s.eventVars[3] = 42
        s.completedEvents.insert("intro")
        s.completedEvents.insert("한글")
        s.townCheckpoint = true
        s.townAccessMask = 0x1234
        s.hasCheckpoint = true
    }

    func testRoundTripFT1() throws {
        let dir = tempDir()
        let s = SaveData(); fill(s)
        XCTAssertTrue(s.saveToSlot(dir, 3, .ft1))
        let l = try XCTUnwrap(SaveData.loadFromSlot(dir, nil, 3, .ft1))
        XCTAssertEqual(l.stageId, 7)
        XCTAssertEqual(l.turn, 12)
        XCTAssertEqual(l.gold, 4321)
        XCTAssertEqual(l.bgmId, 5)
        XCTAssertEqual(l.mapId, 9)
        XCTAssertEqual(l.flags[23], 77)
        XCTAssertEqual(l.bagItemIds[0], 11)
        XCTAssertEqual(l.units[0].mapX, -3)
        XCTAssertEqual(l.units[0].baseAtk, -5)
        XCTAssertEqual(l.units[0].magics[2], 9)
        XCTAssertFalse(l.units[0].canMove)
        XCTAssertEqual(l.units[0].bag[1], 6)
        XCTAssertEqual(l.eventVars[3], 42)
        XCTAssertEqual(Array(l.completedEvents), ["intro", "한글"])
        XCTAssertTrue(l.townCheckpoint)
        XCTAssertEqual(l.townAccessMask, 0x1234)
        XCTAssertTrue(l.hasCheckpoint)
        let info = SaveData.listSlots(dir, nil, .ft1)
        XCTAssertTrue(info[3].exists)
        XCTAssertEqual(info[3].stageId, 7)
        XCTAssertEqual(info[3].gold, 4321)
        XCTAssertFalse(info[4].exists)
    }

    func testLoadRebuildsTurnHeldByStatus() throws {
        // Report 2026-12-13: curing after a mid-turn load must restore that turn's move/action.
        let dir = tempDir()
        let s = SaveData(); fill(s)
        let u = s.units[0]
        u.team = 0; u.status = 3; u.canMove = false; u.canAct = false   // asleep, held this turn
        XCTAssertTrue(s.saveToSlot(dir, 1, .ft1))
        let l = try XCTUnwrap(SaveData.loadFromSlot(dir, nil, 1, .ft1))
        XCTAssertTrue(l.units[0].turnHeldByStatus)
        XCTAssertFalse(l.units[1].turnHeldByStatus)
    }

    func testRoundTripFT2() throws {
        let dir = tempDir()
        let s = SaveData(); fill(s)
        s.episodeComment = "아트랏트"
        s.savedEventLabel = "outfield"
        s.ft2ExpPool = 99
        s.townTimeOfDay = 2
        s.flags[3] = 7      // header flags 0..<25 round-trip normally
        s.flags[30] = 5     // flags 25..<50 live in the FT2 tail, which is kept as raw bytes on load
        XCTAssertTrue(s.saveToSlot(dir, 0, .ft2))
        let l = try XCTUnwrap(SaveData.loadFromSlot(dir, nil, 0, .ft2))
        XCTAssertEqual(l.episodeComment, "아트랏트")
        XCTAssertEqual(l.savedEventLabel, "outfield")
        XCTAssertEqual(l.ft2ExpPool, 99)
        XCTAssertEqual(l.townTimeOfDay, 2)
        XCTAssertEqual(l.flags[3], 7)
        XCTAssertEqual(l.flags[30], 0)                                    // like Java: not copied into `flags`...
        XCTAssertEqual(Bytes.u16(try XCTUnwrap(l.ft2ExtraTail), 30 * 2), 5)   // ...but preserved in the raw tail
        XCTAssertEqual(l.ft2ExtraTail?.count, SaveData.FT2_EXTRA_SIZE - 12)   // 180 minus the 12-byte (size, expPool, timeOfDay) header
        XCTAssertEqual(l.turn, 12)
        XCTAssertEqual(l.mapId, 9)
    }

    func testSlotFileName() {
        XCTAssertEqual(SaveData.getSlotFile(URL(fileURLWithPath: "/x"), 7).lastPathComponent, "SAVE07.DAT")
    }

    func testMissingSlotIsNil() {
        XCTAssertNil(SaveData.loadFromSlot(tempDir(), nil, 1, .ft1))
    }
}

final class JavaDataStreamTests: XCTestCase {
    func testModifiedUtf8RoundTrip() throws {
        var w = JavaDataWriter()
        w.writeUTF("abc가\u{0}")
        var r = JavaDataReader(w.bytes, 0)
        XCTAssertEqual(try r.readUTF(), "abc가\u{0}")
        XCTAssertEqual(r.available, 0)
    }

    func testBigEndianInts() throws {
        var w = JavaDataWriter()
        w.writeInt(-2)
        w.writeLong(0x0102030405060708)
        XCTAssertEqual(Array(w.bytes[0..<4]), [0xFF, 0xFF, 0xFF, 0xFE])
        var r = JavaDataReader(w.bytes, 0)
        XCTAssertEqual(try r.readInt(), -2)
        XCTAssertEqual(try r.readLong(), 0x0102030405060708)
        XCTAssertThrowsError(try r.readInt())
    }
}
