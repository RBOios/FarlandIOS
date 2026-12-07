import Foundation

/// Java `SpellEffectSequence`. No jadx warnings on this class.
/// RNG draw order is part of the contract (the sequences are generated from the shared battle RNG for the
/// spells listed in `usesBattleRandom`), so every `nextEffectRandom` call keeps Java's left-to-right order.
public final class SpellEffectSequence {
    private static let particleTickMs = 20
    private static let missileOffsets: [[Int]] = [
        [-18, -52, 12, -42, -16, -56, 14, -46, -14, -60, 16, -50],
        [18, -52, -12, -42, 16, -56, -14, -46, 14, -60, -16, -50],
        [-24, -52, 6, -62, -22, -56, 8, -66, -20, -60, 10, -70],
        [24, -52, -6, -62, 22, -56, -8, -66, 20, -60, -10, -70]
    ]

    private enum Motion { case staticPos, snow, rock, eliciaDescent }

    private struct Layer {
        let clip: ApdSprite.Animation
        let x: Int, y: Int
        let delayMs: Int, durationMs: Int
        let screen: Bool
        let motion: Motion
        let variant: Int
    }

    var durationMs = 0
    var replacesPrimary = false
    private var layers: [Layer] = []
    private var particleClips: [ApdSprite.Animation?] = []
    private var particleDelayMs = 0
    private var particleFrames: [[Int]]? = nil
    private let spriteOpt: ApdSprite?
    /// Android v1.0.10: FT2 Banish (#29) halves the battlefield RGB under the pillars.
    public private(set) var dimsBattlefield = false
    /// Android v1.0.10: FT1 Death Fault (#61, apd "0") — a screen-space "map split" sequence with no APD sprite.
    public private(set) var isDeathFault = false
    public private(set) var deathFaultDir = 0
    public private(set) var deathFaultWorldX = 0
    public private(set) var deathFaultWorldY = 0
    public private(set) var deathFaultCaster: Unit? = nil
    private var sprite: ApdSprite { spriteOpt! }

    private init(_ sprite: ApdSprite?) { self.spriteOpt = sprite }

    /// FT.EXE 0x410960..0x410c48 & 0x413c37..0x413df5 (Death Fault #61): 4000ms, no sprite layers.
    static func prepareDeathFault(_ map: Fm2Map?, _ caster: Unit?) -> SpellEffectSequence? {
        guard let caster = caster else { return nil }
        let s = SpellEffectSequence(nil)
        s.isDeathFault = true
        s.replacesPrimary = true
        s.deathFaultDir = caster.dir & 3
        let p = tilePixel(map, caster.mapX, caster.mapY)
        s.deathFaultWorldX = p.0
        s.deathFaultWorldY = p.1
        s.deathFaultCaster = caster
        s.durationMs = 4000
        return s
    }

    /// Java `Math.floorMod` (the D8 backport used by the original).
    private static func floorMod(_ a: Int, _ b: Int) -> Int { ((a % b) + b) % b }

    static func usesBattleRandom(_ ft2: Bool, _ magicId: Int) -> Bool {
        if ft2 { return magicId == 12 || magicId == 19 || magicId == 26 || magicId == 29 || magicId == 83 }
        return magicId == 12 || magicId == 19 || magicId == 35 || magicId == 47 || magicId == 64
    }

    static func prepare(_ ft2: Bool, _ magic: GameData.MagicDef, _ sprite: ApdSprite, _ primary: ApdSprite.Animation,
                        _ map: Fm2Map?, _ unit: Unit, _ tx: Int, _ ty: Int, _ units: [Unit?],
                        _ ce: CombatEngine) -> SpellEffectSequence? {
        let s = SpellEffectSequence(sprite)
        let id = magic.id
        var baseDelay = primary.totalDurationMs

        if id == 12 {
            s.replacesPrimary = true
            for _ in 0..<100 {
                let x = ce.nextEffectRandom(400) + 50 + 70
                let y = ce.nextEffectRandom(360) + 60
                s.add("SNOW1", x, y, 0, 4000, true, .snow, 0)
            }
        } else if ft2 && id == 19 {
            s.prepareDragonSnow(ce, baseDelay + 500)
        } else if ft2 && id == 26 && map != nil {
            s.prepareThunder(ce, map!, magic.maxRange, unit, baseDelay + 500)
        } else if ft2 && id == 83 {
            s.prepareStardust(ce)
        } else if ft2 && id == 29 && map != nil {
            s.prepareBanish(ce, map!, magic.maxRange, unit)
        } else if !ft2 && id == 35 {
            s.replacesPrimary = true
            for _ in 0..<30 {
                let name = "ROCK" + String(ce.nextEffectRandom(8) + 1)
                let x = ce.nextEffectRandom(640)
                let y = ce.nextEffectRandom(480)
                let variant = ce.nextEffectRandom(2) + 1
                s.add(name, x, y, 0, 2000, true, .rock, variant)
            }
        } else if !ft2 && (id == 19 || id == 64) {
            s.replacesPrimary = id == 64
            var i = id == 19 ? 1 : 0
            while i < 100 {
                var x = ce.nextEffectRandom(500) + (id == 19 ? 200 : 0)
                let y = ce.nextEffectRandom(360)
                if id == 19 { x %= 640 }
                s.add("STAR", x, y + 60, id == 19 ? 500 : 0, 1950, true, .staticPos, 0)
                i += 1
            }
        } else if !ft2 && id == 47 {
            s.replacesPrimary = true
            s.add("ACTION1", 320, 0, 0, 3210, true, .eliciaDescent, 0)
            var i = 1
            while i < 100 {
                s.add("STAR", 320, 240, ce.nextEffectRandom(3000), 1520, true, .staticPos, 0)
                i += 1
            }
            s.add("ACTION2", 320, 320, 3210, 0, true, .staticPos, 0)
        } else if !ft2 && id == 37 {
            let p = tilePixel(map, tx, ty)
            let names = ["F.RUN", "CRASH1", "F.STANDB", "B.RUN", "CRASH2"]
            for n in names {
                s.add(n, p.0, p.1, baseDelay, 0, false, .staticPos, 0)
                baseDelay = s.durationMs
            }
        } else if !ft2 && id == 38 {
            let p = tilePixel(map, tx, ty)
            s.add("EFFECTA", p.0, p.1, baseDelay, 0, false, .staticPos, 0)
        } else if ft2 && id == 9 && sprite.anims["F.COMEHERE"] != nil {
            // 이프리타: Ifrit appears first (F.COMEHERE, screen centred like the dragons), then a fire pillar (F.EFFECT) rises on EVERY
            // enemy inside the area. Before this the primary clip was drawn once at the target tile only.
            s.replacesPrimary = true
            s.add("F.COMEHERE", 320, 240, 0, 0, true, .staticPos, 0)
            let delay = s.durationMs
            for t in ce.collectMagicTargets(map, unit, magic, tx, ty, units) where t.isAlive() && unit.isHostileTo(t) {
                let p = tilePixel(map, t.mapX, t.mapY)
                s.add("F.EFFECT", p.0, p.1, delay, 0, false, .staticPos, 0)
            }
        } else if ft2 && id == 53 {
            for t in ce.collectMagicTargets(map, unit, magic, tx, ty, units) where t.isAlive() && unit.isHostileTo(t) {
                let p = tilePixel(map, t.mapX, t.mapY)
                s.add("F.EFFECT", p.0, p.1, baseDelay, 0, false, .staticPos, 0)
            }
        } else if ft2 && id == 78 {
            let p = tilePixel(map, unit.mapX, unit.mapY)
            s.replacesPrimary = true
            let offs = missileOffsets[unit.dir & 3]
            var i = 0
            while i < offs.count {
                s.add("UP_MISSILE2", p.0 + offs[i], p.1 + offs[i + 1], (i / 4) * 120, 0, false, .staticPos, 0)
                i += 2
            }
            var delay = s.durationMs
            for t in ce.collectMagicTargets(map, unit, magic, tx, ty, units) where t.isAlive() && unit.isHostileTo(t) {
                let tp = tilePixel(map, t.mapX, t.mapY)
                delay += 300
                s.add("DOWN_MISSILE2", tp.0, tp.1, delay, 0, false, .staticPos, 0)
            }
        }
        if s.layers.isEmpty && s.particleFrames == nil { return nil }
        return s
    }

    private static func tilePixel(_ map: Fm2Map?, _ x: Int, _ y: Int) -> (Int, Int) {
        guard let map = map else { return (320, 240) }
        let p = map.tileToMapPixel(x, y)
        return (p.x, p.y)
    }

    private func prepareThunder(_ ce: CombatEngine, _ map: Fm2Map, _ range: Int, _ unit: Unit, _ delay: Int) {
        let ux = unit.mapX, uy = unit.mapY
        guard SpellEffectSequence.hasThunderTile(map, ux, uy, range) else { return }
        var spots: [(Int, Int)] = []
        let span = (range * 2) + 1
        while spots.count < 19 {
            var x = 0, y = 0
            while true {
                x = (ce.nextEffectRandom(span) + ux) - range
                y = (ce.nextEffectRandom(span) + uy) - range
                if SpellEffectSequence.isThunderTile(map, ux, uy, x, y, range) { break }
            }
            spots.append(SpellEffectSequence.tilePixel(map, x, y))
        }
        for p in spots {
            add("THUNDER", p.0, p.1, delay + 30 + ce.nextEffectRandom(2000), 0, false, .staticPos, 0)
        }
    }

    private static func hasThunderTile(_ map: Fm2Map, _ x: Int, _ y: Int, _ range: Int) -> Bool {
        if isThunderTile(map, x, y, x, y, range) { return true }
        var yy = y - range
        while yy <= y + range {
            var xx = x - range
            while xx <= x + range {
                if isThunderTile(map, x, y, xx, yy, range) { return true }
                xx += 1
            }
            yy += 1
        }
        return false
    }

    private static func isThunderTile(_ map: Fm2Map, _ x: Int, _ y: Int, _ tx: Int, _ ty: Int, _ range: Int) -> Bool {
        guard let t = map.getTile(tx, ty) else { return false }
        return t.blockA == 0 && t.blockB == 0 && Pathfinder.manhattan(x, y, tx, ty) <= range
    }

    /// FT2 0x439ad8..0x439c37 & 0x43b3d7 (Banish #29): the battlefield is dimmed by 50% and 20 BANISH.APD F.EFFECT pillars drop on
    /// random walkable tiles in the caster's range, one every 200ms (0..3800ms).
    private func prepareBanish(_ ce: CombatEngine, _ map: Fm2Map, _ range: Int, _ caster: Unit) {
        let cx = caster.mapX, cy = caster.mapY
        guard SpellEffectSequence.hasThunderTile(map, cx, cy, range) else { return }
        replacesPrimary = true
        dimsBattlefield = true
        let span = range * 2 + 1
        for i in 0..<20 {
            var x = 0, y = 0
            repeat {
                x = cx + ce.nextEffectRandom(span) - range
                y = cy + ce.nextEffectRandom(span) - range
            } while !SpellEffectSequence.isThunderTile(map, cx, cy, x, y, range)
            let p = SpellEffectSequence.tilePixel(map, x, y)
            add("F.EFFECT", p.0, p.1, i * 200, 0, false, .staticPos, 0)
        }
    }

    private func prepareDragonSnow(_ ce: CombatEngine, _ delay: Int) {
        particleDelayMs = delay + 30
        prepareParticles("SNOW", 1, 3, 200, 99)
        var state = [Int](repeating: 0, count: 297)
        var i = 0
        while i < 297 {
            let variant = ce.nextEffectRandom(3)
            state[i] = ce.nextEffectRandom(640)
            state[i + 1] = ce.nextEffectRandom(480)
            state[i + 2] = variant
            i += 3
        }
        let tick = SpellEffectSequence.particleTickMs
        for f in 0..<(particleFrames?.count ?? 0) {
            var i4 = 0
            while i4 < 297 {
                let speed = (state[i4 + 2] + 1) * tick
                if f > 0 {
                    let drift = (state[i4] - (speed / 6)) - ce.nextEffectRandom(8)
                    state[i4] = SpellEffectSequence.floorMod(drift, 640)
                    state[i4 + 1] = (state[i4 + 1] + (speed / 3)) % 480
                }
                particleFrames![f][i4] = state[i4]
                particleFrames![f][i4 + 1] = state[i4 + 1]
                particleFrames![f][i4 + 2] = state[i4 + 2]
                i4 += 3
            }
        }
    }

    private func prepareStardust(_ ce: CombatEngine) {
        replacesPrimary = true
        prepareParticles("STAR", 0, 5, 250, 80)
        var px = [Int](repeating: 0, count: 80)
        var py = [Int](repeating: 0, count: 80)
        var pz = [Int](repeating: 0, count: 80)
        for i in 0..<80 {
            px[i] = ce.nextEffectRandom(1280) - 640
            py[i] = ce.nextEffectRandom(960) - 480
            pz[i] = ce.nextEffectRandom(300)
        }
        for f in 0..<(particleFrames?.count ?? 0) {
            for i in 0..<80 {
                pz[i] -= 20
                if pz[i] < 100 {
                    px[i] = ce.nextEffectRandom(1920) - 960
                    py[i] = ce.nextEffectRandom(1440) - 720
                    pz[i] += 300
                }
                let frame = 4 - min(4, (pz[i] - 100) / 50)
                let sx = ((px[i] * 100) / (pz[i] + 50)) + 320
                let sy = ((py[i] * 100) / (pz[i] + 50)) + 240
                if sx < 0 || sx > 640 || sy < 0 || sy > 480 { pz[i] = 0 }
                let o = i * 3
                particleFrames![f][o] = sx
                particleFrames![f][o + 1] = sy
                particleFrames![f][o + 2] = frame
            }
        }
    }

    private func prepareParticles(_ name: String, _ first: Int, _ clipCount: Int, _ frameCount: Int, _ particles: Int) {
        particleClips = (0..<clipCount).map { sprite.anims[name + String(first + $0)] }
        particleFrames = [[Int]](repeating: [Int](repeating: 0, count: particles * 3), count: frameCount)
        durationMs = particleDelayMs + (frameCount * SpellEffectSequence.particleTickMs)
    }

    private func add(_ name: String, _ x: Int, _ y: Int, _ delay: Int, _ duration: Int,
                     _ screen: Bool, _ motion: Motion, _ variant: Int) {
        guard let clip = sprite.anims[name] else { return }
        let dur = duration == 0 ? clip.totalDurationMs : duration
        layers.append(Layer(clip: clip, x: x, y: y, delayMs: delay, durationMs: dur, screen: screen, motion: motion, variant: variant))
        durationMs = max(durationMs, delay + dur)
    }

    /// Java `render(int[] fb, int w, int h, int camX, int camY, long t)`.
    public func render(_ fb: inout [UInt32], _ w: Int, _ h: Int, _ camX: Int, _ camY: Int, _ t: Int64) {
        if spriteOpt == nil || t < 0 || t >= Int64(durationMs) { return }
        let ti = Int(t)
        for layer in layers {
            let local = ti - layer.delayMs
            if !(local >= 0 && local < layer.durationMs) { continue }
            let bx = layer.x - (layer.screen ? 0 : camX)
            let by = layer.y - (layer.screen ? 0 : camY)
            var clip: ApdSprite.Animation? = layer.clip
            var dx = bx, dy = by
            switch layer.motion {
            case .snow:
                dx = SpellEffectSequence.floorMod((bx - 120) + (local / 2), 400) + 120
                dy = SpellEffectSequence.floorMod((by - 60) + (local / 4), 360) + 60
                clip = sprite.anims["SNOW" + String(min(2, local / 200) + 1)]
            case .rock:
                dy = SpellEffectSequence.floorMod(by + ((layer.variant * local) / 3), 480)
            case .eliciaDescent:
                dy = by + (local / 10)
            case .staticPos:
                break
            }
            if let c = clip {
                sprite.drawAnimAtTime(&fb, dstW: w, dstH: h, x: dx, y: dy, anim: c, timeMs: Int64(local),
                                      loop: true, flip: false, applyMove: true, alpha: 255)
            }
        }
        let pt = ti - particleDelayMs
        guard let frames = particleFrames, pt >= 0 else { return }
        let idx = pt / SpellEffectSequence.particleTickMs
        if idx >= frames.count { return }
        let f = frames[idx]
        var i = 0
        while i < f.count {
            if let c = particleClips[f[i + 2]] {
                sprite.drawAnimAtTime(&fb, dstW: w, dstH: h, x: f[i], y: f[i + 1], anim: c, timeMs: Int64(pt),
                                      loop: true, flip: false, applyMove: true, alpha: 255)
            }
            i += 3
        }
    }
}
