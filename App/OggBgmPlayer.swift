// Ogg Vorbis BGM for iOS. AVFoundation cannot decode .ogg, so Farland Tactics 2's `music/trackNN.ogg` tracks are played with
// SFBAudioEngine's `AudioPlayer` (package pinned in project.yml). Only .ogg goes through here; mp3 / mid keep using
// AVAudioPlayer / AVMIDIPlayer in IosAudio.
//
// * Looping: SFBAudioEngine reports `audioPlayerEndOfAudio(_:)` when a track has finished rendering; we start the same file again
//   (Java's MediaPlayer used `setLooping(true)`). The restart is hopped onto IosAudio's serial queue so it never runs inside the
//   player's own callback (the library documents re-entrancy limits for some callbacks).
// * Not supported here: BGM volume. `IosAudio.setBgmVolume` (used by the engine's BGM fades) only affects mp3 tracks; an ogg track
//   plays at the player's default volume.
// * Threading: every method except the delegate callback must be called on IosAudio's `queue`.

import Foundation
import SFBAudioEngine

final class OggBgmPlayer: NSObject, AudioPlayer.Delegate {
    private let player = AudioPlayer()
    private let queue: DispatchQueue
    /// The track that is looping right now; nil when stopped. Only touched on `queue`.
    private var url: URL?

    init(queue: DispatchQueue) {
        self.queue = queue
        super.init()
        player.delegate = self
    }

    /// True while an ogg track is (supposed to be) looping.
    var isActive: Bool { url != nil }

    /// Starts `url` from the beginning. Returns false when the file cannot be decoded (the caller falls through to the next candidate).
    @discardableResult
    func start(_ url: URL) -> Bool {
        self.url = url
        do {
            try player.play(url)
            return true
        } catch {
            self.url = nil
            return false
        }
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
