import XCTest
@testable import FarlandCore

/// Android v1.0.53~v1.0.54 transplant (iOS 0.9.22).
/// v1.0.53: FT1 T.T. / FT2 Lulu Order (#31, aoeType 3) and map-wide spells (aoeType 4) keep the
/// designated facing; FT2 Behemoth (race 23) / final boss (race 73) fixed front facing; blank
/// speaker names + FT2 SUB 24 full blackout / SUB 30 sprites-only blackout; SUB 33 Z-priority
/// (minecart halves uid 1000/1001); STAGE54 minecart backdrop live scroll; loop-SFX stop rules
/// (drumroll ends, church kept); VSL26 frame-burst player; team-0 guest allies (John uid 23)
/// placed in party slots incl. old-save migration; description text shrinks/clips inside its box.
/// v1.0.54: the same facing preservation in executeMagic/executePhysical/Order and the enemy turn.
final class AndroidV1053Tests: XCTestCase {

    // MARK: - synthetic helpers

    private func makeData(ft2: Bool) throws -> GameData {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ft-v1053-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let dataDir = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try Data([0]).write(to: dataDir.appendingPathComponent(ft2 ? "event00.dat" : "event01.dat"))
        let vfs = try GameVfs(source: root, cacheDir: nil)
        let gd = GameData.load(vfs, hard: false, newData: false)
        XCTAssertEqual(gd.version, ft2 ? .ft2 : .ft1)
        return gd
    }

    private func unit(_ id: Int, _ team: Int, _ x: Int, _ y: Int, race: Int = 1) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.unitId = id; u.team = team; u.raceId = race; u.level = 5
        u.maxHp = 9999; u.curHp = 9999; u.maxMp = 99; u.curMp = 99
        u.baseAtk = 20; u.baseDef = 5; u.baseInt = 200; u.baseMdef = 0; u.baseAgi = 200
        u.mapX = x; u.mapY = y; u.visible = true
        return u
    }

    private func magic(_ id: Int, aoeType: Int = 0) -> GameData.MagicDef {
        GameData.MagicDef(id: id, name: "마법\(id)", shortTag: "", desc: "", learnLevel: 1,
                          mpCost: 1, elemFW: 0, elemWE: 0, elemLD: 0,
                          minRange: 1, maxRange: 3, apdName: "", wavName: "",
                          targetSide: 0, aoeType: aoeType, learnMask: 0)
    }

    // MARK: - guest ally / fixed front predicates

    func testGuestAllyPlayerControlledOnlyInPartySlots() {
        let john = unit(23, 0, 3, 3)
        john.slotIndex = 5
        XCTAssertTrue(john.isPlayerControlled(), "team-0 guest in a party slot is player-controlled")
        XCTAssertFalse(john.isNpcAlly())
        john.slotIndex = 15
        XCTAssertFalse(john.isPlayerControlled(), "same guest outside the party slots is not")
        XCTAssertTrue(john.isNpcAlly(), "…and counts as an NPC ally there (Java isNpcAlly)")
        let hero = unit(3, 0, 3, 3)
        hero.slotIndex = 15
        XCTAssertTrue(hero.isPlayerControlled(), "core heroes are player-controlled in any slot")
    }

    func testFixedFrontFacingRaces() {
        let behemoth = unit(8, 2, 3, 3, race: 23)
        let finalBoss = unit(8, 2, 3, 3, race: 73)
        let other = unit(8, 2, 3, 3, race: 24)
        XCTAssertTrue(behemoth.hasFixedFrontFacing(true))
        XCTAssertTrue(finalBoss.hasFixedFrontFacing(true))
        XCTAssertFalse(other.hasFixedFrontFacing(true))
        XCTAssertFalse(behemoth.hasFixedFrontFacing(false), "FT1 has no fixed-front boss")
        XCTAssertFalse(finalBoss.hasFixedFrontFacing(false))
    }

    // MARK: - v1.0.54 executeMagic facing

    func testExecuteMagicRingAndMapWideKeepCasterFacing() throws {
        let gd = try makeData(ft2: true)
        let ce = CombatEngine()
        for aoe in [3, 4] {
            let caster = unit(1, 0, 3, 3); caster.dir = 1
            let target = unit(8, 2, 5, 3); target.dir = 3
            // Heat-blade-like damage spell (id 3) aimed sideways: facing must not be overwritten.
            _ = ce.executeMagic(nil, gd, caster, magic(3, aoeType: aoe), 5, 3, [caster, target], nil)
            XCTAssertEqual(caster.dir, 1, "aoeType \(aoe) keeps the designated facing")
        }
        // Ordinary targeted spell still turns the caster toward the target tile.
        let caster = unit(1, 0, 3, 3); caster.dir = 1
        let target = unit(8, 2, 5, 3)
        _ = ce.executeMagic(nil, gd, caster, magic(3, aoeType: 0), 5, 3, [caster, target], nil)
        XCTAssertNotEqual(caster.dir, 1, "aoeType 0 turns toward the target")
        // Self-tile cast never turns either.
        let selfCaster = unit(1, 0, 3, 3); selfCaster.dir = 2
        _ = ce.executeMagic(nil, gd, selfCaster, magic(3, aoeType: 0), 3, 3, [selfCaster], nil)
        XCTAssertEqual(selfCaster.dir, 2)
    }

    func testOrderRotatesNormalTargetButNotFixedFrontBoss() throws {
        let gd = try makeData(ft2: true)
        let ce = CombatEngine()
        // Order #31: target rotates to the caster's designated facing (status roll is clamped
        // to 100% with this stat gap, so this is deterministic).
        let caster = unit(1, 0, 3, 3); caster.dir = 1
        let ally = unit(8, 2, 5, 3); ally.dir = 3
        _ = ce.executeMagic(nil, gd, caster, magic(31, aoeType: 3), 5, 3, [caster, ally], nil)
        XCTAssertEqual(caster.dir, 1, "Order caster keeps the designated facing")
        XCTAssertEqual(ally.dir, 1, "Order target rotates to the caster facing")

        let boss = unit(8, 2, 5, 3, race: 23); boss.dir = 0
        _ = ce.executeMagic(nil, gd, caster, magic(31, aoeType: 3), 5, 3, [caster, boss], nil)
        XCTAssertEqual(boss.dir, 0, "fixed-front boss is exempt from Order rotation")

        // A fixed-front boss casting a targeted spell keeps its facing too.
        let bossCaster = unit(8, 2, 3, 3, race: 73); bossCaster.dir = 0
        let victim = unit(1, 0, 5, 3)
        _ = ce.executeMagic(nil, gd, bossCaster, magic(3, aoeType: 0), 5, 3, [bossCaster, victim], nil)
        XCTAssertEqual(bossCaster.dir, 0)
    }

    func testExecutePhysicalFixedFrontAttackerAndMissedDefender() throws {
        let gd = try makeData(ft2: true)
        let ce = CombatEngine()
        // Fixed-front attacker attacking sideways stays dir 0.
        let boss = unit(8, 2, 3, 3, race: 23); boss.dir = 2
        let hero = unit(1, 0, 5, 3); hero.dir = 3
        _ = ce.executePhysical(nil, gd, boss, hero, nil, false)
        XCTAssertEqual(boss.dir, 0, "fixed-front attacker forced to dir 0")

        // Guaranteed miss (defender AGI dwarfs attacker): a fixed-front defender must not
        // turn toward the attacker, a normal defender does.
        let weak = unit(1, 0, 3, 3); weak.baseAgi = 1; weak.dir = 0
        let bossDef = unit(8, 2, 4, 3, race: 73); bossDef.dir = 0; bossDef.baseAgi = 9999
        let miss = ce.executePhysical(nil, gd, weak, bossDef, nil, false)
        XCTAssertTrue(miss.missed)
        XCTAssertEqual(bossDef.dir, 0, "missed fixed-front defender keeps dir 0")

        let normalDef = unit(8, 2, 4, 3); normalDef.dir = 0; normalDef.baseAgi = 9999
        let miss2 = ce.executePhysical(nil, gd, weak, normalDef, nil, false)
        XCTAssertTrue(miss2.missed)
        XCTAssertNotEqual(normalDef.dir, 0, "missed normal defender turns toward the attacker")
    }

    // MARK: - description text stays inside its box

    final class TextCanvas: UiCanvas {
        var width = 1280
        var height = 720
        var drawn: [(text: String, x: Float, y: Float, size: Float)] = []
        func drawBitmap(_ pixels: [UInt32], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int) {}
        func drawFramebuffer(_ pixels: [UInt32], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ dw: Int, _ dh: Int) {}
        func drawLine(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, _ strokeWidth: Float, _ color: UInt32) {}
        func drawText(_ text: String, _ x: Float, _ y: Float, _ size: Float, _ color: UInt32, _ bold: Bool, _ align: Int) {
            drawn.append((text, x, y, size))
        }
        func fillCircle(_ cx: Float, _ cy: Float, _ r: Float, _ color: UInt32) {}
        func fillGradientRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ top: UInt32, _ bottom: UInt32) {}
        func fillRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ color: UInt32) {}
        func fillRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ color: UInt32) {}
        func measureText(_ text: String, _ size: Float, _ bold: Bool) -> Float { Float(text.count) * size * 0.6 }
        func setCrispPixels(_ crisp: Bool) {}
        func strokeCircle(_ cx: Float, _ cy: Float, _ r: Float, _ strokeWidth: Float, _ color: UInt32) {}
        func strokeRoundRect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float, _ strokeWidth: Float, _ color: UInt32) {}
    }

    func testDrawWrappedTextShrinksAndClipsInsideBox() {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        let canvas = TextCanvas()
        // Java verifyReport1230 geometry: box top 100, boxH 84, textY 130, availBelow 46.
        let long = String(repeating: "긴 설명 문장입니다. ", count: 40)
        ui.drawWrappedText(canvas, long, 20, 130, 340, 46, 19, UiPal.ivory)
        XCTAssertFalse(canvas.drawn.isEmpty)
        for line in canvas.drawn {
            XCTAssertLessThanOrEqual(line.x + canvas.measureText(line.text, line.size, false), 360.5,
                                     "line must not cross the box right edge")
            XCTAssertLessThanOrEqual(line.y + line.size * 0.25, 176.5,
                                     "line must not cross the box bottom")
        }
        XCTAssertTrue(canvas.drawn.last!.text.hasSuffix("…"), "clipped last line is ellipsized")
        XCTAssertLessThan(canvas.drawn[0].size, 19, "font shrank to fit")

        // Short text keeps the requested size and is not ellipsized.
        let canvas2 = TextCanvas()
        ui.drawWrappedText(canvas2, "짧은 설명", 20, 130, 340, 46, 19, UiPal.ivory)
        XCTAssertEqual(canvas2.drawn.count, 1)
        XCTAssertEqual(canvas2.drawn[0].size, 19)
        XCTAssertEqual(canvas2.drawn[0].text, "짧은 설명")
    }

    func testGetPartyHeroesGuestOnlyWhileVisible() {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        func place(_ slot: Int, _ id: Int, _ visible: Bool) {
            let u = unit(id, 0, 3, 3)
            u.slotIndex = slot; u.visible = visible
            e.units[slot] = u
        }
        place(0, 1, true)
        place(1, 2, false)      // core hero hidden (not placed this stage) still listed
        place(2, 23, true)      // guest placed -> listed
        place(3, 24, false)     // guest not placed -> not listed
        let ids = ui.getPartyHeroes().map { $0.unitId }
        XCTAssertTrue(ids.contains(1))
        XCTAssertTrue(ids.contains(2))
        XCTAssertTrue(ids.contains(23))
        XCTAssertFalse(ids.contains(24))
    }

    // MARK: - STAGE54 minecart backdrop + blackout rendering

    /// 8-bit top-down BMP (same construction as AndroidV1046RemasterTests.bmp8).
    private func bmp8(_ w: Int, _ h: Int, palette: [UInt32], index: (Int, Int) -> UInt8) -> BmpImage {
        let stride = (w + 3) & ~3
        let dataOff = 14 + 40 + 256 * 4
        var b = [UInt8](repeating: 0, count: dataOff + stride * h)
        b[0] = 66; b[1] = 77
        func w32(_ o: Int, _ v: Int) { for i in 0..<4 { b[o + i] = UInt8((v >> (8 * i)) & 255) } }
        func w16(_ o: Int, _ v: Int) { b[o] = UInt8(v & 255); b[o + 1] = UInt8((v >> 8) & 255) }
        w32(2, b.count); w32(10, dataOff); w32(14, 40); w32(18, w); w32(22, -h)
        w16(26, 1); w16(28, 8); w32(30, 0); w32(46, 256)
        for (i, c) in palette.enumerated() {
            b[54 + i * 4] = UInt8(c & 255)
            b[54 + i * 4 + 1] = UInt8((c >> 8) & 255)
            b[54 + i * 4 + 2] = UInt8((c >> 16) & 255)
        }
        for y in 0..<h {
            for x in 0..<w { b[dataOff + y * stride + x] = index(x, y) }
        }
        return BmpImage.decode(b)!
    }

    func testStage54MinecartBackdropScrollsWithoutBlackWrap() {
        // Valley sheet with a diagonal pattern so a scroll step visibly moves pixels;
        // trestle/wheel keyed on palette index 0 (top-left), filled with index 1.
        let valley = bmp8(1024, 1408, palette: [0xFF000000, 0xFF2040C8, 0xFF60A0FF]) {
            x, y in UInt8(1 + ((x + y) / 32) % 2)
        }
        let trestle = bmp8(960, 384, palette: [0xFF000000, 0xFF804020]) { _, _ in 1 }
        let wheel = bmp8(352, 224, palette: [0xFF000000, 0xFFC0C0C0]) { x, _ in x < 176 ? 1 : 0 }
        let map = Fm2Map.synthetic(grid: 6, mineValley: valley, mineTrestle: trestle, mineWheel: wheel) { _, _ in
            Fm2Map.Tile(height: 0, blockA: 0, blockB: 0, terrain: 1, parts: [])
        }
        let r = SoftwareRenderer()
        r.beginMap(map, camX: 0, camY: 0, ft1Step: 0, isFt2: true, nowMs: 0)
        let frame0 = r.fb
        r.beginMap(map, camX: 0, camY: 0, ft1Step: 0, isFt2: true, nowMs: 250)
        XCTAssertNotEqual(frame0, r.fb, "backdrop scrolls with time (50ms steps)")
        // Wrap point (ticks 240): the second valley blit must cover the left strip — no black.
        r.beginMap(map, camX: 0, camY: 0, ft1Step: 0, isFt2: true, nowMs: 12000)
        XCTAssertFalse(r.fb.contains(0xFF000000), "no black gap at the valley wrap")
        // Blackout map-only: solid black regardless of the backdrop.
        r.beginMap(map, camX: 0, camY: 0, ft1Step: 0, isFt2: true, nowMs: 0, blackoutMapOnly: true)
        XCTAssertTrue(r.fb.allSatisfy { $0 == 0xFF000000 })
    }

    // MARK: - EventVm SUB 24/30/33, loop SFX, VSL26 (script level)

    private func vi(_ v: Int) -> [UInt8] {
        if v >= -127 && v <= 127 { return [UInt8(bitPattern: Int8(v))] }
        let u = UInt32(bitPattern: Int32(v))
        return [0x80, UInt8(u & 255), UInt8((u >> 8) & 255), UInt8((u >> 16) & 255), UInt8((u >> 24) & 255)]
    }
    private func cs(_ s: String) -> [UInt8] { Array(s.utf8) + [0] }
    private func ins(_ op: Int, _ parts: [UInt8]...) -> [UInt8] { [255, UInt8(op)] + parts.flatMap { $0 } }
    private func cat(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

    private func buildEvent(_ blocks: [(String, [UInt8])]) -> [UInt8] {
        var headerLen = 1
        for (n, _) in blocks { headerLen += n.utf8.count + 1 + 4 }
        var header: [UInt8] = []
        var code: [UInt8] = []
        for (n, c) in blocks {
            header += Array(n.utf8) + [0]
            let off = headerLen + code.count
            header += [UInt8(off & 255), UInt8((off >> 8) & 255), UInt8((off >> 16) & 255), UInt8((off >> 24) & 255)]
            code += c
        }
        header.append(255)
        return header + code
    }

    private func makeFt2Host(events: [Int: [UInt8]]) throws -> MockHost {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("evm1053-\(UUID().uuidString)")
        let data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var ev = events
        if ev[0] == nil { ev[0] = buildEvent([("begin", ins(36))]) }
        for (id, bytes) in ev {
            try Data(bytes).write(to: data.appendingPathComponent(String(format: "event%02ld.dat", id)))
        }
        let vfs = try GameVfs(source: root, cacheDir: nil)
        XCTAssertEqual(vfs.version, .ft2)
        return MockHost(vfs: vfs, ft2: true)
    }

    func testSub24Sub30BlackoutAndSub33DepthLayer() throws {
        // SUB 24 (arg 0) -> mode 1, SUB 30 -> mode 2, SUB 20 -> cleared.
        let host = try makeFt2Host(events: [1: buildEvent([("begin", cat(
            ins(0, vi(24), vi(0)), ins(36)))])])
        let vm = EventVm(host)
        vm.startScript(1, "begin"); vm.update(0)
        XCTAssertEqual(host.ft2BlackoutMode, 1)

        let host2 = try makeFt2Host(events: [1: buildEvent([("begin", cat(
            ins(0, vi(30), vi(0)), ins(0, vi(20), vi(0)), ins(36)))])])
        let vm2 = EventVm(host2)
        vm2.startScript(1, "begin"); vm2.update(0)
        XCTAssertEqual(host2.ft2BlackoutMode, 0, "SUB 20 clears the blackout")

        // SUB 33: arg 0 -> back layer (-1), non-0 -> front layer (+1); visibility forced on.
        let host3 = try makeFt2Host(events: [1: buildEvent([("begin", cat(
            ins(0, vi(33), vi(1000), vi(0)), ins(0, vi(33), vi(1001), vi(1)), ins(36)))])])
        let back = unit(1000, 1, 3, 3); back.visible = false; back.slotIndex = 10
        let front = unit(1001, 1, 3, 3); front.visible = false; front.slotIndex = 11
        host3.units[10] = back; host3.units[11] = front
        let vm3 = EventVm(host3)
        vm3.startScript(1, "begin"); vm3.update(0)
        XCTAssertEqual(back.eventDepthLayer, -1)
        XCTAssertEqual(front.eventDepthLayer, 1)
        XCTAssertTrue(back.visible && front.visible)
    }

    func testLoopSfxStopRules() throws {
        // Loop "*drumroll" then empty WAV with no voice since: stopLoopSfx fires.
        let host = try makeFt2Host(events: [1: buildEvent([("begin", cat(
            ins(16, cs("*drumroll")), ins(16, cs("")), ins(36)))])])
        let vm = EventVm(host)
        vm.startScript(1, "begin"); vm.update(0)
        XCTAssertTrue(host.log.contains("wav *drumroll true"))
        XCTAssertTrue(host.log.contains("stoploop"), "empty WAV stops the drumroll loop")

        // Voice played since the loop started: empty WAV stops only the voice, loop kept
        // (church ambience survives dialogue voice stops).
        let host2 = try makeFt2Host(events: [1: buildEvent([("begin", cat(
            ins(16, cs("*church")), ins(16, cs("voice1")), ins(16, cs("")), ins(36)))])])
        let vm2 = EventVm(host2)
        vm2.startScript(1, "begin"); vm2.update(0)
        XCTAssertFalse(host2.log.contains("stoploop"), "church loop survives a voice stop")
        XCTAssertGreaterThan(host2.voiceStops, 0)
    }

    func testVsl26TickBurstSoundAtTick8() throws {
        // Without real BMPs no layers are added, but the burst WAV still fires at tick 8.
        let host = try makeFt2Host(events: [1: buildEvent([("begin", ins(36))])])
        let vm = EventVm(host)
        vm.renderFt2Vsl26Tick(7)
        XCTAssertFalse(host.log.contains("wav burst false"))
        vm.renderFt2Vsl26Tick(8)
        XCTAssertTrue(host.log.contains("wav burst false"))
    }

    // MARK: - real-data checks (mirror Android verifyReport1230)

    func testFt2JohnGuestAndBehemothWithRealData() throws {
        guard let path = ProcessInfo.processInfo.environment["FT2_ZIP"] else {
            throw XCTSkip("FT2_ZIP not set")
        }
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        XCTAssertTrue(e.registerGameSource(URL(fileURLWithPath: path), .ft2, false))
        XCTAssertTrue(e.launchGame(.ft2))
        // Stage 52: John (uid 23, team 0) must land in a party slot, player-controlled.
        e.loadMap(52)
        e.loadStageUnits(52)
        e.onEventStartBattle()
        let john = try XCTUnwrap(e.findUnitById(23))
        XCTAssertEqual(john.team, 0)
        XCTAssertLessThan(john.slotIndex, 10, "guest ally placed in a party slot")
        XCTAssertTrue(john.isPlayerControlled())
        // Stage 46: Behemoth race 23 spawns facing front.
        e.loadMap(46)
        e.loadStageUnits(46)
        let behemoth = try XCTUnwrap((10..<50).compactMap { e.units[$0] }.first { $0.raceId == 23 && $0.isActive() })
        XCTAssertEqual(behemoth.dir, 0)
        XCTAssertTrue(behemoth.hasFixedFrontFacing(true))
    }

    func testFt1OrderKeepsDesignatedFacingWithRealData() throws {
        guard let path = ProcessInfo.processInfo.environment["FT1_ZIP"] else {
            throw XCTSkip("FT1_ZIP not set")
        }
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        XCTAssertTrue(e.registerGameSource(URL(fileURLWithPath: path), .ft1, false))
        XCTAssertTrue(e.launchGame(.ft1))
        let gd = try XCTUnwrap(e.data)
        let order = try XCTUnwrap(gd.getMagic(31))
        XCTAssertEqual(order.aoeType, 3, "Order #31 is the caster-centered ring")
    }
}
