import XCTest
@testable import FarlandCore

/// Android v1.0.6 fixes ported to iOS: palette tint vs. black fade-out (FT1 stage 4 / 5 flashbacks) and Al's cutscene costume (FT2 stage 1).
final class GameEngineV106Tests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for r in roots { try? FileManager.default.removeItem(at: r) }
        roots = []
        super.tearDown()
    }

    private func make(ft2: Bool) throws -> GameEngine {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("v106-\(UUID().uuidString)")
        roots.append(root)
        for f in [ft2 ? "data/vsllst.dat" : "data/grplist.dat", "data/race.dat"] {
            let url = root.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: url)
        }
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        e.vfs = try GameVfs(source: root, cacheDir: nil)
        return e
    }

    // MARK: palette tint replaces a pending black fade-out

    func testVisibleTintFadesInThePreviousBlackFadeOut() throws {
        let e = try make(ft2: false)
        e.fadeAlpha = 1; e.fading = false; e.fadeToBlack = true      // OP 0x03 finished: the screen is fully black
        e.setPaletteTint(1.2, 1.0, 0.8, 8)                           // SUBOP 9 (16): flame-tinted flashback appears
        XCTAssertFalse(e.fadeToBlack)
        XCTAssertTrue(e.fading)                                      // the black fades away ...
        XCTAssertEqual(e.fadeSpeed, 8)                               // ... at the palette speed
        XCTAssertEqual(e.fadeAlpha, 1)
    }

    func testInstantTintClearsTheBlackAtOnce() throws {
        let e = try make(ft2: false)
        e.fadeAlpha = 1; e.fadeToBlack = true
        e.setPaletteTint(1, 1, 1, 60)
        XCTAssertEqual(e.fadeAlpha, 0)
        XCTAssertFalse(e.fading)
    }

    func testFadeInProgressTowardsBlackIsAlsoReplaced() throws {
        let e = try make(ft2: false)
        e.fadeAlpha = 0.4; e.fading = true; e.fadeToBlack = true
        e.setPaletteTint(1, 1, 1, 4)
        XCTAssertFalse(e.fadeToBlack)
        XCTAssertTrue(e.fading)
    }

    func testBlackTintAndPlainTintLeaveTheFadeAlone() throws {
        let e = try make(ft2: false)
        e.fadeAlpha = 1; e.fading = false; e.fadeToBlack = true
        e.setPaletteTint(0, 0, 0, 8)                                 // not visible: the black stays
        XCTAssertTrue(e.fadeToBlack)
        XCTAssertEqual(e.fadeAlpha, 1)
        let f = try make(ft2: false)
        f.setPaletteTint(1, 1, 1, 8)                                 // nothing to replace
        XCTAssertFalse(f.fading)
        XCTAssertEqual(f.fadeAlpha, 0)
    }

    // MARK: Al's costume

    func testReturningToTownRestoresTheCutsceneCostumes() throws {
        let e = try make(ft2: true)
        let al = FarlandCore.Unit(); al.unitId = 2; al.spriteSuffix = "c"; al.customApdName = "CHAR_01C"
        al.activeAnimName = "F.SET"; al.animLoop = false
        let karin = FarlandCore.Unit(); karin.unitId = 1
        let prop = FarlandCore.Unit(); prop.unitId = 101; prop.team = 7; prop.customApdName = "char_01d"
        e.units[1] = al; e.units[0] = karin; e.units[20] = prop
        al.maxHp = 40; al.curHp = 10; al.maxMp = 20; al.curMp = 3
        al.status = 2; al.buffAtk = 3; al.charged = 1
        e.enterTownMode()
        XCTAssertEqual(al.spriteSuffix, "a")
        XCTAssertNil(al.customApdName)
        XCTAssertEqual(al.activeAnimName, "SET")
        XCTAssertTrue(al.animLoop)
        // Android v1.0.34: returning to town restores the party (Al HP after the inn).
        XCTAssertEqual(al.curHp, 40)
        XCTAssertEqual(al.curMp, 10)
        XCTAssertEqual(al.status, 0)
        XCTAssertEqual(al.buffAtk, 0)
        XCTAssertEqual(al.charged, 0)
        XCTAssertEqual(prop.customApdName, "char_01d")               // slots 10+ are not party members
    }

    func testFt1TitleReturnDoesNotTouchTheParty() throws {
        let e = try make(ft2: false)
        let u = FarlandCore.Unit(); u.unitId = 2; u.spriteSuffix = "c"
        e.units[1] = u
        e.enterTownMode()                                            // FT1 goes to the title screen (Java returns early)
        XCTAssertEqual(u.spriteSuffix, "c")
    }
}
