// iOS implementation of AudioBridge (Java: AndroidAudio).
//
// BGM  : candidates are tried in the same order as AndroidAudio (midi first only when `loop` – Java's flag `z` – is true;
//        then bgm/trackNN.mp3, music/trackNN.ogg, midi/bgmNN.mid). AVAudioPlayer plays mp3; AVMIDIPlayer plays .mid;
//        .ogg (Farland Tactics 2) is played by SFBAudioEngine through OggBgmPlayer, because AVFoundation cannot decode Ogg Vorbis.
//        If an .ogg cannot be started the loop falls through to the next candidate, as before.
//        BGM volume (engine fades) reaches mp3 and ogg; interruptions / route changes / returning to the app restart the SFX
//        engine and resume the BGM (recoverPlayback).
// SFX  : short clips are decoded once to a common 44.1 kHz stereo PCM buffer and played on a pool of 12 AVAudioPlayerNodes
//        (Java: SoundPool, 12 streams, preload cap 72/80 entries). Voice clips (name contains "stage"/"voice") and big files
//        (> 360000 bytes) use ONE shared AVAudioPlayer like Java's single voice MediaPlayer: a new clip cuts the previous one,
//        and stopLoopSfx / stopAll stop it.
// All work happens on one serial queue, like AndroidAudio's single-thread executor.

import AVFoundation
import UIKit
import FarlandCore

final class IosAudio: AudioBridge {
    private let queue = DispatchQueue(label: "ft.audio")

    // BGM
    private var bgmPlayer: AVAudioPlayer?
    private var midiPlayer: AVMIDIPlayer?
    private var oggPlayer: OggBgmPlayer?   // created on first use (FT1 has no ogg), only touched on `queue`
    private var bgmGeneration = 0
    private var activeBgmId = -1
    private var bgmVolume: Float = 0.85
    /// Settings mix levels 0...1 (BGM / sound effects / dialogue voices), see `setMixLevels`.
    private var bgmGain: Float = 1
    private var sfxGain: Float = 1
    private var voiceGain: Float = 1

    // SFX
    private let engine = AVAudioEngine()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    private var nodes: [AVAudioPlayerNode] = []
    private var loopNode: AVAudioPlayerNode
    /// Dedicated node for restartable one-shots (the EXP gauge's METER.WAV): replaying rewinds it instead of layering.
    private let restartNode = AVAudioPlayerNode()
    private var restartGain: Float = 1
    private var nextNode = 0
    private var buffers: [String: AVAudioPCMBuffer] = [:]
    private var missing = Set<String>()
    /// Java `voicePlayer`: ONE MediaPlayer for dialogue voices and big one-shots. A new clip cuts the previous one off
    /// (otherwise tapping through a conversation layers the characters' voices on top of each other).
    private var voicePlayer: AVAudioPlayer?
    /// The shared one-shot player carries dialogue voices AND big sound effects; which gain applies depends on the clip.
    private var voicePlayerIsVoice = true
    private var sessionReady = false

    init() {
        loopNode = AVAudioPlayerNode()
        engine.attach(loopNode)
        engine.connect(loopNode, to: engine.mainMixerNode, format: format)
        engine.attach(restartNode)
        engine.connect(restartNode, to: engine.mainMixerNode, format: format)
        for _ in 0..<12 {
            let n = AVAudioPlayerNode()
            engine.attach(n)
            engine.connect(n, to: engine.mainMixerNode, format: format)
            nodes.append(n)
        }
        installObservers()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: interruptions / route changes / app lifecycle

    /// Phone call, Siri, alarm, headphone unplug, returning from the background: iOS stops the AVAudioEngine and the
    /// AVAudioPlayers. Android never had to care, so this has no Java counterpart.
    private func installObservers() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            self?.queue.async { self?.recoverPlayback() }
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.queue.async { self?.recoverPlayback() }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.recoverPlayback() }
        }
    }

    /// Re-activates the session, restarts the SFX engine and resumes whatever BGM player stopped underneath us.
    private func recoverPlayback() {
        guard sessionReady else { return }               // nothing has played yet
        try? AVAudioSession.sharedInstance().setActive(true)
        if !engine.isRunning {
            engine.prepare()
            try? engine.start()
        }
        if activeBgmId < 0 { return }
        if let p = bgmPlayer, !p.isPlaying { p.play() }
        if let m = midiPlayer, !m.isPlaying { playMidiLooping(m, bgmGeneration) }
        oggPlayer?.resumeIfStopped()
    }

    private func prepareSession() {
        if sessionReady { return }
        sessionReady = true
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
    }

    private func startEngineIfNeeded() {
        prepareSession()
        if engine.isRunning { return }
        engine.prepare()
        try? engine.start()
    }

    // MARK: BGM

    func playBgm(_ vfs: GameVfs, _ track: Int, _ loop: Bool) {
        if track < 0 { return }
        if track == activeBgmId && isBgmPlaying() { return }
        bgmGeneration += 1
        let generation = bgmGeneration
        activeBgmId = track
        queue.async { [weak self] in self?.startBgm(vfs, track, loop, generation) }
    }

    private func isBgmPlaying() -> Bool {
        // Called from the main thread only; the players are owned by `queue`.
        queue.sync { (bgmPlayer?.isPlaying ?? false) || (midiPlayer?.isPlaying ?? false) || (oggPlayer?.isActive ?? false) }
    }

    private func startBgm(_ vfs: GameVfs, _ track: Int, _ preferMidi: Bool, _ generation: Int) {
        if generation != bgmGeneration { return }
        stopBgmInternal()
        let n = track + 2
        let mp3 = String(format: "bgm/track%02ld.mp3", n)
        let ogg = String(format: "music/track%02ld.ogg", n)
        let mid = String(format: "midi/bgm%02ld.mid", track)
        var order: [String] = []
        if preferMidi && vfs.exists(mid) { order.append(mid) }
        if vfs.exists(mp3) { order.append(mp3) }
        if vfs.exists(ogg) { order.append(ogg) }
        if !preferMidi && vfs.exists(mid) { order.append(mid) }
        prepareSession()
        for path in order {
            if generation != bgmGeneration { return }
            guard let url = vfs.fileForStreaming(path) else { continue }
            if path.hasSuffix(".mid") {
                if startMidi(url, generation) { return }
            } else if path.hasSuffix(".mp3") {
                if startAudioPlayer(url, generation) { return }
            } else if path.hasSuffix(".ogg") {
                if startOgg(url, generation) { return }
            }
        }
    }

    private func startAudioPlayer(_ url: URL, _ generation: Int) -> Bool {
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return false }
        player.numberOfLoops = -1
        player.volume = bgmVolume * bgmGain
        player.prepareToPlay()
        if generation != bgmGeneration { return true }
        player.play()
        bgmPlayer = player
        return true
    }

    private func startOgg(_ url: URL, _ generation: Int) -> Bool {
        if generation != bgmGeneration { return true }   // superseded while we were decoding: stop trying other candidates
        if oggPlayer == nil { oggPlayer = OggBgmPlayer(queue: queue) }
        oggPlayer!.setVolume(bgmVolume * bgmGain)
        return oggPlayer!.start(url)
    }

    private func startMidi(_ url: URL, _ generation: Int) -> Bool {
        // soundBankURL nil = system default bank. If the device refuses (init throws) we fall through to the next candidate.
        guard let player = try? AVMIDIPlayer(contentsOf: url, soundBankURL: nil) else { return false }
        player.prepareToPlay()
        if generation != bgmGeneration { return true }
        midiPlayer = player
        playMidiLooping(player, generation)
        return true
    }

    private func playMidiLooping(_ player: AVMIDIPlayer, _ generation: Int) {
        player.currentPosition = 0
        player.play { [weak self] in
            guard let self = self else { return }
            self.queue.async {
                if generation == self.bgmGeneration, self.midiPlayer === player { self.playMidiLooping(player, generation) }
            }
        }
    }

    func stopBgm() {
        bgmGeneration += 1
        activeBgmId = -1
        queue.async { [weak self] in self?.stopBgmInternal() }
    }

    private func stopBgmInternal() {
        bgmPlayer?.stop()
        bgmPlayer = nil
        let m = midiPlayer
        midiPlayer = nil
        m?.stop()
        oggPlayer?.stop()
    }

    /// Engine BGM fades call this: mp3 (AVAudioPlayer) and ogg (SFBAudioEngine mixer) follow; MIDI has no volume control.
    func setBgmVolume(_ volume: Float) {
        bgmVolume = max(0, min(1, volume))
        queue.async { [weak self] in self?.applyBgmVolume() }
    }

    private func applyBgmVolume() {
        let v = bgmVolume * bgmGain
        bgmPlayer?.volume = v
        oggPlayer?.setVolume(v)
    }

    /// Settings: BGM / SFX / voice mix levels (0...1). Applies to what is playing right now and to everything started later.
    /// MIDI (AVMIDIPlayer) has no volume control, so the BGM level does not reach .mid tracks.
    func setMixLevels(bgm: Float, sfx: Float, voice: Float) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.bgmGain = max(0, min(1, bgm))
            self.sfxGain = max(0, min(1, sfx))
            self.voiceGain = max(0, min(1, voice))
            self.applyBgmVolume()
            self.loopNode.volume = 0.9 * self.sfxGain
            self.restartNode.volume = self.sfxGain * self.restartGain
            for n in self.nodes { n.volume = self.sfxGain }
            self.voicePlayer?.volume = self.voicePlayerIsVoice ? self.voiceGain : self.sfxGain
        }
    }

    // MARK: SFX

    func preloadSfx(_ vfs: GameVfs, _ name: String) {
        queue.async { [weak self] in
            guard let self = self else { return }
            _ = self.buffer(vfs, name)
        }
    }

    func playSfx(_ vfs: GameVfs, _ name: String, _ loop: Bool) {
        queue.async { [weak self] in self?.playSfxInternal(vfs, name, loop) }
    }

    /// FT.EXE 0x431840 (GetStatus -> SetCurrentPosition(0) -> Play on one DirectSound buffer): playing again cuts the
    /// previous play and starts over, at `gain01` of the SFX volume.
    func playSfxRestart(_ vfs: GameVfs, _ name: String, _ gain01: Float) {
        queue.async { [weak self] in
            guard let self = self, self.sfxGain > 0.001, let buf = self.buffer(vfs, name) else { return }
            self.startEngineIfNeeded()
            self.restartGain = max(0, min(1, gain01))
            self.restartNode.stop()
            self.restartNode.volume = self.sfxGain * self.restartGain
            self.restartNode.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
            self.restartNode.play()
        }
    }

    /// Dialogue voices: anything in a sub-folder of WAVE (stageNN/..., open/..., ending/..., final/...) or named "stage"/"voice".
    /// Sound effects sit directly in WAVE. All voices share the one voice player, so the next line (or a tap) always cuts the last.
    private func isVoiceName(_ name: String) -> Bool {
        let l = name.lowercased().replacingOccurrences(of: "\\", with: "/")
        if l.contains("stage") || l.contains("voice") { return true }
        let parts = l.split(separator: "/")
        return parts.count >= 3 && parts[0] == "wave"
    }

    private func playSfxInternal(_ vfs: GameVfs, _ name: String, _ loop: Bool) {
        if !loop && isVoiceName(name) {
            playOneShot(vfs, name, isVoice: true)
            return
        }
        if let url = vfs.fileForStreaming(name),
           let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue,
           size > 360_000, !loop {
            playOneShot(vfs, name, isVoice: false)
            return
        }
        guard let buf = buffer(vfs, name) else { return }
        startEngineIfNeeded()
        if loop {
            loopNode.stop()
            loopNode.volume = 0.9 * sfxGain
            loopNode.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
            loopNode.play()
            return
        }
        let node = nodes[nextNode]
        nextNode = (nextNode + 1) % nodes.count
        node.stop()
        node.volume = sfxGain
        node.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
        node.play()
    }

    private func playOneShot(_ vfs: GameVfs, _ name: String, isVoice: Bool) {
        guard let url = vfs.fileForStreaming(name) else { return }
        prepareSession()
        // Java playVoiceMediaPlayer: the previous voice is stopped BEFORE the new one is created, so a clip that fails to open
        // still silences the old line.
        stopVoicePlayer()
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.volume = isVoice ? voiceGain : sfxGain
        player.prepareToPlay()
        player.play()
        voicePlayerIsVoice = isVoice
        voicePlayer = player
    }

    private func stopVoicePlayer() {
        voicePlayer?.stop()
        voicePlayer = nil
    }

    /// AudioBridge.stopVoice: the player advanced the dialogue — cut the voice immediately (BGM and loop SFX untouched).
    func stopVoice() {
        queue.async { [weak self] in self?.stopVoicePlayer() }
    }

    private func cacheKey(_ vfs: GameVfs, _ name: String) -> String {
        vfs.version.rawValue + "/" + GameVfs.normalize(name)
    }

    private func buffer(_ vfs: GameVfs, _ name: String) -> AVAudioPCMBuffer? {
        let key = cacheKey(vfs, name)
        if let b = buffers[key] { return b }
        if missing.contains(key) { return nil }
        guard let url = vfs.fileForStreaming(name), let b = decode(url) else {
            missing.insert(key)
            return nil
        }
        if buffers.count > 80 { buffers.removeAll() }
        buffers[key] = b
        return b
    }

    /// Any WAV AVAudioFile understands -> 44.1 kHz stereo float PCM (Java: WavNormalizer targets 44.1 kHz PCM16).
    private func decode(_ url: URL) -> AVAudioPCMBuffer? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let src = file.processingFormat
        guard let input = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
        do { try file.read(into: input) } catch { return nil }
        if src.sampleRate == format.sampleRate && src.channelCount == format.channelCount
            && src.commonFormat == format.commonFormat && !src.isInterleaved { return input }
        guard let converter = AVAudioConverter(from: src, to: format) else { return nil }
        let ratio = format.sampleRate / src.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .endOfStream
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }

    /// Java `stopLoopSfx`: stops the looping SFX AND the current voice line (EventVm opcode 0x10 with an empty name).
    func stopLoopSfx() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.loopNode.stop()
            self.stopVoicePlayer()
        }
    }

    func stopAll() {
        stopBgm()
        queue.async { [weak self] in
            guard let self = self else { return }
            self.loopNode.stop()
            self.restartNode.stop()
            for n in self.nodes { n.stop() }
            self.stopVoicePlayer()
        }
    }
}
