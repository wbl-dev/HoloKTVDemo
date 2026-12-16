import UIKit
import CoreText

enum HoloColorTheme: Int, CaseIterable {
    case daylightCyanGold = 0 // ☀️ 日常青金 (AR-HUD 高亮高对比配色)
    case darkNeonRuby = 1     // 🌙 暗室红金 (原版 K 歌霓虹氛围配色)

    var title: String {
        switch self {
        case .daylightCyanGold: return "☀️高亮"
        case .darkNeonRuby:     return "🌙霓虹"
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

struct PrebakedBadgeTemplate {
    let backAura: UIImage
    let midTitle: UIImage
    let primaryColor: UIColor
    let secondaryColor: UIColor
    let subtitlePrefix: String
}

enum HoloTextureFactory {

    // MARK: - Fast Theme-Aware QRC Lyric Textures

    static func prepareLyricLine(_ line: QRCLine, theme: HoloColorTheme) -> PreparedLyricLine {
        let fontSize: CGFloat = 46.0
        let font = UIFont.systemFont(ofSize: fontSize, weight: .heavy)
        let fullJoined = line.tokens.map(\.text).joined()

        let attrBase: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: 1.6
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

        let totalTextWidth = max(100.0, prevX)
        let horizontalPad: CGFloat = 40.0
        let canvasWidth = ceil(totalTextWidth + horizontalPad * 2.0)
        let canvasHeight: CGFloat = 108.0
        let canvasSize = CGSize(width: canvasWidth, height: canvasHeight)
        let textOrigin = CGPoint(
            x: horizontalPad,
            y: (canvasHeight - font.lineHeight) * 0.5
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = false

        let unsungFill: UIColor
        let unsungStroke: UIColor
        let unsungGlow: UIColor

        let sungOuterGlow: UIColor
        let sungMidFill: UIColor
        let sungStroke: UIColor

        switch theme {
        case .daylightCyanGold:
            unsungFill = UIColor(red: 0.48, green: 0.98, blue: 1.0, alpha: 0.94)
            unsungStroke = UIColor(red: 0.0, green: 0.45, blue: 0.62, alpha: 0.95)
            unsungGlow = UIColor(red: 0.0, green: 0.92, blue: 1.0, alpha: 0.65)

            sungOuterGlow = UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 0.95)
            sungMidFill = UIColor(red: 1.0, green: 0.92, blue: 0.35, alpha: 0.88)
            sungStroke = UIColor(red: 1.0, green: 0.78, blue: 0.0, alpha: 1.0)

        case .darkNeonRuby:
            unsungFill = UIColor(red: 1.0, green: 0.84, blue: 0.92, alpha: 0.76)
            unsungStroke = UIColor(red: 0.42, green: 0.08, blue: 0.22, alpha: 0.80)
            unsungGlow = UIColor(red: 1.0, green: 0.28, blue: 0.56, alpha: 0.48)

            sungOuterGlow = UIColor(red: 1.0, green: 0.16, blue: 0.46, alpha: 0.92)
            sungMidFill = UIColor(red: 1.0, green: 0.32, blue: 0.56, alpha: 0.82)
            sungStroke = UIColor(red: 1.0, green: 0.38, blue: 0.58, alpha: 0.96)
        }

        let unsungImage = UIGraphicsImageRenderer(size: canvasSize, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.setShadow(offset: .zero, blur: 7.0, color: unsungGlow.cgColor)
            let unsungAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .kern: 1.6,
                .foregroundColor: unsungFill,
                .strokeColor: unsungStroke,
                .strokeWidth: -2.2
            ]
            (fullJoined as NSString).draw(at: textOrigin, withAttributes: unsungAttrs)
        }

        let sungImage = UIGraphicsImageRenderer(size: canvasSize, format: format).image { ctx in
            let cg = ctx.cgContext

            cg.saveGState()
            cg.setShadow(offset: .zero, blur: 10.0, color: sungOuterGlow.cgColor)
            let outerGlowAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .kern: 1.6,
                .foregroundColor: sungMidFill
            ]
            (fullJoined as NSString).draw(at: textOrigin, withAttributes: outerGlowAttrs)
            cg.restoreGState()

            cg.saveGState()
            let crispAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .kern: 1.6,
                .foregroundColor: UIColor.white,
                .strokeColor: sungStroke,
                .strokeWidth: -2.2
            ]
            (fullJoined as NSString).draw(at: textOrigin, withAttributes: crispAttrs)
            cg.restoreGState()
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

    // MARK: - Pre-Baked Badge Templates (Zero Mid-Playback Gaussian Blur Stalls!)

    static func prebakeBadgeTemplate(tier: PerfectTier, theme: HoloColorTheme) -> PrebakedBadgeTemplate {
        let size = CGSize(width: 540, height: 196)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = false

        let primaryColor: UIColor
        let secondaryColor: UIColor
        switch (theme, tier) {
        case (.daylightCyanGold, .phraseSpark):
            primaryColor = UIColor(red: 0.0, green: 0.96, blue: 1.0, alpha: 1.0)
            secondaryColor = UIColor(red: 0.35, green: 1.0, blue: 0.72, alpha: 1.0)
        case (.daylightCyanGold, _):
            primaryColor = UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1.0)
            secondaryColor = UIColor(red: 0.0, green: 0.96, blue: 1.0, alpha: 1.0)
        case (.darkNeonRuby, .phraseSpark):
            primaryColor = UIColor(red: 0.30, green: 0.92, blue: 1.0, alpha: 1.0)
            secondaryColor = UIColor(red: 1.0, green: 0.42, blue: 0.78, alpha: 1.0)
        case (.darkNeonRuby, .heavenlyVoice):
            primaryColor = UIColor(red: 1.0, green: 0.24, blue: 0.46, alpha: 1.0)
            secondaryColor = UIColor(red: 1.0, green: 0.84, blue: 0.28, alpha: 1.0)
        case (.darkNeonRuby, .hyperCombo):
            primaryColor = UIColor(red: 1.0, green: 0.52, blue: 0.12, alpha: 1.0)
            secondaryColor = UIColor(red: 1.0, green: 0.92, blue: 0.32, alpha: 1.0)
        case (.darkNeonRuby, .hallOfFameSSS):
            primaryColor = UIColor(red: 1.0, green: 0.85, blue: 0.25, alpha: 1.0)
            secondaryColor = UIColor(red: 1.0, green: 0.22, blue: 0.55, alpha: 1.0)
        }

        let backAura = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.48)
            let colors = [
                primaryColor.withAlphaComponent(0.65).cgColor,
                secondaryColor.withAlphaComponent(0.25).cgColor,
                UIColor.clear.cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 0.48, 1.0]) {
                cg.saveGState()
                cg.translateBy(x: center.x, y: center.y)
                cg.scaleBy(x: 2.3, y: 0.88)
                cg.drawRadialGradient(grad, startCenter: .zero, startRadius: 2, endCenter: .zero, endRadius: 98, options: [])
                cg.restoreGState()
            }

            cg.setStrokeColor(secondaryColor.withAlphaComponent(0.90).cgColor)
            cg.setLineWidth(2.5)
            for offset in [-14.0, 14.0] {
                cg.move(to: CGPoint(x: 48, y: center.y + offset))
                cg.addLine(to: CGPoint(x: 152, y: center.y + offset * 0.45))
                cg.move(to: CGPoint(x: size.width - 48, y: center.y + offset))
                cg.addLine(to: CGPoint(x: size.width - 152, y: center.y + offset * 0.45))
            }
            cg.strokePath()
        }

        let midTitle = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let titleStr = "✦ \(tier.titleText) ✦"
            let baseFont = UIFont.systemFont(ofSize: 50, weight: .black)
            var matrix = CGAffineTransform(a: 1.0, b: 0.0, c: 0.20, d: 1.0, tx: 0, ty: 0)
            let ctFont = CTFontCreateCopyWithAttributes(baseFont, 50, &matrix, nil) as UIFont

            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let mainRect = CGRect(x: 0, y: 42, width: size.width, height: 74)

            cg.saveGState()
            cg.setShadow(offset: .zero, blur: 12.0, color: primaryColor.cgColor)
            let frontAttrs: [NSAttributedString.Key: Any] = [
                .font: ctFont,
                .paragraphStyle: para,
                .kern: 3.0,
                .foregroundColor: UIColor.white,
                .strokeColor: primaryColor,
                .strokeWidth: -3.4
            ]
            (titleStr as NSString).draw(in: mainRect, withAttributes: frontAttrs)
            cg.restoreGState()

            let topAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 15, weight: .bold),
                .paragraphStyle: para,
                .kern: 4.0,
                .foregroundColor: secondaryColor
            ]
            (tier.subtitlePrefix as NSString).draw(in: CGRect(x: 0, y: 16, width: size.width, height: 24), withAttributes: topAttrs)

            let noteAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 28, weight: .bold),
                .foregroundColor: UIColor.white
            ]
            ("♪" as NSString).draw(at: CGPoint(x: 68, y: 38), withAttributes: noteAttrs)
            ("♫" as NSString).draw(at: CGPoint(x: size.width - 98, y: 34), withAttributes: noteAttrs)
        }

        return PrebakedBadgeTemplate(
            backAura: backAura,
            midTitle: midTitle,
            primaryColor: primaryColor,
            secondaryColor: secondaryColor,
            subtitlePrefix: tier.subtitlePrefix
        )
    }

    /// Ultra-fast (<0.2ms, zero shadow blur) front score strip rendered per combo!
    static func makeFastBadgeScoreStrip(scoreGain: Int, combo: Int, primaryColor: UIColor) -> UIImage {
        let size = CGSize(width: 360, height: 52)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let scoreText = "+\(scoreGain)   🔥 COMBO ×\(max(2, combo))"
            let scoreAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 26, weight: .heavy),
                .paragraphStyle: para,
                .kern: 1.5,
                .foregroundColor: UIColor.white,
                .strokeColor: primaryColor,
                .strokeWidth: -2.2
            ]
            (scoreText as NSString).draw(in: CGRect(x: 0, y: 8, width: size.width, height: 36), withAttributes: scoreAttrs)
        }
    }

    // MARK: - Mini Per-Note "✦ 完美" Pop Texture

    static func makeMiniNotePerfectTexture(theme: HoloColorTheme) -> UIImage {
        let size = CGSize(width: 180, height: 56)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = false
        let strokeCol = (theme == .daylightCyanGold)
            ? UIColor(red: 0.0, green: 0.90, blue: 1.0, alpha: 1.0)
            : UIColor(red: 1.0, green: 0.30, blue: 0.50, alpha: 0.95)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .heavy),
                .paragraphStyle: para,
                .kern: 1.2,
                .foregroundColor: UIColor.white,
                .strokeColor: strokeCol,
                .strokeWidth: -2.2
            ]
            ("✦ 完美" as NSString).draw(in: CGRect(x: 0, y: 12, width: size.width, height: 32), withAttributes: attrs)
        }
    }

    // MARK: - Fast Floating Holographic Score Capsule Texture

    static func makeScoreBoardTexture(score: Int, combo: Int, theme: HoloColorTheme) -> UIImage {
        let size = CGSize(width: 360, height: 74)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = false
        let borderCol = (theme == .daylightCyanGold)
            ? UIColor(red: 0.0, green: 0.95, blue: 1.0, alpha: 0.95)
            : UIColor(red: 1.0, green: 0.38, blue: 0.60, alpha: 0.88)
        let comboCol = (theme == .daylightCyanGold)
            ? UIColor(red: 1.0, green: 0.90, blue: 0.15, alpha: 1.0)
            : UIColor(red: 1.0, green: 0.84, blue: 0.32, alpha: 1.0)

        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let pillRect = CGRect(x: 6, y: 8, width: size.width - 12, height: size.height - 16)
            let path = UIBezierPath(roundedRect: pillRect, cornerRadius: 28)
            UIColor(white: 0.04, alpha: 0.72).setFill()
            path.fill()
            borderCol.setStroke()
            path.lineWidth = 2.4
            path.stroke()

            let scoreStr = "🎤 \(score) 分"
            let sAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 24, weight: .heavy),
                .foregroundColor: UIColor.white
            ]
            (scoreStr as NSString).draw(at: CGPoint(x: 24, y: 21), withAttributes: sAttrs)

            if combo > 0 {
                let comboStr = "PERFECT ×\(combo)"
                let cAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 17, weight: .bold),
                    .foregroundColor: comboCol
                ]
                (comboStr as NSString).draw(at: CGPoint(x: 192, y: 25), withAttributes: cAttrs)
            }
        }
    }

    // MARK: - Soft Radial Volumetric Aura / Halo Sprite

    static func makeRadialHaloTexture(innerColor: UIColor, outerColor: UIColor) -> UIImage {
        let s: CGFloat = 128
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: format).image { ctx in
            let cg = ctx.cgContext
            let c = CGPoint(x: s * 0.5, y: s * 0.5)
            let colors = [
                innerColor.cgColor,
                outerColor.withAlphaComponent(0.38).cgColor,
                outerColor.withAlphaComponent(0.08).cgColor,
                UIColor.clear.cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 0.30, 0.68, 1.0]) {
                cg.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: s * 0.5, options: [])
            }
        }
    }

    // MARK: - Holographic Projector Pedestal Tech-Ring Texture

    static func makeHoloPedestalDiscTexture(primary: UIColor, secondary: UIColor) -> UIImage {
        let s: CGFloat = 384
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: format).image { ctx in
            let cg = ctx.cgContext
            let c = CGPoint(x: s * 0.5, y: s * 0.5)

            let colors = [
                primary.withAlphaComponent(0.32).cgColor,
                secondary.withAlphaComponent(0.12).cgColor,
                UIColor.clear.cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 0.55, 1.0]) {
                cg.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: s * 0.48, options: [])
            }

            for (rFrac, width) in [(0.45, 3.0), (0.36, 1.8), (0.24, 2.2), (0.12, 1.4)] as [(CGFloat, CGFloat)] {
                let r = s * rFrac
                let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                let ringPath = UIBezierPath(ovalIn: rect)
                primary.withAlphaComponent(0.88).setStroke()
                ringPath.lineWidth = width
                if rFrac == 0.36 {
                    let dashes: [CGFloat] = [10, 8]
                    ringPath.setLineDash(dashes, count: 2, phase: 0)
                }
                ringPath.stroke()
            }

            secondary.withAlphaComponent(0.85).setStroke()
            cg.setLineWidth(1.8)
            for i in 0..<36 {
                let ang = CGFloat(i) * (.pi * 2.0 / 36.0)
                let r1 = s * 0.38
                let r2 = s * ((i % 3 == 0) ? 0.43 : 0.405)
                cg.move(to: CGPoint(x: c.x + cos(ang) * r1, y: c.y + sin(ang) * r1))
                cg.addLine(to: CGPoint(x: c.x + cos(ang) * r2, y: c.y + sin(ang) * r2))
            }
            cg.strokePath()
        }
    }

    // MARK: - Star Flare Sprite

    static func makeStarParticleSprite() -> UIImage {
        let s: CGFloat = 64
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: format).image { ctx in
            let cg = ctx.cgContext
            let c = CGPoint(x: s * 0.5, y: s * 0.5)
            let colors = [
                UIColor.white.cgColor,
                UIColor(white: 1.0, alpha: 0.55).cgColor,
                UIColor.clear.cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 0.32, 1.0]) {
                cg.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: s * 0.48, options: [])
            }
            UIColor.white.setFill()
            let hSpike = UIBezierPath(ovalIn: CGRect(x: 4, y: c.y - 2.2, width: s - 8, height: 4.4))
            let vSpike = UIBezierPath(ovalIn: CGRect(x: c.x - 2.2, y: 4, width: 4.4, height: s - 8))
            hSpike.fill()
            vSpike.fill()
        }
    }

    // MARK: - Soft Volumetric Spotlight Beam

    static func makeVolumetricSpotlightTexture(tint: UIColor) -> UIImage {
        let size = CGSize(width: 128, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            var r: CGFloat = 1, g: CGFloat = 0.3, b: CGFloat = 0.5, a: CGFloat = 1
            tint.getRed(&r, green: &g, blue: &b, alpha: &a)

            let beamPath = UIBezierPath()
            beamPath.move(to: CGPoint(x: size.width * 0.5 - 6, y: 10))
            beamPath.addLine(to: CGPoint(x: size.width * 0.5 + 6, y: 10))
            beamPath.addLine(to: CGPoint(x: size.width * 0.5 + 42, y: size.height - 16))
            beamPath.addLine(to: CGPoint(x: size.width * 0.5 - 42, y: size.height - 16))
            beamPath.close()

            cg.saveGState()
            let offset: CGFloat = 300.0
            cg.translateBy(x: -offset, y: 0)
            cg.setShadow(
                offset: CGSize(width: offset, height: 0),
                blur: 16.0,
                color: UIColor(red: r, green: g, blue: b, alpha: 0.28).cgColor
            )
            UIColor.black.setFill()
            beamPath.fill()
            cg.restoreGState()

            cg.saveGState()
            cg.setBlendMode(.destinationIn)
            let maskColors = [
                UIColor(white: 1, alpha: 0.0).cgColor,
                UIColor(white: 1, alpha: 1.0).cgColor,
                UIColor(white: 1, alpha: 0.42).cgColor,
                UIColor(white: 1, alpha: 0.0).cgColor
            ] as CFArray
            if let vGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: maskColors, locations: [0.0, 0.12, 0.65, 1.0]) {
                cg.drawLinearGradient(vGrad, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            cg.restoreGState()
        }
    }
}
