// GameEngine drop 9 (step 4c-10): input — actions (pad / keyboard / touch buttons), analog sticks, pointer forwarding,
// tap / hover on the battle map and the town. Port of the matching members of GameEngine (APK v1.0.66).
//
// jadx notes (checked against the v1.0.66 smali of `onActionDown`):
//  * `$SwitchMap$...InputAction` is explicit in the dump: 1 UP, 2 DOWN, 3 LEFT, 4 RIGHT, 5 CONFIRM, 6 CANCEL, 7 PREV_UNIT,
//    8 NEXT_UNIT, 9 END_TURN, 10 MENU, 11 UNIT_LIST, 12 MINIMAP (jadx mislabels the case numbers with Unit.STATUS_* names).
//  * In the WAIT_DIR block jadx lost the `return`s: every case there (and the default) returns, so in the facing prompt the arrow
//    keys only turn the unit and CONFIRM / CANCEL only confirm / cancel - the cursor-move / select / cycle / end-turn switch below is NOT reached.
//  * `QUICK_SAVE` outside a battle falls through to the UI instead of returning.
//  * The first line `if (inputAction == null) {}` returns (nil cannot happen in Swift; the enum is non-optional).
//
// Coordinates passed to `onWorldTap` / `onWorldHover` are 640x480 framebuffer pixels; the app maps view points to them.

import Foundation

extension GameEngine {
    // MARK: - actions

    public func onActionDown(_ action: InputAction) {
        if action == .fastForward {
            fastForwardHeld = true
            return
        }
        if action == .speedCycle {
            if config.r2HoldMode {
                fastForwardHeld = true
                return
            }
            config.gameSpeed = (config.gameSpeed % 3) + 1
            config.save(platform)
            showBanner("배속 고정: " + config.getFixedSpeedName(), 1200)
            return
        }
        if action == .zoomToggle {
            config.zoomMode = (config.zoomMode + 1) % 3
            config.save(platform)
            let names = ["화면 맞춤 (4:3)", "전체 채우기", "확대 (1.25x)"]
            showBanner("화면 모드: " + names[config.zoomMode], 1200)
            return
        }
        if state == .storyScroll {
            if action == .confirm || action == .cancel {
                playHaptic(.confirm)
                let wasEnding = storyTitle == "ENDING"
                state = stateAfterStory
                if state == .title { ui?.onEnterTitle() }
                if wasEnding && state == .title {
                    ui?.showNotice(isFt2() ? "게임을 종료합니다. 수고하셨습니다." : "게임을 종료합니다．수고했습니다")
                }
            }
            return
        }
        if isStageCardVisible(currentNowMs()) { stageCardUntilMs = 0 }

        // Android v1.0.48: the EXP acknowledgement and the guild EXP flow own the input;
        // global shortcuts (cheat/settings/quick load) must not interrupt them.
        if ui?.isExpAckOpen ?? false {
            if action == .confirm || action == .cancel {
                ui?.closeAllOverlays()
                dismissExpWindow()
                playHaptic(.confirm)
                if state == .battlePlayer { offerCompletedPlayerTurn() }
            }
            return
        }
        if ui?.isExpFlowOverlayOpen ?? false {
            _ = ui?.onActionDown(action)
            return
        }

        if state != .launcher && state != .title {
            if (ui?.isShopOverlayOpen ?? false) && (action == .cheatMenu || action == .settings || action == .quickLoad) { return }
            if action == .cheatMenu {
                ui?.toggleCheatMenu()
                return
            }
            if action == .settings {
                ui?.openSettings()
                return
            }
            if action == .quickSave && isInBattleState() {
                ui?.requestQuickSave()
                return
            }
            if action == .quickLoad {
                ui?.requestQuickLoad()
                return
            }
        }
        // Android 1.0.4: confirm/cancel while the EXP bar window is visible only dismisses it and consumes the input
        // (otherwise the tap would open the status sheet of the enemy that was just hit).
        if (ui?.isNoOverlay ?? false) && isInBattleState() && isExpWindowVisible(currentNowMs())
            && (action == .confirm || action == .cancel) {
            dismissExpWindow()
            playHaptic(.confirm)
            return
        }
        if ui?.onActionDown(action) ?? false { return }

        if state == .event {
            if action == .confirm || action == .cancel {
                if eventVm.isWaitingForClick() { playHaptic(.confirm) }
                eventVm.onUserConfirm()
            } else if action == .menu {
                openBattleOrTownWindow(action)
            }
            return
        }
        if state == .town {
            if action == .menu || action == .unitList {
                openBattleOrTownWindow(action)
                return
            }
            if action == .confirm {
                playHaptic(.confirm)
                if townHoverSpot >= 0 { triggerTownSpot(townHoverSpot) } else { ui?.openTownMenu() }
                return
            }
            if action == .up || action == .left {
                playHaptic(.navigate)
                cycleTownSpot(-1)
            } else if action == .down || action == .right {
                playHaptic(.navigate)
                cycleTownSpot(1)
            }
            return
        }
        if isInBattleState() && (action == .menu || action == .unitList || action == .minimap) {
            openBattleOrTownWindow(action)
            return
        }
        guard state == .battlePlayer else { return }

        if battleSub == .waitDir && selectedUnit != nil {
            switch action {
            case .up: selectWaitDirection(3)
            case .down: selectWaitDirection(0)
            case .left: selectWaitDirection(2)
            case .right: selectWaitDirection(1)
            case .confirm: confirmWaitFacing()
            case .cancel: cancelBattleSub()
            default: break
            }
            return                                           // smali: every path of this block returns
        }
        switch action {
        case .up: moveCursor(0, -1)
        case .down: moveCursor(0, 1)
        case .left: moveCursor(-1, 0)
        case .right: moveCursor(1, 0)
        case .confirm: selectTileAtCursor()
        case .cancel: cancelBattleSub()
        case .prevUnit: cycleActiveAlly(-1)
        case .nextUnit: cycleActiveAlly(1)
        case .endTurn: ui?.confirmEndTurn()
        default: break
        }
    }

    func openBattleOrTownWindow(_ action: InputAction) {
        switch action {
        case .menu:
            ui?.openSystemMenu()
        case .unitList:
            ui?.openUnitSheet()
        case .minimap:
            if currentMap == nil { return }
            ui?.openMinimap()
        default:
            return
        }
        playHaptic(.confirm)
    }

    public func onActionUp(_ action: InputAction) {
        if action == .fastForward {
            fastForwardHeld = false
        } else if action == .speedCycle && config.r2HoldMode {
            fastForwardHeld = false
        }
    }

    /// Left stick (lx, ly) steps the cursor every 145 ms past a 0.55 dead zone; right stick (rx, ry) pans the camera in `update`.
    public func onAnalogSticks(_ lx: Float, _ ly: Float, _ rx: Float, _ ry: Float) {
        stickCamDx = rx
        stickCamDy = ry
        let now = JavaMath.currentTimeMillis()
        guard now - lastStickCursorMs >= 145 else { return }
        if ly < -0.55 {
            onActionDown(.up)
            lastStickCursorMs = now
        } else if ly > 0.55 {
            onActionDown(.down)
            lastStickCursorMs = now
        } else if lx < -0.55 {
            onActionDown(.left)
            lastStickCursorMs = now
        } else if lx > 0.55 {
            onActionDown(.right)
            lastStickCursorMs = now
        }
    }

    // MARK: - pointer

    public func onPointerDown(_ x: Float, _ y: Float) { ui?.onPointerDown(x, y) }
    public func onPointerMove(_ x: Float, _ y: Float, _ dragging: Bool) { ui?.onPointerMove(x, y, dragging) }
    public func onPointerUp(_ x: Float, _ y: Float) { ui?.onPointerUp(x, y) }
    public func onRightClick(_ x: Float, _ y: Float) { ui?.onRightClick(x, y) }

    // MARK: - picking

    /// Screen pixel -> tile. While choosing a move target a tile inside the highlighted range wins
    /// (flight landings over sky included); otherwise only real floor (terrain != 0) is picked.
    /// Android v1.0.43 dropped the any-tile fallback, so taps on empty sky or decoration select
    /// nothing instead of landing on a sky tile (unit sprites are still picked by `unitTileAtScreen`).
    func pickGroundTile(_ sx: Int, _ sy: Int) -> (x: Int, y: Int)? {
        guard let map = currentMap else { return nil }
        let px = sx + Int(camX)
        let py = sy + Int(camY)
        if battleSub == .moveSelect, moveHighlightTiles != nil,
           let t = map.mapPixelToTile(px, py, terrainOnly: false), Self.isTileInList(moveHighlightTiles, t.x, t.y) {
            return t
        }
        return map.mapPixelToTile(px, py, terrainOnly: true)
    }

    /// Units are picked by their sprite box (16 px either side, 52 px up / 10 px down from the tile centre);
    /// the unit nearest the camera (largest x + y) wins. Fallen party members stay selectable.
    func unitTileAtScreen(_ sx: Int, _ sy: Int) -> (x: Int, y: Int)? {
        guard let map = currentMap else { return nil }
        var best = -1
        var result: (x: Int, y: Int)? = nil
        for u in units {
            guard let u = u, u.isActive(), u.visible, !u.isWalking,
                  u.isAlive() || (u.team == 0 && u.status == 1) else { continue }
            let p = map.tileToMapPixel(u.mapX, u.mapY)
            let ux = p.x - Int(camX)
            let uy = p.y - Int(camY)
            if abs(sx - ux) <= 16 && sy >= uy - 52 && sy <= uy + 10 && u.mapX + u.mapY > best {
                best = u.mapX + u.mapY
                result = (u.mapX, u.mapY)
            }
        }
        return result
    }

    // MARK: - world tap / hover

    public func onWorldTap(_ x: Int, _ y: Int) {
        if state == .event || state == .storyScroll {
            onActionDown(.confirm)
            return
        }
        if state == .town {
            for i in 0..<GameData.FT2_TOWN_SPOTS.count where isTownSpotAvailable(i) && GameData.FT2_TOWN_SPOTS[i].contains(x, y) {
                playHaptic(.confirm)
                triggerTownSpot(i)
                return
            }
            playHaptic(.confirm)
            ui?.openTownMenu()
            return
        }
        guard state == .battlePlayer, let map = currentMap else { return }
        if isExpWindowVisible(currentNowMs()) {   // a tap only closes the EXP bar (Android 1.0.4)
            dismissExpWindow()
            playHaptic(.confirm)
            return
        }
        if battleSub == .waitDir, let u = selectedUnit {
            let p = map.tileToMapPixel(u.mapX, u.mapY)
            let dx = x - (p.x - Int(camX))
            let dy = y - ((p.y - Int(camY)) - 24)
            if abs(dx) > 52 || abs(dy) > 44 { return }
            if abs(dx) <= 14 && abs(dy) <= 14 {
                confirmWaitFacing()
                return
            }
            let dir = Self.calcQuadrantDir(dx, dy)
            if dir == u.dir { confirmWaitFacing() } else { selectWaitDirection(dir) }
            return
        }
        if let t = unitTileAtScreen(x, y) ?? pickGroundTile(x, y) {
            cursorX = t.x
            cursorY = t.y
            updateForecastForCursor()
            updateAoePreviewForCursor()
            selectTileAtCursor()
        }
    }

    public func onWorldHover(_ x: Int, _ y: Int) {
        if state == .town {
            townHoverSpot = -1
            for i in 0..<GameData.FT2_TOWN_SPOTS.count where isTownSpotAvailable(i) && GameData.FT2_TOWN_SPOTS[i].contains(x, y) {
                townHoverSpot = i
                return
            }
            return
        }
        guard state == .battlePlayer, let map = currentMap else { return }
        if battleSub == .waitDir, let u = selectedUnit {
            let p = map.tileToMapPixel(u.mapX, u.mapY)
            let dx = x - (p.x - Int(camX))
            let dy = y - ((p.y - Int(camY)) - 24)
            if abs(dx) <= 52 && abs(dy) <= 44 && (abs(dx) > 6 || abs(dy) > 6) {
                let dir = Self.calcQuadrantDir(dx, dy)
                if dir != u.dir { u.dir = dir }             // hover only turns the unit, no sound / haptic
            }
            return
        }
        if let t = unitTileAtScreen(x, y) ?? pickGroundTile(x, y), t.x != cursorX || t.y != cursorY {
            cursorX = t.x
            cursorY = t.y
            updateForecastForCursor()
            updateAoePreviewForCursor()
        }
    }
}
