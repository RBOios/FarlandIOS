import XCTest
@testable import FarlandCore

/// Optional: runs only when you point it at the real game data on your own machine.
///   FT1_ZIP=/path/FT1_Win_260819.zip FT2_ZIP=/path/FT2_Win_261004.zip swift test --filter RealDataSmokeTests
/// Skipped in CI (the game data is never committed).
final class RealDataSmokeTests: XCTestCase {
    private func check(envKey: String, expected: GameVfs.GameVersion) throws {
        guard let path = ProcessInfo.processInfo.environment[envKey] else {
            throw XCTSkip("\(envKey) not set")
        }
        let url = URL(fileURLWithPath: path)
        XCTAssertEqual(GameVfs.probeSource(url), expected)

        let vfs = try GameVfs(source: url, cacheDir: nil)
        XCTAssertEqual(vfs.version, expected)
        XCTAssertGreaterThan(vfs.fileCount, 3000)

        // Every entry must inflate to its declared size (also exercises SZDD on all .bmp).
        var szddCount = 0
        for p in vfs.listFiles("", nil) {
            let raw = try XCTUnwrap(vfs.readRaw(p), "readRaw failed: \(p)")
            if SzddDecompressor.isSzdd(raw) {
                szddCount += 1
                let declared = Bytes.s32(raw, 10)
                XCTAssertEqual(SzddDecompressor.decompress(raw).count, declared, p)
            }
        }
        XCTAssertGreaterThan(szddCount, 900)   // FT1: 980, FT2: 1078 in the reference archives
    }

    func testFT1() throws { try check(envKey: "FT1_ZIP", expected: .ft1) }
    func testFT2() throws { try check(envKey: "FT2_ZIP", expected: .ft2) }
}
