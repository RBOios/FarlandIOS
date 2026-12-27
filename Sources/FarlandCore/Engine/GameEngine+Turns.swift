// GameEngine drop 3 (step 4c-4a): event triggers, battle end checks, turn flow, treasure / drops, cheats.
// Port of the matching members of GameEngine (APK v1.0.57). Status numbering is the v1.0.57 one
// (6 = silence, 7 = confusion), so "confused units act in the enemy queue" tests `status == 7`.
//
// Order of side effects is kept exactly: e.g. `keepsMoveAfterAction` clears `actionInProgressUnit` while it is evaluated,
// so it must be called before `unit.canMove` is read in finishUnitTurn / finishUnitTurnKeepState.

import Foundation

extension GameEngine {
    /// Java int colour (signed ARGB) from the canvas' UInt32 constants — FloatingPopup keeps Java's Int.
    static func javaColor(_ c: UInt32) -> Int { Int(Int32(bitPattern: c)) }

    // MARK: - popups

    public func addPopup(_ x: Int, _ y: Int, _ text: String, _ color: Int) {
        guard let map = currentMap else { return }
        let p = map.tileToMapPixel(x, y)
        popups.append(FloatingPopup(Float(p.x), Float(p.y - 28), text, color, currentNowMs(), 1100))
    }

    /// Floating damage / note popup. Uses the sprite digits when the "number" APD is available, otherwise plain text.
    /// Returns the popup duration in ms (0 for text popups).
    @discardableResult
    func showCombatPopup(_ unit: Unit?, _ r: CombatEngine.ActionResult?) -> Int {
        guard let unit = unit, let r = r, let map = currentMap else { return 0 }
        if !r.missed && r.damage == 0 {
            if !r.note.isEmpty { addPopup(unit.mapX, unit.mapY, r.note, Self.javaColor(UiColor.gold)) }
            return 0
        }
        let text = r.missed ? "MISS" : String(abs(r.damage))
        let fallbackColor = r.damage > 0 ? -38037 : Self.javaColor(UiColor.hpGreen)
        guard let sprite = getSpriteCached("number") else {
            addPopup(unit.mapX, unit.mapY, text, fallbackColor)
            return 0
        }
        var remaining = abs(r.damage)
        let digits = r.missed ? 1 : min(3, text.count)
        var glyphs: [ApdSprite.Animation?] = []
        var longest = 0
        for i in 0..<digits {
            let name = r.missed ? "MISS!" : (r.damage > 0 ? "B_POP_" : "POP_") + String(remaining % 10)
            guard let anim = sprite.anims[name] else {
                addPopup(unit.mapX, unit.mapY, text, fallbackColor)
                return 0
            }
            glyphs.append(anim)
            longest = max(longest, i * FloatingPopup.DIGIT_INTERVAL_MS + anim.totalDurationMs)   // Java v1.0.66: i * 0
            remaining /= 10
        }
        let p = map.tileToMapPixel(unit.mapX, unit.mapY)
        let speed = getEffectiveSpeed()
        let duration = (longest + speed - 1) / speed
        popups.append(FloatingPopup(Float(p.x + 8), Float(p.y - 64), text, 0, currentNowMs(), Int64(duration), glyphs, speed))
        return duration
    }

    // MARK: - event triggers

    private func scriptHasLabel(_ id: Int, _ label: String) -> Bool {
        guard let vfs = vfs, let script = EventScript.load(vfs, id, config.voiceMode) else { return false }
        return script.hasLabel(label)
    }

    func tryTriggerStageEvent(_ label: String) -> Bool {
        if vfs == nil || triggeredEvents.contains(label) || !scriptHasLabel(currentStage, label) { return false }
        triggeredEvents.insert(label)
        state = .event
        eventVm.startScript(currentStage, label)
        return eventVm.isRunning()
    }

    func tryTriggerStageEventRepeatable(_ label: String) -> Bool {
        if vfs == nil || !scriptHasLabel(currentStage, label) { return false }
        state = .event
        eventVm.startScript(currentStage, label)
        return eventVm.isRunning()
    }

    func tryTriggerStageOrGlobalEvent(_ label: String, _ once: Bool) -> Bool {
        if tryTriggerStageEvent(label) { return true }
        if !isFt2() || currentStage == 0 { return false }
        if once && triggeredEvents.contains("g:" + label) { return false }
        if !tryTriggerEventInFile(0, label) { return false }
        if once { triggeredEvents.insert("g:" + label) }
        return true
    }

    func tryTriggerEventInFile(_ id: Int, _ label: String) -> Bool {
        if vfs == nil || !scriptHasLabel(id, label) { return false }
        state = .event
        eventVm.startScript(id, label)
        return eventVm.isRunning()
    }

    // MARK: - battle end

    @discardableResult
    /// v1.0.75: all allies down -> `gameover` event from the global/FT1 file (99) only; otherwise the stage restarts.
    func checkBattleEndConditions() -> Bool {
        if hasLivingAllies() {
            if hasLivingEnemies() { return false }
            triggerStageClear()
            return true
        }
        if tryTriggerEventInFile(isFt2() ? 0 : 99, "gameover") {
            triggeredEvents.insert("gameover")
        } else {
            showBanner("아군이 전멸했습니다! 스테이지를 재시작합니다.", 2400)
            restPartyBetweenStages()
            startStage(currentStage, "start")
        }
        return true
    }

    public func triggerStageClear() {
        ui?.closeAllOverlays()
        clearHighlights()
        // Android v1.0.49: revive KO'd party heroes to a standing pose before the post-battle
        // complete cutscene, so a fallen ally does not lie in the DEAD pose through the next scenes.
        for i in 0..<10 {
            if let u = units[i], u.isActive(), u.isPlayerControlled(), u.status == Unit.STATUS_DEAD {
                u.status = Unit.STATUS_NORMAL
                u.curHp = max(1, u.curHp)
                u.dyingStartMs = 0
                u.dyingUntilMs = 0
                u.hitFlashUntilMs = 0
                u.activeAnimName = "STAND"
                u.animLoop = true
            }
        }
        if !tryTriggerStageEvent("complete") { onStageCompleted() }
    }

    public func onEventFinished() {
        guard state == .event else { return }
        let checkTurn = checkCompletedTurnAfterEvent
        checkCompletedTurnAfterEvent = false
        let resume = resumeCombatAfterEvent
        resumeCombatAfterEvent = nil
        if currentMap != nil {
            if !hasLivingAllies() && triggeredEvents.contains("gameover") {
                if !config.restartStageOnWipe {
                    exitEventToTitle()
                    return
                }
                showBanner("아군이 전멸했습니다! 스테이지를 재시작합니다.", 2400)
                restPartyBetweenStages()
                startStage(currentStage, "start")
                return
            }
            if !hasLivingEnemies() && triggeredEvents.contains("complete") {
                onStageCompleted()
                return
            }
            if (!hasLivingEnemies() || !hasLivingAllies()) && checkBattleEndConditions() { return }
            if resume == nil || !resume!() {
                // Android v1.0.8: restore standard battle sprites after mid-battle cutscenes (event-only CHAR_xxV/xxC.APD, FT2 stage 3 Al).
                for i in 0..<50 {
                    if let u = units[i], u.isActive(), u.team != 7, u.isAlive(), u.spriteSuffix != "a" || u.customApdName != nil {
                        u.spriteSuffix = "a"
                        u.customApdName = nil
                        u.activeAnimName = "STAND"
                        u.animLoop = true
                    }
                }
                if !enemyQueue.isEmpty {
                    state = .battleEnemy
                    enemyStepPhase = 0
                    return
                }
                state = .battlePlayer
                battleSub = .idle
                if hasLivingEnemies() { triggeredEvents.remove("complete") }
                if checkTurn { offerCompletedPlayerTurn() }
            }
            return
        }
        if isFt2() {
            enterTownMode()
        } else {
            state = .title
            ui?.onEnterTitle()
        }
    }

    // MARK: - end of a unit's action

    /// Called after a combat action resolves. `killed`, `assist` and `leveled` correspond to Java's z, z2, z3.
    func afterUnitCombatAction(_ unit: Unit?, _ target: Unit?, _ killed: Bool, _ assist: Bool, _ leveled: Bool) {
        lastCombatAttacker = unit
        lastCombatDefender = target
        if leveled, isFt2(), let u = unit, u.isPlayerControlled(),
           tryTriggerStageOrGlobalEvent(String(format: "levelup%02d", u.unitId), true) {
            finishUnitTurnKeepState(unit)
            return
        }
        if let t = target {
            let special = isFt2() ? 8 : 10
            if isFt2(), assist, let u = unit, u !== t, u.team == 0, t.team == 0,
               tryTriggerStageEventRepeatable(String(format: "assist%02d", u.unitId)) {
                finishUnitTurnKeepState(unit)
                return
            }
            if t.unitId != special {
                if tryTriggerStageEventRepeatable(String(format: killed ? "beat%02d" : "after%02d", t.unitId)) {
                    finishUnitTurnKeepState(unit)
                    return
                }
            }
            if isFt2(), killed, let u = unit, u.team == 0,
               tryTriggerStageEventRepeatable(String(format: "win%02d", u.unitId)) {
                finishUnitTurnKeepState(unit)
                return
            }
        }
        state = .battlePlayer
        checkBattleEndConditions()
        // Android v1.0.49: FT2 aligned with FT1 — acting after moving/setting facing no longer
        // prompts a redundant second facing step (WAIT_DIR).
        finishUnitTurnKeepState(unit)
    }

    func finishUnitTurnKeepState(_ unit: Unit?) {
        if state == .event, let u = unit, u.isPlayerControlled() { checkCompletedTurnAfterEvent = true }
        if let u = unit {
            u.dashSteps = 0
            u.dashDir = -1
            if !cheats.infiniteActions {
                if !keepsMoveAfterAction(u) || !u.canMove { u.canMove = false }
                u.canAct = false
            }
        }
        selectedUnit = nil
        waitDirAfterAction = false
        waitDirAfterMove = false
        waitDirInPlaceMove = false
        clearHighlights()
        battleSub = .idle
        guard state == .battlePlayer, let u = unit, u.isPlayerControlled() else { return }
        blockMapConfirmBriefly()
        offerCompletedPlayerTurn()
    }

    func finishUnitTurn(_ unit: Unit?) {
        if let u = unit {
            u.dashSteps = 0
            u.dashDir = -1
            if !cheats.infiniteActions {
                if !keepsMoveAfterAction(u) || !u.canMove { u.canMove = false }
                u.canAct = false
            }
        }
        selectedUnit = nil
        waitDirAfterAction = false
        waitDirAfterMove = false
        waitDirInPlaceMove = false
        clearHighlights()
        state = .battlePlayer
        battleSub = .idle
        guard let u = unit, u.isPlayerControlled() else { return }
        blockMapConfirmBriefly()
        offerCompletedPlayerTurn()
    }

    /// A player unit that acted in place keeps its move (move and action are separate; v1.0.33 extends the
    /// FT1 rule to FT2, where acting used to spend the move). A unit that already moved has canMove == false
    /// already, so this only preserves an unspent move. Clears `actionInProgressUnit` when it matches (side effect!).
    func keepsMoveAfterAction(_ unit: Unit) -> Bool {
        let keep = unit === actionInProgressUnit && unit.isPlayerControlled() && unit.isAlive()
        if unit === actionInProgressUnit { actionInProgressUnit = nil }
        return keep
    }

    /// Android v1.0.16: an ally frozen/petrified/etc. at turn start and cured during the turn (heal item/spell) may act again.
    /// Android v1.0.31: the restore itself is Unit.onStatusCured (also called at cure time by
    /// CombatEngine, so this sweep now mainly covers cures outside CombatEngine, e.g. a physical
    /// hit waking a sleeping ally).
    func restoreCuredAllies() {
        for i in 0..<10 {
            guard i < units.count, let u = units[i], u.turnHeldByStatus else { continue }
            if !u.isActive() || !u.isAlive() || !u.isPlayerControlled() {
                u.turnHeldByStatus = false
            } else if !u.isPlayerUncontrollableStatus() {
                u.onStatusCured(true)
            }
        }
    }

    func offerCompletedPlayerTurn() {
        restoreCuredAllies()
        if !cheats.infiniteActions && countUnactedAllies() == 0 && hasLivingAllies() && hasLivingEnemies() {
            // Android v1.0.48: if the EXP window is still up, wait for its acknowledgement first,
            // then re-check before opening the end-turn question (no overlapping windows).
            if isExpWindowVisible(currentNowMs()) { ui?.openExpAck() }
            else { ui?.confirmCompletedPlayerTurn() }
        }
    }

    func beginPostActionFacing(_ unit: Unit?) {
        guard let u = unit else { return }
        selectedUnit = u
        cursorX = u.mapX
        cursorY = u.mapY
        centerCameraOnTile(u.mapX, u.mapY)
        clearHighlights()
        state = .battlePlayer
        waitDirAfterAction = true
        waitDirAfterMove = false
        waitDirInPlaceMove = false
        battleSub = .waitDir
    }

    func selectWaitDirection(_ dir: Int) {
        guard let u = selectedUnit else { return }
        if u.dir != dir { playHaptic(.navigate) }
        u.dir = dir
        playWav("click", false)
    }

    public func confirmWaitFacing() {
        guard let u = selectedUnit else { return }
        playHaptic(.confirm)
        playWav("click", false)
        // Android v1.0.31: confirming a facing never spends the action by itself. After a plain
        // move it commits the move and returns to IDLE with canAct kept; in place it consumes
        // canMove only (canAct kept, or the turn ends when the action was already spent).
        if waitDirAfterMove { commitPostMoveFacingToIdle(); return }
        if waitDirInPlaceMove {
            waitDirInPlaceMove = false
            if !cheats.infiniteActions { u.canMove = false }
            // Android v1.0.50: confirming a facing in place still checks for treasure discovery/pickup.
            checkTreasureAt(u)
            if state == .event {
                selectedUnit = nil
                clearHighlights()
                battleSub = .idle
                return
            }
            if !u.canAct {
                finishUnitTurn(u)
            } else {
                selectedUnit = nil
                clearHighlights()
                state = .battlePlayer
                battleSub = .idle
                offerCompletedPlayerTurn()
            }
            return
        }
        finishUnitTurn(u)
    }

    /// A straight walk of 3+ tiles along one axis (height steps <= 2) gives the unit a charge ("dash") bonus.
    func updateUnitDashFromPath(_ unit: Unit?, _ path: [[Int]]?) {
        guard let u = unit else { return }
        u.dashSteps = 0
        u.dashDir = -1
        guard let path = path, path.count >= 4, let map = currentMap else { return }
        let dir = Pathfinder.calcDirection(path[0][0], path[0][1], path[1][0], path[1][1])
        for i in 1..<path.count {
            let a = path[i - 1], b = path[i]
            if abs(b[0] - a[0]) + abs(b[1] - a[1]) != 1
                || Pathfinder.calcDirection(a[0], a[1], b[0], b[1]) != dir
                || abs(map.getTileHeight(b[0], b[1]) - map.getTileHeight(a[0], a[1])) > 2 {
                return
            }
        }
        u.dashDir = dir
        u.dashSteps = path.count - 1
    }

    static func stepToward(_ cur: Float, _ target: Float, _ step: Float) -> Float {
        let d = target - cur
        if abs(d) <= step { return target }
        return cur + (d > 0 ? 1 : (d < 0 ? -1 : 0)) * step
    }

    // MARK: - drops and treasure

    /// An enemy carrying an item / gold turns into a lootable object (team 7) instead of disappearing.
    @discardableResult
    public func handleEnemyDeathDrop(_ unit: Unit?) -> Bool {
        guard let u = unit, !u.isAlive(), u.team != 7, !u.isPlayerControlled() else { return false }
        if u.bag[0] <= 0 && u.bag[1] <= 0 { return false }
        u.team = 7
        u.status = 0
        u.curHp = 1
        u.maxHp = 1
        u.visible = true
        u.dyingUntilMs = 0
        u.dyingStartMs = 0
        u.hitFlashUntilMs = 0
        u.canMove = false
        u.canAct = false
        u.activeAnimName = "STAND"
        u.animLoop = true
        u.customApdName = nil
        u.spriteSuffix = "a"
        // Android v1.0.34: clear the slain enemy's equipped gear so collecting a gold/chest drop
        // never hands over enemy equipment (e.g. FT2 Silver Dagger).
        u.equipWeapon = 0
        u.equipArmor = 0
        u.equipAcc1 = 0
        u.equipAcc2 = 0
        if u.bag[0] > 0 { u.raceId = isFt2() ? 8 : 69 } else { u.raceId = isFt2() ? 9 : 70 }
        let text = u.bag[0] > 0 ? "보물상자!" : "\(u.bag[1])G!"
        addPopup(u.mapX, u.mapY, text, Self.javaColor(UiColor.gold))
        return true
    }

    public func isTreasureObject(_ o: Unit?) -> Bool {
        guard let o = o else { return false }
        return o.team == 7
            || (!isFt2() && (o.raceId == 69 || o.raceId == 70 || o.raceId == 68))
            || (isFt2() && (o.raceId == 8 || o.raceId == 9))
    }

    /// Android v1.0.43: loot still carried by a map object (item, gold, or a weapon in the equip slot).
    func hasTreasure(_ o: Unit) -> Bool {
        o.bag[0] > 0 || o.bag[1] > 0 || o.equipWeapon > 0
    }

    /// Android v1.0.43: a hint only — the battlefield sparkle and the pulsing overview diamond.
    /// Discovery, inventory and collision still use the original object state (`checkTreasureAt`).
    public func isHiddenTreasure(_ o: Unit?) -> Bool {
        guard let o = o else { return false }
        return o.isActive() && o.hiddenUntilFound && !o.visible
            && o.team == Unit.TEAM_OBJECT && o.status != Unit.STATUS_DEAD && hasTreasure(o)
    }

    /// A treasure still on the map that the player can see (hidden finds stay hidden until discovered).
    public func isVisibleTreasure(_ o: Unit?) -> Bool {
        guard let o = o else { return false }
        return o.isActive() && o.visible && !o.hiddenUntilFound && isTreasureObject(o)
            && (o.bag[0] > 0 || o.bag[1] > 0)
    }

    public func checkTreasureAt(_ unit: Unit?) {
        guard let unit = unit, unit.isPlayerControlled() else { return }
        // Android v1.0.49/v1.0.50, exact FT.EXE (0x423a00..0x423ba9) & FT2.EXE (0x431f46..0x43209e):
        // 1) distance == 0: stepping directly onto a treasure (even still hidden) reveals & collects it.
        // 2) distance == 1: ONLY reveals hidden treasures ("뭔가 찾았다!"); never auto-collects a visible
        //    chest in FT1 or FT2 (the old FT2 adjacent auto-pickup is gone).
        var collectedOrTriggered = false
        for u in units {
            guard let o = u, o.isActive(), isTreasureObject(o) else { continue }
            let dist = Pathfinder.manhattan(unit.mapX, unit.mapY, o.mapX, o.mapY)
            guard dist == 0, o.visible || o.hiddenUntilFound, o.bag[0] > 0 || o.bag[1] > 0 else { continue }
            if o.hiddenUntilFound {
                o.hiddenUntilFound = false
                o.visible = true
            }
            let itemId = o.bag[0]
            let gold = o.bag[1]
            let item = itemId > 0 ? data?.getItem(itemId) : nil
            // Equipment goes to the collector's own bag first (FT1 & FT2; e.g. Radish picking up the
            // Protect Ring in FT2 STAGE042), falling back to the party only if that bag is full.
            var received = false
            if let it = item {
                if it.category == GameData.ItemDef.CAT_CONSUMABLE {
                    received = giveItemToParty(itemId, 1)
                } else {
                    received = unit.addToBag(itemId) || (isFt2() && giveItemToParty(itemId, 1))
                }
            }
            if itemId > 0 && !received && gold <= 0 {
                showBanner("소지품 칸이 부족합니다!", 2000)
                continue
            }
            o.bag[1] = 0
            if received || itemId <= 0 {
                o.bag[0] = 0
                o.equipWeapon = 0
                o.visible = false
                o.curHp = 0
                o.status = Unit.STATUS_DEAD
                // Android v1.0.49: clear the collected slot completely so a later FT2 SUB 18(1)
                // (마크도갈 집 악마 침입) can never resurrect a collected chest.
                if o.slotIndex >= 10 { o.unitId = 0 }
            }
            var msg = ""
            if received, let it = item { msg += gotItemMessage(unit, it.name) }
            if gold > 0 {
                addGold(gold)
                if !msg.isEmpty { msg += "  " }
                msg += gotGoldMessage(gold)
            }
            if itemId > 0 && !received {
                if !msg.isEmpty { msg += "  " }
                msg += isFt2() ? "그러나, 더이상 갖고 있을 수가 없었다." : "소지품 칸이 부족합니다!"
            }
            playWav("find", false)
            showBanner(msg, 2000)
            collectedOrTriggered = true
            // FT2 rare item pickup event (EVENT99.DAT get122/get126/get164)
            if isFt2() && received { _ = tryTriggerEventInFile(99, String(format: "get%03d", itemId)) }
        }
        // Pass 2: discover hidden treasures adjacent (distance == 1); inspect adjacent FT1 signposts.
        for u in units {
            guard let o = u, o.isActive() else { continue }
            let dist = Pathfinder.manhattan(unit.mapX, unit.mapY, o.mapX, o.mapY)
            if dist == 1 && !o.visible && o.hiddenUntilFound {
                // FT.EXE 0x423b41 / FT2.EXE 0x432076: FIND.WAV, clear the hidden status, "뭔가 찾았다!".
                o.hiddenUntilFound = false
                o.visible = true
                if !collectedOrTriggered {
                    playWav("find", false)
                    showBanner(isFt2() ? "뭔가 찾았다!" : "뭔가 찾았다！", 1800)
                }
            } else if !isFt2() && o.visible && o.raceId == 0x44 && dist <= 1
                        && o.bag[0] <= 0 && o.bag[1] <= 0 && !triggeredEvents.contains("signboard") {
                // FT1 signpost inspection event (EVENT99.DAT signboard)
                if tryTriggerEventInFile(99, "signboard") {
                    triggeredEvents.insert("signboard")
                }
            }
        }
    }

    // MARK: - turn flow

    public func endPlayerTurn() {
        guard state == .battlePlayer else { return }
        FtLog.shared.i("turn", "플레이어 턴 종료 (턴 \(currentTurn))")
        discardPlannedMove()
        ui?.closeAllOverlays()
        clearHighlights()
        selectedUnit = nil
        battleSub = .idle
        processTurnStartStatuses(false)
        if checkBattleEndConditions() { return }
        enemyQueue.removeAll()
        ft1EnemyFlags.removeAll()
        for i in 0..<10 {
            if let u = units[i], u.isActive(), u.visible, u.isAlive(), u.status == 7 {   // confused: acts on the AI side
                u.dashSteps = 0; u.dashDir = -1
                enemyQueue.append(u)
            }
        }
        for i in 10..<50 {
            if let u = units[i], u.isActive(), u.visible, u.isAlive(), u.isNpcAlly() {
                u.dashSteps = 0; u.dashDir = -1
                enemyQueue.append(u)
            }
        }
        for i in 10..<50 {
            if let u = units[i], u.isActive(), u.visible, u.isAlive(), u.isEnemy() {
                u.dashSteps = 0; u.dashDir = -1
                enemyQueue.append(u)
            }
        }
        if enemyQueue.isEmpty {
            checkBattleEndConditions()
            return
        }
        state = .battleEnemy
        activeEnemyUnit = nil
        enemyStepPhase = 0
        showBanner("적군 턴", 1000)
    }

    /// Poison damage and status recovery rolls for one side (`playerSide` true = player party).
    public func processTurnStartStatuses(_ playerSide: Bool) {
        for u in units {
            guard let u = u, u.isActive(), u.visible, u.isAlive(), u.team != 7 else { continue }
            let isPlayer = u.isPlayerControlled()
            if isPlayer != playerSide { continue }
            switch u.status {
            case 2:
                var dmg = min(u.curHp, (u.maxHp / 10) + 1)
                if cheats.godMode && isPlayer { dmg = 0 }
                if dmg > 0 {
                    u.curHp -= dmg
                    let r = CombatEngine.ActionResult(u)
                    r.damage = dmg
                    showCombatPopup(u, r)
                    if u.curHp <= 0 {
                        u.curHp = 0
                        u.status = 1
                        if !isPlayer { handleEnemyDeathDrop(u) }
                    }
                }
            case 3, 6:
                recoverStatus(u, 15, "회복!", UiColor.hpGreen)
            case 5, 7, 8:
                recoverStatus(u, 10, "회복!", UiColor.hpGreen)
            case 11:
                recoverStatus(u, 20, "부유 해제", UiColor.text)
            default:
                break
            }
        }
    }

    private func recoverStatus(_ u: Unit, _ decay: Int, _ text: String, _ color: UInt32) {
        u.aiState = max(0, u.aiState - decay)
        if combat.rollStatusRecovery(u.aiState) {
            u.status = 0
            u.aiState = 0
            addPopup(u.mapX, u.mapY, text, Self.javaColor(color))
        }
    }

    func applyFt1RoundRecovery() {
        // FT2.EXE 0x41E500 (called once all teams have acted, from 0x422500) does the same as FT1: every live unit recovers
        // ceil(maxMp / 10) MP and its five buffs decay by one. FT1 skips unitId 0; FT2 has no such filter.
        let ft2 = isFt2()
        for u in units {
            if let u = u, u.isActive(), ft2 || u.unitId != 0 {
                u.curMp = min(u.maxMp, u.curMp + ((u.maxMp + 9) / 10))
                u.buffAtk = Self.decayBuff(u.buffAtk)
                u.buffDef = Self.decayBuff(u.buffDef)
                u.buffInt = Self.decayBuff(u.buffInt)
                u.buffMdef = Self.decayBuff(u.buffMdef)
                u.buffAgi = Self.decayBuff(u.buffAgi)
            }
        }
    }

    static func decayBuff(_ v: Int) -> Int {
        if v == 0 { return 0 }
        return (abs(v) - 1) * (v > 0 ? 1 : -1)
    }

    func beginNextPlayerTurn() {
        applyFt1RoundRecovery()
        currentTurn += 1
        processTurnStartStatuses(true)
        if checkBattleEndConditions() { return }
        refreshAllUnitsForTurn()
        state = .battlePlayer
        battleSub = .idle
        if !tryTriggerStageEvent(String(format: "turn%02d", currentTurn))
            && !tryTriggerStageEvent(String(format: "turn_%d", currentTurn)) {
            focusFirstActiveAlly()
            playWav("myturn", false)
            showBanner("아군 턴 \(currentTurn)", 1400)
        }
    }

    // MARK: - cheats

    public func cheatAddGold() {
        addGold(999999)
        playWav("myturn", false)
        showBanner("[치트] 소지금 999,999 Gold!", 1600)
    }

    public func cheatFullRestoreParty() {
        for i in 0..<10 {
            guard let u = units[i], u.isActive() else { continue }
            let dead = !u.isAlive()
            if !dead || !u.visible || findUnitAt(u.mapX, u.mapY) == nil {
                u.status = 0
                u.curHp = u.maxHp
                u.curMp = u.maxMp
                u.canMove = true
                u.canAct = true
                if dead {
                    u.dyingStartMs = 0
                    u.dyingUntilMs = 0
                    u.hitFlashUntilMs = 0
                    u.activeAnimName = "STAND"
                    u.animLoop = true
                    u.animStartMs = currentNowMs()
                }
            }
        }
        playWav("heal", false)
        showBanner("[치트] 아군 전원 HP/MP/상태/행동 완전 회복!", 1600)
    }

    public func cheatLevelUpParty() {
        guard let data = data else { return }
        for i in 0..<10 {
            if let u = units[i], u.isPlayerControlled(), u.level < 99 {
                _ = combat.awardExpAndLevelUp(data, u, max(100, u.level * 100 - u.exp))
            }
        }
        playWav("levelup", false)
        showBanner("[치트] 아군 전원 레벨 +1!", 1600)
    }
}
