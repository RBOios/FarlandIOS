# Farland Tactics 1/2 — iOS port notes

Source of truth: the decompiled `com.ftport` Java (jadx output). Each Swift file mirrors one Java class.

| Step | Java | Swift (`Sources/FarlandCore/…`) | Status |
|---|---|---|---|
| 1 | `vfs/SzddDecompressor` (decompress, isSzdd) | `VFS/SzddDecompressor.swift` | done |
| 1 | `vfs/SzddDecompressor` (u8/u16/s16/s32) | `VFS/Bytes.swift` | done |
| 1 | `vfs/SzddDecompressor` (cp949/shiftJis/decode*Z) | `VFS/TextCodec.swift` | done |
| 1 | `java.util.zip.ZipFile` | `VFS/ZipArchive.swift` | done (new, no Java counterpart) |
| 1 | `vfs/GameVfs` | `VFS/GameVfs.swift` | done |
| 2 | `data/BmpImage, ApdSprite, Fm2Map, Unit, GameData, SaveData, EventScript` | `Data/…` | next |
| 3 | `render/SoftwareRenderer, UiCanvas` + iOS canvas | `Render/…` | |
| 4 | `engine/*` | `Engine/…` | |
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
