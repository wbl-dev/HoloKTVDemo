import Foundation
import CoreGraphics

struct PitchNote: Identifiable {
    let id: Int
    let startMs: Double
    let durationMs: Double
    var endMs: Double { startMs + durationMs }
    let midiPitch: Int
    let isPerfectHit: Bool
    let triggersNoteBurst: Bool
}

struct QRCToken {
    let text: String
    let startMs: Double
    let durationMs: Double
    var endMs: Double { startMs + durationMs }
}

struct QRCLine {
    let index: Int
    let startMs: Double
    let durationMs: Double
    var endMs: Double { startMs + durationMs }
    let tokens: [QRCToken]
    let fullText: String
    let isChorusClimax: Bool
}

enum PerfectTier: Int {
    case phraseSpark = 1      // ✨ 完美音准 PERFECT ✨ +99
    case heavenlyVoice = 2    // ✨ 天籁之音 ✨ +100
    case hyperCombo = 3       // 🔥 完美暴击 ×N 🔥 +100
    case hallOfFameSSS = 4    // 👑 殿堂级天籁 SSS 👑 +100

    var titleText: String {
        switch self {
        case .phraseSpark:   return "完美音准"
        case .heavenlyVoice: return "天籁之音"
        case .hyperCombo:    return "完美暴击"
        case .hallOfFameSSS: return "殿堂天籁 SSS"
        }
    }

    var subtitlePrefix: String {
        switch self {
        case .phraseSpark:   return "PERFECT MATCH"
        case .heavenlyVoice: return "HEAVENLY VOICE"
        case .hyperCombo:    return "HYPER PERFECT"
        case .hallOfFameSSS: return "GRAND MASTER"
        }
    }
}

struct PerfectCelebrationEvent: Identifiable {
    let id: Int
    let triggerMs: Double
    let tier: PerfectTier
    let scoreGain: Int
    let spawnBalloons: Bool
    let spawnSpotlightFlare: Bool
}

struct SongData {
    let title: String
    let artist: String
    let notes: [PitchNote]
    let lines: [QRCLine]
    let celebrations: [PerfectCelebrationEvent]
    let minMidi: Int
    let maxMidi: Int
    let totalDurationMs: Double
}

final class MatchSimulationEngine {
    let song: SongData
    var highDensityPerfectMode: Bool = true

    init(song: SongData) {
        self.song = song
    }

    /// Computes simulated singer MIDI pitch at `timeMs`, with natural human glide & vibrato.
    func singerState(at timeMs: Double) -> (midi: Double, isSinging: Bool, activeNote: PitchNote?) {
        let notes = song.notes
        guard !notes.isEmpty else {
            return (64.0, false, nil)
        }

        // Binary search for note active or nearest
        var lo = 0
        var hi = notes.count - 1
        var candidateIdx = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if notes[mid].startMs <= timeMs {
                candidateIdx = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }

        let current = notes[candidateIdx]
        if timeMs >= current.startMs && timeMs <= current.endMs {
            let elapsed = timeMs - current.startMs
            var pitch = Double(current.midiPitch)

            // Smooth vocal attack glide from previous note if close in time
            if candidateIdx > 0 {
                let prev = notes[candidateIdx - 1]
                let gap = current.startMs - prev.endMs
                if gap < 420.0 && elapsed < 75.0 {
                    let t = elapsed / 75.0
                    let smooth = t * t * (3.0 - 2.0 * t)
                    pitch = Double(prev.midiPitch) + (Double(current.midiPitch) - Double(prev.midiPitch)) * smooth
                }
            }

            // Expressive vocal vibrato on sustained notes
            if current.durationMs >= 420.0 && elapsed > 140.0 {
                let vibRamp = min(1.0, (elapsed - 140.0) / 180.0)
                let vib = sin((elapsed - 140.0) * 0.034) * 0.16 * vibRamp
                pitch += vib
            }
            return (pitch, true, current)
        }

        // Between notes: smooth portamento if gap is brief, otherwise float gently near upcoming note
        let nextIdx = min(notes.count - 1, candidateIdx + 1)
        let next = notes[nextIdx]
        if timeMs < notes[0].startMs {
            let first = Double(notes[0].midiPitch)
            let idleBob = sin(timeMs * 0.003) * 0.35
            return (first + idleBob, false, nil)
        }

        let gap = next.startMs - current.endMs
        if gap > 0 && gap <= 480.0 && timeMs > current.endMs && timeMs < next.startMs {
            let t = (timeMs - current.endMs) / gap
            let smooth = t * t * (3.0 - 2.0 * t)
            let interp = Double(current.midiPitch) + (Double(next.midiPitch) - Double(current.midiPitch)) * smooth
            return (interp, true, nil)
        }

        // Longer rest: gently drift toward upcoming note pitch
        let restProgress = gap > 0 ? min(1.0, max(0.0, (timeMs - current.endMs) / min(gap, 1800.0))) : 1.0
        let basePitch = Double(current.midiPitch) + (Double(next.midiPitch) - Double(current.midiPitch)) * restProgress
        let idleWave = sin(timeMs * 0.0035) * 0.28
        return (basePitch + idleWave, false, nil)
    }

    /// Computes cumulative score and combo count at `timeMs`.
    func scoreAndCombo(at timeMs: Double) -> (score: Int, combo: Int) {
        var phraseScore = 0
        for ev in song.celebrations where ev.triggerMs <= timeMs {
            phraseScore += ev.scoreGain
        }

        var completedNotes = 0
        var partialBonus = 0
        for note in song.notes {
            if note.endMs <= timeMs {
                completedNotes += 1
            } else if note.startMs < timeMs {
                let frac = (timeMs - note.startMs) / max(1.0, note.durationMs)
                partialBonus = Int(frac * 12.0)
                break
            } else {
                break
            }
        }
        let totalScore = phraseScore + completedNotes * 5 + partialBonus
        return (totalScore, completedNotes)
    }
}
