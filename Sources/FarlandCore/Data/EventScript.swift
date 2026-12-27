// Port of com.ftport.core.data.EventScript
// Java used `int[] cursor` out-parameters; Swift uses `inout Int`.

import Foundation

public final class EventScript {
    public let scriptId: Int
    public let code: [UInt8]
    public let labels: [String: Int]
    public let firstLabel: String?

    private init(scriptId: Int, code: [UInt8], labels: [String: Int], firstLabel: String?) {
        self.scriptId = scriptId
        self.code = code
        self.labels = labels
        self.firstLabel = firstLabel
    }

    public static func load(_ vfs: GameVfs, _ id: Int, _ voice: Bool) -> EventScript? {
        var data: [UInt8]? = nil
        if voice { data = vfs.readDecompressed(String(format: "data/voice%02ld.dat", id)) }
        if data == nil { data = vfs.readDecompressed(String(format: "data/event%02ld.dat", id)) }
        guard let d = data, d.count >= 6 else { return nil }

        var map: [String: Int] = [:]
        var first: String? = nil
        var length = d.count
        var i = 0
        while i < length && i < d.count && d[i] != 255 {
            var j = i
            while j < d.count && d[j] != 0 { j += 1 }
            let next = j + 5
            if next > d.count { break }
            let name = TextCodec.decode(d[i..<j], as: TextCodec.cp949)
            let off = Bytes.s32(d, j + 1)
            if off < 0 || off >= d.count { break }
            let lower = name.lowercased()
            map[lower] = off
            if first == nil { first = lower }
            if off < length { length = off }
            i = next
        }
        return EventScript(scriptId: id, code: d, labels: map, firstLabel: first)
    }

    public func findLabel(_ name: String?) -> Int {
        guard let name = name, let v = labels[name.lowercased()] else { return -1 }
        return v
    }

    public func hasLabel(_ name: String?) -> Bool { findLabel(name) >= 0 }

    /// 0x80 prefix = 32-bit LE value follows; otherwise a signed byte.
    public func readVarInt(_ cur: inout Int) -> Int {
        if cur >= code.count { return 0 }
        let v = Int(code[cur])
        let next = cur + 1
        if v == 128 {
            let end = next + 4
            if end > code.count { cur = code.count; return 0 }
            let r = Bytes.s32(code, next)
            cur = end
            return r
        }
        cur = next
        return Int(Int8(truncatingIfNeeded: v))
    }

    public func readCString(_ cur: inout Int) -> String {
        if cur >= code.count { return "" }
        var e = cur
        while e < code.count && code[e] != 0 { e += 1 }
        let s = TextCodec.decode(code[cur..<e], as: TextCodec.cp949)
        cur = e < code.count ? e + 1 : code.count
        return s
    }

    public func readAsciiString(_ cur: inout Int) -> String {
        if cur >= code.count { return "" }
        var e = cur
        while e < code.count && code[e] != 0 { e += 1 }
        let s = TextCodec.latin1(code[cur..<e])
        cur = e < code.count ? e + 1 : code.count
        return s
    }

    /// Returns [restartMap, bgm] (-1 when unknown).
    public static func findRestartMapAndBgm(_ vfs: GameVfs, _ id: Int, _ voice: Bool) -> [Int] {
        var result = [-1, -1]
        guard let s = load(vfs, id, voice) else { return result }
        var label = s.findLabel("restart")
        if label < 0 { label = s.findLabel("outfield") }
        if label < 0 { label = s.findLabel("begin") }
        if label < 0 { return result }
        var cur = label
        let limit = min(s.code.count, label + 160)
        while cur + 1 < limit {
            let op = s.code[cur]; cur += 1
            if op == 255 {
                let c = Int(s.code[cur]); cur += 1
                if c == 255 || c == 36 { break }
                if c == 10 {
                    result[0] = s.readVarInt(&cur)
                } else if c == 14 {
                    let v = s.readVarInt(&cur)
                    if v >= 0 && v < 240 { result[1] = v }
                } else if c == 0 {
                    _ = s.readVarInt(&cur)
                } else if [1, 2, 3, 11, 13, 17, 21, 24, 26].contains(c) {
                    _ = s.readVarInt(&cur)
                } else if [12, 15, 31, 37, 41, 42, 43, 44].contains(c) {
                    _ = s.readVarInt(&cur)
                    _ = s.readVarInt(&cur)
                } else if [6, 16, 32, 46, 61, 62].contains(c) {
                    _ = s.readCString(&cur)
                }
            }
        }
        // Android v1.0.50: FT1 restart labels never contain OP 0x0E; fall back to the last BGM
        // set before battle start (OP 0x1D) in begin/outfield, so a loaded FT1 save with a
        // missing BGM id still plays the stage's battle theme instead of the BGM 2 default.
        if result[1] < 0 {
            var startOff = s.findLabel("begin")
            if startOff < 0 { startOff = s.findLabel("outfield") }
            if startOff >= 0 {
                var lastBgm = -1
                var i = startOff
                while i + 2 < s.code.count {
                    if s.code[i] != 0xFF { i += 1; continue }
                    let op = s.code[i + 1]
                    if op == 0x0E {
                        let b = Int(Int8(bitPattern: s.code[i + 2]))
                        if b >= 0 && b < 0x40 { lastBgm = b }
                        i += 3
                    } else if op == 0x1D {
                        if lastBgm >= 0 { result[1] = lastBgm }
                        break
                    } else {
                        i += 1
                    }
                }
            }
        }
        return result
    }
}
