import UIKit
import CoreText

enum HoloColorTheme: Int, CaseIterable {
    case daylightCyanGold = 0 // ☀️ 金青 (高对比抗重影，白天/暗室通用)
    case darkNeonRuby = 1     // 🌙 绯金 (暗室氛围霓虹)

    var title: String {
        switch self {
        case .daylightCyanGold: return "☀️金青"
        case .darkNeonRuby:     return "🌙绯金"
        }
    }
}

struct PreparedLyricLine {
    let lineIndex: Int
    let unsungImage: UIImage
    let sungImage: UIImage
    let aspectRatio: CGFloat
    let tokenFractions: [(startFrac: CGFloat, endFrac: CGFloat)]

    func wipeFraction(at timeMs: Double, line: QRCLine) -> CGFloat {
        guard !line.tokens.isEmpty, tokenFractions.count == line.tokens.count else { return 0.0 }
        if timeMs <= line.tokens[0].startMs {
            return 0.0
        }
        if let last = line.tokens.last, timeMs >= last.endMs {
            return 1.0
        }

        for (i, tok) in line.tokens.enumerated() {
            let range = tokenFractions[i]
            if timeMs < tok.startMs {
                return range.startFrac
            }
            if timeMs <= tok.endMs {
                let p = CGFloat((timeMs - tok.startMs) / max(1.0, tok.durationMs))
                let clamped = max(0.0, min(1.0, p))
                return range.startFrac + (range.endFrac - range.startFrac) * clamped
            }
        }
        return 1.0
    }
}

enum HoloTextureFactory {

    // MARK: - Anti-Ghosting Crisp QRC Lyric Textures (Large, Clean, Zero Muddy Bloom)

    static func prepareLyricLine(_ line: QRCLine, theme: HoloColorTheme) -> PreparedLyricLine {
        let fontSize: CGFloat = 62.0
        let font = UIFont.systemFont(ofSize: fontSize, weight: .bold)
        let fullJoined = line.tokens.map(\.text).joined()

        let attrBase: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: 2.4
        ]

        var cumulativeText = ""
        var tokenPixelBounds: [(CGFloat, CGFloat)] = []
        var prevX: CGFloat = 0.0

        for tok in line.tokens {
            cumulativeText += tok.text
            let w = (cumulativeText as NSString).size(withAttributes: attrBase).width
            tokenPixelBounds.append((prevX, w))
            prevX = w
        }

        let totalTextWidth = max(120.0, prevX)
        let horizontalPad: CGFloat = 28.0
        let canvasWidth = ceil(totalTextWidth + horizontalPad * 2.0)
        let canvasHeight: CGFloat = 104.0
        let canvasSize = CGSize(width: canvasWidth, height: canvasHeight)
        let textOrigin = CGPoint(
            x: horizontalPad,
            y: (canvasHeight - font.lineHeight) * 0.5
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = false

        // Controlled luminance + zero heavy blur prevents 1mm acrylic double-reflection from smearing characters
        let unsungFill: UIColor
        let sungFill: UIColor
        let sungSubtleGlow: UIColor

        switch theme {
        case .daylightCyanGold:
            unsungFill = UIColor(red: 0.72, green: 0.86, blue: 0.96, alpha: 0.78)
            sungFill = UIColor(red: 1.0, green: 0.86, blue: 0.34, alpha: 1.0)
            sungSubtleGlow = UIColor(red: 1.0, green: 0.72, blue: 0.10, alpha: 0.42)
        case .darkNeonRuby:
            unsungFill = UIColor(red: 0.84, green: 0.76, blue: 0.86, alpha: 0.72)
            sungFill = UIColor(red: 1.0, green: 0.48, blue: 0.64, alpha: 1.0)
            sungSubtleGlow = UIColor(red: 1.0, green: 0.22, blue: 0.48, alpha: 0.42)
        }

        let unsungImage = UIGraphicsImageRenderer(size: canvasSize, format: format).image { _ in
            let unsungAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .kern: 2.4,
                .foregroundColor: unsungFill
            ]
            (fullJoined as NSString).draw(at: textOrigin, withAttributes: unsungAttrs)
        }

        let sungImage = UIGraphicsImageRenderer(size: canvasSize, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.setShadow(offset: .zero, blur: 3.5, color: sungSubtleGlow.cgColor)
            let crispAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .kern: 2.4,
                .foregroundColor: sungFill
            ]
            (fullJoined as NSString).draw(at: textOrigin, withAttributes: crispAttrs)
        }

        let tokenFracs: [(CGFloat, CGFloat)] = tokenPixelBounds.map { (s, e) in
            ((horizontalPad + s) / canvasWidth, (horizontalPad + e) / canvasWidth)
        }

        return PreparedLyricLine(
            lineIndex: line.index,
            unsungImage: unsungImage,
            sungImage: sungImage,
            aspectRatio: canvasWidth / canvasHeight,
            tokenFractions: tokenFracs
        )
    }

    // MARK: - 3D Vinyl Record Grooves & Center Label Texture

    static func makeVinylRecordTexture(title: String, artist: String, theme: HoloColorTheme) -> UIImage {
        let s: CGFloat = 512
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let labelPrimary: UIColor
        let labelAccent: UIColor
        let rimColor: UIColor

        switch theme {
        case .daylightCyanGold:
            labelPrimary = UIColor(red: 0.82, green: 0.58, blue: 0.14, alpha: 1.0)
            labelAccent = UIColor(red: 0.12, green: 0.86, blue: 0.96, alpha: 1.0)
            rimColor = UIColor(red: 0.10, green: 0.78, blue: 0.92, alpha: 0.85)
        case .darkNeonRuby:
            labelPrimary = UIColor(red: 0.78, green: 0.16, blue: 0.34, alpha: 1.0)
            labelAccent = UIColor(red: 1.0, green: 0.76, blue: 0.32, alpha: 1.0)
            rimColor = UIColor(red: 1.0, green: 0.32, blue: 0.56, alpha: 0.85)
        }

        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: format).image { ctx in
            let cg = ctx.cgContext
            let c = CGPoint(x: s * 0.5, y: s * 0.5)

            // Deep obsidian vinyl base
            UIColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 1.0).setFill()
            cg.fill(CGRect(x: 0, y: 0, width: s, height: s))

            // Subtle anisotropic light sheen bands across vinyl surface (makes rotation visibly read as 3D!)
            let sheenColors = [
                UIColor(white: 1.0, alpha: 0.18).cgColor,
                UIColor(white: 1.0, alpha: 0.02).cgColor,
                UIColor(white: 1.0, alpha: 0.15).cgColor,
                UIColor(white: 1.0, alpha: 0.02).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sheenColors, locations: [0.0, 0.35, 0.68, 1.0]) {
                cg.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: s, y: s), options: [])
            }

            // Concentric vinyl micro-grooves
            for i in stride(from: 96, through: 244, by: 5) {
                let r = CGFloat(i)
                let alpha: CGFloat = (i % 20 == 0) ? 0.24 : 0.09
                UIColor(white: 0.72, alpha: alpha).setStroke()
                let groove = UIBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                groove.lineWidth = (i % 20 == 0) ? 1.4 : 0.9
                groove.stroke()
            }

            // Crisp outer edge neon ring
            let outerR: CGFloat = 248
            let outerPath = UIBezierPath(ovalIn: CGRect(x: c.x - outerR, y: c.y - outerR, width: outerR * 2, height: outerR * 2))
            rimColor.setStroke()
            outerPath.lineWidth = 4.0
            outerPath.stroke()

            // Metallic center label disc
            let labelR: CGFloat = 92
            let labelRect = CGRect(x: c.x - labelR, y: c.y - labelR, width: labelR * 2, height: labelR * 2)
            labelPrimary.setFill()
            UIBezierPath(ovalIn: labelRect).fill()

            labelAccent.setStroke()
            let innerRing = UIBezierPath(ovalIn: labelRect.insetBy(dx: 7, dy: 7))
            innerRing.lineWidth = 2.5
            innerRing.stroke()

            // Label Typography ("成都" / "赵雷")
            let para = NSMutableParagraphStyle()
            para.alignment = .center

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 32, weight: .black),
                .foregroundColor: UIColor(white: 0.06, alpha: 0.92),
                .paragraphStyle: para
            ]
            (title as NSString).draw(in: CGRect(x: c.x - 76, y: c.y - 58, width: 152, height: 38), withAttributes: titleAttrs)

            let artistAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 18, weight: .bold),
                .foregroundColor: UIColor(white: 0.08, alpha: 0.82),
                .paragraphStyle: para
            ]
            (artist as NSString).draw(in: CGRect(x: c.x - 76, y: c.y + 24, width: 152, height: 26), withAttributes: artistAttrs)

            // Center spindle hole
            let holeR: CGFloat = 14
            UIColor.black.setFill()
            UIBezierPath(ovalIn: CGRect(x: c.x - holeR, y: c.y - holeR, width: holeR * 2, height: holeR * 2)).fill()
            UIColor(white: 0.85, alpha: 0.9).setStroke()
            let holeBorder = UIBezierPath(ovalIn: CGRect(x: c.x - holeR, y: c.y - holeR, width: holeR * 2, height: holeR * 2))
            holeBorder.lineWidth = 2.0
            holeBorder.stroke()
        }
    }

    // MARK: - Minimal Top-Right Score & Combo Pill (Low-Glare, High-Clarity)

    static func makeScoreBoardTexture(score: Int, combo: Int, theme: HoloColorTheme) -> UIImage {
        let size = CGSize(width: 280, height: 52)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = false

        let accentCol = (theme == .daylightCyanGold)
            ? UIColor(red: 1.0, green: 0.84, blue: 0.30, alpha: 0.95)
            : UIColor(red: 1.0, green: 0.46, blue: 0.64, alpha: 0.95)

        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let text: String
            if combo >= 2 {
                text = "\(score) 分   ×\(combo)"
            } else {
                text = "\(score) 分"
            }

            let para = NSMutableParagraphStyle()
            para.alignment = .right
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 22, weight: .bold),
                .foregroundColor: accentCol,
                .paragraphStyle: para
            ]
            (text as NSString).draw(in: CGRect(x: 8, y: 12, width: size.width - 16, height: 30), withAttributes: attrs)
        }
    }

    // MARK: - Studio IBL Equirectangular Environment Map (Makes PBR USDZ Brass/Glass Gleam on Pure Black!)

    static func makeStudioEnvironmentMap() -> UIImage {
        let size = CGSize(width: 512, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext

            // Rich dark studio dome gradient
            let bgColors = [
                UIColor(red: 0.16, green: 0.22, blue: 0.30, alpha: 1.0).cgColor,
                UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0).cgColor,
                UIColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1.0).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors, locations: [0.0, 0.55, 1.0]) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }

            // Warm key softbox (upper-right)
            drawSoftbox(in: cg, center: CGPoint(x: 140, y: 74), radius: 72, color: UIColor(red: 1.0, green: 0.90, blue: 0.72, alpha: 0.95))
            // Cool cyan rim softbox (left-back)
            drawSoftbox(in: cg, center: CGPoint(x: 380, y: 92), radius: 66, color: UIColor(red: 0.35, green: 0.88, blue: 1.0, alpha: 0.85))
            // Overhead fill strip
            drawSoftbox(in: cg, center: CGPoint(x: 256, y: 34), radius: 58, color: UIColor(white: 1.0, alpha: 0.75))
        }
    }

    private static func drawSoftbox(in cg: CGContext, center: CGPoint, radius: CGFloat, color: UIColor) {
        let colors = [color.cgColor, color.withAlphaComponent(0.25).cgColor, UIColor.clear.cgColor] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 0.45, 1.0]) {
            cg.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        }
    }

    // MARK: - Crisp Small Spark Sprite

    static func makeStarParticleSprite() -> UIImage {
        let s: CGFloat = 48
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: format).image { ctx in
            let cg = ctx.cgContext
            let c = CGPoint(x: s * 0.5, y: s * 0.5)
            let colors = [
                UIColor.white.cgColor,
                UIColor(white: 1.0, alpha: 0.45).cgColor,
                UIColor.clear.cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 0.35, 1.0]) {
                cg.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: s * 0.46, options: [])
            }
        }
    }
}
