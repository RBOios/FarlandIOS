// Port of com.ftport.core.engine.EventVm (APK v1.0.57; ported from v1.0.51, then rebased: only op 62 changed)
//
// Differences from the Java source, all intentional:
//  * `GameEngine` is reached through the `EventVmHost` protocol (see EventVmHost.swift).
//  * `pc` was `int[1]` (an out-parameter cell for EventScript); it is a plain `Int` passed as `inout`.
//  * The `ft.traceOps` system-property tracing is dropped.
//  * Java `long` -> Int64, `float` -> Float, `(short)` casts -> `wrap16`, int overflow -> `wrap32`.
//
// jadx pitfalls found while porting (checked against the smali):
//  * `renderFt2OpeningCut`: `fMax = i2 / max(1, ticks - 1)` is a FLOAT division in the bytecode (div-float);
//    jadx lost the int->float casts and printed it like an int division.
//  * `loadVisualFrame`: `activeCgPanT = i / (size - 1)` is likewise a float division.
//  * opcode 19 really falls through into opcode 20 (reads the apd name, then spawns the prop).

import Foundation

public final class EventVm {
    // MARK: - nested types

    public final class DialogueBox {
        public var active = false
        public var isTop = false
        public var portrait: BmpImage? = nil
        public var speakerId = 0
        public var speakerName = ""
        public var lines: [String] = []

        public init() {}

        public func clear() {
            active = false
            speakerId = 0
            speakerName = ""
            portrait = nil
            lines.removeAll()
        }
    }

    // MARK: - state

    private var chapterContext = 0
    private unowned let engine: EventVmHost
    private var script: EventScript?
    private var waitingForBgmFade = false
    private var pc = 0
    private var returnPc = -1
    private var running = false
    /// FT2 units hidden by sub-op 15 (`hide`); a later script walk/run shows them again.
    private var hiddenBySubOp15 = Set<ObjectIdentifier>()
    private var waitUntilMs: Int64 = 0
    private var waitingForClick = false
    private var waitingForYesNo = false
    private var waitingForShop = false
    private var waitingForExpDist = false
    private var waitingUnitId = -1
    private var waitingForFade = false
    private var waitingForCamPan = false
    private var activeVisualFrames: [GameData.VisualSceneEntry]? = nil
    private var activeVisualIdx = 0
    private var nextVisualFrameMs: Int64 = 0
    private var activeVisualSceneId = -1
    /// Android v1.0.50: an OP 0x34 visual scene holds its final frame until the user confirms.
    private var waitingForVisualConfirm = false
    /// Android v1.0.50: a dialogue voice was played since the last WAV("") stop (see opcode 16).
    private var voicePlayedSinceStop = false
    private var ft2OpeningActive = false
    private var ft2OpCut = 0
    private var ft2OpTick = 0
    /// Android v1.0.53: FT2 Day 10 VSL(26) dedicated composer state.
    private var ft2Vsl26Active = false
    private var ft2Vsl26Tick = 0
    private var ft2OpCache: [String: BmpImage] = [:]
    private var timerAnchorMs: Int64 = 0
    public var vars = [Int](repeating: 0, count: 100)
    public var eqFlag = false
    public var ltFlag = false
    private var stageCompletePending = false
    private var lastEventApd: String? = nil
    private var lastUnitSpriteApd: String? = nil
    private var dynamicSpeakerName = ""
    private var activeBoxIsTop = true
    private var activeSpeakerId = 0
    public let topBox = DialogueBox()
    public let bottomBox = DialogueBox()
    public var activeCgBg: BmpImage? = nil
    public var activeCg: BmpImage? = nil
    public var activeCgName = ""
    public var activeCgPanT: Float = 0
    public var activeCgLayers: [SoftwareRenderer.CgLayer] = []
    public var yesNoPrompt = ""

    public init(_ engine: EventVmHost) {
        self.engine = engine
        topBox.isTop = true
        bottomBox.isTop = false
    }

    // MARK: - small numeric helpers (Java semantics)

    /// Java `(short) x`.
    private static func wrap16(_ x: Int) -> Int { Int(Int16(truncatingIfNeeded: x)) }
    /// Java int overflow wrap.
    private static func wrap32(_ x: Int) -> Int { Int(Int32(truncatingIfNeeded: x)) }
    /// Java `Math.round(float)` = floor(x + 0.5).
    private static func jround(_ x: Float) -> Int { Int((Double(x) + 0.5).rounded(.down)) }
    /// `v <= 0 ? 50.0f : Math.max(1.0f, 24.0f / v)` — the palette/fade speed idiom used all over the sub-ops.
    private static func tintSpeed(_ v: Int) -> Float { v <= 0 ? 50.0 : max(Float(1.0), Float(24.0) / Float(v)) }
    private static func fmt2(_ prefix: String, _ n: Int) -> String { prefix + String(format: "%02ld", n) }

    // MARK: - queries

    public func isRunning() -> Bool { running }
    public func isWaitingForClick() -> Bool { waitingForClick || waitingForVisualConfirm }
    public func isWaitingForVisualConfirm() -> Bool { waitingForVisualConfirm }
    public func isActiveBoxTop() -> Bool { activeBoxIsTop }
    public func isWaitingForYesNo() -> Bool { waitingForYesNo }

    // MARK: - lifecycle

    public func startScript(_ idIn: Int, _ label: String) {
        var id = idIn
        guard var loaded = EventScript.load(engine.getVfs(), id, engine.config.voiceMode) else {
            running = false
            return
        }
        var at = loaded.findLabel(label)
        if at < 0 && engine.isFt2() && id != 0,
           let base = EventScript.load(engine.getVfs(), 0, engine.config.voiceMode), base.hasLabel(label) {
            at = base.findLabel(label)
            loaded = base
        }
        if at < 0 {
            running = false
            return
        }
        script = loaded
        if !engine.isFt2() || !engine.getData().availableStages.contains(id) {
            id = engine.currentStage
        }
        chapterContext = id
        pc = at
        returnPc = -1
        running = true
        clearWaits()
        topBox.clear()
        bottomBox.clear()
        clearCgState()
        stageCompletePending = false
    }

    public func stop() {
        running = false
        voicePlayedSinceStop = false
        clearWaits()
        topBox.clear()
        bottomBox.clear()
        clearCgState()
    }

    func resetCampaign() {
        stop()
        script = nil
        chapterContext = 0
        pc = 0
        returnPc = -1
        for i in 0..<vars.count { vars[i] = 0 }
        eqFlag = false
        ltFlag = false
        stageCompletePending = false
        timerAnchorMs = 0
        lastEventApd = nil
        lastUnitSpriteApd = nil
        dynamicSpeakerName = ""
        activeBoxIsTop = true
        activeSpeakerId = 0
        yesNoPrompt = ""
    }

    private func clearCgState() {
        activeCgBg = nil
        activeCg = nil
        activeCgName = ""
        activeCgPanT = 0
        activeCgLayers.removeAll()
        ft2OpCache.removeAll()
    }

    private func clearWaits() {
        waitUntilMs = 0
        waitingForClick = false
        waitingForYesNo = false
        waitingForShop = false
        waitingForExpDist = false
        waitingUnitId = -1
        waitingForFade = false
        waitingForBgmFade = false
        waitingForCamPan = false
        activeVisualFrames = nil
        activeVisualIdx = 0
        nextVisualFrameMs = 0
        activeVisualSceneId = -1
        waitingForVisualConfirm = false
        ft2OpeningActive = false
        ft2OpCut = 0
        ft2OpTick = 0
        ft2Vsl26Active = false
        ft2Vsl26Tick = 0
    }

    // MARK: - callbacks from the engine / UI

    /// Opt-in diagnostics (app sets it). Receives one line per executed opcode / unit animation change / confirm.
    public static var traceSink: ((String) -> Void)?
    private var traceLast: [Int: String] = [:]

    private func traceUnits(_ now: Int64) {
        guard let sink = EventVm.traceSink else { return }
        for (i, u) in engine.units.enumerated() {
            guard let u = u, u.isActive() else { continue }
            let d = "\(u.activeAnimName)|st=\(u.animStartMs)|scripted=\(u.hasScriptedAnimation())|loop=\(u.animLoop)|pos=\(u.mapX),\(u.mapY)dir=\(u.dir)"
            if traceLast[i] != d {
                traceLast[i] = d
                sink("t=\(now) unit\(u.unitId) \(d)")
            }
        }
    }

    public func onUserConfirm() {
        if let sink = EventVm.traceSink { sink("confirm waitingForClick=\(waitingForClick)") }
        if ft2OpeningActive || ft2Vsl26Active || activeVisualFrames != nil {
            engine.stopVoice()
            finishActiveVisualScene()
        } else if waitingForClick {
            // Advancing a line (touch, key or pad) cuts the current voice at once; the next line's voice starts after this.
            engine.stopVoice()
            waitingForClick = false
            waitUntilMs = 0
        }
    }

    public func onYesNoAnswer(_ yes: Bool) {
        if waitingForYesNo {
            waitingForYesNo = false
            eqFlag = yes
        }
    }

    public func onShopClosed() { waitingForShop = false }
    public func isWaitingForExpDist() -> Bool { waitingForExpDist }
    public func onExpDistClosed() { waitingForExpDist = false }

    private func resolveUnit(_ id: Int) -> Unit? {
        if engine.isFt2() && id == 24, let d = engine.lastCombatDefender { return d }
        return engine.findUnitById(id)
    }

    private func endingTextWithStaff() -> String {
        var s = engine.getData().endingText
        if !engine.getData().staffText.isEmpty {
            s = (s.isEmpty ? "" : s + "\n\n") + engine.getData().staffText
        }
        return s
    }

    private func finishActiveVisualScene() {
        let id = activeVisualSceneId
        activeVisualFrames = nil
        activeVisualIdx = 0
        nextVisualFrameMs = 0
        activeVisualSceneId = -1
        waitingForVisualConfirm = false
        ft2OpeningActive = false
        ft2OpCut = 0
        ft2OpTick = 0
        ft2Vsl26Active = false
        ft2Vsl26Tick = 0
        clearCgState()
        if !engine.isFt2() && id == 0 && !engine.getData().openingText.isEmpty {
            engine.showStoryOverlay(engine.getData().openingText, "OPENING")
            return
        }
        if (!engine.isFt2() && id == 11) || (engine.isFt2() && id == 32) {
            engine.showStoryOverlay(endingTextWithStaff(), "ENDING")
        }
    }

    // MARK: - FT2 opening / visual scenes

    private func loadOpBmp(_ name: String) -> BmpImage? {
        let lower = name.lowercased()
        if let cached = ft2OpCache[lower] { return cached }
        guard let bytes = engine.getVfs().readDecompressed("bmp/" + lower + ".bmp") else { return nil }
        guard let img = BmpImage.decode(bytes) else { return nil }
        ft2OpCache[lower] = img
        return img
    }

    private func addOpLayer(_ name: String, _ dstX: Int, _ dstY: Int, _ srcXIn: Int, _ srcYIn: Int,
                            _ wIn: Int, _ hIn: Int, _ trans: Int) {
        guard let img = loadOpBmp(name) else { return }
        let fbW = SoftwareRenderer.fbW, fbH = SoftwareRenderer.fbH
        let imgW = img.width
        let clipW = wIn > 0 ? min(wIn, imgW) : min(fbW, imgW)
        let imgH = img.height
        let clipH = hIn > 0 ? min(hIn, imgH) : min(fbH, imgH)
        let srcX = max(0, min(imgW - clipW, srcXIn))
        let srcY = max(0, min(imgH - clipH, srcYIn))
        let availW = imgW - srcX
        let w = wIn > 0 ? min(wIn, availW) : min(fbW, availW)
        let availH = imgH - srcY
        let h = hIn > 0 ? min(hIn, availH) : min(fbH, availH)
        if w > 0 && h > 0 {
            activeCgLayers.append(SoftwareRenderer.CgLayer(img: img, dstX: dstX, dstY: dstY, srcX: srcX, srcY: srcY,
                                                           w: w, h: h, transIndex: trans))
        }
    }

    private static let ft2OpeningTicks = [14, 16, 18, 14, 18, 14, 18, 12, 18, 12, 20, 18, 12, 18, 14, 22, 24, 36]

    public static func getFt2OpeningCutTicks(_ cut: Int) -> Int {
        (cut >= 0 && cut < ft2OpeningTicks.count) ? ft2OpeningTicks[cut] : 0
    }

    public func renderFt2OpeningCut(_ cut: Int, _ tick: Int) {
        let W = SoftwareRenderer.fbW, H = SoftwareRenderer.fbH
        activeCgLayers.removeAll()
        activeCgBg = nil
        activeCg = nil
        let ticks = max(1, EventVm.getFt2OpeningCutTicks(cut))
        // float division (smali: div-float), see header note
        let fMax = max(Float(0), min(Float(1), Float(tick) / Float(max(1, ticks - 1))))
        switch cut {
        case 0:
            addOpLayer("VOP01", 176, 192, 0, 0, 288, 96, -1)
        case 1:
            addOpLayer("VOP02A", 0, 0, 0, 0, W, H, -1)
            addOpLayer("VOP02B", 0, 96, 0, 0, W, 384, 249)
            addOpLayer("VOP02C", 0, 208, 0, 0, W, 272, 249)
            addOpLayer(EventVm.fmt2("VOP02D", (tick / 2) % 8), 336, 96, 0, 0, 144, 272, 249)
        case 2:
            addOpLayer("VOP03A", 0, 0, 0, 0, W, H, -1)
            addOpLayer(EventVm.fmt2("VOP03B", min(11, (tick * 12) / ticks)), 0, 0, 0, 0, 568, 368, 253)
            if tick >= 12 {
                addOpLayer(EventVm.fmt2("VOP03C", min(4, (tick - 12) / 2)), 360, 0, 0, 0, 40, 56, -1)
            }
        case 3:
            addOpLayer(tick < ticks / 2 ? "VOP04A" : "VOP04B", 0, 0, 0, 0, W, H, -1)
        case 4:
            let f = Float(1.0) - fMax
            addOpLayer("VOP05A", 0, 0, EventVm.jround(Float(1160.0) * f), EventVm.jround(f * Float(400.0)), W, H, -1)
            let k = min(17, tick)
            let xs = [160, 200, 232, 172, 104, 64, 40]
            let ys = [386, 312, 160, 64, 24, 16, 16]
            addOpLayer(EventVm.fmt2("VOP05B", k), k < 7 ? xs[k] : 16, k < 7 ? ys[k] : 0, 0, 0, 0, 0, 249)
        case 5:
            if tick == 0 { engine.playWav("op_event1", false) }
            addOpLayer("VOP06A", 0, 0, 0, 0, W, H, -1)
            addOpLayer("VOP06B", 64, 0, 0, 0, 320, 176, 249)
        case 6:
            addOpLayer("VOP07A", 0, 0, 0, 0, W, H, -1)
            if tick >= 4 { addOpLayer("VOP07Z", 0, 0, 0, 0, 320, H, 10) }
        case 7:
            addOpLayer("VOP08A", 0, 0, 0, 0, W, H, -1)
        case 8:
            addOpLayer("VOP09A", 0, 0, 0, 0, W, H, -1)
            if tick >= 4 { addOpLayer("VOP09Z", 0, 0, 0, 0, W, 240, 10) }
        case 9:
            if tick == 0 { engine.playWav("op_event2", false) }
            addOpLayer("VOP10A", 0, 0, 0, 0, W, H, -1)
        case 10:
            addOpLayer("VOP11A", 0, 0, 0, 0, W, 224, -1)
            let t = tick / 2
            addOpLayer(EventVm.fmt2("VOP11B", t % 6), 0, 224, 0, 0, W, 208, -1)
            addOpLayer("VOP11C", 0, 432, 0, 0, W, 48, -1)
            addOpLayer(EventVm.fmt2("VOP11D", min(9, t)), 208, 240, 0, 0, 336, 240, 249)
        case 11:
            addOpLayer("VOP12A", 0, 0, 0, 0, W, H, -1)
            if tick >= 4 { addOpLayer("VOP12Z", 0, 0, 0, 0, 320, H, 10) }
        case 12:
            if tick == 0 { engine.playWav("op_event3", false) }
            addOpLayer("VOP13A", 0, 0, 0, 0, W, H, -1)
        case 13:
            addOpLayer("VOP14A", 0, 0, 0, 0, W, H, -1)
            if tick >= 4 { addOpLayer("VOP14Z", 320, 0, 0, 0, 320, H, 10) }
        case 14:
            addOpLayer("VOP15B", 0, 276, 0, 0, W, 204, -1)
            addOpLayer("VOP15A", 0, 0, 0, 0, W, H, 249)
        case 15:
            let half = ticks / 2
            if tick < half {
                addOpLayer("VOP16A", 0, 0, 0, 0, W, H, -1)
                if tick >= 3 { addOpLayer("VOP16Z00", 0, 0, 0, 0, 320, H, 10) }
            } else {
                addOpLayer("VOP16B", 0, 0, 0, 0, W, H, -1)
                if tick >= half + 3 { addOpLayer("VOP16Z01", 320, 0, 0, 0, 320, H, 10) }
            }
        case 16:
            let f2 = Float(1.0) - fMax
            let r1 = EventVm.jround(Float(640.0) * f2)
            let r2 = EventVm.jround(f2 * Float(968.0))
            let r3 = EventVm.jround(Float(464.0) - (min(Float(1.0), fMax * Float(1.5)) * Float(500.0)))
            addOpLayer("VOP17A", 0, 0, r1, 0, W, 272, -1)
            addOpLayer("VOP17B", 0, 0, r2, 0, W, H, 249)
            addOpLayer("VOP17C", 0, 0, r3, 0, W, H, 249)
        case 17:
            if tick < 10 {
                addOpLayer("VOP18A", 0, 0, 0, 0, W, H, -1)
                let k = min(6, (tick * 7) / 10)
                addOpLayer(EventVm.fmt2("VOP18B", k), 88, 0, 0, 0, 146, 183, -1)
                addOpLayer(EventVm.fmt2("VOP18C", k), 160, 0, 0, 0, 0, 0, 249)
            } else if tick < 20 {
                if tick == 10 { engine.playWav("rocket1", false) }
                let srcY = EventVm.jround((Float(1.0) - (Float(tick - 10) / Float(9.0))) * Float(1440.0))
                addOpLayer("VOP18D", 0, 0, 0, srcY, W, H, -1)
            } else {
                if tick == 20 { engine.playWav("burst", false) }
                addOpLayer("VOP18F", 0, 0, 0, 0, W, H, -1)
                let k = min(11, tick - 20)
                let xs = [224, 216, 192, 160, 48, 32, 0, 0, 0, 0, 0, 0]
                let ys = [8, 8, 16, 0, 0, 0, 64, 80, 32, 72, 96, 208]
                addOpLayer(EventVm.fmt2("VOP18G", k), xs[k], ys[k], 0, 0, 0, 0, 253)
                if tick >= 24 { addOpLayer("VOP18Z", 0, 0, 0, 0, 320, H, 10) }
            }
        default:
            break
        }
    }

    /// Android v1.0.53: exact FT2 Day 10 VSL(26) composer (FT2.EXE 0x417f90..0x41823e): Karin casts
    /// Flame Burst at John. Slices 80x112 hand poses (V06C/V06D/V06E at 144,224) and 144x176
    /// explosion frames (V01B 7x2 at 336,48) with chroma-key 249, playing burst.wav at detonation.
    public func renderFt2Vsl26Tick(_ tick: Int) {
        activeCgLayers.removeAll()
        activeCgBg = nil
        activeCg = nil
        addOpLayer("V01A", 0, 0, 0, 0, 640, 480, -1)
        if tick < 8 {
            addOpLayer("V06C", 144, 224, (tick % 3) * 80, 0, 80, 112, 249)
        } else {
            if tick == 8 { engine.playWav("burst", false) }
            let expIdx = tick - 8
            if expIdx < 14 {
                addOpLayer("V01B", 336, 48, (expIdx % 7) * 144, (expIdx / 7) * 176, 144, 176, 249)
            }
            if expIdx < 4 {
                addOpLayer("V06D", 144, 224, 0, 0, 80, 112, 249)
            } else {
                addOpLayer("V06E", 144, 224, min(2, (expIdx - 4) / 2) * 80, 0, 80, 112, 249)
            }
        }
    }

    /// Java `String.matches("V\\d\\dA")` (ASCII digits).
    private static func matchesVddA(_ s: String) -> Bool {
        let u = Array(s.utf8)
        return u.count == 4 && u[0] == 0x56 && (0x30...0x39).contains(u[1]) && (0x30...0x39).contains(u[2]) && u[3] == 0x41
    }

    private static func isBaseBgLayerName(_ name: String, _ w: Int, _ h: Int, _ sub: Int) -> Bool {
        let u = name.uppercased()
        if u.hasSuffix("_BG") || u.hasSuffix("_B1") || u.hasSuffix("_B2") || u.hasPrefix("V_OP") { return true }
        if w >= 640 && h >= 480 { return true }
        if sub != 0 || w < 400 || h < 280 {
            return (matchesVddA(u) || u == "V08B" || u == "VOP02A") && w >= 400 && h >= 280
        }
        return true
    }

    public func loadVisualFrame(_ index: Int) {
        guard let frames = activeVisualFrames, index >= 0, index < frames.count else { return }
        let entry = frames[index]
        if let bytes = engine.getVfs().readDecompressed("bmp/" + entry.bmpName.lowercased() + ".bmp"),
           let img = BmpImage.decode(bytes) {
            if EventVm.isBaseBgLayerName(entry.bmpName, img.width, img.height, entry.subIdx) {
                activeCgBg = img
                activeCg = nil
                activeCgName = ""
            } else {
                if activeCgBg == nil { activeCgBg = img }
                activeCg = img
                activeCgName = entry.bmpName
            }
        }
        // float division (smali: div-float), see header note
        activeCgPanT = frames.count <= 1 ? 0 : Float(index) / Float(frames.count - 1)
    }

    // MARK: - update loop

    public func update(_ now: Int64) {
        if running { traceUnits(now) }
        if !running || script == nil || waitingForYesNo || waitingForShop || waitingForExpDist { return }

        if ft2OpeningActive {
            if now >= nextVisualFrameMs {
                ft2OpTick += 1
                if ft2OpTick >= EventVm.getFt2OpeningCutTicks(ft2OpCut) {
                    ft2OpCut += 1
                    ft2OpTick = 0
                    if ft2OpCut > 17 {
                        finishActiveVisualScene()
                        return
                    }
                }
                renderFt2OpeningCut(ft2OpCut, ft2OpTick)
                nextVisualFrameMs = now + Int64(max(35, 110 / max(1, engine.getEffectiveSpeed())))
            }
            return
        }
        if ft2Vsl26Active {
            if now >= nextVisualFrameMs {
                ft2Vsl26Tick += 1
                if ft2Vsl26Tick >= 26 {
                    finishActiveVisualScene()
                    return
                }
                renderFt2Vsl26Tick(ft2Vsl26Tick)
                let baseStep = ft2Vsl26Tick < 8 ? 140 : 95
                nextVisualFrameMs = now + Int64(max(35, baseStep / max(1, engine.getEffectiveSpeed())))
            }
            return
        }
        if let frames = activeVisualFrames {
            if !waitingForVisualConfirm && now >= nextVisualFrameMs {
                if activeVisualIdx + 1 >= frames.count {
                    // Android v1.0.50: hold the final visual frame (e.g. FT2 day-2 VSL(29) sunset
                    // view) until the user taps or presses confirm/cancel; no auto-finish.
                    waitingForVisualConfirm = true
                } else {
                    activeVisualIdx += 1
                    loadVisualFrame(activeVisualIdx)
                    nextVisualFrameMs = now + Int64(max(40, 160 / max(1, engine.getEffectiveSpeed())))
                }
            }
            return
        }
        if waitingForClick {
            if topBox.active || bottomBox.active || waitUntilMs == 0 || now < waitUntilMs { return }
            waitingForClick = false
            waitUntilMs = 0
        }
        if waitUntilMs > 0 {
            if now >= waitUntilMs { waitUntilMs = 0 } else { return }
        }
        if waitingForFade {
            if !engine.isFading() {
                engine.finishFadeImmediately()
                waitingForFade = false
            } else {
                return
            }
        }
        if waitingForBgmFade {
            if engine.isBgmFading() { return } else { waitingForBgmFade = false }
        }
        if waitingForCamPan {
            if !engine.isCamPanning() {
                engine.finishCamPanImmediately()
                waitingForCamPan = false
            } else {
                return
            }
        }
        if waitingUnitId >= 0 {
            if !isUnitAnimationBusy(engine.findUnitById(waitingUnitId), now) {
                waitingUnitId = -1
            } else {
                return
            }
        }

        var budget = 0
        while running {
            if budget >= 256 { return }
            budget += 1
            // `script` can be replaced by opcode 60 (nested startScript), so re-read it every iteration like Java does.
            guard let sc = script else { return }
            if pc >= sc.code.count {
                finishEvent()
                return
            }
            let b = sc.code[pc]
            pc += 1
            if b == 255 {
                if pc >= sc.code.count {
                    finishEvent()
                    return
                }
                let op = Int(sc.code[pc])
                pc += 1
                if let sink = EventVm.traceSink { sink("t=\(now) pc=\(pc - 2) op=\(op)") }
                if executeOpcode(op, now) || waitingForClick || waitingForYesNo || waitingForShop || waitingForExpDist
                    || waitingUnitId >= 0 || waitingForFade || waitingForCamPan || waitingForBgmFade || waitUntilMs > 0 {
                    return
                }
            }
        }
    }

    // MARK: - opcodes

    /// Returns true when the update loop must stop (Java: "yield").
    private func executeOpcode(_ op: Int, _ now: Int64) -> Bool {
        guard let script = self.script else { return false }
        let ft2 = engine.isFt2()
        switch op {
        case 0:
            let sub = script.readVarInt(&pc)
            return ft2 ? executeSubOpFt2(sub, now) : executeSubOpFt1(sub, now)
        case 1:
            let v = script.readVarInt(&pc)
            if v > 0 {
                waitUntilMs = Int64(max(16, v / max(1, engine.getEffectiveSpeed()))) + now
            }
            return v > 0
        case 2:
            let v = script.readVarInt(&pc)
            engine.ft1EventPaletteDimmed = false
            engine.ft2BlackoutMode = 0   // Android v1.0.53: fade-in also clears SUB 24/30 blackout
            // Android v1.0.36: SUB 7 can leave the FT2 map palette at 60%; the following black
            // fade + OP 0x02 fade-in restored only fadeAlpha, so Elizabeth's guild scene stayed
            // dark. Restore the palette tint as part of fade-in.
            if engine.ft2MapPaletteDimmed {
                engine.ft2MapPaletteDimmed = false
                engine.resetPaletteTint(50.0)
            }
            engine.startFade(false, v > 0 ? v : 10)
            return false
        case 3:
            let v = script.readVarInt(&pc)
            engine.startFade(true, v > 0 ? v : 10)
            return false
        case 4, 5:
            let top = op == 4
            let speaker = script.readVarInt(&pc)
            activeBoxIsTop = top
            activeSpeakerId = speaker
            let box = top ? topBox : bottomBox
            box.clear()
            if speaker == 0 { return false }
            let face = pc < script.code.count ? Int(script.code[pc]) : 0
            pc = min(script.code.count, pc + 2)
            box.active = true
            box.speakerId = speaker
            box.speakerName = resolveSpeakerName(speaker)
            if face >= 97 && face <= 122 {
                let path = String(format: "bmp/face%02ld", speaker) + String(Character(UnicodeScalar(UInt8(face)))) + ".bmp"
                if let bytes = engine.getVfs().readDecompressed(path), let img = BmpImage.decode(bytes) {
                    box.portrait = img.cropPortrait()
                } else {
                    box.portrait = engine.getFaceCached(speaker)
                }
            }
            return false
        case 6:
            let text = EventVm.stripDialogueTags(script.readCString(&pc))
            let box = activeBoxIsTop ? topBox : bottomBox
            if !box.active {
                box.active = true
                box.speakerName = resolveSpeakerName(activeSpeakerId)
            }
            if !text.isEmpty { box.lines.append(text) }
            return false
        case 7:
            let id = script.readVarInt(&pc)
            let c: Character = pc < script.code.count ? Character(UnicodeScalar(script.code[pc])) : "a"
            pc = min(script.code.count, pc + 2)
            if let u = resolveUnit(id), c >= "a" && c <= "z" {
                u.spriteSuffix = c
                u.customApdName = nil
                if ft2 { lastUnitSpriteApd = u.getSpriteAssetName() } else { lastEventApd = u.getSpriteAssetName() }
            }
            return false
        case 8:
            let id = script.readVarInt(&pc)
            var clip = script.readAsciiString(&pc)
            let flag = script.readVarInt(&pc)
            if let u = resolveUnit(id) {
                var star = false
                if clip.hasPrefix("*") {
                    clip = String(clip.dropFirst())
                    star = true
                }
                if !preservePoseForMissingClip(u, clip) {
                    let hasFlag = flag != 0
                    var loop = hasFlag
                    if ft2 && hasFlag, let sprite = engine.getSpriteForUnit(u), sprite.anims[clip.uppercased() + "#"] != nil {
                        clip += "#"
                        loop = false
                    }
                    // Android v1.0.49: both FT.EXE (0x418e7c) and FT2.EXE (0x401c16 -> 0x409e70) apply
                    // APD M<x>,<y> displacement (FT2 Radish F.TOUCH_DOWN/B.TAKE_OFF, Alice F.RIFT).
                    u.startScriptedAnimation(clip, star, now, loop, true)
                }
                u.awaitingPropAnimation = false
                u.visible = true
            }
            return false
        case 9:
            if !engine.isFading() { return false }
            waitingForFade = true
            return true
        case 10:
            engine.loadMap(script.readVarInt(&pc))
            return false
        case 11:
            engine.loadStageUnits(script.readVarInt(&pc))
            return false
        case 12:
            let x = script.readVarInt(&pc)
            let y = script.readVarInt(&pc)
            engine.centerCameraOnTile(x, y)
            return false
        case 13:
            if let u = resolveUnit(script.readVarInt(&pc)) { engine.centerCameraOnTile(u.mapX, u.mapY) }
            return false
        case 14:
            let v = script.readVarInt(&pc)
            if v >= 240 || v < 0 { engine.stopBgm() } else { engine.playBgm(v) }
            return false
        case 15:
            let a = script.readVarInt(&pc)
            let b = script.readVarInt(&pc)
            engine.fadeBgm(now, a, b)
            return false
        case 16:
            var name = script.readAsciiString(&pc)
            var loop = true
            if name.hasPrefix("*") { name = String(name.dropFirst()) } else { loop = false }
            if name.isEmpty {
                // Android v1.0.50/53: VOICE*.DAT emits WAV("") right after each voiced line to stop
                // that voice, then a second WAV("") at scene exit to stop looping ambience (*church).
                // Stopping only the voice when one played AFTER any loop SFX keeps *church alive
                // through dialogue while *drumroll (played after voices in EVENT09) stops cleanly.
                if voicePlayedSinceStop {
                    voicePlayedSinceStop = false
                    engine.stopVoice()
                } else {
                    engine.stopLoopSfx()
                    engine.stopVoice()
                }
            } else {
                let low = name.lowercased()
                let isVoice = !loop && (low.contains("\\") || low.contains("/")
                    || low.contains("stage") || low.contains("voice"))
                if loop { voicePlayedSinceStop = false }
                else if isVoice { voicePlayedSinceStop = true }
                engine.playWav(name, loop)
            }
            return false
        case 17:
            let id = script.readVarInt(&pc)
            if !isUnitAnimationBusy(engine.findUnitById(id), now) { return false }
            waitingUnitId = id
            return true
        case 18:
            let a = script.readVarInt(&pc), b = script.readVarInt(&pc), c = script.readVarInt(&pc)
            let d = script.readVarInt(&pc), e = script.readVarInt(&pc)
            engine.startEventCameraScroll(a, b, c, d, e, now)
            return false
        case 19, 20:
            // Opcode 19 sets the apd name and then FALLS THROUGH into 20 (verified in smali).
            if op == 19 { lastEventApd = script.readAsciiString(&pc) }
            let id = script.readVarInt(&pc)
            let x = script.readVarInt(&pc)
            let y = script.readVarInt(&pc)
            engine.spawnEventProp(id, lastEventApd, x, y)
            // Android v1.0.34: FT2.EXE 0x402bc8 builds every spawned cutscene unit with team 1 (TEAM_NPC_ALLY),
            // which subop 1 later deletes at scene transitions. Applying this to BOTH reused and newly spawned
            // props ensures actors like EVENT03's lost child AND the innkeeper (15:마스터, npc_02) leave cleanly.
            if engine.isFt2(), let spawned = engine.findUnitById(id),
               spawned.slotIndex >= 10, spawned.team != Unit.TEAM_PLAYER {
                spawned.team = Unit.TEAM_NPC_ALLY
            }
            return false
        case 21:
            engine.removeUnitById(script.readVarInt(&pc))
            return false
        case 22:
            let item = script.readVarInt(&pc)
            let n = max(1, script.readVarInt(&pc))
            _ = engine.giveItemToParty(item, n)
            return false
        case 23:
            let item = script.readVarInt(&pc)
            let n = max(1, script.readVarInt(&pc))
            _ = engine.consumePartyItem(item, n)
            return false
        case 24:
            let v = script.readVarInt(&pc)
            waitingForClick = true
            waitUntilMs = v > 0 ? Int64(v) + now : 0
            return true
        case 25:
            let id = script.readVarInt(&pc)
            let anim = script.readAsciiString(&pc)                    // Java asciiString3: animation name (may be empty)
            let path = script.readAsciiString(&pc).lowercased()       // Java lowerCase: s/n/e/w step string
            if let u = resolveUnit(id), !path.isEmpty {
                if !ft2 {
                    u.visible = true
                } else if !u.visible, hiddenBySubOp15.remove(ObjectIdentifier(u)) != nil {
                    // FT2 EVENT02 depot scene: Al is hidden (sub-op 15) while Karin talks, then `walk`/`run` brings him back in.
                    // Without this he walks invisibly and "never appears".
                    u.visible = true
                }
                engine.startScriptWalk(u, anim, path, now)
            }
            return false
        case 26:
            if let u = resolveUnit(script.readVarInt(&pc)) { u.visible = true }
            return false
        case 27:
            waitingForBgmFade = engine.isBgmFading()
            return waitingForBgmFade
        case 28:
            let id = script.readVarInt(&pc)
            let x = script.readVarInt(&pc)
            let y = script.readVarInt(&pc)
            if let u = resolveUnit(id) {
                u.mapX = x
                u.mapY = y
                u.scriptedScreenPosition = nil
                u.isWalking = false
                u.walkQueue.removeAll()
                if !u.awaitingPropAnimation { u.visible = true }
                hiddenBySubOp15.remove(ObjectIdentifier(u))
            }
            return false
        case 29:
            restoreChapterContext()
            engine.stopLoopSfx()
            engine.ft2BlackoutMode = 0
            topBox.clear()
            bottomBox.clear()
            clearCgState()
            engine.onEventStartBattle()
            return false
        case 30:
            stageCompletePending = true
            engine.stopLoopSfx()
            engine.ft2BlackoutMode = 0
            engine.clearNonPartyUnits()
            for i in 0..<vars.count { vars[i] = 0 }
            return false
        case 31:
            let id = script.readVarInt(&pc)
            if ft2 && id == 0 { return false }
            let d = script.readVarInt(&pc)
            if let u = resolveUnit(id), d >= 0 {
                // Android v1.0.49: both FT.EXE (0x419bf7) and FT2.EXE (0x4023ce -> 0x41ccb0) reload &
                // show the standing sprite, keeping the current facing when dir == 4 (FT2 Karin stayed
                // hidden after the warehouse flashback rescue).
                u.visible = true
                u.animStartMs = now
                if d != 4 { u.dir = d & 3 }
                u.activeAnimName = "STAND"
                u.animLoop = true
            }
            return false
        case 32:
            let at = script.findLabel(script.readCString(&pc))
            if at >= 0 {
                pc = at
                return false
            }
            finishEvent()
            return true
        case 33:
            let id = script.readVarInt(&pc)
            var existing = engine.findUnitById(id)
            if ft2 {
                if existing == nil, let apd = lastUnitSpriteApd {
                    engine.spawnEventProp(id, apd, 0, 0)
                    engine.findUnitById(id)?.awaitingPropAnimation = true
                }
                return false
            }
            if existing == nil, let apd = lastEventApd {
                engine.spawnEventProp(id, apd, 0, 0)
                existing = engine.findUnitById(id)
            }
            if let u = existing, let apd = lastEventApd { u.customApdName = apd }
            return false
        case 34:
            if !engine.isCamPanning() { return false }
            waitingForCamPan = true
            return true
        case 35:
            engine.refreshAllUnitsForTurn()
            // Android v1.0.6: clear temporary cutscene sprite overrides (FT2 Al's CHAR_01C.APD blanket) before the guild scene.
            for i in 0..<10 {
                if let h = engine.units[i], h.isActive() {
                    h.spriteSuffix = "a"
                    h.customApdName = nil
                }
            }
            if ft2 {
                // Android v1.0.49 (FT2.EXE 0x402411..0x402452): clear every temporary cutscene
                // effect/prop sprite in slots 10..<50 regardless of team (HITMARK.APD uid=100 looped
                // forever in the guild); effect props are removed outright.
                for i in 10..<min(50, engine.units.count) {
                    guard let u = engine.units[i], let apd = u.customApdName else { continue }
                    u.visible = false
                    u.activeAnimName = ""
                    u.animLoop = false
                    u.forceEventShadow = false
                    let low = apd.lowercased()
                    if low == "hitmark" || low == "dumaseff" || low == "trap" {
                        let fresh = Unit()
                        fresh.slotIndex = i
                        engine.units[i] = fresh
                    }
                }
            }
            return false
        case 36:
            finishEvent()
            return true
        case 37:
            let a = script.readVarInt(&pc)
            let b = script.readVarInt(&pc)
            if let ua = resolveUnit(a), let ub = resolveUnit(b) {
                ub.dir = Pathfinder.calcDirection(ub.mapX, ub.mapY, ua.mapX, ua.mapY)
            }
            return false
        case 38:
            let id = script.readVarInt(&pc)
            let x = script.readVarInt(&pc)
            let y = script.readVarInt(&pc)
            guard let u = resolveUnit(id) else { return false }
            if ft2 {
                u.renderOffX = Float(x)
                u.renderOffY = Float(y)
            } else {
                u.scriptedScreenPosition = [x, y]
            }
            return false
        case 39, 40:
            let want = script.readVarInt(&pc)
            let label = script.readCString(&pc)
            if (op == 39 ? eqFlag : ltFlag) == (want != 0) {
                let at = script.findLabel(label)
                if at >= 0 { pc = at }
            }
            return false
        case 41:
            let idx = ft2 ? script.readVarInt(&pc) : EventVm.varIndex(script.readAsciiString(&pc))
            var value = script.readVarInt(&pc)
            if idx >= 0 && idx < vars.count {
                if ft2 { value = EventVm.wrap16(value) }
                vars[idx] = value
            }
            return false
        case 42:
            let idx = ft2 ? script.readVarInt(&pc) : EventVm.varIndex(script.readAsciiString(&pc))
            let delta = script.readVarInt(&pc)
            if idx >= 0 && idx < vars.count {
                var r = EventVm.wrap32(vars[idx] + delta)
                if ft2 { r = EventVm.wrap16(r) }
                vars[idx] = r
            }
            return false
        case 43:
            let idx = ft2 ? script.readVarInt(&pc) : EventVm.varIndex(script.readAsciiString(&pc))
            let delta = script.readVarInt(&pc)
            if idx >= 0 && idx < vars.count {
                var r = EventVm.wrap32(vars[idx] - delta)
                if ft2 { r = EventVm.wrap16(r) }
                vars[idx] = r
            }
            return false
        case 44:
            let idx = ft2 ? script.readVarInt(&pc) : EventVm.varIndex(script.readAsciiString(&pc))
            let rhs = script.readVarInt(&pc)
            let lhs = (idx < 0 || idx >= vars.count) ? 0 : vars[idx]
            eqFlag = lhs == rhs
            ltFlag = lhs < rhs
            return false
        case 45:
            for i in 0..<vars.count { vars[i] = 0 }
            return false
        case 46:
            let label = script.readCString(&pc)
            returnPc = pc
            let at = script.findLabel(label)
            if at >= 0 { pc = at }
            return false
        case 47:
            if returnPc >= 0 {
                pc = returnPc
                returnPc = -1
            }
            return false
        case 48:
            engine.refreshAllUnitsForTurn()
            return false
        case 49:
            var list: [Int] = []
            while pc < script.code.count {
                let v = script.readVarInt(&pc)
                if v > 0 { list.append(v) } else { break }
            }
            waitingForShop = true
            engine.openShopFromEvent(list)
            return true
        case 50:
            let name = script.readAsciiString(&pc)
            let fade = script.readVarInt(&pc)
            if let bytes = engine.getVfs().readDecompressed("bmp/" + name + ".bmp") {
                activeCgLayers.removeAll()
                activeCgBg = BmpImage.decode(bytes)
                activeCg = nil
                activeCgName = ""
                activeCgPanT = 0
            }
            if fade > 0 { engine.startFade(false, fade) } else { engine.resetVisualEffectsImmediate() }
            return false
        case 51:
            clearCgState()
            return false
        case 52:
            let scene = script.readVarInt(&pc)
            activeVisualSceneId = scene
            if ft2 && scene == 0 && engine.getVfs().exists("bmp/vop02a.bmp") {
                engine.stopBgm()
                engine.playBgm(0)
                engine.resetVisualEffectsImmediate()
                engine.startFade(false, 14)
                ft2OpeningActive = true
                ft2OpCut = 0
                ft2OpTick = 0
                renderFt2OpeningCut(0, 0)
                nextVisualFrameMs = Int64(max(35, 110 / max(1, engine.getEffectiveSpeed()))) + now
                return true
            }
            // Android v1.0.53: dedicated FT2 Day 10 VSL(26) — Karin Flame Burst on John
            // (V01A + V06C/D/E hand poses + V01B explosion + burst.wav).
            if ft2 && scene == 26
                && engine.getVfs().exists("bmp/v01a.bmp") && engine.getVfs().exists("bmp/v06c.bmp") {
                engine.resetVisualEffectsImmediate()
                ft2Vsl26Active = true
                ft2Vsl26Tick = 0
                renderFt2Vsl26Tick(0)
                nextVisualFrameMs = Int64(max(40, 140 / max(1, engine.getEffectiveSpeed()))) + now
                return true
            }
            var frames: [GameData.VisualSceneEntry] = []
            for e in engine.getData().getVisualSceneEntries(scene)
            where engine.getVfs().exists("bmp/" + e.bmpName.lowercased() + ".bmp") {
                frames.append(e)
            }
            if !frames.isEmpty {
                engine.resetVisualEffectsImmediate()
                engine.startFade(false, 14)
                activeVisualFrames = frames
                activeVisualIdx = 0
                loadVisualFrame(0)
                nextVisualFrameMs = Int64(max(60, SaveData.FT2_EXTRA_SIZE / max(1, engine.getEffectiveSpeed()))) + now
                return true
            }
            finishActiveVisualScene()
            if ft2 || scene != 11 { return ft2 && scene == 32 }
            return true
        case 53:
            engine.restPartyBetweenStages()
            return false
        case 54:
            restoreChapterContext()
            engine.stopLoopSfx()
            engine.ft2BlackoutMode = 0
            running = false
            clearWaits()
            topBox.clear()
            bottomBox.clear()
            clearCgState()
            engine.enterTownMode()
            return true
        case 55, 56, 57:
            let idx = script.readVarInt(&pc)
            let bitIdx = script.readVarInt(&pc)
            if idx >= 0 && idx < vars.count {
                let bit = Int32(1) &<< Int32(bitIdx & 31)
                let cur = Int32(truncatingIfNeeded: vars[idx])
                let r: Int32
                switch op {
                case 55: r = bit | cur
                case 56: r = ~bit & cur
                default: r = bit ^ cur
                }
                vars[idx] = EventVm.wrap16(Int(r))
            }
            return false
        case 58:
            let idx = script.readVarInt(&pc)
            if idx >= 0 && idx < vars.count {
                // Java short-circuits: the bit index is only read when `idx` is valid.
                let bitIdx = script.readVarInt(&pc)
                let bit = Int32(1) &<< Int32(bitIdx & 31)
                eqFlag = (Int32(truncatingIfNeeded: vars[idx]) & bit) != 0
            } else {
                eqFlag = false
            }
            return false
        case 59:
            let title = script.readCString(&pc)
            let show = script.readVarInt(&pc)
            engine.episodeTitle = title
            if show != 0 { engine.showBanner(title, 2200) }
            return false
        case 60:
            let id = script.readVarInt(&pc)
            let label = script.readCString(&pc)
            let saved = chapterContext
            startScript(id, label)
            if id == 0 && chapterContext == 0 { chapterContext = saved }
            return false
        case 61:
            dynamicSpeakerName = script.readCString(&pc)
            return false
        case 62:
            let s = script.readCString(&pc)
            engine.clearObjective = s
            engine.savedEventLabel = s
            // new in APK v1.0.57: FT2 announces the objective
            if ft2 && !s.isEmpty { engine.showBanner(s, 2500) }
            return false
        case 63:
            let id = script.readVarInt(&pc)
            if !isUnitAnimationBusy(engine.findUnitById(id), now) { return false }
            waitingUnitId = id
            return true
        case 255:
            finishEvent()
            return true
        default:
            return false
        }
    }

    private func isUnitAnimationBusy(_ unit: Unit?, _ now: Int64) -> Bool {
        guard let unit = unit else { return false }
        if unit.isWalking || now < unit.eventSweatEndMs { return true }
        if unit.animLoop || unit.activeAnimName.isEmpty { return false }
        let anim = engine.getSpriteForUnit(unit)?.findAnim(unit.activeAnimName, unit.dir)
        var elapsed = now - unit.animStartMs
        if unit.hasScriptedAnimation() { elapsed *= Int64(engine.getEffectiveSpeed()) }
        if let a = anim { return elapsed < Int64(a.totalDurationMs) }
        return false
    }

    private func preservePoseForMissingClip(_ unit: Unit, _ clip: String) -> Bool {
        let asset = unit.getSpriteAssetName()
        let assetLower = asset.lowercased()
        let up = clip.uppercased()
        let special: Bool
        if engine.isFt2() {
            special = (up == "F.JUMP2" && assetLower == "char_69a")
                || (up == "F.SIT.RR" && assetLower == "char_01a")
                || (up == "F.EVENT1" && assetLower == "char_00g")
        } else {
            special = (up == "F.SET" && assetLower == "char_16a")
                || (up == "B.COMPLETE" && assetLower == "char_64a")
        }
        if !special { return false }
        let sprite = engine.getSpriteCached(asset)
        return sprite == nil || sprite!.anims[up] == nil
    }

    // MARK: - sub-opcodes (opcode 0)

    private func executeSubOpFt1(_ sub: Int, _ now: Int64) -> Bool {
        guard let script = self.script else { return false }
        let ts = EventVm.tintSpeed
        switch sub {
        case 1:
            for i in 10..<50 {
                if let u = engine.units[i], u.isActive(), u.unitId >= 100 { u.unitId = 10 }
            }
            return false
        case 2, 18, 19:
            _ = script.readVarInt(&pc)
            return false
        case 3:
            let id = script.readVarInt(&pc)
            let v = script.readVarInt(&pc)
            if let u = resolveUnit(id) {
                u.canMove = v == 0
                u.canAct = v == 0
            }
            return false
        case 4:
            engine.startFt1EventPalette(now)
            engine.playWav("magic04", false)
            return false
        case 5:
            let id = script.readVarInt(&pc)
            let v = script.readVarInt(&pc)
            if let u = resolveUnit(id) {
                u.visible = v != 0
                if v != 0 && u.status == 9 { u.status = 0 }
            }
            return false
        case 6:
            for i in 10..<50 {
                if let u = engine.units[i], u.isActive(), (u.unitId == 10 || u.unitId > 30) && u.status != 1 {
                    let fresh = Unit()
                    fresh.slotIndex = i
                    engine.units[i] = fresh
                }
            }
            return false
        case 7:
            for i in 0..<10 {
                if let u = engine.units[i], u.isActive() {
                    u.canMove = true
                    u.canAct = true
                }
            }
            return false
        case 8:
            engine.resetPaletteTint(12.0)
            return false
        case 9:
            let v = script.readVarInt(&pc)
            engine.setPaletteTint(1.2, 1.1, 0.95, v <= 0 ? 50.0 : max(Float(1.0), Float(24.0) / Float(v)))
            return false
        case 13:
            if let u = resolveUnit(script.readVarInt(&pc)) { u.hitFlashUntilMs = now + 360 }
            engine.triggerScreenShake(4, 380)
            return false
        case 14:
            engine.clearAllUnits()
            return false
        case 15:
            let target = resolveUnit(script.readVarInt(&pc))
            for i in 0..<50 {
                if let u = engine.units[i], u.isActive() {
                    u.mapX = 15
                    u.mapY = 24
                    u.dir = 2
                    u.visible = u === target
                }
            }
            return false
        case 16, 17:
            // T.T.'s clone technique (EVENT06 only; FT.EXE 0x41c236 / 0x41c2c9): both ops place the clone object on T.T.
            // (0x42b5d3(2, 9) -> 0x41fa96 -> 0x409d43). Op 16 then sets its blend level to 8 (invisible) and fades it to 0
            // (opaque); op 17 fades it back to 8. One level per 200 ms (0x40a631) = 1.6 s per fade. No screen flash.
            let u = resolveUnit(script.readVarInt(&pc))
            if let u = u {
                if let tt = engine.findUnitById(9) {
                    u.mapX = tt.mapX
                    u.mapY = tt.mapY
                    u.scriptedScreenPosition = tt.scriptedScreenPosition
                }
                engine.setUnitAlphaFade(u, sub == 16 ? 0.0 : -1.0, sub == 16 ? 1.0 : 0.0, 1.0 / 1.6)
            }
            return false
        case 20:
            if let u = engine.findUnitById(9) {
                u.team = 0
                u.status = 1
                u.curHp = 0
            }
            return false
        case 21:
            // Android v1.0.31 (FT.EXE 0x41c4f0): 건트 (uid 15) recovering after the stage 9 fight. He is still
            // STATUS_DEAD, so revive his presentation only — visible, fully opaque, no death fade — and loop
            // CHAR_55V's f.event/b.event by facing. startScriptedAnimation latches eventPosed, which is what
            // keeps a fallen non-ally drawn outside battle.
            if let u = engine.findUnitById(15) {
                u.visible = true
                u.spriteAlpha = 1
                u.spriteAlphaTarget = 1
                u.dyingStartMs = 0
                u.dyingUntilMs = 0
                let clip = (u.dir == 2 || u.dir == 3) ? "b.event" : "f.event"
                u.startScriptedAnimation(clip, true, now, ApdSprite.isDirFlipped(u.dir), false)
            }
            return false
        case 22:
            if let u = engine.findUnitById(14) { engine.setUnitAlphaFade(u, 0.0, 1.0, 2.5) }
            return false
        case 23:
            engine.triggerWhiteFlash(1.0, 3.0)
            return false
        case 24:
            if let target = resolveUnit(script.readVarInt(&pc)) {
                for i in 0..<10 {
                    if let u = engine.units[i], u.isActive(), u !== target {
                        u.dir = Pathfinder.calcDirection(u.mapX, u.mapY, target.mapX, target.mapY)
                    }
                }
            }
            return false
        case 26:
            let a = script.readVarInt(&pc)
            let b = script.readVarInt(&pc)
            let f = max(Float(0.0), min(Float(1.5), Float(a) / Float(100.0)))
            engine.setPaletteTint(f, f, f, ts(b))
            return false
        case 27:
            engine.findUnitById(9)?.curHp = 0
            return false
        case 28, 49:
            let v = script.readVarInt(&pc)
            engine.setPaletteTint(0.9, 0.6, 0.6, ts(v))
            return false
        case 29:
            engine.promoteFt1Hero(7, 13, 2)
            return false
        case 31:
            if let u = resolveUnit(script.readVarInt(&pc)) { engine.setUnitAlphaFade(u, 0.0, 1.0, 2.5) }
            return false
        case 32:
            if let u = resolveUnit(script.readVarInt(&pc)) {
                u.status = 1
                u.curHp = 0
                u.spriteSuffix = "a"
            }
            return false
        case 33:
            let u = resolveUnit(script.readVarInt(&pc))
            if let sprite = engine.getSpriteCached("system"), let u = u,
               let anim = sprite.findAnim("SWEAT", u.dir), anim.name == "F.SWEAT" || anim.name == "B.SWEAT" {
                u.eventSweatStartMs = now
                u.eventSweatEndMs = now + Int64(max(16, anim.totalDurationMs / max(1, engine.getEffectiveSpeed())))
            }
            return false
        case 34, 54:
            let v = script.readVarInt(&pc)
            engine.setPaletteTint(0.6, 0.8, 1.0, ts(v))
            return false
        case 35, 36, 37:
            engine.setPaletteTint(0.6, 0.8, 1.0, 4.0)
            return false
        case 38:
            engine.setPaletteTint(0.0, 0.0, 0.0, 4.0)
            return false
        case 39:
            let v = script.readVarInt(&pc)
            engine.resetPaletteTint(ts(v))
            return false
        case 40, 42, 52:
            _ = script.readVarInt(&pc)
            return false
        case 41:
            let v = script.readVarInt(&pc)
            engine.setWhiteOut(1.0, ts(v))
            return false
        case 43:
            for id in [26, 27] {
                if let u = engine.findUnitById(id) {
                    u.curHp = 0
                    u.status = 1
                }
            }
            return false
        case 44:
            timerAnchorMs = now
            return false
        case 45:
            let v = script.readVarInt(&pc)
            if v > 0 {
                let capped = Int64(min(v, 3000))
                let until = timerAnchorMs > 0 ? timerAnchorMs + capped : capped + now
                if until > now {
                    waitUntilMs = until
                    return true
                }
            }
            return false
        case 46:
            engine.addGold(script.readVarInt(&pc))
            return false
        case 47:
            if script.scriptId == 26 && engine.currentStage == 26 && script.hasLabel("start") {
                startScript(26, "start")
                return true
            }
            stop()
            engine.exitEventToTitle()
            return true
        case 48:
            let v = script.readVarInt(&pc)
            engine.setPaletteTint(0.6, 0.6, 0.6, ts(v))
            return false
        case 50:
            engine.findUnitById(7)?.raceId = 15
            return false
        case 51:
            let s = script.readCString(&pc)
            if !s.isEmpty { engine.clearObjective = s }
            return false
        case 53:
            engine.setPaletteTint(0.9, 0.6, 0.6, 4.0)
            return false
        case 55:
            running = false
            engine.showStoryOverlay(endingTextWithStaff(), "ENDING")
            return true
        default:
            return false
        }
    }

    private func executeSubOpFt2(_ sub: Int, _ now: Int64) -> Bool {
        guard let script = self.script else { return false }
        let ts = EventVm.tintSpeed
        switch sub {
        case 1:
            for i in 10..<50 {
                if let u = engine.units[i], u.isActive(), u.team == 1 {
                    let fresh = Unit()
                    fresh.slotIndex = i
                    engine.units[i] = fresh
                }
            }
            return false
        case 2:
            // Android v1.0.49 (FT2.EXE 0x403290): show/hide the ground shadow under a cutscene prop.
            let uid = script.readVarInt(&pc)
            let show = script.readVarInt(&pc)
            if let u = resolveUnit(uid) { u.forceEventShadow = show != 0 }
            return false
        case 3:
            let id = script.readVarInt(&pc)
            let v = script.readVarInt(&pc)
            if let u = resolveUnit(id) {
                u.canMove = v == 0
                u.canAct = v == 0
            }
            return false
        case 4:
            let spot = script.readVarInt(&pc)
            let allowed = script.readVarInt(&pc) != 0
            engine.setTownAccess(spot, allowed)
            return false
        case 5:
            let target = resolveUnit(script.readVarInt(&pc))
            for i in 0..<10 {
                if let u = engine.units[i], u.isActive() { u.visible = u === target }
            }
            return false
        case 6:
            engine.currentStage = script.readVarInt(&pc)
            return false
        case 7:
            engine.dimFt2MapPalette(script.readVarInt(&pc))
            return false
        case 8:
            yesNoPrompt = script.readCString(&pc)
            waitingForYesNo = true
            return true
        case 9:
            let gold = script.readVarInt(&pc)
            var exp = script.readVarInt(&pc)
            if gold > 0 {
                engine.addGold(gold)
                engine.showBanner("\(gold) Gold의 보수를 받았습니다!", 2000)
            }
            if exp <= 0 { return false }
            if engine.cheats.expMultiplier5x { exp = EventVm.wrap32(exp * 5) }
            waitingForExpDist = true
            engine.openExpDistFromEvent(exp)
            return true
        case 10, 23, 34, 51, 52:
            let v = script.readVarInt(&pc)
            if sub == 10 { engine.setTownTime(v) }
            return false
        case 11, 31:
            _ = script.readVarInt(&pc)
            return false
        case 12:
            for i in 10..<50 {
                if let u = engine.units[i], u.isActive(),
                   (u.unitId == 8 || u.unitId == 24 || u.unitId > 30) && (u.curHp == 0 || u.status != 1) {
                    let fresh = Unit()
                    fresh.slotIndex = i
                    engine.units[i] = fresh
                }
            }
            return false
        case 13:
            let id = script.readVarInt(&pc)
            let v = script.readVarInt(&pc)
            if let u = resolveUnit(id) { engine.setUnitAlphaFade(u, 0.0, 1.0, v > 0 ? max(Float(1.0), Float(24.0) / Float(v)) : 50.0) }
            return false
        case 14:
            let id = script.readVarInt(&pc)
            let v = script.readVarInt(&pc)
            if let u = resolveUnit(id) { engine.setUnitAlphaFade(u, 1.0, 0.0, v > 0 ? max(Float(1.0), Float(24.0) / Float(v)) : 50.0) }
            return false
        case 15:
            let id = script.readVarInt(&pc)
            let v = script.readVarInt(&pc)
            if let u = resolveUnit(id) {
                u.visible = v != 0
                if v == 0 { hiddenBySubOp15.insert(ObjectIdentifier(u)) } else { hiddenBySubOp15.remove(ObjectIdentifier(u)) }
                if v != 0 && u.status == 9 && u.team != 1 { u.status = 0 }
            }
            return false
        case 16:
            if let target = resolveUnit(script.readVarInt(&pc)) {
                for i in 0..<10 {
                    if let u = engine.units[i], u.isActive(), u !== target {
                        u.dir = Pathfinder.calcDirection(u.mapX, u.mapY, target.mapX, target.mapY)
                    }
                }
            }
            return false
        case 17:
            if let u = resolveUnit(script.readVarInt(&pc)) {
                u.unitId = 8
                u.curHp = 0
                u.status = 1
            }
            return false
        case 18:
            let v = script.readVarInt(&pc)
            for i in 0..<min(50, engine.units.count) {
                if let u = engine.units[i], u.isActive() {
                    // Android v1.0.49: never unhide dead/collected treasure chests or hidden unfound objects.
                    if v != 0 && (u.status == Unit.STATUS_DEAD || u.hiddenUntilFound) { continue }
                    u.visible = v != 0
                    if v != 0 && u.status == 9 { u.status = 0 }
                }
            }
            return false
        case 19, 55:
            running = false
            engine.showStoryOverlay(endingTextWithStaff(), "ENDING")
            return true
        case 20:
            engine.ft2BlackoutMode = 0
            engine.resetPaletteTint(50.0)
            return false
        case 22:
            let v = script.readVarInt(&pc)
            engine.setWhiteOut(1.0, ts(v))
            return false
        case 24:
            // Android v1.0.53 (FT2.EXE 0x403a34): UI-only blackout — map & units go black,
            // dialogue/CG still show.
            let v = script.readVarInt(&pc)
            engine.ft2BlackoutMode = 1
            engine.resetPaletteTint(ts(v))
            return false
        case 30:
            // Android v1.0.53 (FT2.EXE 0x403c13): sprites-only blackout — the map is hidden and
            // only sprites draw over pitch-black (underground warehouse flashback).
            let v = script.readVarInt(&pc)
            engine.ft2BlackoutMode = 2
            engine.resetPaletteTint(ts(v))
            return false
        case 25:
            let v = script.readVarInt(&pc)
            engine.ft2BlackoutMode = 0
            engine.setPaletteTint(1.2, 1.1, 1.0, ts(v))
            return false
        case 26:
            let id = script.readVarInt(&pc)
            let clip = script.readAsciiString(&pc)
            if let u = resolveUnit(id), let sprite = engine.getSpriteForUnit(u), sprite.hasExactOrPrefixedAnim(clip) {
                u.startScriptedAnimation(clip, false, now, ApdSprite.isDirFlipped(u.dir), true)
            }
            return false
        case 27:
            timerAnchorMs = now
            return false
        case 28:
            let v = script.readVarInt(&pc)
            if v > 0 {
                let span = min(Int64(3000), (Int64(v) * 1000) / Int64(max(1, engine.getEffectiveSpeed())))
                let until = timerAnchorMs > 0 ? timerAnchorMs + span : now + span
                if until > now {
                    waitUntilMs = until
                    return true
                }
            }
            return false
        case 29:
            let speed = script.readVarInt(&pc)
            let value = script.readVarInt(&pc)
            let f = max(Float(0.0), min(Float(1.5), Float(value) / Float(100.0)))
            engine.setPaletteTint(f, f, f, ts(speed))
            return false
        case 32:
            eqFlag = engine.currentStage == 7 || engine.currentStage == 8
            return false
        case 33:
            // Android v1.0.53 (FT2.EXE 0x403cad): cutscene sprite Z-priority, never visibility —
            // arg 0 = back layer behind actors, non-0 = front layer over actors (minecart halves).
            let id = script.readVarInt(&pc)
            let v = script.readVarInt(&pc)
            if let u = resolveUnit(id) {
                u.visible = true
                u.eventDepthLayer = v == 0 ? -1 : 1
            }
            return false
        case 35:
            let u1 = engine.findUnitById(1)
            let u2 = engine.findUnitById(2)
            let ok1 = !(u1 == nil || !u1!.isActive() || u1!.isIncapacitatedForDefeat(true))
            let ok2 = !(u2 == nil || !u2!.isActive() || u2!.isIncapacitatedForDefeat(true))
            eqFlag = ok1 || ok2
            return false
        case 36:
            resolveUnit(script.readVarInt(&pc))?.status = 8
            return false
        case 37:
            let unitId = script.readVarInt(&pc)
            let itemId = script.readVarInt(&pc)
            let ok = engine.giveItemToUnitOrParty(unitId, itemId)
            eqFlag = ok
            if ok, let item = engine.getData().getItem(itemId) {
                engine.playWav("find", false)
                engine.showBanner(engine.gotItemMessage(nil, item.name), 1800)
            }
            return false
        case 38:
            let v = script.readVarInt(&pc)
            engine.setPaletteTint(0.0, 0.0, 0.0, ts(v))
            return false
        case 40:
            for i in 0..<50 {
                if let u = engine.units[i], u.isActive() {
                    u.curHp = u.maxHp
                    u.curMp = u.maxMp / 2
                    if u.status != 9 { u.status = 0 }
                }
            }
            return false
        case 41:
            engine.copyDoppelgangerStats(engine.lastCombatAttacker, engine.lastCombatDefender)
            return false
        case 42:
            engine.lastCombatDefender?.raceId = 64
            return false
        case 43:
            if let u = resolveUnit(script.readVarInt(&pc)) {
                u.curHp = 0
                u.curMp = 0
                u.status = 1
            }
            return false
        case 44:
            let gold = script.readVarInt(&pc)
            engine.addGold(gold)
            engine.playWav("myturn", false)
            engine.showBanner(engine.gotGoldMessage(gold), 1800)
            return false
        case 45:
            let v = script.readVarInt(&pc)
            engine.setPaletteTint(0.6, 0.8, 1.0, ts(v))
            return false
        case 46:
            let u = resolveUnit(script.readVarInt(&pc))
            let isAttacker = u != nil && engine.lastCombatAttacker === u
            eqFlag = isAttacker
            if !isAttacker, let d = engine.lastCombatDefender {
                d.curHp = 1
                d.status = 0
                d.dyingUntilMs = 0
                d.visible = true
            }
            return false
        case 47:
            let u = resolveUnit(script.readVarInt(&pc))
            eqFlag = !(u == nil || !u!.isActive() || u!.status == 1 || u!.team == 7)
            return false
        case 48:
            if let u = resolveUnit(script.readVarInt(&pc)) {
                u.curHp = u.maxHp
                u.status = 0
            }
            return false
        case 49:
            let v = script.readVarInt(&pc)
            engine.setPaletteTint(0.9, 0.6, 0.6, ts(v))
            return false
        case 50:
            engine.setPaletteTint(0.9, 0.6, 0.6, 4.0)
            return false
        case 53, 54:
            engine.triggerWhiteFlash(0.5, 3.2)
            engine.triggerScreenShake(3, 240)
            return false
        case 56, 57:
            let to: Float = sub == 56 ? 0.5 : 1.0
            for i in 0..<50 {
                if let u = engine.units[i], u.isActive(), u.team != 7, !u.isIncapacitatedForDefeat(true) {
                    engine.setUnitAlphaFade(u, -1.0, to, 6.0)
                }
            }
            return false
        case 99:
            let kind = script.readVarInt(&pc)
            if kind == 1 {
                _ = script.readVarInt(&pc)
            } else if kind == 4 {
                _ = script.readVarInt(&pc)
                var s = script.readCString(&pc)
                if let semi = s.firstIndex(of: ";") { s = String(s[s.startIndex..<semi]) }
                let t = TextCodec.javaTrim(s)
                if !t.isEmpty { engine.showBanner(t, 2200) }
            }
            return false
        default:
            return false
        }
    }

    // MARK: - helpers

    private func restoreChapterContext() {
        if engine.isFt2() && engine.currentStage == 0 && chapterContext > 0 {
            engine.currentStage = chapterContext
        }
    }

    private func finishEvent() {
        running = false
        engine.ft2BlackoutMode = 0
        clearWaits()
        topBox.clear()
        bottomBox.clear()
        clearCgState()
        if stageCompletePending {
            stageCompletePending = false
            engine.onStageCompleted()
        } else {
            // A scripted white-out that the script never cleared (FT2 stage 1: screen stayed white after a magic scene)
            // must not leak into the battle that resumes; fade it back out.
            engine.setWhiteOut(0.0, 3.0)
            engine.onEventFinished()
        }
    }

    private func resolveSpeakerName(_ id: Int) -> String {
        // Android v1.0.53: an unset/dynamic speaker resolves to "" instead of the "유닛 #N"
        // fallback (EVENT07 roof_fall showed code names over the dark cellar).
        if id <= 0 { return "" }
        if id == 14 && engine.isFt2() { return dynamicSpeakerName }
        if id >= 30, let u = engine.findUnitById(id) { return u.getDisplayName(engine.getData()) }
        let name = engine.getData().getCharName(id)
        return name.hasPrefix("유닛 #") ? "" : name
    }

    /// Works on UTF-16 code units like Java's `String.charAt`.
    static func stripDialogueTags(_ str: String?) -> String {
        guard let str = str else { return "" }
        let chars = Array(str.utf16)
        let n = chars.count
        func indexOf(_ c: UInt16, from: Int) -> Int {
            var k = max(0, from)
            while k < n { if chars[k] == c { return k }; k += 1 }
            return -1
        }
        var out: [UInt16] = []
        var i = 0
        while i < n {
            var c = chars[i]
            let close = c == 91 ? indexOf(93, from: i + 1) : -1   // '[' ... ']'
            if c == 91 && close > i && close - i <= 5 {
                i = close
            } else if (c != 93 || i != n - 1) && (c != 12301 || i != n - 1 || indexOf(12300, from: 0) >= 0) {
                if c == 12288 { c = 32 }                          // ideographic space -> ' '
                if c != 32 || out.isEmpty || out[out.count - 1] != 32 { out.append(c) }
            }
            i += 1
        }
        return TextCodec.javaTrim(String(decoding: out, as: UTF16.self))
    }

    /// Variable letter 'a'..'z' -> 0..25, anything else -> -1 (FT1 scripts name variables with letters).
    static func varIndex(_ s: String?) -> Int {
        guard let s = s, let first = s.utf16.first else { return -1 }
        var c = Int(first)
        if c >= 65 && c <= 90 { c += 32 }
        return (c >= 97 && c <= 122) ? c - 97 : -1
    }
}
