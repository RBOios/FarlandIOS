// Diagnostic log hooks of the remaster engine (see FtLog).

import Foundation

extension GameEngine {
    /// File size in bytes, -1 when the file does not exist.
    static func logFileSize(_ url: URL) -> Int {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = attrs[.size] as? NSNumber else { return -1 }
        return n.intValue
    }

    func logUnit(_ u: Unit?) -> String {
        guard let u = u else { return "(없음)" }
        let nm = data.map { u.getDisplayName($0) } ?? "?"
        return "\(nm)#\(u.unitId)[팀\(u.team) (\(u.mapX),\(u.mapY)) HP\(u.curHp)/\(u.maxHp) MP\(u.curMp)/\(u.maxMp) 상태\(u.status)]"
    }

    func logMagic(_ m: GameData.MagicDef?) -> String {
        guard let m = m else { return "(없음)" }
        return "\(m.name)(id\(m.id) apd=\(m.apdName) mp\(m.mpCost) aoe\(m.aoeType) side\(m.targetSide))"
    }

    func logStateChange() {
        let prevState = ftLastLoggedState.map { "\($0)" } ?? "-"
        let prevSub = ftLastLoggedSub.map { "\($0)" } ?? "-"
        ftLastLoggedState = state
        ftLastLoggedSub = battleSub
        FtLog.shared.i("state", "상태 \(prevState)/\(prevSub) -> \(state)/\(battleSub)  스테이지=\(currentStage) 턴=\(currentTurn) 선택유닛=\(logUnit(selectedUnit))")
    }

    /// One-line description used by the watchdog when the main loop stops.
    public func logSnapshot() -> String {
        "state=\(state) sub=\(battleSub) stage=\(currentStage) turn=\(currentTurn) enemyStepPhase=\(enemyStepPhase) "
            + "activeEnemy=\(logUnit(activeEnemyUnit)) selected=\(logUnit(selectedUnit)) activeEffectEndMs=\(activeEffectEndMs) "
            + "spellSeq=\(activeSpellSequence != nil)"
    }
}
