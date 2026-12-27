// GameEngine drop 8 (step 4c-9): per-frame `update` / `render`, ally cycling, equipment moves, fast-forward flags.
// Port of the matching members of GameEngine (APK v1.0.66).
//
// jadx notes:
//  * `update` switches on `$SwitchMap$...MasterState`: 1 = EVENT, 2 = BATTLE_ANIM, 3 = BATTLE_ENEMY, 4 = STORY_SCROLL
//    (verified in AnonymousClass1's static initializer; jadx mislabels the cases with Unit.STATUS_* constants).
//  * `cycleActiveAlly` is the bridge method jadx renamed to `m21lambda$cycleActiveAlly$28$...`; `focusNextUnactedAlly`
//    is what `GameEngine$$ExternalSyntheticLambda15` runs.
//  * Frame delta: `min(0.1f, max(0.001f, (now - lastTick) / 1000f))` - float seconds, long millisecond difference.
//
// The caller (the app's display link) calls `update(now)` and then `render(canvas, now)` once per frame.

import Foundation

extension GameEngine {
    // MARK: - fast-forward / held inputs

    public func isFastForwardActive() -> Bool { fastForwardHeld || config.gameSpeed > 1 }
    public func isR2FastForwardHeld() -> Bool { fastForwardHeld }

    public func clearHeldInputs() {
        fastForwardHeld = false
        stickCamDx = 0
        stickCamDy = 0
    }

    public func isExpWindowVisible(_ nowMs: Int64) -> Bool {
        ((ui?.isExpAckOpen ?? false) || expWindowUntilMs > nowMs) && isInBattleState()
    }

    // MARK: - equipment (unit sheet)

    public func equipItemFromUnitBag(_ unit: Unit?, _ slot: Int) -> Bool {
        guard let unit = unit, let data = data, slot >= 0, slot < 4 else { return false }
        let itemId = unit.bag[slot]
        guard itemId > 0, let item = data.getItem(itemId), item.category != 3 else { return false }
        if !item.canUnitEquip(unit.unitId) {
            showBanner("이것은 장비할 수 없습니다", 1400)
            return false
        }
        let previous: Int
        if item.category == 0 {
            previous = unit.equipWeapon
            unit.equipWeapon = itemId
        } else if item.category == 1 {
            previous = unit.equipArmor
            unit.equipArmor = itemId
        } else if unit.equipAcc1 == 0 {
            unit.equipAcc1 = itemId
            previous = 0
        } else if unit.equipAcc2 == 0 {
            unit.equipAcc2 = itemId
            previous = 0
        } else {
            previous = unit.equipAcc1
            unit.equipAcc1 = itemId
        }
        unit.bag[slot] = previous
        playWav("click", false)
        return true
    }

    /// slot: 0 weapon, 1 armor, 2 / 3 accessories.
    public func unequipSlot(_ unit: Unit?, _ slot: Int) -> Bool {
        guard let unit = unit else { return false }
        let itemId: Int
        switch slot {
        case 0: itemId = unit.equipWeapon
        case 1: itemId = unit.equipArmor
        case 2: itemId = unit.equipAcc1
        case 3: itemId = unit.equipAcc2
        default: itemId = 0
        }
        if itemId <= 0 { return false }
        if !unit.addToBag(itemId) {
            showBanner("소지품 칸이 가득 찼습니다.", 1400)
            return false
        }
        switch slot {
        case 0: unit.equipWeapon = 0
        case 1: unit.equipArmor = 0
        case 2: unit.equipAcc1 = 0
        case 3: unit.equipAcc2 = 0
        default: break
        }
        playWav("click", false)
        return true
    }

    // MARK: - ally cycling

    /// Jumps the cursor to the next ally that can still move or act. Returns false when nothing happened.
    @discardableResult
    public func focusNextUnactedAlly() -> Bool {
        if state != .battlePlayer { return false }
        if hasPlannedPlayerMove() {
            commitPlayerMove(nil) { [weak self] in _ = self?.focusNextUnactedAlly() }
            return true
        }
        if battleSub != .idle {
            clearHighlights()
            selectedUnit = nil
            battleSub = .idle
        }
        var ready: [Unit] = []
        for i in 0..<10 {
            if let u = units[i], u.isPlayerControlled(), u.visible, u.isAlive(), !u.isPlayerUncontrollableStatus(), (u.canMove || u.canAct) {
                ready.append(u)
            }
        }
        if ready.isEmpty {
            playWav("cancel", false)
            showBanner(isFt2() ? "행동 가능한 유니트는 남아있지 않습니다" : "행동할 수 있는 유니트는 남아있지 않습니다", 1500)
            return false
        }
        var index = -1
        for (i, u) in ready.enumerated() where u.mapX == cursorX && u.mapY == cursorY { index = i; break }
        let next = ready[(index + 1) % ready.count]
        cursorX = next.mapX
        cursorY = next.mapY
        panCameraToTile(cursorX, cursorY, 200)
        playWav("click", false)
        return true
    }

    /// Shoulder-button cycling (delta = +1 / -1). Falls back to every living ally when nobody has actions left.
    public func cycleActiveAlly(_ delta: Int) {
        if state != .battlePlayer { return }
        if hasPlannedPlayerMove() {
            commitPlayerMove(nil) { [weak self] in self?.cycleActiveAlly(delta) }
            return
        }
        if battleSub != .idle {
            clearHighlights()
            selectedUnit = nil
            battleSub = .idle
        }
        var ready: [Unit] = []
        var living: [Unit] = []
        for i in 0..<10 {
            if let u = units[i], u.isPlayerControlled(), u.visible, u.isAlive() {
                living.append(u)
                if !u.isPlayerUncontrollableStatus() && (u.canMove || u.canAct) { ready.append(u) }
            }
        }
        let list = ready.isEmpty ? living : ready
        if list.isEmpty { return }
        var index = -1
        for (i, u) in list.enumerated() where u.mapX == cursorX && u.mapY == cursorY { index = i; break }
        // Java: ((i3 + delta) + size) % size - the sum is always >= 0 for |delta| <= size
        let target = list[index < 0 ? 0 : (((index + delta) % list.count) + list.count) % list.count]
        cursorX = target.mapX
        cursorY = target.mapY
        panCameraToTile(cursorX, cursorY, 200)
        playWav("click", false)
    }

    // MARK: - frame update

    /// Settings can change from the launcher, the in-game menu or a preference import; checking once per frame keeps the audio in sync
    /// wherever the change came from (three Int compares).
    func pushMixLevelsIfChanged() {
        if config.bgmLevel == appliedBgmLevel && config.sfxLevel == appliedSfxLevel && config.voiceLevel == appliedVoiceLevel { return }
        appliedBgmLevel = config.bgmLevel
        appliedSfxLevel = config.sfxLevel
        appliedVoiceLevel = config.voiceLevel
        platform.audio.setMixLevels(bgm: Float(appliedBgmLevel) / 100, sfx: Float(appliedSfxLevel) / 100,
                                    voice: Float(appliedVoiceLevel) / 100)
    }

    public func update(_ now: Int64) {
        lastUpdateNowMs = now
        FtLog.shared.heartbeat()
        if state == .battlePlayer { restoreCuredAllies() }
        if ftLastLoggedState != state || ftLastLoggedSub != battleSub { logStateChange() }
        pushMixLevelsIfChanged()
        if lastTickMs == 0 { lastTickMs = now }
        let dt = min(0.1 as Float, max(0.001 as Float, Float(now - lastTickMs) / 1000.0))
        lastTickMs = now
        updateBgmFade(now)
        playUnitAnimationSfx(now)
        playEffectClipSfx(now)
        updateExpWindowSfx(now)
        if (abs(stickCamDx) > 0.12 || abs(stickCamDy) > 0.12) && isInBattleState() && !(ui?.hasOverlay() ?? false) {
            panCameraBy(stickCamDx * 360.0 * dt, stickCamDy * 360.0 * dt)
        }
        updateEventCameraScroll(now)

        if camPanning {
            let raw: Float = camPanDurMs > 0 ? min(1.0, Float(now - camPanStartMs) / Float(camPanDurMs)) : 1.0
            let eased = raw * raw * (3.0 - (2.0 * raw))                    // smoothstep
            camX = camPanFromX + ((camTargetX - camPanFromX) * eased)
            camY = camPanFromY + ((camTargetY - camPanFromY) * eased)
            clampCamera()
            if raw >= 1.0 { camPanning = false }
        }

        let speed = getEffectiveSpeed()
        let speedF = Float(speed)
        if fading {
            let step = fadeSpeed * dt * speedF
            if fadeToBlack {
                fadeAlpha = min(1.0, fadeAlpha + step)
                if fadeAlpha >= 1.0 { fading = false }
            } else {
                fadeAlpha = max(0.0, fadeAlpha - step)
                if fadeAlpha <= 0.0 && whiteFlash <= 0.005 { fading = false }
            }
        }
        let palStep = palSpeed * dt * speedF
        palR = Self.stepToward(palR, palTargetR, palStep)
        palG = Self.stepToward(palG, palTargetG, palStep)
        palB = Self.stepToward(palB, palTargetB, palStep)
        whiteFlash = Self.stepToward(whiteFlash, whiteFlashTarget, whiteFlashSpeed * dt * speedF)

        for u in units {
            if let u = u, u.isActive(), abs(u.spriteAlpha - u.spriteAlphaTarget) > 0.005 {
                u.spriteAlpha = Self.stepToward(u.spriteAlpha, u.spriteAlphaTarget, u.spriteAlphaSpeed * dt * speedF)
            }
        }

        for u in units {
            guard let u = u, u.isWalking else { continue }
            if updateFlight(u, dt * 1000 * speedF, now) { continue }
            // Android v1.0.12: battle moves take one RUN1/RUN2 clip per tile like the original (FT1: 2 frames x 80 ms = 160 ms),
            // so each clip's footstep marker lands on its own tile. Event walks keep 200 ms.
            // Android v1.0.49 sibling: FT2 flyers cruise as FLY, so their tile time must use the
            // FLY stride too (battleStepMs already knows it; RUN-only left flyers at a flat 200 ms).
            let tileMs: Float = (u.battleRun && (u.activeAnimName == "RUN" || u.activeAnimName == "FLY"))
                ? Float(battleStepMs(u)) / battleRunRate() : 200
            u.walkProgress += dt * (1000 / tileMs) * speedF
            while u.isWalking && u.walkProgress >= 1.0 {
                let carry = u.walkProgress - 1.0
                beginNextWalkStep(u)
                if u.isWalking { u.walkProgress = carry }
            }
            if currentMap != nil && (state == .battleAnim || state == .battleEnemy)
                && (u === selectedUnit || u === activeEnemyUnit) {
                keepTileInView(u.mapX, u.mapY)
            }
        }

        popups.removeAll { now - $0.startMs >= $0.durationMs }
        if activeEffectApd != nil && now >= activeEffectEndMs { clearBattleEffect() }

        switch state {
        case .event:
            eventVm.update(now)
        case .battleAnim:
            let anyWalking = units.contains { $0?.isWalking ?? false }
            if !anyWalking && now >= animResumeAtMs, let callback = pendingAnimCallback {
                pendingAnimCallback = nil
                callback()
            }
        case .battleEnemy:
            stepEnemyTurn(now)
        case .storyScroll:
            storyScrollY += dt * speedF * 34.0
        default:
            break
        }
    }

    // MARK: - frame render

    public func render(_ canvas: UiCanvas, _ now: Int64) {
        if state == .title {
            renderer.renderTitle(titleBmp, fade: fadeAlpha)
        } else if state == .town {
            let tod = max(0, min(2, townTimeOfDay))
            var shown = 0
            if config.townShowPlaces {
                for i in 0..<GameData.FT2_TOWN_SPOTS.count where isTownSpotAvailable(i) { shown |= 1 << i }
            }
            renderer.renderTown(townBaseBmps[tod], townOverlayBmps[tod], isTownSpotAvailable(townHoverSpot) ? townHoverSpot : -1,
                                shownSpots: shown, fade: fadeAlpha)
        } else if state == .event && !eventVm.activeCgLayers.isEmpty {
            renderer.renderCgLayers(eventVm.activeCgLayers, palR, palG, palB, whiteFlash, fadeAlpha)
        } else if state == .event && (eventVm.activeCgBg != nil || eventVm.activeCg != nil) {
            renderer.renderCompositeCg(eventVm.activeCgBg, eventVm.activeCg, eventVm.activeCgName, eventVm.activeCgPanT,
                                       palR, palG, palB, whiteFlash, fadeAlpha)
        } else if state != .launcher && state != .storyScroll {
            renderer.renderBattlefield(self, now)
        } else {
            renderer.clear(argb(-16117990))
        }
        ui?.render(canvas, now)
    }
}
