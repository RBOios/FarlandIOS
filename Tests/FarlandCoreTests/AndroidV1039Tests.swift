import XCTest
@testable import FarlandCore

/// Android v1.0.39 transplant: face-button orders (virtual/physical), fairy heal
/// revalidation, 라딧슈 spelling. Original-mode native parts (DLG 162 EXP rows,
/// FACE portraits, guest heal hook) have no unit-test target and need device checks.
final class AndroidV1039Tests: XCTestCase {

    // MARK: FaceLayout

    func testFaceLayoutPresetsAndFallback() {
        XCTAssertEqual(FaceLayout.valid(nil, xbox: false), "BAYX")
        XCTAssertEqual(FaceLayout.valid(nil, xbox: true), "ABXY")
        XCTAssertEqual(FaceLayout.valid("XAYB", xbox: false), "XAYB")
        XCTAssertEqual(FaceLayout.valid("AAAA", xbox: true), "ABXY")
        XCTAssertEqual(FaceLayout.valid("ABX", xbox: false), "BAYX")
        XCTAssertEqual(FaceLayout.name("BAYX"), "닌텐도")
        XCTAssertEqual(FaceLayout.name("ABXY"), "Xbox")
        XCTAssertEqual(FaceLayout.name("XAYB"), "사용자 지정")
        XCTAssertEqual(FaceLayout.summary(virtual: "BAYX", physical: "BAYX"), "닌텐도")
        XCTAssertEqual(FaceLayout.summary(virtual: "BAYX", physical: "ABXY"), "개별 지정")
    }

    func testFaceLayoutSwapAllPermutations() {
        // Every one of the 24 orders: swapping any position/action keeps a permutation.
        func perms(_ s: [Character]) -> [[Character]] {
            if s.count <= 1 { return [s] }
            return s.flatMap { c in perms(s.filter { $0 != c }).map { [c] + $0 } }
        }
        let all = perms(Array("ABXY"))
        XCTAssertEqual(all.count, 24)
        for order in all {
            let o = String(order)
            for pos in 0..<4 {
                for action in Array("ABXY") {
                    let swapped = FaceLayout.swap(o, position: pos, action: action)
                    XCTAssertEqual(Set(swapped), Set("ABXY"), "\(o) pos \(pos) action \(action)")
                    XCTAssertEqual(Array(swapped)[pos], action)
                }
            }
        }
        // HANDOFF manual case: 아래 X / 오른쪽 A / 왼쪽 Y / 위 B.
        XCTAssertEqual(FaceLayout.swap("BAYX", position: 0, action: "X"), "XAYB")
        XCTAssertEqual(FaceLayout.swap("BAYX", position: 1, action: "B"), "ABYX")
    }

    func testFaceOrdersRoundTripIndependentAndLegacy() {
        let p = GameEngineTests.MockPlatform()
        // Legacy bool only: both orders follow it.
        p.store["xboxControllerLayout"] = "true"
        let legacy = GameConfig(); legacy.load(p)
        XCTAssertEqual(legacy.virtualFace(), "ABXY")
        XCTAssertEqual(legacy.physicalFace(), "ABXY")
        // Custom virtual, Xbox physical: independent round-trip.
        let a = GameConfig()
        a.setFaces(virtual: "XAYB", physical: "ABXY")
        XCTAssertFalse(a.xboxControllerLayout)   // legacy bool follows the virtual preset only
        a.save(p)
        XCTAssertEqual(p.store["virtualFace"], "XAYB")
        XCTAssertEqual(p.store["physicalFace"], "ABXY")
        let b = GameConfig(); b.load(p)
        XCTAssertEqual(b.virtualFace(), "XAYB")
        XCTAssertEqual(b.physicalFace(), "ABXY")
        XCTAssertEqual(b.faceSummary(), "개별 지정")
        // LauncherSettings shares the same keys.
        var s = LauncherSettings()
        s.setFaces(virtual: "XAYB", physical: "BAYX")
        s.save(p)
        let loaded = LauncherSettings.load(p)
        XCTAssertEqual(loaded.virtualFace, "XAYB")
        XCTAssertEqual(loaded.physicalFace, "BAYX")
        let cfg = GameConfig(); cfg.load(p)
        XCTAssertEqual(cfg.virtualFace(), "XAYB")
        XCTAssertEqual(cfg.physicalFace(), "BAYX")
    }

    // MARK: fairy heal revalidation

    private func unit(_ team: Int, _ x: Int, _ y: Int, hp: Int = 30, maxHp: Int = 30) -> FarlandCore.Unit {
        let u = FarlandCore.Unit()
        u.unitId = 1; u.team = team; u.raceId = 1; u.level = 5
        u.curHp = hp; u.maxHp = maxHp; u.curMp = 20; u.maxMp = 20
        u.mapX = x; u.mapY = y
        return u
    }

    private func heal(_ id: Int, minRange: Int = 1, maxRange: Int = 6, aoeType: Int = 0) -> GameData.MagicDef {
        GameData.MagicDef(id: id, name: "힐\(id)", shortTag: "", desc: "", learnLevel: 1,
                          mpCost: 1, elemFW: 0, elemWE: 0, elemLD: 0,
                          minRange: minRange, maxRange: maxRange, apdName: "", wavName: "",
                          targetSide: 1, aoeType: aoeType, learnMask: 0)
    }

    func testValidateHealRetargetsToWoundedAlly() {
        for id in [22, 32, 40] {
            let caster = unit(2, 5, 5)              // enemy side
            let wounded = unit(2, 7, 5, hp: 10)
            let full = unit(2, 5, 7)
            let foe = unit(0, 6, 5, hp: 5)          // wounded player: not a heal target
            let d = EnemyAI.Decision()
            d.castMagic = heal(id)
            d.magicTargetX = 0; d.magicTargetY = 0  // stale tile
            Ft1NativeAI.validateHeal(d, caster, [caster, wounded, full, foe])
            XCTAssertNotNil(d.castMagic, "id \(id)")
            XCTAssertEqual(d.magicTargetX, 7, "id \(id)")
            XCTAssertEqual(d.magicTargetY, 5, "id \(id)")
        }
    }

    func testValidateHealCancelsWithoutWoundedAlly() {
        let caster = unit(2, 5, 5)
        let full = unit(2, 6, 5)
        let far = unit(2, 5, 12, hp: 5)             // out of range (dist 7 > 6)
        let hidden = unit(2, 6, 6, hp: 5); hidden.status = 9
        let d = EnemyAI.Decision()
        d.castMagic = heal(40)
        Ft1NativeAI.validateHeal(d, caster, [caster, full, far, hidden])
        XCTAssertNil(d.castMagic)
        // Non-heal spells are untouched.
        let d2 = EnemyAI.Decision()
        d2.castMagic = heal(23)
        Ft1NativeAI.validateHeal(d2, caster, [caster, full])
        XCTAssertNotNil(d2.castMagic)
    }

    func testValidateHealSelfRangeAndAreaScore() {
        // Aid (minRange 1) cannot centre on the caster; Earth (minRange 0) can.
        let caster = unit(2, 5, 5, hp: 10)
        let d = EnemyAI.Decision()
        d.castMagic = heal(22, minRange: 1)
        Ft1NativeAI.validateHeal(d, caster, [caster])
        XCTAssertNil(d.castMagic)
        let d2 = EnemyAI.Decision()
        d2.castMagic = heal(32, minRange: 0)
        Ft1NativeAI.validateHeal(d2, caster, [caster])
        XCTAssertEqual(d2.magicTargetX, 5)
        // Area heal: two lightly wounded allies together beat one heavily wounded alone.
        // Pair score: (1+10)+(1+10)=22; alone: 1+90=91 -> alone wins; make pair heavier:
        let c2 = unit(2, 5, 5)
        let a1 = unit(2, 6, 5, hp: 10)   // 1+66=67, plus neighbour 67 -> 134
        let a2 = unit(2, 7, 5, hp: 10)
        let lone = unit(2, 5, 2, hp: 3)  // 1+90=91
        let d3 = EnemyAI.Decision()
        d3.castMagic = heal(40, minRange: 0, aoeType: 1)
        c2.level = 25                    // radius 2 (level - learnLevel >= 20)
        Ft1NativeAI.validateHeal(d3, c2, [c2, a1, a2, lone])
        XCTAssertEqual(d3.magicTargetX, 6)
        XCTAssertEqual(d3.magicTargetY, 5)
    }

    // MARK: 라딧슈

    func testRadishSpelling() {
        XCTAssertEqual(GameData.FT2_CHAR_NAMES[5], "라딧슈")
    }
}
