import XCTest
@testable import FarlandCore

final class RendererTests: XCTestCase {
    private func px(_ r: SoftwareRenderer, _ x: Int, _ y: Int) -> UInt32 { r.fb[y * 640 + x] }

    func testClearFillsEveryPixel() {
        let r = SoftwareRenderer()
        r.clear(0xFF112233)
        XCTAssertTrue(r.fb.allSatisfy { $0 == 0xFF112233 })
    }

    func testBlendPixelMatchesJavaFormula() {
        let r = SoftwareRenderer()
        r.clear(0xFF000000)
        r.blendPixel(0, 0xFFFF8000, 128)            // (255*128)>>8 = 127, (128*128)>>8 = 64, 0
        XCTAssertEqual(r.fb[0], 0xFF7F4000)
        r.clear(0xFFFFFFFF)
        r.blendPixel(0, 0xFF000000, 255)            // 0 + (255*0)>>8 = 0
        XCTAssertEqual(r.fb[0], 0xFF000000)
    }

    func testFadeToBlackAndPartialFade() {
        let r = SoftwareRenderer()
        r.clear(0xFF804020)
        r.applyFadeOverlay(1.0)                     // level 0 -> solid black
        XCTAssertTrue(r.fb.allSatisfy { $0 == 0xFF000000 })

        r.clear(0xFF804020)
        r.applyFadeOverlay(0.5)                     // level = Int(0.5*255) = 127; channel*127>>8
        XCTAssertEqual(r.fb[0], 0xFF000000 | UInt32(((0x80 * 127) >> 8) << 16) |
                                UInt32(((0x40 * 127) >> 8) << 8) | UInt32((0x20 * 127) >> 8))
    }

    func testNoOpWhenNeutral() {
        let r = SoftwareRenderer()
        r.clear(0xFF123456)
        r.applyPaletteAndFade(1, 1, 1, 0, 0)
        XCTAssertEqual(r.fb[0], 0xFF123456)
    }

    func testWhiteFlashRaisesChannels() {
        let r = SoftwareRenderer()
        r.clear(0xFF000000)
        r.applyPaletteAndFade(1, 1, 1, 1.0, 0)      // wf = 256 -> r += (255*256)>>8 = 255
        XCTAssertEqual(r.fb[0], 0xFFFFFFFF)
    }

    func testIsoDiamondStaysInBoundsAndCoversCentre() {
        let r = SoftwareRenderer()
        r.clear(0xFF000000)
        r.drawIsoDiamond(320, 240, 0xFFFF0000, 200, 0xFFFFFFFF)
        XCTAssertNotEqual(px(r, 320, 240), 0xFF000000)
        XCTAssertEqual(px(r, 320, 240 - 16), 0xFF000000)       // dy = -16 is outside (rows -15...15)
        XCTAssertEqual(px(r, 320 + 40, 240), 0xFF000000)       // half-width at dy = 0 is 32
        // Clipping at a corner must not crash.
        r.drawIsoDiamond(0, 0, 0xFFFF0000, 100, 0xFFFFFFFF)
        r.drawIsoDiamond(639, 479, 0xFFFF0000, 100, 0xFFFFFFFF)
    }

    func testAlphaRectClipsToFramebuffer() {
        let r = SoftwareRenderer()
        r.clear(0xFF000000)
        r.drawAlphaRect(-10, -10, 20, 20, 0xFFFFFFFF, 255)
        XCTAssertEqual(px(r, 0, 0), 0xFFFEFEFE)          // (255*255)>>8 = 254 per channel, as in Java
        XCTAssertNotEqual(px(r, 5, 5), 0xFF000000)
        XCTAssertEqual(px(r, 15, 15), 0xFF000000)
    }

    func testOutlineRectDrawsBorderOnly() {
        let r = SoftwareRenderer()
        r.clear(0xFF000000)
        r.drawOutlineRect(10, 10, 5, 4, 0xFFFFFFFF)
        XCTAssertEqual(px(r, 10, 10), 0xFFFFFFFF)
        XCTAssertEqual(px(r, 14, 13), 0xFFFFFFFF)
        XCTAssertEqual(px(r, 12, 11), 0xFF000000)
    }

    func testCursorDrawingDoesNotCrashAtEdges() {
        let r = SoftwareRenderer()
        r.clear(0xFF000000)
        for t in stride(from: Int64(0), to: 1000, by: 137) {
            r.drawCursorDiamondBase(0, 0, timeMs: t)
            r.drawCursorDiamondBase(639, 479, timeMs: t)
            r.drawCursorBracketsOverlay(2, 2, timeMs: t)
            r.drawCursorBracketsOverlay(320, 240, timeMs: t)
        }
        r.drawUnitShadow(320, 240, 20, 8, 120)
        r.drawUnitShadow(-5, -5, 20, 8, 120)
        XCTAssertNotEqual(px(r, 320, 240), 0xFF000000)
    }

    func testTownLabelTableUsesFt2HeaderSizeForFirstEntry() {
        // TOWN_LABELS[0][0] is SaveData.FT2_HEADER_SIZE in the Java source (468 = x offset of the first label).
        XCTAssertEqual(SaveData.FT2_HEADER_SIZE, 468)
    }
}

#if canImport(CoreGraphics)
final class CanvasImageTests: XCTestCase {
    func testOpaqueImageDimensions() throws {
        let img = try XCTUnwrap(PixelImage.opaque([UInt32](repeating: 0xFF336699, count: 640 * 480), 640, 480))
        XCTAssertEqual(img.width, 640)
        XCTAssertEqual(img.height, 480)
        XCTAssertNil(PixelImage.opaque([], 640, 480))
    }
}
#endif
