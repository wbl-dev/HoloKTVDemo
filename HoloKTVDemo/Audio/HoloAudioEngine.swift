import Foundation
import AVFoundation
import QuartzCore

final class HoloAudioEngine: NSObject, AVAudioPlayerDelegate {
    private let audioLock = NSLock()
    private var player: AVAudioPlayer?
    private(set) var isPlaying: Bool = false
    private(set) var isAccompanyMode: Bool = false
    private(set) var currentAudioName: String = "成都 原唱 (chengdu_original.m4a)"

    private var virtualBaseMs: Double = 0.0
    private var virtualHostStart: CFTimeInterval = CACurrentMediaTime()

    var totalDurationMs: Double = 328_500.0

    override init() {
        super.init()
        configureAudioSession()
        loadBundledDefaultAudio()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    func loadBundledDefaultAudio() {
        switchTrack(accompany: isAccompanyMode)
    }

    @discardableResult
    func switchTrack(accompany: Bool) -> Bool {
        let bundle = Bundle.main
        let candidates: [(String, String)] = accompany
            ? [("chengdu_accompany", "m4a"), ("chengdu.acc", "wav"), ("chengdu", "wav")]
            : [("chengdu_original", "m4a"), ("chengdu_accompany", "m4a"), ("chengdu", "m4a"), ("chengdu", "wav")]
        for (name, ext) in candidates {
            if let url = bundle.url(forResource: name, withExtension: ext) {
                if loadAudioFile(url: url, displayName: "\(name).\(ext)") {
                    isAccompanyMode = accompany
                    return true
                }
            }
        }
        return false
    }

    @discardableResult
    func loadAudioFile(url: URL, displayName: String? = nil) -> Bool {
        let shouldResume = isPlaying
        let prevTimeMs = currentTimeMs

        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        let targetURL: URL
        if accessing {
            let tmpDir = FileManager.default.temporaryDirectory
            let dst = tmpDir.appendingPathComponent("imported_backing.\(url.pathExtension.isEmpty ? "wav" : url.pathExtension)")
            try? FileManager.default.removeItem(at: dst)
            if (try? FileManager.default.copyItem(at: url, to: dst)) != nil {
                targetURL = dst
            } else {
                targetURL = url
            }
        } else {
            targetURL = url
        }

        guard let newPlayer = try? AVAudioPlayer(contentsOf: targetURL) else {
            return false
        }
        newPlayer.delegate = self
        newPlayer.isMeteringEnabled = true
        newPlayer.prepareToPlay()

        audioLock.lock()
        self.player?.stop()
        self.player = newPlayer
        self.currentAudioName = displayName ?? url.lastPathComponent
        let clampedMs = min(prevTimeMs, max(totalDurationMs, newPlayer.duration * 1000.0))
        self.virtualBaseMs = clampedMs
        self.virtualHostStart = CACurrentMediaTime()
        if clampedMs < newPlayer.duration * 1000.0 - 50.0 {
            newPlayer.currentTime = clampedMs / 1000.0
        }
        audioLock.unlock()

        if shouldResume {
            play()
        }
        return true
    }

    var currentTimeMs: Double {
        audioLock.lock()
        defer { audioLock.unlock() }
        return currentTimeMsUnlocked()
    }

    private func currentTimeMsUnlocked() -> Double {
        if let p = player {
            let playerDurationMs = p.duration * 1000.0
            if p.isPlaying {
                return p.currentTime * 1000.0
            } else if isPlaying && virtualBaseMs >= playerDurationMs - 80.0 {
                let elapsed = (CACurrentMediaTime() - virtualHostStart) * 1000.0
                return min(totalDurationMs, virtualBaseMs + elapsed)
            } else {
                return virtualBaseMs
            }
        } else {
            if isPlaying {
                let elapsed = (CACurrentMediaTime() - virtualHostStart) * 1000.0
                return min(totalDurationMs, virtualBaseMs + elapsed)
            }
            return virtualBaseMs
        }
    }

    func play() {
        configureAudioSession()
        audioLock.lock()
        let nowMs = currentTimeMsUnlocked()
        if nowMs >= totalDurationMs - 200.0 {
            virtualBaseMs = 0.0
        } else {
            virtualBaseMs = nowMs
        }
        virtualHostStart = CACurrentMediaTime()
        isPlaying = true

        if let p = player, virtualBaseMs < p.duration * 1000.0 - 80.0 {
            p.currentTime = virtualBaseMs / 1000.0
            p.play()
        }
        audioLock.unlock()
    }

    func pause() {
        audioLock.lock()
        let snapshot = currentTimeMsUnlocked()
        player?.pause()
        virtualBaseMs = snapshot
        isPlaying = false
        audioLock.unlock()
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func seek(toMs ms: Double) {
        audioLock.lock()
        let clamped = max(0.0, min(totalDurationMs, ms))
        virtualBaseMs = clamped
        virtualHostStart = CACurrentMediaTime()

        if let p = player {
            if clamped < p.duration * 1000.0 - 50.0 {
                p.currentTime = clamped / 1000.0
                if isPlaying && !p.isPlaying {
                    p.play()
                }
            } else {
                p.pause()
            }
        }
        audioLock.unlock()
    }

    func spectrumLevels(at timeMs: Double) -> (bass: Float, mid: Float, high: Float) {
        audioLock.lock()
        let playing = isPlaying
        var meterLinear: Float = 0.42
        if playing, let p = player, p.isPlaying {
            p.updateMeters()
            let avgDb = (p.averagePower(forChannel: 0) + p.averagePower(forChannel: max(0, p.numberOfChannels - 1))) * 0.5
            let peakDb = p.peakPower(forChannel: 0)
            let normAvg = max(0.0, min(1.0, (avgDb + 42.0) / 40.0))
            let normPeak = max(0.0, min(1.0, (peakDb + 36.0) / 36.0))
            meterLinear = normAvg * 0.65 + normPeak * 0.35
        }
        audioLock.unlock()

        guard playing else { return (0.08, 0.06, 0.05) }

        let tSec = timeMs * 0.001
        let beatPhase = (timeMs - 18899.0) / 656.4
        let beatPulse = Float(pow(max(0.0, cos(beatPhase * .pi)), 4.0))
        let eighthPulse = Float(pow(max(0.0, cos(beatPhase * .pi * 2.0)), 3.0))

        let bass = min(1.0, meterLinear * (0.65 + 0.55 * beatPulse) + 0.08)
        let mid = min(1.0, meterLinear * (0.60 + 0.40 * Float(0.5 + 0.5 * sin(tSec * 5.2))) + 0.06)
        let high = min(1.0, meterLinear * (0.50 + 0.45 * eighthPulse) + 0.05)
        return (bass, mid, high)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let playerDurMs = player.duration * 1000.0
        if playerDurMs >= totalDurationMs - 500.0 {
            seek(toMs: 16_800.0)
            play()
        } else {
            audioLock.lock()
            virtualBaseMs = playerDurMs
            virtualHostStart = CACurrentMediaTime()
            audioLock.unlock()
        }
    }
}
