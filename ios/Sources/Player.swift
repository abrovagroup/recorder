import AVFoundation
import Foundation
import Observation

/// Přehrávání uložených nahrávek, vždy jen jedna naráz.
@MainActor
@Observable
final class Player {
    private(set) var currentID: UUID?
    private(set) var isPlaying = false
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    /// Rychlost přehrávání, pamatuje si ji i po zavření aplikace.
    private(set) var rate: Float = {
        let saved = UserDefaults.standard.float(forKey: "playbackRate")
        return Player.rates.contains(saved) ? saved : 1
    }()

    static let rates: [Float] = [1, 1.25, 1.5, 2]

    private var player: AVAudioPlayer?
    private var delegate: Delegate?
    private var timer: Timer?

    func toggle(_ id: UUID, url: URL) {
        if currentID == id, let player {
            if player.isPlaying {
                player.pause()
                isPlaying = false
                stopTimer()
            } else {
                play()
            }
            return
        }
        stop()
        do {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            #endif
            let player = try AVAudioPlayer(contentsOf: url)
            player.enableRate = true
            player.rate = rate
            let delegate = Delegate { [weak self] in
                MainActor.assumeIsolated { self?.finished() }
            }
            player.delegate = delegate
            player.prepareToPlay()
            self.player = player
            self.delegate = delegate
            currentID = id
            duration = player.duration
            position = 0
            play()
        } catch {
            stop()
        }
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        player.currentTime = max(0, min(time, player.duration))
        position = player.currentTime
    }

    func skip(by seconds: TimeInterval) {
        guard let player else { return }
        seek(to: player.currentTime + seconds)
    }

    /// Další rychlost v řadě 1× → 1,25× → 1,5× → 2× → 1×.
    func cycleRate() {
        let index = Player.rates.firstIndex(of: rate) ?? 0
        rate = Player.rates[(index + 1) % Player.rates.count]
        UserDefaults.standard.set(rate, forKey: "playbackRate")
        player?.rate = rate
    }

    func stop() {
        player?.stop()
        player = nil
        delegate = nil
        stopTimer()
        currentID = nil
        isPlaying = false
        position = 0
        duration = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func play() {
        guard let player, player.play() else { return }
        isPlaying = true
        stopTimer()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.player else { return }
                self.position = player.currentTime
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func finished() {
        stop()
    }

    private final class Delegate: NSObject, AVAudioPlayerDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
        func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { onFinish() }
        func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) { onFinish() }
    }
}
