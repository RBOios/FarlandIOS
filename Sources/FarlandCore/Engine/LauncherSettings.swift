// Port of com.ftorig.android.OrigConfig + MainActivity.syncSharedSettingsToRemaster (Unified APK v1.0.3).
//
// The unified launcher edits one settings object ("공통 설정") and mirrors the shared part into the remaster's preferences, which
// `GameConfig.load` reads when the game starts. Android keeps two SharedPreferences files; iOS has one preference store, so the
// launcher-only fields live under the "orig." prefix and the shared fields are written to the same keys `GameConfig` uses.
//
// Differences from Android, all on purpose:
// * Shared fields are READ from the remaster keys (the in-game settings screen may have changed them since the launcher last saved);
//   only launcher-only values come from "orig.*". `controlMode` 1 (direct touch) / 2 (touchpad) are remembered in "orig.controlMode"
//   but the remaster only knows "virtual gamepad on/off", exactly like the Android port (`virtualGamepadEnabled = controlMode == 0`).
// * On iOS the remaster default is "virtual gamepad off", so a first launch without saved prefs shows 직접 터치 instead of 가상패드.

import Foundation

public struct LauncherSettings: Equatable {
    public var controlMode = 0                 // 0 virtual pad, 1 direct touch, 2 touchpad
    public var xboxLayout = false
    /// Android v1.0.39: face-button orders, virtual and physical separately.
    public var virtualOrder = FaceLayout.nintendo
    public var physicalOrder = FaceLayout.nintendo
    public var padScale: Float = 1.25
    public var padOpacity: Float = 0.72
    public var mouseSensitivity: Float = 1.0   // original binary only
    public var r2HoldMode = true
    public var r2Speed = 2
    public var fixedSpeed = 1
    public var crispPixels = true
    public var zoomMode = 0
    public var hapticStrength = 2
    public var bgmEnabled = true
    public var bgmVolumePct = 80               // original binary only
    public var sfxEnabled = true
    /// Mix levels in percent, shared with the remaster (`GameConfig.bgmLevel` / `sfxLevel` / `voiceLevel`). iOS-only addition.
    public var bgmLevel = 100
    public var sfxLevel = 100
    public var voiceLevel = 100
    public var voiceMode = true
    public var hardModeFt1 = false
    public var newDataFt2 = false
    public var debugMode = false               // original binary only
    public var unitSpriteZoom = true           // original binary only: face-less units in the detail picture as crisp 2x sprites (port convenience)
    /// Android v1.0.11: 0 auto-rotate, 1 landscape lock, 2 portrait lock.
    public var screenOrientation = 0
    /// Android v1.0.13: false = every bold text request is drawn regular (default), true = bold honoured.
    public var fontBold = false
    /// Android v1.0.37: custom virtual-pad offsets, 8 groups x (x, y) normalized to screen size.
    /// Groups 0...5 are shared with the remaster (`GameConfig`); 6 (mouse stick) and 7 (turn end) are original-only.
    public var padOffsets = [Float](repeating: 0, count: 16)

    public static let padOffsetKeys = GameConfig.padOffsetKeys + ["padStickOffX", "padStickOffY", "padEndOffX", "padEndOffY"]

    public var hasCustomPadLayout: Bool { padOffsets.contains { abs($0) > 0.002 } }

    public var virtualFace: String { FaceLayout.valid(virtualOrder, xbox: xboxLayout) }
    public var physicalFace: String { FaceLayout.valid(physicalOrder, xbox: xboxLayout) }
    public var faceSummary: String { FaceLayout.summary(virtual: virtualFace, physical: physicalFace) }
    public mutating func setFaces(virtual: String, physical: String) {
        virtualOrder = FaceLayout.valid(virtual, xbox: false)
        physicalOrder = FaceLayout.valid(physical, xbox: false)
        xboxLayout = virtualOrder == FaceLayout.xbox
    }

    public mutating func resetPadLayout() { padOffsets = [Float](repeating: 0, count: 16) }

    public static let origPrefix = "orig."

    public init() {}

    // MARK: - names (OrigConfig)

    public var controlModeName: String {
        switch controlMode {
        case 1: return "직접 터치 모드"
        case 2: return "터치패드 (트랙패드)"
        default: return "가상 게임패드 모드"
        }
    }

    public var zoomModeName: String {
        switch zoomMode {
        case 1: return "전체 채우기"
        case 2: return "1.25x 확대"
        default: return "4:3 원본 (기본)"
        }
    }

    public var sensitivityName: String {
        if mouseSensitivity <= 0.8 { return "느림 (0.7x)" }
        if mouseSensitivity <= 1.15 { return "보통 (1.0x)" }
        return mouseSensitivity <= 1.55 ? "빠름 (1.4x)" : "매우 빠름 (1.8x)"
    }

    public var hapticName: String {
        switch hapticStrength {
        case 0: return "끔"
        case 1: return "약"
        case 3: return "강"
        default: return "보통"
        }
    }

    public var screenOrientationName: String {
        switch screenOrientation {
        case 1: return "가로 고정 (랜드스케이프)"
        case 2: return "세로 고정"
        default: return "자동 회전 (기본)"
        }
    }

    public var fixedSpeedName: String { fixedSpeed == 1 ? "해제 (1x)" : "\(fixedSpeed)x 고정" }

    // MARK: - cycling (MainActivity.showSettingsDialog, item by item; thresholds copied from the Java)

    public mutating func cycleControlMode() { controlMode = (controlMode + 1) % 3 }

    public mutating func cyclePadScale() {
        var f: Float = 0.9
        if padScale < 0.98 { f = 1.05 }
        else if padScale < 1.15 { f = 1.25 }
        else if padScale < 1.35 { f = 1.45 }
        padScale = f
    }

    public mutating func cyclePadOpacity() {
        var f: Float = 0.9
        if padOpacity < 0.45 { f = 0.55 }
        else if padOpacity < 0.65 { f = 0.72 }
        else if padOpacity >= 0.82 { f = 0.35 }
        padOpacity = f
    }

    public mutating func cycleMouseSensitivity() {
        if mouseSensitivity < 0.85 { mouseSensitivity = 1.0 }
        else if mouseSensitivity < 1.2 { mouseSensitivity = 1.4 }
        else { mouseSensitivity = mouseSensitivity < 1.6 ? 1.8 : 0.7 }
    }

    public mutating func toggleR2Mode() { r2HoldMode.toggle() }

    /// 2 -> 3 -> 4 -> 2 (Java quirk: the remaster clamps this to 2...3 when it syncs).
    public mutating func cycleR2Speed() {
        var v = 4
        if r2Speed == 2 { v = 3 } else if r2Speed != 3 { v = 2 }
        r2Speed = v
    }

    public mutating func cycleFixedSpeed() { fixedSpeed = (fixedSpeed % 4) + 1 }
    public mutating func cycleZoomMode() { zoomMode = (zoomMode + 1) % 3 }
    public mutating func cycleScreenOrientation() { screenOrientation = (screenOrientation + 1) % 3 }
    public mutating func cycleHaptic() { hapticStrength = (hapticStrength + 1) % 4 }

    public mutating func cycleBgmVolume() {
        var v = 80
        if bgmVolumePct != 100 { v = bgmVolumePct == 80 ? 55 : (bgmVolumePct == 55 ? 30 : 100) }
        bgmVolumePct = v
    }

    // MARK: - persistence

    private static func rawValue(_ p: PlatformBridge, _ key: String) -> String? {
        let missing = "\u{0}"
        let v = p.getPreference(key, missing)
        return v == missing ? nil : v
    }

    private static func bool(_ p: PlatformBridge, _ key: String, _ def: Bool) -> Bool {
        guard let v = rawValue(p, key) else { return def }
        return v.lowercased() == "true"
    }

    private static func int(_ p: PlatformBridge, _ key: String) -> Int? { rawValue(p, key).flatMap { Int($0) } }
    private static func float(_ p: PlatformBridge, _ key: String) -> Float? {
        rawValue(p, key).flatMap { Float($0.trimmingCharacters(in: .whitespaces)) }
    }

    public static func load(_ p: PlatformBridge) -> LauncherSettings {
        var s = LauncherSettings()
        let o = origPrefix
        // shared with the remaster: its keys are the source of truth
        s.xboxLayout = bool(p, "xboxControllerLayout", false)
        s.virtualOrder = FaceLayout.valid(rawValue(p, "virtualFace"), xbox: s.xboxLayout)
        s.physicalOrder = FaceLayout.valid(rawValue(p, "physicalFace"), xbox: s.xboxLayout)
        s.voiceMode = bool(p, "voiceMode", true)
        s.hardModeFt1 = bool(p, "hardModeFt1", false)
        s.newDataFt2 = bool(p, "newDataFt2", false)
        s.bgmEnabled = bool(p, "bgmEnabled", true)
        s.sfxEnabled = bool(p, "sfxEnabled", true)
        s.bgmLevel = max(0, min(100, int(p, "bgmLevel") ?? 100))
        s.sfxLevel = max(0, min(100, int(p, "sfxLevel") ?? 100))
        s.voiceLevel = max(0, min(100, int(p, "voiceLevel") ?? 100))
        s.crispPixels = bool(p, "crispPixels", true)
        s.r2HoldMode = bool(p, "r2HoldMode", true)
        s.zoomMode = max(0, min(2, int(p, "zoomMode") ?? 0))
        s.hapticStrength = max(0, min(3, int(p, "hapticStrength") ?? 2))
        s.padScale = max(0.75, min(1.55, float(p, "padScale") ?? 1.25))
        s.padOpacity = max(0.25, min(0.95, float(p, "virtualPadOpacity") ?? 0.72))
        // values the launcher can take beyond what the remaster stores
        let portR2 = max(2, min(3, int(p, "r2Speed") ?? 2))
        let savedR2 = int(p, o + "r2Speed") ?? portR2
        s.r2Speed = max(2, min(3, savedR2)) == portR2 ? max(2, min(4, savedR2)) : portR2
        let portSpeed = max(1, min(3, int(p, "gameSpeed") ?? 1))
        let savedSpeed = int(p, o + "fixedSpeed") ?? portSpeed
        s.fixedSpeed = min(3, max(1, savedSpeed)) == portSpeed ? max(1, min(4, savedSpeed)) : portSpeed
        s.mouseSensitivity = float(p, o + "mouseSensitivity") ?? 1.0
        s.bgmVolumePct = int(p, o + "bgmVolumePct") ?? 80
        s.debugMode = bool(p, o + "debugMode", false)
        s.unitSpriteZoom = bool(p, o + "unitSpriteZoom", true)
        s.screenOrientation = max(0, min(2, int(p, "screenOrientation") ?? 0))
        s.fontBold = bool(p, "fontBold", false)
        for i in 0..<16 {
            s.padOffsets[i] = GameConfig.clampPadOffset(float(p, LauncherSettings.padOffsetKeys[i]) ?? 0)
        }
        FontPrefs.bold = s.fontBold
        // control mode: the remaster only knows pad on/off, so that value wins when it disagrees
        let padOn = bool(p, "virtualGamepadEnabled", p.isAndroid)
        let saved = max(0, min(2, int(p, o + "controlMode") ?? (padOn ? 0 : 1)))
        s.controlMode = padOn ? 0 : (saved == 0 ? 1 : saved)
        return s
    }

    /// Java `saveAndSyncSettings()`: launcher keys first, then the remaster's keys (padScale clamped to 0.85...1.45, r2Speed 2...3, speed 1...3).
    public func save(_ p: PlatformBridge) {
        let o = LauncherSettings.origPrefix
        p.setPreference(o + "controlMode", String(controlMode))
        p.setPreference(o + "r2Speed", String(r2Speed))
        p.setPreference(o + "fixedSpeed", String(fixedSpeed))
        p.setPreference(o + "mouseSensitivity", "\(mouseSensitivity)")
        p.setPreference(o + "bgmVolumePct", String(bgmVolumePct))
        p.setPreference(o + "debugMode", String(debugMode))
        p.setPreference(o + "unitSpriteZoom", String(unitSpriteZoom))
        p.setPreference("screenOrientation", String(screenOrientation))
        p.setPreference("fontBold", String(fontBold))
        FontPrefs.bold = fontBold
        p.setPreference("virtualGamepadEnabled", String(controlMode == 0))
        p.setPreference("xboxControllerLayout", String(xboxLayout))
        p.setPreference("virtualFace", virtualFace)
        p.setPreference("physicalFace", physicalFace)
        p.setPreference("voiceMode", String(voiceMode))
        p.setPreference("hardModeFt1", String(hardModeFt1))
        p.setPreference("newDataFt2", String(newDataFt2))
        p.setPreference("bgmEnabled", String(bgmEnabled))
        p.setPreference("sfxEnabled", String(sfxEnabled))
        p.setPreference("bgmLevel", String(max(0, min(100, bgmLevel))))
        p.setPreference("sfxLevel", String(max(0, min(100, sfxLevel))))
        p.setPreference("voiceLevel", String(max(0, min(100, voiceLevel))))
        p.setPreference("crispPixels", String(crispPixels))
        p.setPreference("zoomMode", String(zoomMode))
        p.setPreference("hapticStrength", String(hapticStrength))
        p.setPreference("padScale", "\(max(Float(0.85), min(Float(1.45), padScale)))")
        p.setPreference("virtualPadOpacity", "\(padOpacity)")
        p.setPreference("r2HoldMode", String(r2HoldMode))
        p.setPreference("r2Speed", String(max(2, min(3, r2Speed))))
        p.setPreference("gameSpeed", String(max(1, min(3, fixedSpeed))))
        for i in 0..<16 {
            p.setPreference(LauncherSettings.padOffsetKeys[i], "\(GameConfig.clampPadOffset(padOffsets[i]))")
        }
    }
}
