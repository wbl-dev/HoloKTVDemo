import Foundation

final class SongParser {

    static func loadBundledChengdu() -> SongData {
        let bundle = Bundle.main
        let noteURL = bundle.url(forResource: "chengdu", withExtension: "note")
        let qrcURL = bundle.url(forResource: "chengdu", withExtension: "qrc")

        let notes = noteURL.flatMap { parseNoteFile(at: $0) } ?? []
        let parsedQRC = qrcURL.flatMap { parseQRCFile(at: $0) } ?? ("成都", "赵雷", [])
        return buildSongData(title: parsedQRC.title, artist: parsedQRC.artist, notes: notes, lines: parsedQRC.lines)
    }

    static func parseNoteFile(at url: URL) -> [PitchNote]? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var result: [PitchNote] = []
        let lines = raw.components(separatedBy: .newlines)
        var idx = 0
        for line in lines {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 3,
                  let startMs = Double(parts[0]),
                  let durMs = Double(parts[1]),
                  let midi = Int(parts[2]) else { continue }

            // Deterministic high-perfect pattern (~92% Perfect hits, frequent bursts)
            let isPerfect = (idx % 11 != 7)
            let triggersBurst = isPerfect && (durMs >= 480.0 || idx % 2 == 0)

            result.append(PitchNote(
                id: idx,
                startMs: startMs,
                durationMs: max(80.0, durMs),
                midiPitch: midi,
                isPerfectHit: isPerfect,
                triggersNoteBurst: triggersBurst
            ))
            idx += 1
        }
        return result.sorted { $0.startMs < $1.startMs }
    }

    static func parseQRCFile(at url: URL) -> (title: String, artist: String, lines: [QRCLine])? {
        guard let rawText = try? String(contentsOf: url, encoding: .utf8) else { return nil }

        // Extract LyricContent="..." preserving raw newlines (unlike XMLParser which normalizes attribute newlines to spaces!)
        let content: String
        if let keyRange = rawText.range(of: "LyricContent=\"") {
            let afterStart = rawText[keyRange.upperBound...]
            if let endQuote = afterStart.range(of: "\"") {
                content = String(afterStart[..<endQuote.lowerBound])
            } else {
                content = String(afterStart)
            }
        } else {
            content = rawText
        }

        return parseLyricContent(content)
    }

    private static func parseLyricContent(_ content: String) -> (title: String, artist: String, lines: [QRCLine]) {
        var title = "成都"
        var artist = "赵雷"
        var qrcLines: [QRCLine] = []

        if let tiMatch = content.range(of: #"\[ti:([^\]]+)\]"#, options: .regularExpression) {
            let tag = String(content[tiMatch])
            let parsed = String(tag.dropFirst(4).dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !parsed.isEmpty && Int(parsed) == nil {
                title = parsed
            }
        }
        if let arMatch = content.range(of: #"\[ar:([^\]]+)\]"#, options: .regularExpression) {
            let tag = String(content[arMatch])
            let parsed = String(tag.dropFirst(4).dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !parsed.isEmpty && Int(parsed) == nil {
                artist = parsed
            }
        }

        // Match every [lineStart,lineDur]... block robustly whether separated by CRLF, LF, or spaces
        let blockRegex = try? NSRegularExpression(pattern: #"\[(\d+),(\d+)\]([^\[]+)"#)
        let tokenRegex = try? NSRegularExpression(pattern: #"([^\(\)\r\n]+)\((\d+),(\d+)\)"#)

        let nsContent = content as NSString
        let blockMatches = blockRegex?.matches(in: content, range: NSRange(location: 0, length: nsContent.length)) ?? []

        var lineIndex = 0
        for bm in blockMatches {
            guard let lineStart = Double(nsContent.substring(with: bm.range(at: 1))),
                  let lineDur = Double(nsContent.substring(with: bm.range(at: 2))) else { continue }

            let body = nsContent.substring(with: bm.range(at: 3)).trimmingCharacters(in: .newlines)
            let nsBody = body as NSString
            let tokenMatches = tokenRegex?.matches(in: body, range: NSRange(location: 0, length: nsBody.length)) ?? []

            var tokens: [QRCToken] = []
            var fullText = ""

            for tm in tokenMatches {
                let rawTokenText = nsBody.substring(with: tm.range(at: 1))
                guard let tStart = Double(nsBody.substring(with: tm.range(at: 2))),
                      let tDur = Double(nsBody.substring(with: tm.range(at: 3))) else { continue }

                if rawTokenText.count >= 2 && rawTokenText.hasSuffix(" ") {
                    let wordPart = String(rawTokenText.dropLast())
                    let wordDur = min(tDur * 0.42, 420.0)
                    let spaceDur = max(40.0, tDur - wordDur)
                    tokens.append(QRCToken(text: wordPart, startMs: tStart, durationMs: wordDur))
                    tokens.append(QRCToken(text: "  ", startMs: tStart + wordDur, durationMs: spaceDur))
                    fullText += wordPart + "  "
                } else {
                    tokens.append(QRCToken(text: rawTokenText, startMs: tStart, durationMs: max(40.0, tDur)))
                    fullText += rawTokenText
                }
            }

            guard !tokens.isEmpty else { continue }

            let climaxKeywords = ["成都", "走一走", "小酒馆", "从未忘记你", "所有的灯", "也不停留"]
            let isClimax = climaxKeywords.contains { fullText.contains($0) }

            qrcLines.append(QRCLine(
                index: lineIndex,
                startMs: lineStart,
                durationMs: lineDur,
                tokens: tokens,
                fullText: fullText.trimmingCharacters(in: .whitespaces),
                isChorusClimax: isClimax
            ))
            lineIndex += 1
        }

        return (title, artist, qrcLines)
    }

    private static func buildSongData(title: String, artist: String, notes: [PitchNote], lines: [QRCLine]) -> SongData {
        let minMidi = notes.map(\.midiPitch).min() ?? 57
        let maxMidi = notes.map(\.midiPitch).max() ?? 74
        let lastNoteEnd = notes.map(\.endMs).max() ?? 270_000
        let lastLineEnd = lines.map(\.endMs).max() ?? 292_000
        let totalDurationMs = max(lastNoteEnd, lastLineEnd) + 2000.0

        var celebrations: [PerfectCelebrationEvent] = []
        var eventId = 0

        for (i, line) in lines.enumerated() {
            // Mid-line breath cadence -> crisp Perfect Spark / Hyper Combo!
            for tok in line.tokens where tok.text.trimmingCharacters(in: .whitespaces).isEmpty && tok.durationMs >= 650.0 {
                celebrations.append(PerfectCelebrationEvent(
                    id: eventId,
                    triggerMs: tok.startMs + 80.0,
                    tier: (i % 2 == 0) ? .phraseSpark : .hyperCombo,
                    scoreGain: 99,
                    spawnBalloons: false,
                    spawnSpotlightFlare: false
                ))
                eventId += 1
            }

            // End-of-line major celebration ("✦ 天籁之音 ✦ +100" + 3D glossy balloons!)
            let endTrigger = max(line.startMs + 400.0, line.endMs - 90.0)
            let tier: PerfectTier
            let scoreGain: Int
            if line.isChorusClimax {
                tier = (i % 3 == 0) ? .hallOfFameSSS : .heavenlyVoice
                scoreGain = 100
            } else if i % 3 == 2 {
                tier = .hyperCombo
                scoreGain = 100
            } else {
                tier = .heavenlyVoice
                scoreGain = (i == 0) ? 98 : 100
            }

            celebrations.append(PerfectCelebrationEvent(
                id: eventId,
                triggerMs: endTrigger,
                tier: tier,
                scoreGain: scoreGain,
                spawnBalloons: true,
                spawnSpotlightFlare: true
            ))
            eventId += 1
        }

        celebrations.sort { $0.triggerMs < $1.triggerMs }

        return SongData(
            title: title,
            artist: artist,
            notes: notes,
            lines: lines,
            celebrations: celebrations,
            minMidi: minMidi,
            maxMidi: maxMidi,
            totalDurationMs: totalDurationMs
        )
    }
}
