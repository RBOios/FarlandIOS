// INTERIM port of SoftwareRenderer.renderBattlefield (APK v1.0.66).
//
// What is ported exactly: FT1 event palette step, the two screen shakes (event shake + combat shake), the map background and both tile
// passes (via `renderMap`), and the palette / fade tail. What is NOT ported yet (the unit-drawing drop): the highlight mask and
// `drawHighlightsOnDiagonal`, units between the two tile passes (`drawUnitSprite`, shadows, dash presentation), the cursor, spell /
// battle effects, combat numbers and popups. Until then battles show the bare map, which is enough to check camera, shake and fades.
//
// jadx dropped the `(float)` casts in the combat-shake amplitude; smali (`long-to-float` / `div-float`) confirms float division:
//   amp = Math.round(combatShakeAmp * (1f - (elapsed / (float) duration)))

import Foundation

extension SoftwareRenderer {
    public func renderBattlefield(_ engine: GameEngine, _ nowMs: Int64) {
        let step = engine.getFt1EventPaletteStep(nowMs)
        guard let map = engine.currentMap else {
            beginEmptyField(step: step, engine: engine)
            applyPaletteAndFade(engine.palR, engine.palG, engine.palB, engine.whiteFlash, engine.fadeAlpha)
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
            let elapsed = max(0, nowMs - engine.combatShakeStartMs)
            let duration = Float(engine.combatShakeEndMs - engine.combatShakeStartMs)
            var amp = Int(JavaMath.round(Float(engine.combatShakeAmp) * (1.0 - Float(elapsed) / duration)))
            camX += ((elapsed / 30) & 1) == 0 ? amp : -amp
            if ((elapsed / 45) & 1) != 0 { amp = -amp }
            camY += amp / 2
        }

        renderMap(map, camX: camX, camY: camY, ft1Step: step)
        applyPaletteAndFade(engine.palR, engine.palG, engine.palB, engine.whiteFlash, engine.fadeAlpha)
    }

    private func beginEmptyField(step: Int, engine: GameEngine) {
        clear(argb(-16117990))
        worldScaleX = 1
        worldScaleY = 1
        worldLeft = Float(Int(engine.camX))
        worldTop = Float(Int(engine.camY))
    }
}
