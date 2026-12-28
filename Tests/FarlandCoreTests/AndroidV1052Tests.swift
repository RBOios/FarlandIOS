import XCTest
@testable import FarlandCore

/// Android v1.0.52 transplant: FT2 map load resets the camera to the viewport origin
/// (camMinX, camMinY) per FT2.EXE 0x42e597..0x42e5a0, so cutscenes without OP 0x0C/0x0D
/// (Day 7 cemetery STAGE38, Karin (14,25)->(7,25)) stay on-screen.
final class AndroidV1052Tests: XCTestCase {

    func testFt2ExplicitBoundsMapLoadStartsAtCameraOrigin() throws {
        guard let path = ProcessInfo.processInfo.environment["FT2_ZIP"] else {
            throw XCTSkip("FT2_ZIP not set")
        }
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        XCTAssertTrue(e.registerGameSource(URL(fileURLWithPath: path), .ft2, false))
        XCTAssertTrue(e.launchGame(.ft2))
        e.loadMap(38)
        let map = try XCTUnwrap(e.currentMap)
        XCTAssertTrue(map.hasExplicitCamBounds)
        XCTAssertEqual(Int(e.camX), map.camMinX)
        XCTAssertEqual(Int(e.camY), map.camMinY)
        // Karin at the tombstone (7,25) must land inside the 640x480 view.
        let p = map.tileToMapPixel(7, 25)
        let sx = p.x - Int(e.camX), sy = p.y - Int(e.camY)
        XCTAssertTrue((100...540).contains(sx) && (80...400).contains(sy), "scr=(\(sx),\(sy))")
    }
}
