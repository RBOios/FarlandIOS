// Port of com.ftport.core.engine.GameEngine (APK v1.0.57) — state, nested types, construction.
//
// The Java class is 5.9k lines; the port is split across files, all `extension GameEngine`:
//   GameEngine.swift          fields, nested types, init                         (this file)
//   GameEngine+Core.swift     sources, launch/close, effects, town, save/load, camera, fade, bgm   (step 4c-2)
//   GameEnginePending.swift   TEMPORARY stubs for members not ported yet (each later drop deletes what it implements)
//
// Conventions:
//  * Members are internal (no `private`) so extensions in other files can reach them; Java `public` members are `public`.
//  * `File` -> `URL`; `Runnable` -> `() -> Void`; `BooleanSupplier` -> `() -> Bool`; Java `long` -> `Int64`; `float` -> `Float`.
//  * `units` is `[Unit?]` because `EventVmHost` (and the Java null checks in EventVm) need it; GameEngine itself always fills all 50 slots.
//  * `ui` is assigned after construction (see GameUi.swift). `eventVm` is created at the end of `init`.

import Foundation

public final class GameEngine {
    // MARK: - constants
    static let DEFAULT_BGM_VOLUME: Float = 0.85
    static let ALL_TOWN_ACCESS: Int = (1 << GameData.FT2_TOWN_SPOTS.count) - 1
    static let PORT_ONLY_CUES: Set<String> = ["sword", "hit", "miss", "death"]

    // MARK: - nested types

    public enum BattleSub {
        case idle, actionMenu, moveSelect, attackSelect, magicPick, magicTarget, itemPick, itemTarget, waitDir
    }

    public enum MasterState {
        case launcher, title, storyScroll, event, battlePlayer, battleAnim, battleEnemy, town
    }

    public enum HapticCue {
        case navigate, confirm, hit, defeat
        var durationMs: Int {
            switch self { case .navigate: return 12; case .confirm: return 25; case .hit: return 46; case .defeat: return 70 }
        }
        var amplitude: Int {
            switch self { case .navigate: return 54; case .confirm: return 115; case .hit: return 184; case .defeat: return 235 }
        }
    }

    public final class BannerMsg {
        public var endMs: Int64 = 0
        public var text: String? = nil
    }

    public final class FloatingPopup {
        /// v1.0.66: 0 (was 100) - all digits of a damage number now start together.
        public static let DIGIT_INTERVAL_MS = 0
        public let color: Int
        public let durationMs: Int64
        public let glyphs: [ApdSprite.Animation?]?
        public let mapX: Float
        public let mapY: Float
        public let speed: Int
        public let startMs: Int64
        public let text: String

        public convenience init(_ mapX: Float, _ mapY: Float, _ text: String, _ color: Int, _ startMs: Int64, _ durationMs: Int64) {
            self.init(mapX, mapY, text, color, startMs, durationMs, nil, 1)
        }

        init(_ mapX: Float, _ mapY: Float, _ text: String, _ color: Int, _ startMs: Int64, _ durationMs: Int64,
             _ glyphs: [ApdSprite.Animation?]?, _ speed: Int) {
            self.mapX = mapX
            self.mapY = mapY
            self.text = text
            self.color = color
            self.startMs = startMs
            self.durationMs = durationMs
            self.glyphs = glyphs
            self.speed = speed
        }
    }

    public final class PlayerMovePreview {
        public let dir: Int
        var originDir = 0
        var originX = 0
        var originY = 0
        let path: [[Int]]
        var unit: Unit? = nil
        var walked = false
        /// Facing already chosen right after the move (Android v1.0.21): 대기 then just ends the turn.
        var facingChosen = false
        public let x: Int
        public let y: Int

        /// `path` has at least two points (start ... destination).
        init(_ path: [[Int]]) {
            self.path = path
            let last = path[path.count - 1]
            let prev = path[path.count - 2]
            self.x = last[0]
            self.y = last[1]
            self.dir = Pathfinder.calcDirection(prev[0], prev[1], last[0], last[1])
        }
    }

    public final class DashPresentation {
        public let attacker: Unit
        public let durationMs: Int
        public let fromX: Int
        public let fromY: Int
        public let startMs: Int64

        init(_ attacker: Unit, _ startMs: Int64, _ durationMs: Int, _ fromX: Int, _ fromY: Int) {
            self.attacker = attacker
            self.startMs = startMs
            self.durationMs = durationMs
            self.fromX = fromX
            self.fromY = fromY
        }

        /// FLOAT division (smali: long-to-float, int-to-float, div-float) although jadx prints `(j - startMs) / durationMs`.
        public func progress(_ nowMs: Int64) -> Float {
            max(Float(0.0), min(Float(1.0), Float(nowMs - startMs) / Float(durationMs)))
        }
    }

    // MARK: - fields (Java declaration order, alphabetical like jadx's output)

    public var actionHighlightSupport = false
    public var actionHighlightTiles: [[Int]]? = nil
    public var activeCasterEffectClip: ApdSprite.Animation? = nil
    public var activeCasterEffectStartMs: Int64 = 0
    public var activeCasterEffectX = 0
    public var activeCasterEffectY = 0
    public var activeEffectApd: ApdSprite? = nil
    public var activeEffectClip: ApdSprite.Animation? = nil
    public var activeEffectEndMs: Int64 = 0
    public var activeEffectOpeningDelayMs = 0
    public var activeEffectScreenCentered = false
    public var activeEffectSpeed = 0
    public var activeEffectStartMs: Int64 = 0
    public var activeEffectTargets: [Unit] = []
    /// Android v1.0.11: full AoE tile area an area spell's per-tile effect clip is drawn on (even with a single victim inside).
    public var activeEffectTiles: [[Int]] = []
    public var activeEffectX = 0
    public var activeEffectY = 0
    var activeEnemyDecision: EnemyAI.Decision? = nil
    var activeEnemyUnit: Unit? = nil
    public var activeForecast: CombatEngine.Forecast? = nil
    public var activeMagicForecast: CombatEngine.MagicForecast? = nil
    public var activeSpellSequence: SpellEffectSequence? = nil
    /// v1.0.57
    var actionInProgressUnit: Unit? = nil
    var animResumeAtMs: Int64 = 0
    public var aoePreviewTiles: [[Int]]? = nil
    public var bagItemCounts = [Int](repeating: 0, count: 80)
    public var bagItemIds = [Int](repeating: 0, count: 80)
    public let banner = BannerMsg()
    public var battleSub: BattleSub = .idle
    var bgmFadeDurationMs: Int64 = 0
    var bgmFadeFrom: Float = 0
    var bgmFadeStartMs: Int64 = 0
    var bgmFadeTarget: Float = 0
    var bgmVolume: Float = GameEngine.DEFAULT_BGM_VOLUME
    /// Last mix levels handed to the platform audio (-1 = never), see `pushMixLevelsIfChanged`.
    var appliedBgmLevel = -1, appliedSfxLevel = -1, appliedVoiceLevel = -1
    var camPanDurMs: Int64 = 0
    var camPanFromX: Float = 0
    var camPanFromY: Float = 0
    var camPanStartMs: Int64 = 0
    var camPanning = false
    var camTargetX: Float = 0
    var camTargetY: Float = 0
    public var camX: Float = 0
    public var camY: Float = 0
    public let cheats = CheatState()
    var checkCompletedTurnAfterEvent = false
    public var clearObjective = "적 전멸"
    public let combat = CombatEngine()
    public var combatShakeAmp = 0
    public var combatShakeEndMs: Int64 = 0
    public var combatShakeStartMs: Int64 = 0
    public let config = GameConfig()
    public var currentBgmId = -1
    public var currentMap: Fm2Map? = nil
    public var currentMoveMap: Pathfinder.MoveMap? = nil
    public var currentStage = 1
    public var currentTurn = 1
    public var cursorX = 5
    /// Port addition (0.8.1): a confirm press on the map is ignored for a moment after a unit's turn ends, so the habitual
    /// "confirm" after an attack does not open the status window of the unit under the cursor.
    var mapConfirmBlockedUntilMs: Int64 = 0
    static let MAP_CONFIRM_GUARD_MS: Int64 = 700
    public var cursorY = 5
    var dashPresentation: DashPresentation? = nil
    /// v1.0.75: bow shot in flight (drawn by the renderer from the "arrow" sprite).
    public struct ArrowFlight {
        public var dir = 0
        public var durationMs = 0
        public var fromX = 0
        public var fromY = 0
        public var lob = false
        public var startMs: Int64 = 0
        public var toX = 0
        public var toY = 0
    }
    public var arrowFlight: ArrowFlight? = nil
    var data: GameData? = nil
    public let enemyAI = EnemyAI()
    var enemyRange: EnemyRange? = nil
    var enemyQueue: [Unit] = []
    var enemyStepPhase = 0
    public var episodeTitle = ""
    var eventScrollDistanceSquared: Double = 0
    var eventScrollIntervalMs = 0
    var eventScrollNextMs: Int64 = 0
    var eventScrollTarget: [Int]? = nil
    var eventScrollX = 0
    var eventScrollY = 0
    /// Created at the end of `init` (it needs `self`).
    public private(set) var eventVm: EventVm!
    public var expWindowFrom: Float = 0
    public var expWindowStartMs: Int64 = 0
    public var expWindowText = ""
    public var expWindowTo: Float = 0
    public var expWindowUntilMs: Int64 = 0
    /// One EXP gauge step: FT.EXE 0x43ca19 advances only after 20 ms; in the running game that is every ~25 ms.
    public static let expStepMs: Int64 = 25
    /// FT.EXE 0x43cf8b: SetVolume(-800) on the METER buffer = 10^(-800/2000) of full volume.
    static let expMeterGain: Float = 0.40
    /// Gauge animation time of the current EXP window (CustomUi.renderExpWindow animates over the same span).
    public var expWindowFillMs: Int64 = 700
    var expMeterNextTickMs: Int64 = 0, expMeterEndMs: Int64 = 0, expLevelUpAtMs: Int64 = 0
    var effectSfxClip: ApdSprite.Animation? = nil
    var effectSfxStartMs: Int64 = 0, effectSfxLastMs: Int64 = 0
    /// Java HashMap allows null values (a failed load is cached as null): `.some(nil)` = cached miss.
    var faceCache: [String: BmpImage?] = [:]
    var fadeAlpha: Float = 0
    var fadeSpeed: Float = 2.0
    var fadeToBlack = false
    var fading = false
    var fastForwardHeld = false
    public var flags = [Int](repeating: 0, count: 50)
    public var forecastTarget: Unit? = nil
    public var ft1EventPaletteDimmed = false
    var ft1EventPaletteSpeed = 1
    var ft1EventPaletteStartMs: Int64 = 0
    /// v1.0.57
    var ft1DecisionOriginX = 0
    var ft1DecisionOriginY = 0
    let ft1EnemyAI = Ft1NativeAI()
    /// Java `IdentityHashMap<Unit, boolean[2]>` -> keyed by object identity.
    var ft1EnemyFlags: [ObjectIdentifier: [Bool]] = [:]
    public var ft1Source: URL? = nil
    public var ft1SourceInfo = "미설정 (폴더 또는 .zip 선택)"
    var ft2ExtraTail: [UInt8]? = nil
    /// v1.0.66: FT2 "턴N" card shown instead of the banner when `config.originalUi`.
    public var ft2TurnCardText = ""
    public var ft2TurnCardUntilMs: Int64 = 0
    public var ft2MapPaletteDimmed = false
    /// Android v1.0.53: FT2 SUB 24 (1 = hide map & units over black) / SUB 30 (2 = hide map, sprites on pitch-black).
    public var ft2BlackoutMode = 0
    public var ft2Source: URL? = nil
    public var ft2SourceInfo = "미설정 (폴더 또는 .zip 선택)"
    public var gold = 200
    public var lastCombatAttacker: Unit? = nil
    public var lastCombatDefender: Unit? = nil
    var lastStickCursorMs: Int64 = 0
    var lastTickMs: Int64 = 0
    /// Clock of the current update(), for walk steps that start a timed clip (flyer landing).
    var lastUpdateNowMs: Int64 = 0
    public var moveHighlightTiles: [[Int]]? = nil
    public var palB: Float = 1.0
    public var palG: Float = 1.0
    public var palR: Float = 1.0
    public var palSpeed: Float = 3.0
    public var palTargetB: Float = 1.0
    public var palTargetG: Float = 1.0
    public var palTargetR: Float = 1.0
    var pendingAnimCallback: (() -> Void)? = nil
    var pendingEnemyResults: [CombatEngine.ActionResult]? = nil
    public var physicalGamepadConnected = false
    var plannedPlayerMove: PlayerMovePreview? = nil
    public let platform: PlatformBridge
    public var popups: [FloatingPopup] = []
    public let renderer = SoftwareRenderer()
    var resumeCombatAfterEvent: (() -> Bool)? = nil
    public var savedEventLabel = "restart"
    public var screenShakeAmp = 0
    public var screenShakeEndMs: Int64 = 0
    public var selectedConsumableBagIdx = -1
    public var selectedMagic: GameData.MagicDef? = nil
    public var selectedUnit: Unit? = nil
    /// Same null-caching rule as `faceCache`.
    var spriteCache: [String: ApdSprite?] = [:]
    public var stageCardHeading = ""
    public var stageCardTitle = ""
    public var stageCardUntilMs: Int64 = 0
    public var state: MasterState = .launcher
    var ftLastLoggedState: MasterState? = nil
    var ftLastLoggedSub: BattleSub? = nil
    var stateAfterStory: MasterState = .title
    var stickCamDx: Float = 0
    var stickCamDy: Float = 0
    public var storyScrollY: Float = 0
    public var storyText = ""
    public var storyTitle = ""
    public var titleBmp: BmpImage? = nil
    var townAccessMask = GameEngine.ALL_TOWN_ACCESS
    public var townBaseBmps = [BmpImage?](repeating: nil, count: 3)
    public var townHoverSpot = -1
    public var townOverlayBmps = [[BmpImage?]](repeating: [BmpImage?](repeating: nil, count: 4), count: 3)
    public var townTimeOfDay = 0
    var triggeredEvents = OrderedStringSet()
    /// Assigned by the app after construction; see GameUi.swift.
    public var ui: GameUi? = nil
    public var units = [Unit?](repeating: nil, count: 50)
    var vfs: GameVfs? = nil
    public var waitDirAfterAction = false
    /// Facing step right after a plain move (original "방향을 지정하십시오"); the unit may still act afterwards.
    public var waitDirAfterMove = false
    /// Android v1.0.31: true when MOVE_SELECT was entered from the action menu's "이동"
    /// (tapping the unit's own tile then enters in-place facing; cancel returns to the menu).
    /// Direct selection from IDLE leaves this false (own tile opens the menu, cancel deselects).
    public var moveOpenedFromMenu = false
    /// Android v1.0.31: WAIT_DIR entered for in-place facing (menu -> 이동 -> own tile, or the
    /// [방향] quick button). Confirming consumes canMove only; canAct is kept for later in the turn.
    public var waitDirInPlaceMove = false
    public var whiteFlash: Float = 0
    public var whiteFlashSpeed: Float = 3.0
    public var whiteFlashTarget: Float = 0

    // MARK: - init

    public convenience init(platform: PlatformBridge) {
        self.init(platform: platform, restoreSources: true)
    }

    public init(platform: PlatformBridge, restoreSources: Bool) {
        self.platform = platform
        config.load(platform)
        for i in 0..<50 {
            let u = Unit()
            u.slotIndex = i
            units[i] = u
        }
        eventVm = EventVm(self)
        if restoreSources { restoreSavedSources() }
    }
}
