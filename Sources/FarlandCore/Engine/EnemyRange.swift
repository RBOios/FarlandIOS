import Foundation

/// Android v1.0.47: one hover result per engine. Never writes to the ally move map or action selection.
public final class EnemyRange {
    public static let move: UInt8 = 16
    public static let attack: UInt8 = 32
    private let search = Ft1NativeAI()
    private var map: Fm2Map? = nil
    private var data: GameData? = nil
    private var actor: Unit? = nil
    private var held = false
    private var snapshot = [Int]()
    private var mask = [UInt8]()

    func update(_ field: Fm2Map, _ rules: GameData, _ unit: Unit, _ units: [Unit?], _ hold: Bool) -> EnemyRange {
        var changed = field !== map || rules !== data || actor !== unit || held != hold
        // Compare the inputs to the grid search, even after a same-turn move or a reload.
        if snapshot.count != units.count * 11 {
            snapshot = [Int](repeating: 0, count: units.count * 11)
            changed = true
        }
        var i = 0
        for u in units {
            guard let u = u, u.isActive() else {
                if set(i, 0) { changed = true }
                i += 11
                continue
            }
            if set(i, u.unitId) { changed = true }; i += 1
            if set(i, u.raceId) { changed = true }; i += 1
            if set(i, u.team) { changed = true }; i += 1
            if set(i, u.status) { changed = true }; i += 1
            if set(i, u.mapX) { changed = true }; i += 1
            if set(i, u.mapY) { changed = true }; i += 1
            if set(i, u.visible && u.isAlive() ? 1 : 0) { changed = true }; i += 1
            if set(i, u.equipWeapon) { changed = true }; i += 1
            if set(i, u.equipArmor) { changed = true }; i += 1
            if set(i, u.equipAcc1) { changed = true }; i += 1
            if set(i, u.equipAcc2) { changed = true }; i += 1
        }
        if changed {
            map = field
            data = rules
            actor = unit
            held = hold
            let size = field.gridSize * field.gridSize
            mask = [UInt8](repeating: 0, count: size)
            search.preview(field, rules, unit, units, hold, &mask)
        }
        return self
    }

    private func set(_ i: Int, _ value: Int) -> Bool {
        if snapshot[i] == value { return false }
        snapshot[i] = value
        return true
    }

    public func copyTo(_ destination: inout [UInt8]) {
        for i in 0..<min(mask.count, destination.count) { destination[i] = mask[i] }
    }
}
