// Port of com.ftport.core.data.SaveData (PC-compatible SAVE00..31.DAT, plus the port's checkpoint trailer).
// Java DataInputStream/DataOutputStream (big-endian, modified UTF-8) are emulated by the helpers at the bottom.

import Foundation

public final class SaveData {
    private static let CHECKPOINT_MAGIC: Int32 = 1179927345
    private static let MAP_FIELD_MAGIC: Int32 = 1179929906
    public static let FT1_HEADER_SIZE = 404
    public static let FT2_EXTRA_SIZE = 180
    public static let FT2_HEADER_SIZE = 468
    public static let MAX_SLOTS = 32
    public static let UNITS_BLOCK_SIZE = 6200

    public var hasCheckpoint = false
    public var townCheckpoint = false
    /// FT2 header +0x26 (the battle turn, FT2.EXE 0x44aa4c) is -1 outside battle: 0x421d88 reads it and 0x421dde then resumes
    /// through EVENT00 "Restart" (town) instead of the stage's battle "Restart".
    public var ft2TownSave = false
    public var stageId = 1
    public var mapId = -1
    public var turn = 1
    public var gold = 200
    public var bgmId = -1
    public var episodeComment = ""
    public var savedEventLabel = "restart"
    public var flags = [Int](repeating: 0, count: 50)
    public var bagItemIds = [Int](repeating: 0, count: 80)
    public var bagItemCounts = [Int](repeating: 0, count: 80)
    public var units: [Unit] = []
    public var ft2ExpPool = 0
    /// v1.0.57: raw 168-byte FT2 tail kept verbatim (flags are only re-written from `flags` when this is nil).
    public var ft2ExtraTail: [UInt8]? = nil
    public var eventVars = [Int](repeating: 0, count: 26)
    public var completedEvents = OrderedStringSet()
    public var townTimeOfDay = 0
    public var townAccessMask = -1
    private var originalHeaderLayout = true

    public struct SlotInfo {
        public let slot: Int
        public let exists: Bool
        public let stageId: Int
        public let turn: Int
        public let gold: Int
        public let comment: String
        public let timestamp: String
    }

    public init() {
        units.reserveCapacity(50)
        for i in 0..<50 {
            let u = Unit()
            u.slotIndex = i
            units.append(u)
        }
    }

    // MARK: - slots

    public static func getSlotFile(_ dir: URL, _ slot: Int) -> URL {
        dir.appendingPathComponent(String(format: "SAVE%02ld.DAT", slot))
    }

    /// Marker that hides a slot which only exists inside the (read-only) game data folder, so "delete" works for it too.
    public static func getDeletedMarker(_ dir: URL, _ slot: Int) -> URL {
        dir.appendingPathComponent(String(format: "SAVE%02ld.DEL", slot))
    }

    public static func listSlots(_ dir: URL?, _ vfs: GameVfs?, _ version: GameVfs.GameVersion) -> [SlotInfo] {
        (0..<32).map { i -> SlotInfo in
            if let b = readSlotBytes(dir, vfs, i), b.count >= 404 {
                return parseSlotHeader(i, b, version)
            }
            return SlotInfo(slot: i, exists: false, stageId: 0, turn: 0, gold: 0, comment: "", timestamp: "")
        }
    }

    private static func readSlotBytes(_ dir: URL?, _ vfs: GameVfs?, _ slot: Int) -> [UInt8]? {
        if let dir = dir {
            let f = getSlotFile(dir, slot)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: f.path),
               let size = (attrs[.size] as? NSNumber)?.intValue, size >= 404,
               let data = try? Data(contentsOf: f) {
                return [UInt8](data)
            }
        }
        if let dir = dir, FileManager.default.fileExists(atPath: getDeletedMarker(dir, slot).path) { return nil }
        // Android (Java) also falls back to the game's own SAVE folder (`save/saveNN.dat` inside the data folder / ZIP), so
        // saves made by the ORIGINAL game show up in the load list. The iOS port deliberately does not: only the app's own
        // save directory (`getSaveDir`) is read. Flip `readsOriginalGameSaves` to bring the Java behaviour back.
        if readsOriginalGameSaves, let vfs = vfs, let d = vfs.readDecompressed(String(format: "save/save%02ld.dat", slot)), d.count >= 404 {
            return d
        }
        return nil
    }

    /// Whether `save/saveNN.dat` inside the game data (the original game's SAVE folder) counts as a save slot. Off on iOS.
    static let readsOriginalGameSaves = false

    private static func legacyPortLayout(_ b: [UInt8], _ version: GameVfs.GameVersion) -> Bool {
        var hdr = Bytes.s32(b, 0)
        let ft2 = version == .ft2 || hdr >= 468
        if hdr < 404 || hdr + UNITS_BLOCK_SIZE > b.count {
            hdr = ft2 ? FT2_HEADER_SIZE : FT1_HEADER_SIZE
        }
        let tmp = SaveData()
        _ = tmp.readCheckpoint(b, hdr + UNITS_BLOCK_SIZE + (ft2 ? FT2_EXTRA_SIZE : 0))
        return tmp.hasCheckpoint && !tmp.originalHeaderLayout
    }

    private static func parseSlotHeader(_ slot: Int, _ b: [UInt8], _ version: GameVfs.GameVersion) -> SlotInfo {
        let ft2 = version == .ft2 || Bytes.s32(b, 0) >= 468
        let stage = Bytes.s16(b, 4)
        let comment = ft2 ? TextCodec.decodeCp949Z(b, 6, 32) : ""
        let o = ft2 ? 90 : 58
        let year = Bytes.u16(b, o)
        let month = Bytes.u16(b, o + 2)
        let day = Bytes.u16(b, o + 6)
        let hour = Bytes.u16(b, o + 8)
        let minute = Bytes.u16(b, o + 10)
        let turn: Int
        if legacyPortLayout(b, version) {
            turn = Bytes.u16(b, o + 16)
        } else {
            turn = Bytes.u16(b, ft2 ? 38 : 6) + 1
        }
        let gold = Bytes.s32(b, o + 18)
        let ts: String
        if year < 1995 || year > 2100 {
            ts = ""
        } else {
            ts = String(format: "%04ld-%02ld-%02ld %02ld:%02ld", year, month, day, hour, minute)
        }
        return SlotInfo(slot: slot, exists: true, stageId: stage, turn: turn, gold: gold, comment: comment, timestamp: ts)
    }

    // MARK: - save

    public func saveToSlot(_ dir: URL?, _ slot: Int, _ version: GameVfs.GameVersion) -> Bool {
        guard let dir = dir else { return false }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ft2 = version == .ft2
        let hdr = ft2 ? SaveData.FT2_HEADER_SIZE : SaveData.FT1_HEADER_SIZE
        let unitsEnd = hdr + SaveData.UNITS_BLOCK_SIZE
        let total = (ft2 ? SaveData.FT2_EXTRA_SIZE : 0) + unitsEnd
        var b = [UInt8](repeating: 0, count: total)
        SaveData.put32(&b, 0, hdr)
        SaveData.put16(&b, 4, stageId)
        if ft2 {
            let bytes = TextCodec.encode(episodeComment, as: TextCodec.cp949)
            for k in 0..<min(30, bytes.count) { b[6 + k] = bytes[k] }
            // A town save stores -1 (FT2.EXE 0x403050 sets 0x44aa4c to -1 when the battle ends).
            SaveData.put16(&b, 38, townCheckpoint ? 0xFFFF : max(0, turn - 1))
            for i in 0..<25 { SaveData.put16(&b, i * 2 + 40, flags[i]) }
        } else {
            SaveData.put16(&b, 6, max(0, turn - 1))
            for i in 0..<24 { SaveData.put16(&b, i * 2 + 8, flags[i]) }
            // Android v1.0.41: EVENT26 restart tests variable a at +8. Zero replays the
            // second-part introduction instead of resuming the battle on map 2.
            if hasCheckpoint && stageId == 26 && mapId == 2 && eventVars[0] == 1 {
                SaveData.put16(&b, 8, 1)
            }
        }
        let o = ft2 ? 90 : 58
        let cal = Calendar.current
        let now = Date()
        let c = cal.dateComponents([.year, .month, .weekday, .day, .hour, .minute, .second, .nanosecond], from: now)
        SaveData.put16(&b, o, c.year ?? 0)
        SaveData.put16(&b, o + 2, c.month ?? 0)              // Java: MONTH + 1 (already 1-based here)
        SaveData.put16(&b, o + 4, (c.weekday ?? 1) - 1)      // Java: DAY_OF_WEEK - 1, Sunday = 0
        SaveData.put16(&b, o + 6, c.day ?? 0)
        SaveData.put16(&b, o + 8, c.hour ?? 0)
        SaveData.put16(&b, o + 10, c.minute ?? 0)
        SaveData.put16(&b, o + 12, c.second ?? 0)
        SaveData.put16(&b, o + 14, (c.nanosecond ?? 0) / 1_000_000)
        SaveData.put16(&b, o + 16, bgmId)
        SaveData.put32(&b, o + 18, gold)
        let bagBase = o + 22
        for i in 0..<80 {
            let p = i * 4 + bagBase
            SaveData.put16(&b, p, bagItemIds[i])
            SaveData.put16(&b, p + 2, bagItemCounts[i])
        }
        SaveData.put32(&b, bagBase + 320, bgmId)
        if ft2 {
            let bytes = TextCodec.encode(savedEventLabel, as: TextCodec.cp949)
            for k in 0..<min(30, bytes.count) { b[436 + k] = bytes[k] }
        }
        for i in 0..<50 { SaveData.writeUnit(&b, i * 124 + hdr, units[i]) }
        if ft2 {
            SaveData.put32(&b, unitsEnd, SaveData.FT2_EXTRA_SIZE)
            SaveData.put32(&b, unitsEnd + 4, ft2ExpPool)
            SaveData.put32(&b, unitsEnd + 8, townTimeOfDay)
            if let tail = ft2ExtraTail {
                for k in 0..<min(tail.count, 168) { b[unitsEnd + 12 + k] = tail[k] }
            } else {
                for i in 0..<50 {
                    let p = unitsEnd + 12 + i * 2
                    if p + 2 > total { break }
                    SaveData.put16(&b, p, flags[i])
                }
            }
        }
        var out = Data(b)
        if hasCheckpoint { out.append(contentsOf: writeCheckpoint()) }
        do {
            try out.write(to: SaveData.getSlotFile(dir, slot), options: .atomic)
            try? FileManager.default.removeItem(at: SaveData.getDeletedMarker(dir, slot))
            return true
        } catch {
            return false
        }
    }

    private func writeCheckpoint() -> [UInt8] {
        var w = JavaDataWriter()
        w.writeInt(Int(SaveData.CHECKPOINT_MAGIC))
        w.writeBoolean(townCheckpoint)
        var mask: Int64 = 0
        for i in 0..<units.count where units[i].visible {
            // Java: `j |= 1 << i` is an *int* shift (count masked to 5 bits), sign-extended to long.
            let bit = Int32(bitPattern: UInt32(1) << UInt32(i & 31))
            mask |= Int64(bit)
        }
        w.writeLong(mask)
        for v in eventVars { w.writeInt(v) }
        w.writeShort(completedEvents.count)
        for s in completedEvents { w.writeUTF(s) }
        w.writeInt(townAccessMask)
        w.writeInt(Int(SaveData.MAP_FIELD_MAGIC))
        w.writeInt(mapId)
        return w.bytes
    }

    /// Returns false only when Java would have thrown IOException (truncated stream).
    private func readCheckpoint(_ b: [UInt8], _ offset: Int) -> Bool {
        if b.count < offset + 4 { return true }
        var r = JavaDataReader(b, offset)
        do {
            if try r.readInt() == SaveData.CHECKPOINT_MAGIC {
                originalHeaderLayout = false
                townCheckpoint = try r.readBoolean()
                let mask = try r.readLong()
                for i in 0..<eventVars.count { eventVars[i] = Int(try r.readInt()) }
                let n = try r.readUnsignedShort()
                for _ in 0..<n { completedEvents.insert(try r.readUTF()) }
                if r.available >= 4 { townAccessMask = Int(try r.readInt()) }
                if r.available >= 8, try r.readInt() == SaveData.MAP_FIELD_MAGIC {
                    mapId = Int(try r.readInt())
                    originalHeaderLayout = true
                }
                for i in 0..<units.count {
                    // Java: `((1 << i) & j) != 0` — int shift (masked), sign-extended to long
                    let bit = Int64(Int32(bitPattern: UInt32(1) << UInt32(i & 31)))
                    units[i].visible = (bit & mask) != 0
                }
                hasCheckpoint = true
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: - load

    public static func loadFromSlot(_ dir: URL?, _ vfs: GameVfs?, _ slot: Int, _ version: GameVfs.GameVersion) -> SaveData? {
        guard let b = readSlotBytes(dir, vfs, slot), b.count >= 6604 else { return nil }
        let sd = SaveData()
        var hdr = Bytes.s32(b, 0)
        let ft2 = version == .ft2 || hdr >= 468
        if hdr < 404 || hdr + UNITS_BLOCK_SIZE > b.count {
            hdr = ft2 ? FT2_HEADER_SIZE : FT1_HEADER_SIZE
        }
        sd.stageId = Bytes.s16(b, 4)
        let legacy = legacyPortLayout(b, version)
        let turnRaw = Bytes.u16(b, ft2 ? 38 : 6)
        if ft2 {
            sd.episodeComment = TextCodec.decodeCp949Z(b, 6, 32)
            for i in 0..<25 { sd.flags[i] = Bytes.u16(b, i * 2 + 40) }
        } else {
            for i in 0..<24 { sd.flags[i] = Bytes.u16(b, i * 2 + 8) }
        }
        let o = ft2 ? 90 : 58
        var bgm = Bytes.s16(b, o + 16)
        if legacy {
            sd.mapId = turnRaw
            sd.turn = max(1, bgm)
        } else if ft2 && turnRaw == 0xFFFF {
            sd.ft2TownSave = true
            sd.turn = 1
        } else {
            sd.turn = turnRaw + 1
        }
        sd.gold = max(0, Bytes.s32(b, o + 18))
        let bagBase = o + 22
        for i in 0..<80 {
            let p = i * 4 + bagBase
            sd.bagItemIds[i] = Bytes.u16(b, p)
            sd.bagItemCounts[i] = Bytes.u16(b, p + 2)
        }
        if legacy { bgm = Bytes.s32(b, bagBase + 320) }
        sd.bgmId = bgm
        if ft2 && 436 < hdr {
            var label = TextCodec.javaTrim(TextCodec.decodeCp949Z(b, 436, 32).replacingOccurrences(of: "_", with: " "))
            if label.isEmpty { label = "restart" }
            sd.savedEventLabel = label
        }
        for i in 0..<50 { readUnit(b, i * 124 + hdr, sd.units[i]) }
        if ft2 {
            let base = hdr + UNITS_BLOCK_SIZE
            let flagBase = base + 12
            if b.count >= flagBase {
                sd.ft2ExpPool = max(0, Bytes.s32(b, base + 4))
                sd.townTimeOfDay = Bytes.s32(b, base + 8)
                if legacy {
                    for i in 0..<50 {
                        let p = i * 2 + flagBase
                        if p + 2 > b.count { break }
                        let v = Bytes.u16(b, p)
                        if v != 0 { sd.flags[i] = v }
                    }
                } else if b.count >= base + FT2_EXTRA_SIZE {
                    sd.ft2ExtraTail = Array(b[flagBase..<(base + FT2_EXTRA_SIZE)])
                }
            }
        }
        if sd.readCheckpoint(b, hdr + UNITS_BLOCK_SIZE + (ft2 ? FT2_EXTRA_SIZE : 0)) { return sd }
        return nil
    }

    private static func writeUnit(_ b: inout [UInt8], _ i: Int, _ u: Unit) {
        if !u.isActive() { return }
        put16(&b, i + 0, u.unitId)
        put16(&b, i + 2, u.raceId)
        put16(&b, i + 4, u.level)
        put16(&b, i + 6, u.dir)
        put32(&b, i + 8, u.mapX)
        put32(&b, i + 12, u.mapY)
        put16(&b, i + 16, u.status)
        put16(&b, i + 18, u.team)
        put16(&b, i + 20, u.equipWeapon)
        put16(&b, i + 22, u.equipArmor)
        put16(&b, i + 24, u.equipAcc1)
        put16(&b, i + 26, u.equipAcc2)
        for k in 0..<4 { put16(&b, i + 28 + k * 2, u.bag[k]) }
        put16(&b, i + 36, u.maxHp)
        put16(&b, i + 38, u.curHp)
        put16(&b, i + 40, u.maxMp)
        put16(&b, i + 42, u.curMp)
        put16(&b, i + 44, u.exp)
        put16(&b, i + 46, u.baseAtk)
        put16(&b, i + 48, u.baseDef)
        put16(&b, i + 50, u.baseInt)
        put16(&b, i + 52, u.baseMdef)
        put16(&b, i + 54, u.baseAgi)
        for k in 0..<10 { put16(&b, i + 56 + k * 2, u.magics[k]) }
        put16(&b, i + 76, u.buffAtk)
        put16(&b, i + 78, u.buffDef)
        put16(&b, i + 80, u.buffInt)
        put16(&b, i + 82, u.buffMdef)
        put16(&b, i + 84, u.buffAgi)
        put16(&b, i + 86, u.buffElemFW)
        put16(&b, i + 88, u.buffElemWE)
        put16(&b, i + 90, u.buffElemLD)
        put32(&b, i + 92, !u.canMove ? 1 : 0)
        put32(&b, i + 96, !u.canAct ? 1 : 0)
        put32(&b, i + 100, u.charged)
        put32(&b, i + 104, u.aiState)
    }

    private static func readUnit(_ b: [UInt8], _ i: Int, _ u: Unit) {
        u.unitId = Bytes.u16(b, i + 0)
        u.raceId = Bytes.u16(b, i + 2)
        u.level = Bytes.u16(b, i + 4)
        u.dir = Bytes.u16(b, i + 6)
        u.mapX = Bytes.s32(b, i + 8)
        u.mapY = Bytes.s32(b, i + 12)
        u.status = Bytes.u16(b, i + 16)
        u.team = Bytes.u16(b, i + 18)
        u.equipWeapon = Bytes.u16(b, i + 20)
        u.equipArmor = Bytes.u16(b, i + 22)
        u.equipAcc1 = Bytes.u16(b, i + 24)
        u.equipAcc2 = Bytes.u16(b, i + 26)
        for k in 0..<4 { u.bag[k] = Bytes.u16(b, i + 28 + k * 2) }
        u.maxHp = Bytes.u16(b, i + 36)
        u.curHp = Bytes.u16(b, i + 38)
        u.maxMp = Bytes.u16(b, i + 40)
        u.curMp = Bytes.u16(b, i + 42)
        u.exp = Bytes.u16(b, i + 44)
        u.baseAtk = Bytes.s16(b, i + 46)
        u.baseDef = Bytes.s16(b, i + 48)
        u.baseInt = Bytes.s16(b, i + 50)
        u.baseMdef = Bytes.s16(b, i + 52)
        u.baseAgi = Bytes.s16(b, i + 54)
        for k in 0..<10 { u.magics[k] = Bytes.u16(b, i + 56 + k * 2) }
        u.buffAtk = Bytes.s16(b, i + 76)
        u.buffDef = Bytes.s16(b, i + 78)
        u.buffInt = Bytes.s16(b, i + 80)
        u.buffMdef = Bytes.s16(b, i + 82)
        u.buffAgi = Bytes.s16(b, i + 84)
        u.buffElemFW = Bytes.s16(b, i + 86)
        u.buffElemWE = Bytes.s16(b, i + 88)
        u.buffElemLD = Bytes.s16(b, i + 90)
        u.canMove = Bytes.s32(b, i + 92) == 0
        u.canAct = Bytes.s32(b, i + 96) == 0
        u.charged = Bytes.s32(b, i + 100)
        u.aiState = Bytes.s32(b, i + 104)
        // turnHeldByStatus is not stored; rebuild it so a unit cured after loading mid-turn can still act.
        u.turnHeldByStatus = u.isPlayerControlled() && u.isAlive() && u.isPlayerUncontrollableStatus() && !u.canMove && !u.canAct
        u.visible = u.isActive()
        u.customApdName = nil
        u.spriteSuffix = "a"
        u.activeAnimName = "SET"
        u.animLoop = true
    }

    private static func put16(_ b: inout [UInt8], _ i: Int, _ v: Int) {
        if i + 2 > b.count { return }
        b[i] = UInt8(truncatingIfNeeded: v & 255)
        b[i + 1] = UInt8(truncatingIfNeeded: (v >> 8) & 255)
    }

    private static func put32(_ b: inout [UInt8], _ i: Int, _ v: Int) {
        if i + 4 > b.count { return }
        b[i] = UInt8(truncatingIfNeeded: v & 255)
        b[i + 1] = UInt8(truncatingIfNeeded: (v >> 8) & 255)
        b[i + 2] = UInt8(truncatingIfNeeded: (v >> 16) & 255)
        b[i + 3] = UInt8(truncatingIfNeeded: (v >> 24) & 255)
    }
}

// MARK: - LinkedHashSet<String>

public struct OrderedStringSet: Sequence {
    private var order: [String] = []
    private var set = Set<String>()
    public init() {}
    public var count: Int { order.count }
    public func contains(_ s: String) -> Bool { set.contains(s) }
    @discardableResult public mutating func insert(_ s: String) -> Bool {
        if set.insert(s).inserted { order.append(s); return true }
        return false
    }
    @discardableResult public mutating func remove(_ s: String) -> Bool {
        if set.remove(s) != nil { order.removeAll { $0 == s }; return true }
        return false
    }
    public mutating func removeAll() { order.removeAll(); set.removeAll() }
    public func makeIterator() -> IndexingIterator<[String]> { order.makeIterator() }
}

// MARK: - java.io.DataInputStream / DataOutputStream (big-endian)

struct JavaEOF: Error {}

struct JavaDataReader {
    private let b: [UInt8]
    private var pos: Int
    init(_ bytes: [UInt8], _ start: Int) { b = bytes; pos = start }
    var available: Int { b.count - pos }

    private mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
        if pos + n > b.count { throw JavaEOF() }
        defer { pos += n }
        return b[pos..<(pos + n)]
    }
    mutating func readBoolean() throws -> Bool { try take(1).first! != 0 }
    mutating func readUnsignedShort() throws -> Int {
        let s = try take(2)
        return (Int(s[s.startIndex]) << 8) | Int(s[s.startIndex + 1])
    }
    mutating func readInt() throws -> Int32 {
        let s = try take(4)
        var v: UInt32 = 0
        for x in s { v = (v << 8) | UInt32(x) }
        return Int32(bitPattern: v)
    }
    mutating func readLong() throws -> Int64 {
        let s = try take(8)
        var v: UInt64 = 0
        for x in s { v = (v << 8) | UInt64(x) }
        return Int64(bitPattern: v)
    }
    /// Modified UTF-8 (Java readUTF)
    mutating func readUTF() throws -> String {
        let n = try readUnsignedShort()
        let s = Array(try take(n))
        var units: [UInt16] = []
        var i = 0
        while i < s.count {
            let c = Int(s[i])
            switch c >> 4 {
            case 0...7:
                units.append(UInt16(c)); i += 1
            case 12, 13:
                if i + 1 >= s.count { throw JavaEOF() }
                units.append(UInt16(((c & 0x1F) << 6) | (Int(s[i + 1]) & 0x3F))); i += 2
            case 14:
                if i + 2 >= s.count { throw JavaEOF() }
                units.append(UInt16(((c & 0x0F) << 12) | ((Int(s[i + 1]) & 0x3F) << 6) | (Int(s[i + 2]) & 0x3F))); i += 3
            default:
                throw JavaEOF()
            }
        }
        return String(decoding: units, as: UTF16.self)
    }
}

struct JavaDataWriter {
    var bytes: [UInt8] = []
    mutating func writeBoolean(_ v: Bool) { bytes.append(v ? 1 : 0) }
    mutating func writeShort(_ v: Int) { bytes.append(UInt8(truncatingIfNeeded: v >> 8)); bytes.append(UInt8(truncatingIfNeeded: v)) }
    mutating func writeInt(_ v: Int) {
        for sh in stride(from: 24, through: 0, by: -8) { bytes.append(UInt8(truncatingIfNeeded: v >> sh)) }
    }
    mutating func writeLong(_ v: Int64) {
        for sh in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8(truncatingIfNeeded: v >> Int64(sh))) }
    }
    mutating func writeUTF(_ s: String) {
        var enc: [UInt8] = []
        for u in s.utf16 {
            let c = Int(u)
            if c >= 1 && c <= 0x7F { enc.append(UInt8(c)) }
            else if c <= 0x7FF { enc.append(UInt8(0xC0 | (c >> 6))); enc.append(UInt8(0x80 | (c & 0x3F))) }
            else { enc.append(UInt8(0xE0 | (c >> 12))); enc.append(UInt8(0x80 | ((c >> 6) & 0x3F))); enc.append(UInt8(0x80 | (c & 0x3F))) }
        }
        writeShort(enc.count)   // Java throws UTFDataFormatException above 65535; not reachable for event labels
        bytes.append(contentsOf: enc)
    }
}
