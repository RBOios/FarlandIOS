import XCTest
@testable import FarlandCore

final class GameUiDefaultsTests: XCTestCase {
    func testIsNoOverlayGoesThroughTheProtocolRequirement() {
        let e = GameEngine(platform: GameEngineTests.MockPlatform(), restoreSources: false)
        let ui = CustomUi(e)
        e.ui = ui
        XCTAssertTrue(ui.isNoOverlay)
        ui.openSystemMenu()
        XCTAssertFalse(ui.isNoOverlay)
        let asProtocol: GameUi = ui
        XCTAssertFalse(asProtocol.isNoOverlay)          // CustomUi's own property, not the `!hasOverlay()` extension default
        ui.closeAllOverlays()
        XCTAssertTrue(asProtocol.isNoOverlay)
    }
}
