// GameEngine drop 4 (step 4c-5): player-turn flow — select / plan move / commit move, the begin* pickers,
// cancel, cursor helpers, forecast and AoE preview. Port of the matching members of GameEngine (APK v1.0.57).
//
// jadx traps resolved against smali / the SwitchMap:
//  * `cancelBattleSub`: jadx printed an EMPTY `if (state != BATTLE_PLAYER) {}`; smali has `return` there.
//  * The `$SwitchMap` case numbers jadx prints (and mislabels as Unit.STATUS_* constants) are, from AnonymousClass1:
//      1 IDLE, 2 MOVE_SELECT, 3 ATTACK_SELECT, 4 MAGIC_TARGET, 5 ITEM_TARGET, 6 MAGIC_PICK, 7 ITEM_PICK, 8 WAIT_DIR, 9 ACTION_MENU.
//    So in `cancelBattleSub` the "undo planned move / deselect" branch (case 9) belongs to ACTION_MENU, and
//    ATTACK_SELECT, MAGIC_PICK, ITEM_PICK, WAIT_DIR go back to the action menu. (Android v1.0.31 later
//    split MOVE_SELECT cancel: menu-opened returns to the menu, directly-selected deselects.)
//  * `beginMagicPick` compares the status with literal 6 = SILENCE (swapped with CONFUSE in v1.0.57).
//  * `updateAoePreviewForCursor`'s `case Unit.STATUS_PETRIFY /* 5 */` is simply aoeType 5.
//
// Swift notes:
//  * Java `Runnable` closures that are stored on the engine (`pendingAnimCallback`, `resumeCombatAfterEvent`) capture
//    `self` weakly to avoid a retain cycle.
//  * Java `ui` may be unset in tests; every call is `ui?.`.
//  * The three attack/magic/item executors belong to the next drop and are stubbed in GameEnginePending.swift.

import Foundation

extension GameEngine {
    // MARK: - small helpers

    /// Java `isTileInList(List<int[]>, x, y)`
    static func isTileInList(_ list: [[Int]]?, _ x: Int, _ y: Int) -> Bool {
        guard let list = list else { return false }
        for t in list where t[0] == x && t[1] == y { return true }
        return false
    }

    func isTileInList(_ list: [[Int]]?, _ x: Int, _ y: Int) -> Bool {
        GameEngine.isTileInList(list, x, y)
    }

    /// Java `calcQuadrantDir(dx, dy)`
    public static func calcQuadrantDir(_ dx: Int, _ dy: Int) -> Int {
        if dy >= 0 { return dx >= 0 ? 1 : 0 }
        return dx >= 0 ? 3 : 2
    }

    func isCurrentCombatant(_ unit: Unit?) -> Bool {
        guard let u = unit, u.slotIndex >= 0, u.slotIndex < units.count else { return false }
        return units[u.slotIndex] === u && u.visible && u.isAlive()
    }

    // MARK: - cursor

    /// Android v1.0.43: empty sky and decorative cells do not take cursor focus. A real floor tile, a
    /// highlighted move destination (flight landings over sky included), or any occupied tile does.
    public func isCursorTile(_ x: Int, _ y: Int) -> Bool {
        guard let map = currentMap, let t = map.getTile(x, y) else { return false }
        if t.blockA == 0 && t.terrain != 0 { return true }
        if battleSub == .moveSelect && isTileInList(moveHighlightTiles, x, y) { return true }
        return findAnyUnitOrObjectAt(x, y) != nil
    }

    /// Android v1.0.49: D-pad/stick cursor traversal — step smoothly across interior obstacle/wall/water
    /// tiles (blockA != 0 or terrain == 0) whenever playable ground lies further along the movement
    /// direction (or orthogonally next to a painted obstacle), while still blocking the empty outer
    /// sky past the edge of the battlefield.
    public func canStepCursorOnto(_ nx: Int, _ ny: Int, _ dx: Int, _ dy: Int) -> Bool {
        guard let map = currentMap, map.inBounds(nx, ny) else { return false }
        if isCursorTile(nx, ny) { return true }
        guard let t = map.getTile(nx, ny) else { return false }
        let sx = dx.signum()
        let sy = dy.signum()
        if sx != 0 || sy != 0 {
            var step = 1
            while step < map.gridSize {
                let fx = nx + sx * step
                let fy = ny + sy * step
                if !map.inBounds(fx, fy) { break }
                if isCursorTile(fx, fy) { return true }
                step += 1
            }
        }
        if !t.parts.isEmpty {
            for d in 0..<4 where isCursorTile(nx + Pathfinder.DX[d], ny + Pathfinder.DY[d]) { return true }
        }
        return false
    }

    func moveCursor(_ dx: Int, _ dy: Int) {
        guard let map = currentMap else { return }
        let x = max(0, min(map.gridSize - 1, cursorX + dx))
        let y = max(0, min(map.gridSize - 1, cursorY + dy))
        if (x != cursorX || y != cursorY) && canStepCursorOnto(x, y, dx, dy) {
            cursorX = x
            cursorY = y
            keepCursorInView()
            updateForecastForCursor()
            updateAoePreviewForCursor()
        }
    }

    func keepCursorInView() { keepTileInView(cursorX, cursorY) }

    func keepTileInView(_ tx: Int, _ ty: Int) {
        guard let map = currentMap else { return }
        let p = map.tileToMapPixel(tx, ty)
        let sx = Float(p.x) - camX
        let sy = Float(p.y) - camY
        if sx < 80.0 {
            camX = Float(p.x - 80)
        } else if sx > 560.0 {
            camX = Float(p.x - 560)
        }
        if sy < 72.0 {
            camY = Float(p.y - 72)
        } else if sy > 388.0 {
            camY = Float(p.y - 388)
        }
        clampCamera()
    }

    public func updateForecastForCursor() {
        activeForecast = nil
        forecastTarget = nil
        activeMagicForecast = nil
        guard state == .battlePlayer, let unit = selectedUnit, let gd = data else { return }
        // Android v1.0.36: magic/heal forecast while choosing a target. Ring spells (aoeType 3)
        // also forecast from the caster's own tile, which is not itself a highlighted tile.
        if battleSub == .magicTarget, let magic = selectedMagic {
            let selfCenterRing = magic.aoeType == 3 && magic.maxRange > 0
                && cursorX == unit.mapX && cursorY == unit.mapY
            if selfCenterRing || isTileInList(actionHighlightTiles, cursorX, cursorY) {
                activeMagicForecast = combat.forecastMagic(currentMap, gd, unit, magic,
                                                           cursorX, cursorY, units, cheats)
            }
            return
        }
        // Android v1.0.31: the forecast also shows in MOVE_SELECT while hovering an enemy that is
        // already in weapon range from the current tile (the red direct-attack tiles).
        guard battleSub == .attackSelect || (battleSub == .moveSelect && unit.canAct
                                             && actionHighlightTiles != nil),
              let target = findUnitAt(cursorX, cursorY), target.isEnemy(),
              isTileInList(actionHighlightTiles, cursorX, cursorY) else { return }
        forecastTarget = target
        guard let plan = plannedPlayerMove else {
            activeForecast = combat.forecastPhysical(currentMap, gd, unit, target, cheats)
            return
        }
        // Forecast from the planned destination: temporarily move the unit and restore it afterwards.
        let ox = unit.mapX, oy = unit.mapY, steps = unit.dashSteps, dir = unit.dashDir
        updateUnitDashFromPath(unit, plan.path)
        unit.mapX = plan.x
        unit.mapY = plan.y
        defer {
            unit.mapX = ox
            unit.mapY = oy
            unit.dashSteps = steps
            unit.dashDir = dir
        }
        activeForecast = combat.forecastPhysical(currentMap, gd, unit, target, cheats)
    }

    public func updateAoePreviewForCursor() {
        aoePreviewTiles = nil
        guard state == .battlePlayer, battleSub == .magicTarget, let unit = selectedUnit, let magic = selectedMagic,
              isTileInList(actionHighlightTiles, cursorX, cursorY) else { return }
        switch magic.aoeType {
        case 1:
            let r = magic.aoeRadiusFor(unit)
            if r > 0 { aoePreviewTiles = Pathfinder.computeRangeDiamond(currentMap, cursorX, cursorY, 0, r, units: units) }
        case 2:
            aoePreviewTiles = Pathfinder.computeDirectionalLine(
                currentMap, unit.mapX, unit.mapY, Pathfinder.calcDirection(unit.mapX, unit.mapY, cursorX, cursorY),
                max(1, magic.minRange), max(1, magic.maxRange), units: units)
        case 3:
            if magic.maxRange > 0 {
                aoePreviewTiles = Pathfinder.computeRangeDiamond(currentMap, unit.mapX, unit.mapY,
                                                                 max(0, magic.minRange), magic.maxRange, units: units)
            }
        case 5:
            let dir = Pathfinder.calcDirection(unit.mapX, unit.mapY, cursorX, cursorY)
            var tiles = Pathfinder.computeDirectionalLine(currentMap, unit.mapX, unit.mapY, dir, magic.minRange, magic.maxRange, units: units)
            tiles += Pathfinder.computeDirectionalLine(currentMap, unit.mapX, unit.mapY, dir ^ 3, magic.minRange, magic.maxRange, units: units)
            aoePreviewTiles = tiles
        default:
            break
        }
    }

    // MARK: - confirm key on the map

    public func selectTileAtCursor() {
        guard state == .battlePlayer, currentMap != nil else { return }
        switch battleSub {
        case .idle:
            if isMapConfirmBlocked(currentNowMs()) { return }
            playHaptic(.confirm)
            let u = findUnitAt(cursorX, cursorY)
            if let u = u, u.isPlayerControlled(), u.canMove || u.canAct, !u.isPlayerUncontrollableStatus() {
                selectedUnit = u
                discardPlannedMove()
                playWav("click", false)
                // Android v1.0.31 streamlined selection: a unit that can still move goes straight to
                // MOVE_SELECT (blue move tiles + red directly-attackable enemies); only a unit whose
                // move is spent opens the command menu. (beginMoveSelectInternal fails without game
                // data, e.g. in unit tests — then fall back to the menu as before.)
                if !u.canMove || !beginMoveSelectInternal(false) {
                    battleSub = .actionMenu
                    ui?.openActionMenu(u)
                }
            } else if let u = u, u.team == 7 {
                // chests / loot objects: show the gold amount or the item name
                playWav("click", false)
                let text: String
                if u.bag[0] != 0 || u.bag[1] <= 0 {
                    text = data.map { u.getDisplayName($0) } ?? ""
                } else {
                    text = "\(u.bag[1]) G"
                }
                showBanner(text, 1250)
            } else if let u = u {
                playWav("click", false)
                ui?.openUnitSheetFor(u)
            } else {
                ui?.openSystemMenu()
            }

        case .moveSelect:
            guard let unit = selectedUnit else { return }
            // Android v1.0.31: tapping an enemy already within weapon range from the current tile
            // attacks immediately (2-tap combat). Acting in place keeps canMove (keepsMoveAfterAction).
            if unit.canAct, !hasPlannedPlayerMove(), let gd = data,
               let directEnemy = findUnitAt(cursorX, cursorY), directEnemy.isEnemy(),
               CombatEngine.isPhysicalTargetInRange(currentMap, gd, unit, unit.mapX, unit.mapY, directEnemy) {
                playHaptic(.confirm)
                startPlayerPhysicalAttack(unit, directEnemy, nil)
                return
            }
            guard let moveMap = currentMoveMap, moveMap.canReach(cursorX, cursorY) else { return }
            playHaptic(.confirm)
            let path = moveMap.getPath(cursorX, cursorY)
            clearHighlights()
            let afterWalk: () -> Void = { [weak self] in
                self?.keepCursorInView()
                self?.openActionMenuAfterMove()
            }
            if path.count > 1 && unit.canAct && hasEnemyInAttackRange(cursorX, cursorY) {
                plannedPlayerMove = PlayerMovePreview(path)
                if config.walkBeforeAction {
                    walkPlannedMove(afterWalk)
                } else {
                    keepCursorInView()
                    openActionMenuAfterMove()
                }
            } else if path.count > 1 && unit.canAct {
                // Original FT1/FT2: after walking, ask for the facing first; the unit can still attack/cast/use items afterwards.
                plannedPlayerMove = PlayerMovePreview(path)
                walkPlannedMove { [weak self] in
                    self?.keepCursorInView()
                    self?.beginPostMoveFacing()
                }
            } else if path.count > 1 {
                plannedPlayerMove = PlayerMovePreview(path)
                commitPlayerMove(nil) { [weak self] in self?.openSelectedActionMenu() }
            } else {
                // Android v1.0.31 own-tile tap in MOVE_SELECT: from the menu's "이동" (or with the
                // action already spent) it enters in-place facing, which consumes canMove only;
                // from direct selection with the action still available it opens the command menu.
                if moveOpenedFromMenu || !unit.canAct {
                    beginInPlaceFacing()
                } else {
                    openSelectedActionMenu()
                }
            }
            playWav("click", false)

        case .attackSelect:
            if let me = selectedUnit, cursorX == (plannedPlayerMove?.x ?? me.mapX), cursorY == (plannedPlayerMove?.y ?? me.mapY) {
                if plannedPlayerMove != nil {
                    // Android v1.0.34: after moving into an enemy's attack range, tapping self enters
                    // facing selection to complete the move without being forced to attack or cast.
                    beginPostMoveFacingFromAttack()
                } else {
                    // Tapping the unit's own tile in in-place attack mode opens the action menu.
                    clearHighlights()
                    openSelectedActionMenu()
                    playWav("click", false)
                }
                return
            }
            guard let unit = selectedUnit, let target = findUnitAt(cursorX, cursorY), target.isEnemy(),
                  isTileInList(actionHighlightTiles, cursorX, cursorY) else { return }
            playHaptic(.confirm)
            if plannedPlayerMove == nil {
                startPlayerPhysicalAttack(unit, target, nil)
            } else {
                commitPlayerMove(target, nil)
            }

        case .magicTarget:
            guard let unit = selectedUnit, let magic = selectedMagic else { return }
            // Android v1.0.31: a caster-centered ring (aoeType == 3) may be confirmed on the
            // caster's own tile even though that tile is outside the ring highlights; the cast
            // keeps the caster's facing (see executePlayerMagicCast / CombatEngine.executeMagic).
            let selfCenterRing = magic.aoeType == 3 && magic.maxRange > 0
                && cursorX == unit.mapX && cursorY == unit.mapY
            guard selfCenterRing || isTileInList(actionHighlightTiles, cursorX, cursorY) else { return }
            // Android v1.0.37: ally-only heal/buff magic (targetSide == 1, self-charge excluded)
            // cannot be confirmed on an enemy / empty tile, or with no valid ally in range.
            // Blocked before the confirm dialog, so MP and the action are not spent.
            if let blockMessage = allyOnlyMagicBlockMessage(unit, magic) {
                playWav("cancel", false)
                showBanner(blockMessage, 1600)
                return
            }
            playHaptic(.confirm)
            let x = cursorX, y = cursorY
            ui?.confirmMagicCast { [weak self] in
                guard let self = self, self.state == .battlePlayer, self.battleSub == .magicTarget,
                      self.selectedUnit === unit, self.selectedMagic === magic else { return }
                self.executePlayerMagicCast(unit, magic, x, y)
            }

        case .itemTarget:
            guard let unit = selectedUnit, selectedConsumableBagIdx >= 0,
                  isTileInList(actionHighlightTiles, cursorX, cursorY) else { return }
            let selItem = (selectedConsumableBagIdx < bagItemIds.count) ? data?.getItem(bagItemIds[selectedConsumableBagIdx]) : nil
            let isRevive = GameEngine.isReviveConsumable(selItem)   // Android v1.0.51
            var found: Unit? = isRevive ? findRevivableAllyAt(unit, cursorX, cursorY) : nil
            if found == nil { found = findUnitAt(cursorX, cursorY) }
            // Never apply a non-revive item to a KO'd ally.
            guard let target = found, unit.isSameSide(target), target.isAlive() || isRevive else { return }
            playHaptic(.confirm)
            executePlayerUseItem(unit, target, selectedConsumableBagIdx)

        case .actionMenu, .magicPick, .itemPick, .waitDir:
            break
        }
    }

    /// Android v1.0.37 `selectTileAtCursor` ally-only block: nil when the cast may proceed,
    /// otherwise the banner text. Common-target magic (targetSide == 2, e.g. Order) is never blocked.
    func allyOnlyMagicBlockMessage(_ unit: Unit, _ magic: GameData.MagicDef) -> String? {
        guard magic.targetSide == 1 && !magic.isSelfChargeSkill() else { return nil }
        let isRevive = magic.id == 41 || magic.id == 69
        let singleTileTarget = magic.aoeType == 0
            || (magic.aoeType == 1 && magic.aoeRadiusFor(unit) == 0)
        let validAllyTarget: Bool
        if singleTileTarget {
            let direct = isRevive ? findRevivableAllyAt(unit, cursorX, cursorY) : findUnitAt(cursorX, cursorY)
            validAllyTarget = direct != nil && unit.isSameSide(direct)
                && (isRevive ? !direct!.isAlive() : direct!.isAlive())
        } else {
            validAllyTarget = combat.collectMagicTargets(currentMap, unit, magic, cursorX, cursorY, units)
                .contains { unit.isSameSide($0) && (isRevive ? !$0.isAlive() : $0.isAlive()) }
        }
        if validAllyTarget { return nil }
        if let occupant = findUnitAt(cursorX, cursorY), unit.isHostileTo(occupant) {
            return "아군에게만 사용할 수 있는 마법입니다!"
        }
        if isRevive { return "범위 내에 부활시킬 아군이 없습니다!" }
        return singleTileTarget ? "대상 아군을 선택하세요!" : "범위 내에 대상 아군이 없습니다!"
    }

    // MARK: - move planning

    public func hasPlannedPlayerMove() -> Bool { plannedPlayerMove != nil }

    public func getPlayerMovePreview(_ unit: Unit?) -> PlayerMovePreview? {
        if unit === selectedUnit && state == .battlePlayer { return plannedPlayerMove }
        return nil
    }

    func hasEnemyInAttackRange(_ x: Int, _ y: Int) -> Bool {
        guard let gd = data, let me = selectedUnit else { return false }
        for slot in units {
            if let u = slot, u.visible, u.isAlive(), u.isEnemy(),
               CombatEngine.isPhysicalTargetInRange(currentMap, gd, me, x, y, u) {
                return true
            }
        }
        return false
    }

    /// True while a map confirm should be ignored (see `mapConfirmBlockedUntilMs`).
    func isMapConfirmBlocked(_ nowMs: Int64) -> Bool { nowMs < mapConfirmBlockedUntilMs }

    func blockMapConfirmBriefly() {
        mapConfirmBlockedUntilMs = currentNowMs() + GameEngine.MAP_CONFIRM_GUARD_MS
    }

    /// After a move: when someone can be hit from the destination, go straight to choosing the attack target (the original
    /// game does this). Cancel returns to the action menu (`cancelBattleSub`: attackSelect -> actionMenu).
    func openActionMenuAfterMove() {
        guard config.autoAttackAfterMove, let unit = selectedUnit, unit.canAct, !unit.isImmobileStatus() else {
            openSelectedActionMenu()
            return
        }
        let x = plannedPlayerMove?.x ?? unit.mapX
        let y = plannedPlayerMove?.y ?? unit.mapY
        if hasEnemyInAttackRange(x, y) {
            beginAttackSelect()
            // only stay in target selection when the cursor really landed on a hittable enemy
            if battleSub == .attackSelect, let t = findUnitAt(cursorX, cursorY), t.isEnemy(),
               isTileInList(actionHighlightTiles, cursorX, cursorY) { return }
            clearHighlights()
        }
        openSelectedActionMenu()
    }

    /// Android v1.0.21 facing step right after a plain move, with the v1.0.31 confirm/cancel split:
    /// confirming commits the move with the chosen facing and returns to IDLE (canAct is kept, so the
    /// unit can be re-selected later in the turn to attack / cast / use an item); B keeps the facing
    /// and opens the command menu instead, where the move stays undoable.
    /// Android v1.0.34: from direct post-move ATTACK_SELECT into facing selection to finish the move cleanly.
    public func beginPostMoveFacingFromAttack() {
        guard selectedUnit != nil else { return }
        clearHighlights()
        playWav("click", false)
        if let plan = plannedPlayerMove, !plan.walked {
            walkPlannedMove { [weak self] in
                self?.keepCursorInView()
                self?.beginPostMoveFacing()
            }
        } else if plannedPlayerMove != nil {
            keepCursorInView()
            beginPostMoveFacing()
        } else {
            beginInPlaceFacing()
        }
    }

    func beginPostMoveFacing() {
        guard let unit = selectedUnit else { return }
        cursorX = unit.mapX
        cursorY = unit.mapY
        clearHighlights()
        waitDirAfterAction = false
        waitDirAfterMove = true
        waitDirInPlaceMove = false
        battleSub = .waitDir
    }

    /// B in the post-move facing step: keep the facing, open the command menu (move still undoable).
    func finishPostMoveFacingToMenu() {
        waitDirAfterMove = false
        plannedPlayerMove?.facingChosen = true
        clearHighlights()
        openSelectedActionMenu()
    }

    /// Confirm in the post-move facing step: commit the move with the chosen facing and return to
    /// IDLE; the unit keeps canAct for later in the turn (Android v1.0.31 commitPostMoveFacingToIdle).
    func commitPostMoveFacingToIdle() {
        guard let actor = selectedUnit else { return }
        let dir = actor.dir
        waitDirAfterMove = false
        if hasPlannedPlayerMove() {
            commitPlayerMove(nil) { [weak self] in
                guard let self = self else { return }
                actor.dir = dir
                self.selectedUnit = nil
                self.clearHighlights()
                self.state = .battlePlayer
                self.battleSub = .idle
                self.offerCompletedPlayerTurn()
            }
        } else {
            if !cheats.infiniteActions { actor.canMove = false }
            selectedUnit = nil
            clearHighlights()
            state = .battlePlayer
            battleSub = .idle
            offerCompletedPlayerTurn()
        }
    }

    func openSelectedActionMenu() {
        guard let unit = selectedUnit else { return }
        if unit.canAct {
            battleSub = .actionMenu
            ui?.openActionMenu(unit)
        } else if unit.isPlayerControlled() && unit.isAlive() {
            beginPostActionFacing(unit)
        } else {
            finishUnitTurn(unit)
        }
    }

    /// Walks the unit along the planned path, then runs `then` (only if the plan is still the same one).
    func walkPlannedMove(_ then: @escaping () -> Void) {
        guard let preview = plannedPlayerMove, let unit = selectedUnit else { return }
        preview.unit = unit
        preview.originX = unit.mapX
        preview.originY = unit.mapY
        preview.originDir = unit.dir
        let now = currentNowMs()
        startPathWalk(unit, preview.path, now)
        state = .battleAnim
        animResumeAtMs = now
        pendingAnimCallback = { [weak self] in
            guard let self = self else { return }
            self.state = .battlePlayer
            unit.mapX = preview.x
            unit.mapY = preview.y
            unit.dir = preview.dir
            preview.walked = self.plannedPlayerMove === preview
            if preview.walked { then() }
        }
    }

    /// Commits the planned move. `target` is set when the move ends in a physical attack on that unit;
    /// otherwise `runnable` is what to do after arriving.
    func commitPlayerMove(_ target: Unit?, _ runnable: (() -> Void)?) {
        guard let mover = selectedUnit, let preview = plannedPlayerMove else { return }
        var path = preview.path
        let alreadyWalked = preview.walked
        var chargeFrom: [Int]? = nil
        plannedPlayerMove = nil
        clearHighlights()
        let dest = path[path.count - 1]
        updateUnitDashFromPath(mover, path)

        if let target = target, !config.skipAllyBattleAnim, let gd = data {
            // Would the attack be a charge-dash from the destination? (needs the unit "standing" there to ask)
            let ox = mover.mapX, oy = mover.mapY
            mover.mapX = dest[0]
            mover.mapY = dest[1]
            defer {
                mover.mapX = ox
                mover.mapY = oy
            }
            if CombatEngine.isChargeDash(gd, mover, target, Pathfinder.calcDirection(mover.mapX, mover.mapY, target.mapX, target.mapY)),
               let sheet = getSpriteForUnit(mover, "DASH_ATTACK1"), sheet.hasExactOrPrefixedAnim("DASH_ATTACK1"),
               path.count >= 3 {
                chargeFrom = path[path.count - 3]
            }
        }

        var after = runnable
        if let target = target {
            let from = chargeFrom
            after = { [weak self] in self?.startPlayerPhysicalAttack(mover, target, from) }
        }
        let finalAction = after

        let arrive: () -> Void = { [weak self] in
            guard let self = self else { return }
            self.state = .battlePlayer
            mover.mapX = dest[0]
            mover.mapY = dest[1]
            if !self.cheats.infiniteActions { mover.canMove = false }
            self.checkTreasureAt(mover)
            if self.state == .event {
                // a treasure event started: finish the action once it is over (if the combatants still stand)
                self.resumeCombatAfterEvent = { [weak self] in
                    guard let self = self, self.isCurrentCombatant(mover) else { return false }
                    if let t = target, !self.isCurrentCombatant(t) { return false }
                    self.state = .battlePlayer
                    finalAction?()
                    return true
                }
            } else {
                finalAction?()
            }
        }

        if alreadyWalked {
            arrive()
            return
        }
        let now = currentNowMs()
        if chargeFrom != nil { path = Array(path[0..<(path.count - 2)]) }   // the last two steps are the dash itself
        startPathWalk(mover, path, now)
        state = .battleAnim
        animResumeAtMs = now
        pendingAnimCallback = arrive
    }

    // MARK: - begin* (menu entries)

    public func beginMoveSelect() {
        _ = beginMoveSelectInternal(true)
    }

    /// Android v1.0.31: the action menu's "이동" entry (own-tile tap then means in-place facing).
    public func beginMoveSelectFromMenu() {
        _ = beginMoveSelectInternal(true)
    }

    /// Enters MOVE_SELECT; `fromMenu` distinguishes menu entry from direct IDLE selection
    /// (own-tile tap and cancel behave differently, see selectTileAtCursor / cancelBattleSub).
    /// Returns false when the move range cannot be computed (no game data), leaving state untouched.
    @discardableResult
    func beginMoveSelectInternal(_ fromMenu: Bool) -> Bool {
        guard let unit = selectedUnit, unit.canMove, !hasPlannedPlayerMove(), let gd = data else { return false }
        moveOpenedFromMenu = fromMenu
        let moveMap = Pathfinder.computeMoveRange(currentMap, gd, unit, units)
        currentMoveMap = moveMap
        moveHighlightTiles = moveMap.reachableTiles
        actionHighlightSupport = false
        // Android v1.0.31: enemies already in weapon range from the current tile glow red next to
        // the blue move tiles and can be tapped for an immediate physical attack.
        if unit.canAct {
            var enemiesInRange: [[Int]] = []
            for slot in units {
                if let target = slot, target.visible, target.isAlive(), target.isEnemy(),
                   CombatEngine.isPhysicalTargetInRange(currentMap, gd, unit, unit.mapX, unit.mapY, target) {
                    enemiesInRange.append([target.mapX, target.mapY])
                }
            }
            actionHighlightTiles = enemiesInRange.isEmpty ? nil : enemiesInRange
        } else {
            actionHighlightTiles = nil
        }
        aoePreviewTiles = nil
        battleSub = .moveSelect
        updateForecastForCursor()
        return true
    }

    /// Android v1.0.31 [메뉴] quick button: from MOVE_SELECT / ATTACK_SELECT back to the command menu.
    public func openActionMenuFromSub() {
        guard selectedUnit != nil else { return }
        clearHighlights()
        playWav("click", false)
        openSelectedActionMenu()
    }

    /// Android v1.0.31: 4-direction facing selector in place (menu -> 이동 -> own tile, or the
    /// [방향] quick button). Confirming consumes canMove only; canAct is kept.
    public func beginInPlaceFacing() {
        guard let unit = selectedUnit else { return }
        if hasPlannedPlayerMove() {
            beginPostMoveFacing()
            return
        }
        centerCameraOnTile(unit.mapX, unit.mapY)
        cursorX = unit.mapX
        cursorY = unit.mapY
        clearHighlights()
        waitDirAfterAction = false
        waitDirAfterMove = false
        waitDirInPlaceMove = true
        battleSub = .waitDir
    }

    public func beginAttackSelect() {
        guard let unit = selectedUnit, unit.canAct, let gd = data, let map = currentMap else { return }
        clearHighlights()
        let px = plannedPlayerMove?.x ?? unit.mapX
        let py = plannedPlayerMove?.y ?? unit.mapY
        var tiles = Pathfinder.computeRangeDiamond(map, px, py, unit.getAttackMinRange(gd), unit.getAttackMaxRange(gd), units: units)
        let piercing = CombatEngine.isPiercingWeapon(gd, unit)
        let bow = CombatEngine.isBowWeapon(gd, unit)
        if piercing || !bow {
            // Android v1.0.34: piercing weapons only hit straight lines; every non-bow weapon
            // is limited to tiles within height difference 4.
            let h = map.getTileHeight(px, py)
            tiles.removeAll { t in
                (piercing && t[0] != px && t[1] != py)
                    || (!bow && abs(map.getTileHeight(t[0], t[1]) - h) > 4)
            }
        }
        actionHighlightTiles = tiles
        actionHighlightSupport = false
        battleSub = .attackSelect
        for t in tiles {
            if let u = findUnitAt(t[0], t[1]), u.isEnemy() {
                cursorX = t[0]
                cursorY = t[1]
                keepCursorInView()
                updateForecastForCursor()
                return
            }
        }
    }

    public func beginMagicPick() {
        guard let unit = selectedUnit, unit.canAct else { return }
        if unit.status == Unit.STATUS_SILENCE {
            showBanner("침묵 상태에서는 마법을 사용할 수 없습니다!", 1500)
        } else if hasPlannedPlayerMove() {
            commitPlayerMove(nil) { [weak self] in self?.beginMagicPick() }
        } else {
            battleSub = .magicPick
            ui?.openMagicPicker(unit)
        }
    }

    public func beginMagicTarget(_ magic: GameData.MagicDef?) {
        guard let unit = selectedUnit, let magic = magic else { return }
        if !cheats.godMode && unit.curMp < magic.actualMpCost() {
            showBanner("MP가 부족합니다!", 1400)
            return
        }
        selectedMagic = magic
        clearHighlights()
        let minR = max(0, magic.minRange)
        let maxR = max(minR, magic.maxRange)
        if magic.isSelfChargeSkill() || magic.aoeType == 4 || (magic.aoeType == 3 && maxR == 0) {
            actionHighlightTiles = Pathfinder.computeRangeDiamond(currentMap, unit.mapX, unit.mapY, 0, 0, units: units)
            cursorX = unit.mapX
            cursorY = unit.mapY
        } else if magic.aoeType == 2 || magic.aoeType == 5 {
            var tiles: [[Int]] = []
            for dir in 0..<4 {
                tiles += Pathfinder.computeDirectionalLine(currentMap, unit.mapX, unit.mapY, dir, max(1, minR), max(1, maxR), units: units)
            }
            actionHighlightTiles = tiles
        } else {
            actionHighlightTiles = Pathfinder.computeRangeDiamond(currentMap, unit.mapX, unit.mapY, minR, maxR, units: units)
        }
        actionHighlightSupport = magic.isHealingOrSupport()
        battleSub = .magicTarget

        if magic.id == 41 || magic.id == 69 {
            // revive spells start on the first fallen party member in range
            for slot in units {
                if let u = slot, u.isActive(), u.visible, u.isPlayerControlled(), !u.isAlive(),
                   isTileInList(actionHighlightTiles, u.mapX, u.mapY) {
                    cursorX = u.mapX
                    cursorY = u.mapY
                    break
                }
            }
        } else if !magic.isSelfChargeSkill() && magic.aoeType != 4 {
            // Android v1.0.31 cursor snap: first a preferred target (enemy, or ally for support),
            // never the caster; both-sides spells (targetSide == 2: 오더 #31 등) then snap to any
            // living unit in range — allies included — so they stay castable with no enemy near;
            // finally any in-range tile, so the cursor never starts outside the highlights.
            var snapped = false
            for t in actionHighlightTiles ?? [] {
                guard let u = findUnitAt(t[0], t[1]), u !== unit else { continue }
                if (actionHighlightSupport ? u.isPlayerControlled() : u.isEnemy()) {
                    cursorX = t[0]
                    cursorY = t[1]
                    snapped = true
                    break
                }
            }
            if !snapped && magic.targetSide == 2 {
                for t in actionHighlightTiles ?? [] {
                    guard let u = findUnitAt(t[0], t[1]), u !== unit, u.isAlive() else { continue }
                    cursorX = t[0]
                    cursorY = t[1]
                    snapped = true
                    break
                }
            }
            if !snapped && !isTileInList(actionHighlightTiles, cursorX, cursorY) {
                // Android v1.0.43: the first highlighted tile may be empty sky; snap to the first
                // highlighted tile the cursor can actually rest on.
                for t in actionHighlightTiles ?? [] where isCursorTile(t[0], t[1]) {
                    cursorX = t[0]
                    cursorY = t[1]
                    break
                }
            }
        }
        updateAoePreviewForCursor()
        updateForecastForCursor()
    }

    public func beginItemPick() {
        guard let unit = selectedUnit, unit.canAct else { return }
        if hasPlannedPlayerMove() {
            commitPlayerMove(nil) { [weak self] in self?.beginItemPick() }
        } else {
            battleSub = .itemPick
            ui?.openItemPicker()
        }
    }

    public func beginItemTarget(_ bagIndex: Int) {
        guard let unit = selectedUnit, bagIndex >= 0, bagIndex < 80, bagItemIds[bagIndex] != 0 else { return }
        selectedConsumableBagIdx = bagIndex
        clearHighlights()
        actionHighlightTiles = Pathfinder.computeRangeDiamond(currentMap, unit.mapX, unit.mapY, 0, 1, units: units)
        actionHighlightSupport = true
        cursorX = unit.mapX
        cursorY = unit.mapY
        // Android v1.0.5/v1.0.51: for revive items (각성제/깨어나는 약/보드카/브랜디/엘릭서/에리쿠사)
        // auto-focus an adjacent KO'd ally.
        if GameEngine.isReviveConsumable(data?.getItem(bagItemIds[bagIndex])) {
            for t in (actionHighlightTiles ?? []) where findRevivableAllyAt(unit, t[0], t[1]) != nil {
                cursorX = t[0]; cursorY = t[1]
                break
            }
        }
        battleSub = .itemTarget
    }

    public func waitSelectedUnit() {
        guard let unit = selectedUnit else { return }
        if let plan = plannedPlayerMove, plan.facingChosen {
            // Facing was already set right after the move: 대기 just ends the turn with that facing.
            let dir = unit.dir
            commitPlayerMove(nil) { [weak self] in
                unit.dir = dir
                self?.finishUnitTurn(unit)
            }
            return
        }
        if hasPlannedPlayerMove() {
            commitPlayerMove(nil) { [weak self] in self?.waitSelectedUnit() }
            return
        }
        centerCameraOnTile(unit.mapX, unit.mapY)
        cursorX = unit.mapX
        cursorY = unit.mapY
        clearHighlights()
        waitDirAfterAction = false
        waitDirAfterMove = false
        waitDirInPlaceMove = false
        battleSub = .waitDir
    }

    // MARK: - cancel

    public func cancelBattleSub() {
        guard state == .battlePlayer else { return }          // jadx lost this `return`
        if battleSub == .waitDir && waitDirAfterAction {
            confirmWaitFacing()
            return
        }
        if battleSub == .waitDir && waitDirAfterMove {
            // B after a plain move: keep the facing and open the command menu (마법·도구·공격).
            playWav("cancel", false)
            finishPostMoveFacingToMenu()
            return
        }
        if battleSub == .waitDir && waitDirInPlaceMove {
            // B in in-place facing: back to where MOVE_SELECT was opened from, nothing consumed.
            playWav("cancel", false)
            waitDirInPlaceMove = false
            if moveOpenedFromMenu {
                clearHighlights()
                battleSub = .actionMenu
                if let unit = selectedUnit { ui?.openActionMenu(unit) }
            } else {
                beginMoveSelectInternal(false)
            }
            return
        }
        playWav("cancel", false)
        switch battleSub {
        case .idle:
            ui?.openSystemMenu()
        case .moveSelect:
            // Android v1.0.31: cancel from a directly-selected unit deselects it; from the menu's
            // "이동" it returns to the command menu.
            clearHighlights()
            if moveOpenedFromMenu {
                battleSub = .actionMenu
                if let unit = selectedUnit { ui?.openActionMenu(unit) }
            } else {
                selectedUnit = nil
                battleSub = .idle
            }
        case .attackSelect, .magicPick, .itemPick, .waitDir:
            clearHighlights()
            if let plan = plannedPlayerMove {
                cursorX = plan.x
                cursorY = plan.y
                keepCursorInView()
            }
            battleSub = .actionMenu
            if let unit = selectedUnit { ui?.openActionMenu(unit) }
        case .magicTarget:
            clearHighlights()
            battleSub = .magicPick
            if let unit = selectedUnit { ui?.openMagicPicker(unit) }
        case .itemTarget:
            clearHighlights()
            battleSub = .itemPick
            ui?.openItemPicker()
        case .actionMenu:
            if let plan = plannedPlayerMove {
                // undo the planned move and go back to choosing a destination
                cursorX = plan.x
                cursorY = plan.y
                discardPlannedMove()
                beginMoveSelect()
            } else {
                clearHighlights()
                selectedUnit = nil
                battleSub = .idle
            }
        }
    }

    // MARK: - physical attack entry (the animation/resolution half is the next drop)

    /// Java `m18lambda$commitPlayerMove$5` ("startPlayerPhysicalAttack"): optional battle-start event, then the attack.
    /// `dashFrom` is the tile the charge-dash starts from (nil = ordinary attack).
    func startPlayerPhysicalAttack(_ attacker: Unit, _ defender: Unit, _ dashFrom: [Int]?) {
        actionInProgressUnit = attacker
        clearHighlights()
        lastCombatAttacker = attacker
        lastCombatDefender = defender
        if startBattleEncounter(defender.unitId, attacker, defender, { [weak self] in
            self?.runPlayerPhysicalAttack(attacker, defender, dashFrom)
        }) {
            return
        }
        runPlayerPhysicalAttack(attacker, defender, dashFrom)
    }

    /// Runs a `battleNN` stage event when the defender's unit id has one; `run` continues the attack after the event.
    func startBattleEncounter(_ defenderUnitId: Int, _ attacker: Unit, _ defender: Unit, _ run: @escaping () -> Void) -> Bool {
        guard let map = currentMap else { return false }
        let stage = currentStage
        let mapId = map.mapId
        if !tryTriggerStageEvent(String(format: "battle%02ld", defenderUnitId)) { return false }
        resumeCombatAfterEvent = { [weak self] in
            guard let self = self, self.currentStage == stage, self.currentMap?.mapId == mapId,
                  self.isCurrentCombatant(attacker), self.isCurrentCombatant(defender) else { return false }
            run()
            return true
        }
        return true
    }
}
