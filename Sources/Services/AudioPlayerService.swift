import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
public final class AudioPlayerService {
    public var currentTrackID: UUID? = nil
    public var isPlaying: Bool = false
    public var currentTime: TimeInterval = 0
    public var duration: TimeInterval = 0
    public var volume: Float = 0.85 {
        didSet {
            player?.volume = volume
        }
    }

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    public init() {}

    public func togglePlay(track: AudioTrack) {
        if currentTrackID == track.id {
            if isPlaying {
                pause()
            } else {
                resume()
            }
        } else {
            play(track: track)
        }
    }

    public func play(track: AudioTrack) {
        stop()
        let item = AVPlayerItem(url: track.url)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.volume = volume
        self.player = newPlayer
        self.currentTrackID = track.id
        self.duration = track.properties.duration
        self.currentTime = 0

        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let secs = CMTimeGetSeconds(time)
                if secs.isFinite { self.currentTime = secs }
                if let dur = self.player?.currentItem?.duration {
                    let d = CMTimeGetSeconds(dur)
                    if d.isFinite && d > 0 { self.duration = d }
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isPlaying = false
                self?.currentTime = 0
                self?.player?.seek(to: .zero)
            }
        }

        newPlayer.play()
        isPlaying = true
    }

    public func pause() {
        player?.pause()
        isPlaying = false
    }

    public func resume() {
        player?.play()
        isPlaying = true
    }

    public func seek(to seconds: TimeInterval) {
        let clamped = max(0, min(seconds, duration))
        currentTime = clamped
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        player?.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    public func stop() {
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player?.pause()
        player = nil
        isPlaying = false
        currentTrackID = nil
        currentTime = 0
        duration = 0
    }
}
