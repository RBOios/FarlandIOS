// Original-mode overlay pad navigation + press tracking (Android v1.0.40: RpgOverlayUi /
// EmuSurfaceView.PadListener / MainActivity.isStagedSource). Pure logic only: the SwiftUI
// overlay in App/Orig owns rendering and scrolling (ScrollViewReader.scrollTo reveals the
// focused row at its real height, and only on a pad move, so a manual drag is never
// overridden — the Java revealFocus flag cleared by dragging).

import Foundation

// MARK: - per-source press tracking (Java EmuSurfaceView.PadListener)

public enum OrigPadSource: Hashable {
    case virtual
    case physical
}

public enum OrigPadPressOutcome: Equatable {
    /// Deliver the press to the game (mouse/key/speed/...).
    case forward
    /// An overlay is open: route the press to overlay navigation, not the game.
    case overlay
    /// Duplicate press from the same source, or the same button group is already
    /// forwarded by the other source (B and the 우클릭 pill share one group).
    case ignore
}

/// Each source owns its press until release, even across modal transitions: a press
/// swallowed by an overlay never produces a release to the game, and a press forwarded
/// to the game always produces exactly one release, whenever it happens.
public struct OrigPadPressTracker {
    private var held: [OrigPadSource: Set<OrigPadButton>] = [.virtual: [], .physical: []]
    private var forwarded: [OrigPadSource: Set<OrigPadButton>] = [.virtual: [], .physical: []]

    public init() {}

    private func group(_ btn: OrigPadButton) -> Set<OrigPadButton> {
        (btn == .b || btn == .rclickPill) ? [.b, .rclickPill] : [btn]
    }

    private var combinedForwarded: Set<OrigPadButton> {
        forwarded[.virtual, default: []].union(forwarded[.physical, default: []])
    }

    public func isHeld(_ btn: OrigPadButton) -> Bool {
        held[.virtual, default: []].contains(btn) || held[.physical, default: []].contains(btn)
    }

    public mutating func press(_ source: OrigPadSource, _ btn: OrigPadButton,
                               overlayOpen: Bool) -> OrigPadPressOutcome {
        if held[source, default: []].contains(btn) { return .ignore }
        _ = held[source, default: []].insert(btn)
        if overlayOpen { return .overlay }
        let previous = combinedForwarded
        _ = forwarded[source, default: []].insert(btn)
        if !previous.isDisjoint(with: group(btn)) { return .ignore }
        return .forward
    }

    /// True when the release must be delivered to the game: the press was forwarded and
    /// no other source still forwards the same button group.
    public mutating func release(_ source: OrigPadSource, _ btn: OrigPadButton) -> Bool {
        _ = held[source, default: []].remove(btn)
        if !forwarded[source, default: []].contains(btn) { return false }
        _ = forwarded[source, default: []].remove(btn)
        return combinedForwarded.isDisjoint(with: group(btn))
    }

    /// Release everything one source holds (pause / last physical pad disconnect /
    /// virtual pad clear). Returns the buttons whose release goes to the game.
    public mutating func releaseAll(_ source: OrigPadSource) -> [OrigPadButton] {
        var ups: [OrigPadButton] = []
        for btn in OrigPadButton.allCases where held[source, default: []].contains(btn) {
            if release(source, btn) { ups.append(btn) }
        }
        return ups
    }
}

// MARK: - overlay focus (Java RpgOverlayUi focusIdx / subCol)

/// Dialog row kinds, same numbers as the Java DlgRow.kind.
public enum OrigDialogRowKind {
    public static let header = 0      // static text / group box / section label
    public static let keyValue = 1
    public static let check = 2       // checkbox / radio
    public static let listItem = 3
    public static let stepper = 4     // numeric quantity EDIT
    public static let picture = 5
    public static let iconStrip = 6
    public static let exp = 7
}

public enum OrigDialogConfirm: Equatable {
    case row            // toggle the check row / select-or-execute the list item
    case footer(Int)    // press the footer button chosen with left/right
    case close          // no footer buttons: A closes (Java close())
    case none           // chosen footer button is disabled
}

public struct OrigOverlayFocus: Equatable {
    public var focus: Int
    public var subCol: Int

    public init(focus: Int = 0, subCol: Int = 0) {
        self.focus = focus
        self.subCol = subCol
    }

    public mutating func reset(focus: Int = 0) {
        self.focus = focus
        subCol = 0
    }

    /// Win32 dialog up/down: no wrap. DLG 143 (데이터 선택) ends with an instruction
    /// row, not an extra save slot, so focus only lands on list items there.
    public mutating func moveDialog(step: Int, rowKinds: [Int], dlgId: Int) {
        var i = focus + step
        while i >= 0 && i < rowKinds.count {
            if dlgId == 143 && rowKinds[i] != OrigDialogRowKind.listItem {
                i += step
                continue
            }
            focus = i
            break
        }
        subCol = 0
    }

    /// System-menu style up/down: wraps around (Java moveFocus).
    public mutating func moveWrapped(step: Int, count: Int) {
        guard count > 0 else { return }
        focus = ((focus + step) % count + count) % count
    }

    /// Popup up/down: wraps, skipping separators and greyed entries; the submenu
    /// "back" row is selectable (Java movePopupFocus).
    public mutating func movePopup(step: Int, selectable: [Bool]) {
        let n = selectable.count
        guard n > 0 else { return }
        var idx = focus
        for _ in 0..<n {
            idx = ((idx + step) % n + n) % n
            if selectable[idx] { break }
        }
        focus = idx
    }

    /// Left/right over footer buttons (dialog / message box): clamped, no wrap.
    public mutating func moveSubCol(step: Int, count: Int) {
        guard count > 0 else { subCol = 0; return }
        subCol = max(0, min(count - 1, subCol + step))
    }

    public static func firstSelectable(_ selectable: [Bool]) -> Int {
        selectable.firstIndex(of: true) ?? 0
    }

    /// A new dialog focuses the current list selection, else the quantity stepper,
    /// else the first row (Java showWinDialogStepBlocking).
    public static func initialDialogFocus(rowKinds: [Int], selected: [Bool]) -> Int {
        if let i = selected.firstIndex(of: true) { return i }
        if let i = rowKinds.firstIndex(of: OrigDialogRowKind.stepper) { return i }
        return 0
    }

    /// A in a dialog: a secondary footer action chosen with left/right has priority
    /// over the focused row (Android v1.0.40).
    public func dialogConfirm(rowKind: Int?, rowEnabled: Bool,
                              footerEnabled: [Bool]) -> OrigDialogConfirm {
        if subCol == 0, let kind = rowKind, rowEnabled,
           kind == OrigDialogRowKind.check || kind == OrigDialogRowKind.listItem {
            return .row
        }
        if !footerEnabled.isEmpty {
            let i = max(0, min(footerEnabled.count - 1, subCol))
            return footerEnabled[i] ? .footer(i) : .none
        }
        return .close
    }
}

// MARK: - list-row double tap (Java lastTapRowIdx / lastTapRowTime)

/// A second tap on the same row within 450 ms, or a tap on the already-selected row,
/// is a double-click (execute). Any non-select dialog action, and opening a new
/// dialog, forgets the previous tap so it cannot leak into the next window.
public struct OrigRowTapTracker: Equatable {
    private var lastRow = -1
    private var lastTime: Double = -1

    public init() {}

    public mutating func tap(row: Int, now: Double, wasSelected: Bool) -> Bool {
        let dbl = (lastRow == row && now - lastTime < 0.450) || wasSelected
        lastRow = row
        lastTime = now
        return dbl
    }

    /// Java sendDlgAction: every action except a plain select (type 2) resets the tap.
    public mutating func noteAction(type: Int) {
        if type != 2 { reset() }
    }

    public mutating func reset() {
        lastRow = -1
        lastTime = -1
    }
}

// MARK: - staged ZIP extraction folders (Java MainActivity.isStagedSource)

/// A stopped unzip may already hold the EXE and the first map but lack later assets,
/// so the app's own staging folders are never auto-registered as a game source.
public enum OrigStagedGamePath {
    public static func isStagedTmpName(_ name: String) -> Bool {
        name == "ft1_unpacked_tmp" || name == "ft2_unpacked_tmp"
    }

    /// True when `path` is `<gameData>/ft{1,2}_unpacked_tmp` or nested inside it —
    /// only the app's own staging folders, not a same-named folder elsewhere.
    public static func isStaged(path: String, gameData: String) -> Bool {
        let gd = gameData.hasSuffix("/") ? String(gameData.dropLast()) : gameData
        guard !gd.isEmpty, path.hasPrefix(gd + "/") else { return false }
        let first = path.dropFirst(gd.count + 1).split(separator: "/").first.map(String.init) ?? ""
        return isStagedTmpName(first)
    }

    /// True when any path component is a staging folder name. Used for saved-path
    /// restore, where the app data root is not known: a saved path pointing into a
    /// staging folder can only have come from the pre-fix auto-registration.
    public static func hasStagedComponent(path: String) -> Bool {
        path.split(separator: "/").contains { isStagedTmpName(String($0)) }
    }
}
