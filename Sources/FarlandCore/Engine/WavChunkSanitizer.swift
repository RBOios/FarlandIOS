import Foundation

/// Android v1.0.42 WAV length-field clamp, for the remaster path.
///
/// Three original FT2 voice files (stage02/buki/10.wav, stage04/buki/10.wav,
/// stage10/outdoor/kill2/21.wav) carry sample bytes in their RIFF/data length
/// fields, so the declared sizes run far past the actual file. Android's
/// WavNormalizer/AndroidAudio clamp every chunk size to the bytes that remain
/// (compared as `chunkSize > raw.length - payload` so the addition itself
/// cannot overflow) and the clips play. iOS has no manual RIFF parser: it
/// hands the file to AVAudioFile/AVAudioPlayer, which may reject or truncate
/// such a file. `sanitizedCopy` therefore returns a copy with the same clamps
/// applied — RIFF size against the file, each sub-chunk against both the file
/// and the enclosing RIFF chunk — for the audio bridge to retry with. It
/// returns nil when the input is not RIFF/WAVE or nothing needed clamping, so
/// well-formed files keep their original path untouched.
public enum WavChunkSanitizer {
    public static func sanitizedCopy(_ raw: Data) -> Data? {
        let bytes = [UInt8](raw)
        guard bytes.count >= 12,
              bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,   // "RIFF"
              bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45   // "WAVE"
        else { return nil }

        func u32le(_ off: Int) -> UInt32 {
            UInt32(bytes[off]) | (UInt32(bytes[off + 1]) << 8)
                | (UInt32(bytes[off + 2]) << 16) | (UInt32(bytes[off + 3]) << 24)
        }

        var out = bytes
        var changed = false
        func clampField(at off: Int, available: Int) {
            let declared = u32le(off)
            let clamped = min(declared, UInt32(max(0, available)))
            if clamped != declared {
                changed = true
                out[off] = UInt8(clamped & 0xFF)
                out[off + 1] = UInt8((clamped >> 8) & 0xFF)
                out[off + 2] = UInt8((clamped >> 16) & 0xFF)
                out[off + 3] = UInt8((clamped >> 24) & 0xFF)
            }
        }

        // RIFF size counts everything after its own 8-byte header.
        clampField(at: 4, available: bytes.count - 8)
        let riffEnd = 8 + Int(u32le(4) > UInt32(bytes.count - 8) ? UInt32(bytes.count - 8) : u32le(4))

        var pos = 12
        while pos + 8 <= bytes.count {
            let payload = pos + 8
            // Never beyond the actual file or the enclosing RIFF chunk
            // (native audio_hle.cpp mmioDescend applies the same bound).
            let available = min(bytes.count, riffEnd) - payload
            clampField(at: pos + 4, available: available)
            let size = Int(min(u32le(pos + 4), UInt32(max(0, available))))
            if size < Int(u32le(pos + 4)) { break }   // clamped chunk runs to the end
            pos = payload + size + (size & 1)         // chunks are word-aligned
        }
        return changed ? Data(out) : nil
    }
}
