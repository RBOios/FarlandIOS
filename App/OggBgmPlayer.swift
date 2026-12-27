// Ogg Vorbis BGM for iOS. AVFoundation cannot decode .ogg, so Farland Tactics 2's `music/trackNN.ogg` tracks are played with
// SFBAudioEngine's `AudioPlayer` (package pinned in project.yml). Only .ogg goes through here; mp3 / mid keep using
// AVAudioPlayer / AVMIDIPlayer in IosAudio.
//
// * Looping: SFBAudioEngine reports `audioPlayerEndOfAudio(_:)` when a track has finished rendering; a looping track starts
//   the same file again (Java's MediaPlayer `setLooping`), a non-looping original track (Android v1.0.50) just ends and
//   clears `url` so resumeIfStopped cannot restart it. The restart is hopped onto IosAudio's serial queue so it never runs
//   inside the player's own callback (the library documents re-entrancy limits for some callbacks).
// * Volume: `AudioPlayer.setVolume` is macOS-only (kHALOutputParam_Volume), so the BGM fades drive the player's
//   `mainMixerNode.outputVolume` instead (iOS-safe, same effect for a single music stream).
// * Interruptions (phone call, Siri): SFBAudioEngine pauses and resumes by itself as long as the AVAudioSession is active
//   (IosAudio activates it); `resumeIfStopped()` only covers the case where the track ended while we were suspended.
// * Threading: every method except the delegate callback must be called on IosAudio's `queue`.

import Foundation
import SFBAudioEngine

final class OggBgmPlayer: NSObject, AudioPlayer.Delegate {
    private let player = AudioPlayer()
    private let queue: DispatchQueue
    /// The track that is playing right now; nil when stopped or a non-looping track ended.
    /// Only touched on `queue`.
    private var url: URL?
    /// Whether `url` restarts at its end (false = original non-looping track, plays once).
    private var loop = true

    init(queue: DispatchQueue) {
        self.queue = queue
        super.init()
        player.delegate = self
    }

    /// True while an ogg track is (supposed to be) playing.
    var isActive: Bool { url != nil }

    /// Starts `url` from the beginning. Returns false when the file cannot be decoded (the caller falls through to the next candidate).
    @discardableResult
    func start(_ url: URL, loop: Bool = true) -> Bool {
        self.url = url
        self.loop = loop
        do {
            try player.play(url)
            return true
        } catch {
            self.url = nil
            return false
        }
    }

    func setVolume(_ volume: Float) {
        player.mainMixerNode.outputVolume = max(0, min(1, volume))
    }

    /// Called when the app becomes active again: restart the loop if it silently stopped (e.g. session reset).
    func resumeIfStopped() {
        guard let url = url, player.isStopped else { return }
        do { try player.play(url) } catch { self.url = nil }
    }

    func stop() {
        guard url != nil else { return }
        url = nil
        player.stop()
    }

    // MARK: AudioPlayer.Delegate

    func audioPlayerEndOfAudio(_ audioPlayer: AudioPlayer) {
        queue.async { [weak self] in
            guard let self = self, let url = self.url else { return }
            guard self.loop else {
                self.url = nil   // non-looping track finished: stay finished
                return
            }
            do { try self.player.play(url) } catch { self.url = nil }
        }
    }
}

/// Header-only check used by the on-device diagnostics: can SFBAudioEngine open this file?
enum OggProbe {
    /// Returns a short description (sample rate) or nil when the file cannot be opened.
    static func describe(_ url: URL) -> String? {
        guard let file = try? AudioFile(readingPropertiesAndMetadataFrom: url) else { return nil }
        let rate = String(describing: file.properties.sampleRate)
            .replacingOccurrences(of: "Optional(", with: "")
            .replacingOccurrences(of: ")", with: "")
        return rate + " Hz"
    }
}
