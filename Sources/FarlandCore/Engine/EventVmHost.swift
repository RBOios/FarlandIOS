// The part of Java `GameEngine` that `EventVm` talks to.
//
// Java passed the concrete `GameEngine`. The Swift port is split so EventVm can be compiled and unit-tested
// (with a mock host) before the 5.9k-line GameEngine exists. `GameEngine` (step 4c-2) must conform to this protocol;
// member names are the Java names on purpose so the conformance is a straight rename-free port.
//
// Time values are Java `long` milliseconds -> `Int64`. `float` -> `Float`.

import Foundation

public protocol EventVmHost: AnyObject {
    // MARK: fields (Java public fields)
    var config: GameConfig { get }
    var cheats: CheatState { get }
    var currentStage: Int { get set }
    /// Java `Unit[50]`; entries may be null.
    var units: [Unit?] { get set }
    var lastCombatAttacker: Unit? { get }
    var lastCombatDefender: Unit? { get }
    var ft1EventPaletteDimmed: Bool { get set }
    var ft2MapPaletteDimmed: Bool { get set }
    /// Android v1.0.53: FT2 SUB 24/30 blackout state (0 = off, 1 = UI-only, 2 = sprites-only).
    var ft2BlackoutMode: Int { get set }
    var episodeTitle: String { get set }
    var clearObjective: String { get set }
    var savedEventLabel: String { get set }

    // MARK: queries
    func getVfs() -> GameVfs
    func getData() -> GameData
    func isFt2() -> Bool
    func getEffectiveSpeed() -> Int
    func findUnitById(_ id: Int) -> Unit?
    func getSpriteForUnit(_ unit: Unit) -> ApdSprite?
    func getSpriteCached(_ name: String) -> ApdSprite?
    func getFaceCached(_ id: Int) -> BmpImage?
    func isFading() -> Bool
    func isBgmFading() -> Bool
    func isCamPanning() -> Bool
    func gotItemMessage(_ unit: Unit?, _ itemName: String) -> String
    func gotGoldMessage(_ gold: Int) -> String

    // MARK: fades / camera / palette / effects
    func startFade(_ fadeIn: Bool, _ speed: Int)
    func finishFadeImmediately()
    func finishCamPanImmediately()
    func centerCameraOnTile(_ x: Int, _ y: Int)
    func startEventCameraScroll(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ nowMs: Int64)
    func resetVisualEffectsImmediate()
    func setPaletteTint(_ r: Float, _ g: Float, _ b: Float, _ speed: Float)
    func resetPaletteTint(_ speed: Float)
    func setWhiteOut(_ amount: Float, _ speed: Float)
    func triggerWhiteFlash(_ amount: Float, _ speed: Float)
    func triggerScreenShake(_ amplitude: Int, _ durationMs: Int64)
    func startFt1EventPalette(_ nowMs: Int64)
    func dimFt2MapPalette(_ level: Int)
    func setUnitAlphaFade(_ unit: Unit, _ from: Float, _ to: Float, _ speed: Float)
    func showBanner(_ text: String, _ durationMs: Int64)
    func showStoryOverlay(_ text: String, _ kind: String)

    // MARK: audio
    func playWav(_ name: String, _ loop: Bool)
    func stopLoopSfx()
    /// Cut the dialogue voice that is playing (see `AudioBridge.stopVoice`).
    func stopVoice()
    func playBgm(_ track: Int)
    func stopBgm()
    func fadeBgm(_ nowMs: Int64, _ a: Int, _ b: Int)

    // MARK: map / units / party
    func loadMap(_ id: Int)
    func loadStageUnits(_ id: Int)
    func removeUnitById(_ id: Int)
    func clearNonPartyUnits()
    func clearAllUnits()
    func spawnEventProp(_ id: Int, _ apd: String?, _ x: Int, _ y: Int)
    /// Java `startScriptWalk(Unit, String anim, String path, long)`: `anim` may be empty (-> "WALK"), `path` is a string of s/n/e/w steps.
    func startScriptWalk(_ unit: Unit, _ anim: String?, _ path: String, _ nowMs: Int64)
    func refreshAllUnitsForTurn()
    func promoteFt1Hero(_ a: Int, _ b: Int, _ c: Int)
    func copyDoppelgangerStats(_ attacker: Unit?, _ defender: Unit?)
    func addGold(_ gold: Int)
    func giveItemToParty(_ itemId: Int, _ count: Int) -> Bool
    func giveItemToUnitOrParty(_ unitId: Int, _ itemId: Int) -> Bool
    func consumePartyItem(_ itemId: Int, _ count: Int) -> Bool
    func restPartyBetweenStages()

    // MARK: flow / UI hooks
    func openShopFromEvent(_ items: [Int])
    func openExpDistFromEvent(_ exp: Int)
    func setTownAccess(_ spot: Int, _ allowed: Bool)
    func setTownTime(_ time: Int)
    func enterTownMode()
    func exitEventToTitle()
    func onEventStartBattle()
    func onEventFinished()
    func onStageCompleted()
}

public extension EventVmHost {
    func stopVoice() {}
}
