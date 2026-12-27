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
    /// Android v1.0.39: open the face-button layout editor; false = caller falls back to the legacy toggle.
    func editFaces() -> Bool
}

public extension PlatformBridge {
    static var launcherIconSize: Int { 32 }
    func getLauncherIcon(_ flag: Bool) -> [UInt32]? { nil }
    func vibrate(_ a: Int, _ b: Int) {}
    func onReturnToLauncher() -> Bool { false }
    func editFaces() -> Bool { false }
}

/// Android v1.0.36 voice loudness handling, kept in FarlandCore so the thresholds are unit-testable.
/// The iOS audio bridge decodes a fresh buffer for every voice line, normalizes that copy, and never
/// writes the boosted samples back into its SFX cache, so replaying a line cannot compound the gain.
public enum VoiceAudioNormalizer {
    public struct Result {
        public let left: [Float]
        public let right: [Float]
        public let gain: Float
    }

    /// Dialogue voices live under a WAVE sub-folder (stageNN/open/ending/final/...) or carry
    /// "stage"/"voice" in the name; ordinary effects sit directly in WAVE. Looping clips are effects.
    public static func isVoicePath(_ name: String, _ loop: Bool) -> Bool {
        if loop { return false }
        let l = name.lowercased().replacingOccurrences(of: "\\", with: "/")
        if l.contains("stage") || l.contains("voice") { return true }
        let parts = l.split(separator: "/")
        return parts.count >= 3 && parts[0] == "wave"
    }

    /// Boost quiet speech toward active RMS 11140/32768 (about 0.34), capped at 4.5x, with the same
    /// soft peak limiter as Android: above 28000/32768 the excess is compressed asymptotically
    /// toward 32767/32768 instead of clipping. Loud clips (gain <= 1.05) are returned unchanged.
    /// Android v1.0.49 relaxed the gates for very quiet lines: active samples count from
    /// 120/32768 (was 300), 16 active samples / peak 150 suffice (was 64 / 400), the RMS
    /// floor in the gain division is 250 (was 400) and the gain cap is 4.5 (was 3.5).
    public static func normalize(left: [Float], right: [Float]) -> Result {
        let activeThreshold: Float = 120.0 / 32768.0
        let peakThreshold: Float = 150.0 / 32768.0
        var sumSq = 0.0
        var activeCount = 0
        var peak: Float = 0
        for sample in left {
            let a = abs(sample)
            if a > peak { peak = a }
            if a >= activeThreshold {
                sumSq += Double(a) * Double(a)
                activeCount += 1
            }
        }
        guard activeCount >= 16, peak >= peakThreshold else {
            return Result(left: left, right: right, gain: 1)
        }
        let activeRms = (sumSq / Double(activeCount)).squareRoot()
        var gain = Float((11140.0 / 32768.0) / max(250.0 / 32768.0, activeRms))
        if gain <= 1.05 { return Result(left: left, right: right, gain: 1) }
        if gain > 4.5 { gain = 4.5 }
        let knee: Float = 28000.0 / 32768.0
        let headroom: Float = 4767.0 / 32768.0
        func limited(_ sample: Float) -> Float {
            var v = sample * gain
            let av = abs(v)
            if av > knee {
                let excess = (av - knee) / headroom
                let compressed = knee + headroom * (excess / (1 + excess))
                v = v < 0 ? -compressed : compressed
            }
            return max(-32767.0 / 32768.0, min(32767.0 / 32768.0, v))
        }
        return Result(left: left.map(limited), right: right.map(limited), gain: gain)
    }
}

/// Android v1.0.50 `AndroidAudio.isLoopingBgm`, kept in FarlandCore so the table is unit-testable.
/// Exact PC non-looping BGM ids (FT.EXE 0x4208ba: 21; FT2.EXE 0x42f691: 0, 3, 21, 24): those
/// tracks play once and stop (title / game-over / ending jingles), everything else loops.
public enum BgmTrackPolicy {
    public static func isLoopingBgm(_ version: GameVfs.GameVersion, _ bgmId: Int) -> Bool {
        if version == .ft2 {
            return bgmId != 0 && bgmId != 3 && bgmId != 21 && bgmId != 24
        }
        return bgmId != 21
    }
}
