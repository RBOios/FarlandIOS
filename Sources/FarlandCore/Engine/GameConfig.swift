import Foundation

/// Java `GameConfig`. Preference keys and defaults are copied verbatim from the Java source.
/// Android v1.0.37: `walkBeforeAction` is now loaded/saved, and custom virtual-pad offsets were added.
public final class GameConfig {
    public var voiceMode = true
    public var hardModeFt1 = false
    public var newDataFt2 = false
    public var preferMidi = false
    public var bgmEnabled = true
    public var sfxEnabled = true
    /// Mix levels in percent (0...100), applied by the platform audio on top of the engine's own BGM fades.
    /// iOS-only addition: BGM music, sound effects and dialogue voices can be turned up / down separately.
    public var bgmLevel = 100
    public var sfxLevel = 100
    public var voiceLevel = 100
    public var skipAllyBattleAnim = false
    public var skipEnemyBattleAnim = false
    public var showHiddenBehindObstacles = true
    public var virtualGamepadEnabled = true
    public var xboxControllerLayout = false
    /// Android v1.0.39: face-button orders (South/East/West/North), virtual and physical separately.
    public var virtualOrder = FaceLayout.nintendo
    public var physicalOrder = FaceLayout.nintendo
    public var r2HoldMode = true
    public var crispPixels = true
    public var translucentWindows = false
    public var walkBeforeAction = false
    public var originalUi = true
    /// v1.0.75: on-screen HUD buttons (CustomUi) and what happens when the whole party falls.
    public var hudUnitButton = true
    public var hudMapButton = true
    public var hudSaveButton = true
    public var hudCheatButton = true
    public var hudMenuButton = true
    public var restartStageOnWipe = false
    public var ft2CalmRunPace = false
    /// Port convenience: ask before every save and load (FT.EXE/FT2.EXE ask only when overwriting a used slot).
    public var confirmSaveLoad = true
    /// FT2.EXE town menu "갈 수 있는 장소 표시": show the sign of every reachable place (town HUD button).
    public var townShowPlaces = true
    /// Port addition (0.8.1): after MOVING next to an enemy the game goes straight to choosing the attack target (like the original
    /// game) instead of showing the action menu first. Cancel still opens the menu.
    public var autoAttackAfterMove = true
    public var r2Speed = 2
    public var gameSpeed = 1
    public var hapticStrength = 2
    public var zoomMode = 0
    public var uiScale: Float = 1.0
    public var padScale: Float = 1.25
    public var virtualPadOpacity: Float = 0.72

    // Android v1.0.37: custom virtual gamepad offsets (normalized fraction of screen width / surface height, -0.45...0.45).
    // Group order: 0 dpad, 1 ABXY, 2 left shoulders (L1/L2), 3 right shoulders (R1/R2), 4 select (- cheat), 5 start (+ menu).
    public var padDpadOffX: Float = 0, padDpadOffY: Float = 0
    public var padAbxyOffX: Float = 0, padAbxyOffY: Float = 0
    public var padLeftShOffX: Float = 0, padLeftShOffY: Float = 0
    public var padRightShOffX: Float = 0, padRightShOffY: Float = 0
    public var padSelOffX: Float = 0, padSelOffY: Float = 0
    public var padStartOffX: Float = 0, padStartOffY: Float = 0

    public static let padOffsetKeys = ["padDpadOffX", "padDpadOffY", "padAbxyOffX", "padAbxyOffY",
                                       "padLeftShOffX", "padLeftShOffY", "padRightShOffX", "padRightShOffY",
                                       "padSelOffX", "padSelOffY", "padStartOffX", "padStartOffY"]

    public static func clampPadOffset(_ v: Float) -> Float {
        if v.isNaN || v.isInfinite { return 0 }
        return max(-0.45, min(0.45, v))
    }

    /// Offset of pad group `g` (0...5) as (x, y); out-of-range groups read as zero.
    public func padOffset(_ g: Int) -> (x: Float, y: Float) {
        switch g {
        case 0: return (padDpadOffX, padDpadOffY)
        case 1: return (padAbxyOffX, padAbxyOffY)
        case 2: return (padLeftShOffX, padLeftShOffY)
        case 3: return (padRightShOffX, padRightShOffY)
        case 4: return (padSelOffX, padSelOffY)
        case 5: return (padStartOffX, padStartOffY)
        default: return (0, 0)
        }
    }

    public func setPadOffset(_ g: Int, _ x: Float, _ y: Float) {
        let cx = GameConfig.clampPadOffset(x), cy = GameConfig.clampPadOffset(y)
        switch g {
        case 0: padDpadOffX = cx; padDpadOffY = cy
        case 1: padAbxyOffX = cx; padAbxyOffY = cy
        case 2: padLeftShOffX = cx; padLeftShOffY = cy
        case 3: padRightShOffX = cx; padRightShOffY = cy
        case 4: padSelOffX = cx; padSelOffY = cy
        case 5: padStartOffX = cx; padStartOffY = cy
        default: break
        }
    }

    public func hasCustomPadLayout() -> Bool {
        (0...5).contains { g in
            let o = padOffset(g)
            return abs(o.x) > 0.002 || abs(o.y) > 0.002
        }
    }

    public func resetPadLayout() {
        for g in 0...5 { setPadOffset(g, 0, 0) }
    }

    public init() {}

    private static func parseBool(_ s: String) -> Bool { s.lowercased() == "true" }   // Boolean.parseBoolean
    private static func clampInt(_ s: String, _ lo: Int, _ hi: Int, _ cur: Int) -> Int {
        guard let v = Int(s) else { return cur }                                       // NumberFormatException -> keep
        return max(lo, min(hi, v))
    }
    private static func clampFloat(_ s: String, _ lo: Float, _ hi: Float, _ cur: Float) -> Float {
        guard let v = Float(s.trimmingCharacters(in: .whitespaces)) else { return cur }
        return max(lo, min(hi, v))
    }

    public func load(_ p: PlatformBridge?) {
        guard let p = p else { return }
        voiceMode = GameConfig.parseBool(p.getPreference("voiceMode", "true"))
        hardModeFt1 = GameConfig.parseBool(p.getPreference("hardModeFt1", "false"))
        newDataFt2 = GameConfig.parseBool(p.getPreference("newDataFt2", "false"))
        preferMidi = GameConfig.parseBool(p.getPreference("preferMidi", "false"))
        bgmEnabled = GameConfig.parseBool(p.getPreference("bgmEnabled", "true"))
        sfxEnabled = GameConfig.parseBool(p.getPreference("sfxEnabled", "true"))
        bgmLevel = GameConfig.clampInt(p.getPreference("bgmLevel", "100"), 0, 100, 100)
        sfxLevel = GameConfig.clampInt(p.getPreference("sfxLevel", "100"), 0, 100, 100)
        voiceLevel = GameConfig.clampInt(p.getPreference("voiceLevel", "100"), 0, 100, 100)
        skipAllyBattleAnim = GameConfig.parseBool(p.getPreference("skipAllyBattleAnim", "false"))
        skipEnemyBattleAnim = GameConfig.parseBool(p.getPreference("skipEnemyBattleAnim", "false"))
        showHiddenBehindObstacles = GameConfig.parseBool(p.getPreference("showHiddenBehindObstacles", "true"))
        virtualGamepadEnabled = GameConfig.parseBool(p.getPreference("virtualGamepadEnabled", (p.isAndroid ? "true" : "false")))
        xboxControllerLayout = GameConfig.parseBool(p.getPreference("xboxControllerLayout", "false"))
        virtualOrder = FaceLayout.valid(p.getPreference("virtualFace", ""), xbox: xboxControllerLayout)
        physicalOrder = FaceLayout.valid(p.getPreference("physicalFace", ""), xbox: xboxControllerLayout)
        r2HoldMode = GameConfig.parseBool(p.getPreference("r2HoldMode", "true"))
        crispPixels = GameConfig.parseBool(p.getPreference("crispPixels", "true"))
        translucentWindows = GameConfig.parseBool(p.getPreference("translucentWindows", "false"))
        walkBeforeAction = GameConfig.parseBool(p.getPreference("walkBeforeAction", "false"))
        originalUi = GameConfig.parseBool(p.getPreference("originalUi", "true"))
        hudUnitButton = GameConfig.parseBool(p.getPreference("hudUnitButton", "true"))
        restartStageOnWipe = GameConfig.parseBool(p.getPreference("restartStageOnWipe", "false"))
        autoAttackAfterMove = GameConfig.parseBool(p.getPreference("autoAttackAfterMove", "true"))
        ft2CalmRunPace = GameConfig.parseBool(p.getPreference("ft2CalmRunPace", "false"))
        confirmSaveLoad = GameConfig.parseBool(p.getPreference("confirmSaveLoad", "true"))
        townShowPlaces = GameConfig.parseBool(p.getPreference("townShowPlaces", "true"))
        hudMapButton = GameConfig.parseBool(p.getPreference("hudMapButton", "true"))
        hudSaveButton = GameConfig.parseBool(p.getPreference("hudSaveButton", "true"))
        hudCheatButton = GameConfig.parseBool(p.getPreference("hudCheatButton", "true"))
        hudMenuButton = GameConfig.parseBool(p.getPreference("hudMenuButton", "true"))
        r2Speed = GameConfig.clampInt(p.getPreference("r2Speed", "2"), 2, 3, r2Speed)
        gameSpeed = GameConfig.clampInt(p.getPreference("gameSpeed", "1"), 1, 3, gameSpeed)
        hapticStrength = GameConfig.clampInt(p.getPreference("hapticStrength", "2"), 0, 3, hapticStrength)
        zoomMode = GameConfig.clampInt(p.getPreference("zoomMode", "0"), 0, 2, zoomMode)
        uiScale = GameConfig.clampFloat(p.getPreference("uiScale", "1.0"), 0.8, 1.25, uiScale)
        padScale = GameConfig.clampFloat(p.getPreference("padScale", "1.25"), 0.75, 1.55, padScale)
        virtualPadOpacity = GameConfig.clampFloat(p.getPreference("virtualPadOpacity", "0.72"), 0.25, 0.95, virtualPadOpacity)
        for g in 0...5 {
            let x = Float(p.getPreference(GameConfig.padOffsetKeys[g * 2], "0")) ?? 0
            let y = Float(p.getPreference(GameConfig.padOffsetKeys[g * 2 + 1], "0")) ?? 0
            setPadOffset(g, x, y)
        }
    }

    public func save(_ p: PlatformBridge?) {
        guard let p = p else { return }
        p.setPreference("voiceMode", String(voiceMode))
        p.setPreference("hardModeFt1", String(hardModeFt1))
        p.setPreference("newDataFt2", String(newDataFt2))
        p.setPreference("preferMidi", String(preferMidi))
        p.setPreference("bgmEnabled", String(bgmEnabled))
        p.setPreference("sfxEnabled", String(sfxEnabled))
        p.setPreference("bgmLevel", String(bgmLevel))
        p.setPreference("sfxLevel", String(sfxLevel))
        p.setPreference("voiceLevel", String(voiceLevel))
        p.setPreference("skipAllyBattleAnim", String(skipAllyBattleAnim))
        p.setPreference("skipEnemyBattleAnim", String(skipEnemyBattleAnim))
        p.setPreference("showHiddenBehindObstacles", String(showHiddenBehindObstacles))
        p.setPreference("virtualGamepadEnabled", String(virtualGamepadEnabled))
        p.setPreference("xboxControllerLayout", String(xboxControllerLayout))
        p.setPreference("virtualFace", virtualFace())
        p.setPreference("physicalFace", physicalFace())
        p.setPreference("r2HoldMode", String(r2HoldMode))
        p.setPreference("crispPixels", String(crispPixels))
        p.setPreference("translucentWindows", String(translucentWindows))
        p.setPreference("walkBeforeAction", String(walkBeforeAction))
        p.setPreference("originalUi", String(originalUi))
        p.setPreference("hudUnitButton", String(hudUnitButton))
        p.setPreference("restartStageOnWipe", String(restartStageOnWipe))
        p.setPreference("autoAttackAfterMove", String(autoAttackAfterMove))
        p.setPreference("ft2CalmRunPace", String(ft2CalmRunPace))
        p.setPreference("confirmSaveLoad", String(confirmSaveLoad))
        p.setPreference("townShowPlaces", String(townShowPlaces))
        p.setPreference("hudMapButton", String(hudMapButton))
        p.setPreference("hudSaveButton", String(hudSaveButton))
        p.setPreference("hudCheatButton", String(hudCheatButton))
        p.setPreference("hudMenuButton", String(hudMenuButton))
        p.setPreference("r2Speed", String(r2Speed))
        p.setPreference("gameSpeed", String(gameSpeed))
        p.setPreference("hapticStrength", String(hapticStrength))
        p.setPreference("zoomMode", String(zoomMode))
        p.setPreference("uiScale", "\(uiScale)")
        p.setPreference("padScale", "\(padScale)")
        p.setPreference("virtualPadOpacity", "\(virtualPadOpacity)")
        for g in 0...5 {
            let o = padOffset(g)
            p.setPreference(GameConfig.padOffsetKeys[g * 2], "\(GameConfig.clampPadOffset(o.x))")
            p.setPreference(GameConfig.padOffsetKeys[g * 2 + 1], "\(GameConfig.clampPadOffset(o.y))")
        }
    }

    /// "80%" style label shared by the launcher and the in-game settings.
    public static func levelName(_ pct: Int) -> String { pct <= 0 ? "꺼짐 (0%)" : "\(pct)%" }

    /// Volume step used by the +/- buttons and the left/right keys.
    public static func stepLevel(_ pct: Int, _ delta: Int) -> Int { max(0, min(100, ((pct + delta) / 5) * 5)) }

    /// Tapping the row itself: 100 -> 80 -> 60 -> 40 -> 20 -> 0 -> 100.
    public static func cycleLevel(_ pct: Int) -> Int { pct <= 0 ? 100 : max(0, ((pct - 1) / 20) * 20) }

    public func getHapticStrengthName() -> String {
        switch hapticStrength {
        case 0: return "끔"
        case 1: return "약하게"
        case 3: return "강하게"
        default: return "보통"
        }
    }
    public func virtualFace() -> String { FaceLayout.valid(virtualOrder, xbox: xboxControllerLayout) }
    public func physicalFace() -> String { FaceLayout.valid(physicalOrder, xbox: xboxControllerLayout) }
    public func faceSummary() -> String { FaceLayout.summary(virtual: virtualFace(), physical: physicalFace()) }
    public func setFaces(virtual: String, physical: String) {
        virtualOrder = FaceLayout.valid(virtual, xbox: false)
        physicalOrder = FaceLayout.valid(physical, xbox: false)
        xboxControllerLayout = virtualOrder == FaceLayout.xbox
    }
    public func getControllerLayoutName() -> String { faceSummary() + " · 버튼 지정 ▶" }
    public func getFixedSpeedName() -> String {
        if gameSpeed == 2 { return "2x 고정" }
        return gameSpeed == 3 ? "3x 고정" : "해제 (1x 기본)"
    }
    public func getR2ModeName() -> String { r2HoldMode ? "누르는 동안 가속 (기본)" : "누를 때마다 고정 토글" }
    public func getPixelFilterName() -> String { crispPixels ? "칼픽셀 (선명, 기본)" : "부드럽게 (보간)" }
    public func getUiScaleName() -> String {
        if uiScale < 0.94 { return "보통" }
        return uiScale > 1.07 ? "아주 크게" : "크게 (기본)"
    }
    public func cycleUiScale() {
        if uiScale < 0.94 { uiScale = 1.0 }
        else if uiScale <= 1.07 { uiScale = 1.15 }
        else { uiScale = 0.88 }
    }
    public func getPadScaleName() -> String {
        if padScale < 0.92 { return "작게 (85%)" }
        if padScale < 1.12 { return "보통 (100%)" }
        return padScale < 1.35 ? "크게 (125% 기본)" : "아주 크게 (145%)"
    }
    public func cyclePadScale() {
        if padScale < 0.92 { padScale = 1.0; return }
        if padScale < 1.12 { padScale = 1.25 }
        else if padScale >= 1.35 { padScale = 0.85 }
        else { padScale = 1.45 }
    }
    public func getPadOpacityName() -> String {
        // Java Math.round(float) = floor(x + 0.5)
        "\(Int(((virtualPadOpacity * 100.0) + 0.5).rounded(.down)))%"
    }
    public func cyclePadOpacity() {
        if virtualPadOpacity < 0.45 { virtualPadOpacity = 0.55; return }
        if virtualPadOpacity < 0.65 { virtualPadOpacity = 0.72 }
        else if virtualPadOpacity >= 0.82 { virtualPadOpacity = 0.35 }
        else { virtualPadOpacity = 0.9 }
    }
}
