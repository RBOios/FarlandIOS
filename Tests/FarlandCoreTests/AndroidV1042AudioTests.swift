import XCTest
@testable import FarlandCore

/// Android v1.0.40/v1.0.42 transplant (C group: voice/SFX conversion + original
/// runner stability). The native parts — audio_hle.cpp mmioDescend size clamp,
/// cheats.cpp negative-coordinate shifts, x86_cpu.cpp x87 FIST/FISTP indefinite
/// values — have no unit-test target; they are byte-identical to the Android
/// fix and covered there by host_test (WAV chunk sizes, 24 x87 cases).
/// The interpolation-multiplication overflow (AndroidAudio/AndroidAudioBridge/
/// aaudio_mixer.cpp) has no iOS counterpart to fix: OrigAudio resamples in
/// Float and IosAudio converts through AVAudioConverter, so no 32-bit integer
/// interpolation product exists. What is testable here is the remaster WAV
/// length clamp that replaces Android's WavNormalizer/AndroidAudio chunk walk.
final class AndroidV1042AudioTests: XCTestCase {

    private func u32le(_ data: Data, _ off: Int) -> UInt32 {
        let b = [UInt8](data)
        return UInt32(b[off]) | (UInt32(b[off + 1]) << 8)
            | (UInt32(b[off + 2]) << 16) | (UInt32(b[off + 3]) << 24)
    }

    /// "RIFF" + riffSize + "WAVE" + "data" + dataSize + "abcd" (24 bytes),
    /// the same fixture as Android host_test test_wave_sizes.
    private func wave(riffSize: UInt32, dataSize: UInt32) -> Data {
        var d = Data()
        d.append(contentsOf: [UInt8]("RIFF".utf8))
        d.append(contentsOf: withUnsafeBytes(of: riffSize.littleEndian) { [UInt8]($0) })
        d.append(contentsOf: [UInt8]("WAVE".utf8))
        d.append(contentsOf: [UInt8]("data".utf8))
        d.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { [UInt8]($0) })
        d.append(contentsOf: [UInt8]("abcd".utf8))
        return d
    }

    func testWellFormedWaveNeedsNoCopy() {
        // host_test check(16,4,4), check(16,2,2), check(16,0,0): sizes already
        // fit the file and the parent chunk, so the original path is kept.
        XCTAssertNil(WavChunkSanitizer.sanitizedCopy(wave(riffSize: 16, dataSize: 4)))
        XCTAssertNil(WavChunkSanitizer.sanitizedCopy(wave(riffSize: 16, dataSize: 2)))
        XCTAssertNil(WavChunkSanitizer.sanitizedCopy(wave(riffSize: 16, dataSize: 0)))
    }

    func testOversizedLengthFieldsClampToFile() {
        // The three FT2 voice files: sample bytes sitting in the length fields.
        // host_test check(0x80808080, 0x84828181, 4).
        let fixed = WavChunkSanitizer.sanitizedCopy(wave(riffSize: 0x8080_8080, dataSize: 0x8482_8181))
        XCTAssertNotNil(fixed)
        XCTAssertEqual(fixed?.count, 24)
        XCTAssertEqual(u32le(fixed!, 4), 16)    // RIFF size -> file size - 8
        XCTAssertEqual(u32le(fixed!, 16), 4)    // data size -> bytes remaining
        XCTAssertEqual([UInt8](fixed!.suffix(4)), [UInt8]("abcd".utf8))
    }

    func testDataChunkClampsToParentRiffChunk() {
        // host_test check(15, 0x80808080, 3): the RIFF chunk ends one byte
        // before EOF, so data may only claim 3 of the 4 payload bytes.
        let fixed = WavChunkSanitizer.sanitizedCopy(wave(riffSize: 15, dataSize: 0x8080_8080))
        XCTAssertNotNil(fixed)
        XCTAssertEqual(u32le(fixed!, 4), 15)    // RIFF size itself already fits
        XCTAssertEqual(u32le(fixed!, 16), 3)
        // host_test check(12, 0x7fffffff, 0): RIFF chunk ends at the data payload.
        let empty = WavChunkSanitizer.sanitizedCopy(wave(riffSize: 12, dataSize: 0x7fff_ffff))
        XCTAssertNotNil(empty)
        XCTAssertEqual(u32le(empty!, 16), 0)
    }

    func testFmtChunkWalkedBeforeOversizedData() {
        // RIFF(huge) WAVE fmt(16) <16 bytes> data(huge) <6 bytes>
        var d = Data()
        d.append(contentsOf: [UInt8]("RIFF".utf8))
        d.append(contentsOf: withUnsafeBytes(of: UInt32(0xFFFF_FFFF).littleEndian) { [UInt8]($0) })
        d.append(contentsOf: [UInt8]("WAVE".utf8))
        d.append(contentsOf: [UInt8]("fmt ".utf8))
        d.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { [UInt8]($0) })
        d.append(Data(repeating: 0, count: 16))
        d.append(contentsOf: [UInt8]("data".utf8))
        d.append(contentsOf: withUnsafeBytes(of: UInt32(0x8080_8080).littleEndian) { [UInt8]($0) })
        d.append(Data(repeating: 0x55, count: 6))
        let fixed = WavChunkSanitizer.sanitizedCopy(d)
        XCTAssertNotNil(fixed)
        XCTAssertEqual(u32le(fixed!, 4), UInt32(d.count - 8))
        XCTAssertEqual(u32le(fixed!, 16), 16)                 // fmt size untouched
        XCTAssertEqual(u32le(fixed!, 36 + 4), 6)              // data size clamped
    }

    func testOddSizedChunkPaddingIsSkipped() {
        // RIFF(36) WAVE JUNK(3) <3 bytes + pad> data(huge) <4 bytes>
        var d = Data()
        d.append(contentsOf: [UInt8]("RIFF".utf8))
        d.append(contentsOf: withUnsafeBytes(of: UInt32(36).littleEndian) { [UInt8]($0) })
        d.append(contentsOf: [UInt8]("WAVE".utf8))
        d.append(contentsOf: [UInt8]("JUNK".utf8))
        d.append(contentsOf: withUnsafeBytes(of: UInt32(3).littleEndian) { [UInt8]($0) })
        d.append(Data(repeating: 0, count: 4))                // 3 payload + 1 pad
        d.append(contentsOf: [UInt8]("data".utf8))
        d.append(contentsOf: withUnsafeBytes(of: UInt32(0x8080_8080).littleEndian) { [UInt8]($0) })
        d.append(contentsOf: [UInt8]("abcd".utf8))
        XCTAssertEqual(d.count, 36)
        let fixed = WavChunkSanitizer.sanitizedCopy(d)
        XCTAssertNotNil(fixed)
        XCTAssertEqual(u32le(fixed!, 4), 28)                  // RIFF size -> file - 8
        XCTAssertEqual(u32le(fixed!, 16), 3)                  // JUNK size untouched
        XCTAssertEqual(u32le(fixed!, 24 + 4), 4)              // data size clamped
    }

    func testNonWaveInputIsLeftAlone() {
        XCTAssertNil(WavChunkSanitizer.sanitizedCopy(Data()))
        XCTAssertNil(WavChunkSanitizer.sanitizedCopy(Data([0xFF, 0xFB, 0x90, 0x00])))  // mp3 frame sync
        var riffNotWave = wave(riffSize: 0x8080_8080, dataSize: 0x8080_8080)
        riffNotWave.replaceSubrange(8..<12, with: [UInt8]("AVI ".utf8))
        XCTAssertNil(WavChunkSanitizer.sanitizedCopy(riffNotWave))
        XCTAssertNil(WavChunkSanitizer.sanitizedCopy(wave(riffSize: 16, dataSize: 4).prefix(11)))
    }
}
