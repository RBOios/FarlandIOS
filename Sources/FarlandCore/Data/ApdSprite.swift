// Port of com.ftport.core.data.ApdSprite
// parseAnimScript was reconstructed from jadx output whose control flow is heavily mangled by try/catch
// duplication; the behaviour below follows the logical structure (see PORTING.md, "ApdSprite").

import Foundation

public final class ApdSprite {
    public struct Cell {
        public let bmpIndex: Int
        public let transKey: Int
        public let srcX: Int, srcY: Int, w: Int, h: Int
        public let offX: Int, offY: Int
    }

    public struct Frame {
        public let anchorX: Int
        public let anchorY: Int
        public let cellIndices: [Int]
    }

    public struct AnimStep {
        public let frameIndex: Int
        public let durationMs: Int
        public let moveX: Int
        public let moveY: Int
        public let sfxId: Int
        /// v1.0.75: the step carries an `A` marker (outside parentheses) = the moment a strike/arrow lands.
        public let impact: Bool
        public init(_ frame: Int, _ dur: Int, _ mx: Int, _ my: Int, _ sfx: Int = 0, _ impact: Bool = false) {
            frameIndex = frame; durationMs = dur; moveX = mx; moveY = my; sfxId = sfx; self.impact = impact
        }
    }

    public final class Animation {
        public let name: String
        public let steps: [AnimStep]
        public let triggerSfxId: Int
        public let hasStepSfx: Bool
        public let totalDurationMs: Int
        /// v1.0.75: cumulative time at the first impact step, -1 when the script has none.
        public let impactMs: Int

        public init(name: String, steps: [AnimStep], triggerSfxId: Int) {
            self.name = name
            self.steps = steps
            self.triggerSfxId = triggerSfxId
            var sfx = false
            for s in steps { sfx = sfx || s.sfxId > 0 }
            hasStepSfx = sfx
            var total = 0
            var impactAt = -1
            for s in steps {
                if s.impact && impactAt < 0 { impactAt = total }
                total += max(16, s.durationMs)
            }
            totalDurationMs = max(16, total)
            impactMs = impactAt
        }
    }

    public let name: String
    public let bmps: [BmpImage?]
    public let cells: [Cell?]
    public let frames: [Frame?]
    public let anims: [String: Animation]
    public let firstAnim: Animation?
    /// v1.0.75: the raw per-animation scripts (keys upper-cased), used by the arrow-flight code.
    public let rawScripts: [String: String]

    // Internal (not private) so tests can inject fake sheets into the sprite cache.
    init(name: String, bmps: [BmpImage?], cells: [Cell?], frames: [Frame?], anims: [String: Animation], firstAnim: Animation?,
                 rawScripts: [String: String] = [:]) {
        self.name = name; self.bmps = bmps; self.cells = cells; self.frames = frames
        self.anims = anims; self.firstAnim = firstAnim; self.rawScripts = rawScripts
    }

    // MARK: - load

    public static func load(_ vfs: GameVfs, _ nameIn: String?) -> ApdSprite? {
        guard let nameIn = nameIn, !nameIn.isEmpty, nameIn != "0" else { return nil }
        let trimmed = TextCodec.javaTrim(nameIn)
        let path: String
        if trimmed.lowercased().hasSuffix(".apd") {
            path = trimmed.contains("/") ? trimmed : "sprite/" + trimmed
        } else {
            path = "sprite/" + trimmed + ".apd"
        }
        guard let d = vfs.readDecompressed(path), d.count >= 16 else { return nil }

        let version: Int
        if d[1] == 68 && d[2] == 80 && d[3] == 65 {
            version = Int(d[0]) - 48
        } else {
            version = -1
        }
        if version < 0 || version > 3 { return nil }

        let bmpCount = Bytes.u16(d, 8)
        let cellCount = Bytes.u16(d, 10)
        let frameCount = Bytes.u16(d, 12)
        let animCount = Bytes.u16(d, 14)

        var pos = 16
        var bmps = [BmpImage?](repeating: nil, count: bmpCount)
        var bi = 0
        while bi < bmpCount && pos + 256 <= d.count {
            let bname = TextCodec.decodeAsciiZ(d, pos, 256)
            var raw = vfs.readDecompressed("sprite/" + bname) ?? vfs.readDecompressed("bmp/" + bname)
            if raw == nil && (bname.hasSuffix(".") || bname.hasSuffix(" ")) {
                var stripped = bname
                while let last = stripped.last, last == "." || last == " " { stripped.removeLast() }
                raw = vfs.readDecompressed("sprite/" + stripped) ?? vfs.readDecompressed("bmp/" + stripped)
            }
            bmps[bi] = raw != nil ? BmpImage.decode(raw) : nil
            bi += 1
            pos += 256
        }

        var cells = [Cell?](repeating: nil, count: cellCount)
        var ci = 0
        while ci < cellCount {
            let next = pos + 20
            if next > d.count { break }
            cells[ci] = Cell(bmpIndex: Bytes.u8(d, pos),
                             transKey: version >= 2 ? Bytes.u8(d, pos + 1) : 255,
                             srcX: Bytes.s16(d, pos + 2), srcY: Bytes.s16(d, pos + 4),
                             w: Bytes.s16(d, pos + 6), h: Bytes.s16(d, pos + 8),
                             offX: Bytes.s16(d, pos + 10), offY: Bytes.s16(d, pos + 12))
            ci += 1
            pos = next
        }

        let frameRec = version >= 3 ? 520 : 72
        let maxCells = version < 3 ? 32 : 256
        var frames = [Frame?](repeating: nil, count: frameCount)
        var fi = 0
        while fi < frameCount {
            let next = pos + frameRec
            if next > d.count { break }
            let ax = Bytes.s16(d, pos)
            let ay = Bytes.s16(d, pos + 4)
            let n = min(Bytes.u16(d, pos + 6), maxCells)
            var idx = [Int](repeating: 0, count: n)
            for k in 0..<n { idx[k] = Bytes.u16(d, pos + 8 + k * 2) }
            frames[fi] = Frame(anchorX: ax, anchorY: ay, cellIndices: idx)
            fi += 1
            pos = next
        }

        var animNames = [String?](repeating: nil, count: animCount)
        var animOff = [Int](repeating: 0, count: animCount)
        var animLen = [Int](repeating: 0, count: animCount)
        let scriptBase = pos
        var ai = 0
        var p2 = pos
        while ai < animCount {
            let next = p2 + 36
            if next > d.count { break }
            animNames[ai] = TextCodec.decodeAsciiZ(d, p2, 32)
            animOff[ai] = Bytes.s16(d, p2 + 32)
            animLen[ai] = Bytes.s16(d, p2 + 34)
            ai += 1
            p2 = next
        }
        let dataBase = p2   // Java: i15 (script offsets are relative to the end of the anim table)
        _ = scriptBase

        var scripts: [String: String] = [:]
        for i in 0..<animCount {
            guard let nm = animNames[i] else { continue }
            let start = max(0, animOff[i]) + dataBase
            if start < d.count {
                let len = min(max(0, animLen[i]), d.count - start)
                scripts[nm.uppercased()] = TextCodec.latin1(d[start..<(start + len)])
            } else {
                scripts[nm.uppercased()] = ""
            }
        }

        var anims: [String: Animation] = [:]
        var first: Animation? = nil
        for i in 0..<animCount {
            guard let nm = animNames[i] else { continue }
            let up = nm.uppercased()
            var sfx = -1
            let moves = !(up.contains("WALK") || up.contains("RUN"))
            let steps = parseAnimScript(scripts[up] ?? "", frameCount, &sfx, scripts, 0, moves)
            let a = Animation(name: nm, steps: steps, triggerSfxId: sfx)
            anims[up] = a
            if first == nil { first = a }
        }

        // Synthesize seamless full left+right stride cycles (RUN1+RUN2 -> RUN_FULL,
        // WALK1+WALK2 -> WALK_FULL, FLY1+FLY2 -> FLY_FULL; Android v1.0.49 added FLY)
        // so characters NEVER hop on one leg while walking/flying across multiple tiles.
        for pre in ["F.", "B."] {
            synthesizeCombinedStride(&anims, pre + "RUN1", pre + "RUN2", pre + "RUN_FULL")
            synthesizeCombinedStride(&anims, pre + "WALK1", pre + "WALK2", pre + "WALK_FULL")
            synthesizeCombinedStride(&anims, pre + "FLY1", pre + "FLY2", pre + "FLY_FULL")
            synthesizeCombinedStride(&anims, pre + "WALKA1", pre + "WALKA2", pre + "WALKA")
            synthesizeCombinedStride(&anims, pre + "WALKB1", pre + "WALKB2", pre + "WALKB")
        }
        return ApdSprite(name: trimmed, bmps: bmps, cells: cells, frames: frames, anims: anims, firstAnim: first,
                         rawScripts: scripts)
    }

    private static func synthesizeCombinedStride(_ map: inout [String: Animation], _ a: String, _ b: String, _ out: String) {
        guard let a1 = map[a], let a2 = map[b], map[out] == nil else { return }
        var same = a1.steps.count == a2.steps.count
        if same {
            for i in 0..<a1.steps.count where a1.steps[i].frameIndex != a2.steps[i].frameIndex {
                same = false
                break
            }
        }
        if same {
            map[out] = a1
            return
        }
        map[out] = Animation(name: out, steps: a1.steps + a2.steps,
                             triggerSfxId: a1.triggerSfxId > 0 ? a1.triggerSfxId : a2.triggerSfxId)
    }

    // MARK: - animation script

    private static let scriptSplitRegex = try! NSRegularExpression(
        pattern: "(?<=[0-9,)])(?=[SMPN]-?[0-9])", options: [.caseInsensitive])

    /// Java String.split(sep): trailing empty strings removed; no match -> [s].
    private static func javaSplit(_ s: String, _ sep: Character) -> [String] {
        if !s.contains(sep) { return [s] }
        var parts = s.split(separator: sep, omittingEmptySubsequences: false).map(String.init)
        while let l = parts.last, l.isEmpty { parts.removeLast() }
        return parts
    }

    /// nil = Java would throw NumberFormatException (overflow).
    private static func parseIntSafe(_ s: String?, _ def: Int) -> Int? {
        guard let s = s, !s.isEmpty else { return def }
        var sb = ""
        for ch in s {
            if ch >= "0" && ch <= "9" { sb.append(ch) }
            else if ch == "-" && sb.isEmpty { sb.append(ch) }
            else { break }
        }
        if sb.isEmpty || sb == "-" { return def }
        guard let v = Int32(sb) else { return nil }
        return Int(v)
    }

    private static func markerSfx(_ s: String) -> Int {
        let u = Array(s.utf16)
        guard let open = u.firstIndex(of: 40) else { return 0 }
        guard let close = u[(open + 1)...].firstIndex(of: 41) else { return 0 }
        let start = open + 1
        if close <= start { return 0 }
        let inner = String(decoding: u[start..<close], as: UTF16.self)
        return max(0, parseIntSafe(inner, 0) ?? 0)
    }

    private static func stripSfxMarkers(_ s: String) -> String {
        var out = ""
        var depth = 0
        for ch in s {
            if ch == "(" { depth += 1 }
            else if ch == ")" { if depth > 0 { depth -= 1 } }
            else if depth <= 0 && ((ch >= "0" && ch <= "9") || ch == "," || ch == "-") { out.append(ch) }
        }
        return out
    }

    private static func clampFrame(_ v: Int, _ count: Int) -> Int {
        if count > 0 && v >= 0 { return v >= count ? count - 1 : v }
        return 0
    }

    private static func extendFrameGroup(_ list: inout [AnimStep], _ start: Int, _ target: Int) {
        let size = list.count - start
        if size <= 0 { return }
        var k = size
        while k < target {
            list.append(list[(k % size) + start])
            k += 1
        }
    }

    static func parseAnimScript(_ script: String, _ frameCount: Int, _ sfxOut: inout Int,
                                        _ map: [String: String]?, _ depth: Int, _ moves: Bool) -> [AnimStep] {
        var steps: [AnimStep] = []
        let ns = script as NSString
        let spaced = scriptSplitRegex.stringByReplacingMatches(
            in: script, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
        // Java `split("\\s+")`. NOTE: do not split by Character here: Swift treats "\r\n" as ONE Character, so the old
        // `split(whereSeparator:)` never separated "\r\n" and glued e.g. "P9,10,11\r\nM6,-6" into a single token
        // (frame "116" -> clamped to the last frame, B.KICK played ~2.5 s of wrong frames). Split on UTF-16 units instead.
        let tokens = TextCodec.javaTrim(spaced)
            .components(separatedBy: CharacterSet(charactersIn: " \t\n\u{0B}\u{0C}\r"))
            .filter { !$0.isEmpty }

        var extendTo = 0     // Java iMin  (set by 'N')
        var groupStart = 0   // Java size
        var duration = 120   // Java iMax  (set by 'S')
        var accX = 0
        var accY = 0

        for tokenIn in tokens {
            var token = tokenIn
            if token.isEmpty { continue }
            if token.first == "@" && depth < 3 && map != nil {
                for part in javaSplit(token, ",") {
                    let t = TextCodec.javaTrim(part)
                    if t.hasPrefix("@"), let sub = map![String(t.dropFirst()).uppercased()] {
                        steps.append(contentsOf: parseAnimScript(sub, frameCount, &sfxOut, map, depth + 1, moves))
                        groupStart = steps.count
                        extendTo = 0
                    }
                }
                continue
            }

            let chars = Array(token)
            if chars.count >= 2 && String(chars[0]).uppercased() == "H" && String(chars[1]).uppercased() == "P" {
                token = String(token.dropFirst())
            }
            let c = String(token.first!).uppercased()
            let rest = String(token.dropFirst())

            if c == "S" {
                if let v = parseIntSafe(rest, 100) { duration = max(20, v) }
            } else if c == "M" {
                let parts = javaSplit(rest, ",")
                if parts.count >= 2 && groupStart < steps.count {
                    extendFrameGroup(&steps, groupStart, extendTo)
                    guard let dx = moves ? parseIntSafe(parts[0], 0) : 0,
                          let dy = moves ? parseIntSafe(parts[1], 0) : 0 else { continue }
                    var total = 0
                    for k in groupStart..<steps.count { total += steps[k].durationMs }
                    if total == 0 { continue }  // Java: ArithmeticException, token dropped
                    var cum = 0
                    for k in groupStart..<steps.count {
                        let st = steps[k]
                        cum += st.durationMs
                        // Java long arithmetic, division truncates toward zero
                        let mx = accX + Int((Int64(dx) * Int64(cum)) / Int64(total))
                        let my = accY + Int((Int64(dy) * Int64(cum)) / Int64(total))
                        steps[k] = AnimStep(st.frameIndex, st.durationMs, mx, my, st.sfxId, st.impact)
                    }
                    accX += dx
                    accY += dy
                    groupStart = steps.count
                    extendTo = 0
                }
            } else if c == "N" {
                if let v = parseIntSafe(rest, 0) { extendTo = min(256, v) }
            } else if c == "P" || (c >= "0" && c <= "9" && c.count == 1) || c == "," {
                if c == "P" { token = rest }
                for part in javaSplit(token, ",") {
                    let t = TextCodec.javaTrim(part)
                    if t.isEmpty { continue }
                    var prev = -1
                    var pendingSfx = 0
                    var pendingImpact = false
                    for sub in javaSplit(t, "-") {
                        let s = TextCodec.javaTrim(sub)
                        if s.isEmpty { continue }
                        let marker = markerSfx(s)
                        if marker > 0 && sfxOut < 0 { sfxOut = marker }
                        let sfx = marker <= 0 ? pendingSfx : marker
                        let impact = pendingImpact || s.replacingOccurrences(of: "\\([^)]*\\)", with: "", options: .regularExpression).contains("A")
                        let value = parseIntSafe(stripSfxMarkers(s), -1) ?? -1
                        if value < 0 {
                            pendingSfx = sfx
                            pendingImpact = impact
                            continue
                        }
                        let f = clampFrame(value, frameCount)
                        if prev < 0 {
                            steps.append(AnimStep(f, duration, accX, accY, sfx, impact))
                        } else if prev != f {
                            let dir = prev < f ? 1 : -1
                            var k = prev + dir
                            while true {
                                steps.append(AnimStep(clampFrame(k, frameCount), duration, accX, accY, k == f ? sfx : 0, k == f && impact))
                                if k == f { break }
                                k += dir
                            }
                        }
                        prev = f
                        pendingSfx = 0
                        pendingImpact = false
                    }
                }
            }
        }

        extendFrameGroup(&steps, groupStart, extendTo)
        if steps.isEmpty { steps.append(AnimStep(0, 200, 0, 0)) }
        return steps
    }

    // MARK: - queries

    public func hasExactOrPrefixedAnim(_ name: String?) -> Bool {
        guard let name = name, !name.isEmpty, !anims.isEmpty else { return false }
        let u = name.uppercased()
        return anims[u] != nil || anims["F." + u] != nil || anims["B." + u] != nil
            || anims["F." + u + "1"] != nil || anims["B." + u + "1"] != nil
    }

    public func hasCompleteFrames(_ anim: Animation?) -> Bool {
        guard let anim = anim else { return false }
        for step in anim.steps {
            if step.frameIndex < 0 || step.frameIndex >= frames.count { return false }
            guard let frame = frames[step.frameIndex] else { return false }
            for ci in frame.cellIndices {
                if ci >= cells.count { return false }
                guard let cell = cells[ci] else { return false }
                let bmp: BmpImage? = cell.bmpIndex < bmps.count ? bmps[cell.bmpIndex] : nil
                guard let b = bmp, cell.srcX >= 0, cell.srcY >= 0, cell.w > 0, cell.h > 0,
                      cell.srcX + cell.w <= b.width, cell.srcY + cell.h <= b.height else { return false }
            }
        }
        return true
    }

    public func findAnim(_ name: String?, _ dir: Int) -> Animation? {
        if anims.isEmpty { return nil }
        let d = dir & 3
        let front = (d == 0 || d == 1)
        let s3 = front ? "F." : "B."
        let s4 = front ? "B." : "F."

        func first(_ keys: [String]) -> Animation? {
            for k in keys { if let a = anims[k] { return a } }
            return nil
        }

        if let name = name, !name.isEmpty {
            var up = name.uppercased()
            if up.hasPrefix("F.") || up.hasPrefix("B.") {
                if let a = anims[up] { return a }
                up = String(up.dropFirst(2))
            }
            if up == "WALK" {
                if let a = first([s3 + "WALK_FULL", s3 + "WALK", s3 + "WALK2", s3 + "WALK1",
                                  s3 + "RUN_FULL", s3 + "RUN", s3 + "RUN1", s3 + "RUN2"]) { return a }
            } else if up == "RUN" {
                if let a = first([s3 + "RUN_FULL", s3 + "RUN", s3 + "RUN1", s3 + "RUN2",
                                  s3 + "FLY_FULL", s3 + "FLY", s3 + "FLY1", s3 + "FLY2",
                                  s3 + "WALK_FULL", s3 + "WALK", s3 + "WALK1"]) { return a }
            } else if up == "FLY" {
                if let a = first([s3 + "FLY_FULL", s3 + "FLY", s3 + "FLY1", s3 + "FLY2",
                                  s3 + "RUN_FULL", s3 + "RUN", s3 + "RUN1"]) { return a }
            }
            if let a = anims[s3 + up] { return a }
            if let a = anims[s3 + up + "1"] { return a }
            if up.hasPrefix("WALK") || up.hasPrefix("RUN") {
                if let a = first([s3 + "RUN_FULL", s3 + "WALK_FULL", s3 + "RUN", s3 + "WALK",
                                  s3 + "WALK1", s3 + "RUN1", s3 + "WALK2", s3 + "RUN2"]) { return a }
            } else if up.hasPrefix("ATACK") || up.hasPrefix("ATTACK") {
                if let a = first([s3 + "ATTACK1", s3 + "ATTACK2", s3 + "ATTACK"]) { return a }
            } else if up.hasPrefix("MAGIC") || up.hasPrefix("CAST") {
                if let a = first([s3 + "CAST1A", s3 + "CAST1B", s3 + "CAST2A"]) { return a }
            } else if up == "DAMAGE" {
                if let a = first([s3 + "MIDDLE_DAMAGE", s3 + "A/DAMAGE", s3 + "S/DAMAGE"]) { return a }
            } else if up == "SET", let a = anims[s3 + "STAND"] {
                return a
            }
            if let a = anims[up] { return a }
            if let a = anims[s4 + up] { return a }
        }
        if let a = first([s3 + "STAND", s3 + "SET", s3 + "WAIT", s3 + "WALK1", s3 + "WALK",
                          s3 + "EFFECT", "F.STAND", "F.SET", "F.EFFECT"]) { return a }
        return firstAnim
    }

    public static func isDirFlipped(_ dir: Int) -> Bool {
        let d = dir & 3
        return d == 1 || d == 2
    }

    // MARK: - drawing

    public func drawFrame(_ dst: inout [UInt32], dstW: Int, dstH: Int, x: Int, y: Int,
                          frame frameIn: Int, offX: Int, offY: Int, flip: Bool, alpha: Int, eventStep: Int = 0) {
        if frames.isEmpty { return }
        var fidx = frameIn
        if fidx < 0 || fidx >= frames.count { fidx = 0 }
        guard let frame = frames[fidx] else { return }
        let shiftX = flip ? -offX : offX
        let baseY = y - frame.anchorY
        for ci in frame.cellIndices {
            if ci >= 0 && ci < cells.count, let cell = cells[ci], cell.bmpIndex >= 0,
               cell.bmpIndex < bmps.count, let bmp = bmps[cell.bmpIndex] {
                let dx = (flip ? (x - cell.offX) - cell.w : x + cell.offX) + shiftX
                bmp.blit(&dst, dstW: dstW, dstH: dstH, dx: dx, dy: baseY + cell.offY + offY,
                         sx: cell.srcX, sy: cell.srcY, w: cell.w, h: cell.h,
                         keyIndex: cell.transKey, flipH: flip, useTopLeft: false,
                         alpha: alpha, eventStep: eventStep)
            }
        }
    }

    /// timeMs: Java long. loop: wrap with floorMod over totalDurationMs. applyMove: use per-step move offsets.
    public func drawAnimAtTime(_ dst: inout [UInt32], dstW: Int, dstH: Int, x: Int, y: Int,
                               anim: Animation?, timeMs: Int64, loop: Bool, flip: Bool,
                               applyMove: Bool = false, alpha: Int, eventStep: Int = 0) {
        guard let anim = anim, !anim.steps.isEmpty else {
            drawFrame(&dst, dstW: dstW, dstH: dstH, x: x, y: y, frame: 0, offX: 0, offY: 0,
                      flip: flip, alpha: alpha, eventStep: eventStep)
            return
        }
        var t = timeMs
        if loop {
            // Java floorMod(long, long)
            let m = Int64(anim.totalDurationMs)
            let r = t % m
            t = r == 0 ? 0 : (((t ^ m) >> 63) | 1) > 0 ? r : r + m
        }
        var step = anim.steps[anim.steps.count - 1]
        var mx = step.moveX
        var my = step.moveY
        var acc: Int64 = 0
        var prevX = 0
        var prevY = 0
        for s in anim.steps {
            let dur = Int64(max(16, s.durationMs))
            let end = acc + dur
            if t < end {
                let local = max(Int64(0), t - acc)
                mx = prevX + Int(((Int64(s.moveX) - Int64(prevX)) * local) / dur)
                my = prevY + Int(((Int64(s.moveY) - Int64(prevY)) * local) / dur)
                step = s
                break
            }
            prevX = s.moveX
            prevY = s.moveY
            acc = end
        }
        drawFrame(&dst, dstW: dstW, dstH: dstH, x: x, y: y, frame: step.frameIndex,
                  offX: applyMove ? mx : 0, offY: applyMove ? my : 0, flip: flip, alpha: alpha, eventStep: eventStep)
    }

    /// Interpolated displacement Y of `anim` at `elapsedMs`, matching drawAnimAtTime's step walk (Android v1.0.30).
    public static func moveYAt(_ anim: Animation?, _ elapsedMs: Int64, _ loop: Bool) -> Int {
        guard let anim = anim, !anim.steps.isEmpty else { return 0 }
        var t = elapsedMs
        if loop {
            let m = Int64(max(1, anim.totalDurationMs))
            t = ((t % m) + m) % m
        }
        var previousY = 0
        var acc: Int64 = 0
        for s in anim.steps {
            let dur = Int64(max(16, s.durationMs))
            if t < acc + dur {
                return previousY + Int((Int64(s.moveY - previousY) * max(Int64(0), t - acc)) / dur)
            }
            acc += dur
            previousY = s.moveY
        }
        return anim.steps[anim.steps.count - 1].moveY
    }
}
