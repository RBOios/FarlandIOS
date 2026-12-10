import Foundation

/// Java `AudioBridge`. `preloadSfx` has an empty default like the Java default method.
public protocol AudioBridge: AnyObject {
    func playBgm(_ vfs: GameVfs, _ track: Int, _ loop: Bool)
    func playSfx(_ vfs: GameVfs, _ name: String, _ loop: Bool)
    func preloadSfx(_ vfs: GameVfs, _ name: String)
    func setBgmVolume(_ volume: Float)
    func stopAll()
    func stopBgm()
    func stopLoopSfx()
    /// Cuts the dialogue voice that is playing right now (the loop SFX and the BGM keep playing). Called the moment the player
    /// advances a dialogue line, so the next character never talks over the previous one.
    func stopVoice()
    /// Mix levels 0...1 for BGM music, sound effects and dialogue voices (settings). Applied on top of `setBgmVolume` fades.
    func setMixLevels(bgm: Float, sfx: Float, voice: Float)
    /// One-shot that rewinds itself when replayed (DirectSound SetCurrentPosition(0) + Play, FT.EXE 0x431840) at `gain01` of the SFX volume.
    func playSfxRestart(_ vfs: GameVfs, _ name: String, _ gain01: Float)
}

public extension AudioBridge {
    func preloadSfx(_ vfs: GameVfs, _ name: String) {}
    func stopVoice() {}
    func setMixLevels(bgm: Float, sfx: Float, voice: Float) {}
    func playSfxRestart(_ vfs: GameVfs, _ name: String, _ gain01: Float) { playSfx(vfs, name, false) }
}

/// Java `PlatformBridge`. `File` -> `URL`, `int[]` icon -> `[UInt32]` ARGB.
/// `isAndroid` keeps its Java name because `GameConfig` and the engine branch on it (iOS returns false).
public protocol PlatformBridge: AnyObject {
    static var launcherIconSize: Int { get }

    var audio: AudioBridge { get }
    var cacheDir: URL { get }
    var isAndroid: Bool { get }

    func getLauncherIcon(_ flag: Bool) -> [UInt32]?
    func getPreference(_ key: String, _ defaultValue: String) -> String
    func setPreference(_ key: String, _ value: String)
    func getSaveDir(_ version: GameVfs.GameVersion) -> URL
    func requestExit()
    /// Latest APK: `returnToLauncher` first asks the platform. Android's RemasterActivity finishes itself and returns true, so the
    /// engine skips `ui.onEnterLauncher()`. iOS keeps its launcher inside the engine state machine and uses the default (false).
    func onReturnToLauncher() -> Bool
    func requestPickGameData(_ version: GameVfs.GameVersion, _ flag: Bool)
    func showToast(_ message: String)
    func vibrate(_ a: Int, _ b: Int)
}

public extension PlatformBridge {
    static var launcherIconSize: Int { 32 }
    func getLauncherIcon(_ flag: Bool) -> [UInt32]? { nil }
    func vibrate(_ a: Int, _ b: Int) {}
    func onReturnToLauncher() -> Bool { false }
}
