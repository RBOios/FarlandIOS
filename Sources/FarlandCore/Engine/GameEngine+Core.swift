// GameEngine, part 1 (step 4c-2): sources, launch/close, visual effects, haptics, town, save/load, camera, fade, bgm, small helpers.
// Source: GameEngine.java lines ~278-1100 and ~2231-2450 of APK v1.0.57.

import Foundation

extension GameEngine {
    // MARK: - small queries

    public func getDashPresentation(_ nowMs: Int64) -> DashPresentation? {
        guard isInBattleState(), let dash = dashPresentation, nowMs >= dash.startMs, dash.progress(nowMs) < 1.0,
              dash.attacker.activeAnimName == "DASH_ATTACK1" else { return nil }
        return dash
    }

    public func setPhysicalGamepadConnected(_ connected: Bool) {
        if physicalGamepadConnected == connected { return }
        physicalGamepadConnected = connected
        if connected {
            showBanner("물리 게임패드 연결 — 패드 + 화면터치 동시 모드", 2200)
            return
        }
        showBanner(config.virtualGamepadEnabled ? "물리 패드 해제 — 가상패드 모드" : "물리 패드 해제 — 화면터치 모드", 2000)
    }

    public func isVirtualPadModeActive() -> Bool { config.virtualGamepadEnabled && !physicalGamepadConnected }
    public func isWorldTouchAllowed() -> Bool { !config.virtualGamepadEnabled || physicalGamepadConnected }

    public func isFt2() -> Bool { vfs != nil && vfs!.version == .ft2 }

    public func isInBattleState() -> Bool {
        state == .battlePlayer || state == .battleAnim || state == .battleEnemy
    }

    /// Java `getVfs()`/`getData()` return null before a game is launched. EventVm only runs while a game is loaded,
    /// so the `EventVmHost` flavour is non-optional; UI code that needs the nullable value reads `vfs` / `data` directly.
    public func getVfs() -> GameVfs { vfs! }
    public func getData() -> GameData { data! }

    public func getEffectiveSpeed() -> Int {
        let base = max(1, min(3, config.gameSpeed))
        return fastForwardHeld ? max(base, max(2, min(3, config.r2Speed))) : base
    }

    func currentNowMs() -> Int64 { lastTickMs > 0 ? lastTickMs : JavaMath.currentTimeMillis() }

    // MARK: - game sources (Java `File` -> `URL`)

    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private func exists(_ url: URL?) -> Bool {
        guard let url = url else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func restoreSavedSources() {
        // Android v1.0.40: never restore a staged ZIP-extraction tmp folder as the
        // game source (an interrupted unzip may hold the EXE but lack later assets).
        let p1 = platform.getPreference("ft1_path", "")
        let p2 = platform.getPreference("ft2_path", "")
        if !p1.isEmpty && !OrigStagedGamePath.hasStagedComponent(path: p1) {
            _ = registerGameSource(URL(fileURLWithPath: p1), .ft1, false)
        }
        if !p2.isEmpty && !OrigStagedGamePath.hasStagedComponent(path: p2) {
            _ = registerGameSource(URL(fileURLWithPath: p2), .ft2, false)
        }
    }

    public func autoScanDirectories(_ dirs: [URL]?) {
        guard let dirs = dirs else { return }
        for dir in dirs where exists(dir) {
            checkCandidate(dir)
            if isDirectory(dir), let children = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for child in children {
                    let name = child.lastPathComponent
                    // Android v1.0.40: skip the app's staged unzip tmp folders during
                    // discovery (Java MainActivity.isStagedSource).
                    if !name.hasPrefix(".") && name != "port" && name != "src" && name != "saves"
                        && !OrigStagedGamePath.isStagedTmpName(name)
                        && (isDirectory(child) || name.lowercased().hasSuffix(".zip")) {
                        checkCandidate(child)
                    }
                }
            }
        }
    }

    private func checkCandidate(_ url: URL) {
        let probed = GameVfs.probeSource(url)
        if probed == .ft1 && (ft1Source == nil || !exists(ft1Source)) {
            _ = registerGameSource(url, .ft1, true)
        } else if probed == .ft2 {
            if ft2Source == nil || !exists(ft2Source) { _ = registerGameSource(url, .ft2, true) }
        }
    }

    /// The `version` argument is ignored like in Java: the probed version wins.
    @discardableResult
    public func registerGameSource(_ url: URL?, _ version: GameVfs.GameVersion, _ persist: Bool) -> Bool {
        guard let url = url, exists(url) else { return false }
        let probed = GameVfs.probeSource(url)
        if probed == .unknown {
            platform.showToast("유효한 파랜드 택틱스 1 또는 2 데이터(폴더/ZIP)가 아닙니다: " + url.lastPathComponent)
            return false
        }
        setGameSource(url, probed, isDirectory(url), persist)
        return true
    }

    public func restoreDiscoveredSource(_ url: URL, _ version: GameVfs.GameVersion, _ isDir: Bool) {
        if (version == .ft1 && ft1Source == nil) || (version == .ft2 && ft2Source == nil) {
            setGameSource(url, version, isDir, true)
        }
    }

    private func setGameSource(_ url: URL, _ version: GameVfs.GameVersion, _ isDir: Bool, _ persist: Bool) {
        let label = (isDir ? "[폴더] " : "[ZIP] ") + url.lastPathComponent
        if version == .ft1 {
            ft1Source = url
            ft1SourceInfo = label
            if persist { platform.setPreference("ft1_path", url.path) }
            return
        }
        ft2Source = url
        ft2SourceInfo = label
        if persist { platform.setPreference("ft2_path", url.path) }
    }

    // MARK: - launch / close

    @discardableResult
    public func launchGame(_ version: GameVfs.GameVersion) -> Bool {
        let source = version == .ft1 ? ft1Source : ft2Source
        guard let source = source, exists(source) else {
            platform.showToast((version == .ft1 ? "파랜드 택틱스 1" : "파랜드 택틱스 2") + " 데이터 폴더 또는 ZIP 파일을 먼저 지정해 주세요.")
            return false
        }
        closeActiveGame()
        do {
            let opened = try GameVfs(source: source, cacheDir: platform.cacheDir)
            vfs = opened
            if opened.version == .unknown {
                opened.close()
                vfs = nil
                platform.showToast("게임 데이터를 인식할 수 없습니다.")
                return false
            }
            data = GameData.load(opened, hard: config.hardModeFt1, newData: config.newDataFt2)
            combat.resetRandom()
            resetCampaignState()
            if let bytes = opened.readDecompressed("bmp/title.bmp") { titleBmp = BmpImage.decode(bytes) } else { titleBmp = nil }
            if isFt2() { loadTownBitmaps() }
            state = .title
            FtLog.shared.i("game", "게임 데이터 로드 완료: \(version) (hardFt1=\(config.hardModeFt1) newDataFt2=\(config.newDataFt2))")
            ui?.onEnterTitle()
            startFade(false, 12)
            playBgm(0)
            return true
        } catch {
            FtLog.shared.e("game", "게임 로드 실패: \(error)")
            platform.showToast("게임 로드 실패: \(error.localizedDescription)")
            closeActiveGame()
            return false
        }
    }

    public func returnToLauncher() {
        FtLog.shared.i("game", "런처로 돌아가기")
        closeActiveGame()
        state = .launcher
        if platform.onReturnToLauncher() { return }      // latest APK: the host handled the return (Android finishes the activity)
        ui?.onEnterLauncher()
    }

    public func closeActiveGame() {
        clearPendingCombat()
        bgmFadeDurationMs = 0
        platform.audio.stopAll()
        eventVm.stop()
        spriteCache.removeAll()
        faceCache.removeAll()
        currentMap = nil
        enemyRange = nil
        titleBmp = nil
        for i in 0..<3 {
            townBaseBmps[i] = nil
            for k in 0..<4 { townOverlayBmps[i][k] = nil }
        }
        if let v = vfs {
            v.close()
            vfs = nil
        }
        data = nil
        currentBgmId = -1
        banner.text = nil
        banner.endMs = 0
        popups.removeAll()
        clearHighlights()
        resetVisualEffectsImmediate()
    }

    // MARK: - visual effects

    public func resetVisualEffectsImmediate() {
        fadeAlpha = 0
        fading = false
        fadeToBlack = false
        palB = 1.0; palG = 1.0; palR = 1.0
        palTargetB = 1.0; palTargetG = 1.0; palTargetR = 1.0
        ft2MapPaletteDimmed = false
        ft2BlackoutMode = 0
        ft1EventPaletteDimmed = false
        whiteFlashTarget = 0
        whiteFlash = 0
        screenShakeEndMs = 0
        screenShakeAmp = 0
        combatShakeEndMs = 0
        for case let u? in units {
            u.spriteAlpha = 1.0
            u.spriteAlphaTarget = 1.0
        }
    }

    public func setPaletteTint(_ r: Float, _ g: Float, _ b: Float, _ speed: Float) {
        ft2MapPaletteDimmed = false
        ft1EventPaletteDimmed = false
        palTargetR = max(Float(0.0), min(Float(1.6), r))
        palTargetG = max(Float(0.0), min(Float(1.6), g))
        palTargetB = max(Float(0.0), min(Float(1.6), b))
        palSpeed = max(Float(0.5), speed)
        if speed >= 50.0 {
            palR = palTargetR
            palG = palTargetG
            palB = palTargetB
        }
        // Android v1.0.6: in the PC game (FT.EXE 0x41be9a / 0x442005) fading the palette to any visible tint replaces a black
        // fade-out (OP 0x03) without an OP 0x02. EVENT04 / EVENT05 open the Valgaran-Kaiser and Kassim-Nora flashbacks this way;
        // without it the fade alpha stayed at 1.0 and only the dialogue box was visible over a black screen.
        if (palTargetR > 0.01 || palTargetG > 0.01 || palTargetB > 0.01) && (fadeAlpha > 0 || (fading && fadeToBlack)) {
            fadeToBlack = false
            fadeSpeed = palSpeed
            if speed >= 50.0 {
                fadeAlpha = 0
                fading = false
            } else {
                fading = fadeAlpha > 0
            }
        }
        // Android v1.0.7: the same single palette: fading to a visible tint also releases a pending white-out.
        if (palTargetR > 0.01 || palTargetG > 0.01 || palTargetB > 0.01) && (whiteFlash > 0.005 || whiteFlashTarget > 0) {
            whiteFlashTarget = 0
            whiteFlashSpeed = max(whiteFlashSpeed, palSpeed)
            if speed >= 50.0 { whiteFlash = 0 }
        }
    }

    public func resetPaletteTint(_ speed: Float) {
        setPaletteTint(1.0, 1.0, 1.0, speed)
        setWhiteOut(0.0, speed)
    }

    public func dimFt2MapPalette(_ level: Int) {
        setPaletteTint(0.6, 0.6, 0.6, level <= 0 ? 50.0 : Float(24.0) / Float(level))
        ft2MapPaletteDimmed = true
    }

    public func startFt1EventPalette(_ nowMs: Int64) {
        ft1EventPaletteStartMs = nowMs
        ft1EventPaletteSpeed = getEffectiveSpeed()
        ft1EventPaletteDimmed = true
    }

    /// FT.EXE 0x4244D1 / 0x4245B2 water animation mode (1 = flowing water, 2 = waterfall, 0 = none); FT1 only.
    public func getMapWaterAnimMode() -> Int {
        guard let m = currentMap, !isFt2() else { return 0 }
        switch m.mapId {
        case 1, 6, 9, 81, 89, 95: return 1
        case 19: return 2
        default: return 0
        }
    }

    public func getMapWaterAnimMs(_ nowMs: Int64) -> Int { Int(max(Int64(0), nowMs) % 64000) }

    public func getFt1EventPaletteStep(_ nowMs: Int64) -> Int {
        if ft1EventPaletteDimmed {
            return Int(min(Int64(128), (max(Int64(0), nowMs - ft1EventPaletteStartMs) * Int64(ft1EventPaletteSpeed)) / 16))
        }
        return 0
    }

    public func triggerWhiteFlash(_ amount: Float, _ speed: Float) {
        whiteFlash = max(whiteFlash, max(Float(0.0), min(Float(1.0), amount)))
        whiteFlashTarget = 0
        whiteFlashSpeed = max(Float(0.8), speed)
    }

    public func setWhiteOut(_ amount: Float, _ speed: Float) {
        whiteFlashTarget = max(Float(0.0), min(Float(1.0), amount))
        whiteFlashSpeed = max(Float(0.5), speed)
        if speed >= 50.0 { whiteFlash = whiteFlashTarget }
    }

    public func triggerScreenShake(_ amplitude: Int, _ durationMs: Int64) {
        screenShakeAmp = max(1, amplitude)
        screenShakeEndMs = max(screenShakeEndMs, currentNowMs() + durationMs)
    }

    public func playHaptic(_ cue: HapticCue) {
        let strength = config.hapticStrength
        if strength == 0 { return }
        let f: Float = strength == 1 ? 0.55 : (strength == 3 ? 1.28 : 1.0)
        let amplitude = min(255, JavaMath.round(Float(cue.amplitude) * f))
        var duration: Int
        if strength == 1 {
            duration = JavaMath.round(Float(cue.durationMs) * 0.8)
        } else {
            duration = cue.durationMs
            if strength == 3 { duration = JavaMath.round(Float(duration) * 1.2) }
        }
        platform.vibrate(duration, amplitude)
    }

    func playCombatImpact(_ defeat: Bool, _ nowMs: Int64) {
        combatShakeStartMs = nowMs
        combatShakeEndMs = nowMs + Int64(defeat ? 170 : 120)
        combatShakeAmp = defeat ? 5 : 3
        playHaptic(defeat ? .defeat : .hit)
    }

    public func setUnitAlphaFade(_ unit: Unit, _ from: Float, _ to: Float, _ speed: Float) {
        unit.visible = true
        if from >= 0 { unit.spriteAlpha = max(Float(0.0), min(Float(1.0), from)) }
        unit.spriteAlphaTarget = max(Float(0.0), min(Float(1.0), to))
        unit.spriteAlphaSpeed = max(Float(0.5), speed)
        if speed >= 50.0 { unit.spriteAlpha = unit.spriteAlphaTarget }
    }

    private func loadTownBitmaps() {
        guard let v = vfs else { return }
        let base = [0, 10, 20]
        for i in 0..<3 {
            if let b = v.readDecompressed(String(format: "bmp/town%02ld.bmp", base[i])) { townBaseBmps[i] = BmpImage.decode(b) } else { townBaseBmps[i] = nil }
            for k in 0..<4 { townOverlayBmps[i][k] = nil }
            if let b = v.readDecompressed(String(format: "bmp/town%02ld.bmp", base[i] + 3)) { townOverlayBmps[i][0] = BmpImage.decode(b) } else { townOverlayBmps[i][0] = nil }
        }
    }

    // MARK: - campaign / stages / town

    public func startNewGame() {
        resetCampaignState()
        if isFt2() {
            currentStage = 0
            startStage(0, "begin")
        } else {
            currentStage = 1
            startStage(1, "begin")
        }
    }

    public func resetCampaignState() {
        clearPendingCombat()
        resetEventContext()
        currentMap = nil
        enemyRange = nil
        selectedUnit = nil
        checkCompletedTurnAfterEvent = false
        currentStage = 1
        currentTurn = 1
        gold = 200
        episodeTitle = ""
        clearObjective = "적 전멸"
        savedEventLabel = "restart"
        townTimeOfDay = 0
        townAccessMask = 0
        ft2ExtraTail = nil                        // v1.0.57
        for i in 0..<flags.count { flags[i] = 0 }
        for i in 0..<80 {
            bagItemIds[i] = 0
            bagItemCounts[i] = 0
        }
        for i in 0..<50 {
            let u = Unit()
            u.slotIndex = i
            units[i] = u
        }
        triggeredEvents.removeAll()
    }

    func resetEventContext() {
        eventVm.resetCampaign()
        eventScrollNextMs = 0
        camPanning = false
        lastCombatAttacker = nil
        lastCombatDefender = nil
    }

    func clearPendingCombat() {
        discardPlannedMove()
        dashPresentation = nil
        clearBattleEffect()
        resumeCombatAfterEvent = nil
        pendingAnimCallback = nil
        enemyQueue.removeAll()
        activeEnemyUnit = nil
        activeEnemyDecision = nil
        pendingEnemyResults = nil
        enemyStepPhase = 0
    }

    func discardPlannedMove() {
        let preview = plannedPlayerMove
        plannedPlayerMove = nil
        guard let p = preview, p.walked, let u = p.unit else { return }
        u.mapX = p.originX
        u.mapY = p.originY
        u.dir = p.originDir
        u.isWalking = false
        u.walkQueue.removeAll()
        u.activeAnimName = "STAND"
        u.animLoop = true
    }

    func clearBattleEffect() {
        activeEffectApd = nil
        activeEffectClip = nil
        activeSpellSequence = nil
        activeEffectScreenCentered = false
        activeEffectOpeningDelayMs = 0
        activeEffectTargets = []
        activeEffectTiles = []
        activeCasterEffectClip = nil
        activeEffectEndMs = 0
    }

    public func startStage(_ stage: Int, _ label: String?) {
        FtLog.shared.i("stage", "스테이지 시작 stage=\(stage) label=\(label ?? "-")")
        clearPendingCombat()
        checkCompletedTurnAfterEvent = false
        guard let v = vfs, data != nil else { return }
        ui?.closeAllOverlays()
        clearHighlights()
        selectedUnit = nil
        currentStage = stage
        currentTurn = 1
        triggeredEvents.removeAll()
        popups.removeAll()
        if isFt2() && stage == 0 && (label == nil || label!.lowercased() == "town") {
            enterTownMode()
            return
        }
        state = .event
        eventVm.startScript(stage, label ?? "begin")
        if !eventVm.isRunning() { eventVm.startScript(stage, "begin") }
        if !eventVm.isRunning() { eventVm.startScript(stage, "start") }
        if !eventVm.isRunning(), let script = EventScript.load(v, stage, config.voiceMode), let first = script.firstLabel {
            eventVm.startScript(stage, first)
        }
        if !eventVm.isRunning() {
            loadMap(stage)
            if currentMap == nil && isFt2() { loadMap(max(2, stage + 1)) }
            loadStageUnits(stage)
            onEventStartBattle()
        }
    }

    public func warpToStage(_ stage: Int) {
        if isFt2() && stage == 0 {
            enterTownMode()
            return
        }
        var hasParty = false
        for i in 0..<10 where units[i]!.isPlayerControlled() {
            hasParty = true
            break
        }
        if !hasParty { resetCampaignState() }
        startStage(stage, "begin")
        showBanner(data!.getStageTitle(stage) + " (으)로 이동!", 2000)
    }

    public func enterTownMode() {
        FtLog.shared.i("stage", "마을/타이틀 모드 진입")
        clearPendingCombat()
        if !isFt2() {
            state = .title
            ui?.onEnterTitle()
            return
        }
        state = .town
        ft2BlackoutMode = 0
        clearHighlights()
        selectedUnit = nil
        townHoverSpot = -1
        // Android v1.0.6: drop temporary cutscene costumes (Al's blanket / cloak CHAR_01C.APD from Karin's bedroom) on returning to town.
        // Android v1.0.34: also restore party HP/status so status screens after sleeping at the inn
        // (e.g. Stage 3 -> Stage 4) show full HP.
        for i in 0..<10 {
            if let u = units[i], u.isActive() {
                u.spriteSuffix = "a"
                u.customApdName = nil
                u.activeAnimName = "SET"
                u.animLoop = true
                if u.status != Unit.STATUS_CHARM { u.status = Unit.STATUS_NORMAL }
                u.curHp = u.maxHp
                u.curMp = u.maxMp / 2
                u.buffAtk = 0; u.buffDef = 0; u.buffInt = 0; u.buffMdef = 0; u.buffAgi = 0
                u.buffElemFW = 0; u.buffElemWE = 0; u.buffElemLD = 0
                u.charged = 0
            }
        }
        // Android v1.0.50: FT2 Atratt Town theme is BGM(1) (BGM(2) is Game Over / Stage Results!).
        if currentBgmId < 0 { playBgm(1) }
        // Sibling of the Android v1.0.36 OP 0x02 fix: returning to town must not keep a dimmed palette.
        if ft2MapPaletteDimmed { resetPaletteTint(50.0) }
        startFade(false, 12)
    }

    public func triggerTownSpot(_ index: Int) {
        if !isFt2() || !isTownSpotAvailable(index) { return }
        let spot = GameData.FT2_TOWN_SPOTS[index]
        playWav("click", false)
        ui?.closeAllOverlays()
        state = .event
        eventVm.startScript(max(0, currentStage), spot.label)
        if !eventVm.isRunning() { eventVm.startScript(0, spot.label) }
        if !eventVm.isRunning() {
            state = .town
            showBanner(spot.koreanName + ": 현재 볼일이 없습니다.", 1600)
        }
    }

    public func setTownAccess(_ index: Int, _ allowed: Bool) {
        if index < 0 || index >= GameData.FT2_TOWN_SPOTS.count { return }
        let bit = 1 << index
        if !allowed { townAccessMask = (~bit) & townAccessMask } else { townAccessMask = bit | townAccessMask }
    }

    public func isTownSpotAvailable(_ index: Int) -> Bool {
        if index < 0 || index >= GameData.FT2_TOWN_SPOTS.count { return false }
        let bit: Int
        if index < 13 { bit = index + 1 } else { bit = index == 13 ? 0 : 14 }
        return ((1 << bit) & townAccessMask) != 0
    }

    func cycleTownSpot(_ delta: Int) {
        let count = GameData.FT2_TOWN_SPOTS.count
        var idx = (townHoverSpot >= 0 || delta >= 0) ? townHoverSpot : 0
        for _ in 0..<count {
            idx = JavaMath.floorMod(idx + delta, count)
            if isTownSpotAvailable(idx) {
                townHoverSpot = idx
                return
            }
        }
        townHoverSpot = -1
    }

    public func setTownTime(_ time: Int) {
        if time >= 1 && time <= 3 { townTimeOfDay = time - 1 }
    }

    // MARK: - save / load

    @discardableResult
    public func saveGame(_ slot: Int) -> Bool {
        guard let v = vfs, let gd = data else { return false }
        if state != .battlePlayer && state != .town {
            showBanner("전투 중에는 아군 턴에 저장할 수 있습니다.", 1600)
            return false
        }
        if state == .battlePlayer && currentMap == nil { return false }
        if state == .battlePlayer && battleSub == .waitDir {
            showBanner("방향 선택을 마친 뒤 저장해 주세요.", 1600)
            return false
        }
        let sd = SaveData()
        sd.hasCheckpoint = true
        sd.townCheckpoint = state == .town
        for i in 0..<sd.eventVars.count { sd.eventVars[i] = eventVm.vars[i] }
        for e in triggeredEvents { sd.completedEvents.insert(e) }
        sd.stageId = currentStage
        sd.mapId = (sd.townCheckpoint || currentMap == nil) ? -1 : currentMap!.mapId
        sd.turn = currentTurn
        sd.gold = gold
        sd.bgmId = currentBgmId
        sd.episodeComment = episodeTitle.isEmpty ? gd.getStageTitle(currentStage) : episodeTitle
        sd.savedEventLabel = savedEventLabel
        sd.townTimeOfDay = townTimeOfDay
        sd.ft2ExtraTail = ft2ExtraTail                           // v1.0.57
        if isFt2() { sd.townAccessMask = townAccessMask }
        let source = isFt2() ? eventVm.vars : flags
        for i in 0..<flags.count { sd.flags[i] = source[i] }
        for i in 0..<80 {
            sd.bagItemIds[i] = bagItemIds[i]
            sd.bagItemCounts[i] = bagItemCounts[i]
        }
        for i in 0..<50 { sd.units[i] = units[i]! }
        let saveDir = platform.getSaveDir(v.version)
        let ok = sd.saveToSlot(saveDir, slot, v.version)
        let savedSize = GameEngine.logFileSize(SaveData.getSlotFile(saveDir, slot))
        FtLog.shared.log(ok ? .info : .error, "save", "게임 저장 slot=\(slot) 결과=\(ok) 파일=\(SaveData.getSlotFile(saveDir, slot).path) 크기=\(savedSize) stage=\(currentStage) turn=\(currentTurn) state=\(state)")
        if ok {
            playWav("myturn", false)
            showBanner("저장했습니다", 1600)
        } else {
            showBanner("저장에 실패했습니다.", 1800)
        }
        return ok
    }

    @discardableResult
    public func loadGame(_ slot: Int) -> Bool {
        guard let v = vfs, data != nil else { return false }
        let loadDir = platform.getSaveDir(v.version)
        let appFile = SaveData.getSlotFile(loadDir, slot)
        let appSize = GameEngine.logFileSize(appFile)
        let gameSize = v.readDecompressed(String(format: "save/save%02ld.dat", slot))?.count ?? -1
        FtLog.shared.i("save", "게임 불러오기 slot=\(slot) 앱저장폴더파일=\(appFile.path) (\(appSize)B, -1=없음) 게임폴더원본=\(gameSize)B (-1=없음) 삭제표시=\(FileManager.default.fileExists(atPath: SaveData.getDeletedMarker(loadDir, slot).path))")
        guard let sd = SaveData.loadFromSlot(loadDir, v, slot, v.version) else {
            FtLog.shared.w("save", "불러오기 실패: 비어있는 슬롯 slot=\(slot)")
            showBanner("비어있는 슬롯입니다.", 1500)
            return false
        }
        var loadedMap: Fm2Map? = nil
        if sd.hasCheckpoint && !sd.townCheckpoint {
            loadedMap = Fm2Map.load(v, sd.mapId)
            if loadedMap == nil {
                showBanner("저장된 전투 지도를 불러올 수 없습니다.", 1800)
                return false
            }
        }
        ui?.closeAllOverlays()
        resetEventContext()
        resetVisualEffectsImmediate()
        checkCompletedTurnAfterEvent = false
        clearPendingCombat()
        clearHighlights()
        selectedUnit = nil
        currentStage = sd.stageId
        currentTurn = max(1, sd.turn)
        gold = sd.gold
        episodeTitle = sd.episodeComment
        savedEventLabel = sd.savedEventLabel
        ft2ExtraTail = sd.ft2ExtraTail                           // v1.0.57
        if isFt2() && !savedEventLabel.isEmpty && savedEventLabel != "restart" {
            clearObjective = savedEventLabel
        } else {
            clearObjective = "적 전멸"
        }
        var bgm = 2
        townTimeOfDay = max(0, min(2, sd.townTimeOfDay))
        townAccessMask = sd.townAccessMask
        for i in 0..<flags.count { flags[i] = sd.flags[i] }
        for i in 0..<80 {
            bagItemIds[i] = sd.bagItemIds[i]
            bagItemCounts[i] = sd.bagItemCounts[i]
        }
        for i in 0..<50 {
            let u = sd.units[i]
            units[i] = u
            u.slotIndex = i
            u.ft2Unit = isFt2()
        }
        // Android v1.0.53: migrate pre-v1.0.53 saves where a team == 0 guest hero (e.g. FT2 Day 10
        // John uid 23) was stored in slots 10..49 into the first free party slot.
        for i in 10..<50 {
            if let guest = units[i], guest.isActive(), guest.team == Unit.TEAM_PLAYER {
                for s in 0..<10 where units[s] == nil || !units[s]!.isActive() {
                    units[s] = guest
                    guest.slotIndex = s
                    let fresh = Unit()
                    fresh.slotIndex = i
                    units[i] = fresh
                    break
                }
            }
        }
        for i in 0..<50 {
            let u = units[i]!
            // Android v1.0.43: older remaster saves retained visibility but lost hiddenUntilFound, so a
            // still-hidden treasure loaded as a plain invisible object with no sparkle hint. Original
            // saves encode a hidden object with the placement status instead. Either way it is hidden
            // again here; discovery, inventory and collision still use the original object state.
            if u.isActive() && u.team == Unit.TEAM_OBJECT && u.status != Unit.STATUS_DEAD
                && (u.status == hiddenPlacementStatus() || (!u.visible && hasTreasure(u))) {
                u.status = Unit.STATUS_NORMAL
                u.visible = false
                u.hiddenUntilFound = true
            }
            if u.isActive() && u.isPlayerControlled() {
                // Android v1.0.5: repair broken EXP of older saves (hero exp below the level's floor).
                if u.level > 1 {
                    let minExp = (u.level - 1) * 100
                    if u.exp < minExp { u.exp = minExp }
                }
                // Android v1.0.31: a hero saved with the hidden-placement status (FT2 status 9 불가시, e.g.
                // Karin/Alice during Al's STAGE026 duel) loads hidden and unable to act; the save file's
                // canMove/canAct bits and readUnit's visible=true must not revive her.
                if u.status == hiddenPlacementStatus() {
                    u.visible = false
                    u.canMove = false
                    u.canAct = false
                }
                // Android v1.0.31: rebuild the status-held turn flag on load (SaveData.readUnit
                // already does this; kept here to match Android's loadGame and stay idempotent),
                // so curing after a mid-turn load restores that turn's move/action.
                if u.isPlayerUncontrollableStatus() && !u.canMove && !u.canAct {
                    u.turnHeldByStatus = true
                }
                // Android v1.0.31: strip premature RACE.DAT defaultMagics leaked into slots 0..3
                // by pre-v1.0.31 saves (e.g. FT2 Lv.2 Karin holding Lv.12 Explosion), while keeping
                // explicit imported slots (e.g. slot 9), then sync level-learned spells.
                if let gd = data {
                    u.stripPrematureDefaultMagics(gd)
                    u.syncPlayerLearnedMagics(gd, false)
                }
            }
        }
        triggeredEvents.removeAll()
        if sd.hasCheckpoint {
            for i in 0..<sd.eventVars.count { eventVm.vars[i] = sd.eventVars[i] }
            for e in sd.completedEvents { triggeredEvents.insert(e) }
        }
        if isFt2() {
            for i in 0..<sd.flags.count {
                let ev = (i >= sd.eventVars.count || !sd.hasCheckpoint) ? 0 : sd.eventVars[i]
                eventVm.vars[i] = JavaMath.wrap16(ev | sd.flags[i])
            }
        }
        if isFt2() && currentStage == 1 && townAccessMask == -1 {
            let v2 = eventVm.vars[2]
            townAccessMask = 6
            if v2 == 2 || !sd.townCheckpoint { townAccessMask |= 1 }
        } else if townAccessMask < 0 {
            townAccessMask = GameEngine.ALL_TOWN_ACCESS
        }
        popups.removeAll()
        currentMap = nil
        let restart = EventScript.findRestartMapAndBgm(v, currentStage, config.voiceMode)
        var mapId = restart[0]
        if !sd.hasCheckpoint && isFt2() && currentStage == 17 {
            let phase = GameEngine.ft2FinalePhaseForMap(sd.mapId)
            if phase >= 0 {
                mapId = sd.mapId
                eventVm.vars[2] = phase
            }
        }
        if mapId < 0 && sd.mapId > 0 && v.exists(String(format: "map/stage%02ld.map", sd.mapId)) { mapId = sd.mapId }
        if mapId < 0 && currentStage > 0 && v.exists(String(format: "map/stage%02ld.map", currentStage)) { mapId = currentStage }
        // Android v1.0.50: town saves fall back to the FT2 town theme BGM(1), other FT2 saves to
        // BGM(6), FT1 saves to BGM(2) (was: BGM(2) for everything, i.e. Game Over music in town).
        let ft2Town = isFt2() && !sd.hasCheckpoint && sd.ft2TownSave
        let defaultFallbackBgm = (ft2Town || (sd.hasCheckpoint && sd.townCheckpoint)) ? 1 : (isFt2() ? 6 : 2)
        if sd.hasCheckpoint {
            bgm = sd.bgmId
        } else if sd.bgmId > 0 && sd.bgmId < 40 {
            bgm = sd.bgmId
        } else if restart[1] >= 0 {
            bgm = restart[1]
        } else {
            bgm = defaultFallbackBgm
        }
        if bgm < 0 { stopBgm() } else { playBgm(bgm) }
        // Original FT2 town save (+0x26 = -1): FT2.EXE resumes through EVENT00 "Restart" -> town, not a battle on the stage map.
        if ft2Town { currentMap = nil; currentTurn = 1 }
        if (sd.hasCheckpoint && sd.townCheckpoint) || ft2Town {
            enterTownMode()
        } else if loadedMap == nil && isFt2() && (currentStage == 0 || (!hasLivingEnemies() && mapId < 0)) {
            enterTownMode()
        } else if loadedMap != nil || mapId >= 0 {
            if let m = loadedMap { currentMap = m } else { loadMap(mapId) }
            finishFadeImmediately()
            state = .battlePlayer
            battleSub = .idle
            focusFirstActiveAlly()
            prewarmBattleSfx()
        } else if isFt2() {
            enterTownMode()
        } else {
            startStage(max(1, currentStage), "begin")
        }
        FtLog.shared.i("save", "불러오기 완료 slot=\(slot) stage=\(sd.stageId) turn=\(sd.turn) map=\(sd.mapId) checkpoint=\(sd.hasCheckpoint) town=\(sd.townCheckpoint) gold=\(sd.gold)")
        showBanner(String(format: "슬롯 %02ld 불러오기 완료!", slot + 1), 1600)
        return true
    }

    static func ft2FinalePhaseForMap(_ mapId: Int) -> Int {
        switch mapId {
        case 35: return 0
        case 36: return 1
        case 37: return 2
        case 69: return 3
        default: return -1
        }
    }

    /// Java returns `new SlotInfo[32]` (all null) before a game is loaded; Swift returns an empty list then.
    public func listSaveSlots() -> [SaveData.SlotInfo] {
        guard let v = vfs else { return [] }
        return SaveData.listSlots(platform.getSaveDir(v.version), v, v.version)
    }

    @discardableResult
    public func deleteSaveSlot(_ slot: Int) -> Bool {
        guard let v = vfs else { return false }
        let dir = platform.getSaveDir(v.version)
        let file = SaveData.getSlotFile(dir, slot)
        var done = false
        if FileManager.default.fileExists(atPath: file.path) {
            done = (try? FileManager.default.removeItem(at: file)) != nil
        }
        // A slot that ships inside the game data folder (read-only) is hidden with a marker instead.
        if SaveData.readsOriginalGameSaves, let d = v.readDecompressed(String(format: "save/save%02ld.dat", slot)), d.count >= 404 {
            done = FileManager.default.createFile(atPath: SaveData.getDeletedMarker(dir, slot).path, contents: Data()) || done
        }
        FtLog.shared.log(done ? .info : .warn, "save", "슬롯 삭제 slot=\(slot) 결과=\(done)")
        guard done else { return false }
        showBanner(String(format: "슬롯 %02ld 삭제됨", slot + 1), 1400)
        return true
    }

    // MARK: - camera

    public func centerCameraOnTile(_ x: Int, _ y: Int) {
        guard let map = currentMap else { return }
        let p = map.tileToMapPixel(x, y)
        camX = Float(p.x) - 320.0
        camY = Float(p.y) - 240.0
        clampCamera()
        camPanning = false
        eventScrollNextMs = 0
    }

    public func panCameraToTile(_ x: Int, _ y: Int, _ durationMs: Int64) {
        guard let map = currentMap else { return }
        eventScrollNextMs = 0
        let p = map.tileToMapPixel(x, y)
        camPanFromX = camX
        camPanFromY = camY
        let minX = Float(map.camMinX)
        let minY = Float(map.camMinY)
        let maxX = max(minX, Float(map.camMaxX - 640))
        let maxY = max(minY, Float(map.camMaxY - 480))
        camTargetX = max(minX, min(maxX, Float(p.x) - 320.0))
        camTargetY = max(minY, min(maxY, Float(p.y) - 240.0))
        camPanStartMs = currentNowMs()
        camPanDurMs = max(Int64(120), durationMs / Int64(max(1, getEffectiveSpeed())))
        camPanning = true
    }

    public func isCamPanning() -> Bool { camPanning || eventScrollNextMs != 0 }

    public func startEventCameraScroll(_ dx: Int, _ dy: Int, _ tx: Int, _ ty: Int, _ intervalMs: Int, _ nowMs: Int64) {
        eventScrollNextMs = 0
        camPanning = false
        guard let map = currentMap, intervalMs > 0 else { return }
        if dx == 0 && dy == 0 { return }
        eventScrollX = dx
        eventScrollY = dy
        eventScrollIntervalMs = intervalMs
        eventScrollNextMs = nowMs + Int64(max(1, intervalMs / getEffectiveSpeed()))
        eventScrollTarget = nil
        eventScrollDistanceSquared = 0
        if tx != 0 || ty != 0 {
            let p = map.tileToMapPixel(tx, ty)
            eventScrollTarget = [p.x - 320, p.y - 240]
        }
    }

    func updateEventCameraScroll(_ nowMs: Int64) {
        while eventScrollNextMs != 0 && nowMs >= eventScrollNextMs {
            let oldX = camX
            let oldY = camY
            camX += Float(eventScrollX)
            camY += Float(eventScrollY)
            clampCamera()
            if camX == oldX && camY == oldY {
                eventScrollNextMs = 0
                return
            }
            if let target = eventScrollTarget {
                let dx = Double(camX - Float(target[0]))
                let dy = Double(camY - Float(target[1]))
                let d2 = (dx * dx) + (dy * dy)
                if eventScrollDistanceSquared > 0.0 && d2 > eventScrollDistanceSquared {
                    camX = oldX
                    camY = oldY
                    eventScrollNextMs = 0
                    return
                }
                eventScrollDistanceSquared = d2
            }
            eventScrollNextMs += Int64(max(1, eventScrollIntervalMs / getEffectiveSpeed()))
        }
    }

    public func finishCamPanImmediately() {
        if camPanning {
            camX = camTargetX
            camY = camTargetY
            camPanning = false
            clampCamera()
        }
    }

    public func panCameraBy(_ dx: Float, _ dy: Float) {
        camX += dx
        camY += dy
        camPanning = false
        eventScrollNextMs = 0
        clampCamera()
    }

    public func clampCamera() {
        guard let map = currentMap else { return }
        let minX = Float(map.camMinX)
        let minY = Float(map.camMinY)
        let maxX = max(minX, Float(map.camMaxX - 640))
        let maxY = max(minY, Float(map.camMaxY - 480))
        camX = max(minX, min(maxX, camX))
        camY = max(minY, min(maxY, camY))
    }

    // MARK: - fade

    public func startFade(_ toBlack: Bool, _ speed: Int) {
        fadeToBlack = toBlack
        fading = true
        fadeSpeed = max(Float(0.8), min(Float(8.0), Float(speed) * 0.18))
        if toBlack && fadeAlpha >= 1.0 { fading = false }
        if !toBlack && fadeAlpha <= 0.0 { fading = false }
        // Android v1.0.6 / v1.0.7: a fade (in or out) also takes a scripted white-out (SUBOP 22) away — the PC game has a single
        // palette fade. Without it the screen stayed white after FT2's hand spell (EVENT01) and behind FT2 EVENT14 / EVENT15 dialogue.
        if whiteFlash > 0.005 || whiteFlashTarget > 0 {
            whiteFlashTarget = 0
            whiteFlashSpeed = max(whiteFlashSpeed, fadeSpeed)
            if !toBlack { fading = true }
        }
    }

    public func isFading() -> Bool { fading }

    public func finishFadeImmediately() {
        fadeAlpha = fadeToBlack ? 1.0 : 0.0
        fading = false
        whiteFlashTarget = 0
        whiteFlash = 0
    }

    public func getFadeAlpha() -> Float { fadeAlpha }

    // MARK: - bgm

    public func playBgm(_ track: Int) {
        bgmFadeDurationMs = 0
        currentBgmId = track
        guard let v = vfs else { return }
        let audio = platform.audio
        if !config.bgmEnabled {
            audio.stopBgm()
        } else {
            setBgmVolume(GameEngine.DEFAULT_BGM_VOLUME)
            audio.playBgm(v, track, config.preferMidi)
        }
    }

    public func stopBgm() {
        bgmFadeDurationMs = 0
        currentBgmId = -1
        platform.audio.stopBgm()
    }

    /// Android v1.0.50: exact FT.EXE (0x40deeb) & FT2.EXE (0x438040) OP 0x0F BGM fade — the second
    /// argument is a boolean flag, not a percent (0 = fade OUT to 0, non-zero = fade IN to 100%).
    /// Reading FADE(0,1) as "1%" used to leave the BGM effectively silent.
    public func fadeBgm(_ nowMs: Int64, _ durationMs: Int, _ targetFlag: Int) {
        if currentBgmId < 0 || !config.bgmEnabled { return }
        bgmFadeFrom = bgmVolume
        bgmFadeTarget = targetFlag == 0 ? 0 : GameEngine.DEFAULT_BGM_VOLUME
        if durationMs <= 0 || bgmFadeTarget == bgmFadeFrom {
            finishBgmFade()
        } else {
            bgmFadeStartMs = nowMs
            bgmFadeDurationMs = Int64(max(1, durationMs / getEffectiveSpeed()))
        }
    }

    public func isBgmFading() -> Bool { bgmFadeDurationMs > 0 }

    func updateBgmFade(_ nowMs: Int64) {
        if isBgmFading() {
            // FLOAT division (smali: long-to-float x2, div-float)
            let t = max(Float(0.0), Float(nowMs - bgmFadeStartMs) / Float(bgmFadeDurationMs))
            if t < 1.0 {
                setBgmVolume(bgmFadeFrom + ((bgmFadeTarget - bgmFadeFrom) * t))
            } else {
                finishBgmFade()
            }
        }
    }

    func finishBgmFade() {
        bgmFadeDurationMs = 0
        if bgmFadeTarget != 0.0 {
            setBgmVolume(bgmFadeTarget)
        } else {
            stopBgm()
            // Android v1.0.50 (FT.EXE 0x419926 / FT2.EXE 0x402230): restore full BGM volume after a fade-out stop.
            bgmVolume = GameEngine.DEFAULT_BGM_VOLUME
        }
    }

    func setBgmVolume(_ volume: Float) {
        if volume == bgmVolume { return }
        bgmVolume = volume
        platform.audio.setBgmVolume(volume)
    }

    public func stopLoopSfx() { platform.audio.stopLoopSfx() }
    public func stopVoice() { platform.audio.stopVoice() }

    // MARK: - small helpers (banner, highlights, gold, messages, story)

    public func showBanner(_ text: String, _ durationMs: Int64) {
        FtLog.shared.d("banner", text)
        banner.text = text
        banner.endMs = JavaMath.currentTimeMillis() + durationMs
    }

    public func clearHighlights() {
        moveHighlightTiles = nil
        actionHighlightTiles = nil
        aoePreviewTiles = nil
        activeForecast = nil
        forecastTarget = nil
        activeMagicForecast = nil
        waitDirAfterAction = false
        waitDirAfterMove = false
        waitDirInPlaceMove = false
    }

    public func addGold(_ amount: Int) {
        gold = Int(max(Int64(0), min(Int64(999999), Int64(gold) + Int64(amount))))
    }

    public func gotItemMessage(_ unit: Unit?, _ itemName: String) -> String {
        if !isFt2() { return itemName + "를(을) 손에 넣었다" }
        var name: String? = nil
        if let u = unit, let gd = data { name = u.getDisplayName(gd) }
        if name == nil || name!.isEmpty { return itemName + "(을)를 손에 넣었다." }
        return name! + "(은)는 " + itemName + "(을)를 손에 넣었다"
    }

    public func gotGoldMessage(_ gold: Int) -> String {
        "\(gold)" + (isFt2() ? "Gold(을)를 손에 넣었다" : "Gold를(을) 손에 넣었다")
    }

    public func showStoryOverlay(_ text: String, _ kind: String) {
        // Java: null/blank text -> "Fin."; null kind -> "" (EventVm never passes null, so non-optional here).
        storyText = TextCodec.javaTrim(text).isEmpty ? "Fin." : text
        storyTitle = kind
        storyScrollY = 0
        stateAfterStory = kind == "ENDING" ? .title : state
        state = .storyScroll
    }

    public func exitEventToTitle() {
        clearPendingCombat()
        // Android v1.0.50: voice and looping ambient SFX are separate channels; stop both on exit.
        platform.audio.stopVoice()
        platform.audio.stopLoopSfx()
        state = .title
        currentMap = nil
        ui?.onEnterTitle()
        if ft2MapPaletteDimmed { resetPaletteTint(50.0) }
        startFade(false, 12)
        playBgm(0)
    }
}
