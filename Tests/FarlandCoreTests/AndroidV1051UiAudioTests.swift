import XCTest
@testable import FarlandCore

/// Android v1.0.49~v1.0.51 transplant, UI/audio/VFS branch (iOS 0.9.20).
/// v1.0.49: equipment/shop description boxes, giveFromUnitBag absent-ally guard,
///          voice normalization thresholds (the voicePlayGen/stopVoice race itself lives in
///          App/IosAudio, which FarlandCoreTests cannot reach).
/// v1.0.50: original join order, shop sell quantity panel + bulk sell, _inmm.ini track
///          mapping, non-looping BGM table, EventScript restart BGM fallback.
///          (stopVoice/stopLoopSfx separation also lives in App/IosAudio.)
/// v1.0.51: no UI/audio/VFS changes (renderer/combat branch).
final class AndroidV1051UiAudioTests: XCTestCase {

    // MARK: - synthetic world

    /// FT1 folder: race 1, item 1 = consumable "Herb" (100G), item 2 = weapon "Sword"
    /// (200G, ATK+5, equippable by unit 1). Extra files merge over the defaults.
    private func makeWorld(extraFiles: [String: [UInt8]] = [:]) throws -> (GameEngine, CustomUi) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-v1051-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        func put16(_ b: inout [UInt8], _ off: Int, _ v: Int) {
            b[off] = UInt8(truncatingIfNeeded: v)
            b[off + 1] = UInt8(truncatingIfNeeded: v >> 8)
        }
        func putName(_ b: inout [UInt8], _ off: Int, _ name: String) {
            for (i, ch) in Array(name.utf8).enumerated() { b[off + i] = ch }
        }
        var race = [UInt8](repeating: 0, count: 86 * 2)
        putName(&race, 86, "Hero")
        put16(&race, 86 + 22, 50)       // baseHp
        put16(&race, 86 + 26, 20)       // baseMp
        var item = [UInt8](repeating: 0, count: 56 * 3)
        putName(&item, 56, "Herb")
        put16(&item, 56 + 20, 100)      // price
        put16(&item, 56 + 20 + 13 * 2, 3)   // category consumable
        putName(&item, 112, "Sword")
        put16(&item, 112 + 20, 200)     // price
        put16(&item, 112 + 20 + 3 * 2, 5)   // atkBonus
        put16(&item, 112 + 20 + 17 * 2, 1)  // equipMask: unit 1 only
        var files: [String: [UInt8]] = [
            "data/event01.dat": [0],
            "data/race.dat": race,
            "data/item.dat": item,
        ]
        for (k, v) in extraFiles { files[k] = v }
        for (path, bytes) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(bytes).write(to: url)
        }
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        e.vfs = try GameVfs(source: root, cacheDir: nil)
        e.data = GameData.load(e.vfs!, hard: false, newData: false)
        let ui = CustomUi(e)
        e.ui = ui
        return (e, ui)
    }

    private func unit(_ e: GameEngine, slot: Int, id: Int, team: Int = 0) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot; u.unitId = id; u.team = team; u.raceId = 1; u.level = 1
        u.maxHp = 30; u.curHp = 30; u.maxMp = 8; u.curMp = 8; u.visible = true
        e.units[slot] = u
        return u
    }

    // MARK: - v1.0.50 join order

    func testPartyJoinOrderRank() {
        // FT1: 레온1 랄프2 브라이언4 팜6 마시아5 카린3 오필리아7 T.T.9 루루8
        let ft1 = [1, 2, 4, 6, 5, 3, 7, 9, 8].map { CustomUi.partyJoinOrderRank(false, $0) }
        XCTAssertEqual(ft1, [0, 1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(CustomUi.partyJoinOrderRank(false, 42), 142)   // unknown hero sorts last
        // FT2 join order is unitId order.
        XCTAssertEqual((1...7).map { CustomUi.partyJoinOrderRank(true, $0) }, [1, 2, 3, 4, 5, 6, 7])
    }

    func testPartyHeroesAndUnitSheetFollowJoinOrder() throws {
        let (e, ui) = try makeWorld()
        // Slots deliberately scrambled against join order.
        _ = unit(e, slot: 0, id: 8)     // 루루 (last)
        _ = unit(e, slot: 1, id: 3)     // 카린
        _ = unit(e, slot: 2, id: 5)     // 마시아
        _ = unit(e, slot: 3, id: 1)     // 레온 (first)
        _ = unit(e, slot: 4, id: 6)     // 팜
        XCTAssertEqual(ui.getPartyHeroes().map { $0.unitId }, [1, 6, 5, 3, 8])

        _ = unit(e, slot: 12, id: 30, team: 2)   // enemy
        _ = unit(e, slot: 11, id: 20, team: 1)   // NPC ally
        _ = unit(e, slot: 13, id: 31, team: 2)   // enemy
        ui.openUnitSheet()
        XCTAssertEqual(ui.sheetUnits.map { $0.unitId }, [1, 6, 5, 3, 8, 20, 30, 31])
    }

    // MARK: - v1.0.49 giveFromUnitBag absent-ally guard

    func testGiveFromUnitBagSkipsInvisibleAndCharmedAlliesInBattle() throws {
        let (e, ui) = try makeWorld()
        let giver = unit(e, slot: 0, id: 1)
        giver.bag[0] = 2
        let hidden = unit(e, slot: 1, id: 2)          // kidnapped/absent during battle
        hidden.visible = false
        let next = unit(e, slot: 2, id: 4)
        e.state = .battlePlayer
        ui.giveFromUnitBag(giver, 0)
        XCTAssertEqual(giver.bag[0], 0)
        XCTAssertEqual(hidden.bag[0], 0)              // the ring must not vanish into the absent ally
        XCTAssertEqual(next.bag[0], 2)

        // Charm/absent status is excluded even outside battle; a visible ally still receives.
        giver.bag[0] = 2
        hidden.visible = true
        hidden.status = FarlandCore.Unit.STATUS_CHARM
        next.bag[0] = 0
        e.state = .town
        ui.giveFromUnitBag(giver, 0)
        XCTAssertEqual(hidden.bag[0], 0)
        XCTAssertEqual(next.bag[0], 2)
    }

    // MARK: - v1.0.49 equipment description box

    func testEquipTabShowsNameRowsAndDescriptionBox() throws {
        let (e, ui) = try makeWorld()
        let u = unit(e, slot: 0, id: 1)
        u.equipWeapon = 2
        ui.openUnitSheetFor(u)
        e.state = .town   // render() returns early in the launcher state
        ui.sheetTab = 1
        ui.sheetRow = 0
        let c = CustomUiBattleTests.Canvas()
        ui.render(c, 0)
        XCTAssertTrue(c.texts.contains(where: { $0.contains("장착 · 무기") && $0.contains("Sword") }))
        XCTAssertTrue(c.texts.contains("Sword (ATK+5)"))                    // brief in the box, not the row
        XCTAssertTrue(c.texts.contains(where: { $0.contains("(설명 없음)") && $0.contains("한 번 더 누르면(A) 해제") }))

        ui.sheetRow = 5                                                     // empty bag slot
        let c2 = CustomUiBattleTests.Canvas()
        ui.render(c2, 0)
        XCTAssertTrue(c2.texts.contains("빈 칸입니다."))
    }

    // MARK: - v1.0.49/v1.0.50 shop description box + sell quantity

    func testShopBuyAndSellPanelsRenderDescriptionAndQuantity() throws {
        let (e, ui) = try makeWorld()
        _ = unit(e, slot: 0, id: 1)
        e.bagItemIds[0] = 1
        e.bagItemCounts[0] = 5
        ui.openShop([1, 2])
        e.state = .town   // render() returns early in the launcher state
        let buy = CustomUiBattleTests.Canvas()
        ui.render(buy, 0)
        XCTAssertTrue(buy.texts.contains("(설명 없음)"))                    // bordered desc box
        XCTAssertTrue(buy.texts.contains(where: { $0.hasPrefix("수량: 1") }))

        ui.shopSellTab = true
        ui.shopSelectedRow = 0
        ui.shopQty = 3
        let sell = CustomUiBattleTests.Canvas()
        ui.render(sell, 0)
        XCTAssertTrue(sell.texts.contains(where: { $0.contains("Herb x5") && $0.contains("50 G") }))
        XCTAssertTrue(sell.texts.contains(where: { $0.contains("판매 수량: 3 / 5 (+150G)") }))
        XCTAssertTrue(sell.texts.contains("판매하기 (3개, +150 G)"))
        XCTAssertTrue(sell.texts.contains("전부"))
    }

    func testShopSellQuantityKeysAndBulkSell() throws {
        let (e, ui) = try makeWorld()
        _ = unit(e, slot: 0, id: 1)
        e.gold = 0
        e.bagItemIds[0] = 1
        e.bagItemCounts[0] = 5
        ui.openShop([1])
        ui.shopSellTab = true
        ui.shopSelectedRow = 0
        ui.handleShopAction(.right)
        ui.handleShopAction(.right)
        XCTAssertEqual(ui.shopQty, 3)
        ui.handleShopAction(.left)
        XCTAssertEqual(ui.shopQty, 2)
        for _ in 0..<10 { ui.handleShopAction(.right) }
        XCTAssertEqual(ui.shopQty, 5)                                       // clamped to held count

        let herb = try XCTUnwrap(e.getData().getItem(1))
        ui.sellShopItem(0, herb, 3)
        XCTAssertEqual(e.bagItemCounts[0], 2)
        XCTAssertEqual(e.gold, 150)                                         // 3 x 50G sell price
        XCTAssertEqual(ui.shopQty, 1)                                       // reset after selling

        ui.sellShopItem(0, herb, 99)                                        // clamps to the 2 left
        XCTAssertEqual(e.bagItemCounts[0], 0)
        XCTAssertEqual(e.bagItemIds[0], 0)
        XCTAssertEqual(e.gold, 250)

        ui.sellShopItem(0, herb, 1)                                         // nothing left: no gold
        XCTAssertEqual(e.gold, 250)
    }

    func testShopSellCarriedGearIgnoresQuantity() throws {
        let (e, ui) = try makeWorld()
        let u = unit(e, slot: 0, id: 1)
        u.bag[1] = 2
        e.gold = 0
        let sword = try XCTUnwrap(e.getData().getItem(2))
        ui.sellShopItem(1001, sword, 5)
        XCTAssertEqual(u.bag[1], 0)
        XCTAssertEqual(e.gold, 100)                                         // one piece at 200/2
        XCTAssertEqual(ui.shopQty, 1)
    }

    // MARK: - v1.0.50 _inmm.ini mapping

    func testInmmIniTrackMapping() throws {
        let ini = Array("; comment line\n\nBGM\\Title.mp3\r\n music/custom.ogg \nbgm/track04.mp3\n".utf8)
        let (e, _) = try makeWorld(extraFiles: ["_inmm.ini": ini])
        let vfs = try XCTUnwrap(e.vfs)
        XCTAssertEqual(vfs.resolveInmmTrackPath(2), "bgm/title.mp3")        // line 1 = CD Track 2
        XCTAssertEqual(vfs.resolveInmmTrackPath(3), "music/custom.ogg")     // comment/blank consume no slot
        XCTAssertEqual(vfs.resolveInmmTrackPath(4), "bgm/track04.mp3")
        XCTAssertNil(vfs.resolveInmmTrackPath(5))
        XCTAssertNil(vfs.resolveInmmTrackPath(1))                           // data track
        XCTAssertNil(vfs.resolveInmmTrackPath(0))
        XCTAssertTrue(vfs.hasMp3Bgm)                                        // ini mapping counts as MP3 BGM
    }

    func testNoInmmIniResolvesNothing() throws {
        let (e, _) = try makeWorld()
        let vfs = try XCTUnwrap(e.vfs)
        XCTAssertNil(vfs.resolveInmmTrackPath(2))
        XCTAssertFalse(vfs.hasMp3Bgm)
    }

    // MARK: - v1.0.50 non-looping BGM table

    func testLoopingBgmTable() {
        XCTAssertFalse(BgmTrackPolicy.isLoopingBgm(.ft1, 21))
        XCTAssertTrue(BgmTrackPolicy.isLoopingBgm(.ft1, 0))
        XCTAssertTrue(BgmTrackPolicy.isLoopingBgm(.ft1, 3))
        XCTAssertTrue(BgmTrackPolicy.isLoopingBgm(.ft1, 24))
        for id in [0, 3, 21, 24] {
            XCTAssertFalse(BgmTrackPolicy.isLoopingBgm(.ft2, id), "FT2 \(id)")
        }
        XCTAssertTrue(BgmTrackPolicy.isLoopingBgm(.ft2, 1))                 // FT2 town fallback loops
        XCTAssertTrue(BgmTrackPolicy.isLoopingBgm(.ft2, 2))
        XCTAssertTrue(BgmTrackPolicy.isLoopingBgm(.unknown, 2))
        XCTAssertFalse(BgmTrackPolicy.isLoopingBgm(.unknown, 21))            // unknown follows FT1
    }

    // MARK: - v1.0.50 EventScript restart BGM fallback

    /// Label table + code for one event file. `restart`/`begin` hold raw opcode bytes.
    private func eventFile(restart: [UInt8], begin: [UInt8]?) -> [UInt8] {
        var labels: [(String, [UInt8])] = [("restart", restart)]
        if let begin = begin { labels.append(("begin", begin)) }
        var table: [UInt8] = []
        var code: [UInt8] = []
        // Offsets depend on the table size, which is fixed once the label names are known.
        let tableSize = labels.reduce(0) { $0 + $1.0.utf8.count + 5 } + 1
        var off = tableSize
        for (name, bytes) in labels {
            table += Array(name.utf8) + [0]
            table += [UInt8(truncatingIfNeeded: off), UInt8(truncatingIfNeeded: off >> 8), 0, 0]
            code += bytes
            off += bytes.count
        }
        return table + [0xFF] + code
    }

    func testRestartBgmFallsBackToLastBgmBeforeBattleStart() throws {
        // restart sets only the map; begin sets BGM 7 then 9 before OP 0x1D, and 11 after it.
        let restart: [UInt8] = [0xFF, 0x0A, 5, 0xFF, 0x24]
        let begin: [UInt8] = [0xFF, 0x0E, 7, 0xFF, 0x0E, 9, 0xFF, 0x1D, 0xFF, 0x0E, 11]
        let (e, _) = try makeWorld(extraFiles: ["data/event01.dat": eventFile(restart: restart, begin: begin)])
        XCTAssertEqual(EventScript.findRestartMapAndBgm(e.vfs!, 1, false), [5, 9])
    }

    func testRestartBgmInRestartLabelWinsOverFallback() throws {
        let restart: [UInt8] = [0xFF, 0x0A, 5, 0xFF, 0x0E, 3, 0xFF, 0x24]
        let begin: [UInt8] = [0xFF, 0x0E, 9, 0xFF, 0x1D]
        let (e, _) = try makeWorld(extraFiles: ["data/event01.dat": eventFile(restart: restart, begin: begin)])
        XCTAssertEqual(EventScript.findRestartMapAndBgm(e.vfs!, 1, false), [5, 3])
    }

    func testRestartBgmFallbackIgnoresOutOfRangeIds() throws {
        // 0x40 is not < 0x40 and 0x80 reads as a negative signed byte: both are skipped.
        let restart: [UInt8] = [0xFF, 0x0A, 5, 0xFF, 0x24]
        let begin: [UInt8] = [0xFF, 0x0E, 0x40, 0xFF, 0x0E, 0x80, 0xFF, 0x0E, 8, 0xFF, 0x1D]
        let (e, _) = try makeWorld(extraFiles: ["data/event01.dat": eventFile(restart: restart, begin: begin)])
        XCTAssertEqual(EventScript.findRestartMapAndBgm(e.vfs!, 1, false), [5, 8])
    }

    // MARK: - v1.0.49 voice normalization thresholds

    func testVoiceNormalizationRelaxedThresholds() {
        // Very quiet line (164/32768): under the old 300 active threshold it was left alone;
        // now 20 active samples over the 150 peak gate boost it to the 4.5x cap.
        let quiet = [Float](repeating: 0.005, count: 20)
        XCTAssertEqual(VoiceAudioNormalizer.normalize(left: quiet, right: quiet).gain, 4.5, accuracy: 0.001)

        // Gain cap is 4.5 now (was 3.5) for ordinary quiet speech.
        let speech = [Float](repeating: 0.05, count: 400)
        XCTAssertEqual(VoiceAudioNormalizer.normalize(left: speech, right: speech).gain, 4.5, accuracy: 0.001)

        // Still untouched: fewer than 16 active samples, or peak under 150/32768.
        let short = [Float](repeating: 0.05, count: 10)
        XCTAssertEqual(VoiceAudioNormalizer.normalize(left: short, right: short).gain, 1)
        let faint = [Float](repeating: 0.004, count: 100)                  // 131/32768: active but peak < 150
        XCTAssertEqual(VoiceAudioNormalizer.normalize(left: faint, right: faint).gain, 1)
        let loud = [Float](repeating: 0.4, count: 400)
        XCTAssertEqual(VoiceAudioNormalizer.normalize(left: loud, right: loud).gain, 1)
    }
}
