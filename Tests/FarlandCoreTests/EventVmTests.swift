import XCTest
@testable import FarlandCore

/// Recording stand-in for GameEngine. Only the calls the tests care about are logged.
final class MockHost: EventVmHost {
    var config = GameConfig()
    var cheats = CheatState()
    var currentStage = 1
    var units = [FarlandCore.Unit?](repeating: nil, count: 50)
    var lastCombatAttacker: FarlandCore.Unit? = nil
    var lastCombatDefender: FarlandCore.Unit? = nil
    var ft1EventPaletteDimmed = false
    var ft2MapPaletteDimmed = false
    var ft2BlackoutMode = 0
    var episodeTitle = ""
    var clearObjective = ""
    var savedEventLabel = ""

    let vfs: GameVfs
    let data: GameData
    let ft2: Bool
    var speed = 1
    var log: [String] = []
    var voiceStops = 0
    func stopVoice() { voiceStops += 1 }

    init(vfs: GameVfs, ft2: Bool) {
        self.vfs = vfs
        self.ft2 = ft2
        self.data = GameData.load(vfs, hard: false, newData: false)
    }

    func getVfs() -> GameVfs { vfs }
    func getData() -> GameData { data }
    func isFt2() -> Bool { ft2 }
    func getEffectiveSpeed() -> Int { speed }
    func findUnitById(_ id: Int) -> FarlandCore.Unit? { units.compactMap { $0 }.first { $0.unitId == id } }
    func getSpriteForUnit(_ unit: FarlandCore.Unit) -> ApdSprite? { nil }
    func getSpriteCached(_ name: String) -> ApdSprite? { nil }
    func getFaceCached(_ id: Int) -> BmpImage? { nil }
    func isFading() -> Bool { false }
    func isBgmFading() -> Bool { false }
    func isCamPanning() -> Bool { false }
    func gotItemMessage(_ unit: FarlandCore.Unit?, _ itemName: String) -> String { "got " + itemName }
    func gotGoldMessage(_ gold: Int) -> String { "gold \(gold)" }

    func startFade(_ fadeIn: Bool, _ speed: Int) { log.append("fade \(fadeIn) \(speed)") }
    func finishFadeImmediately() {}
    func finishCamPanImmediately() {}
    func centerCameraOnTile(_ x: Int, _ y: Int) { log.append("center \(x) \(y)") }
    func startEventCameraScroll(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ nowMs: Int64) {}
    func resetVisualEffectsImmediate() {}
    func setPaletteTint(_ r: Float, _ g: Float, _ b: Float, _ speed: Float) { log.append("tint \(r) \(g) \(b) \(speed)") }
    func resetPaletteTint(_ speed: Float) { log.append("untint \(speed)") }
    func setWhiteOut(_ amount: Float, _ speed: Float) {}
    func triggerWhiteFlash(_ amount: Float, _ speed: Float) {}
    func triggerScreenShake(_ amplitude: Int, _ durationMs: Int64) {}
    func startFt1EventPalette(_ nowMs: Int64) {}
    func dimFt2MapPalette(_ level: Int) {}
    func setUnitAlphaFade(_ unit: FarlandCore.Unit, _ from: Float, _ to: Float, _ speed: Float) {}
    func showBanner(_ text: String, _ durationMs: Int64) { log.append("banner \(text)") }
    func showStoryOverlay(_ text: String, _ kind: String) { log.append("overlay \(kind)") }

    func playWav(_ name: String, _ loop: Bool) { log.append("wav \(name) \(loop)") }
    func stopLoopSfx() { log.append("stoploop") }
    func playBgm(_ track: Int) { log.append("bgm \(track)") }
    func stopBgm() { log.append("stopbgm") }
    func fadeBgm(_ nowMs: Int64, _ a: Int, _ b: Int) {}

    func loadMap(_ id: Int) { log.append("map \(id)") }
    func loadStageUnits(_ id: Int) {}
    func removeUnitById(_ id: Int) {}
    func clearNonPartyUnits() { log.append("clearNonParty") }
    func clearAllUnits() {}
    func spawnEventProp(_ id: Int, _ apd: String?, _ x: Int, _ y: Int) { log.append("spawn \(id) \(apd ?? "nil") \(x) \(y)") }
    func startScriptWalk(_ unit: FarlandCore.Unit, _ anim: String?, _ path: String, _ nowMs: Int64) {}
    func refreshAllUnitsForTurn() {}
    func promoteFt1Hero(_ a: Int, _ b: Int, _ c: Int) {}
    func copyDoppelgangerStats(_ attacker: FarlandCore.Unit?, _ defender: FarlandCore.Unit?) {}
    func addGold(_ gold: Int) { log.append("gold+ \(gold)") }
    func giveItemToParty(_ itemId: Int, _ count: Int) -> Bool { true }
    func giveItemToUnitOrParty(_ unitId: Int, _ itemId: Int) -> Bool { true }
    func consumePartyItem(_ itemId: Int, _ count: Int) -> Bool { true }
    func restPartyBetweenStages() {}

    func openShopFromEvent(_ items: [Int]) { log.append("shop \(items)") }
    func openExpDistFromEvent(_ exp: Int) { log.append("expdist \(exp)") }
    func setTownAccess(_ spot: Int, _ allowed: Bool) {}
    func setTownTime(_ time: Int) {}
    func enterTownMode() { log.append("town") }
    func exitEventToTitle() { log.append("title") }
    func onEventStartBattle() { log.append("battle") }
    func onEventFinished() { log.append("onEventFinished") }
    func onStageCompleted() { log.append("onStageCompleted") }
}

final class EventVmTests: XCTestCase {
    // MARK: script assembly helpers

    /// varint: one signed byte (-127...127), otherwise 0x80 + LE int32 (0x80 itself is the escape marker).
    private func vi(_ v: Int) -> [UInt8] {
        if v >= -127 && v <= 127 { return [UInt8(bitPattern: Int8(v))] }
        let u = UInt32(bitPattern: Int32(v))
        return [0x80, UInt8(u & 255), UInt8((u >> 8) & 255), UInt8((u >> 16) & 255), UInt8((u >> 24) & 255)]
    }
    private func cs(_ s: String) -> [UInt8] { Array(s.utf8) + [0] }
    private func ins(_ op: Int, _ parts: [UInt8]...) -> [UInt8] { [255, UInt8(op)] + parts.flatMap { $0 } }
    private func cat(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

    /// EVENTnn.DAT layout: (name\0, int32 LE offset)* 0xFF, then code.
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

    private func makeHost(ft2: Bool = false, events: [Int: [UInt8]]) throws -> MockHost {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("evm-\(UUID().uuidString)")
        let data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var ev = events
        if ft2 && ev[0] == nil { ev[0] = buildEvent([("begin", ins(36))]) }
        for (id, bytes) in ev {
            try Data(bytes).write(to: data.appendingPathComponent(String(format: "event%02ld.dat", id)))
        }
        let vfs = try GameVfs(source: root, cacheDir: nil)
        XCTAssertEqual(vfs.version, ft2 ? .ft2 : .ft1)
        return MockHost(vfs: vfs, ft2: ft2)
    }

    private func run(_ host: MockHost, id: Int = 1, label: String = "begin") -> EventVm {
        let vm = EventVm(host)
        vm.startScript(id, label)
        return vm
    }

    // MARK: tests

    func testFadeInRestoresFt2MapPaletteDimming() throws {
        // Android v1.0.36 (guild Elizabeth): SUB 7 dims the FT2 map palette to 60%, then OP 0x03
        // black fade + OP 0x02 fade-in restored only fadeAlpha, leaving the scene dark.
        let host = try makeHost(ft2: true, events: [1: buildEvent([("begin", cat(
            ins(2, vi(10)), ins(36)))])])
        host.ft2MapPaletteDimmed = true
        let vm = run(host)
        vm.update(0)
        XCTAssertFalse(host.ft2MapPaletteDimmed)
        XCTAssertTrue(host.log.contains("untint 50.0"))
        XCTAssertTrue(host.log.contains("fade false 10"))
        let untint = try XCTUnwrap(host.log.firstIndex(of: "untint 50.0"))
        let fade = try XCTUnwrap(host.log.firstIndex(of: "fade false 10"))
        XCTAssertLessThan(untint, fade)                          // palette restored before fade-in

        // Without dimming, OP 0x02 must not touch the palette.
        let plain = try makeHost(ft2: true, events: [1: buildEvent([("begin", cat(
            ins(2, vi(10)), ins(36)))])])
        run(plain).update(0)
        XCTAssertFalse(plain.log.contains("untint 50.0"))
        XCTAssertTrue(plain.log.contains("fade false 10"))
    }

    func testFt1VariableArithmetic() throws {
        let host = try makeHost(events: [1: buildEvent([("begin", cat(
            ins(41, cs("a"), vi(5)), ins(42, cs("a"), vi(3)), ins(44, cs("a"), vi(8)), ins(36)))])])
        let vm = run(host)
        XCTAssertTrue(vm.isRunning())
        vm.update(0)
        XCTAssertEqual(vm.vars[0], 8)
        XCTAssertTrue(vm.eqFlag)
        XCTAssertFalse(vm.ltFlag)
        XCTAssertFalse(vm.isRunning())
        XCTAssertEqual(host.log.last, "onEventFinished")
    }

    func testFt1DoesNotWrapToShortButFt2Does() throws {
        let ft1 = try makeHost(events: [1: buildEvent([("begin", cat(ins(41, cs("a"), vi(40000)), ins(36)))])])
        let vm1 = run(ft1); vm1.update(0)
        XCTAssertEqual(vm1.vars[0], 40000)

        let ft2 = try makeHost(ft2: true, events: [1: buildEvent([("begin", cat(
            ins(41, vi(0), vi(40000)), ins(36)))])])
        let vm2 = run(ft2); vm2.update(0)
        XCTAssertEqual(vm2.vars[0], -25536)                      // (short) 40000

        let ft2b = try makeHost(ft2: true, events: [1: buildEvent([("begin", cat(
            ins(41, vi(0), vi(30000)), ins(42, vi(0), vi(30000)), ins(36)))])])
        let vm3 = run(ft2b); vm3.update(0)
        XCTAssertEqual(vm3.vars[0], -5536)                       // (short) 60000
    }

    func testBitOpsWrapToShort() throws {
        let host = try makeHost(events: [1: buildEvent([
            ("a", cat(ins(55, vi(0), vi(15)), ins(58, vi(0), vi(15)), ins(36))),
            ("b", cat(ins(56, vi(0), vi(15)), ins(58, vi(0), vi(15)), ins(57, vi(0), vi(3)), ins(36))),
        ])])
        let vm = EventVm(host)
        vm.startScript(1, "a"); vm.update(0)
        XCTAssertEqual(vm.vars[0], -32768)                       // (short)(1 << 15)
        XCTAssertTrue(vm.eqFlag)
        vm.startScript(1, "b"); vm.update(0)
        XCTAssertEqual(vm.vars[0], 8)
        XCTAssertFalse(vm.eqFlag)
    }

    func testBitTestWithBadIndexDoesNotConsumeOperand() throws {
        // Java short-circuits `idx valid && (vars[idx] & (1 << readVarInt))`: the operand is NOT read for a bad index.
        // The stray operand byte 0x05 is then skipped as a non-0xFF byte, so the script still reaches its end.
        let host = try makeHost(events: [1: buildEvent([("begin", cat(ins(58, vi(120), vi(5)), ins(41, cs("a"), vi(1)), ins(36)))])])
        let vm = run(host); vm.update(0)
        XCTAssertFalse(vm.eqFlag)
        XCTAssertEqual(vm.vars[0], 1)
    }

    func testWaitOpcodeBlocksUntilDeadline() throws {
        let host = try makeHost(events: [1: buildEvent([("begin", cat(ins(1, vi(100)), ins(41, cs("a"), vi(7)), ins(36)))])])
        let vm = run(host)
        vm.update(0)
        XCTAssertEqual(vm.vars[0], 0); XCTAssertTrue(vm.isRunning())
        vm.update(99)
        XCTAssertEqual(vm.vars[0], 0)
        vm.update(100)
        XCTAssertEqual(vm.vars[0], 7); XCTAssertFalse(vm.isRunning())
    }

    func testWaitScalesWithSpeed() throws {
        let host = try makeHost(events: [1: buildEvent([("begin", cat(ins(1, vi(100)), ins(41, cs("a"), vi(7)), ins(36)))])])
        host.speed = 2
        let vm = run(host)
        vm.update(0); vm.update(49)
        XCTAssertEqual(vm.vars[0], 0)
        vm.update(50)
        XCTAssertEqual(vm.vars[0], 7)
    }

    func testConditionalJumpAndGoto() throws {
        let host = try makeHost(events: [1: buildEvent([
            ("begin", cat(ins(41, cs("a"), vi(1)), ins(44, cs("a"), vi(1)), ins(39, vi(1), cs("yes")),
                          ins(41, cs("b"), vi(99)), ins(36))),
            ("yes", cat(ins(41, cs("c"), vi(5)), ins(36))),
        ])])
        let vm = run(host); vm.update(0)
        XCTAssertEqual(vm.vars[0], 1)
        XCTAssertEqual(vm.vars[1], 0)                            // skipped by the jump
        XCTAssertEqual(vm.vars[2], 5)
    }

    func testCallAndReturn() throws {
        let host = try makeHost(events: [1: buildEvent([
            ("begin", cat(ins(46, cs("sub")), ins(41, cs("b"), vi(2)), ins(36))),
            ("sub", cat(ins(41, cs("a"), vi(1)), ins(47))),
        ])])
        let vm = run(host); vm.update(0)
        XCTAssertEqual(vm.vars[0], 1)
        XCTAssertEqual(vm.vars[1], 2)
    }

    func testRefreshOpcodeRestoresTheCutsceneSpritesOfThePartyOnly() throws {
        let host = try makeHost(ft2: true, events: [1: buildEvent([("begin", cat(ins(35), ins(36)))])])
        let al = FarlandCore.Unit(); al.unitId = 2; al.spriteSuffix = "c"; al.customApdName = "CHAR_01C"
        let prop = FarlandCore.Unit(); prop.unitId = 101; prop.team = 7; prop.customApdName = "char_01d"; prop.visible = true
        host.units[1] = al
        host.units[20] = prop
        let vm = run(host); vm.update(0)
        XCTAssertEqual(al.spriteSuffix, "a")                      // Android v1.0.6: Al no longer keeps the blanket costume
        XCTAssertNil(al.customApdName)
        XCTAssertEqual(prop.customApdName, "char_01d")            // event props keep their own sprite ...
        XCTAssertFalse(prop.visible)                              // ... and are hidden as before (FT2)
    }

    func testEndlessLoopYieldsAfter256Instructions() throws {
        let host = try makeHost(events: [1: buildEvent([("begin", ins(32, cs("begin")))])])
        let vm = run(host)
        vm.update(0)                                             // must return (budget), not hang
        XCTAssertTrue(vm.isRunning())
    }

    func testOpcode19ReadsApdNameThenFallsThroughToSpawn() throws {
        let host = try makeHost(events: [1: buildEvent([("begin", cat(
            ins(19, cs("char_x"), vi(5), vi(1), vi(2)), ins(20, vi(6), vi(3), vi(4)), ins(36)))])])
        let vm = run(host); vm.update(0)
        XCTAssertEqual(host.log.filter { $0.hasPrefix("spawn") }, ["spawn 5 char_x 1 2", "spawn 6 char_x 3 4"])
    }

    func testFt2SpawnReusedUnitBecomesCutsceneTeam() throws {
        // Android v1.0.31: EVENT03's lost child must leave with the cutscene units.
        let host = try makeHost(ft2: true, events: [1: buildEvent([("begin", cat(
            ins(20, vi(77), vi(3), vi(4)), ins(36)))])])
        let child = FarlandCore.Unit()
        child.slotIndex = 15; child.unitId = 77; child.team = 7
        host.units[15] = child
        let hero = FarlandCore.Unit()
        hero.slotIndex = 0; hero.unitId = 1; hero.team = 0
        host.units[0] = hero
        let vm = run(host); vm.update(0)
        XCTAssertEqual(child.team, FarlandCore.Unit.TEAM_NPC_ALLY)
        XCTAssertEqual(hero.team, 0)
    }

    func testDialogueThenClickWait() throws {
        let host = try makeHost(events: [1: buildEvent([("begin", cat(
            ins(4, vi(3), [0, 0]), ins(6, cs("[ab]Hello")), ins(24, vi(0)), ins(41, cs("a"), vi(1)), ins(36)))])])
        let vm = run(host); vm.update(0)
        XCTAssertTrue(vm.isWaitingForClick())
        XCTAssertTrue(vm.isActiveBoxTop())
        XCTAssertTrue(vm.topBox.active)
        XCTAssertEqual(vm.topBox.speakerId, 3)
        XCTAssertEqual(vm.topBox.lines, ["Hello"])
        XCTAssertEqual(vm.vars[0], 0)
        vm.update(10)                                            // still waiting for the click
        XCTAssertEqual(vm.vars[0], 0)
        vm.onUserConfirm()
        vm.update(20)
        XCTAssertEqual(vm.vars[0], 1)
        XCTAssertFalse(vm.topBox.active)                          // cleared by finishEvent
    }

    func testAdvancingADialogueLineCutsTheVoiceAtOnce() throws {
        let host = try makeHost(events: [1: buildEvent([("begin", cat(
            ins(4, vi(3), [0, 0]), ins(6, cs("[ab]Hello")), ins(24, vi(0)), ins(41, cs("a"), vi(1)), ins(36)))])])
        let vm = run(host); vm.update(0)
        XCTAssertTrue(vm.isWaitingForClick())
        XCTAssertEqual(host.voiceStops, 0)
        vm.update(10)                                            // waiting is not advancing
        XCTAssertEqual(host.voiceStops, 0)
        vm.onUserConfirm()
        XCTAssertEqual(host.voiceStops, 1)                       // cut on the tap itself, before the VM runs on
        vm.update(20)
        XCTAssertEqual(host.voiceStops, 1)
        vm.onUserConfirm()                                       // nothing to advance any more
        XCTAssertEqual(host.voiceStops, 1)
    }

    func testFt2YesNoSubOp() throws {
        let host = try makeHost(ft2: true, events: [1: buildEvent([("begin", cat(
            ins(0, vi(8), cs("Go?")), ins(41, vi(0), vi(1)), ins(36)))])])
        let vm = run(host); vm.update(0)
        XCTAssertTrue(vm.isWaitingForYesNo())
        XCTAssertEqual(vm.yesNoPrompt, "Go?")
        vm.update(5)
        XCTAssertEqual(vm.vars[0], 0)
        vm.onYesNoAnswer(true)
        XCTAssertTrue(vm.eqFlag)
        vm.update(10)
        XCTAssertEqual(vm.vars[0], 1)
    }

    func testFt2RewardAppliesExpCheatAndBlocksUntilClosed() throws {
        let host = try makeHost(ft2: true, events: [1: buildEvent([("begin", cat(
            ins(0, vi(9), vi(100), vi(10)), ins(41, vi(0), vi(1)), ins(36)))])])
        host.cheats.expMultiplier5x = true
        let vm = run(host); vm.update(0)
        XCTAssertTrue(host.log.contains("gold+ 100"))
        XCTAssertTrue(host.log.contains("expdist 50"))
        vm.update(5)
        XCTAssertEqual(vm.vars[0], 0)                            // waiting for the exp screen
        vm.onExpDistClosed()
        vm.update(6)
        XCTAssertEqual(vm.vars[0], 1)
    }

    func testFt1SubOp21RevivesGantPresentation() throws {
        // Android v1.0.31 (FT.EXE 0x41c4f0): EVENT09 'complete' SUB 21 shows the defeated 건트 (uid 15)
        // recovering — still STATUS_DEAD, but visible/opaque, eventPosed, looping f.event/b.event by facing.
        for (dir, clip, flipped) in [(0, "f.event", false), (1, "f.event", true), (2, "b.event", true), (3, "b.event", false)] {
            let host = try makeHost(events: [9: buildEvent([("complete", cat(ins(0, vi(21)), ins(36)))])])
            let gant = FarlandCore.Unit()
            gant.unitId = 15; gant.team = 2; gant.raceId = 55; gant.dir = dir
            gant.status = FarlandCore.Unit.STATUS_DEAD; gant.curHp = 0
            gant.visible = false; gant.spriteAlpha = 0; gant.spriteAlphaTarget = 0
            gant.dyingStartMs = 100; gant.dyingUntilMs = 200
            host.units[15] = gant
            let vm = run(host, id: 9, label: "complete"); vm.update(1000)
            XCTAssertTrue(gant.visible, "dir \(dir)")
            XCTAssertEqual(gant.spriteAlpha, 1); XCTAssertEqual(gant.spriteAlphaTarget, 1)
            XCTAssertEqual(gant.dyingStartMs, 0); XCTAssertEqual(gant.dyingUntilMs, 0)
            XCTAssertEqual(gant.activeAnimName, clip, "dir \(dir)")
            XCTAssertTrue(gant.animLoop)
            XCTAssertTrue(gant.eventPosed)
            XCTAssertTrue(gant.hasScriptedAnimation())
            XCTAssertEqual(gant.scriptedAnimFlipped, flipped, "dir \(dir)")
            XCTAssertFalse(gant.scriptedAnimDisplacement)
            XCTAssertEqual(gant.status, FarlandCore.Unit.STATUS_DEAD)   // presentation only, still fallen
        }
        // No 건트 on the map: a no-op, the script still runs to its end.
        let host = try makeHost(events: [9: buildEvent([("complete", cat(ins(0, vi(21)), ins(36)))])])
        let vm = run(host, id: 9, label: "complete"); vm.update(0)
        XCTAssertFalse(vm.isRunning())
    }

    func testFt1TimerSubOpIsCappedAt3000() throws {
        let host = try makeHost(events: [1: buildEvent([("begin", cat(
            ins(0, vi(45), vi(10000)), ins(41, cs("a"), vi(9)), ins(36)))])])
        let vm = run(host); vm.update(0)
        XCTAssertEqual(vm.vars[0], 0)
        vm.update(2999)
        XCTAssertEqual(vm.vars[0], 0)
        vm.update(3000)
        XCTAssertEqual(vm.vars[0], 9)
    }

    func testStageCompleteRoutesToOnStageCompleted() throws {
        let host = try makeHost(events: [1: buildEvent([("begin", cat(ins(30), ins(36)))])])
        let vm = run(host); vm.update(0)
        XCTAssertEqual(host.log.last, "onStageCompleted")
        XCTAssertFalse(host.log.contains("onEventFinished"))
        XCTAssertTrue(host.log.contains("clearNonParty"))
    }

    func testStartScriptMissingLabelStops() throws {
        let host = try makeHost(events: [1: buildEvent([("begin", ins(36))])])
        let vm = run(host, label: "nope")
        XCTAssertFalse(vm.isRunning())
        let vm2 = run(host, id: 42)                               // no such event file
        XCTAssertFalse(vm2.isRunning())
    }

    func testFt2FallsBackToScriptZeroForSharedLabels() throws {
        let host = try makeHost(ft2: true, events: [
            0: buildEvent([("common", cat(ins(41, vi(0), vi(77)), ins(36)))]),
            5: buildEvent([("begin", ins(36))]),
        ])
        let vm = run(host, id: 5, label: "common")
        XCTAssertTrue(vm.isRunning())
        vm.update(0)
        XCTAssertEqual(vm.vars[0], 77)
    }

    func testFt2PaletteOpcodeUsesTintSpeedFormula() throws {
        let host = try makeHost(ft2: true, events: [1: buildEvent([("begin", cat(
            ins(0, vi(25), vi(0)), ins(0, vi(25), vi(6)), ins(36)))])])
        let vm = run(host); vm.update(0)
        let tints = host.log.filter { $0.hasPrefix("tint") }
        XCTAssertEqual(tints, ["tint 1.2 1.1 1.0 50.0", "tint 1.2 1.1 1.0 4.0"])   // v<=0 -> 50, else max(1, 24/v)
    }

    // MARK: static helpers

    func testStripDialogueTags() {
        XCTAssertEqual(EventVm.stripDialogueTags("[ab]Hello"), "Hello")
        XCTAssertEqual(EventVm.stripDialogueTags("[toolongtag]X"), "[toolongtag]X")   // > 5 chars: kept
        XCTAssertEqual(EventVm.stripDialogueTags("[ab"), "[ab")                        // no closing bracket
        XCTAssertEqual(EventVm.stripDialogueTags("a\u{3000}\u{3000}b"), "a b")        // ideographic spaces collapse
        XCTAssertEqual(EventVm.stripDialogueTags("a   b"), "a b")
        XCTAssertEqual(EventVm.stripDialogueTags("end]"), "end")                       // trailing ']' dropped
        XCTAssertEqual(EventVm.stripDialogueTags("abc\u{300D}"), "abc")               // trailing 」 without 「
        XCTAssertEqual(EventVm.stripDialogueTags("\u{300C}abc\u{300D}"), "\u{300C}abc\u{300D}")
        XCTAssertEqual(EventVm.stripDialogueTags("  pad  "), "pad")
        XCTAssertEqual(EventVm.stripDialogueTags(nil), "")
    }

    func testVarIndex() {
        XCTAssertEqual(EventVm.varIndex("a"), 0)
        XCTAssertEqual(EventVm.varIndex("Zeta"), 25)
        XCTAssertEqual(EventVm.varIndex("1"), -1)
        XCTAssertEqual(EventVm.varIndex(""), -1)
        XCTAssertEqual(EventVm.varIndex(nil), -1)
    }

    func testFt2OpeningCutTicks() {
        XCTAssertEqual(EventVm.getFt2OpeningCutTicks(0), 14)
        XCTAssertEqual(EventVm.getFt2OpeningCutTicks(15), 22)
        XCTAssertEqual(EventVm.getFt2OpeningCutTicks(17), 36)
        XCTAssertEqual(EventVm.getFt2OpeningCutTicks(18), 0)
        XCTAssertEqual(EventVm.getFt2OpeningCutTicks(-1), 0)
    }
}
