// GameEngine drop 5 (step 4c-6): the player combat executors — physical attack (animation start, strike, follow-up),
// magic cast (cast animation, spell impact, FT2 dragon spells), consumable use — plus the effect / sfx / exp helpers they need.
// Port of the matching members of GameEngine (APK v1.0.57).
//
// jadx notes (checked against smali / the Java sources):
//  * Java `startPlayerPhysicalAttack` (the bridge-renamed `m24lambda$executePlayerPhysicalAttack$9`) is `runPlayerPhysicalAttack` here;
//    the Swift `startPlayerPhysicalAttack` in GameEngine+PlayerTurn.swift is Java's `executePlayerPhysicalAttack` (battle event, then this).
//  * `SaveData.FT2_EXTRA_SIZE` printed in several durations is the literal 180 (same value by coincidence, like FT2_TOWN_SPOTS):
//    charge-dash minimum, skip-animation death delay, dying fade.
//  * `startBattleEffect`: jadx duplicated the tail of the method; smali has ONE `isTransferEffect` check, applied to every path:
//    `if "EFFECT" == name && isTransferEffect(sprite) { name = "EFFECTA" }`.
//  * Precedence in `presentPlayerSpellImpact`: `z ? 160 : ((dead ? 540 : 400) / speed)`.
//  * Float arithmetic kept as float: charge-dash duration `round(totalDurationMs * 1.6f / speed)` (Java Math.round = floor(x + 0.5)),
//    exp window fractions.
//
// Swift notes:
//  * Java `throws Throwable` is dropped; stored `Runnable`s become closures capturing `self` weakly.
//  * `ActionResult.target` is non-optional in Swift, so the Java `target != null` checks collapse.
//  * Sprite caches are still stubs (GameEnginePending.swift): effects and sprites resolve to nil until the sprite drop, every path
//    below tolerates that exactly like the Java code tolerates a missing APD.

import Foundation

extension GameEngine {
    /// Java `Integer.MAX_VALUE`, used as "no time limit" for battle effects.
    static let effectNoLimit = Int(Int32.max)

    // MARK: - sfx / hit mark / battle effect helpers

    func playAttackSfxForUnit(_ unit: Unit?, _ r: CombatEngine.ActionResult?, _ deathSfx: Bool) {
        var hasStepSfx = false
        if let u = unit, let sprite = getSpriteForUnit(u), let anim = sprite.findAnim(u.activeAnimName, u.dir), anim.hasStepSfx {
            hasStepSfx = true
        }
        if let r = r, r.missed {
            playWav("miss", false)
            return
        }
        if !hasStepSfx { playWav("sword", false) }
        if let r = r, r.damage > 0 {
            if !hasStepSfx { playWav("hit", false) }
            if deathSfx && r.killed { playWav("death", false) }
        }
    }

    func triggerHitMark(_ x: Int, _ y: Int, _ nowMs: Int64) {
        startBattleEffect("hitmark", "HITMARK", x, y, nowMs, GameEngine.effectNoLimit)
    }

    func startBattleEffect(_ apdName: String, _ animName: String, _ x: Int, _ y: Int, _ nowMs: Int64, _ maxMs: Int) {
        clearBattleEffect()
        let sprite = getSpriteCached(apdName)
        var name = animName
        var screenCentered = false
        if isFt2(), animName == "EFFECT", let s = sprite {
            let n = s.name.lowercased()
            if (n == "mdragon" || n == "t_dragon") && s.anims["F.COMEHERE"] != nil { screenCentered = true }
        }
        if screenCentered { name = "F.COMEHERE" }
        if name == "EFFECT" && GameEngine.isTransferEffect(sprite) { name = "EFFECTA" }
        guard let s = sprite, let clip = s.findAnim(name, 0) else { return }
        activateBattleEffect(s, clip, screenCentered, x, y, nowMs, maxMs)
    }

    func activateBattleEffect(_ apd: ApdSprite, _ clip: ApdSprite.Animation, _ screenCentered: Bool,
                              _ x: Int, _ y: Int, _ nowMs: Int64, _ maxMs: Int) {
        activeEffectApd = apd
        activeEffectClip = clip
        activeEffectScreenCentered = screenCentered
        activeEffectX = x
        activeEffectY = y
        activeEffectStartMs = nowMs
        activeEffectSpeed = getEffectiveSpeed()
        let sp = max(1, activeEffectSpeed)
        activeEffectEndMs = nowMs + Int64(min(maxMs, (clip.totalDurationMs + sp - 1) / sp))
    }

    static func isTransferEffect(_ apd: ApdSprite?) -> Bool {
        guard let a = apd else { return false }
        let n = a.name.lowercased()
        return (n == "lsteal" || n == "drain") && a.anims["EFFECTA"] != nil && a.anims["EFFECTB"] != nil
    }

    /// Java `lambda$startSpellEffect$0`: which units get the per-target effect clip of an area spell.
    static func spellEffectTargetFilter(_ magic: GameData.MagicDef, _ caster: Unit, _ t: Unit) -> Bool {
        if magic.id == 41 || magic.id == 69 {
            return caster.isSameSide(t) && !t.isAlive()
        }
        if !t.isAlive() { return false }
        if magic.targetSide == 1 {
            if !caster.isSameSide(t) { return false }
        } else if magic.targetSide == 0 {
            // Hostile-only. Both-sides spells (targetSide == 2: 오더 #31 등) use the caster check
            // below, so allies get the effect clip too (Android v1.0.31; no id-31 special case).
            if !caster.isHostileTo(t) { return false }
        } else if t === caster {
            return false
        }
        return true
    }

    func startSpellEffect(_ magic: GameData.MagicDef, _ unit: Unit, _ x: Int, _ y: Int, _ nowMs: Int64, _ maxMs: Int) {
        FtLog.shared.d("effect", "마법 이펙트 시작: \(logMagic(magic)) 시전자=\(logUnit(unit)) 위치=(\(x),\(y)) 최대=\(maxMs)ms")
        if !isFt2() && magic.id == 61 {
            // Android v1.0.10 — FT.EXE 0x410960..0x410c48: Death Fault (#61, apd "0") splits the battlefield along the caster's
            // 2:1 isometric diagonal and shears both halves apart over 4000ms; damage lands when it ends.
            clearBattleEffect()
            let spd = max(1, getEffectiveSpeed())
            activeEffectStartMs = nowMs
            activeEffectSpeed = spd
            if let seq = SpellEffectSequence.prepareDeathFault(currentMap, unit) {
                activeSpellSequence = seq
                activeEffectEndMs = nowMs + Int64(min(maxMs, (seq.durationMs + spd - 1) / spd))
                playWav("fault", false)
                return
            }
        }
        startBattleEffect(magic.apdName, "EFFECT", x, y, nowMs, maxMs)
        guard let apd = activeEffectApd else { return }
        let ft2 = isFt2()
        var altAnim: String? = nil
        var centered = false
        if !ft2 {
            switch magic.id {
            case 19: altAnim = "ACTION"; centered = true
            case 29: altAnim = "TOUCH_DOWN"; centered = true
            case 37: altAnim = "F.STANDA"
            case 38: altAnim = "F.RUN"
            case 47: altAnim = "ACTION1"; centered = true
            case 64: altAnim = "STAR"
            case 77: altAnim = "RUN1"
            default: break
            }
        } else if magic.id == 53 {
            altAnim = "MARE"
        } else if magic.id == 77 {
            altAnim = "CRACK"
        }
        if let n = altAnim, apd.hasExactOrPrefixedAnim(n), let clip = apd.findAnim(n, unit.dir) {
            activateBattleEffect(apd, clip, centered, x, y, nowMs, maxMs)
        }
        let sp = max(1, activeEffectSpeed)
        if ft2 && (magic.id == 19 || magic.id == 26) && activeEffectScreenCentered && maxMs == GameEngine.effectNoLimit {
            activeEffectOpeningDelayMs = 500
            activeEffectEndMs += Int64((sp + 500 - 1) / sp)
        }
        guard let primary = activeEffectClip else { return }
        if let seq = SpellEffectSequence.prepare(ft2, magic, apd, primary, currentMap, unit, x, y, units, combat) {
            activeSpellSequence = seq
            activeEffectEndMs = max(activeEffectEndMs, nowMs + Int64(min(maxMs, (seq.durationMs + sp - 1) / sp)))
        } else if !activeEffectScreenCentered && !GameEngine.isTransferEffect(apd)
                    && ((magic.aoeType == 1 && magic.aoeRadiusFor(unit) > 0) || magic.aoeType == 2 || magic.aoeType == 3
                        || magic.aoeType == 4 || magic.aoeType == 5) {
            // Android v1.0.11: draw AoE / line spells across the FULL AoE tile area (even when only 1 enemy is inside).
            if let map = currentMap {
                if magic.aoeType == 1 {
                    activeEffectTiles = Pathfinder.computeRangeDiamond(map, x, y, 0, magic.aoeRadiusFor(unit), units: units)
                } else if magic.aoeType == 2 {
                    let d = Pathfinder.calcDirection(unit.mapX, unit.mapY, x, y)
                    activeEffectTiles = Pathfinder.computeDirectionalLine(map, unit.mapX, unit.mapY, d,
                                                                         max(1, magic.minRange), max(1, magic.maxRange), units: units)
                } else if magic.aoeType == 5 {
                    let d = Pathfinder.calcDirection(unit.mapX, unit.mapY, x, y)
                    activeEffectTiles = Pathfinder.computeDirectionalLine(map, unit.mapX, unit.mapY, d, magic.minRange, magic.maxRange, units: units)
                        + Pathfinder.computeDirectionalLine(map, unit.mapX, unit.mapY, d ^ 3, magic.minRange, magic.maxRange, units: units)
                } else if magic.aoeType == 3 && magic.maxRange > 0 && magic.maxRange <= 3 {
                    activeEffectTiles = Pathfinder.computeRangeDiamond(map, unit.mapX, unit.mapY, max(1, magic.minRange), magic.maxRange, units: units)
                }
            }
            activeEffectTargets = combat.collectMagicTargets(currentMap, unit, magic, x, y, units)
                .filter { GameEngine.spellEffectTargetFilter(magic, unit, $0) }
        }
        if maxMs == GameEngine.effectNoLimit && GameEngine.isTransferEffect(apd), let casterClip = apd.anims["EFFECTB"] {
            activeCasterEffectClip = casterClip
            activeCasterEffectX = unit.mapX
            activeCasterEffectY = unit.mapY
            activeCasterEffectStartMs = nowMs + Int64((sp + 1600 - 1) / sp)
            activeEffectEndMs = max(activeEffectEndMs,
                                    activeCasterEffectStartMs + Int64((casterClip.totalDurationMs + sp - 1) / sp))
        }
    }

    public func showPrimaryBattleEffect() -> Bool {
        activeSpellSequence == nil || !activeSpellSequence!.replacesPrimary
    }

    func startUnitDeathFade(_ unit: Unit?, _ nowMs: Int64, _ skipAnim: Bool) {
        guard let unit = unit else { return }
        let speed = max(1, getEffectiveSpeed())
        unit.eventPosed = false
        unit.activeAnimName = "DAMAGE"
        unit.animLoop = false
        unit.animStartMs = nowMs
        unit.hitFlashUntilMs = nowMs + 220
        unit.dyingStartMs = nowMs
        unit.dyingUntilMs = nowMs + Int64(skipAnim ? 180 : 540 / speed)
    }

    /// Awards exp, fills the exp meter window (player units only) and returns the level-up messages.
    func awardExpWithWindow(_ unit: Unit?, _ amount: Int) -> [String] {
        guard let data = data else { return [] }
        let expBefore = unit?.exp ?? 0
        let levelBefore = unit?.level ?? 1
        var messages = combat.awardExpAndLevelUp(data, unit, amount)
        guard let unit = unit, amount > 0, unit.isPlayerControlled() else { return messages }
        let ft2 = isFt2()
        expWindowText = String(format: ft2 ? "%3ld포인트의 경험치를 얻었다." : "%3ld포인트 경험치가 입수됐다", amount)
        expWindowFrom = max(Float(0.0), min(Float(1.0), Float(expBefore - (levelBefore - 1) * 100) / Float(100.0)))
        expWindowTo = unit.level <= levelBefore
            ? max(Float(0.0), min(Float(1.0), Float(unit.exp - (unit.level - 1) * 100) / Float(100.0)))
            : Float(1.0)
        expWindowStartMs = currentNowMs()
        // FT.EXE 0x43cad9..0x43cce2: each step adds max(1, rest / 100) EXP and replays METER.WAV; the step that crosses the
        // level line (0x43cb29..0x43cb85) plays LEVELUP.WAV. A step that would overshoot ends the gauge.
        var rest = amount, total = 0, steps = 0, levelStep = -1
        while true {
            let step = max(1, rest / 100)
            if rest - step < 0 { break }
            rest -= step
            total += step
            steps += 1
            if levelStep < 0 && expBefore + total >= levelBefore * 100 { levelStep = steps }
        }
        let runMs = Int64(max(1, steps)) * Self.expStepMs
        let leveled = unit.level > levelBefore
        expMeterNextTickMs = expWindowStartMs
        expMeterEndMs = expWindowStartMs + runMs
        expLevelUpAtMs = leveled ? expWindowStartMs + Int64(max(1, levelStep)) * Self.expStepMs : 0
        expWindowFillMs = leveled ? Int64(max(1, levelStep)) * Self.expStepMs : runMs
        expWindowUntilMs = expWindowStartMs + runMs + 1500
        if unit.level > levelBefore && !messages.isEmpty {
            messages[0] = ft2 ? unit.getDisplayName(data) + "(은)는 레벨" + String(unit.level) + "(으)로 올랐다!"
                              : "레벨 " + String(unit.level) + "로 올랐다!"
        }
        return messages
    }

    // MARK: - physical attack (Java startPlayerPhysicalAttack and its lambdas)

    /// Starts the attack animation, then (after the wind-up) resolves the strike. `dashFrom` = tile the attacker walked from (charge dash).
    func runPlayerPhysicalAttack(_ unit: Unit, _ target: Unit, _ dashFrom: [Int]?) {
        let now = currentNowMs()
        let speed = max(1, getEffectiveSpeed())
        let skip = config.skipAllyBattleAnim
        let animMs = startPhysicalAttackAnimation(unit, target, now, skip, dashFrom)
        let animEndMs = now + Int64(getPhysicalAnimationDuration(unit, animMs, speed))
        state = .battleAnim
        let windUp: Int64
        if skip {
            windUp = 70
        } else {
            windUp = animMs > 0 ? Int64(animMs / 2) : Int64(210 / speed)
        }
        var wait = windUp
        let flight = startArrowFlight(unit, target, now, skip)
        if flight >= 0 { wait = Int64(flight) }
        animResumeAtMs = now + wait
        pendingAnimCallback = { [weak self] in
            self?.resolvePlayerPhysicalStrike(unit, target, animEndMs)
        }
    }

    func resolvePlayerPhysicalStrike(_ unit: Unit, _ target: Unit, _ animEndMs: Int64) {
        guard let data = data else { return }
        let now = currentNowMs()
        let speed = max(1, getEffectiveSpeed())
        let results = combat.executePhysicalStrike(currentMap, data, unit, target, units, cheats)
        let primary = results.first(where: { $0.target === target }) ?? CombatEngine.ActionResult(target)
        var expGain = 0
        playAttackSfxForUnit(unit, primary, false)
        let skip = config.skipAllyBattleAnim
        var hostileHit = false
        var hostileKilled = false
        var anyKilled = false
        for r in results {
            presentPhysicalHit(r, now, skip)
            if r.damage > 0 {
                expGain += combat.calculateExpGain(data, unit, r.target, r.damage, r.killed, false, 0, cheats)
                if unit.isHostileTo(r.target) {
                    hostileKilled = r.killed || hostileKilled
                    hostileHit = true
                }
            }
            anyKilled = anyKilled || r.killed
        }
        if !primary.missed && primary.damage > 0 {
            triggerHitMark(target.mapX, target.mapY, now)
        }
        if hostileHit {
            playCombatImpact(hostileKilled, now)
        }
        let holdMs: Int64
        if anyKilled {
            holdMs = skip ? 180 : Int64(540 / speed)
        } else {
            holdMs = skip ? 120 : Int64(360 / speed)
        }
        let endMs: Int64 = skip ? holdMs + now : max(animEndMs, max(activeEffectEndMs, holdMs + now))
        let exp = min(999, expGain)
        let followup: () -> Void = { [weak self] in
            self?.finishPlayerPhysicalFollowup(unit, target, primary, results, exp)
        }
        if skip {
            showCombatResults(results)
        }
        if anyKilled {
            animResumeAtMs = now + (skip ? 70 : Int64(150 / speed))
            pendingAnimCallback = { [weak self] in
                self?.playWav("death", false)
                self?.schedulePlayerCombatResults(results, endMs, skip, followup)
            }
            return
        }
        schedulePlayerCombatResults(results, endMs, skip, followup)
    }

    func presentPhysicalHit(_ r: CombatEngine.ActionResult, _ nowMs: Int64, _ skipAnim: Bool) {
        if r.missed || r.damage == 0 { return }
        let t = r.target
        t.hitFlashUntilMs = nowMs + 220
        if r.killed {
            startUnitDeathFade(t, nowMs, skipAnim)
            return
        }
        t.activeAnimName = "DAMAGE"
        t.animLoop = false
        t.animStartMs = nowMs
    }

    func getPhysicalAnimationDuration(_ unit: Unit, _ startedMs: Int, _ speed: Int) -> Int {
        if startedMs > 0 { return startedMs }
        guard let sprite = getSpriteForUnit(unit), let anim = sprite.findAnim(unit.activeAnimName, unit.dir) else { return 0 }
        return (anim.totalDurationMs + speed - 1) / speed
    }

    /// Returns the dash duration in ms when the attack is a charge dash (and animations are not skipped), else 0.
    func startPhysicalAttackAnimation(_ unit: Unit, _ target: Unit, _ nowMs: Int64, _ skipAnim: Bool, _ dashFrom: [Int]?) -> Int {
        dashPresentation = nil
        // Android v1.0.53: a fixed-front boss (FT2 race 23/73) attacks without turning sideways.
        unit.dir = unit.hasFixedFrontFacing(isFt2())
            ? 0 : Pathfinder.calcDirection(unit.mapX, unit.mapY, target.mapX, target.mapY)
        unit.activeAnimName = "ATTACK1"
        unit.animLoop = false
        unit.animStartMs = nowMs
        let item = data?.getItem(unit.equipWeapon)
        let isBow = item != nil && item!.category == 0 && item!.specialParam1 == 3
        if let item = item, item.category == 0 {
            let clip = isBow ? bowAimClip(unit.mapX, unit.mapY, target.mapX, target.mapY) + 1 : max(1, item.specialMagicId)
            if clip != 1, let sprite = getSpriteForUnit(unit) {
                let name = (unit.dir < 2 ? "F." : "B.") + "ATTACK\(clip)"
                if sprite.hasCompleteFrames(sprite.anims[name]) {
                    unit.activeAnimName = "ATTACK\(clip)"
                }
            }
        }
        if unit.charged == 1 && !isBow, let sprite = getSpriteForUnit(unit) {
            let name = (unit.dir < 2 ? "F." : "B.") + "ATTACK6"
            if sprite.hasCompleteFrames(sprite.anims[name]) {
                unit.activeAnimName = "ATTACK6"
            }
        }
        if let gd = data, CombatEngine.isChargeDash(gd, unit, target, unit.dir),
           let sprite = getSpriteForUnit(unit), sprite.hasExactOrPrefixedAnim("DASH_ATTACK1") {
            unit.activeAnimName = "DASH_ATTACK1"
            if !skipAnim, let anim = sprite.findAnim(unit.activeAnimName, unit.dir) {
                let dur = max(180, JavaMath.round(Float(anim.totalDurationMs) * Float(1.6) / Float(getEffectiveSpeed())))
                let fromX = dashFrom == nil ? unit.mapX : dashFrom![0]
                let fromY = dashFrom == nil ? unit.mapY : dashFrom![1]
                centerCameraOnTile((unit.mapX + fromX) / 2, (unit.mapY + fromY) / 2)
                dashPresentation = DashPresentation(unit, nowMs, dur, fromX, fromY)
                return dur
            }
        }
        return 0
    }

    /// Java `bowAimClip`: 0 = straight shot, 1 = lob (target or any sampled tile is raised by more than 16 px relative to the archer).
    func bowAimClip(_ x1: Int, _ y1: Int, _ x2: Int, _ y2: Int) -> Int {
        guard let map = currentMap else { return 0 }
        let h0 = map.getTileHeight(x1, y1)
        if abs(map.getTileHeight(x2, y2) - h0) * 8 > 16 { return 1 }
        let n = bowSampleCount(x1, y1, x2, y2)
        let f = Float(n)
        let dx = Float(x2 - x1) / f
        let dy = Float(y2 - y1) / f
        var fx = Float(x1)
        var fy = Float(y1)
        for _ in 0..<n {
            let rx = GameEngine.roundHalfAway(fx)
            let ry = GameEngine.roundHalfAway(fy)
            if map.inBounds(rx, ry) && abs(map.getTileHeight(rx, ry) - h0) * 8 > 16 { return 1 }
            fx += dx
            fy += dy
        }
        return 0
    }

    func bowSampleCount(_ x1: Int, _ y1: Int, _ x2: Int, _ y2: Int) -> Int {
        let dx = x2 - x1
        let dy = y2 - y1
        let flat = Float(Double(dx * dx + dy * dy).squareRoot())
        let h = (abs((currentMap?.getTileHeight(x2, y2) ?? 0) - (currentMap?.getTileHeight(x1, y1) ?? 0)) * 8) >> 5
        let len = Float(Double(flat * flat + Float(h * h)).squareRoot())
        return max(11, min(255, Int(Double(len) * 2.3)))
    }

    static func roundHalfAway(_ f: Float) -> Int {
        let i = Int(f)
        if abs(f - Float(i)) >= 0.5 { return i + (f > 0 ? 1 : -1) }
        return i
    }

    /// Java `startArrowFlight`: returns the wait (impact offset + flight time) in ms, or -1 when this attack is not a visible bow shot.
    func startArrowFlight(_ unit: Unit, _ target: Unit, _ nowMs: Int64, _ skipAnim: Bool) -> Int {
        arrowFlight = nil
        guard let gd = data, !skipAnim, let item = gd.getItem(unit.equipWeapon), item.category == 0, item.specialParam1 == 3 else { return -1 }
        let sprite = getSpriteForUnit(unit)
        let anim = sprite?.findAnim(unit.activeAnimName, unit.dir)
        let impact = anim != nil ? max(0, anim!.impactMs) : 0
        var f = ArrowFlight()
        f.fromX = unit.mapX; f.fromY = unit.mapY
        f.toX = target.mapX; f.toY = target.mapY
        f.dir = unit.dir
        f.lob = unit.activeAnimName == "ATTACK2"
        f.startMs = nowMs + Int64(impact)
        f.durationMs = bowSampleCount(unit.mapX, unit.mapY, target.mapX, target.mapY) * 30
        arrowFlight = f
        return impact + f.durationMs
    }

    func finishPlayerPhysicalFollowup(_ unit: Unit, _ target: Unit, _ primary: CombatEngine.ActionResult,
                                      _ results: [CombatEngine.ActionResult], _ exp: Int) {
        let levelMessages = awardExpWithWindow(unit, exp)
        unit.activeAnimName = "STAND"
        unit.animLoop = true
        for r in results {
            if r.killed {
                _ = handleEnemyDeathDrop(r.target)
            } else if r.target.isAlive() {
                r.target.activeAnimName = "STAND"
                r.target.animLoop = true
            }
        }
        if !levelMessages.isEmpty {
            // Android v1.0.31: show every level-up message (incl. "…를 배웠다!"), not just the first.
            showBanner(levelMessages.joined(separator: "  ·  "), levelMessages.count > 1 ? 3000 : 2000)   // LEVELUP.WAV: updateExpWindowSfx
        }
        afterUnitCombatAction(unit, target, primary.killed, false, !levelMessages.isEmpty)
    }

    // MARK: - combat result scheduling

    func schedulePlayerCombatResults(_ results: [CombatEngine.ActionResult], _ atMs: Int64, _ skipAnim: Bool,
                                     _ then: @escaping () -> Void) {
        animResumeAtMs = atMs
        if skipAnim {
            pendingAnimCallback = then
        } else {
            pendingAnimCallback = { [weak self] in
                guard let self = self else { return }
                let popupMs = self.showCombatResults(results)
                if popupMs == 0 {
                    then()
                } else {
                    self.animResumeAtMs = self.currentNowMs() + Int64(popupMs)
                    self.pendingAnimCallback = then
                }
            }
        }
    }

    @discardableResult
    func showCombatResults(_ results: [CombatEngine.ActionResult]) -> Int {
        var longest = 0
        for r in results {
            longest = max(longest, showCombatPopup(r.target, r))
        }
        return longest
    }

    // MARK: - magic cast

    /// Android v1.0.31: MAGIC.DAT +0x2e holds the cast sound number; the generic "magic" fallback is
    /// MAGIC01 (Flame Burst's sound), so a slime's 라라바이 sounded like Flame Burst.
    /// Android v1.0.49: #24 라라바이 has sfxId 0 in both FT1 & FT2 (magic00.wav does not exist); play
    /// the gentle wind/status cue magic11 (shared by Haste/Mute) so sleep magic stays audible.
    func playMagicCastWav(_ magic: GameData.MagicDef) {
        if !magic.wavName.isEmpty {
            playWav(magic.wavName, false)
        } else if magic.id == 24 {
            playWav("magic11", false)
        }
    }

    func executePlayerMagicCast(_ unit: Unit, _ magic: GameData.MagicDef, _ x: Int, _ y: Int) {
        actionInProgressUnit = unit
        clearHighlights()
        // Android v1.0.50: a hostile magic cast also triggers the boss encounter event (battle99 etc.
        // -> boss BGM 12), like a physical attack already did.
        if !magic.isHealingOrSupport() && currentMap != nil {
            for mt in combat.collectMagicTargets(currentMap, unit, magic, x, y, units) {
                if mt.isAlive() && unit.isHostileTo(mt) {
                    lastCombatAttacker = unit
                    lastCombatDefender = mt
                    if startBattleEncounter(mt.unitId, unit, mt, { [weak self] in
                        self?.startPlayerMagicCast(unit, magic, x, y)
                    }) {
                        return
                    }
                    break
                }
            }
        }
        startPlayerMagicCast(unit, magic, x, y)
    }

    private func startPlayerMagicCast(_ unit: Unit, _ magic: GameData.MagicDef, _ x: Int, _ y: Int) {
        let now = currentNowMs()
        let speed = max(1, getEffectiveSpeed())
        // Android v1.0.53: caster-centered ring (aoeType 3, e.g. FT1 T.T. Order #31) and map-wide
        // (aoeType 4) spells have no target direction — preserve the player's chosen facing; a
        // fixed-front boss also keeps dir 0. (v1.0.31 already kept facing on the caster's own tile.)
        if (x != unit.mapX || y != unit.mapY)
            && magic.aoeType != 3 && magic.aoeType != 4
            && !unit.hasFixedFrontFacing(isFt2()) {
            unit.dir = Pathfinder.calcDirection(unit.mapX, unit.mapY, x, y)
        }
        unit.activeAnimName = "CAST1A"
        unit.animLoop = false
        unit.animStartMs = now
        playMagicCastWav(magic)
        let usesBattleRandom = SpellEffectSequence.usesBattleRandom(isFt2(), magic.id)
        let skip = config.skipAllyBattleAnim
        if !usesBattleRandom {
            startSpellEffect(magic, unit, x, y, now, skip ? 260 : GameEngine.effectNoLimit)
        }
        state = .battleAnim
        animResumeAtMs = now + Int64(skip ? 90 : 260 / speed)
        pendingAnimCallback = { [weak self] in
            self?.resolvePlayerMagicCast(magic, unit, x, y, usesBattleRandom)
        }
    }

    func resolvePlayerMagicCast(_ magic: GameData.MagicDef, _ unit: Unit, _ x: Int, _ y: Int, _ startEffectNow: Bool) {
        guard let data = data else { return }
        let now = currentNowMs()
        let skip = config.skipAllyBattleAnim
        let dragonTargets = captureDragonTargets(magic, skip)
        FtLog.shared.i("magic", "플레이어 마법 시전: \(logUnit(unit)) -> \(logMagic(magic)) 대상타일=(\(x),\(y)) 연출생략=\(skip) 이펙트시작=\(startEffectNow)")
        let results = combat.executeMagic(currentMap, data, unit, magic, x, y, units, cheats)
        FtLog.shared.i("magic", "마법 결과 \(results.count)건: " + results.map { r in "\(logUnit(r.target)) 피해\(r.damage) 빗나감\(r.missed) 사망\(r.killed) 메모[\(r.note)]" }.joined(separator: " | "))
        if startEffectNow {
            startSpellEffect(magic, unit, x, y, now, skip ? 260 : GameEngine.effectNoLimit)
        }
        let impact: () -> Void = { [weak self] in
            self?.presentPlayerSpellImpact(unit, magic, results, skip)
        }
        if !scheduleDragonImpact(dragonTargets, impact) {
            impact()
        }
    }

    /// Android v1.0.37/38: EXP follows the original's result codes. A 0-HP heal (Aid 22 / Earth 32 /
    /// Healing 40, and Summon Elysia 47 with nothing to cure) earns nothing, but status-cure,
    /// levitate and enemy status spells (#2/#10/#13/#23/#24/#28/#31/#35/#45/#52/#82) award the
    /// decaying support EXP (7, 3, 1...) on MISS as well as on success.
    static func spellResultEarnsExp(missed: Bool, grantsSupportExpOnMiss: Bool) -> Bool {
        !missed || grantsSupportExpOnMiss
    }

    func presentPlayerSpellImpact(_ unit: Unit, _ magic: GameData.MagicDef, _ results: [CombatEngine.ActionResult], _ skipAnim: Bool) {
        guard let data = data else { return }
        let now = currentNowMs()
        let speed = max(1, getEffectiveSpeed())
        lastCombatAttacker = unit
        var focus: Unit? = nil
        var focusKilled = false
        var hostileHit = false
        var hostileKilled = false
        var supportIndex = 0
        var expGain = 0
        var anyKilled = false
        for r in results {
            if !r.missed && (r.damage > 0 || r.killed) && unit.isHostileTo(r.target) {
                hostileKilled = hostileKilled || r.killed
                hostileHit = true
            }
            if skipAnim {
                showCombatPopup(r.target, r)
            }
            let support = r.usesSupportExp || magic.isHealingOrSupport() || !unit.isHostileTo(r.target)
            if GameEngine.spellResultEarnsExp(missed: r.missed, grantsSupportExpOnMiss: r.grantsSupportExpOnMiss) {
                var halvings = 0
                if support {
                    halvings = supportIndex
                    supportIndex += 1
                }
                expGain += combat.calculateExpGain(data, unit, r.target, max(0, r.damage), r.killed, support, halvings, cheats)
            }
            if focus == nil || r.killed || r.target.isBossOrNamed(data) {
                lastCombatDefender = r.target
                focus = r.target
                focusKilled = r.killed
            }
            if r.killed {
                startUnitDeathFade(r.target, now, skipAnim)
                anyKilled = true
            } else if r.damage > 0 {
                r.target.hitFlashUntilMs = now + 220
                r.target.activeAnimName = "DAMAGE"
                r.target.animLoop = false
                r.target.animStartMs = now
            }
        }
        if hostileHit {
            playCombatImpact(hostileKilled, now)
        }
        if anyKilled {
            playWav("death", false)
        }
        let exp = min(999, expGain)
        let healing = magic.isHealingOrSupport()
        var endMs = now + (skipAnim ? 160 : Int64((anyKilled ? 540 : 400) / speed))
        if !skipAnim {
            endMs = max(endMs, activeEffectEndMs)
        }
        let focusUnit = focus
        let killed = focusKilled
        schedulePlayerCombatResults(results, endMs, skipAnim) { [weak self] in
            self?.finishPlayerSpellFollowup(unit, exp, results, focusUnit, killed, healing)
        }
    }

    func finishPlayerSpellFollowup(_ unit: Unit, _ exp: Int, _ results: [CombatEngine.ActionResult], _ focus: Unit?,
                                   _ focusKilled: Bool, _ healing: Bool) {
        let levelMessages = awardExpWithWindow(unit, exp)
        clearBattleEffect()
        unit.activeAnimName = "STAND"
        unit.animLoop = true
        for r in results {
            if r.target.isAlive() {
                r.target.activeAnimName = "STAND"
                r.target.animLoop = true
            } else if r.killed {
                _ = handleEnemyDeathDrop(r.target)
            }
        }
        if !levelMessages.isEmpty {
            // Android v1.0.31: show every level-up message (incl. "…를 배웠다!"), not just the first.
            showBanner(levelMessages.joined(separator: "  ·  "), levelMessages.count > 1 ? 3000 : 2000)   // LEVELUP.WAV: updateExpWindowSfx
        }
        afterUnitCombatAction(unit, focus, focusKilled, healing, !levelMessages.isEmpty)
    }

    // MARK: - FT2 dragon spells (19, 26): the HP change is held back until the screen-wide clip reaches its impact

    final class SpellTargetState {
        let hp: Int
        let recovery: Int
        let status: Int
        let unit: Unit

        init(_ unit: Unit) {
            self.unit = unit
            hp = unit.curHp
            status = unit.status
            recovery = unit.aiState
        }

        func apply() {
            unit.curHp = hp
            unit.status = status
            unit.aiState = recovery
        }
    }

    func captureDragonTargets(_ magic: GameData.MagicDef, _ skipAnim: Bool) -> [SpellTargetState] {
        let delayedSpell = isFt2() ? (magic.id == 19 || magic.id == 26) : (magic.id == 61)
        if skipAnim || !delayedSpell { return [] }
        var out: [SpellTargetState] = []
        for u in units {
            if let u = u, u.isAlive(), u.visible { out.append(SpellTargetState(u)) }
        }
        return out
    }

    func scheduleDragonImpact(_ captured: [SpellTargetState], _ then: @escaping () -> Void) -> Bool {
        let isDeathFault = activeSpellSequence?.isDeathFault ?? false
        guard !captured.isEmpty else { return false }
        if !isDeathFault && (activeEffectOpeningDelayMs == 0 || activeEffectClip == nil) { return false }
        var after: [SpellTargetState] = []
        for s in captured {
            let u = s.unit
            if u.curHp != s.hp || u.status != s.status || u.aiState != s.recovery {
                after.append(SpellTargetState(u))
                s.apply()
            }
        }
        let sp = Int64(max(1, activeEffectSpeed))
        if isDeathFault {
            // FT1 0x413d79..0x413df4: damage is applied after the 4000ms map-splitting sequence.
            animResumeAtMs = activeEffectEndMs
        } else if let clip = activeEffectClip {
            animResumeAtMs = activeEffectStartMs + (Int64(activeEffectOpeningDelayMs + clip.totalDurationMs) + sp - 1) / sp
        }
        pendingAnimCallback = {
            for s in after { s.apply() }
            then()
        }
        if state == .battleEnemy {
            enemyStepPhase = 28
        }
        return true
    }

    // MARK: - consumables

    public func usePartyConsumable(_ unit: Unit?, _ target: Unit?, _ bagIndex: Int) -> CombatEngine.ActionResult? {
        guard let data = data, target != nil, bagIndex >= 0, bagIndex < bagItemIds.count, bagItemCounts[bagIndex] > 0,
              let item = data.getItem(bagItemIds[bagIndex]), item.category == 3 else { return nil }
        consumePartyBagSlot(bagIndex)
        let result = combat.executeConsumableItem(data, unit, target, item)
        let magic = item.specialMagicId > 0 ? data.getMagic(item.specialMagicId) : nil
        playWav(magic == nil ? "heal" : magic!.wavName, false)
        return result
    }

    public func sheetItemBlockedReason(_ unit: Unit?) -> String? {
        guard let u = unit, state == .battlePlayer, !cheats.infiniteActions, u.isPlayerControlled(), u.isAlive(),
              isUnitOnBattleMap(u) else { return nil }
        if u.isPlayerUncontrollableStatus() { return "상태이상 중에는 행동할 수 없습니다" }
        return u.canAct ? nil : "이미 행동이 끝난 유니트입니다"
    }

    public func useConsumableFromSheet(_ unit: Unit?, _ bagIndex: Int) -> CombatEngine.ActionResult? {
        if sheetItemBlockedReason(unit) != nil { return nil }
        var inBattle = false
        if let u = unit, state == .battlePlayer, u.isPlayerControlled(), u.isAlive(), isUnitOnBattleMap(u) { inBattle = true }
        let result = usePartyConsumable(unit, unit, bagIndex)
        if let r = result, inBattle {
            actionInProgressUnit = unit
            ui?.closeAllOverlays()
            showCombatPopup(unit, r)
            finishUnitTurn(unit)
        }
        return result
    }

    func isUnitOnBattleMap(_ unit: Unit) -> Bool {
        for u in units where u === unit { return unit.visible }
        return false
    }

    func executePlayerUseItem(_ unit: Unit?, _ target: Unit?, _ bagIndex: Int) {
        guard let result = usePartyConsumable(unit, target, bagIndex) else { return }
        actionInProgressUnit = unit
        clearHighlights()
        showCombatPopup(target, result)
        if let u = unit, u.isPlayerControlled(), u.isAlive(), state == .battlePlayer {
            beginPostActionFacing(u)
        } else {
            finishUnitTurn(unit)
        }
    }
}
