# Farland Tactics 1/2 — iOS port notes

Source of truth: the decompiled `com.ftport` Java (jadx output). Each Swift file mirrors one Java class.

| Step | Java | Swift (`Sources/FarlandCore/…`) | Status |
|---|---|---|---|
| 1 | `vfs/SzddDecompressor` (decompress, isSzdd) | `VFS/SzddDecompressor.swift` | done |
| 1 | `vfs/SzddDecompressor` (u8/u16/s16/s32) | `VFS/Bytes.swift` | done |
| 1 | `vfs/SzddDecompressor` (cp949/shiftJis/decode*Z) | `VFS/TextCodec.swift` | done |
| 1 | `java.util.zip.ZipFile` | `VFS/ZipArchive.swift` | done (new, no Java counterpart) |
| 1 | `vfs/GameVfs` | `VFS/GameVfs.swift` | done |
| 2 | `data/BmpImage` | `Data/BmpImage.swift` | written, not compiled |
| 2 | `data/EventScript` | `Data/EventScript.swift` | written, not compiled |
| 2 | `data/GameData` (+ string tables) | `Data/GameData.swift`, `Data/GameDataStrings.swift` (generated from the Java source) | written, not compiled |
| 2 | `data/Unit` | `Data/Unit.swift` | written, not compiled |
| 2 | `data/Fm2Map` | `Data/Fm2Map.swift` | written, not compiled |
| 2 | `data/ApdSprite` | `Data/ApdSprite.swift` | written, not compiled |
| 2 | `data/SaveData` (+ java.io Data streams) | `Data/SaveData.swift` | written, not compiled |
| 3 | `render/SoftwareRenderer, UiCanvas` + iOS canvas | `Render/…` | |
| 4a | `engine/CombatRandom, CheatState, GameConfig, PlatformBridge`, `input/InputAction`, `audio/AudioBridge` | `Engine/…` | written, not compiled |
| 4a | `engine/Pathfinder` | `Engine/Pathfinder.swift` | written, not compiled |
| 4b | `engine/CombatEngine`, `engine/EnemyAI` | `Engine/…` | written, not compiled |
| 4b | `engine/SpellEffectSequence` | `Engine/SpellEffectSequence.swift` | written, not compiled |
| 4c | `engine/EventVm, GameEngine` | `Engine/…` | after 4b |
| 5 | `ui/CustomUi`, input, audio, pickers | | |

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
