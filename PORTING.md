# Farland Tactics 1/2 — iOS port notes

Source of truth: the decompiled `com.ftport` Java (jadx output). Each Swift file mirrors one Java class.

| Step | Java | Swift (`Sources/FarlandCore/…`) | Status |
|---|---|---|---|
| 1 | `vfs/SzddDecompressor` (decompress, isSzdd) | `VFS/SzddDecompressor.swift` | done |
| 1 | `vfs/SzddDecompressor` (u8/u16/s16/s32) | `VFS/Bytes.swift` | done |
| 1 | `vfs/SzddDecompressor` (cp949/shiftJis/decode*Z) | `VFS/TextCodec.swift` | done |
| 1 | `java.util.zip.ZipFile` | `VFS/ZipArchive.swift` | done (new, no Java counterpart) |
| 1 | `vfs/GameVfs` | `VFS/GameVfs.swift` | done |
| 2 | `data/BmpImage` | `Data/BmpImage.swift` | compiled (CI) |
| 2 | `data/EventScript` | `Data/EventScript.swift` | compiled (CI) |
| 2 | `data/GameData` (+ string tables) | `Data/GameData.swift`, `Data/GameDataStrings.swift` (generated from the Java source) | compiled (CI) |
| 2 | `data/Unit` | `Data/Unit.swift` | compiled (CI) |
| 2 | `data/Fm2Map` | `Data/Fm2Map.swift` | compiled (CI) |
| 2 | `data/ApdSprite` | `Data/ApdSprite.swift` | compiled (CI) |
| 2 | `data/SaveData` (+ java.io Data streams) | `Data/SaveData.swift` | compiled (CI) |
| 3 | `render/SoftwareRenderer, UiCanvas` + iOS canvas | `Render/…` | |
| 4a | `engine/CombatRandom, CheatState, GameConfig, PlatformBridge`, `input/InputAction`, `audio/AudioBridge` | `Engine/…` | compiled (CI) |
| 4a | `engine/Pathfinder` | `Engine/Pathfinder.swift` | compiled (CI) |
| 4b | `engine/CombatEngine`, `engine/EnemyAI` | `Engine/…` | compiled (CI), v1.0.57 |
| 4b | `engine/Ft1NativeAI` (new in v1.0.57) | `Engine/Ft1NativeAI.swift` | compiled (CI) |
| 4b | `engine/SpellEffectSequence` | `Engine/SpellEffectSequence.swift` | compiled (CI) |
| 4c-1 | `engine/EventVm` (v1.0.57) | `Engine/EventVm.swift`, `Engine/EventVmHost.swift` | compiled (CI) |
| 4c-2 | `engine/GameEngine` drop 1: fields, ctor, sources, launch/close, palette/fade/camera/bgm, town, save/load | `Engine/GameEngine.swift`, `GameEngine+Core.swift`, `GameUi.swift`, `JavaMath.swift` | compiled (CI) |
| 4c-3..6 | `engine/GameEngine` drops 2-5 (units/map/party, turn flow, player turn, player combat) | `Engine/GameEngine+{Units,Turns,PlayerTurn,Combat}.swift` | compiled (CI) |
| 4c-7 | `engine/GameEngine` drop 6: enemy turn | `Engine/GameEngine+EnemyTurn.swift` | compiled (CI) |
| 4c-8 | `engine/GameEngine` drop 7: sfx lookup/playback, unit animation sfx clock, sprite + face caches | `Engine/GameEngine+Assets.swift` | compiled (CI) |
| 4c-9, 4c-10 | `engine/GameEngine` drops 8-9: cheats, `update`/`render` frame loop, input (`onActionDown`/pointer/hover) | `Engine/GameEngine+Frame.swift`, `GameEngine+Input.swift` | compiled (CI) — **GameEngine is fully ported (0 Java methods left)** |
| 4d | App target (XcodeGen `project.yml`), `build-ipa` workflow, on-device self-check | `App/*`, `project.yml`, `.github/workflows/build-ipa.yml`, `INSTALL.md` | written, not built yet |
| 5b-2 | `ui/CustomUi` battle HUD, action menu, pickers, forecast, hints, original unit window, town HUD + menu | `UI/CustomUi+Battle.swift`, `CustomUi.swift` | written, not compiled |
| 5b-3 | unit sheet, shop, settings, system menu, save/load, minimap, exp distribution, cheat menu | | next |
| 5 | `ui/CustomUi` (5.5k lines), iOS `AudioBridge`/`PlatformBridge`, touch + game-controller input, document pickers, SwiftUI shell | | next |

## Conventions
* Java `int` → Swift `Int`; wrap-around-sensitive code uses `Int32` with `&+ &- &*` (commented where it matters).
* Java `byte[]` → `[UInt8]`; signed reads via `Bytes.s8/s16/s32`.
* Java `String.trim()` → `TextCodec.javaTrim` (strips everything <= U+0020, not just whitespace).
* Java `File` → `URL`. Methods that returned null on failure still return `nil`.
* Case-insensitive paths: always go through `GameVfs.normalize`.

## Deliberate deviations
* `ZipArchive` replaces `ZipFile`; archive is memory-mapped, entries inflated lazily.
* Wrapper-prefix detection iterates keys in sorted order (Java used HashMap order → arbitrary).
* CP949 / Shift-JIS decoding never fails; invalid bytes become U+FFFD like Java's `new String(...)`.
* Shift-JIS uses CP932 (superset) to match MS932 behaviour.

## Verifying
`swift test` (CI does this on macOS). Optional real-data check:
`FT1_ZIP=… FT2_ZIP=… swift test --filter RealDataSmokeTests`

## Step 2 notes
* **jadx warnings resolved against smali**
  * `GameData.load`: file selection (`*.ndt` vs `*.dat`, `hard.dat`) follows the smali. jadx dropped the else branches.
  * `BmpImage.cropPortrait`: jadx emitted a `break` outside a loop; smali confirms "scan for index 255 when palette[255] is white, else topLeftIndex".
  * `GameData.FT2_TOWN_SPOTS[0].x1`: jadx printed `SaveData.FT2_HEADER_SIZE`; it is the literal 468 (a coordinate), same value by coincidence.
  * `ApdSprite.parseAnimScript`: jadx output is try/catch spaghetti. Reconstructed from its logical structure
    (tokens S/M/N/P/digits/@macro, `HP` prefix, `(sfx)` markers). Overflowing numbers (Java NumberFormatException) drop the token.
    **This is the part most worth checking against the original with real sprites once the renderer exists (step 3).**
* **Java int shifts in the save checkpoint**: `1 << i` is a 32-bit shift (count masked to 5 bits, sign-extended to long).
  Units 32..49 therefore alias bits 0..17 and unit 31 sets bits 31..63. Kept as-is so saves stay byte-compatible with the Android app.
* **`Unit` name clash**: Foundation also has a `Unit` class. Inside `FarlandCore` our `Unit` wins; code that imports both
  modules must write `FarlandCore.Unit` (the tests do).
* `String(format:)` uses `%ld` with Swift `Int` (not `%d`).
* Out-parameter arrays (`int[] out`) became tuple returns (`Fm2Map.tileToMapPixel`, `mapPixelToTile`) or `inout Int` cursors (`EventScript`).
* ARGB pixels are `UInt32` (Java signed int); all shifts in the original are masked with `& 255`, so results are identical.

## Data-layout finding (FT1 zip)
The pristine PC `FT1_Win_260819.zip` keeps normal events in `EvntN/EVENT01.DAT`, voice events in `EvntV/`, and hard-mode data in `DatH/`,
while the Android code only looks for `data/eventNN.dat`, `data/voiceNN.dat`, `data/hard.dat`. With the stock zip FT1 therefore finds
no stages. FT2 keeps everything under `data/` and is fine. Not changed in the port (it would deviate from the original); see the message.

## Step 3: renderer + display (this drop)

| Swift | Java origin | Notes |
|---|---|---|
| `Render/UiCanvas.swift` | `UiCanvas` | protocol + `UiColor` constants (Int32 -> UInt32 bit pattern) |
| `Render/SoftwareRenderer.swift` | `SoftwareRenderer` | engine-independent half: title/town/CG screens, palette+fade, background, tile passes, iso diamonds, cursor, shadow |
| `Render/CoreGraphicsCanvas.swift` | `GameSurfaceView` inner canvas | CGContext + CoreText; `PixelImage` converts `[UInt32]` framebuffers to `CGImage` |
| `App/FarlandApp.swift` | `MainActivity` / `GameSurfaceView` | SwiftUI shell: file picker (zip or folder), CADisplayLink, nearest-neighbour scaling, map viewer |

Deferred to step 4 (needs `GameEngine`): `renderBattlefield` units, highlights, combat numbers,
turn arrows, `zoomOnDash`, `drawUnitSprite`. `renderMap` is the engine-free subset and keeps the same
draw order (background -> ground tile pass -> [units go here] -> tall tile pass), so step 4 only has to
insert the middle part.

### FT1 folder layout
The earlier note about `EvntN/`, `EvntV/` and `DatH/` does not match `FT1_Win_260819.zip`: that archive keeps
`EVENT01..50.DAT`, `VOICE01..50.DAT` and `HARD.DAT` in `DATA/` like FT2, so `GameVfs` needs no fallback.
If you have a different FT1 dump with the `Evnt*` layout, a path alias in `GameVfs.normalize` is the place to add it.

### Running the first milestone
1. Create an iOS App project in Xcode (or via XcodeGen), add this package as a local dependency, add `App/FarlandApp.swift`.
2. Run, tap 열기, pick `FT1_Win_*.zip` or `FT2_Win_*.zip` -> title screen; 타이틀/맵 buttons switch views, drag pans the map.
3. Headless check on a Mac: `FT1_ZIP=... FT2_ZIP=... swift test --filter RealDataRenderSmokeTests`.

Not compiled here (no Swift toolchain in this environment); the CI `swift test` run is the first compile check.


## Step 4a: engine foundations (this drop)
* **Source version**: the decompile now supplied is APK **v1.0.51** (steps 1-3 were written against the v1.0.44 decompile).
  Steps 4+ follow v1.0.51. Data classes from steps 1-3 were not re-diffed against it; if behaviour looks off, compare those first.
* `CombatRandom`: bit-exact; unit test vectors come from a literal Python port of the Java.
* `Pathfinder.computeMoveRange`: jadx output was register spaghetti, rewritten from its control flow.
  Uses a hand-written `JavaMaxHeap` that copies `java.util.PriorityQueue` sift order, so equal-cost ties choose the same `parent[]` as Android.
* `PlatformBridge` / `AudioBridge` are Swift protocols; `File` -> `URL`, `int[]` icon -> `[UInt32]`. `isAndroid` keeps its name (iOS returns false).
* `GameConfig`: generated from the Java field list. `walkBeforeAction` is never loaded or saved in Java; kept that way.
* `InputAction` is `Int`-backed in declaration order.
* Tests: `EngineTests` (CI), `RealDataPathfinderTests` (needs `FT1_ZIP` / `FT2_ZIP`, skipped otherwise).


## Step 4b: CombatEngine + EnemyAI (this drop)
jadx problem spots, all checked against smali:
* `EnemyAI.decide`: jadx printed `i6 = i8` after the physical-attack block, which would throw away the running best score.
  Smali shows the best IS updated (`move v5, v1` on the improving path). Ported with a normal running maximum.
* `CombatEngine.executePhysical` (status application): jadx lost a `!`. Real condition:
  `!target.isImmobileStatus() || (status==3 && weaponSpecial in {4,5,8}) || (status==8 && weaponSpecial in {4,5})`.
  The status roll (one RNG draw) happens only when weapon special2 != 0 and the target is team 0 or the boss (FT2: unit 8, FT1: unit 10).
* `CombatEngine.forecastPhysical`: type-inference warnings only; `canCounter=false`, `counterDamage=0`.
* `applyOffensiveMagic` freeze/petrify: the popup text is always "동결!" even when the status set is petrify (5) — an original quirk, kept.
* RNG order that must not change: crit roll only when `!oneHit && !charged`; miss roll only when `!oneHit && !charged && !incapacitated`;
  `growStat` draws once, and a second time only if the first result did not exceed 999.
* `executeConsumableItem` returns `nil` when the target is nil (Java returned a result with a null target); callers must guard.
* `CombatEngine.isPhysicalTargetInRange` stays internal (it is `static` package-private in Java).

Tests: `CombatPureTests` (CI) and `CombatRealDataTests` (needs `FT1_ZIP` / `FT2_ZIP`: determinism after `resetRandom`, forecast bounds,
EnemyAI attacks an adjacent player, level-up).

## Step 4b (part 2): SpellEffectSequence
* No jadx warnings on this class. Names such as `Motion.STATIC` became `.staticPos` (`static` is a keyword).
* `GameEngine$$ExternalSyntheticBackport0.m` is `Math.floorMod`; ported as `floorMod`.
* The Java code reuses one counter (`i5`) with initial value 1 across branches: FT1 spell 47 adds **99** STAR layers (not 100),
  and FT1 spell 19 starts its loop at 1 (99 stars) while spell 64 starts at 0 (100). Kept.
* RNG order: FT1 rock rain draws name, x, y, variant in that order; thunder draws x then y until a valid tile, then the 19 delays afterwards.
  `usesBattleRandom` lists which spells consume the shared battle RNG (the engine must call `prepare` at the same moment as Android to stay in sync).
* `render(&fb, w, h, camX, camY, t)` takes the framebuffer `inout` (Swift value-type arrays).
* Not unit-tested against real sprites yet; the sequences need an `ApdSprite` with the spell animations, which arrives with the GameEngine port.


## Rebase to APK v1.0.57 (supersedes the v1.0.51 notes above where they differ)
Diff of v1.0.57 against v1.0.51 touches: `Unit`, `SaveData`, `CombatEngine`, `EnemyAI`, `EventVm`, `GameEngine`, `CustomUi`
(+ new `Ft1NativeAI`, + `throws Throwable` noise in `SoftwareRenderer`/`EventVm`, which is only jadx and not behaviour).
`Pathfinder`, `SpellEffectSequence`, `GameData`, `Fm2Map`, `ApdSprite`, `GameVfs` are unchanged.

* **Status numbering swapped**: 6 = silence, 7 = confusion (was 6 = confusion, 7 = silence). Changed in `Unit` (constants + status text),
  `CombatEngine`, `EnemyAI`. Anything that reads `status` as a bare number (GameEngine, EventVm, renderer icons) must use the new numbers.
* Spell 23 -> silence (status 6). Spell 28 now ALSO inflicts silence (status 6, "침묵!"; it was confusion before). Spell 52 -> confusion (status 7).
  Spell 53's random table is numerically identical, so its meaning changed with the numbering.
* `EnemyAI.Decision.faceDir` (new, -1 = unchanged): `GameEngine` applies it after the unit acts (`unit.dir = faceDir`).
  The "walk toward nearest enemy" fallback was re-structured by jadx but is equivalent.
* `SaveData.ft2ExtraTail` (new): non-legacy FT2 saves keep the 168 raw bytes after the 12-byte header verbatim and write them back;
  the `flags[]` array is only (re)written from memory when no raw tail was loaded. Legacy-port layout still reads `flags[]`.
* `EventVm` (not yet ported): FT2 now shows a banner (`engine.showBanner(text, 2500)`) at one point near line 1143 of the new source.
* `Ft1NativeAI`: see the header comment in the Swift file (smali-confirmed `continue`s, `lastIterMode` quirk, 16-bit stores).
  Used by `GameEngine` as `ft1EnemyAI`; signature `decide(map, gd, unit, units, stayFlag, disabledFlag)`.


## Step 4c-1: EventVm (merged onto step4b3, rebased to v1.0.57)
Merge note: this tree is step4b3 (v1.0.57 rebase of CombatEngine/EnemyAI/Unit/SaveData + Ft1NativeAI) plus the EventVm port.
* **`EventVmHost` protocol**: EventVm talks to the protocol in `Engine/EventVmHost.swift` (the ~60 members it uses, Java names kept).
  `GameEngine` must conform to it. `EventVmTests` runs the VM against a recording `MockHost` with synthetic EVENTnn.DAT files.
* **v1.0.57 changes to EventVm**: only opcode 62 (FT2 shows the objective as a 2500 ms banner). Everything else in the diff is jadx noise:
  `case Unit.STATUS_*` labels are just jadx naming numeric opcode cases (0, 4, 5, 6, 8, 9, 11 ...) after the constants were renumbered; no behaviour change.
  EventVm itself only uses status numbers 0, 1, 8, 9 (unchanged by the 6/7 swap).
* **jadx traps (smali-checked)**: `renderFt2OpeningCut` `fMax` and `loadVisualFrame` `activeCgPanT` are FLOAT divisions (`div-float`) although jadx prints them like int divisions.
  Opcode 19 really falls through into 20. Other int/float divisions checked one by one.
* **Numeric details kept from Java**: `(short)` casts on FT2 vars and all bit ops (`wrap16`), int wrap on FT1 add/sub (`wrap32`),
  `Math.round(float)` = floor(x+0.5) (`jround`), 32-bit shifts, the `24.0f / v` tint-speed idiom (`tintSpeed`), opcode 58 short-circuit.
* Dropped: `ft.traceOps` tracing, `int[] pc` cell (plain `Int` passed `inout`). FT1 sweat sub-op divides by `max(1, speed)`.
* Tests: `EventVmTests` (CI, no game data needed). Not covered: opening cut / visual scenes (need real BMPs), animation waits (need `ApdSprite`).

## GameEngine v1.0.51 -> v1.0.57 delta (for the GameEngine port, which targets v1.0.57)
* New fields: `actionInProgressUnit`, `ft1DecisionOriginX/Y`, `ft1EnemyAI` (`Ft1NativeAI`), `ft1EnemyFlags` (`IdentityHashMap<Unit,[Bool;2]>` -> keyed by `ObjectIdentifier`), `ft2ExtraTail`.
* `saveGame`/`loadGame` copy `ft2ExtraTail`; `resetCampaignState` clears it.
* `selectTileAtCursor`: new branch "path.size > 1 && selectedUnit.canAct" -> `plannedPlayerMove = PlayerMovePreview(path)`, `walkPlannedMove { keepCursorInView(); openSelectedActionMenu() }`.
* `beginMagicPick` checks `status == 6` (silence) now; `endPlayerTurn` confusion scan uses `status == 7`.
* `keepsMoveAfterAction(unit)`: FT1 player units that moved+acted may keep `canMove` (`actionInProgressUnit` is set in commitPlayerMove, magic cast, item use).
* `stepEnemyTurn`: FT1 (except stage-2 unit 9 special case) uses `ft1EnemyAI.decide(...)` with per-unit flags; `requeueFt1EnemyIfNeeded()` after each enemy step.

## GameEngine drop 1 notes (step 4c-2)
* `GameEngine` conforms to `EventVmHost`; members not ported yet live in `GameEnginePending.swift` as **TEMPORARY no-op stubs**
  (findUnitById, loadMap, loadStageUnits, unit add/remove, spawnEventProp, startScriptWalk, party items, shop/exp hooks,
  onEventStartBattle/onEventFinished/onStageCompleted, playWav, sprite/face caches, hasLivingEnemies, focusFirstActiveAlly,
  prewarmBattleSfx). Each later drop deletes the stubs it implements.
* `ui: GameUi?` is assigned after init (`engine.ui = CustomUi(engine)`); calls use `ui?.` so tests run without a UI.
* `getVfs()/getData()` are non-optional (EventVmHost); internal code uses the optional `vfs`/`data`.
* jadx float-division trap: `updateBgmFade` and `DashPresentation.progress` are `div-float` in smali (jadx printed int-style division).
* v1.0.57: `ft2ExtraTail` is reset in `resetCampaignState` and copied in `saveGame`/`loadGame`; the `1<<i` save-checkpoint quirk is kept.
* `setTownAccess` uses the raw bit `1 << index` while `isTownSpotAvailable` maps through (index<13 -> index+1, 13 -> 0, else 14); both as in Java.
* `listSaveSlots()` returns `[]` before a game is launched (Java: array of nulls).

## Step 4c-3: GameEngine drop 2 (units, map loading, party) — rebased on v1.0.57
New file `Engine/GameEngine+Units.swift`; the matching stubs were deleted from `GameEnginePending.swift`.
* `loadMap`, `loadStageUnits` (+ `initUnitStatsFromRace`, `hiddenPlacementStatus`), unit slots (`clearNonPartyUnits`, `clearAllUnits`,
  `removeUnitById`, `findUnitById/At/AnyUnitOrObjectAt`, `spawnEventProp`), walking (`startScriptWalk`, `startPathWalk`,
  `beginNextWalkStep`, `finishUnitWalkImmediately`), party (`promoteFt1Hero`, `copyDoppelgangerStats`, `refreshAllUnitsForTurn`,
  `restPartyBetweenStages`, party bag give/consume), `onEventStartBattle`, `onStageCompleted`, `hasLiving*`, `focusFirstActiveAlly`.
* **jadx traps (smali-checked)**: `loadStageUnits` had inverted loop conditions; `startScriptWalk` only queues a step for s/n/e/w
  (jadx printed the `add()` after the whole if-chain, which would queue a step for every other character too).
* `loadStageUnits` record = 28 bytes: id, race, level, dir, x(s32), y(s32), state, team, weapon, armor, bag0, bag1.
  Party members (team 0, id 1..9) reuse their party slot (existing slot with that id, else the home slot `id-1`, else the first free one)
  and are only re-initialised from the race table when the slot is empty or has `maxHp <= 0`. Others append to slots 10..49.
  `state == 9` (FT2) / `10` (FT1) means "placed hidden"; hidden team-7 objects get the new `Unit.hiddenUntilFound` (v1.0.57 field).
* Still stubbed: `onEventFinished` (needs `checkBattleEndConditions`, `offerCompletedPlayerTurn`, `tryTriggerStageEvent`), `playWav`, sprite/face caches,
  `prewarmBattleSfx`. Next drop: battle flow (player input, enemy turn, combat animation hooks).
* Tests: `GameEngineUnitsTests` (CI-safe) + FT1/FT2 real-data placement checks (`FT1_ZIP` / `FT2_ZIP`).

## Step 4c-4a: GameEngine drop 3 (turn flow, triggers, drops) — v1.0.57
New file `Engine/GameEngine+Turns.swift`; `onEventFinished` stub removed from `GameEnginePending.swift`.
* Event triggers: `tryTriggerStageEvent` (once per label, recorded in `triggeredEvents`), `...Repeatable`, `...OrGlobalEvent`, `tryTriggerEventInFile`.
* Battle end: `checkBattleEndConditions` (gameover event -> FT2 global script 0 / FT1 file 99 -> restart stage), `triggerStageClear`, `onEventFinished`.
* Unit turn end: `afterUnitCombatAction` (levelup/assist/beat/after/win event labels, FT2 facing prompt), `finishUnitTurn(KeepState)`,
  `keepsMoveAfterAction` (**side effect**: clears `actionInProgressUnit`, so it is evaluated before `canMove` is read), `offerCompletedPlayerTurn`,
  `beginPostActionFacing`, `confirmWaitFacing`, `updateUnitDashFromPath` (3+ straight tiles = charge bonus).
* Turn flow: `endPlayerTurn` (queue order: confused party members (**status 7** in v1.0.57), NPC allies, enemies), `processTurnStartStatuses`
  (poison 10%+1; recovery decay 15 for sleep/silence, 10 for petrify/confusion/freeze, 20 for levitate), `applyFt1RoundRecovery`, `beginNextPlayerTurn`.
* Loot: `handleEnemyDeathDrop` (enemy with item/gold becomes a team-7 object, race 69/70 in FT1, 8/9 in FT2), `checkTreasureAt`.
* Popups: `addPopup`, `showCombatPopup` (digit sprites from the "number" APD when available; text fallback otherwise — the sprite cache is still a stub,
  so popups are text until the sprite drop).
* Colours: `FloatingPopup.color` stays Java's signed Int; `GameEngine.javaColor(UiColor.x)` converts the canvas' UInt32 constants.
* Still pending: `stepEnemyTurn` / enemy animation scheduling, player action menus (`selectTileAtCursor`, `commitPlayerMove`, attack / magic / item flows),
  input handling (`onActionDown`, pointer), `update` / `render`, sfx + sprite caches.
* Tests: `GameEngineTurnsTests` (CI-safe; RNG-dependent assertions rely on the first `CombatRandom` draw being 42).

## Step 4c-5: GameEngine drop 4 (player turn flow) — `Engine/GameEngine+PlayerTurn.swift`
Select / plan move / commit move, the `begin*` pickers, cancel, cursor helpers, forecast and AoE preview. The notes at the top of the file
list the jadx traps (`cancelBattleSub`'s empty `if`, the `$SwitchMap` numbering, `beginMagicPick`'s literal 6 = silence).
It needs the three executors from the next drop (`runPlayerPhysicalAttack`, `executePlayerMagicCast`, `executePlayerUseItem`).

## Step 4c-6: GameEngine drop 5 (player combat executors) — `Engine/GameEngine+Combat.swift`
* **Physical attack**: `runPlayerPhysicalAttack` (Java `startPlayerPhysicalAttack`, bridge-renamed by jadx) -> `startPhysicalAttackAnimation`
  (ATTACK1 / ATTACK6 when charged / DASH_ATTACK1 charge dash with a `DashPresentation`) -> `resolvePlayerPhysicalStrike` -> `finishPlayerPhysicalFollowup`.
* **Magic**: `executePlayerMagicCast` (cast clip, effect start, battle-RNG spells start their effect only after the roll) -> `resolvePlayerMagicCast`
  -> `presentPlayerSpellImpact` -> `finishPlayerSpellFollowup`. FT2 dragon spells 19 / 26 hold the HP change back (`SpellTargetState`,
  `captureDragonTargets`, `scheduleDragonImpact`) until the screen-wide clip reaches its impact.
* **Consumables**: `usePartyConsumable`, `useConsumableFromSheet`, `sheetItemBlockedReason`, `executePlayerUseItem`.
* **Helpers**: `startBattleEffect` / `activateBattleEffect` / `startSpellEffect`, `playAttackSfxForUnit`, `triggerHitMark`,
  `startUnitDeathFade`, `awardExpWithWindow`, `schedulePlayerCombatResults`, `showCombatResults`.
* **jadx traps (checked against smali / Java)**:
  * `SaveData.FT2_EXTRA_SIZE` (= 180, **not** 168) is printed in place of the literal 180 for the charge-dash minimum, the skip-animation death delay and the dying fade.
  * `startBattleEffect`: jadx duplicated the tail of the method; smali has a single `isTransferEffect` check on the `"EFFECT"` -> `"EFFECTA"` rename for every path.
  * `presentPlayerSpellImpact` duration: `skip ? 160 : (dead ? 540 : 400) / speed` (division binds to the inner ternary only).
  * Charge-dash duration is float arithmetic (`totalDurationMs * 1.6f / speed`) rounded with Java `Math.round` (`JavaMath.round`).
  * The spell exp loop keeps a separate "support index": each non-hostile (support) target halves the exp one step further (`halvings`).
* Java `throws Throwable` is dropped; stored `Runnable`s are closures with `[weak self]`.
* Effects still resolve to nil sprites until the sprite/sfx drop (`GameEnginePending.swift` stubs), exactly like Java with a missing APD.
* Still pending: `stepEnemyTurn` + enemy animation scheduling, `update` / `render`, input (`onActionDown`, pointer), sprite/face caches, sfx.
* Tests: `GameEngineCombatTests` (CI-safe).

Not compiled here (no Swift toolchain in this environment): the CI `swift test` run is the first compile check for steps 4c-5 and 4c-6.

## Rebase to APK v1.0.66 (supersedes v1.0.57 where they differ)
Diff v1.0.57 -> v1.0.66 (the supplied archive was truncated; the 117 complete files were recovered, all `sources/` Java is intact):
only `GameEngine`, `SoftwareRenderer`, `CustomUi` (+ its jadx backport helpers) and `MainActivity` (one constant name) differ. `EventVm`, `CombatEngine`,
`EnemyAI`, `Ft1NativeAI`, `Unit`, `SaveData`, `GameData`, `Fm2Map`, `ApdSprite`, `GameConfig` are unchanged.
* **GameEngine** (applied): new fields `ft2TurnCardText` / `ft2TurnCardUntilMs` + `isFt2TurnCardVisible(now)`; `onEventStartBattle` shows the FT2 "턴N" card
  (3000 ms) instead of the banner when `isFt2() && config.originalUi`; `FloatingPopup.DIGIT_INTERVAL_MS` is now **0** (was 100), so every digit of a damage
  number starts together: `showCombatPopup` duration is `i * 0 + clip` (it uses the constant, so a future change is one edit).
* **SoftwareRenderer** (NOT applied yet - only engine-dependent code changed; the engine-free step-3 part has jadx noise only):
  `drawCombatNumbers` stagger `i3 * 100` -> `i3 * 0`; `drawUnitShadow(..., boolean z)` overload (`z ? i5 : i5/2`); new `isRaisedOverRear`,
  `drawHighlightsOnDiagonal` (uses `config.originalUi`, `drawOriginalMoveDiamond`, `drawOriginalTintDiamond`); `renderBattlefield` / `drawUnitSprite`
  were rewritten. Port these straight from v1.0.66 in the unit-drawing drop.
* **CustomUi** (~1180 changed lines, step 5): port from v1.0.66 directly; it must conform to `GameUi`.

## Step 4c-7: GameEngine drop 6 (enemy turn) - `Engine/GameEngine+EnemyTurn.swift`
`stepEnemyTurn` phases 0/1/2/25/26/28/27/3, `requeueFt1EnemyIfNeeded`, `presentEnemySpellImpact` (jadx name `lambda$stepEnemyTurn$26`),
`scheduleEnemyCombatResults`, `restoreEnemyActionTargets`. `update()` (later drop) must call `stepEnemyTurn(now)` while `state == .battleEnemy`.
* **smali-checked constants**: skip-animation cap for `startSpellEffect` is the literal **180** (jadx prints `SaveData.FT2_EXTRA_SIZE`; the player side uses 260),
  otherwise `Int32.max`; strike wait `(anyKilled ? 480 : 300) / speed` (jadx prints `SoftwareRenderer.FB_H` = 480, same value); spell impact wait
  `(anyKilled ? 480 : 320) / speed` then follow-up 120 ms; attack wait `skip ? 60 : (dur > 0 ? dur / 2 : 190 / speed)`; cast wait `skip ? 70 : 220 / speed`;
  phase delays 140 (no walk), 120 (after walk), 80 (idle), 110 (after strike).
* Event-resume behaviour: a `battleNN` encounter only sets `state = .battleEnemy` when it resumes; phase 2 then runs again, the label is already consumed, so the
  attack starts. After `beatNN`/`afterNN` events the phase is reset to 0 and `resumeCombatAfterEvent` restores `.battleEnemy` if stage and map are unchanged.
* `ft1EnemyFlags` (`computeIfAbsent`) is filled for every unit that goes through `Ft1NativeAI`, i.e. also for FT2 enemies; `requeueFt1EnemyIfNeeded` therefore also runs for them
  (Java does the same: the FT2 requeue only matters when the AI moved and can still act).
* Tests: `GameEngineEnemyTurnTests` (CI-safe: queue handling, walking/callback/result phases, requeue rules, faceDir, spell impact timing).
* Still pending: sfx (`playWav`, `prewarmBattleSfx`) + sprite/face caches, cheats, `update` / `render`, input (`onActionDown`, pointer), SoftwareRenderer unit drawing.

## Step 4c-8: GameEngine drop 7 (sfx, sprite + face caches) - `Engine/GameEngine+Assets.swift`
`GameEnginePending.swift` no longer holds any stub; it only declares `extension GameEngine: EventVmHost {}`.
* **Sfx**: `resolveWavPath` (aliases: sword/hit/miss/death/magic/heal/click/cancel/shop, FT1 vs FT2 targets; search `wave/`, `sound/`, `voice/`, root; FT2 `whitsle` -> `wave/whistle.wav`),
  `playWav` (skips `PORT_ONLY_CUES` names, needs `config.sfxEnabled`), `prewarmBattleSfx` (21 names), `playUnitAnimationSfx(now)` (**`update` must call it every frame**).
  The latter is rewritten from jadx register spaghetti: plays `battleNN` for steps whose start lies in (last, now]; loops replay each cycle; the clock is `speed`x for scripted clips and DASH_ATTACK1.
  `Unit.sfxClockClip` changed from `Any?` to `ApdSprite.Animation?` (compared by identity).
* **Sprites**: `getSpriteCached` (lowercase key; fallbacks: spaces -> `_`, text before the first space, trailing `b` -> `a`; FT2 `breath_4` swapped for FT1's complete copy when the
  two files are byte-identical, see `loadSharedWindBreath`), `getSpriteForUnit(unit)` and the 2-argument form used by the dash code. The sheet-selection tail was checked against smali.
  Failed loads stay cached as misses (`[String: ApdSprite?]`, `.some(nil)`), like Java's `HashMap.containsKey`.
* **Faces**: `getFaceCached` (`bmp/faceNNa.bmp`, cropped with `cropPortrait`, misses cached).
* With the sprite cache live, damage numbers now use the `number` APD digit sprites (`showCombatPopup`), and spell / hit effects resolve real clips.
* Tests: `GameEngineAssetsTests` (folder-source VFS built on the fly: alias tables, search order, port-only cues, prewarm, negative caches).
  Not covered without real sheets: `getSpriteForUnit` branch choice and the animation sfx clock (use `FT1_ZIP` / `FT2_ZIP` runs).
* Still pending: cheats, `update` / `render`, input (`onActionDown`, pointer), SoftwareRenderer unit drawing (v1.0.66 versions), CustomUi, audio/picker, XcodeGen + IPA workflow.

## Step 4c-9: GameEngine drop 8 (frame loop) + interim battlefield render — APK v1.0.66
Recovered the truncated v1.0.66 archive by scanning local ZIP headers (117 complete entries, all `sources/` intact; `smali/` has the engine and render classes).
`GameEngine_PlayerTurn.swift` that was uploaded alongside is byte-identical to `Engine/GameEngine+PlayerTurn.swift` (nothing to merge).
The cheat actions (`cheatAddGold`, `cheatFullRestoreParty`, `cheatLevelUpParty`) were already ported in step 4c-4a; the cheat *menu* is
`GameUi.toggleCheatMenu()` and is triggered from `onActionDown` (input drop).

New file `Engine/GameEngine+Frame.swift`:
* `update(now)`: frame delta `min(0.1, max(0.001, dt))`, bgm fade, `playUnitAnimationSfx`, stick camera pan (360 px/s, battle states, no overlay), event camera scroll,
  smoothstep camera pan, fade, palette / white-flash stepping, per-unit sprite alpha, walk progress (5 tiles/s x speed, carries the remainder across steps,
  `keepTileInView` for the active unit), popup expiry, battle-effect expiry, then the per-state switch
  (**SwitchMap, verified**: 1 EVENT -> `eventVm.update`, 2 BATTLE_ANIM -> run `pendingAnimCallback` once nobody walks and `animResumeAtMs` passed,
  3 BATTLE_ENEMY -> `stepEnemyTurn`, 4 STORY_SCROLL -> `storyScrollY += dt * speed * 34`). jadx labelled these cases with `Unit.STATUS_*` names.
* `render(canvas, now)`: title / town / CG layers / composite CG / battlefield / blank (launcher, story scroll), then `ui.render`.
* `focusNextUnactedAlly` (returns false outside the player phase or when nobody can act; commits a planned move first and re-runs itself),
  `cycleActiveAlly(delta)` (jadx bridge name `m21lambda$cycleActiveAlly$28...`; falls back to all living allies), `equipItemFromUnitBag`, `unequipSlot`,
  `isFastForwardActive`, `isR2FastForwardHeld`, `clearHeldInputs`, `isExpWindowVisible`.

New file `Render/SoftwareRenderer+Battlefield.swift` (**interim**): `renderBattlefield` ports the FT1 palette step, both screen shakes, background + tile passes and the
palette / fade tail. Highlights, units, shadows, dash presentation, cursor, spell / battle effects, combat numbers and popups are the next (unit-drawing) drop.
* **jadx trap (smali-checked)**: the combat-shake amplitude is `Math.round(amp * (1f - elapsed / (float) duration))` - jadx dropped the `(float)` casts and printed what looks
  like an integer division (smali has `long-to-float` + `div-float`).

Tests: `GameEngineFrameTests` (delta clamp, speed scaling, smoothstep pan, fade clamp, palette stepping, walking rollover, popup expiry, one-shot anim callback,
stick pan only in battle, fast-forward flags, exp window, ally cycling both directions + fallback, focus-next, equipment guards).
Not compiled here (no Swift toolchain): CI `swift test` is the first compile check for 4c-9, as for the earlier drops.

Still pending: input (`onActionDown` incl. cheat menu toggle, `onActionUp`, `onAnalogSticks`, pointer / world tap / hover, `pickGroundTile`, `unitTileAtScreen`),
SoftwareRenderer unit drawing (v1.0.66: `drawUnitSprite`, `drawHighlightsOnDiagonal`, `isRaisedOverRear`, `drawCombatNumbers`, `drawUnitShadow(..., Bool)`),
CustomUi (v1.0.66, conforms to `GameUi`), audio + file picker, XcodeGen + unsigned-IPA workflow.

## Step 4c-10: GameEngine drop 9 (input) — `Engine/GameEngine+Input.swift`, APK v1.0.66
`onActionDown`, `openBattleOrTownWindow`, `onActionUp`, `onAnalogSticks`, pointer forwarding (`onPointerDown/Move/Up`, `onRightClick` -> `ui`),
`pickGroundTile`, `unitTileAtScreen`, `onWorldTap`, `onWorldHover`. `Fm2Map.mapPixelToTile(_:_:terrainOnly:)` is the Java 4-argument overload
(the 2-argument form delegates with `terrainOnly: false`).
* **Order inside `onActionDown`** (matches smali): fast-forward / speed-cycle / zoom-toggle -> story-scroll confirm -> stage-card dismissal (does not return) ->
  global hot keys outside launcher / title (shop overlay blocks cheat menu / settings / quick load; quick save only in battle states; quick load always) ->
  `ui.onActionDown` (a consumed action stops here) -> event / town / battle routing.
* **jadx traps (smali-verified)**: the `$SwitchMap` numbers are explicit in the dump (1 UP ... 6 CANCEL, 7 PREV_UNIT, 8 NEXT_UNIT, 9 END_TURN, 10 MENU, 11 UNIT_LIST, 12 MINIMAP);
  in the WAIT_DIR facing prompt **every case returns** (jadx lost the `return`s and showed fall-through into the cursor switch), so END_TURN / PREV / NEXT are ignored there.
* Stick cursor steps are throttled to one per 145 ms, dead zone 0.55, vertical axis wins over horizontal; the right stick feeds `stickCamDx/Dy` for `update`.
* Taps: in the facing prompt a tap within 14 px of the unit's chest confirms, otherwise the quadrant (`calcQuadrantDir`) turns the unit (a tap on the current facing confirms);
  hover only turns the unit (no sound). Unit pick box: 16 px left / right, 52 px above and 10 px below the tile centre, nearest unit (largest x + y) wins, walking units are skipped.
* Tests: `GameEngineInputTests` (recording `GameUi`: speed / zoom, story, event, town, hot keys, shop overlay, consumed actions, facing block, sticks, pointer forwarding)
  + real-map picking checks with `FT1_ZIP`.
* Still pending: SoftwareRenderer unit drawing (v1.0.66), CustomUi, audio + file picker, XcodeGen + unsigned-IPA workflow.

## CI status (macOS runner, `swift test`)
First full run of everything through step 4c: **Build complete, 203 tests, 11 skipped (need real data), 4 failures.**
All 4 failures were wrong test expectations, not port bugs (each checked against the Java):
* `GameEngineAssetsTests.testSearchOrderExtensionAndBackslashes`: `resolveWavPath` returns the caller's spelling
  (`"voice/" + name`, Java too) — expected `voice/bar.WAV`.
* `GameEngineInputTests.testBattleTapAndHoverWithoutMapDoNothing`: the Java constructor sets `cursorX = cursorY = 5`.
* `GameVfsTests.testNormalize`: Java strips `"./"` in one loop and `"/"` in the next, so `"/./x"` normalizes to `"./x"`.
* `SaveDataTests.testRoundTripFT2`: since v1.0.57 the 168-byte FT2 tail is kept raw (`ft2ExtraTail`) and flags 25..49 are not
  copied back into `flags` on load (Java identical). The test now checks the raw tail and a header flag (`flags[3]`).
Also removed an unused-variable warning in `RealDataSmokeTests`.

**Still unverified (needs real data / a device):** everything marked "real data" in the tests — run
`FT1_ZIP=… FT2_ZIP=… swift test` locally once; `getSpriteForUnit` sheet choice, `startSpellEffect` alternative clips and the
`ApdSprite.parseAnimScript` reconstruction are the riskiest spots.

## Step 4d: first installable build (no Mac)
* `project.yml` (XcodeGen) generates `FarlandTactics.xcodeproj` in CI; the app target = `App/` + product `FarlandCore`.
* `build-ipa.yml` builds Release for `iphoneos` with signing disabled and zips `Payload/FarlandTactics.app` into
  `FarlandTactics-unsigned.ipa` (artifact + rolling `latest-ipa` pre-release).
* `App/Diagnostics.swift` is the on-device replacement for the real-data XCTests (11 skipped in CI). It reports PASS/FAIL lines
  and keeps a crash breadcrumb (`UserDefaults diag.currentStep`) because a Swift trap cannot be caught.
* The App target had never been compiled before this step: first CI run of `build-ipa` may surface app-only compile errors.

## Rebase to APK v1.0.75 (engine/data layer, on step5a3)
Note: my earlier "step 4c-9" drop (Update/render) was never delivered; the user's `GameEngine+Frame.swift` / `+Input.swift` replace it.
Ported from the v1.0.66 -> v1.0.75 diff (smali-checked where jadx was unclear):
* `ApdSprite`: `AnimStep.impact` (an `A` outside parentheses marks the strike/arrow landing, carried across `M` rescaling), `Animation.impactMs` (cumulative time at the first impact step, -1 if none), `rawScripts`.
* Bow: `GameEngine.ArrowFlight`, `startArrowFlight` (wait = impact offset + `bowSampleCount*30` ms, only for category-0 weapons with `specialParam1 == 3`, never when the battle animation is skipped), `bowAimClip`/`bowSampleCount`/`roundHalfAway`; `startPhysicalAttackAnimation` picks `ATTACKn` (bow: lob when height differs > 16 px along the line; other weapons: `specialMagicId`) and skips the ATTACK6 charge clip for bows. Player attack and enemy phase 2 use the flight time as the wait. The renderer must draw `arrowFlight` (sprite "arrow", `RUN`/`RUN1`; see `SoftwareRenderer.java` ~535).
* `GameConfig`: `hudUnitButton/MapButton/SaveButton/CheatButton/MenuButton`, `restartStageOnWipe`.
* Wipe handling: `checkBattleEndConditions` only tries the file-level `gameover` event (0 / 99); `onEventFinished` returns to title unless `restartStageOnWipe`.
* Revive (magic 41/69 and the consumable) resets the anim to STAND; dead party members still block tiles in `Pathfinder`; `DOWN1/DOWN2` come from `char_NNb` when it has them; an actor who cannot act gets the post-action facing step; equip refusal text changed; `GameUi.showNotice` (default no-op) is called after the ENDING story scroll.
* Still pending: SoftwareRenderer unit drawing + arrow drawing (v1.0.75), CustomUi (v1.0.75, implements `showNotice` and the HUD flags), gamepad, audio/picker polish.


## Step 5a-2: unit drawing (SoftwareRenderer.renderBattlefield, APK v1.0.75) — `Render/SoftwareRenderer+Battlefield.swift`
Replaces the interim battlefield renderer. All of `SoftwareRenderer.java` v1.0.75 that needs the engine is now ported:
`renderBattlefield` (per-diagonal interleave of tile parts, highlights and units), `drawHighlightsOnDiagonal` + the highlight bit mask,
`isRaisedOverRear`, `drawUnitSprite` (size ring, hit flash, dying blink / fade, dash charge ghosts, sweat, placeholder box), `getUnitScreenPos`,
`getUnitDepthDiag`, `isUnitBehindMapObstacle` (alpha-58 ghosts), battle / caster effects, **arrow flight (new in v1.0.75)**, cursor brackets,
HP bars, facing arrows (+ fallback arrow), combat numbers, dash zoom. `SoftwareRenderer` gained `dash`, `highlightMask` and a settable `ft1PaletteStep`.

smali diff v1.0.66 -> v1.0.75 of the whole renderer: only `renderBattlefield` (arrow flight block) and `drawUnitSprite` (knocked-out ally) changed.
* **drawUnitSprite v1.0.75**: a knocked-out ally whose dying time is over switches to `DEAD` if the sheet has `F.DEAD` or `B.DEAD`, else `DOWN2`
  (never re-selected while it already plays DEAD / DOWN2). jadx 75 output of this method is mangled (`!z3`, `isPlayerControlled() ||`); the instruction
  sequence is otherwise identical to v1.0.66, so the v1.0.66 logic is used (dash ghosts for the dash attacker, 200 alpha for a finished player unit).
* **Float divisions that jadx prints as integer division (smali: long-to-float + div-float)**: combat shake amplitude, arrow-flight progress, dying fade progress.
* **HP bar colour (smali)**: player units green while `canMove || canAct`, grey `-9730699` when done; all others `-1092784`.
* Arrow flight: from / to tile centres lifted 24 px, lob arc `((|dx|+|dy|)*8+24) * 4 * t * (1-t)` px, straight shots use `RUN1` frame 0, lobs scrub `RUN`
  over the flight (`(totalMs-1) * t`), `F.`/`B.` by `dir < 2`, mirrored with `isDirFlipped`. Drawn after the spell effects, before the cursor.
* Not ported on purpose: `drawUnitShadow(..., Boolean)` overloads are dead code in v1.0.75 (never called).
* Tests: `RendererBattlefieldTests` (no-map frame, knocked-out predicate, fade). Real-map / sprite drawing needs `FT1_ZIP` + a device (Diagnostics).
* Still pending: CustomUi (5b: menus, dialogs, HUD, `showNotice`), gamepad, audio / picker polish.

## Step 5b-2: battle HUD, action menu, pickers, town HUD/menu (APK v1.0.75) — `UI/CustomUi+Battle.swift`
Ported: `renderBattleHud`, `renderBattleSubUi` (action menu, magic picker, item picker, forecast card, hint banners incl. the
FT.EXE-style prompts), `renderOriginalUnitWindow` + `originalUnitWindowUnit`, `drawProportionalPortrait`, `renderTownHud`,
`renderTownMenu`, `battleActionEnabled` / `moveBattleActionFocus` / `executeBattleAction`, `getActiveBagSlots`, and the battle
part of `handleMenuAction` / `menuSelection` / `isMenuConfirmation` (+ town-menu keys, `openActionMenu` / `openMagicPicker` /
`openItemPicker` / `openTownMenu`). `CustomUi.swift` got the new fields and the `render()` dispatch.

**Reference check.** The port was written from the v1.0.75 decompile and then compared line by line with the original Java
source (`latest_source.zip`, `src/java/com/ftport/core/ui/CustomUi.java`): layout numbers, texts and logic agree, and every ARGB
constant was checked mechanically (decimal Int32 in Swift == hex literal in the source). jadx traps found on the way:
* `drawProportionalPortrait`: aspect ratio is a **float** division (smali `div-float`); jadx printed it like an int division.
* `cancelBattleSub` (5b-0 / PlayerTurn): jadx printed an empty `if`; smali has `return`. `$SwitchMap` numbers: 9 = ACTION_MENU.
* jadx names such as `Unit.STATUS_SILENCE /* 6 */` in `switch` labels are just the numbers 0..8 (menu indexes / overlay ordinals).

**Tip for the remaining 5b-3 work:** `latest_source.zip` is the real source (3.4k-line CustomUi with comments, no jadx artefacts).
Prefer it over the decompile whenever both exist; its `renderVirtualGamepad` equivalent lives in `ftorig/VirtualPadOverlay.java`.

Not drawn yet (still the 5b-1 "UI 미구현" stubs): system menu, unit sheet (`openUnitSheetFor` / `sheetTab` is already set), minimap,
save/load, shop, exp distribution, settings, cheat menu. These are the HUD / action-menu buttons "메뉴", "치트", "저장", "지도",
"유닛", "장비", "스테이터스".

Tests: `CustomUiBattleTests` (18 tests: action rules, focus wrap, taps, keys, pickers, hints, forecast, HUD settings, portrait
ratio, town HUD + menu). Not compiled here; run the CI.

## Step 5b-3: system menu, unit sheet, minimap, save/load, shop, exp distribution, settings, cheats (APK v1.0.75)
Ported from the real source (`latest_source.zip`, `CustomUi.java` 1313-2325, 2692-3075), files `UI/CustomUi+Sheets.swift` and `UI/CustomUi+Menus.swift`;
`CustomUi.swift` got the state fields, `open*` implementations (the 5b-1 "UI 미구현" banner is gone), render dispatch, the shop drag-scroll in the pointer
handlers and the 5b-3 branches of `menuSelection` / `isMenuConfirmation` / `handleMenuAction` / `executeFocusedOverlayItem`.
Notes:
* Settings has 23 rows but `overlayItemCount()` stays 25 as in the Java (`SETTINGS_COUNT`): pad focus can reach two empty rows, exactly like the original.
* `toggleSetting`: rows 4 (haptic) and 5 (window style) are special; every later row maps to `idx - 2` into the old switch.
* `UNIT_LIST` closes the unit sheet; shop `CANCEL` asks first; exp distribution `CANCEL` commits.
* Save row strings use `String(format:)` with `%2ld` etc. (same padding as Java `%2d`); town saves are `turn > 32768`.
* Colors written as `0xAARRGGBB` literals are UInt32 (canvas) or `i32(...)` (Int32 widget parameters).
* Tests: `CustomUiMenuTests` (stat text, item brief, sheet keys, save rows, shop sell entries / buy rules, exp math, settings toggles, cheats). Not compiled here.

## Rebase to the latest unified APK (`FarlandTactics12-Unified-Android`, app 1.0.2) — on step7
The new APK is a *unified* launcher (`com.ftunified`) that hosts two apps: the remaster (`com.ftport`, what this port follows) and an
emulator-based original (`com.ftorig`, `NativeBridge` / `EmuSurfaceView`, out of scope). Only `com.ftport.android.*` and a handful of
`core` classes differ from v1.0.75.

**How the delta was found.** jadx text diffs of `GameEngine` / `SoftwareRenderer` / `CustomUi` / `EventVm` look huge (hundreds of lines) but
are renumbered locals, `throws Throwable` annotations, `switch (enum)` instead of `$SwitchMap`, and `VirtualPadOverlay.BTN_R1` instead of the
literal `10`. A register- and label-normalised comparison of the smali, method by method, shows the *only* changed methods in `core`:
* `GameEngine.returnToLauncher()`,
* `PlatformBridge` (new `onReturnToLauncher()` + its `$default$` stub),
* `SoftwareRenderer.renderBattlefield()` (and the deletion of `drawTilePartsFiltered` / `isRaisedOverRear`).
Everything else - `CustomUi`, `EventVm`, `CombatEngine`, `Unit`, `GameData`, `GameConfig`, `Ft1NativeAI`, audio, input - is instruction-for-instruction
identical to v1.0.75, so no UI / engine port work is needed for this APK.

**Ported**
* `renderBattlefield` (instruction-level diff): the separate whole-map ground pass is gone; the diagonal sweep draws **all pass-0 parts** with
  `drawTileParts` (no ground / tall split, no redraw for tiles raised over their rear neighbours - `isRaisedOverRear` deleted); tile culling in both
  the pass-0 and pass-1 loops is now **x -160...800, y -360...720** (was y -280...660). Highlights, units, HP bars, effects, arrow flight, cursor,
  numbers, fade, dash zoom are unchanged. `drawMapTiles` / `drawTilePartsFiltered` stay only for the old map viewer.
* `PlatformBridge.onReturnToLauncher() -> Bool` (default `false`) and `GameEngine.returnToLauncher()`: after `closeActiveGame()` and
  `state = .launcher` the engine asks the platform; `true` skips `ui.onEnterLauncher()`. Android's `RemasterActivity` finishes itself and returns `true`;
  iOS keeps its launcher in the engine state machine (SwiftUI overlay reads `engine.state`), so `IosPlatform` uses the default.
* Test seam `Fm2Map.synthetic(grid:layerBmps:_:)` (internal, tests only).

**Tests** (`LatestApkRebaseTests`, CI-safe, no game data): vertical culling edges (-360 / -361, 720 / 721) for pass 0 and pass 1, unchanged horizontal edges
(-160 / -161, 800 / 801), every pass-0 `offY` drawn by the sweep, pass 0 under units / pass 1 over units, `returnToLauncher` with and without a handling host.
`MockPlatform` got `handlesReturnToLauncher`. Not compiled here (no Swift toolchain): CI is the first check.

**Not ported on purpose**: `com.ftorig.*`, `com.ftunified.*` (Android launcher), `RemasterActivity` (Android key map is already mirrored by `GamepadInput`).

## Rebase to Unified APK v1.0.3
Only `GameVfs` changed on top of the v1.0.75 / latest-unified state (details and method in NEXT_5a.md, last section):
junk archive entries ignored, shortest wrapper prefix, `hasCoreGameAssets` gate in `probeSource`.
Real FT1 / FT2 zips pass the gate (checked against their entry lists). `ANDROID-RECONSTRUCTION.txt` of that decompile reports one failed method
and 79 methods without bytecode; none of them is in the classes compared.


## Unified launcher screen (APK `com.ftunified` v1.0.3) — iOS: `App/LauncherView.swift`, `Sources/FarlandCore/Engine/LauncherSettings.swift`
The Android app starts in `MainActivity` (title, 3 control-mode tabs, two game cards, 6 option pills, 공통 설정 dialog) and hands over to
`RemasterActivity` (this engine) or `OrigActivity` (original FT.EXE / FT2.EXE through a native PE loader). iOS now has the same screen:
* `LauncherView` (SwiftUI): sizes, gradients and ARGB values copied from `buildLauncherUi` / `makeGameCard` / `makeRpgButton` / `styleRpgTab` /
  `styleStatusBadge`. Wide (landscape or >= 600 pt): cards side by side, container max 960 pt; otherwise stacked, max 540 pt.
* `SettingsSheet` = `showSettingsDialog`: the same 14 rows in the same order; tapping a row cycles it (thresholds in `LauncherSettings`).
* `LauncherSettings` = `OrigConfig` + `syncSharedSettingsToRemaster`: shared values are mirrored into the keys `GameConfig` reads
  (`virtualGamepadEnabled = controlMode == 0`, padScale clamped 0.85...1.45, r2Speed 2...3, gameSpeed 1...3). Launcher-only values live under `orig.*`.
  On load the remaster's keys win (the in-game settings screen may have changed them); a first launch shows 직접 터치 because the iOS pad default is off.
* `IosPlatform.requestPickGameData(_, pickZip)` now opens a folder picker or a ZIP picker (separate buttons like Android); a pick for the wrong
  game is registered for the game it really is, with a toast.
* The old self-check stays as two small text buttons under the pills.

**Not ported: "◆ 원본 시작".** The button is there, but it only shows a notice. The original-binary player is native code
(`pe_loader`, `ddraw_hle`, `audio_hle` ... in the Android project's `src/native`, loaded through `com.ftorig.android.NativeBridge`); iOS has no counterpart
and cannot JIT, so it would need an interpreter-based x86 core. `원본 디버그` and `마우스 감도 (원본)` / `원본 BGM 볼륨` are stored but unused for the same reason.
Also not ported: ZIP extraction and the busy badge (iOS reads ZIPs in place) and SAF folder import (the iOS picker returns a security-scoped URL).
Tests: `LauncherSettingsTests` (cycles, names, sync + clamps through `GameConfig`, in-game changes, first launch). Not compiled here: CI is the first check.

## Android v1.0.6 reports ported (FT1 stage 4 / 5 flashback scenes, FT2 Al's costume)
* **FT1 `[03 -> 04]` Valgaran-Kaiser and `[04 -> 05]` Kassim-Nora**: EVENT04 / EVENT05 fade to black (OP 0x03) and then open the flame-tinted flashback
  with SUBOP 8 + SUBOP 9 (16) instead of an OP 0x02. `setPaletteTint` now replaces a pending black fade-out when the new tint is visible
  (`r + g + b > 0.01`): same fade speed, instant for `speed >= 50`. Before, `fadeAlpha` stayed 1.0 and only the dialogue box was visible.
* **FT2 `[01]` Al in the guild**: the bedroom scene switches Al to `CHAR_01C.APD` (blanket). OP 0x23 (refresh units) and `enterTownMode()` now put
  the party (slots 0-9) back to `spriteSuffix = "a"`, `customApdName = nil` (town also resets the clip to `SET`).
* Not ported on purpose (not reported on iOS): white screen after the hand's spell (4), FT2 MP recovery (5), depot-scene Al visibility (6, iOS has `hiddenBySubOp15`).
* Tests: `GameEngineV106Tests`, `EventVmTests.testRefreshOpcodeRestoresTheCutsceneSpritesOfThePartyOnly`.
