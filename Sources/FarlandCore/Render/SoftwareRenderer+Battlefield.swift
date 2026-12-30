// Port of SoftwareRenderer.renderBattlefield and its helpers (latest unified APK; unit drawing was ported from v1.0.75, step 5a-2).
//
// Order of one frame (smali-verified call sequence):
//   background -> per iso diagonal d: [pass-0 layer parts of the diagonal's tiles] -> highlights -> units whose depth <= d ->
//   [pass-1 layer parts of the same tiles] -> units left over -> "hidden behind obstacle" ghosts (alpha 58) ->
//   battle effect / caster effect / spell sequence -> arrow flight -> cursor brackets -> HP bars + selection diamond ->
//   facing arrows -> combat numbers -> palette / fade -> dash zoom.
//
// Rebase v1.0.75 -> latest (smali diff of renderBattlefield, instruction by instruction):
//  * the separate whole-map "ground parts" pass is gone;
//  * `isRaisedOverRear` / `drawTilePartsFiltered` were deleted: the sweep now draws ALL pass-0 parts of a tile with `drawTileParts`
//    (no ground / tall split, no extra redraw for tiles raised over their rear neighbours);
//  * tile culling in both sweeps widened vertically: -280...660 became -360...720 (x stays -160...800).
//  `drawMapTiles` / `drawTilePartsFiltered` in SoftwareRenderer.swift stay for the old map viewer (`renderMap`) only.
//
// jadx traps found while porting (all checked in smali, so the Swift code uses the smali behaviour):
//  * combat-shake amplitude, arrow-flight progress and the dying-fade progress are FLOAT divisions (long-to-float + div-float)
//    although jadx prints `long / int`;
//  * HP bar colour: player units -> green while they can still move or act, grey (-9730699) when done; every other unit -> -1092784
//    (v1.0.66 jadx showed this inverted);
//  * v1.0.75 jadx output of drawUnitSprite is mangled (`!z3`, `isPlayerControlled() ||`); the instruction sequence is identical to
//    v1.0.66 except for the knocked-out-ally DEAD / DOWN2 selection, so the v1.0.66 logic plus that change is ported.

import Foundation

extension SoftwareRenderer {

    private static let turnDirNames = ["SOUTH", "EAST", "WEST", "NORTH"]

    // MARK: - renderBattlefield

    public func renderBattlefield(_ engine: GameEngine, _ nowMs: Int64) {
        let step = engine.getFt1EventPaletteStep(nowMs)
        mapWaterMode = engine.getMapWaterAnimMode()
        mapWaterMs = mapWaterMode > 0 ? engine.getMapWaterAnimMs(nowMs) : 0
        // Android v1.0.53: FT2 SUB 24 UI-only blackout — map & units cleared to black while
        // dialogue/CG (drawn by the UI layer) still show.
        if engine.isFt2() && engine.ft2BlackoutMode == 1 {
            ft1PaletteStep = step
            behindTerrainActive = false
            clear(argb(-16777216))
            applyPaletteAndFade(engine.palR, engine.palG, engine.palB, engine.whiteFlash, engine.getFadeAlpha())
            return
        }
        let blackoutMapOnly = engine.isFt2() && engine.ft2BlackoutMode == 2
        dash = engine.getDashPresentation(nowMs)
        guard let map = engine.currentMap else {
            ft1PaletteStep = step
            behindTerrainActive = false
            clear(argb(-16117990))
            worldScaleX = 1
            worldScaleY = 1
            worldLeft = Float(Int(engine.camX))
            worldTop = Float(Int(engine.camY))
            applyPaletteAndFade(engine.palR, engine.palG, engine.palB, engine.whiteFlash, engine.getFadeAlpha())
            return
        }
        var camX = Int(engine.camX)            // Java (int) cast truncates toward zero, as Swift's Int(Float) does
        var camY = Int(engine.camY)
        if nowMs < engine.screenShakeEndMs && engine.screenShakeAmp > 0 {
            let amp = engine.screenShakeAmp
            camX += ((nowMs / 32) & 1) == 0 ? amp : -amp
            var dy = max(1, amp / 2)
            if ((nowMs / 47) & 1) != 0 { dy = -dy }
            camY += dy
        }
        if nowMs < engine.combatShakeEndMs {
            let elapsed = max(Int64(0), nowMs - engine.combatShakeStartMs)
            let duration = Float(engine.combatShakeEndMs - engine.combatShakeStartMs)
            var amp = Int(JavaMath.round(Float(engine.combatShakeAmp) * (1.0 - Float(elapsed) / duration)))
            camX += ((elapsed / 30) & 1) == 0 ? amp : -amp
            if ((elapsed / 45) & 1) != 0 { amp = -amp }
            camY += amp / 2
        }

        beginMap(map, camX: camX, camY: camY, ft1Step: step, isFt2: engine.isFt2(), nowMs: nowMs,
                 blackoutMapOnly: blackoutMapOnly)

        let grid = map.gridSize
        let lastDiag = grid * 2 - 2
        let inBattle = engine.isInBattleState()
        if inBattle { buildHighlightMask(engine, map, grid) }
        // Android v1.0.10: during FT1 Death Fault the caster is drawn last (on top of the sheared map) instead of in the depth pass.
        let deathFaultActive = (engine.activeSpellSequence?.isDeathFault ?? false) && nowMs < engine.activeEffectEndMs
        let deathFaultCaster: Unit? = deathFaultActive ? engine.activeSpellSequence?.deathFaultCaster : nil
        // Android v1.0.43: FT1 gets obstacle transparency too (same option, default ON, a stored OFF
        // stays OFF). FT1 maps carry tall pass-0 terrain and distant scenery, so instead of the FT2
        // after-the-fact ghost, each unit's silhouette is kept in painter order and only opaque map
        // pixels painted in front of it blend the unit through (see BmpImage.blit behindTerrain).
        behindTerrainActive = !engine.isFt2() && engine.config.showHiddenBehindObstacles && inBattle
            && !deathFaultActive
        if behindTerrainActive {
            for i in 0..<behindTerrain.count { behindTerrain[i] = 0 }
        }

        // Android v1.0.53: FT2 SUB 33(uid, 1) assigns Z-priority 5 — those sprites (e.g. the
        // STAGE47 minecart front wall) draw above all map tiles and normal actors.
        var list: [Unit] = []
        var frontOverlay: [Unit] = []
        for case let u? in engine.units
        where u.isActive() && u.visible
            && (u.isAlive() || u.dyingUntilMs > nowMs || u.team == 7 || u.customApdName != nil || SoftwareRenderer.isKnockedOutAlly(u)
                || SoftwareRenderer.isEventFallenUnit(engine, u)) {
            if u.eventDepthLayer > 0 { frontOverlay.append(u) } else { list.append(u) }
        }
        depthNowMs = nowMs
        list.sort {
            unitDepthDiag(engine, $0) * 1000 + $0.eventDepthLayer * 200 + $0.slotIndex
                < unitDepthDiag(engine, $1) * 1000 + $1.eventDepthLayer * 200 + $1.slotIndex
        }
        frontOverlay.sort {
            unitDepthDiag(engine, $0) * 1000 + $0.slotIndex < unitDepthDiag(engine, $1) * 1000 + $1.slotIndex
        }
        if blackoutMapOnly {
            // Android v1.0.53: FT2 SUB 30 — hide the map completely, draw only sprites on pitch-black.
            behindTerrainActive = false
            for u in list { drawUnitSprite(engine, map, u, camX, camY, nowMs, 255) }
            for u in frontOverlay { drawUnitSprite(engine, map, u, camX, camY, nowMs, 255) }
            applyPaletteAndFade(engine.palR, engine.palG, engine.palB, engine.whiteFlash, engine.getFadeAlpha())
            return
        }

        var next = 0
        var d = 0
        while d <= lastDiag {
            let gxStart = max(0, d - grid + 1)
            let gxEnd = min(grid - 1, d)
            var gx = gxStart
            while gx <= gxEnd {
                let gy = d - gx
                if let tile = map.getTile(gx, gy) {
                    let sx = ((gx - gy) * 32 + map.originX) - camX
                    let sy = (((gx + gy) * 16 + map.originY) - tile.height * 8) - camY
                    if !(sx < -160 || sx > 800 || sy < -360 || sy > 720) {
                        drawTileParts(map, tile, sx, sy, pass: 0, alpha: 255)
                    }
                }
                gx += 1
            }
            if inBattle {
                drawHighlightsOnDiagonal(engine, map, grid, d, gxStart, gxEnd, camX, camY, nowMs)
            }
            while next < list.count && unitDepthDiag(engine, list[next]) <= d {
                if list[next] !== deathFaultCaster { drawUnitSprite(engine, map, list[next], camX, camY, nowMs, 255) }
                next += 1
            }
            gx = gxStart
            while gx <= gxEnd {
                let gy = d - gx
                if let tile = map.getTile(gx, gy) {
                    let sx = ((gx - gy) * 32 + map.originX) - camX
                    let sy = (((gx + gy) * 16 + map.originY) - tile.height * 8) - camY
                    if !(sx < -160 || sx > 800 || sy < -360 || sy > 720) {
                        drawTileParts(map, tile, sx, sy, pass: 1, alpha: 255)
                    }
                }
                gx += 1
            }
            d += 1
        }
        while next < list.count {
            if list[next] !== deathFaultCaster { drawUnitSprite(engine, map, list[next], camX, camY, nowMs, 255) }
            next += 1
        }
        for u in frontOverlay where u !== deathFaultCaster {
            drawUnitSprite(engine, map, u, camX, camY, nowMs, 255)
        }

        behindTerrainActive = false
        // Android v1.0.43: hidden treasures sparkle on the battlefield in both remasters.
        if inBattle && !deathFaultActive { drawTreasureHints(engine, map, camX, camY, nowMs) }
        if engine.isFt2() && engine.config.showHiddenBehindObstacles && inBattle && !deathFaultActive {
            for u in list where u.isPlayerControlled() || u.isEnemy() {
                if isUnitBehindMapObstacle(engine, map, u, list) {
                    drawUnitSprite(engine, map, u, camX, camY, nowMs, 58)
                }
            }
        }

        drawBattleEffects(engine, map, camX, camY, nowMs)
        drawArrowFlight(engine, map, camX, camY, nowMs)

        if inBattle && engine.battleSub != .waitDir && map.inBounds(engine.cursorX, engine.cursorY) {
            let p = SoftwareRenderer.cursorTileToMapPixel(map, engine.cursorX, engine.cursorY)
            drawCursorBracketsOverlay(p.x - camX, p.y - camY, timeMs: nowMs)
        }

        if engine.isInBattleState() && !deathFaultActive {
            for u in list where u.isAlive() && u.team != 7 && !u.isFt1Scenery() {
                let pos = unitScreenPos(engine, map, u, camX, camY)
                if u === engine.selectedUnit {
                    drawIsoDiamond(pos.x, pos.y, UiColor.accent, 65, argb(-1))
                }
                let bx = pos.x - 14
                let by = pos.y + 11
                let w = u.maxHp > 0 ? max(1, (u.curHp * 28) / u.maxHp) : 0
                let color: UInt32
                if u.isPlayerControlled() {
                    color = (u.canMove || u.canAct) ? UiColor.hpGreen : argb(-9730699)
                } else {
                    color = argb(-1092784)
                }
                drawAlphaRect(bx - 1, by - 1, 30, 5, argb(-16777216), 195)
                drawAlphaRect(bx, by, w, 3, color, 245)
            }
            if engine.battleSub == .waitDir, let su = engine.selectedUnit, su.isAlive() {
                let pos = unitScreenPos(engine, map, su, camX, camY)
                drawTurnDirectionArrows(engine, pos.x, pos.y, su.dir & 3, nowMs)
            }
        }
        drawCombatNumbers(engine, camX, camY, nowMs)
        applyPaletteAndFade(engine.palR, engine.palG, engine.palB, engine.whiteFlash, engine.getFadeAlpha())
        if dash != nil { zoomOnDash(camX, camY, nowMs) }
    }

    // MARK: - highlight mask

    private func buildHighlightMask(_ engine: GameEngine, _ map: Fm2Map, _ grid: Int) {
        let n = grid * grid
        if highlightMask.count < n {
            highlightMask = [UInt8](repeating: 0, count: n)
        } else {
            for i in 0..<n { highlightMask[i] = 0 }
        }
        // Android v1.0.47: hovering an enemy during the ally wait paints its range first;
        // ally move/action highlights still draw over it.
        if let range = engine.hoveredEnemyRange() { range.copyTo(&highlightMask) }
        func mark(_ tiles: [[Int]]?, _ bit: UInt8) {
            guard let tiles = tiles else { return }
            for t in tiles where t[0] >= 0 && t[0] < grid && t[1] >= 0 && t[1] < grid {
                highlightMask[t[1] * grid + t[0]] |= bit
            }
        }
        mark(engine.moveHighlightTiles, 1)
        mark(engine.actionHighlightTiles, 2)
        mark(engine.aoePreviewTiles, 4)
        if engine.battleSub != .waitDir && map.inBounds(engine.cursorX, engine.cursorY) {
            highlightMask[engine.cursorY * grid + engine.cursorX] |= 8
        }
    }

    private func drawHighlightsOnDiagonal(_ engine: GameEngine, _ map: Fm2Map, _ grid: Int, _ d: Int,
                                          _ gxStart: Int, _ gxEnd: Int, _ camX: Int, _ camY: Int, _ nowMs: Int64) {
        let support = engine.actionHighlightSupport
        let actionColor = support ? UiColor.hpGreen : argb(-46261)
        let actionEdge = support ? argb(-3604512) : argb(-12080)
        var gx = gxStart
        while gx <= gxEnd {
            let gy = d - gx
            let m = Int(highlightMask[gy * grid + gx])
            if m != 0 {
                let p = map.tileToMapPixel(gx, gy)
                let x = p.x - camX
                let y = p.y - camY
                if (m & Int(EnemyRange.move)) != 0 {
                    drawIsoDiamond(x, y, 0xFF16_8CFF, 144,
                                   (m & Int(EnemyRange.attack)) != 0 ? 0xFFFF_7661 : 0xFFAE_F2FF)
                } else if (m & Int(EnemyRange.attack)) != 0 {
                    drawIsoDiamond(x, y, 0xFFEB_3448, 144, 0xFFFF_B3A5)
                }
                if (m & 1) != 0 {
                    // Android v1.0.31: high-contrast vivid blue with a bright edge on every terrain,
                    // originalUi or not (the original faint tint was barely visible on phones).
                    drawIsoDiamond(x, y, 0xFF1E_88FF, 155, 0xFFE6_F7FF)
                }
                if (m & 2) != 0 {
                    if engine.battleSub == .moveSelect {
                        // Enemies directly attackable from the current tile glow vivid red
                        // alongside the blue move tiles (Android v1.0.31).
                        drawIsoDiamond(x, y, 0xFFFF_3333, 175, 0xFFFF_E5E5)
                    } else if !support && engine.battleSub == .attackSelect {
                        if let u = engine.findUnitAt(gx, gy), u.isEnemy() {
                            drawIsoDiamond(x, y, 0xFFFF_3333, 175, 0xFFFF_E5E5)
                        } else {
                            drawIsoDiamond(x, y, 0xFFFF_5252, 110, 0xFFFF_CCCC)
                        }
                    } else {
                        drawIsoDiamond(x, y, actionColor, 145, actionEdge)
                    }
                }
                if (m & 4) != 0 { drawIsoDiamond(x, y, argb(-16121), 145, argb(-2659)) }
                if (m & 8) != 0 {
                    let cp = SoftwareRenderer.cursorTileToMapPixel(map, gx, gy)
                    drawCursorDiamondBase(cp.x - camX, cp.y - camY, timeMs: nowMs)
                }
            }
            gx += 1
        }
    }

    /// Android v1.0.49: when the cursor traverses an obstacle tile (blockA != 0 or terrain == 0),
    /// anchor the cursor diamond at the surrounding floor height instead of floating atop the
    /// tall wall/tree elevation.
    static func cursorTileToMapPixel(_ map: Fm2Map, _ gx: Int, _ gy: Int) -> (x: Int, y: Int) {
        var p = map.tileToMapPixel(gx, gy)
        guard let t = map.getTile(gx, gy), t.blockA != 0 || t.terrain == 0 else { return p }
        var minFloor = Int.max
        for d in 0..<4 {
            if let nt = map.getTile(gx + Pathfinder.DX[d], gy + Pathfinder.DY[d]),
               nt.blockA == 0 && nt.terrain != 0 {
                minFloor = min(minFloor, nt.height)
            }
        }
        if minFloor != Int.max && t.height > minFloor {
            p.y = (gx + gy) * 16 + map.originY - minFloor * 8
        }
        return p
    }

    // MARK: - unit helpers

    static func isKnockedOutAlly(_ u: Unit) -> Bool {
        // Android v1.0.53: guest allies in party slots (John uid 23) also lie down when knocked out.
        u.isPlayerControlled() && u.status == Unit.STATUS_DEAD
    }

    /// Android v1.0.32: during event cutscenes (FT1 EVENT08 T.T., EVENT09 Gant before/during SUB 21), fallen named
    /// bosses and event-posed fallen units stay visible instead of vanishing until a later opcode poses them.
    static func isEventFallenUnit(_ engine: GameEngine, _ u: Unit) -> Bool {
        if (u.status != Unit.STATUS_DEAD && u.curHp > 0) || engine.isInBattleState() { return false }
        return u.eventPosed || u.isBossOrNamed(engine.data)
    }

    /// Depth diagonal for painter ordering. An FT1 scripted clip with forward displacement ("shadowN"/"damageN"
    /// of T.T.'s CHAR_16G clones) can carry a sprite 64 px forward of its tile; ordering it by the tile let the
    /// nearer tiles paint over its body (Android v1.0.30, FT1 06 complete). Forward moves deepen the order.
    /// Android v1.0.51: FT2 vertical drops (T.T. B.FALL M0,800 into the STAGE42 boathouse hole) must keep
    /// their tile depth so foreground floor panels mask them into the hole instead of drawing them over it.
    private func unitDepthDiag(_ engine: GameEngine, _ u: Unit) -> Int {
        var base = unitTileDepthDiag(engine, u)
        if !engine.isFt2() && u.scriptedAnimDisplacement && u.hasScriptedAnimation() {
            if let anim = engine.getSpriteForUnit(u)?.findAnim(u.activeAnimName, u.dir) {
                let elapsed = (depthNowMs - u.animStartMs) * Int64(max(1, engine.getEffectiveSpeed()))
                let dy = ApdSprite.moveYAt(anim, elapsed, u.animLoop)
                if dy > 0 { base += dy / 16 }
            }
        }
        return base
    }

    private func unitTileDepthDiag(_ engine: GameEngine, _ u: Unit) -> Int {
        if let p = engine.getPlayerMovePreview(u) { return p.x + p.y }
        if u.isWalking { return max(u.mapX + u.mapY, u.walkFromX + u.walkFromY) }
        return u.mapX + u.mapY
    }

    private func unitScreenPos(_ engine: GameEngine, _ map: Fm2Map, _ u: Unit, _ camX: Int, _ camY: Int) -> (x: Int, y: Int) {
        if let s = u.scriptedScreenPosition { return (s[0], s[1]) }
        if u.isWalking {
            let a = map.tileToMapPixel(u.walkFromX, u.walkFromY)
            let b = map.tileToMapPixel(u.mapX, u.mapY)
            let x = Int(Float(a.x) + Float(b.x - a.x) * u.walkProgress)
            let y = Int(Float(a.y) + Float(b.y - a.y) * u.walkProgress)
            return ((x - camX) + Int(u.renderOffX), (y - camY) + Int(u.renderOffY))
        }
        let preview = engine.getPlayerMovePreview(u)
        let p = map.tileToMapPixel(preview?.x ?? u.mapX, preview?.y ?? u.mapY)
        return ((p.x - camX) + Int(u.renderOffX), (p.y - camY) + Int(u.renderOffY))
    }

    /// A unit is "behind" an obstacle when a tall layer part of its own tile or of the tiles in front of it covers it,
    /// unless another unit already stands directly in front (then the ghost would only add noise).
    private func isUnitBehindMapObstacle(_ engine: GameEngine, _ map: Fm2Map, _ u: Unit, _ list: [Unit]) -> Bool {
        let pu = engine.getPlayerMovePreview(u)
        let ux = pu?.x ?? u.mapX
        let uy = pu?.y ?? u.mapY
        for o in list where o !== u {
            let po = engine.getPlayerMovePreview(o)
            let dx = (po?.x ?? o.mapX) - ux
            let dy = (po?.y ?? o.mapY) - uy
            let sum = dx + dy
            if dx >= 0 && dy >= 0 && sum >= 1 && sum <= 2 && abs(dx - dy) <= 1 { return false }
        }
        if let tile = map.getTile(ux, uy) {
            for part in tile.parts where part.layerPass == 1 && part.srcBottom - part.srcTop >= 32 { return true }
        }
        let offsets = [[1, 0], [0, 1], [1, 1], [2, 1], [1, 2]]
        for o in offsets {
            if let tile = map.getTile(o[0] + ux, o[1] + uy) {
                for part in tile.parts where (part.layerPass == 1 || part.offY < -44) && part.srcBottom - part.srcTop >= 48 {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - opt-in render trace (diagnostics)

    /// Receives one line when what is drawn for an event unit changes (sheet / clip / frame / scripted flag).
    public static var traceSink: ((String) -> Void)?
    private static var traceLastDraw: [Int: String] = [:]
    private static var traceFrameDraws: [Int: Int] = [:]
    private static var traceLastRenderNow: Int64 = 0

    private func traceDraw(_ engine: GameEngine, _ unit: Unit, _ sheet: ApdSprite?, _ clip: ApdSprite.Animation?,
                           _ time: Int64, _ now: Int64, _ scripted: Bool, _ flipped: Bool) {
        guard let sink = SoftwareRenderer.traceSink, engine.state == .event, unit.unitId <= 2 || unit.unitId >= 100 else { return }
        if now != SoftwareRenderer.traceLastRenderNow {
            SoftwareRenderer.traceLastRenderNow = now
            for (k, n) in SoftwareRenderer.traceFrameDraws where n > 1 { sink("t=\(now) DUP-DRAW unit\(k) x\(n)") }
            SoftwareRenderer.traceFrameDraws.removeAll()
        }
        SoftwareRenderer.traceFrameDraws[unit.unitId, default: 0] += 1
        var frame = -1
        if let c = clip, !c.steps.isEmpty {
            var t = time
            if unit.animLoop { let m = Int64(c.totalDurationMs); t = ((t % m) + m) % m }
            var acc: Int64 = 0
            frame = c.steps[c.steps.count - 1].frameIndex
            for st in c.steps {
                let end = acc + Int64(max(16, st.durationMs))
                if t < end { frame = st.frameIndex; break }
                acc = end
            }
        }
        let sheetId = sheet.map { String(UInt(bitPattern: ObjectIdentifier($0).hashValue) % 100000) } ?? "nil"
        let d = "\(unit.activeAnimName)|sheet=\(sheetId)|clip=\(clip != nil)|frame=\(frame)|scripted=\(scripted)|flip=\(flipped)|speed=\(engine.getEffectiveSpeed())|loop=\(unit.animLoop)"
        if SoftwareRenderer.traceLastDraw[unit.unitId] != d {
            SoftwareRenderer.traceLastDraw[unit.unitId] = d
            sink("t=\(now) draw unit\(unit.unitId) \(d) elapsed=\(time)")
        }
    }

    // MARK: - drawUnitSprite

    private func drawUnitSprite(_ engine: GameEngine, _ map: Fm2Map, _ unit: Unit, _ camX: Int, _ camY: Int,
                                _ now: Int64, _ baseAlpha: Int) {
        let pos = unitScreenPos(engine, map, unit, camX, camY)
        let scripted = unit.hasScriptedAnimation()
        let applyMove = scripted && unit.scriptedAnimDisplacement
        let isDashAttacker = dash != nil && unit === dash!.attacker
        let progress: Float = isDashAttacker ? dash!.progress(now) : 0
        var offX = 0, offY = 0
        var px = pos.x, py = pos.y
        if isDashAttacker, let ds = dash {
            let from = map.tileToMapPixel(ds.fromX, ds.fromY)
            offX = (from.x - camX) - pos.x
            offY = (from.y - camY) - pos.y
            let k = max(Float(0), 1.0 - progress * 2.0)
            px = pos.x + Int(JavaMath.round(Float(offX) * k))
            py = pos.y + Int(JavaMath.round(k * Float(offY)))
        }
        // Android v1.0.49: a displaced scripted clip (APD M<x>,<y>) can start far off-screen and move
        // in, so its cull margin is wider.
        let margin = applyMove ? 320 : 96
        if px < -margin || px > 640 + margin || py < -margin || py > 480 + margin { return }

        var alpha = baseAlpha
        if unit.spriteAlpha < 0.99 && baseAlpha == 255 {
            alpha = max(0, min(255, Int(Float(baseAlpha) * unit.spriteAlpha)))
            if alpha <= 3 { return }
        }

        let koPose = engine.isFt2() ? "DEAD" : "DOWN_DAMAGE"
        if SoftwareRenderer.isEventFallenUnit(engine, unit) && !unit.hasScriptedAnimation()
            && unit.activeAnimName != koPose {
            unit.activeAnimName = koPose
            unit.animLoop = false
            unit.animStartMs = now - 60000
        }

        let knocked = SoftwareRenderer.isKnockedOutAlly(unit)
        if knocked && !(unit.dyingUntilMs > now || unit.activeAnimName == koPose) {
            // Android v1.0.12 — FT.EXE 0x42a283 picks the body clip by status: status 1 (knocked out) -> DOWN_DAMAGE for every class,
            // with the SYSTEM.APD "DEAD" angel drawn over it. FT2 uses the sheet's DEAD clip.
            unit.activeAnimName = koPose
            unit.animLoop = false
            unit.animStartMs = now - 60000
        }

        let drawAlpha: Int
        if unit.isAlive() || unit.dyingUntilMs <= now || baseAlpha != 255
            || SoftwareRenderer.isEventFallenUnit(engine, unit) {
            let finished = unit.isPlayerControlled() && !unit.canMove && !unit.canAct && engine.isInBattleState() && baseAlpha == 255 && unit.status != Unit.STATUS_CONFUSE
            drawAlpha = finished ? 200 : alpha
        } else {
            let span = max(Int64(1), unit.dyingUntilMs - unit.dyingStartMs)
            let fade = max(Float(0), min(Float(1), Float(now - unit.dyingStartMs) / Float(span)))   // float division (smali)
            var a = ((now - unit.dyingStartMs) / 55) % 2 == 0 ? 255 : 130
            if !knocked { a = max(0, Int((1.0 - fade) * Float(a))) }
            if a <= 4 { return }
            drawAlpha = a
        }

        // size ring under the unit (system.apd SMALL.M / MIDDLE.M / LARGE.M / HUGE.M)
        // Android v1.0.49: FT2 SUB 2 can force the shadow under a cutscene prop (forceEventShadow).
        if baseAlpha == 255 && ((unit.team != 7 && !unit.isFt1Scenery()
            && (unit.customApdName == nil || unit.customApdName!.isEmpty)) || unit.forceEventShadow) {
            let flag = unit.forceEventShadow ? 2 : (engine.data?.getRace(unit.raceId)?.spriteFlag ?? 2)
            if flag > 0, let sys = engine.getSpriteCached("system") {
                let name = flag == 1 ? "SMALL.M" : (flag == 2 ? "MIDDLE.M" : (flag == 3 ? "LARGE.M" : "HUGE.M"))
                if let ring = sys.anims[name] {
                    sys.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: px, y: py, anim: ring, timeMs: 0, loop: false, flip: false,
                                       applyMove: false, alpha: drawAlpha, eventStep: ft1PaletteStep)
                }
            }
        }

        let flash = (unit.hitFlashUntilMs > now && baseAlpha == 255) ? (((now / 35) & 1) == 0 ? -2 : 2) : 0

        if let sheet = engine.getSpriteForUnit(unit) {
            // Android v1.0.53: FT2 Behemoth (race 23) / Final Boss (race 73) always render
            // front-facing (dir 0, never flipped) outside scripted cutscene clips.
            let fixedFront = !scripted && unit.hasFixedFrontFacing(engine.isFt2())
            let dir = fixedFront ? 0 : (engine.getPlayerMovePreview(unit)?.dir ?? unit.dir)
            let clip = sheet.findAnim(unit.activeAnimName, dir)
            let flipped = scripted ? unit.scriptedAnimFlipped : (!fixedFront && ApdSprite.isDirFlipped(dir))
            var elapsed = now - unit.animStartMs
            if scripted || unit.activeAnimName == "DASH_ATTACK1" || GameEngine.runsAtGameSpeed(unit) {
                elapsed *= Int64(max(1, engine.getEffectiveSpeed()))
                if GameEngine.runsAtGameSpeed(unit) { elapsed = Int64(Float(elapsed) * engine.battleRunRate()) }
            }
            var time = elapsed
            if isDashAttacker, let clip = clip {
                if baseAlpha == 255 {
                    let trail = sheet.hasExactOrPrefixedAnim("DASH_ATTACK1C") ? sheet.findAnim("DASH_ATTACK1C", unit.dir) : clip
                    if let trail = trail {
                        var n = 3
                        while n >= 1 {
                            let f3 = progress - Float(n) * 0.055
                            if f3 < 0 || progress > 0.66 {
                                // no ghost
                            } else if offX == 0 && offY == 0 {
                                // no ghost
                            } else {
                                let k = max(Float(0), 1.0 - f3 * 2.0)
                                sheet.drawAnimAtTime(&fb, dstW: 640, dstH: 480,
                                                     x: pos.x + Int(JavaMath.round(Float(offX) * k)),
                                                     y: pos.y + Int(JavaMath.round(k * Float(offY))),
                                                     anim: trail, timeMs: Int64(Float(trail.totalDurationMs) * f3),
                                                     loop: false, flip: flipped, applyMove: false, alpha: (4 - n) * 35)
                            }
                            n -= 1
                        }
                    }
                }
                time = Int64(Float(clip.totalDurationMs) * progress)
            }
            traceDraw(engine, unit, sheet, clip, time, now, scripted, flipped)
            // FT1 flyers hover 48 px above the ground while moving (FT.EXE 0x449a6a); the size ring stays on the ground.
            sheet.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: px + flash, y: py - Int(JavaMath.round(unit.flightLift)), anim: clip, timeMs: time,
                                 loop: unit.animLoop, flip: flipped, applyMove: applyMove, alpha: drawAlpha,
                                 eventStep: ft1PaletteStep)
            // Android v1.0.43: keep the actual silhouette in painter order so only opaque map pixels
            // in front reveal the unit (FT1 obstacle transparency; allies and enemies, alive only).
            if behindTerrainActive && unit.isAlive() && (unit.isAllySide() || unit.isEnemy()) {
                sheet.drawAnimAtTime(&behindTerrain, dstW: 640, dstH: 480, x: px + flash,
                                     y: py - Int(JavaMath.round(unit.flightLift)), anim: clip, timeMs: time,
                                     loop: unit.animLoop, flip: flipped, applyMove: applyMove, alpha: 255,
                                     eventStep: ft1PaletteStep)
            }
        } else {
            drawAlphaRect((px - 10) + flash, pos.y - 26, 20, 26,
                          unit.isPlayerControlled() ? UiColor.mpBlue : argb(-42406), drawAlpha)
        }

        drawFt1StatusOverlay(engine, unit, px, py, drawAlpha, now)

        if baseAlpha == 255 && now >= unit.eventSweatStartMs && now < unit.eventSweatEndMs,
           let sys = engine.getSpriteCached("system"), let sweat = sys.findAnim("SWEAT", unit.dir) {
            let t = ((now - unit.eventSweatStartMs) * Int64(sweat.totalDurationMs)) / (unit.eventSweatEndMs - unit.eventSweatStartMs)
            sys.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: px, y: py, anim: sweat, timeMs: t, loop: false,
                               flip: ApdSprite.isDirFlipped(unit.dir), applyMove: true, alpha: drawAlpha,
                               eventStep: ft1PaletteStep)
        }
    }

    /// Android v1.0.12 — FT.EXE 0x42a3b3..0x42a414: a looping SYSTEM.APD clip over the unit by status —
    /// 1 DEAD (allies only), 2 POISON, 3 SLEEP, 6 MUTE, 7 CHARM; 4 and 5 have none.
    static let statusOverlayLiftY = 0x38

    private func drawFt1StatusOverlay(_ engine: GameEngine, _ unit: Unit, _ sx: Int, _ sy: Int, _ drawAlpha: Int, _ now: Int64) {
        if engine.isFt2() || unit.team == Unit.TEAM_OBJECT || !engine.isInBattleState() { return }
        let clipName: String?
        switch unit.status {
        case Unit.STATUS_DEAD: clipName = (unit.team == Unit.TEAM_PLAYER && unit.dyingUntilMs <= now) ? "DEAD" : nil
        case Unit.STATUS_POISON: clipName = "POISON"
        case Unit.STATUS_SLEEP: clipName = "SLEEP"
        case Unit.STATUS_SILENCE: clipName = "MUTE"
        case Unit.STATUS_CONFUSE: clipName = "CHARM"
        default: clipName = nil
        }
        guard let name = clipName, let system = engine.getSpriteCached("system"), let clip = system.anims[name] else { return }
        // FT.EXE 0x42a4e4: the status clip is positioned at the unit's tile point minus 0x38 (56 px), i.e. over the head.
        system.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: sx, y: sy - SoftwareRenderer.statusOverlayLiftY, anim: clip, timeMs: now, loop: true, flip: false,
                              applyMove: true, alpha: drawAlpha, eventStep: ft1PaletteStep)
    }

    // MARK: - hidden treasure hints (Android v1.0.43)

    /// Triangle pulse over 1200 ms: 0 at multiples of 1200, 1 at +600 (Java `treasurePulse`).
    public static func treasurePulse(_ nowMs: Int64) -> Float {
        1.0 - Float(abs(nowMs % 1200 - 600)) / 600.0
    }

    private func drawTreasureHints(_ engine: GameEngine, _ map: Fm2Map, _ camX: Int, _ camY: Int, _ nowMs: Int64) {
        for case let item? in engine.units {
            guard engine.isHiddenTreasure(item), map.inBounds(item.mapX, item.mapY) else { continue }
            let p = map.tileToMapPixel(item.mapX, item.mapY)
            let x = p.x - camX, y = p.y - camY
            if x < -24 || x > 640 + 24 || y < -20 || y > 480 + 20 { continue }
            let pulse = SoftwareRenderer.treasurePulse(nowMs + Int64(item.mapX * 97 + item.mapY * 53))
            let radius = 4 + Int(JavaMath.round(5 * pulse))
            // Four-point glint on the cell, with a dark rim on snow or light floors.
            for dy in -radius...radius {
                let edge = abs(dy)
                let half = edge == 0 ? radius : max(0, radius / (edge + 1) - 1)
                drawAlphaRect(x - half - 1, y + dy, half * 2 + 3, 1, 0xFF64_370C, 180)
                drawAlphaRect(x - half, y + dy, half * 2 + 1, 1, 0xFFFF_CA28, 245)
            }
            drawAlphaRect(x - 1, y - 2, 3, 5, 0xFFFF_FFFF, 255)
            drawAlphaRect(x - 2, y - 1, 5, 3, 0xFFFF_FFFF, 255)
        }
    }

    // MARK: - battle effects, arrows, numbers, facing arrows

    private func drawBattleEffects(_ engine: GameEngine, _ map: Fm2Map, _ camX: Int, _ camY: Int, _ now: Int64) {
        if let seq = engine.activeSpellSequence, seq.isDeathFault, now < engine.activeEffectEndMs {
            let elapsed = max(0, (now - engine.activeEffectStartMs) * Int64(engine.activeEffectSpeed))
            renderDeathFault(engine, map, seq, camX, camY, now, elapsed)
            return
        }
        guard let apd = engine.activeEffectApd, now < engine.activeEffectEndMs else { return }
        let speed = Int64(engine.activeEffectSpeed)
        let t = (now - engine.activeEffectStartMs) * speed
        // Android v1.0.10 — FT2 0x43b3d7..0x43b403 (Banish #29): halve the battlefield RGB beneath the bright spell pillars.
        if engine.activeSpellSequence?.dimsBattlefield ?? false {
            for p in 0..<fb.count { fb[p] = 0xFF000000 | ((fb[p] & 0x00FEFEFE) >> 1) }
        }
        let t2 = t - Int64(engine.activeEffectOpeningDelayMs)
        if let clip = engine.activeEffectClip, engine.showPrimaryBattleEffect(), t2 >= 0, t2 < Int64(clip.totalDurationMs) {
            if engine.activeEffectScreenCentered {
                apd.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: 320, y: 240, anim: clip, timeMs: t2, loop: false, flip: false,
                                   applyMove: true, alpha: 255)
            } else if !engine.activeEffectTiles.isEmpty {
                for t in engine.activeEffectTiles {
                    let p = map.tileToMapPixel(t[0], t[1])
                    apd.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: p.x - camX, y: p.y - camY, anim: clip, timeMs: t2, loop: false,
                                       flip: false, applyMove: true, alpha: 255)
                }
            } else if engine.activeEffectTargets.isEmpty {
                let p = map.tileToMapPixel(engine.activeEffectX, engine.activeEffectY)
                apd.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: p.x - camX, y: p.y - camY, anim: clip, timeMs: t2, loop: false,
                                   flip: false, applyMove: true, alpha: 255)
            } else {
                for target in engine.activeEffectTargets {
                    let p = map.tileToMapPixel(target.mapX, target.mapY)
                    apd.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: p.x - camX, y: p.y - camY, anim: clip, timeMs: t2, loop: false,
                                       flip: false, applyMove: true, alpha: 255)
                }
            }
        }
        if let caster = engine.activeCasterEffectClip, now >= engine.activeCasterEffectStartMs {
            let tc = (now - engine.activeCasterEffectStartMs) * speed
            if tc < Int64(caster.totalDurationMs) {
                let p = map.tileToMapPixel(engine.activeCasterEffectX, engine.activeCasterEffectY)
                apd.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: p.x - camX, y: p.y - camY, anim: caster, timeMs: tc, loop: false,
                                   flip: false, applyMove: true, alpha: 255)
            }
        }
        engine.activeSpellSequence?.render(&fb, 640, 480, camX, camY, t)
    }

    /// Android v1.0.10 — FT.EXE 0x410960..0x410bff & 0x413c37..0x413d79 (Death Fault #61): split the rendered battlefield along the
    /// 2:1 isometric diagonal through the caster and shear the halves apart over 4000ms (d = 0..40, ±2d in X and ±d in Y), exposing black
    /// void along the shifted edges, darkening the terrain after 1000ms and drawing the caster on top.
    private func renderDeathFault(_ engine: GameEngine, _ map: Fm2Map, _ seq: SpellEffectSequence,
                                  _ camX: Int, _ camY: Int, _ nowMs: Int64, _ elapsedMs: Int64) {
        let W = 640, H = 480
        let src = fb
        let cx = seq.deathFaultWorldX - camX
        let cy = seq.deathFaultWorldY - camY
        let d = max(0, min(40, Int((Float(elapsedMs) / 100.0).rounded())))
        let dir = seq.deathFaultDir
        let slash = (dir == 0 || dir == 3)
        let dxL = -2 * d, dyL = slash ? d : -d
        let dxR = 2 * d, dyR = slash ? -d : d
        var shade = 256
        if elapsedMs > 1000 {
            let fadeMs = min(2600, elapsedMs - 1000)
            shade = Int(256 - (208 * fadeMs) / 2600)
        }
        for y in 0..<H {
            let splitX = slash ? (cx + 2 * (cy - y)) : (cx + 2 * (y - cy))
            let rowOff = y * W
            for x in 0..<W {
                if d > 0 && abs(x - splitX) <= 1 {
                    fb[rowOff + x] = 0xFF000000
                    continue
                }
                let sx: Int, sy: Int
                if x < splitX { sx = x - dxL; sy = y - dyL } else { sx = x - dxR; sy = y - dyR }
                if sx < 0 || sx >= W || sy < 0 || sy >= H {
                    fb[rowOff + x] = 0xFF000000
                } else {
                    var px = src[sy * W + sx]
                    if shade < 256 {
                        let r = (Int((px >> 16) & 0xFF) * shade) >> 8
                        let g = (Int((px >> 8) & 0xFF) * shade) >> 8
                        let b = (Int(px & 0xFF) * shade) >> 8
                        px = 0xFF000000 | (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
                    }
                    fb[rowOff + x] = px
                }
            }
        }
        if let caster = seq.deathFaultCaster {
            drawUnitSprite(engine, map, caster, camX, camY, nowMs, 255)
        }
    }

    /// v1.0.75: bow arrow in flight (`arrow.apd`, RUN1 for a straight shot, RUN scrubbed over the flight for a lob).
    private func drawArrowFlight(_ engine: GameEngine, _ map: Fm2Map, _ camX: Int, _ camY: Int, _ now: Int64) {
        guard let af = engine.arrowFlight, now >= af.startMs, now < af.startMs + Int64(af.durationMs),
              let arrow = engine.getSpriteCached("arrow") else { return }
        let t = Float(now - af.startMs) / Float(max(1, af.durationMs))      // float division (smali)
        let a = map.tileToMapPixel(af.fromX, af.fromY)
        let b = map.tileToMapPixel(af.toX, af.toY)
        let x0 = a.x, y0 = a.y - 24
        let x1 = b.x, y1 = b.y - 24
        let manhattan = abs(af.toX - af.fromX) + abs(af.toY - af.fromY)
        let lift: Float = af.lob ? Float(manhattan * 8 + 24) * 4.0 * t * (1.0 - t) : 0.0
        let ax = Int(JavaMath.round(Float(x0) + Float(x1 - x0) * t))
        let ay = Int(JavaMath.round((Float(y0) + Float(y1 - y0) * t) - lift))
        let key = (af.dir < 2 ? "F." : "B.") + (af.lob ? "RUN" : "RUN1")
        guard let clip = arrow.anims[key] else { return }
        let time: Int64 = af.lob ? Int64(Float(clip.totalDurationMs - 1) * t) : 0
        arrow.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: ax - camX, y: ay - camY, anim: clip, timeMs: time, loop: false,
                             flip: ApdSprite.isDirFlipped(af.dir), alpha: 255)
    }

    private func drawCombatNumbers(_ engine: GameEngine, _ camX: Int, _ camY: Int, _ now: Int64) {
        for popup in engine.popups {
            guard let glyphs = popup.glyphs else { continue }
            guard let sheet = engine.getSpriteCached("number") else { return }
            let t = (now - popup.startMs) * Int64(popup.speed)
            for (i, glyph) in glyphs.enumerated() {
                guard let clip = glyph else { continue }
                let ti = t - Int64(i * GameEngine.FloatingPopup.DIGIT_INTERVAL_MS)
                if ti >= 0 && ti < Int64(clip.totalDurationMs) {
                    sheet.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: (Int(popup.mapX) - camX) - i * 16,
                                         y: Int(popup.mapY) - camY, anim: clip, timeMs: ti, loop: false, flip: false,
                                         applyMove: true, alpha: 255)
                }
            }
        }
    }

    private func drawTurnDirectionArrows(_ engine: GameEngine, _ x: Int, _ y: Int, _ facing: Int, _ now: Int64) {
        let ay = y - SoftwareRenderer.waitDirArrowOffsetY
        let sheet = engine.getSpriteCached("system")
        for i in 0..<4 {
            let selected = i == facing
            let name = (selected ? "S.TURN_" : "TURN_") + SoftwareRenderer.turnDirNames[i]
            if let sheet = sheet, let clip = sheet.anims[name] {
                sheet.drawAnimAtTime(&fb, dstW: 640, dstH: 480, x: x, y: ay, anim: clip, timeMs: now, loop: true, flip: false,
                                     alpha: 255)
            } else {
                drawFallbackTurnArrow(x, ay, i, selected)
            }
        }
    }

    private func drawFallbackTurnArrow(_ x: Int, _ y: Int, _ dir: Int, _ selected: Bool) {
        let body = selected ? argb(-44462) : argb(-7292673)
        let edge = selected ? argb(-2659) : argb(-1)
        let sx = (dir == 1 || dir == 3) ? 1 : -1
        let sy = (dir == 0 || dir == 1) ? 1 : -1
        let ox = x + sx * 30
        let oy = y + sy * 20
        for i in 0...12 {
            let px = ox - sx * i
            let h = (i * 2) / 3
            for j in 0...h {
                let py = oy - sy * j
                if px >= 0 && px < 640 && py >= 0 && py < 480 {
                    fb[py * 640 + px] = (j == 0 || j == h || i == 12) ? edge : body
                }
            }
        }
    }

    // MARK: - dash zoom

    private func zoomOnDash(_ camX: Int, _ camY: Int, _ now: Int64) {
        guard let ds = dash else { return }
        let scale = max(2, 8 - Int((now - ds.startMs) / 16))
        let halfW = (SoftwareRenderer.fbW / scale) / 2
        let halfH = (SoftwareRenderer.fbH / scale) / 2
        let w = 640 - halfW * 2
        let h = 480 - halfH * 2
        worldScaleX = 640.0 / Float(w)
        worldScaleY = 480.0 / Float(h)
        worldLeft = Float(camX + halfW)
        worldTop = Float(camY + halfH)
        let src = fb
        for y in 0..<480 {
            let row = (((y * h) / SoftwareRenderer.fbH) + halfH) * SoftwareRenderer.fbW
            for x in 0..<640 {
                fb[y * 640 + x] = src[row + halfW + ((x * w) / SoftwareRenderer.fbW)]
            }
        }
    }
}
