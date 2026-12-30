// GameEngine drop 6 (step 4c-7): enemy-turn state machine. Port of `stepEnemyTurn`, `requeueFt1EnemyIfNeeded`,
// `presentEnemySpellImpact`, `scheduleEnemyCombatResults`, `restoreEnemyActionTargets` (APK v1.0.66; identical to v1.0.57).
//
// `enemyStepPhase` values (as in Java):
//   0  pick the next queued unit and decide        1  walking            2  wait, then attack / cast / idle
//   25 physical strike resolves                    26 spell resolves     27 show queued combat results
//   28 run `pendingAnimCallback`                   3  end of this unit's action (death drops, events, end check)
//
// smali-checked constants (jadx prints some of them as named constants):
//  * the "skip enemy animation" cap for `startSpellEffect` is the literal 180 (jadx prints `SaveData.FT2_EXTRA_SIZE`), otherwise Int.max;
//  * phase-25 death wait is `480 / speed` (jadx `SoftwareRenderer.FB_H`), otherwise `300 / speed`;
//  * `presentEnemySpellImpact` waits `480 / speed` when something died, else `320 / speed`, with a 120 ms follow-up.
// Nothing here consumes randomness outside CombatEngine / EnemyAI / Ft1NativeAI, so call order is the same as Java.

import Foundation

extension GameEngine {
    /// Called every frame while `state == .battleEnemy` (Java `update` dispatches to this).
    func stepEnemyTurn(_ nowMs: Int64) {
        let j = nowMs

        if enemyStepPhase == 0 {
            if enemyQueue.isEmpty {
                beginNextPlayerTurn()
                return
            }
            let unit = enemyQueue.removeFirst()
            activeEnemyUnit = unit
            guard unit.isAlive() && !unit.isImmobileStatus() else { return }   // dead / immobile: just drop it from the queue
            guard let gd = data else { return }
            centerCameraOnTile(unit.mapX, unit.mapY)
            let stageTwoSpecial = holdsPosition(unit)
            let decision: EnemyAI.Decision
            if !stageTwoSpecial {
                let key = ObjectIdentifier(unit)
                let flags = ft1EnemyFlags[key] ?? [false, false]
                ft1EnemyFlags[key] = flags                                     // computeIfAbsent
                decision = ft1EnemyAI.decide(currentMap, gd, unit, units, flags[0], flags[1])
                ft1DecisionOriginX = unit.mapX
                ft1DecisionOriginY = unit.mapY
                if decision.path == nil && (decision.destX != unit.mapX || decision.destY != unit.mapY) {
                    let moveMap = Pathfinder.computeMoveRange(currentMap, gd, unit, units)
                    if moveMap.canReach(decision.destX, decision.destY) {
                        decision.path = moveMap.getPath(decision.destX, decision.destY)
                    }
                }
            } else {
                decision = enemyAI.decide(currentMap, gd, unit, units, combat, cheats, stageTwoSpecial)
            }
            activeEnemyDecision = decision
            updateUnitDashFromPath(unit, decision.path)
            if let path = decision.path, path.count > 1 {
                startPathWalk(unit, path, j)
                enemyStepPhase = 1
            } else {
                enemyStepPhase = 2
                animResumeAtMs = j + 140
            }
            return
        }

        if enemyStepPhase == 1 {
            if let u = activeEnemyUnit, !u.isWalking {
                enemyStepPhase = 2
                animResumeAtMs = j + 120
            }
            return
        }

        if enemyStepPhase == 2 {
            if j < animResumeAtMs { return }
            guard let unit = activeEnemyUnit, let decision = activeEnemyDecision else { return }
            Ft1NativeAI.validateHeal(decision, unit, units)
            let speed = max(1, getEffectiveSpeed())
            let skip = config.skipEnemyBattleAnim
            if let target = decision.attackTarget, target.isAlive() {
                lastCombatAttacker = unit
                lastCombatDefender = target
                if unit.isEnemy() && target.isPlayerControlled()
                    && startBattleEncounter(unit.unitId, unit, target, { [weak self] in self?.state = .battleEnemy }) {
                    return                                                      // a battleNN event runs first; this phase repeats afterwards
                }
                let duration = startPhysicalAttackAnimation(unit, target, j, skip, nil)
                let wait: Int
                if skip {
                    wait = 60
                } else {
                    wait = duration > 0 ? duration / 2 : 190 / speed
                }
                animResumeAtMs = j + Int64(wait)
                let flight = startArrowFlight(unit, target, j, skip)
                if flight >= 0 { animResumeAtMs = j + Int64(flight) }
                enemyStepPhase = 25
                return
            }
            guard let magic = decision.castMagic else {
                animResumeAtMs = j + 80
                enemyStepPhase = 3
                return
            }
            lastCombatAttacker = unit
            // Android v1.0.53/54: fixed-front bosses stay at dir 0; aoeType 3/4 enemy casts keep
            // the caster's facing instead of turning toward the target tile.
            if unit.hasFixedFrontFacing(isFt2()) {
                unit.dir = 0
            } else if magic.aoeType != 3 && magic.aoeType != 4
                && (decision.magicTargetX != unit.mapX || decision.magicTargetY != unit.mapY) {
                unit.dir = Pathfinder.calcDirection(unit.mapX, unit.mapY, decision.magicTargetX, decision.magicTargetY)
            }
            unit.activeAnimName = "CAST1A"
            unit.animLoop = false
            unit.animStartMs = j
            playMagicCastWav(magic)
            if !SpellEffectSequence.usesBattleRandom(isFt2(), magic.id) {
                startSpellEffect(magic, unit, decision.magicTargetX, decision.magicTargetY, j, skip ? 180 : GameEngine.effectNoLimit)
            }
            animResumeAtMs = j + Int64(skip ? 70 : 220 / speed)
            enemyStepPhase = 26
            return
        }

        if enemyStepPhase == 25 {
            if j < animResumeAtMs { return }
            guard let gd = data, let unit = activeEnemyUnit, let decision = activeEnemyDecision, let target = decision.attackTarget else { return }
            let speed = max(1, getEffectiveSpeed())
            let skip = config.skipEnemyBattleAnim
            let results = combat.executePhysicalStrike(currentMap, gd, unit, target, units, cheats)
            let mine = results.first(where: { $0.target === target }) ?? CombatEngine.ActionResult(target)
            let anyKilled = results.contains(where: { $0.killed })
            playAttackSfxForUnit(unit, mine, anyKilled)
            if !mine.missed && mine.damage > 0 { triggerHitMark(target.mapX, target.mapY, j) }
            for r in results { presentPhysicalHit(r, j, skip) }
            let end1 = j + Int64((anyKilled ? 480 : 300) / speed)
            let dash = getDashPresentation(j)
            let animEnd = unit.animStartMs + Int64(getPhysicalAnimationDuration(unit, dash?.durationMs ?? 0, speed))
            scheduleEnemyCombatResults(results, j, max(end1, animEnd), 110)
            return
        }

        if enemyStepPhase == 26 {
            if j < animResumeAtMs { return }
            guard let gd = data, let unit = activeEnemyUnit, let decision = activeEnemyDecision, let magic = decision.castMagic else { return }
            let skip = config.skipEnemyBattleAnim
            let captured = captureDragonTargets(magic, skip)
            FtLog.shared.i("magic", "적/AI 마법 시전: \(logUnit(unit)) -> \(logMagic(magic)) 대상타일=(\(decision.magicTargetX),\(decision.magicTargetY)) 연출생략=\(skip)")
            let results = combat.executeMagic(currentMap, gd, unit, magic, decision.magicTargetX, decision.magicTargetY, units, cheats)
            FtLog.shared.i("magic", "마법 결과 \(results.count)건: " + results.map { r in "\(logUnit(r.target)) 피해\(r.damage) 빗나감\(r.missed) 사망\(r.killed) 메모[\(r.note)]" }.joined(separator: " | "))
            if SpellEffectSequence.usesBattleRandom(isFt2(), magic.id) {
                startSpellEffect(magic, unit, decision.magicTargetX, decision.magicTargetY, j, skip ? 180 : GameEngine.effectNoLimit)
            }
            if !scheduleDragonImpact(captured, { [weak self] in self?.presentEnemySpellImpact(results) }) {
                presentEnemySpellImpact(results)
            }
            return
        }

        if enemyStepPhase == 28 {
            if j < animResumeAtMs { return }
            let cb = pendingAnimCallback
            pendingAnimCallback = nil
            cb?()
            return
        }

        if enemyStepPhase == 27 {
            if j < animResumeAtMs { return }
            let results = pendingEnemyResults ?? []
            animResumeAtMs = j + Int64(showCombatResults(results))
            restoreEnemyActionTargets(results)
            pendingEnemyResults = nil
            enemyStepPhase = 3
            return
        }

        if enemyStepPhase != 3 || j < animResumeAtMs { return }

        if let unit = activeEnemyUnit {
            unit.dashSteps = 0
            unit.dashDir = -1
            if unit.isAlive() {
                unit.activeAnimName = "STAND"
                unit.animLoop = true
            }
        }
        if let target = activeEnemyDecision?.attackTarget {
            let dead = !target.isAlive()
            if !dead {
                target.activeAnimName = "STAND"
                target.animLoop = true
            } else if target.isEnemy() {
                _ = handleEnemyDeathDrop(target)
            }
            if target.unitId != (isFt2() ? 8 : 10) {
                let label = String(format: dead ? "beat%02ld" : "after%02ld", target.unitId)
                if tryTriggerStageEventRepeatable(label) {
                    let stage = currentStage
                    let map = currentMap
                    enemyStepPhase = 0
                    resumeCombatAfterEvent = { [weak self] in
                        guard let self = self, self.currentStage == stage, self.currentMap === map else { return false }
                        self.state = .battleEnemy
                        return true
                    }
                    return
                }
            }
        }
        if checkBattleEndConditions() { return }
        requeueFt1EnemyIfNeeded()
        enemyStepPhase = 0
    }

    /// FT1 enemies may act again (move then attack, attack then move) within one turn; see `Ft1NativeAI`.
    func requeueFt1EnemyIfNeeded() {
        guard let unit = activeEnemyUnit, let decision = activeEnemyDecision,
              var flags = ft1EnemyFlags[ObjectIdentifier(unit)] else { return }
        let moved = !(unit.mapX == ft1DecisionOriginX && unit.mapY == ft1DecisionOriginY)
        let acted = decision.attackTarget != nil || decision.castMagic != nil
        let hadMoved = flags[0]
        let hadActed = flags[1]
        // Android v1.0.49: keep the exact attack/cast direction when the enemy already acted and did
        // not relocate on its follow-up pass (was: faceDir overwrote the attack facing).
        if !acted && (!hadActed || moved) && decision.faceDir >= 0 && unit.isAlive() {
            unit.dir = decision.faceDir
        }
        if moved { flags[0] = true }
        if acted { flags[1] = true }
        ft1EnemyFlags[ObjectIdentifier(unit)] = flags
        var requeue = true
        if (!moved || hadMoved || flags[1]) && (!acted || hadActed || flags[0]) { requeue = false }
        if !requeue || !unit.isAlive() || unit.isImmobileStatus() || state != .battleEnemy { return }
        enemyQueue.insert(unit, at: 0)
    }

    /// Java `presentEnemySpellImpact` (jadx name: `lambda$stepEnemyTurn$26`).
    func presentEnemySpellImpact(_ results: [CombatEngine.ActionResult]) {
        let now = currentNowMs()
        let speed = max(1, getEffectiveSpeed())
        let skip = config.skipEnemyBattleAnim
        var anyKilled = false
        for r in results {
            if r.killed {
                startUnitDeathFade(r.target, now, skip)
                anyKilled = true
            } else if r.damage > 0 {
                r.target.hitFlashUntilMs = now + 200
                if !skip {
                    r.target.activeAnimName = "DAMAGE"
                    r.target.animLoop = false
                    r.target.animStartMs = now
                }
            }
        }
        if anyKilled { playWav("death", false) }
        scheduleEnemyCombatResults(results, now, now + Int64((anyKilled ? 480 : 320) / speed), 120)
    }

    func scheduleEnemyCombatResults(_ results: [CombatEngine.ActionResult], _ nowMs: Int64, _ endMs: Int64, _ followUpMs: Int) {
        if config.skipEnemyBattleAnim {
            _ = showCombatResults(results)
            restoreEnemyActionTargets(results)
            animResumeAtMs = nowMs + Int64(followUpMs)
            enemyStepPhase = 3
            return
        }
        pendingEnemyResults = results
        animResumeAtMs = max(endMs, activeEffectEndMs)
        enemyStepPhase = 27
    }

    func restoreEnemyActionTargets(_ results: [CombatEngine.ActionResult]) {
        for r in results {
            let u = r.target
            if u.isAlive() && u.activeAnimName == "DAMAGE" {
                u.activeAnimName = "STAND"
                u.animLoop = true
            } else if r.killed && u !== activeEnemyDecision?.attackTarget && u.isEnemy() {
                _ = handleEnemyDeathDrop(u)
            }
        }
    }
}
