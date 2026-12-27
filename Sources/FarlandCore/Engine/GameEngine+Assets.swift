// GameEngine drop 7 (step 4c-8): sound-effect lookup, per-unit animation sfx clock, sprite and face caches.
// Port of resolveWavPath, playWav, prewarmBattleSfx, playUnitAnimationSfx, getSpriteCached, loadSharedWindBreath,
// getSpriteForUnit (+ 2-arg overload), hasValidExactClip, getFaceCached (APK v1.0.66, same as v1.0.57).
//
// jadx notes:
//  * `playUnitAnimationSfx` is register spaghetti (`unitArr = unitArr` noise); rewritten from its control flow.
//    Behaviour: per visible, alive unit with a step-sfx clip, play `battleNN` for every step whose start time lies in
//    (lastClockMs, nowClockMs]; looping clips replay each cycle; the clock runs `speed` times faster for scripted clips and DASH_ATTACK1.
//  * `getSpriteForUnit`'s tail (the `char_NNd` / `char_NNv` fallbacks) was checked against smali: the "v" sheet is used only when it has the clip
//    and (when the "d" sheet also had it) its frames are complete; otherwise `d` if it had the clip, else the unit's own sheet.
//  * Java caches failed loads as null (HashMap.containsKey): `spriteCache` / `faceCache` store `.some(nil)` for a cached miss.

import Foundation

extension GameEngine {
    // MARK: - sound effects

    func resolveWavPath(_ name: String?) -> String? {
        guard let vfs = vfs, let name = name, !name.isEmpty else { return nil }
        var n = TextCodec.javaTrim(name.replacingOccurrences(of: "\\", with: "/"))
        let lower = n.lowercased()
        switch lower {
        case "sword": n = isFt2() ? "battle05" : "battle06"
        case "hit": n = isFt2() ? "hit" : "battle04"
        case "miss": n = isFt2() ? "battle07" : "battle03"
        case "death": n = "beat"
        case "magic": n = "magic01"
        case "heal": n = "magic02"
        case "click": n = "meter"   // Android v1.0.48: both remasters share the in-game METER.WAV
        case "cancel": n = isFt2() ? "battle08" : "battle07"
        case "shop": n = "register"
        default: break
        }
        if !n.lowercased().hasSuffix(".wav") { n += ".wav" }
        if vfs.exists("wave/" + n) { return "wave/" + n }
        if vfs.exists("sound/" + n) { return "sound/" + n }
        if vfs.exists("voice/" + n) { return "voice/" + n }
        if vfs.exists(n) { return n }
        if isFt2() && n.lowercased() == "whitsle.wav" && vfs.exists("wave/whistle.wav") { return "wave/whistle.wav" }
        return nil
    }

    public func playWav(_ name: String, _ loop: Bool) {
        // Android v1.0.48: the common selection sound restarts one channel at gain 0.48;
        // original mode and real battle sounds keep their own sources.
        if name == "click" {
            playWavRestart("click", 0.48)
            return
        }
        guard let vfs = vfs, !name.isEmpty, !GameEngine.PORT_ONLY_CUES.contains(name),
              let path = resolveWavPath(name) else { return }
        // Android v1.0.36: voices and effects have separate gates. Turning effects off (or their
        // level to zero) must not silence dialogue, and voice mode/level must not gate effects.
        if VoiceAudioNormalizer.isVoicePath(path, loop) {
            guard config.voiceMode, config.voiceLevel > 0 else { return }
        } else {
            guard config.sfxEnabled, config.sfxLevel > 0 else { return }
        }
        platform.audio.playSfx(vfs, path, loop)
    }

    /// playWav for a restartable one-shot at a fraction of the SFX volume (FT.EXE METER buffer).
    func playWavRestart(_ name: String, _ gain01: Float) {
        guard let vfs = vfs, config.sfxEnabled, config.sfxLevel > 0, let path = resolveWavPath(name) else { return }
        platform.audio.playSfxRestart(vfs, path, gain01)
    }

    func prewarmBattleSfx() {
        guard let vfs = vfs, config.sfxEnabled else { return }
        let names = ["magic", "heal", "click", "cancel", "levelup", "myturn",
                     "battle01", "battle02", "battle03", "battle04", "battle05", "battle06", "battle07",
                     "battle08", "battle09", "battle10", "battle11", "battle12", "battle13", "battle14", "battle18"]
        for n in names {
            if let path = resolveWavPath(n) { platform.audio.preloadSfx(vfs, path) }
        }
    }

    /// Called every frame (Java `update`): plays the step sfx of the animations that are running.
    /// A looping clip repeats its markers every cycle, in events as in battle (Android v1.0.31 has no
    /// first-cycle-only restriction; the stage-10 spear loop was fixed at its root by reverting the
    /// soldier to his 'a' sheet, so the iOS-only restriction that masked it is gone).
    func playUnitAnimationSfx(_ nowMs: Int64) {
        guard vfs != nil, config.sfxEnabled else { return }
        for slot in units {
            guard let unit = slot, unit.visible, unit.isAlive() else { continue }
            let sprite = getSpriteForUnit(unit)
            let clip = sprite?.findAnim(unit.activeAnimName, unit.dir)
            guard let clip = clip, clip.hasStepSfx else {
                unit.sfxClockClip = clip
                continue
            }
            var elapsed = nowMs - unit.animStartMs
            if unit.hasScriptedAnimation() || unit.activeAnimName == "DASH_ATTACK1" || GameEngine.runsAtGameSpeed(unit) {
                elapsed *= Int64(max(1, getEffectiveSpeed()))
                if GameEngine.runsAtGameSpeed(unit) { elapsed = Int64(Float(elapsed) * battleRunRate()) }
            }
            if unit.sfxClockStartMs != unit.animStartMs || unit.sfxClockClip !== clip {
                unit.sfxClockStartMs = unit.animStartMs
                unit.sfxClockClip = clip
                unit.sfxClockLastMs = -1
            }
            var last = unit.sfxClockLastMs
            if elapsed <= last { continue }
            let total = Int64(clip.totalDurationMs)
            let sfxLoops = unit.animLoop
            if sfxLoops {
                if elapsed - last > total { last = elapsed - total }
            } else {
                if last >= total { continue }
                elapsed = min(elapsed, total)
            }
            var cycleStart: Int64 = 0
            if last >= 0 { cycleStart = total * (last / total) }
            while cycleStart <= elapsed {
                var t = cycleStart
                for step in clip.steps {
                    if step.sfxId > 0 && t > last && t <= elapsed {
                        let name = String(format: "battle%02ld", step.sfxId)
                        if resolveWavPath(name) != nil { playWav(name, false) }
                    }
                    t += Int64(max(16, step.durationMs))
                }
                if !sfxLoops { break }
                cycleStart += total
            }
            unit.sfxClockLastMs = elapsed
        }
    }

    /// Closing the EXP window early stops the gauge ticks but keeps a pending level-up fanfare.
    func dismissExpWindow() {
        expWindowUntilMs = 0
        expMeterEndMs = 0
        if expLevelUpAtMs > 0 {
            expLevelUpAtMs = 0
            playWav("levelup", false)
        }
    }

    func updateExpWindowSfx(_ nowMs: Int64) {
        if expMeterEndMs > 0 && nowMs >= expMeterNextTickMs {
            if expMeterNextTickMs < expMeterEndMs {
                // Every step rewinds the same METER buffer (0x431840), so only its first click is heard per step:
                // a ~40 Hz rattle as long as the gauge runs, at SetVolume(-800) = 40 %.
                playWavRestart("meter", Self.expMeterGain)
                expMeterNextTickMs += Self.expStepMs * max(1, (nowMs - expMeterNextTickMs) / Self.expStepMs + 1)
            } else {
                expMeterEndMs = 0
            }
        }
        if expLevelUpAtMs > 0 && nowMs >= expLevelUpAtMs {
            expLevelUpAtMs = 0
            playWav("levelup", false)
        }
    }

    /// FT.EXE 0x4446c6 / 0x445049 play the battleNN marker of every sprite frame on screen, effect sprites included:
    /// HITMARK.APD carries (18), so each landed blow sounds BATTLE18.WAV even when the attacker's own clip has no marker.
    func playEffectClipSfx(_ nowMs: Int64) {
        guard let clip = activeEffectApd == nil ? nil : activeEffectClip, clip.hasStepSfx,
              activeSpellSequence == nil, nowMs < activeEffectEndMs, config.sfxEnabled else {
            effectSfxClip = nil
            return
        }
        if effectSfxClip !== clip || effectSfxStartMs != activeEffectStartMs {
            effectSfxClip = clip
            effectSfxStartMs = activeEffectStartMs
            effectSfxLastMs = -1
        }
        var elapsed = (nowMs - activeEffectStartMs) * Int64(max(1, activeEffectSpeed)) - Int64(activeEffectOpeningDelayMs)
        if elapsed <= effectSfxLastMs { return }
        elapsed = min(elapsed, Int64(clip.totalDurationMs))
        var acc: Int64 = 0
        for step in clip.steps {
            if step.sfxId > 0 && acc > effectSfxLastMs && acc <= elapsed {
                let name = String(format: "battle%02ld", step.sfxId)
                if resolveWavPath(name) != nil { playWav(name, false) }
            }
            acc += Int64(max(16, step.durationMs))
        }
        effectSfxLastMs = elapsed
    }

    // MARK: - sprites

    public func getSpriteCached(_ name: String) -> ApdSprite? {
        guard let vfs = vfs, !name.isEmpty else { return nil }
        let lower = name.lowercased()
        if let cached = spriteCache[lower] { return cached }          // `.some(nil)` = cached miss
        var sprite = ApdSprite.load(vfs, name)
        if sprite == nil, let sp = name.firstIndex(of: " "), name.distance(from: name.startIndex, to: sp) > 0 {
            sprite = ApdSprite.load(vfs, name.replacingOccurrences(of: " ", with: "_"))
            if sprite == nil {
                sprite = ApdSprite.load(vfs, TextCodec.javaTrim(String(name[name.startIndex..<sp])))
            }
        }
        if sprite == nil && lower.hasSuffix("b") {
            sprite = ApdSprite.load(vfs, String(name.dropLast()) + "a")
        }
        if isFt2() && lower == "breath_4", let s = sprite, s.bmps.count == 1, s.bmps[0] == nil,
           let shared = loadSharedWindBreath() {
            sprite = shared
        }
        spriteCache[lower] = .some(sprite)
        return sprite
    }

    /// FT2 ships an empty `breath_4`; when an FT1 source is registered and has the identical file, FT1's complete copy is used.
    func loadSharedWindBreath() -> ApdSprite? {
        guard let src = ft1Source, let mine = vfs else { return nil }
        guard let other = try? GameVfs(source: src, cacheDir: platform.cacheDir) else { return nil }
        defer { other.close() }
        guard other.version == .ft1,
              let theirs = other.readDecompressed("sprite/breath_4.apd"),
              let ours = mine.readDecompressed("sprite/breath_4.apd"), theirs == ours,
              let sprite = ApdSprite.load(other, "breath_4"),
              sprite.hasCompleteFrames(sprite.findAnim("EFFECT", 0)) else { return nil }
        return sprite
    }

    public func getSpriteForUnit(_ unit: Unit) -> ApdSprite? {
        getSpriteForUnit(unit, unit.activeAnimName)
    }

    /// Android `getSpriteForUnitPose`: the sheet holding the named pose of this unit
    /// (the unit card's STAND picture for monsters without a face bitmap).
    public func getSpriteForUnitPose(_ unit: Unit, _ animationName: String) -> ApdSprite? {
        getSpriteForUnit(unit, animationName)
    }

    func hasValidExactClip(_ sprite: ApdSprite?, _ name: String) -> Bool {
        guard let s = sprite else { return false }
        return s.hasCompleteFrames(s.anims[name])
    }

    private func raceSheet(_ unit: Unit, _ letter: String) -> ApdSprite? {
        getSpriteCached(String(format: "char_%02ld", unit.raceId) + letter)
    }

    /// Java `getSpriteForUnit(Unit, String)`: which sheet holds the clip `anim` for this unit.
    func getSpriteForUnit(_ unit: Unit, _ anim: String?) -> ApdSprite? {
        let upper = anim?.uppercased() ?? ""
        let prefixed = upper.hasPrefix("F.") || upper.hasPrefix("B.")
        let sub = prefixed ? String(upper.dropFirst(2)) : upper

        if prefixed && sub != "SET" && unit.hasScriptedAnimation() && anim == unit.activeAnimName {
            let own = getSpriteCached(unit.getSpriteAssetName())
            if hasValidExactClip(own, upper) { return own }
            var base = unit.customApdName == nil ? String(format: "char_%02ld", unit.raceId) : unit.customApdName!.lowercased()
            if unit.customApdName == nil || GameEngine.isCharSheetName(base) {
                if unit.customApdName != nil { base = String(base.dropLast()) }
                // Android v1.0.31: the 'e' sheet is searched too (event clips such as CHAR_55V f.event/b.event
                // for 건트's recovery, and cast sheets that carry prefixed clips).
                for letter in ["a", "b", "d", "e", "v"] {
                    let sheet = getSpriteCached(base + letter)
                    if hasValidExactClip(sheet, upper) { return sheet }
                }
            }
        }
        if (unit.customApdName != nil && !unit.customApdName!.isEmpty) || unit.spriteSuffix != "a" {
            let custom = getSpriteCached(unit.getSpriteAssetName())
            // Android v1.0.31: a char_XX[b-z] sheet with no STAND/SET (stage 10 soldier's char_21b) would fall
            // back to its first clip — B.ATTACK1, spear swing battle11.wav looping through the York dialogue.
            // Standing units resolve to the 'a' sheet instead.
            if (upper == "STAND" || upper == "SET"), let custom = custom,
               !custom.hasExactOrPrefixedAnim("STAND"), !custom.hasExactOrPrefixedAnim("SET") {
                let asset = unit.getSpriteAssetName().lowercased()
                if GameEngine.isCharSheetName(asset), !asset.hasSuffix("a"),
                   let sheetA = getSpriteCached(String(asset.dropLast()) + "a") {
                    return sheetA
                }
            }
            return custom
        }
        // Android v1.0.49: FT2 flyer clips (FLY/TAKE_OFF/TOUCH_DOWN) live on the 'b' sheet like RUN.
        if sub.hasPrefix("WALK") || sub.hasPrefix("RUN") || sub.hasPrefix("ROLL")
            || sub.hasPrefix("FLY") || sub.hasPrefix("TAKE_OFF") || sub.hasPrefix("TOUCH_DOWN") {
            if !isFt2() && (sub.hasPrefix("WALK") || sub.hasPrefix("ROLL")),
               let d = raceSheet(unit, "d"), d.hasExactOrPrefixedAnim(sub) {
                return d
            }
            if let b = raceSheet(unit, "b") { return b }
        } else if sub == "DOWN1" || sub == "DOWN2" || sub == "JUMP1" || sub == "JUMP2" {
            if let b = raceSheet(unit, "b"), b.hasExactOrPrefixedAnim(sub) { return b }
        } else if sub.hasPrefix("ATACK") || sub.hasPrefix("ATTACK") || sub.hasPrefix("DASH_ATTACK") {
            if let b = raceSheet(unit, "b") { return b }
        } else if sub.hasPrefix("CAST") || sub.hasPrefix("MAGIC") {
            if let e = raceSheet(unit, "e") { return e }
            if let b = raceSheet(unit, "b") { return b }
        } else if !sub.isEmpty && sub != "STAND" && sub != "SET" && sub != "DAMAGE" && sub != "DEAD" {
            let own = getSpriteCached(unit.getSpriteAssetName())
            if let o = own, o.hasExactOrPrefixedAnim(upper) || o.hasExactOrPrefixedAnim(sub) { return o }
            let d = raceSheet(unit, "d")
            let dHas = d != nil && (d!.hasExactOrPrefixedAnim(upper) || d!.hasExactOrPrefixedAnim(sub))
            if dHas, let d = d, isFt2() || d.hasCompleteFrames(d.findAnim(upper, unit.dir)) { return d }
            if let v = raceSheet(unit, "v"),
               v.hasExactOrPrefixedAnim(upper) || v.hasExactOrPrefixedAnim(sub),
               !(dHas && !v.hasCompleteFrames(v.findAnim(upper, unit.dir))) {
                return v
            }
            return dHas ? d : own
        }
        return getSpriteCached(unit.getSpriteAssetName())
    }

    /// Java `lowerCase.matches("char_[0-9]{2}[a-z]")`
    static func isCharSheetName(_ s: String) -> Bool {
        let c = Array(s.utf8)
        guard c.count == 8, s.hasPrefix("char_") else { return false }
        return (c[5] >= 48 && c[5] <= 57) && (c[6] >= 48 && c[6] <= 57) && (c[7] >= 97 && c[7] <= 122)
    }

    // MARK: - faces

    public func getFaceCached(_ id: Int) -> BmpImage? {
        guard let vfs = vfs, id > 0 else { return nil }
        let key = String(format: "bmp/face%02lda.bmp", id)
        if let cached = faceCache[key] { return cached }
        var img: BmpImage? = nil
        if let bytes = vfs.readDecompressed(key) { img = BmpImage.decode(bytes) }
        if let i = img { img = i.cropPortrait() }
        faceCache[key] = .some(img)
        return img
    }
}
