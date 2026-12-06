import XCTest
@testable import FarlandCore

/// Extra FtLog checks (the base ones are in FtLogTests): sanitised names, one-line messages, tail cut, delete-except, header.
final class FtLogExtraTests: XCTestCase {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ftlog-x-\(UUID().uuidString)")
    }

    func testDeviceHeaderStartsWithTheAppVersion() {
        let h = FtLog.deviceHeader(appVersion: "9.9.9")
        XCTAssertEqual(h.count, 3)
        XCTAssertEqual(h[0], "앱 버전: 9.9.9")
        XCTAssertTrue(h[1].hasPrefix("기기: "))
    }

    func testHeartbeatAndStopWatchingAreSafeWithoutASession() {
        let log = FtLog()
        log.heartbeat()
        log.stopWatching()
        log.limited(.warn, "t", key: "k", max: 1, "무시됨")
        XCTAssertFalse(log.isActive)
        XCTAssertNil(log.currentURL)
    }

    func testSessionNameIsSanitisedAndMessagesStayOnOneLine() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = FtLog()
        log.configure(directory: dir)
        let url = try XCTUnwrap(log.beginSession(name: "a b/c", header: []))
        XCTAssertTrue(url.lastPathComponent.hasSuffix("_a-b-c.log"))
        log.i("t", "첫째\n둘째\r셋째")
        log.endSession("끝")
        let text = FtLog.tail(url)
        XCTAssertTrue(text.contains("[I][t] 첫째\\n둘째셋째"))
        XCTAssertEqual(text.split(separator: "\n").count, 3)            // 로그 시작 / 메시지 / 로그 종료
        XCTAssertEqual(log.currentURL, url)                             // still known after the session ended
        XCTAssertFalse(log.isActive)
    }

    func testTailCutsTheStartOfALargeFile() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("big.log")
        try String(repeating: "a", count: 1000).write(to: url, atomically: true, encoding: .utf8)
        let text = FtLog.tail(url, maxBytes: 100)
        XCTAssertTrue(text.hasPrefix("…(앞부분 생략)\n"))
        XCTAssertEqual(text.filter { $0 == "a" }.count, 100)
        XCTAssertEqual(FtLog.tail(url, maxBytes: 5000).filter { $0 == "a" }.count, 1000)
        XCTAssertEqual(FtLog.tail(dir.appendingPathComponent("missing.log")), "")
    }

    func testDeleteAllKeepsTheCurrentSession() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = FtLog()
        log.configure(directory: dir)
        let current = try XCTUnwrap(log.beginSession(name: "now", header: []))
        try "old".write(to: dir.appendingPathComponent("old.log"), atomically: true, encoding: .utf8)
        try "note".write(to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)   // not a .log: untouched
        XCTAssertEqual(FtLog.list(in: dir).count, 2)
        FtLog.deleteAll(in: dir, except: current)
        XCTAssertEqual(FtLog.list(in: dir).map { $0.url.lastPathComponent }, [current.lastPathComponent])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.txt").path))
        log.endSession("끝")
    }

    func testOldLogsArePrunedToThirtyFiles() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 0..<35 { try "x".write(to: dir.appendingPathComponent("old\(i).log"), atomically: true, encoding: .utf8) }
        let log = FtLog()
        log.configure(directory: dir)
        XCTAssertNotNil(log.beginSession(name: "new", header: []))
        XCTAssertEqual(FtLog.list(in: dir).count, 30)                   // 29 kept + the new one
        log.endSession("끝")
    }
}
