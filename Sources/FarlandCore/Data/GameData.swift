// Port of com.ftport.core.data.GameData
// String tables (char names, stage titles, ...) live in GameDataStrings.swift.
// NOTE: file selection in load() follows the smali, not the jadx output (jadx dropped the else branches).

import Foundation

public final class GameData {
    public let version: GameVfs.GameVersion
    public let races: [RaceDef]
    public let items: [ItemDef]
    public let magics: [MagicDef]
    public let raceDescs: [String?]
    public let openingText: String
    public let endingText: String
    public let staffText: String
    public let availableStages: [Int]
    public let visualScenes: [Int: [VisualSceneEntry]]

    private static let ft1VisualGroupTable = [0, 1, 1, 2, 2, 3, 3, 3, 4, 5, 6, 7]

    // MARK: - Nested types

    public final class RaceDef {
        public let id: Int
        public let name: String
        public let baseExp: Int
        public let baseHp: Int, growHp: Int
        public let baseMp: Int, growMp: Int
        public let baseAtk: Int, growAtk: Int
        public let baseDef: Int, growDef: Int
        public let baseInt: Int, growInt: Int
        public let baseMdef: Int, growMdef: Int
        public let baseAgi: Int, growAgi: Int
        public let elemFireWater: Int
        public let elemWindEarth: Int
        public let elemLightDark: Int
        public let spriteFlag: Int
        public let jumpUp: Int
        public let jumpDown: Int
        public let moveRange = 30
        public let terrainCosts: [Int]
        public let defaultMagics: [Int]

        init(id: Int, name: String, v: [Int], terrainCosts: [Int], defaultMagics: [Int]) {
            self.id = id
            self.name = name
            baseExp = max(0, v[0])
            baseHp = v[1]; growHp = v[2]
            baseMp = v[3]; growMp = v[4]
            baseAtk = v[5]; growAtk = v[6]
            baseDef = v[7]; growDef = v[8]
            baseInt = v[9]; growInt = v[10]
            baseMdef = v[11]; growMdef = v[12]
            baseAgi = v[13]; growAgi = v[14]
            elemFireWater = v[15]
            elemWindEarth = v[16]
            elemLightDark = v[17]
            spriteFlag = v[18]
            jumpUp = v[19]
            jumpDown = v[20]
            self.terrainCosts = terrainCosts
            self.defaultMagics = defaultMagics
        }

        public func isFlying() -> Bool {
            !terrainCosts.isEmpty && terrainCosts[0] < 99
        }
    }

    public final class ItemDef {
        public static let CAT_WEAPON = 0
        public static let CAT_ARMOR = 1
        public static let CAT_ACCESSORY = 2
        public static let CAT_CONSUMABLE = 3

        public let id: Int
        public let name: String
        public let desc: String
        public let price: Int
        public let hpBonus: Int, mpBonus: Int
        public let atkBonus: Int, defBonus: Int, intBonus: Int, mdefBonus: Int, agiBonus: Int
        public let elemFireWater: Int, elemWindEarth: Int, elemLightDark: Int
        public let minRange: Int, maxRange: Int
        public let category: Int
        public let specialMagicId: Int
        public let specialParam1: Int
        public let specialParam2: Int
        public let equipMask: Int

        init(id: Int, name: String, desc: String, v: [Int]) {
            self.id = id
            self.name = name
            self.desc = desc
            price = v[0]
            hpBonus = v[1]; mpBonus = v[2]
            atkBonus = v[3]; defBonus = v[4]; intBonus = v[5]; mdefBonus = v[6]; agiBonus = v[7]
            elemFireWater = v[8]; elemWindEarth = v[9]; elemLightDark = v[10]
            minRange = v[11]; maxRange = v[12]
            category = v[13]
            specialMagicId = v[14]
            specialParam1 = v[15]
            specialParam2 = v[16]
            equipMask = v[17] & 65535
        }

        public func canUnitEquip(_ unitId: Int) -> Bool {
            if category == 3 { return false }
            if category == 2 && equipMask == 0 { return true }
            if unitId < 1 || unitId > 16 { return equipMask == 0 }
            return ((1 << (unitId - 1)) & equipMask) != 0
        }

        public func sellPrice() -> Int { max(1, price / 2) }
    }

    public final class MagicDef {
        public let id: Int
        public let name: String
        public let shortTag: String
        public let desc: String
        public let learnLevel: Int
        public let mpCost: Int
        public let elemFireWater: Int, elemWindEarth: Int, elemLightDark: Int
        public let minRange: Int, maxRange: Int
        public let apdName: String
        public let wavName: String
        public let targetSide: Int
        public let aoeType: Int
        public let learnMask: Int

        init(id: Int, name: String, shortTag: String, desc: String,
             learnLevel: Int, mpCost: Int, elemFW: Int, elemWE: Int, elemLD: Int,
             minRange: Int, maxRange: Int, apdName: String, wavName: String,
             targetSide: Int, aoeType: Int, learnMask: Int) {
            self.id = id; self.name = name; self.shortTag = shortTag; self.desc = desc
            self.learnLevel = learnLevel; self.mpCost = mpCost
            elemFireWater = elemFW; elemWindEarth = elemWE; elemLightDark = elemLD
            self.minRange = minRange; self.maxRange = maxRange
            self.apdName = apdName; self.wavName = wavName
            self.targetSide = targetSide; self.aoeType = aoeType; self.learnMask = learnMask
        }

        public func isPhysicalSkill() -> Bool { mpCost < 0 }
        public func actualMpCost() -> Int { abs(mpCost) }
        public func isHealingOrSupport() -> Bool { targetSide == 1 }
        public func isSelfChargeSkill() -> Bool { targetSide == 1 && mpCost < 0 }

        public func aoeRadiusFor(_ unit: Unit?) -> Int {
            switch aoeType {
            case 0: return 0
            case 1:
                let d = (unit?.level ?? learnLevel) - learnLevel
                if d >= 20 { return 2 }
                return d >= 10 ? 1 : 0
            case 2: return max(1, maxRange)
            case 3: return max(0, maxRange)
            case 4: return 9999
            case 5: return max(1, maxRange)
            default: return 0
            }
        }

        public func isAoeFor(_ unit: Unit?) -> Bool {
            if aoeType == 4 || aoeType == 2 || aoeType == 5 { return true }
            if aoeType == 3 { return maxRange > 0 }
            return aoeType == 1 && aoeRadiusFor(unit) > 0
        }

        public func isAoe() -> Bool { isAoeFor(nil) }
        public func aoeRadius() -> Int { aoeRadiusFor(nil) }

        public func canUnitLearn(_ unitId: Int, _ level: Int) -> Bool {
            if learnLevel <= 0 || unitId < 1 || unitId > 16 { return false }
            return ((1 << (unitId - 1)) & learnMask) != 0 && level >= learnLevel
        }
    }

    public struct TownSpot {
        public let label: String
        public let koreanName: String
        public let x1: Int, y1: Int, x2: Int, y2: Int

        public func contains(_ x: Int, _ y: Int) -> Bool {
            x2 > x1 && y2 > y1 && x >= x1 && x <= x2 && y >= y1 && y <= y2
        }
    }

    public struct VisualSceneEntry {
        public let groupId: Int
        public let subIdx: Int
        public let bmpName: String
        public let x: Int
        public let y: Int
    }

    /// x1 of "Inn" is SaveData.FT2_HEADER_SIZE (468) in the jadx output: jadx replaced the literal 468 by the
    /// constant with the same value. It is a coordinate, not a header size.
    public static let FT2_TOWN_SPOTS: [TownSpot] = [
        TownSpot(label: "Inn", koreanName: "여관", x1: 468, y1: 168, x2: 514, y2: 204),
        TownSpot(label: "Guild", koreanName: "길드", x1: 296, y1: 178, x2: 354, y2: 214),
        TownSpot(label: "Weapon", koreanName: "무기상점", x1: 156, y1: 218, x2: 218, y2: 254),
        TownSpot(label: "Store", koreanName: "잡화상점", x1: 298, y1: 410, x2: 358, y2: 444),
        TownSpot(label: "Church", koreanName: "교회", x1: 410, y1: 66, x2: 456, y2: 102),
        TownSpot(label: "Cemetery", koreanName: "묘지", x1: 488, y1: 0, x2: 532, y2: 34),
        TownSpot(label: "Harbor", koreanName: "항구", x1: 542, y1: 328, x2: 582, y2: 362),
        TownSpot(label: "Cafe", koreanName: "카페「Love&Peace」", x1: 66, y1: 304, x2: 212, y2: 340),
        TownSpot(label: "MacDogal", koreanName: "마크도갈 집", x1: 168, y1: 24, x2: 262, y2: 58),
        TownSpot(label: "Smith", koreanName: "대장간", x1: 26, y1: 226, x2: 86, y2: 260),
        TownSpot(label: "Depot", koreanName: "창고", x1: 420, y1: 280, x2: 466, y2: 314),
        TownSpot(label: "Lighthouse", koreanName: "등대", x1: 570, y1: 262, x2: 616, y2: 296),
        TownSpot(label: "Farm", koreanName: "밭", x1: 406, y1: 130, x2: 448, y2: 164),
        TownSpot(label: "Outfield", koreanName: "거리 밖으로", x1: 532, y1: 40, x2: 606, y2: 74),
        TownSpot(label: "Backdoor", koreanName: "뒷문", x1: 248, y1: 166, x2: 294, y2: 202),
    ]

    // MARK: - init

    private init(version: GameVfs.GameVersion, races: [RaceDef], items: [ItemDef], magics: [MagicDef],
                 raceDescs: [String?], openingText: String, endingText: String, staffText: String,
                 availableStages: [Int], visualScenes: [Int: [VisualSceneEntry]]) {
        self.version = version
        self.races = races
        self.items = items
        self.magics = magics
        self.raceDescs = raceDescs
        self.openingText = openingText
        self.endingText = endingText
        self.staffText = staffText
        self.availableStages = availableStages
        self.visualScenes = visualScenes
    }

    // MARK: - load

    /// hard: FT1 hard mode (hard.dat). newData: use the *.ndt files (FT2 new data / FT1 race.ndt is unused, see smali).
    public static func load(_ vfs: GameVfs, hard: Bool, newData: Bool) -> GameData {
        let version = vfs.version

        func pick(_ ndt: String, _ dat: String) -> String {
            (version == .ft2 && newData && vfs.exists(ndt)) ? ndt : dat
        }

        let racePath: String
        if version == .ft1 && hard && vfs.exists("data/hard.dat") {
            racePath = "data/hard.dat"
        } else {
            racePath = pick("data/race.ndt", "data/race.dat")
        }
        let itemPath = pick("data/item.ndt", "data/item.dat")
        let magicPath = pick("data/magic.ndt", "data/magic.dat")
        let itemComPath = pick("data/itemcom.ndt", "data/itemcom.dat")
        let magicComPath = pick("data/magiccom.ndt", "data/magiccom.dat")
        let raceComPath = pick("data/racecom.ndt", "data/racecom.dat")

        let itemCom = parseComFile(vfs.readDecompressed(itemComPath))
        let magicCom = parseComFile(vfs.readDecompressed(magicComPath))
        let raceCom = parseComFile(vfs.readDecompressed(raceComPath))

        // Races (86 bytes each)
        var races: [RaceDef] = []
        if let d = vfs.readDecompressed(racePath) {
            let n = d.count / 86
            races.reserveCapacity(n)
            for i in 0..<n {
                let off = i * 86
                let name = TextCodec.decodeCp949Z(d, off, 20)
                var v = [Int](repeating: 0, count: 33)
                for k in 0..<33 { v[k] = Bytes.s16(d, off + 20 + k * 2) }
                let terrain = Array(v[21..<29])
                let magics = [v[29], v[30], v[31], v[32]]
                races.append(RaceDef(id: i, name: name, v: v, terrainCosts: terrain, defaultMagics: magics))
            }
        }

        // Items (56 bytes each)
        var items: [ItemDef] = []
        if let d = vfs.readDecompressed(itemPath) {
            let n = d.count / 56
            for i in 0..<n {
                let off = i * 56
                let name = TextCodec.decodeCp949Z(d, off, 20)
                var v = [Int](repeating: 0, count: 18)
                for k in 0..<18 { v[k] = Bytes.s16(d, off + 20 + k * 2) }
                var desc = (i < itemCom.count ? itemCom[i] : nil) ?? ""
                if version == .ft2 { desc = desc.replacingOccurrences(of: "래디쉬", with: GameData.FT2_CHAR_NAMES[5]) }
                items.append(ItemDef(id: i, name: name, desc: desc, v: v))
            }
        }

        // Magics (FT2: 64 bytes, FT1: 54 bytes)
        var magics: [MagicDef] = []
        let recSize = version == .ft2 ? 64 : 54
        if let d = vfs.readDecompressed(magicPath) {
            let n = d.count / recSize
            for i in 0..<n {
                let o = i * recSize
                let name = TextCodec.decodeCp949Z(d, o, 20)
                let learnLevel = Bytes.s16(d, o + 20)
                let mpCost = Bytes.s16(d, o + 22)
                let fw = Bytes.s16(d, o + 24)
                let we = Bytes.s16(d, o + 26)
                let ld = Bytes.s16(d, o + 28)
                let minR = Bytes.s16(d, o + 30)
                let maxR = Bytes.s16(d, o + 32)
                let apd = TextCodec.decodeAsciiZ(d, o + 34, 10)
                let wavIdx = Bytes.s16(d, o + 46)
                let wav: String
                if wavIdx > 0 && wavIdx < 100 {
                    wav = String(format: "magic%02ld", wavIdx)
                } else {
                    wav = TextCodec.decodeAsciiZ(d, o + 44, 8)
                }
                let shortTag = recSize >= 64 ? TextCodec.decodeCp949Z(d, o + 54, 10) : ""
                let desc = (i < magicCom.count ? magicCom[i] : nil) ?? ""
                magics.append(MagicDef(id: i, name: name, shortTag: shortTag, desc: desc,
                                       learnLevel: learnLevel, mpCost: mpCost, elemFW: fw, elemWE: we, elemLD: ld,
                                       minRange: minR, maxRange: maxR, apdName: apd, wavName: wav,
                                       targetSide: Bytes.u16(d, o + 48), aoeType: Bytes.u16(d, o + 50),
                                       learnMask: Bytes.u16(d, o + 52)))
            }
        }

        let opening = decodeTextFile(vfs.readDecompressed("data/opening.txt"))
        let ending = decodeTextFile(vfs.readDecompressed("data/ending.txt"))
        var staff = ""
        if version == .ft2 && vfs.exists("data/staff.lst") {
            staff = parseStaffList(decodeTextFile(vfs.readDecompressed("data/staff.lst")))
        }
        if staff.isEmpty {
            staff = decodeTextFile(vfs.readDecompressed("data/stafflst.txt"))
        }

        // Visual scenes (30 bytes each)
        var scenes: [Int: [VisualSceneEntry]] = [:]
        if let d = vfs.readDecompressed(version == .ft2 ? "data/vsllst.dat" : "data/grplist.dat"), d.count >= 30 {
            for i in 0..<(d.count / 30) {
                let o = i * 30
                let group = Bytes.u16(d, o)
                let sub = Bytes.u16(d, o + 4)
                let name = TextCodec.decodeAsciiZ(d, o + 6, 18)
                let x = Bytes.s16(d, o + 24)
                let y = Bytes.s16(d, o + 26)
                if !name.isEmpty && name.caseInsensitiveCompare("NO_ENTRY") != .orderedSame {
                    scenes[group, default: []].append(VisualSceneEntry(groupId: group, subIdx: sub, bmpName: name, x: x, y: y))
                }
            }
        }

        var stages: [Int] = []
        let maxStage = version == .ft2 ? 17 : 50
        for s in 1...maxStage where vfs.exists(String(format: "data/event%02ld.dat", s)) {
            stages.append(s)
        }

        return GameData(version: version, races: races, items: items, magics: magics, raceDescs: raceCom,
                        openingText: opening, endingText: ending, staffText: staff,
                        availableStages: stages, visualScenes: scenes)
    }

    // MARK: - helpers

    public func getVisualSceneEntries(_ stage: Int) -> [VisualSceneEntry] {
        let group: Int
        if version == .ft2 {
            group = (stage < 21 || stage > 33) ? 0 : stage - 20
        } else {
            group = (stage < 0 || stage >= GameData.ft1VisualGroupTable.count) ? -1 : GameData.ft1VisualGroupTable[stage]
        }
        return visualScenes[group] ?? []
    }

    private static func parseStaffList(_ text: String) -> String {
        if text.isEmpty { return "" }
        var sb = ""
        let norm = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let regex = try? NSRegularExpression(pattern: "/[^/]+/")
        for line in norm.components(separatedBy: "\n") {
            let t = TextCodec.javaTrim(line)
            if t.hasPrefix("//") { continue }
            if t == "/SPACE/" {
                sb += "\n"
            } else {
                let range = NSRange(t.startIndex..., in: t)
                let stripped = regex?.stringByReplacingMatches(in: t, range: range, withTemplate: "") ?? t
                let t2 = TextCodec.javaTrim(stripped)
                if !t2.isEmpty { sb += t2 + "\n" }
            }
        }
        return TextCodec.javaTrim(sb)
    }

    /// 256 offsets (s32) in the first 1024 bytes, each pointing to a NUL-terminated CP949 string.
    private static func parseComFile(_ b: [UInt8]?) -> [String?] {
        var out = [String?](repeating: nil, count: 256)
        guard let b = b, b.count >= 1024 else { return out }
        for i in 0..<256 {
            let off = Bytes.s32(b, i * 4)
            if off >= 1024 && off < b.count {
                out[i] = TextCodec.decodeCp949Z(b, off, 256)
            } else {
                out[i] = ""
            }
        }
        return out
    }

    private static func decodeTextFile(_ b: [UInt8]?) -> String {
        guard let b = b, !b.isEmpty else { return "" }
        let kr = TextCodec.decode(b[...], as: TextCodec.cp949)
        if kr.contains("대륙") || kr.contains("한글") || kr.contains("프로그램") || kr.contains("캐릭터") { return kr }
        let jp = TextCodec.decode(b[...], as: TextCodec.shiftJis)
        if jp.contains("大陸") || jp.contains("エントリヒ") { return jp }
        return kr
    }

    public func getStageObjective(_ stage: Int) -> String? {
        let t = GameData.FT1_STAGE_OBJECTIVES
        if version == .ft2 || stage < 1 || stage > t.count { return nil }
        return t[stage - 1]
    }

    public func getCharName(_ id: Int) -> String {
        let t = version == .ft2 ? GameData.FT2_CHAR_NAMES : GameData.FT1_CHAR_NAMES
        if id >= 0 && id < t.count && !t[id].isEmpty { return t[id] }
        return "유닛 #\(id)"
    }

    public func getStageTitle(_ id: Int) -> String {
        let t = version == .ft2 ? GameData.FT2_STAGE_TITLES : GameData.FT1_STAGE_TITLES
        if id >= 0 && id < t.count && !t[id].isEmpty { return t[id] }
        return "Stage \(id)"
    }

    public func getRace(_ id: Int) -> RaceDef? { (id >= 0 && id < races.count) ? races[id] : nil }
    public func getItem(_ id: Int) -> ItemDef? { (id >= 0 && id < items.count) ? items[id] : nil }
    public func getMagic(_ id: Int) -> MagicDef? { (id >= 0 && id < magics.count) ? magics[id] : nil }
}
