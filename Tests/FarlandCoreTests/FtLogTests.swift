import XCTest
@testable import FarlandCore

final class FtLogTests: XCTestCase {
    func testSessionFileLimitedAndTail() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ftlog-\(UUID().uuidString)")
        FtLog.shared.configure(directory: dir)
        let url = try XCTUnwrap(FtLog.shared.beginSession(name: "unit-test", header: ["헤더 한 줄"]))
        FtLog.shared.i("t", "첫 줄")
        for i in 0..<10 { FtLog.shared.limited(.warn, "t", key: "same", max: 3, "반복 \(i)") }
        FtLog.shared.endSession("테스트 끝")

        let text = FtLog.tail(url)
        XCTAssertTrue(text.contains("헤더 한 줄"))
        XCTAssertTrue(text.contains("[I][t] 첫 줄"))
        XCTAssertEqual(text.components(separatedBy: "반복 ").count - 1, 3)      // only the first 3 are written
        XCTAssertTrue(text.contains("로그 종료: 테스트 끝"))
        XCTAssertEqual(FtLog.list(in: dir).count, 1)
        try? FileManager.default.removeItem(at: dir)
    }

    func testNothingWrittenWithoutSession() {
        FtLog.shared.endSession("x")
        XCTAssertFalse(FtLog.shared.isActive)
        FtLog.shared.i("t", "무시됨")          // must not crash
    }
}
