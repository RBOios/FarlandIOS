import XCTest
@testable import FarlandCore

/// Android v1.0.49~v1.0.51 transplant, engine/event/render branch (iOS 0.9.20).
/// v1.0.49: FT2 flyer TAKE_OFF/FLY/TOUCH_DOWN movement, OP 0x1D turn reset, 라라바이 magic11,
/// no duplicate post-action facing, treasure slot clearing, STAND restore on stage clear,
/// equipment to the collector / visible heroes first, obstacle cursor traversal + floor-height
/// cursor anchor, APD displacement in FT2, OP 0x1F DIR unhides, OP 0x23 prop cleanup,
/// SUB 2 forceEventShadow, SUB 18 never unhides dead/hidden objects, 'b'-only walk-sheet revert.
/// v1.0.50: treasure distance rules (0 = collect, 1 = reveal only) + in-place facing check,
/// visual-scene final-frame confirm hold, WAV("") voice/loop separation, fadeBgm boolean flag,
/// FT2 town BGM(1) fallback, boss encounter on magic cast, bulk consumePartyBagSlot.
/// v1.0.51: revive consumables (specialParam2), KO'd ally turn-held at refresh,
/// FT2 depth-diagonal without the FT1 forward-slide correction (renderer, covered indirectly).
/// NOTE: written without a Swift compiler available; not yet executed.
final class AndroidV1051EngineTests: XCTestCase {

    final class Audio: AudioBridge {
        var sfx: [String] = []
        var volumes: [Float] = []
        var stoppedBgm = 0, stoppedLoop = 0, stoppedVoice = 0
        func playBgm(_ vfs: GameVfs, _ track: Int, _ loop: Bool) {}
        func playSfx(_ vfs: GameVfs, _ name: String, _ loop: Bool) { sfx.append(name) }
        func setBgmVolume(_ volume: Float) { volumes.append(volume) }
        func stopAll() {}
        func stopBgm() { stoppedBgm += 1 }
        func stopLoopSfx() { stoppedLoop += 1 }
        func stopVoice() { stoppedVoice += 1 }
    }
    final class Platform: PlatformBridge {
        let rec = Audio()
        var store: [String: String] = [:]
        var audio: AudioBridge { rec }
        var cacheDir: URL { URL(fileURLWithPath: NSTemporaryDirectory()) }
        var isAndroid: Bool { false }
        func getPreference(_ k: String, _ d: String) -> String { store[k] ?? d }
        func setPreference(_ k: String, _ v: String) { store[k] = v }
        func getSaveDir(_ v: GameVfs.GameVersion) -> URL { cacheDir }
        func requestExit() {}
        func requestPickGameData(_ v: GameVfs.GameVersion, _ f: Bool) {}
        func showToast(_ m: String) {}
    }

    /// Synthetic FT1 data. Items: 1 = equipment (category 2), 2 = consumable revive by
    /// specialParam2 (보드카류), 3 = consumable revive by specialMagicId 69 (각성제류),
    /// 4 = plain consumable. Item record is 56 bytes; v[i] sits at 20 + 2*i.
    private func makeWorld() throws -> (GameEngine, Platform) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-v1051-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let dataDir = root.appendingPathComponent("data")
        let waveDir = root.appendingPathComponent("wave")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: waveDir, withIntermediateDirectories: true)
        try Data([0]).write(to: dataDir.appendingPathComponent("event01.dat"))
        try Data([0]).write(to: waveDir.appendingPathComponent("magic11.wav"))
        func put16(_ b: inout [UInt8], _ off: Int, _ v: Int) {
            b[off] = UInt8(truncatingIfNeeded: v)
            b[off + 1] = UInt8(truncatingIfNeeded: v >> 8)
        }
        var race = [UInt8](repeating: 0, count: 86 * 2)
        for i in 0..<2 {
            let o = i * 86
            put16(&race, o + 22, 50)
            put16(&race, o + 26, 20)
            put16(&race, o + 62, 99)
            for k in 1..<8 { put16(&race, o + 62 + k * 2, 5) }
        }
        try Data(race).write(to: dataDir.appendingPathComponent("race.dat"))
        var item = [UInt8](repeating: 0, count: 56 * 5)
        func setItem(_ id: Int, category: Int, magic: Int = 0, param2: Int = 0) {
            let o = id * 56
            put16(&item, o + 20 + 2 * 13, category)   // v[13] category
            put16(&item, o + 20 + 2 * 14, magic)      // v[14] specialMagicId
            put16(&item, o + 20 + 2 * 16, param2)     // v[16] specialParam2
        }
        setItem(1, category: 2)
        setItem(2, category: 3, param2: 1)
        setItem(3, category: 3, magic: 69)
        setItem(4, category: 3)
        try Data(item).write(to: dataDir.appendingPathComponent("item.dat"))

        let p = Platform()
        let e = GameEngine(platform: p, restoreSources: false)
        e.vfs = try GameVfs(source: root, cacheDir: nil)
        e.data = GameData.load(e.vfs!, hard: false, newData: false)
        e.state = .battlePlayer
        e.battleSub = .idle
        e.currentMap = Fm2Map.synthetic(grid: 15) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        return (e, p)
    }

    @discardableResult
    private func unit(_ e: GameEngine, slot: Int, id: Int, team: Int, x: Int = 0, y: Int = 0) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.slotIndex = slot; u.unitId = id; u.team = team; u.raceId = 1; u.level = 1
        u.maxHp = 30; u.curHp = 30; u.maxMp = 8; u.curMp = 8
        u.mapX = x; u.mapY = y; u.visible = true
        e.units[slot] = u
        return u
    }

    // MARK: v1.0.50 treasure distance rules

    func testAdjacentVisibleChestIsNotCollected() throws {
        let (e, _) = try makeWorld()
        let hero = unit(e, slot: 0, id: 1, team: 0, x: 5, y: 5)
        let chest = unit(e, slot: 20, id: 40, team: 7, x: 5, y: 6)
        chest.raceId = 69; chest.bag[1] = 50
        let gold = e.gold
        e.checkTreasureAt(hero)
        XCTAssertEqual(e.gold, gold)                 // distance 1 never auto-collects
        XCTAssertTrue(chest.visible)
        XCTAssertEqual(chest.bag[1], 50)
    }

    func testAdjacentHiddenTreasureIsOnlyRevealed() throws {
        let (e, _) = try makeWorld()
        let hero = unit(e, slot: 0, id: 1, team: 0, x: 5, y: 5)
        let chest = unit(e, slot: 20, id: 40, team: 7, x: 6, y: 5)
        chest.raceId = 69; chest.bag[1] = 50
        chest.visible = false; chest.hiddenUntilFound = true
        let gold = e.gold
        e.checkTreasureAt(hero)
        XCTAssertTrue(chest.visible)                  // discovered…
        XCTAssertFalse(chest.hiddenUntilFound)
        XCTAssertEqual(e.gold, gold)                  // …but not collected from next door
        XCTAssertEqual(e.banner.text, "뭔가 찾았다！")
    }

    func testSteppingOntoHiddenTreasureCollectsAndClearsSlot() throws {
        let (e, _) = try makeWorld()
        let hero = unit(e, slot: 0, id: 1, team: 0, x: 5, y: 5)
        let chest = unit(e, slot: 20, id: 40, team: 7, x: 5, y: 5)
        chest.raceId = 69; chest.bag[1] = 50
        chest.visible = false; chest.hiddenUntilFound = true
        let gold = e.gold
        e.checkTreasureAt(hero)
        XCTAssertEqual(e.gold, gold + 50)
        XCTAssertFalse(chest.visible)
        XCTAssertEqual(chest.curHp, 0)
        XCTAssertEqual(chest.status, Unit.STATUS_DEAD)
        XCTAssertEqual(chest.unitId, 0)               // slot cleared: SUB 18(1) cannot resurrect it
        XCTAssertFalse(chest.isActive())
    }

    func testEquipmentGoesToCollectorBagFirst() throws {
        let (e, _) = try makeWorld()
        let hero = unit(e, slot: 0, id: 1, team: 0, x: 5, y: 5)
        let other = unit(e, slot: 1, id: 2, team: 0, x: 3, y: 3)
        let chest = unit(e, slot: 20, id: 40, team: 7, x: 5, y: 5)
        chest.raceId = 69; chest.bag[0] = 1           // equipment
        e.checkTreasureAt(hero)
        XCTAssertTrue(hero.bag.contains(1))           // collector first, not first party hero order
        XCTAssertFalse(other.bag.contains(1))
        XCTAssertEqual(chest.unitId, 0)
    }

    func testConfirmWaitFacingInPlaceChecksTreasure() throws {
        let (e, _) = try makeWorld()
        let hero = unit(e, slot: 0, id: 1, team: 0, x: 5, y: 5)
        hero.canMove = true; hero.canAct = true
        let chest = unit(e, slot: 20, id: 40, team: 7, x: 5, y: 6)
        chest.raceId = 69; chest.bag[1] = 50
        chest.visible = false; chest.hiddenUntilFound = true
        e.selectedUnit = hero
        e.waitDirInPlaceMove = true
        e.battleSub = .waitDir
        e.confirmWaitFacing()
        XCTAssertTrue(chest.visible)                  // discovery ran from the facing confirm
        XCTAssertFalse(hero.canMove)
        XCTAssertTrue(hero.canAct)
    }

    // MARK: v1.0.49 equipment recipient / v1.0.50 bulk consume

    func testGiveEquipmentPrefersVisibleHero() throws {
        let (e, _) = try makeWorld()
        let absent = unit(e, slot: 0, id: 1, team: 0)
        absent.visible = false                        // kidnapped/absent ally
        let present = unit(e, slot: 1, id: 2, team: 0)
        XCTAssertTrue(e.giveItemToParty(1, 1))
        XCTAssertFalse(absent.bag.contains(1))
        XCTAssertTrue(present.bag.contains(1))
    }

    func testConsumePartyBagSlotQuantity() throws {
        let (e, _) = try makeWorld()
        e.bagItemIds[0] = 4; e.bagItemCounts[0] = 5
        XCTAssertEqual(e.consumePartyBagSlot(0, 3), 3)
        XCTAssertEqual(e.bagItemCounts[0], 2)
        XCTAssertEqual(e.consumePartyBagSlot(0, 99), 2)   // clamped to what is held
        XCTAssertEqual(e.bagItemIds[0], 0)
        XCTAssertEqual(e.consumePartyBagSlot(0, 1), 0)
        XCTAssertEqual(e.consumePartyBagSlot(-1, 1), 0)
    }

    // MARK: v1.0.51 revive consumables + turn-held KO ally

    func testIsReviveConsumable() throws {
        let (e, _) = try makeWorld()
        XCTAssertTrue(GameEngine.isReviveConsumable(e.data?.getItem(2)))   // specialParam2 == 1
        XCTAssertTrue(GameEngine.isReviveConsumable(e.data?.getItem(3)))   // specialMagicId == 69
        XCTAssertFalse(GameEngine.isReviveConsumable(e.data?.getItem(4)))  // plain consumable
        XCTAssertFalse(GameEngine.isReviveConsumable(e.data?.getItem(1)))  // equipment
        XCTAssertFalse(GameEngine.isReviveConsumable(nil))
    }

    func testRefreshHoldsKoAllyTurnAndSkipsProps() throws {
        let (e, _) = try makeWorld()
        let ko = unit(e, slot: 0, id: 1, team: 0)
        ko.curHp = 0; ko.status = Unit.STATUS_DEAD
        ko.canMove = true; ko.canAct = true
        let prop = unit(e, slot: 20, id: 100, team: Unit.TEAM_NPC_ALLY)
        prop.customApdName = "hitmark"
        prop.activeAnimName = "F.HIT"
        e.refreshAllUnitsForTurn()
        XCTAssertFalse(ko.canMove)
        XCTAssertFalse(ko.canAct)
        XCTAssertTrue(ko.turnHeldByStatus)            // revive can hand the turn back
        XCTAssertEqual(prop.activeAnimName, "F.HIT")  // prop not reset to looping SET
    }

    // MARK: v1.0.49 turn reset / stage-clear STAND / walk-sheet revert

    func testBattleStartResetsTurnCounter() throws {
        let (e, _) = try makeWorld()
        _ = unit(e, slot: 0, id: 1, team: 0)
        e.currentTurn = 7
        e.onEventStartBattle()
        XCTAssertEqual(e.currentTurn, 1)
    }

    func testStageClearRestoresKoAllyToStand() throws {
        let (e, _) = try makeWorld()
        let ko = unit(e, slot: 0, id: 1, team: 0)
        ko.curHp = 0; ko.status = Unit.STATUS_DEAD; ko.activeAnimName = "DEAD"
        e.currentStage = 1
        e.triggerStageClear()
        XCTAssertEqual(ko.status, Unit.STATUS_NORMAL)
        XCTAssertGreaterThanOrEqual(ko.curHp, 1)
        XCTAssertEqual(ko.activeAnimName, "STAND")
        XCTAssertTrue(ko.animLoop)
    }

    func testWalkSheetRevertOnlyForBSheet() throws {
        let (e, _) = try makeWorld()
        let alice = unit(e, slot: 2, id: 3, team: 0)
        alice.customApdName = "char_02m"              // wounded cutscene sheet: never reverted
        alice.spriteSuffix = "m"
        e.finishUnitWalkImmediately(alice)
        XCTAssertEqual(alice.customApdName, "char_02m")
        XCTAssertEqual(alice.spriteSuffix, "m")
        let soldier = unit(e, slot: 12, id: 30, team: 2)
        soldier.spriteSuffix = "b"                    // combat sheet without STAND/SET -> 'a'
        e.finishUnitWalkImmediately(soldier)
        XCTAssertEqual(soldier.spriteSuffix, "a")
    }

    // MARK: v1.0.49 cursor traversal + floor-height anchor

    func testCanStepCursorOntoObstacleWithGroundBeyond() throws {
        let (e, _) = try makeWorld()
        e.currentMap = Fm2Map.synthetic(grid: 7) { x, _ in
            // wall column at x == 3, floor elsewhere; sky (terrain 0) past x == 5
            if x == 3 { return Fm2Map.Tile(height: 4, blockA: 1, blockB: 0, terrain: 1, parts: []) }
            if x >= 6 { return Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 0, parts: []) }
            return Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        XCTAssertTrue(e.canStepCursorOnto(3, 3, 1, 0))    // wall with floor beyond
        XCTAssertTrue(e.canStepCursorOnto(2, 3, 1, 0))    // plain floor
        XCTAssertFalse(e.canStepCursorOnto(6, 3, 1, 0))   // outer sky, nothing beyond
        XCTAssertFalse(e.canStepCursorOnto(-1, 3, -1, 0)) // out of bounds
    }

    func testCursorAnchorUsesFloorHeightOnObstacle() throws {
        let map = Fm2Map.synthetic(grid: 7) { x, _ in
            if x == 3 { return Fm2Map.Tile(height: 4, blockA: 1, blockB: 0, terrain: 1, parts: []) }
            return Fm2Map.Tile(height: 1, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let onWall = SoftwareRenderer.cursorTileToMapPixel(map, 3, 3)
        let raw = map.tileToMapPixel(3, 3)
        XCTAssertEqual(onWall.x, raw.x)
        XCTAssertEqual(onWall.y, raw.y + (4 - 1) * 8)     // lowered to the surrounding floor
        let onFloor = SoftwareRenderer.cursorTileToMapPixel(map, 2, 3)
        XCTAssertEqual(onFloor.y, map.tileToMapPixel(2, 3).y)
    }

    // MARK: v1.0.50 fadeBgm boolean / v1.0.49 라라바이

    func testFadeBgmFlagSemantics() throws {
        let (e, p) = try makeWorld()
        e.currentBgmId = 5
        e.bgmVolume = 0.1
        e.fadeBgm(1000, 0, 1)                          // FADE(0,1): fade IN to full, not 1%
        XCTAssertEqual(e.bgmVolume, GameEngine.DEFAULT_BGM_VOLUME, accuracy: 0.0001)
        XCTAssertEqual(e.currentBgmId, 5)
        e.bgmVolume = 0.1
        e.fadeBgm(2000, 0, 0)                          // fade OUT: stop + volume restored
        XCTAssertEqual(e.currentBgmId, -1)
        XCTAssertEqual(p.rec.stoppedBgm, 1)
        XCTAssertEqual(e.bgmVolume, GameEngine.DEFAULT_BGM_VOLUME, accuracy: 0.0001)
    }

    func testLullabyPlaysMagic11() throws {
        let (e, p) = try makeWorld()
        let lullaby = GameData.MagicDef(id: 24, name: "라라바이", shortTag: "", desc: "",
                                        learnLevel: 1, mpCost: 1, elemFW: 0, elemWE: 0, elemLD: 0,
                                        minRange: 0, maxRange: 1, apdName: "", wavName: "",
                                        targetSide: 0, aoeType: 0, learnMask: 0)
        e.playMagicCastWav(lullaby)
        XCTAssertEqual(p.rec.sfx, ["wave/magic11.wav"])
        let silent = GameData.MagicDef(id: 25, name: "", shortTag: "", desc: "",
                                       learnLevel: 1, mpCost: 1, elemFW: 0, elemWE: 0, elemLD: 0,
                                       minRange: 0, maxRange: 1, apdName: "", wavName: "",
                                       targetSide: 0, aoeType: 0, learnMask: 0)
        e.playMagicCastWav(silent)
        XCTAssertEqual(p.rec.sfx.count, 1)             // other sfxId-0 spells stay silent
    }

    // MARK: v1.0.49 flyer cruise at game speed

    func testRunsAtGameSpeedIncludesFly() throws {
        let (e, _) = try makeWorld()
        let u = unit(e, slot: 10, id: 30, team: 2)
        u.isWalking = true; u.battleRun = true; u.activeAnimName = "FLY"
        XCTAssertTrue(GameEngine.runsAtGameSpeed(u))
        u.activeAnimName = "WALK"
        XCTAssertFalse(GameEngine.runsAtGameSpeed(u))
    }
}
