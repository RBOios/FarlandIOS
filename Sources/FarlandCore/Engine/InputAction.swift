import Foundation

/// Java `InputAction` (declaration order preserved).
public enum InputAction: Int, CaseIterable {
    case up, down, left, right
    case confirm, cancel, menu
    case unitList, minimap
    case prevUnit, nextUnit
    case endTurn
    case quickSave, quickLoad
    case settings, cheatMenu
    case fastForward, speedCycle, zoomToggle
}
