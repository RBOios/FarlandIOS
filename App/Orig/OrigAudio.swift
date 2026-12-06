// Audio for the original-binary player (Java: AndroidAudioBridge).
//
//  * PCM  : the guest's DirectSound buffers arrive as raw 8/16-bit PCM. Like the Java mixer they are resampled to 44.1 kHz stereo
//           and played on a pool of voice slots (here AVAudioPlayerNodes). The same sound id replaces its own slot, otherwise a free
//           slot, otherwise the oldest one.
//  * BGM  : the original game plays BGM/TrackNN.mp3 (AVAudioPlayer). Names are looked up case-insensitively below the game root.
// All AVFoundation work runs on one serial queue (Java: single-thread executor).

import AVFoundation
import Foundation

final class OrigAudio {
    private let queue = DispatchQueue(label: "ft.orig.audio")
    private let engine = AVAudioEngine()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    private static let voiceCount = 16

    private struct Slot {
        let node: AVAudioPlayerNode
        var soundId = -1
        var isVoice = false
        var seq = 0
        var active = false
    }
    private var slots: [Slot] = []
    private var nextSeq = 1
    private var engineStarted = false

    private var bgmEnabled = true
    private var sfxEnabled = true
    private var bgmVolumePct = 80
    private var player: AVAudioPlayer?
    private var currentBgmRel: String?
    private var currentBgmLoop = true
    private var gameRoot: URL?

    init() {
        for _ in 0..<OrigAudio.voiceCount {
            let n = AVAudioPlayerNode()
            engine.attach(n)
            engine.connect(n, to: engine.mainMixerNode, format: format)
            slots.append(Slot(node: n))
        }
    }

    func configure(gameRoot: URL, bgm: Bool, sfx: Bool, bgmVolume: Int) {
        queue.async {
            self.gameRoot = gameRoot
            self.bgmEnabled = bgm
            self.sfxEnabled = sfx
            self.bgmVolumePct = max(0, min(100, bgmVolume))
            self.startEngineIfNeeded()
        }
    }

    func setEnabled(bgm: Bool, sfx: Bool) {
        queue.async {
            self.bgmEnabled = bgm
            self.sfxEnabled = sfx
            if !bgm { self.stopBgmInternal() }
            else if self.player == nil, let rel = self.currentBgmRel { self.playBgmInternal(rel, self.currentBgmLoop) }
            if !sfx { self.stopAllPcmInternal() }
        }
    }

    func setBgmVolume(_ pct: Int) {
        queue.async {
            self.bgmVolumePct = max(0, min(100, pct))
            self.player?.volume = Float(self.bgmVolumePct) / 100
        }
    }

    func pause() {
        queue.async {
            self.player?.pause()
            if self.engineStarted { self.engine.pause(); self.engineStarted = false }
        }
    }

    func resume() {
        queue.async {
            self.startEngineIfNeeded()
            if self.bgmEnabled { self.player?.play() }
        }
    }

    func shutdown() {
        queue.sync {
            self.stopBgmInternal()
            self.currentBgmRel = nil
            self.stopAllPcmInternal()
            if self.engineStarted { self.engine.stop(); self.engineStarted = false }
        }
    }

    // MARK: BGM

    func playBgm(_ rel: String, loop: Bool) {
        queue.async {
            self.currentBgmRel = rel
            self.currentBgmLoop = loop
            if self.bgmEnabled { self.playBgmInternal(rel, loop) }
        }
    }

    func stopBgm() {
        queue.async {
            self.currentBgmRel = nil
            self.stopBgmInternal()
        }
    }

    private func stopBgmInternal() {
        player?.stop()
        player = nil
    }

    private func playBgmInternal(_ rel: String, _ loop: Bool) {
        stopBgmInternal()
        guard let root = gameRoot, let url = OrigDataPrep.resolveCaseInsensitive(root, rel) else { return }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.numberOfLoops = loop ? -1 : 0
            p.volume = Float(bgmVolumePct) / 100
            p.prepareToPlay()
            p.play()
            player = p
        } catch {
            NSLog("[FTOrig] BGM failed: %@ (%@)", rel, "\(error)")
        }
    }

    // MARK: PCM

    func playPcm(id: Int, data: Data, rate: Int, channels: Int, bits: Int, loop: Bool, volume: Int) {
        queue.async {
            guard self.sfxEnabled, !data.isEmpty else { return }
            self.startEngineIfNeeded()
            guard let buffer = OrigAudio.makeBuffer(self.format, data, rate, channels, bits) else { return }
            // Bit 16 (0x10000) marks dialogue voice clips (Android 1.0.4): only one voice may play at a time.
            let isVoice = (volume & 0x10000) != 0
            let volume = volume & 0xFFFF
            if isVoice {
                for i in 0..<self.slots.count where self.slots[i].active && self.slots[i].isVoice && self.slots[i].soundId != id {
                    self.slots[i].node.stop()
                    self.slots[i].active = false
                }
            }
            var target = -1
            var oldest = 0
            for i in 0..<self.slots.count {
                let s = self.slots[i]
                if s.active && s.soundId == id { target = i; break }
                if !s.active && target < 0 { target = i }
                if s.seq < self.slots[oldest].seq { oldest = i }
            }
            if target < 0 { target = oldest }
            let node = self.slots[target].node
            node.stop()
            node.volume = Float(max(0, min(100, volume))) / 100
            self.slots[target].soundId = id
            self.slots[target].isVoice = isVoice
            self.slots[target].seq = self.nextSeq
            self.slots[target].active = true
            self.nextSeq += 1
            let slotIndex = target
            let seq = self.slots[target].seq
            if loop {
                node.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            } else {
                node.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    self?.queue.async {
                        guard let self = self, slotIndex < self.slots.count, self.slots[slotIndex].seq == seq else { return }
                        self.slots[slotIndex].active = false
                    }
                }
            }
            if self.engineStarted { node.play() }
        }
    }

    func stopPcm(id: Int) {
        queue.async {
            for i in 0..<self.slots.count where self.slots[i].active && self.slots[i].soundId == id {
                self.slots[i].node.stop()
                self.slots[i].active = false
            }
        }
    }

    private func stopAllPcmInternal() {
        for i in 0..<slots.count {
            slots[i].node.stop()
            slots[i].active = false
        }
    }

    private func startEngineIfNeeded() {
        if engineStarted { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        do {
            try engine.start()
            engineStarted = true
        } catch {
            NSLog("[FTOrig] audio engine failed: %@", "\(error)")
        }
    }

    /// Linear-interpolating resampler to 44.1 kHz stereo float (Java `resampleToStereo44k`).
    private static func makeBuffer(_ format: AVAudioFormat, _ raw: Data, _ srcRate: Int, _ channels: Int, _ bits: Int) -> AVAudioPCMBuffer? {
        let ch = channels >= 2 ? 2 : 1
        let bytesPer = bits == 8 ? 1 : 2
        let frameBytes = bytesPer * ch
        let srcFrames = raw.count / frameBytes
        guard srcFrames > 0 else { return nil }
        let sr = max(4000, min(96000, srcRate))
        let dstFrames = max(1, Int((Double(srcFrames) * 44100.0 / Double(sr)).rounded()))
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(dstFrames)),
              let left = buf.floatChannelData?[0], let right = buf.floatChannelData?[1] else { return nil }
        buf.frameLength = AVAudioFrameCount(dstFrames)
        let step = Double(srcFrames) / Double(dstFrames)

        raw.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            let bytes = p.bindMemory(to: UInt8.self)
            func sample(_ frame: Int, _ c: Int) -> Float {
                let off = (frame * ch + c) * bytesPer
                if bits == 8 { return Float(Int(bytes[off]) - 128) / 128 }
                let v = Int16(bitPattern: UInt16(bytes[off]) | (UInt16(bytes[off + 1]) << 8))
                return Float(v) / 32768
            }
            for i in 0..<dstFrames {
                let pos = Double(i) * step
                var i0 = Int(pos)
                if i0 >= srcFrames { i0 = srcFrames - 1 }
                let i1 = i0 + 1 < srcFrames ? i0 + 1 : i0
                let f = Float(pos - Double(i0))
                let l0 = sample(i0, 0), l1 = sample(i1, 0)
                let l = l0 + (l1 - l0) * f
                left[i] = l
                if ch == 2 {
                    let r0 = sample(i0, 1), r1 = sample(i1, 1)
                    right[i] = r0 + (r1 - r0) * f
                } else {
                    right[i] = l
                }
            }
        }
        return buf
    }
}
