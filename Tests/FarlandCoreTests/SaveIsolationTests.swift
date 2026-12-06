import XCTest
@testable import FarlandCore

/// The original game's own SAVE folder (inside the game data) must NOT show up as save slots in the port.
final class SaveIsolationTests: XCTestCase {
    private func makeGameDir(withOriginalSave: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ft-orig-\(UUID().uuidString)")
        let data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try Data([1]).write(to: data.appendingPathComponent("race.dat"))
        try Data([1]).write(to: data.appendingPathComponent("grplist.dat"))
        if withOriginalSave {
            let save = root.appendingPathComponent("SAVE")
            try FileManager.default.createDirectory(at: save, withIntermediateDirectories: true)
            // big enough to be accepted as a slot by the old fallback (>= 404 header bytes, >= 6604 for a full load)
            try Data(repeating: 0, count: 7000).write(to: save.appendingPathComponent("SAVE00.DAT"))
            try Data(repeating: 0, count: 7000).write(to: save.appendingPathComponent("SAVE05.DAT"))
        }
        return root
    }

    private func emptyAppSaveDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ft-app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func testOriginalGameSaveFolderIsNotListed() throws {
        let game = try makeGameDir(withOriginalSave: true)
        let app = try emptyAppSaveDir()
        defer { try? FileManager.default.removeItem(at: game); try? FileManager.default.removeItem(at: app) }
        let vfs = try GameVfs(source: game, cacheDir: nil)
        XCTAssertTrue(vfs.exists("save/save00.dat"))               // the file is really inside the data...
        let slots = SaveData.listSlots(app, vfs, .ft1)
        XCTAssertEqual(slots.count, 32)
        XCTAssertFalse(slots[0].exists)                            // ...but it is not a slot
        XCTAssertFalse(slots[5].exists)
        XCTAssertNil(SaveData.loadFromSlot(app, vfs, 0, .ft1))
        XCTAssertFalse(SaveData.readsOriginalGameSaves)
    }

    func testAppOwnSaveStillWorksNextToAnOriginalSaveFolder() throws {
        let game = try makeGameDir(withOriginalSave: true)
        let app = try emptyAppSaveDir()
        defer { try? FileManager.default.removeItem(at: game); try? FileManager.default.removeItem(at: app) }
        let vfs = try GameVfs(source: game, cacheDir: nil)
        let sd = SaveData()
        sd.stageId = 7
        sd.turn = 3
        sd.gold = 1234
        XCTAssertTrue(sd.saveToSlot(app, 5, .ft1))
        let slots = SaveData.listSlots(app, vfs, .ft1)
        XCTAssertTrue(slots[5].exists)                             // the app's own slot 5 is listed
        XCTAssertEqual(slots[5].gold, 1234)
        XCTAssertFalse(slots[0].exists)                            // the original's slot 0 is still ignored
    }
}
