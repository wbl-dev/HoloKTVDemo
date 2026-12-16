import UIKit
import SceneKit
import QuartzCore
import simd

enum OpticalMirrorMode: Int, CaseIterable {
    case direct = 0         // 直视预览
    case verticalFlip = 1   // 45° 全息盒上下镜像 ↕
    case horizontalFlip = 2 // 左右镜像 ↔

    var title: String {
        switch self {
        case .direct:         return "直视"
        case .verticalFlip:   return "45°↕"
        case .horizontalFlip: return "左右↔"
        }
    }
}

enum CameraDepthPreset: Int, CaseIterable {
    case boxPopForward = 0    // 📦 盒中前跃 (专为 13×9.5×10.5cm 全息木盒调校：去后退网格、整体前推、紧凑大字强景深)
    case hyperPopOut = 1      // 🚀 极强出屏 (超近距大透视比 + 强前景跃出)
    case classicGridStage = 2 // 🏟️ 全景网格 (传统宽幅透视网格舞台，适合手持直视)

    var title: String {
        switch self {
        case .boxPopForward:    return "📦前跃"
        case .hyperPopOut:      return "🚀强出屏"
        case .classicGridStage: return "🏟️网格"
        }
    }
}

final class HoloStageSceneController {
    let scene = SCNScene()
    let song: SongData
    let simulator: MatchSimulationEngine

    private(set) var colorTheme: HoloColorTheme = .daylightCyanGold
    private(set) var depthPreset: CameraDepthPreset = .boxPopForward
    private var zMult: Float = 1.18
    private var highwayBaseZOffset: Float = 1.25

    // Thread-safe command queue from UIKit Main Thread -> SceneKit Render Thread
    private let commandLock = NSLock()
    private var pendingTheme: HoloColorTheme?
    private var pendingDepthPreset: CameraDepthPreset?
    private var pendingManualBurstCount: Int = 0
    private var pendingMirrorMode: OpticalMirrorMode?
    private var pendingStageScale: Float?
    private var pendingHorizontalFit: Float?
    private var pendingVerticalOffset: Float?
    private var pendingAutoParallax: Bool?
    private var pendingViewportSize: CGSize?

    // Optical & Box-Fit Projection State
    private let templateCamera = SCNCamera()
    private var currentMirrorMode: OpticalMirrorMode = .verticalFlip
    private var currentStageScale: Float = 0.94
    private var currentHorizontalFit: Float = 0.80   // Fits 13cm wooden box inner window horizontally without shrinking height!
    private var currentVerticalOffset: Float = -0.22 // Grounds hologram slightly lower/closer to front-bottom of 45° film
    private var autoParallaxEnabled: Bool = true
    private var currentViewportSize: CGSize = CGSize(width: 852, height: 393)
    private var solidMaterials: [SCNMaterial] = []

    // Camera & Root
    let cameraNode = SCNNode()
    private let stageRoot = SCNNode()

    // Far-ground Stage & Spotlights (Pulled forward & compacted horizontally for wooden box!)
    private let farStageNode = SCNNode()
    private let farFloorGridRoot = SCNNode()
    private let gridMaterial = SCNMaterial()
    private var eqPillarNodes: [SCNNode] = []
    private var eqPillarMaterials: [SCNMaterial] = []
    private var spotlightNodes: [SCNNode] = []
    private var spotlightMaterials: [SCNMaterial] = []
    private var celebrationFlashIntensity: Float = 0.0

    // Foreground Floating Hologram Starlight Dust (Fills front cavity volume!)
    private let foregroundDustNode = SCNNode()
    private var foregroundParticles: SCNParticleSystem?

    // Bottom Floating 3D Holographic Emitter Pedestal & Center Volumetric Resonance Sphere
    private let pedestalRoot = SCNNode()
    private let pedestalDiscMat = SCNMaterial()
    private let pedestalOuterRingMat = SCNMaterial()
    private let pedestalInnerRingMat = SCNMaterial()
    private let pedestalDiscNode = SCNNode()
    private let pedestalRingNode = SCNNode()
    private let pedestalInnerRingNode = SCNNode()
    private var pedestalParticles: SCNParticleSystem?

    private let centerCoreRoot = SCNNode()
    private let centerSphereMat = SCNMaterial()
    private let centerRimRingMat = SCNMaterial()
    private let centerInnerCrystalNode = SCNNode()
    private let centerInnerMat = SCNMaterial()
    private let centerOrbitRing1 = SCNNode()
    private let centerOrbitRing2 = SCNNode()
    private let centerOrbitMat1 = SCNMaterial()
    private let centerOrbitMat2 = SCNMaterial()
    private let centerAuraMat = SCNMaterial()

    // Mid-Foreground Forward-Arching 3D Note Capsule Highway (Shared Unit Geometries -> Zero Buffer Rebuilds!)
    private let highwayNode = SCNNode()
    private var playheadX: Float = -2.10
    private var unitsPerMs: Float = 0.00175
    private let highwayMinY: Float = 0.05
    private let highwayMaxY: Float = 2.45

    private struct NoteBarPoolItem {
        let root: SCNNode
        let unsungContainer: SCNNode
        let unsungMeshNode: SCNNode
        let unsungHaloNode: SCNNode

        let matchedContainer: SCNNode
        let matchedMeshNode: SCNNode
        let matchedCoreNode: SCNNode
        let matchedHaloNode: SCNNode
    }
    private var notePool: [NoteBarPoolItem] = []
    private let unsungMaterial = SCNMaterial()
    private let unsungHaloMaterial = SCNMaterial()
    private let matchedPerfectMaterial = SCNMaterial()
    private let matchedGreatMaterial = SCNMaterial()
    private let matchedCoreMaterial = SCNMaterial()
    private let matchedHaloMaterial = SCNMaterial()

    // Playhead 3D Portal Ring Gate & Singing Star Mascot
    private let playheadGateNode = SCNNode()
    private let portalTorusNode = SCNNode()
    private let portalTorusMat = SCNMaterial()
    private let beamMat = SCNMaterial()
    private let singerOrbRoot = SCNNode()
    private let singerCoreSphere = SCNNode()
    private let singerAuraPlaneNode = SCNNode()
    private let singerAuraMat = SCNMaterial()
    private let outerHaloRing = SCNNode()
    private let innerHaloRing = SCNNode()
    private let outerRingMat = SCNMaterial()
    private let innerRingMat = SCNMaterial()
    private var trailParticleSystem: SCNParticleSystem?

    // Foreground Pop-Forward Z-Staircase Lyrics (Unit Planes Scaled via Transform -> Zero Geometry Mutation!)
    private final class LyricSlot3D {
        let root = SCNNode()
        let backGlowNode = SCNNode()
        let unsungNode = SCNNode()
        let unsungMat = SCNMaterial()

        let sungNode = SCNNode()
        let sungMat = SCNMaterial()

        let wipeSparkNode = SCNNode()

        var boundLineIndex: Int = -999
        var boundThemeRaw: Int = -1
        var fullWidth: Float = 6.8
        var baseHeight: Float = 0.84
        var currentPos = SCNVector3(0, -0.82, 2.65)
        var currentScale: Float = 1.0
        var currentOpacity: CGFloat = 0.0
    }
    private var lyricSlots: [LyricSlot3D] = []
    private let lyricBackGlowMat = SCNMaterial()
    private var lyricCache: [Int: PreparedLyricLine] = [:]

    // Pre-vocal 3-2-1 Countdown Gems
    private let countdownRoot = SCNNode()
    private var countdownGems: [SCNNode] = []
    private let countdownMat = SCNMaterial()

    // Floating Score Capsule
    private let scorePlaneNode = SCNNode()
    private let scoreMaterial = SCNMaterial()
    private var lastRenderedCombo: Int = -1
    private var lastScoreUpdateMs: Double = -1000.0

    // Event Tracking
    private var lastUpdateTimeMs: Double = -1.0
    private var triggeredNoteIds = Set<Int>()
    private var triggeredCelebrationIds = Set<Int>()
    private var manualComboCounter: Int = 12

    // Pre-baked Assets
    private let starSprite: UIImage
    private var miniPerfectImages: [HoloColorTheme: UIImage] = [:]
    private var badgeTemplates: [HoloColorTheme: [PerfectTier: PrebakedBadgeTemplate]] = [:]

    init(song: SongData) {
        self.song = song
        self.simulator = MatchSimulationEngine(song: song)
        self.starSprite = HoloTextureFactory.makeStarParticleSprite()

        for theme in HoloColorTheme.allCases {
            miniPerfectImages[theme] = HoloTextureFactory.makeMiniNotePerfectTexture(theme: theme)
            var dict: [PerfectTier: PrebakedBadgeTemplate] = [:]
            for tier in [PerfectTier.phraseSpark, .heavenlyVoice, .hyperCombo, .hallOfFameSSS] {
                dict[tier] = HoloTextureFactory.prebakeBadgeTemplate(tier: tier, theme: theme)
            }
            badgeTemplates[theme] = dict
        }

        setupSceneAndCamera()
        setupLights()
        setupFarStage()
        setupHologramPedestalAndCenterCore()
        setupForegroundStarlightDust()
        setupNoteHighwayAndPool()
        setupPlayheadAndMascot()
        setupLyricStaircase()
        setupCountdownGems()
        setupFloatingScoreBoard()
        collectSolidMaterials()

        applyColorThemeInternal(.daylightCyanGold)
        applyDepthPresetInternal(.boxPopForward, animated: false)
    }

    private func collectSolidMaterials() {
        solidMaterials = [
            gridMaterial,
            pedestalOuterRingMat,
            pedestalInnerRingMat,
            centerSphereMat,
            centerRimRingMat,
            centerInnerMat,
            centerOrbitMat1,
            centerOrbitMat2,
            unsungMaterial,
            matchedPerfectMaterial,
            matchedGreatMaterial,
            matchedCoreMaterial,
            portalTorusMat,
            beamMat,
            outerRingMat,
            innerRingMat,
            countdownMat
        ] + eqPillarMaterials
    }

    // MARK: - Thread-Safe Public Enqueue API (Called from UIKit Main Thread)

    func enqueueColorTheme(_ theme: HoloColorTheme) {
        commandLock.lock()
        pendingTheme = theme
        commandLock.unlock()
    }

    func enqueueDepthPreset(_ preset: CameraDepthPreset) {
        commandLock.lock()
        pendingDepthPreset = preset
        commandLock.unlock()
    }

    func enqueueManualPerfectShowcase() {
        commandLock.lock()
        pendingManualBurstCount += 1
        commandLock.unlock()
    }

    func enqueueOpticalConfig(
        mirrorMode: OpticalMirrorMode,
        scale: Float,
        horizontalFit: Float? = nil,
        verticalOffset: Float? = nil,
        autoParallax: Bool? = nil
    ) {
        commandLock.lock()
        pendingMirrorMode = mirrorMode
        pendingStageScale = max(0.30, min(1.25, scale))
        if let hf = horizontalFit {
            pendingHorizontalFit = max(0.55, min(1.05, hf))
        }
        if let vo = verticalOffset {
            pendingVerticalOffset = max(-1.6, min(1.6, vo))
        }
        if let ap = autoParallax {
            pendingAutoParallax = ap
        }
        commandLock.unlock()
    }

    func enqueueViewportSize(_ size: CGSize) {
        guard size.width > 10 && size.height > 10 else { return }
        commandLock.lock()
        pendingViewportSize = size
        commandLock.unlock()
    }

    private func rebuildCameraProjection() {
        let safeW = Float(max(100.0, currentViewportSize.width))
        let safeH = Float(max(100.0, currentViewportSize.height))

        let sxSign: Float = (currentMirrorMode == .horizontalFlip) ? -1.0 : 1.0
        let sySign: Float = (currentMirrorMode == .verticalFlip) ? -1.0 : 1.0

        var proj = templateCamera.projectionTransform(withViewportSize: CGSize(width: CGFloat(safeW), height: CGFloat(safeH)))
        // Anamorphic box fit: `currentHorizontalFit` narrows horizontal span to fit the 13cm wooden box window
        // while keeping full tall vertical presence (`currentStageScale`), preventing the tiny distant postage-stamp look!
        proj.m11 *= sxSign * currentStageScale * currentHorizontalFit
        proj.m22 *= sySign * currentStageScale
        cameraNode.camera?.projectionTransform = proj

        let isMirrored = (sxSign * sySign) < 0.0
        let targetCull: SCNCullMode = isMirrored ? .front : .back
        for m in solidMaterials {
            m.cullMode = targetCull
        }
    }

    // MARK: - 3D Forward-Arching Highway Z Curve (Arches OUT toward the viewer!)

    private func highwayCurveZ(atX x: Float) -> Float {
        let isClassic = (depthPreset == .classicGridStage)
        if isClassic {
            let dx = x + 2.2
            return highwayBaseZOffset + (0.42 - 0.024 * dx * dx) * zMult
        } else {
            // Strong forward 3D amphitheater arch: notes enter from back-right (Z ≈ -1.6)
            // and surge FORWARD toward the front glass at the judgement portal (Z ≈ +1.85)!
            let dx = x + 1.35
            return highwayBaseZOffset + (0.58 - 0.068 * dx * dx) * zMult
        }
    }

    private func highwayYaw(atX x: Float) -> Float {
        let isClassic = (depthPreset == .classicGridStage)
        if isClassic {
            let dzdx = -0.048 * (x + 2.2) * zMult
            return atan(dzdx) * 0.65
        } else {
            let dzdx = -0.136 * (x + 1.35) * zMult
            return atan(dzdx) * 0.72
        }
    }

    // MARK: - Scene, HDR Bloom Camera & Lights

    private func setupSceneAndCamera() {
        // Pure pitch-black background = 100% transparent air in 45° Pepper's Ghost reflection!
        scene.background.contents = UIColor.black
        scene.rootNode.addChildNode(stageRoot)

        templateCamera.fieldOfView = 58.0
        templateCamera.zNear = 0.4
        templateCamera.zFar = 65.0

        let cam = SCNCamera()
        cam.fieldOfView = 58.0
        cam.zNear = 0.4
        cam.zFar = 65.0
        cam.wantsHDR = true
        cam.bloomIntensity = 1.05
        cam.bloomThreshold = 0.54
        cam.bloomBlurRadius = 12.0
        cam.wantsExposureAdaptation = false

        cameraNode.camera = cam
        cameraNode.position = SCNVector3(0, 0.26, 6.75)
        scene.rootNode.addChildNode(cameraNode)
    }

    private func setupLights() {
        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.color = UIColor(white: 0.38, alpha: 1.0)
        ambient.intensity = 500
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        stageRoot.addChildNode(ambientNode)

        let keyLight = SCNLight()
        keyLight.type = .omni
        keyLight.color = UIColor.white
        keyLight.intensity = 1450
        let keyNode = SCNNode()
        keyNode.light = keyLight
        keyNode.position = SCNVector3(2.4, 5.4, 7.5)
        stageRoot.addChildNode(keyNode)

        let rimLight = SCNLight()
        rimLight.type = .omni
        rimLight.color = UIColor(red: 0.40, green: 0.96, blue: 1.0, alpha: 1.0)
        rimLight.intensity = 1050
        let rimNode = SCNNode()
        rimNode.light = rimLight
        rimNode.position = SCNVector3(-4.5, 3.2, -1.5)
        stageRoot.addChildNode(rimNode)
    }

    private func applyDepthPresetInternal(_ preset: CameraDepthPreset, animated: Bool) {
        depthPreset = preset
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.35 : 0.0

        switch preset {
        case .boxPopForward:
            // Eliminates receding floor grid & pulls the entire 3D stage close to the front!
            zMult = 1.18
            highwayBaseZOffset = 1.15
            playheadX = -2.10
            unitsPerMs = 0.00175
            farFloorGridRoot.isHidden = true
            cameraNode.position = SCNVector3(0, 0.24, 6.75)
            cameraNode.eulerAngles = SCNVector3(-0.03, 0, 0)
            templateCamera.fieldOfView = 58.0

            farStageNode.position = SCNVector3(0, 0.52, -2.35)
            farStageNode.scale = SCNVector3(0.62, 0.78, 0.75)
            pedestalRoot.position = SCNVector3(0.0, -2.02, 1.08)
            pedestalRoot.eulerAngles = SCNVector3(0.22, 0, 0) // Tilted toward viewer so complete floating 3D emitter disc shines!
            pedestalRoot.scale = SCNVector3(0.68, 0.68, 0.68)

            centerCoreRoot.position = SCNVector3(0.28, 1.05, -0.10)
            scorePlaneNode.position = SCNVector3(-2.85, 2.32, 1.65)
            scorePlaneNode.scale = SCNVector3(0.84, 0.84, 1.0)

        case .hyperPopOut:
            // Maximum close-up 3D depth separation & out-of-backplate leap!
            zMult = 1.32
            highwayBaseZOffset = 1.32
            playheadX = -2.05
            unitsPerMs = 0.00172
            farFloorGridRoot.isHidden = true
            cameraNode.position = SCNVector3(0, 0.20, 6.25)
            cameraNode.eulerAngles = SCNVector3(-0.02, 0, 0)
            templateCamera.fieldOfView = 62.0

            farStageNode.position = SCNVector3(0, 0.54, -2.55)
            farStageNode.scale = SCNVector3(0.60, 0.76, 0.75)
            pedestalRoot.position = SCNVector3(0.0, -1.96, 1.28)
            pedestalRoot.eulerAngles = SCNVector3(0.24, 0, 0)
            pedestalRoot.scale = SCNVector3(0.66, 0.66, 0.66)

            centerCoreRoot.position = SCNVector3(0.26, 0.96, 0.05)
            scorePlaneNode.position = SCNVector3(-2.85, 2.32, 1.80)
            scorePlaneNode.scale = SCNVector3(0.84, 0.84, 1.0)

        case .classicGridStage:
            // Wide handheld stage with classic perspective floor grid
            zMult = 1.35
            highwayBaseZOffset = 0.0
            playheadX = -3.05
            unitsPerMs = 0.00235
            farFloorGridRoot.isHidden = false
            cameraNode.position = SCNVector3(0, 0.68, 9.5)
            cameraNode.eulerAngles = SCNVector3(-0.06, 0, 0)
            templateCamera.fieldOfView = 53.0

            farStageNode.position = SCNVector3(0, 0, -5.6 * zMult)
            farStageNode.scale = SCNVector3(1.0, 1.0, 1.0)
            pedestalRoot.position = SCNVector3(0.0, -3.22, -0.55 * zMult)
            pedestalRoot.eulerAngles = SCNVector3Zero
            pedestalRoot.scale = SCNVector3(1.0, 1.0, 1.0)

            centerCoreRoot.position = SCNVector3(0.45, 1.25, -2.45 * zMult)
            scorePlaneNode.position = SCNVector3(-4.95, 3.02, 1.35 * zMult)
            scorePlaneNode.scale = SCNVector3(1.0, 1.0, 1.0)
        }

        playheadGateNode.position.x = playheadX
        SCNTransaction.commit()
        rebuildCameraProjection()
    }

    // MARK: - Internal Color Theme Application (Runs on Render Thread)

    private func applyColorThemeInternal(_ theme: HoloColorTheme) {
        colorTheme = theme
        lyricCache.removeAll()
        lastRenderedCombo = -1
        lastScoreUpdateMs = -1000.0

        let isDaylight = (theme == .daylightCyanGold)
        cameraNode.camera?.bloomIntensity = isDaylight ? 1.02 : 1.12

        let primaryNeon = isDaylight
            ? UIColor(red: 0.0, green: 0.96, blue: 1.0, alpha: 1.0)
            : UIColor(red: 1.0, green: 0.22, blue: 0.52, alpha: 1.0)
        let secondaryGold = isDaylight
            ? UIColor(red: 1.0, green: 0.86, blue: 0.0, alpha: 1.0)
            : UIColor(red: 1.0, green: 0.72, blue: 0.25, alpha: 1.0)

        gridMaterial.emission.contents = primaryNeon
        gridMaterial.transparency = isDaylight ? 0.22 : 0.16

        for (i, mat) in eqPillarMaterials.enumerated() {
            let frac = CGFloat(i) / CGFloat(max(1, eqPillarMaterials.count - 1))
            if isDaylight {
                mat.emission.contents = (i % 2 == 0)
                    ? UIColor(red: 0.0, green: 0.95, blue: 1.0, alpha: 1.0)
                    : UIColor(red: 0.20, green: 1.0, blue: 0.72, alpha: 1.0)
                mat.transparency = 0.44
            } else {
                let hue = CGFloat(0.90 + 0.14 * abs(frac - 0.5) * 2.0).truncatingRemainder(dividingBy: 1.0)
                mat.emission.contents = UIColor(hue: hue, saturation: 0.82, brightness: 0.95, alpha: 1.0)
                mat.transparency = 0.36
            }
        }

        let beam1 = HoloTextureFactory.makeVolumetricSpotlightTexture(tint: primaryNeon)
        let beam2 = HoloTextureFactory.makeVolumetricSpotlightTexture(tint: secondaryGold)
        for (idx, mat) in spotlightMaterials.enumerated() {
            let tex = (idx % 2 == 0) ? beam1 : beam2
            mat.diffuse.contents = tex
            mat.emission.contents = tex
            mat.transparency = isDaylight ? 0.26 : 0.42
        }

        let discTex = HoloTextureFactory.makeHoloPedestalDiscTexture(primary: primaryNeon, secondary: secondaryGold)
        pedestalDiscMat.diffuse.contents = discTex
        pedestalDiscMat.emission.contents = discTex
        pedestalOuterRingMat.emission.contents = primaryNeon
        pedestalInnerRingMat.emission.contents = secondaryGold
        pedestalParticles?.particleColor = primaryNeon
        foregroundParticles?.particleColor = isDaylight ? secondaryGold : primaryNeon

        centerSphereMat.diffuse.contents = primaryNeon
        centerSphereMat.emission.contents = primaryNeon.withAlphaComponent(0.48)
        centerRimRingMat.emission.contents = primaryNeon
        centerInnerMat.diffuse.contents = UIColor.white
        centerInnerMat.emission.contents = secondaryGold
        centerOrbitMat1.emission.contents = primaryNeon
        centerOrbitMat2.emission.contents = secondaryGold

        let centerHaloTex = HoloTextureFactory.makeRadialHaloTexture(
            innerColor: primaryNeon.withAlphaComponent(0.52),
            outerColor: secondaryGold
        )
        centerAuraMat.diffuse.contents = centerHaloTex
        centerAuraMat.emission.contents = centerHaloTex

        if isDaylight {
            unsungMaterial.diffuse.contents = UIColor(red: 0.30, green: 0.97, blue: 1.0, alpha: 0.96)
            unsungMaterial.emission.contents = UIColor(red: 0.0, green: 0.85, blue: 1.0, alpha: 1.0)

            matchedPerfectMaterial.diffuse.contents = UIColor(red: 1.0, green: 0.90, blue: 0.18, alpha: 1.0)
            matchedPerfectMaterial.emission.contents = UIColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1.0)
            matchedGreatMaterial.diffuse.contents = UIColor(red: 0.20, green: 1.0, blue: 0.70, alpha: 1.0)
            matchedGreatMaterial.emission.contents = UIColor(red: 0.0, green: 0.95, blue: 0.62, alpha: 1.0)
        } else {
            unsungMaterial.diffuse.contents = UIColor(red: 0.92, green: 0.68, blue: 0.86, alpha: 0.80)
            unsungMaterial.emission.contents = UIColor(red: 0.62, green: 0.24, blue: 0.52, alpha: 1.0)

            matchedPerfectMaterial.diffuse.contents = UIColor(red: 1.0, green: 0.25, blue: 0.50, alpha: 1.0)
            matchedPerfectMaterial.emission.contents = UIColor(red: 1.0, green: 0.32, blue: 0.55, alpha: 1.0)
            matchedGreatMaterial.diffuse.contents = UIColor(red: 1.0, green: 0.50, blue: 0.28, alpha: 1.0)
            matchedGreatMaterial.emission.contents = UIColor(red: 0.95, green: 0.44, blue: 0.24, alpha: 1.0)
        }

        let uHaloTex = HoloTextureFactory.makeRadialHaloTexture(
            innerColor: primaryNeon.withAlphaComponent(isDaylight ? 0.58 : 0.38),
            outerColor: primaryNeon
        )
        unsungHaloMaterial.diffuse.contents = uHaloTex
        unsungHaloMaterial.emission.contents = uHaloTex

        let mHaloTex = HoloTextureFactory.makeRadialHaloTexture(
            innerColor: UIColor.white.withAlphaComponent(0.88),
            outerColor: isDaylight ? secondaryGold : primaryNeon
        )
        matchedHaloMaterial.diffuse.contents = mHaloTex
        matchedHaloMaterial.emission.contents = mHaloTex

        portalTorusMat.emission.contents = primaryNeon
        beamMat.emission.contents = primaryNeon
        outerRingMat.emission.contents = secondaryGold
        innerRingMat.emission.contents = primaryNeon
        trailParticleSystem?.particleColor = isDaylight ? secondaryGold : UIColor(red: 1.0, green: 0.62, blue: 0.78, alpha: 1.0)

        let mascotAuraTex = HoloTextureFactory.makeRadialHaloTexture(
            innerColor: UIColor.white.withAlphaComponent(0.90),
            outerColor: secondaryGold
        )
        singerAuraMat.diffuse.contents = mascotAuraTex
        singerAuraMat.emission.contents = mascotAuraTex

        let lyricGlowTex = HoloTextureFactory.makeRadialHaloTexture(
            innerColor: (isDaylight ? primaryNeon : secondaryGold).withAlphaComponent(0.44),
            outerColor: primaryNeon
        )
        lyricBackGlowMat.diffuse.contents = lyricGlowTex
        lyricBackGlowMat.emission.contents = lyricGlowTex

        countdownMat.emission.contents = secondaryGold
    }

    // MARK: - Layer 1: Compact Audio-Reactive Amphitheater Stage

    private func setupFarStage() {
        farStageNode.position = SCNVector3(0, 0.42, -2.35)
        stageRoot.addChildNode(farStageNode)

        // Optional floor grid (ONLY shown in `.classicGridStage`, hidden in `.boxPopForward` so nothing pushes depth backward!)
        farFloorGridRoot.position = SCNVector3(0, -3.12, 0)
        farFloorGridRoot.isHidden = true
        farStageNode.addChildNode(farFloorGridRoot)

        gridMaterial.lightingModel = .constant
        gridMaterial.diffuse.contents = UIColor.black
        gridMaterial.blendMode = .add
        gridMaterial.writesToDepthBuffer = false

        let longGeo = SCNBox(width: 0.022, height: 0.01, length: 11.0, chamferRadius: 0)
        longGeo.materials = [gridMaterial]
        for i in -8...8 {
            let n = SCNNode(geometry: longGeo)
            n.position = SCNVector3(Float(i) * 1.15, 0, 1.8)
            n.renderingOrder = -30
            farFloorGridRoot.addChildNode(n)
        }

        let transGeo = SCNBox(width: 18.5, height: 0.01, length: 0.022, chamferRadius: 0)
        transGeo.materials = [gridMaterial]
        for zIdx in 0..<9 {
            let n = SCNNode(geometry: transGeo)
            n.position = SCNVector3(0, 0, -3.2 + Float(zIdx) * 1.15)
            n.renderingOrder = -30
            farFloorGridRoot.addChildNode(n)
        }

        let pillarCount = 24
        for i in 0..<pillarCount {
            let frac = Float(i) / Float(pillarCount - 1)
            let angle = (frac - 0.5) * 1.38
            let x = sin(angle) * 7.8
            let z = -cos(angle) * 2.0 + 1.4

            let box = SCNBox(width: 0.16, height: 1.0, length: 0.16, chamferRadius: 0.04)
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = UIColor.black
            mat.blendMode = .add
            mat.writesToDepthBuffer = false
            box.materials = [mat]

            let pNode = SCNNode(geometry: box)
            pNode.pivot = SCNMatrix4MakeTranslation(0, -0.5, 0)
            pNode.position = SCNVector3(x, -2.85, z)
            pNode.renderingOrder = -25
            farStageNode.addChildNode(pNode)
            eqPillarNodes.append(pNode)
            eqPillarMaterials.append(mat)
        }

        let spotXPositions: [Float] = [-5.2, -1.9, 1.9, 5.2]
        for sx in spotXPositions {
            let plane = SCNPlane(width: 3.4, height: 8.8)
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.blendMode = .add
            mat.writesToDepthBuffer = false
            mat.isDoubleSided = true
            plane.materials = [mat]

            let sNode = SCNNode(geometry: plane)
            sNode.pivot = SCNMatrix4MakeTranslation(0, 4.4, 0)
            sNode.position = SCNVector3(sx, 4.8, -0.8)
            sNode.renderingOrder = -20
            farStageNode.addChildNode(sNode)
            spotlightNodes.append(sNode)
            spotlightMaterials.append(mat)
        }
    }

    // MARK: - Floating 3D Hologram Emitter Pedestal & Volumetric Center Crystal Sphere

    private func setupHologramPedestalAndCenterCore() {
        pedestalRoot.position = SCNVector3(0.0, -2.42, 1.05)
        stageRoot.addChildNode(pedestalRoot)

        let discPlane = SCNPlane(width: 6.8, height: 6.8)
        pedestalDiscMat.lightingModel = .constant
        pedestalDiscMat.blendMode = .add
        pedestalDiscMat.writesToDepthBuffer = false
        pedestalDiscMat.isDoubleSided = true
        pedestalDiscMat.transparency = 0.68
        discPlane.materials = [pedestalDiscMat]

        let flatDiscPlaneNode = SCNNode(geometry: discPlane)
        flatDiscPlaneNode.eulerAngles = SCNVector3(-Float.pi * 0.5, 0, 0)
        flatDiscPlaneNode.renderingOrder = -15
        pedestalDiscNode.addChildNode(flatDiscPlaneNode)
        pedestalRoot.addChildNode(pedestalDiscNode)

        let pTorus = SCNTorus(ringRadius: 2.75, pipeRadius: 0.036)
        pedestalOuterRingMat.lightingModel = .constant
        pedestalOuterRingMat.diffuse.contents = UIColor.black
        pedestalOuterRingMat.blendMode = .add
        pedestalOuterRingMat.writesToDepthBuffer = false
        pedestalOuterRingMat.transparency = 0.78
        pTorus.materials = [pedestalOuterRingMat]

        pedestalRingNode.geometry = pTorus
        pedestalRingNode.position = SCNVector3(0, 0.14, 0)
        pedestalRingNode.renderingOrder = -14
        pedestalRoot.addChildNode(pedestalRingNode)

        // Elevated second concentric 3D hologram projection ring (gives physical height to the floating emitter!)
        let pInnerTorus = SCNTorus(ringRadius: 1.85, pipeRadius: 0.028)
        pedestalInnerRingMat.lightingModel = .constant
        pedestalInnerRingMat.diffuse.contents = UIColor.black
        pedestalInnerRingMat.blendMode = .add
        pedestalInnerRingMat.writesToDepthBuffer = false
        pedestalInnerRingMat.transparency = 0.72
        pInnerTorus.materials = [pedestalInnerRingMat]

        pedestalInnerRingNode.geometry = pInnerTorus
        pedestalInnerRingNode.position = SCNVector3(0, 0.34, 0)
        pedestalInnerRingNode.renderingOrder = -13
        pedestalRoot.addChildNode(pedestalInnerRingNode)

        let motes = SCNParticleSystem()
        motes.particleImage = starSprite
        motes.birthRate = 22
        motes.particleLifeSpan = 2.2
        motes.emitterShape = SCNCylinder(radius: 2.5, height: 0.06)
        motes.emittingDirection = SCNVector3(0, 1, 0)
        motes.spreadingAngle = 12
        motes.particleVelocity = 1.25
        motes.particleVelocityVariation = 0.45
        motes.particleSize = 0.09
        motes.particleSizeVariation = 0.03
        motes.blendMode = .additive
        motes.isAffectedByGravity = false
        pedestalRoot.addParticleSystem(motes)
        self.pedestalParticles = motes

        // Volumetric 3D Center Resonance Sphere (Pulled forward into the middle of the box!)
        centerCoreRoot.position = SCNVector3(0.28, 0.95, -0.10)
        stageRoot.addChildNode(centerCoreRoot)

        let auraPlane = SCNPlane(width: 4.2, height: 4.2)
        centerAuraMat.lightingModel = .constant
        centerAuraMat.blendMode = .add
        centerAuraMat.writesToDepthBuffer = false
        centerAuraMat.isDoubleSided = true
        centerAuraMat.transparency = 0.34
        auraPlane.materials = [centerAuraMat]
        let auraNode = SCNNode(geometry: auraPlane)
        auraNode.position.z = -0.30
        auraNode.renderingOrder = -12
        centerCoreRoot.addChildNode(auraNode)

        let sphereGeo = SCNSphere(radius: 0.96)
        sphereGeo.segmentCount = 32
        centerSphereMat.lightingModel = .phong
        centerSphereMat.specular.contents = UIColor.white
        centerSphereMat.shininess = 96.0
        centerSphereMat.fresnelExponent = 3.2
        centerSphereMat.transparency = 0.28
        centerSphereMat.blendMode = .add
        centerSphereMat.writesToDepthBuffer = false
        sphereGeo.materials = [centerSphereMat]

        let sphereNode = SCNNode(geometry: sphereGeo)
        sphereNode.renderingOrder = -9
        centerCoreRoot.addChildNode(sphereNode)

        let rimGeo = SCNTorus(ringRadius: 0.96, pipeRadius: 0.028)
        centerRimRingMat.lightingModel = .constant
        centerRimRingMat.diffuse.contents = UIColor.white
        centerRimRingMat.blendMode = .add
        centerRimRingMat.writesToDepthBuffer = false
        centerRimRingMat.transparency = 0.88
        rimGeo.materials = [centerRimRingMat]
        let rimRingNode = SCNNode(geometry: rimGeo)
        rimRingNode.eulerAngles = SCNVector3(Float.pi * 0.5, 0, 0)
        rimRingNode.renderingOrder = -8
        centerCoreRoot.addChildNode(rimRingNode)

        let innerGeo = SCNSphere(radius: 0.44)
        innerGeo.segmentCount = 10
        centerInnerMat.lightingModel = .phong
        centerInnerMat.specular.contents = UIColor.white
        centerInnerMat.shininess = 100.0
        centerInnerMat.transparency = 0.82
        centerInnerMat.blendMode = .add
        centerInnerMat.writesToDepthBuffer = false
        innerGeo.materials = [centerInnerMat]

        centerInnerCrystalNode.geometry = innerGeo
        centerInnerCrystalNode.renderingOrder = -7
        centerCoreRoot.addChildNode(centerInnerCrystalNode)

        let oGeo1 = SCNTorus(ringRadius: 1.48, pipeRadius: 0.024)
        centerOrbitMat1.lightingModel = .constant
        centerOrbitMat1.diffuse.contents = UIColor.black
        centerOrbitMat1.blendMode = .add
        centerOrbitMat1.writesToDepthBuffer = false
        centerOrbitMat1.transparency = 0.78
        oGeo1.materials = [centerOrbitMat1]
        centerOrbitRing1.geometry = oGeo1
        centerOrbitRing1.eulerAngles = SCNVector3(1.12, 0.28, 0.25)
        centerOrbitRing1.renderingOrder = -6
        centerCoreRoot.addChildNode(centerOrbitRing1)

        let oGeo2 = SCNTorus(ringRadius: 1.76, pipeRadius: 0.018)
        centerOrbitMat2.lightingModel = .constant
        centerOrbitMat2.diffuse.contents = UIColor.black
        centerOrbitMat2.blendMode = .add
        centerOrbitMat2.writesToDepthBuffer = false
        centerOrbitMat2.transparency = 0.64
        oGeo2.materials = [centerOrbitMat2]
        centerOrbitRing2.geometry = oGeo2
        centerOrbitRing2.eulerAngles = SCNVector3(-0.95, -0.35, -0.32)
        centerOrbitRing2.renderingOrder = -6
        centerCoreRoot.addChildNode(centerOrbitRing2)
    }

    private func setupForegroundStarlightDust() {
        foregroundDustNode.position = SCNVector3(0, 0.0, 2.55)
        stageRoot.addChildNode(foregroundDustNode)

        let dust = SCNParticleSystem()
        dust.particleImage = starSprite
        dust.birthRate = 11
        dust.particleLifeSpan = 3.2
        dust.emitterShape = SCNBox(width: 7.5, height: 4.2, length: 2.2, chamferRadius: 0)
        dust.emittingDirection = SCNVector3(0, 0.4, 0.85)
        dust.spreadingAngle = 45
        dust.particleVelocity = 0.32
        dust.particleVelocityVariation = 0.18
        dust.particleSize = 0.085
        dust.particleSizeVariation = 0.035
        dust.blendMode = .additive
        dust.isAffectedByGravity = false
        foregroundDustNode.addParticleSystem(dust)
        self.foregroundParticles = dust
    }

    // MARK: - Layer 2: Forward-Arching 3D Note Capsule Highway (Thick Volumetric 3D Bars!)

    private func setupNoteHighwayAndPool() {
        stageRoot.addChildNode(highwayNode)

        unsungMaterial.lightingModel = .phong
        unsungMaterial.specular.contents = UIColor.white
        unsungMaterial.shininess = 88.0
        unsungMaterial.fresnelExponent = 2.4

        matchedPerfectMaterial.lightingModel = .phong
        matchedPerfectMaterial.specular.contents = UIColor.white
        matchedPerfectMaterial.shininess = 96.0
        matchedPerfectMaterial.fresnelExponent = 2.5

        matchedGreatMaterial.lightingModel = .phong
        matchedGreatMaterial.specular.contents = UIColor.white
        matchedGreatMaterial.shininess = 88.0
        matchedGreatMaterial.fresnelExponent = 2.4

        matchedCoreMaterial.lightingModel = .constant
        matchedCoreMaterial.diffuse.contents = UIColor.white
        matchedCoreMaterial.emission.contents = UIColor.white
        matchedCoreMaterial.blendMode = .add
        matchedCoreMaterial.writesToDepthBuffer = false

        unsungHaloMaterial.lightingModel = .constant
        unsungHaloMaterial.blendMode = .add
        unsungHaloMaterial.writesToDepthBuffer = false
        unsungHaloMaterial.isDoubleSided = true
        unsungHaloMaterial.transparency = 0.58

        matchedHaloMaterial.lightingModel = .constant
        matchedHaloMaterial.blendMode = .add
        matchedHaloMaterial.writesToDepthBuffer = false
        matchedHaloMaterial.isDoubleSided = true
        matchedHaloMaterial.transparency = 0.86

        // Bolder, thicker 3D capsules (`length = 0.52 / 0.68`) so side bevels gleam with 3D depth during stage parallax!
        let sharedUnsungBox = SCNBox(width: 1.0, height: 0.25, length: 0.50, chamferRadius: 0.09)
        sharedUnsungBox.chamferSegmentCount = 3
        sharedUnsungBox.materials = [unsungMaterial]

        let sharedUnsungHaloPlane = SCNPlane(width: 1.0, height: 0.80)
        sharedUnsungHaloPlane.materials = [unsungHaloMaterial]

        let sharedMatchedPerfBox = SCNBox(width: 1.0, height: 0.34, length: 0.66, chamferRadius: 0.12)
        sharedMatchedPerfBox.chamferSegmentCount = 3
        sharedMatchedPerfBox.materials = [matchedPerfectMaterial]

        let sharedCoreBox = SCNBox(width: 1.0, height: 0.12, length: 0.22, chamferRadius: 0.04)
        sharedCoreBox.chamferSegmentCount = 2
        sharedCoreBox.materials = [matchedCoreMaterial]

        let sharedMatchedHaloPlane = SCNPlane(width: 1.0, height: 1.12)
        sharedMatchedHaloPlane.materials = [matchedHaloMaterial]

        for _ in 0..<36 {
            let root = SCNNode()
            root.isHidden = true

            let uContainer = SCNNode()
            let uMesh = SCNNode(geometry: sharedUnsungBox)
            uMesh.renderingOrder = 3
            let uHalo = SCNNode(geometry: sharedUnsungHaloPlane)
            uHalo.position.z = -0.05
            uHalo.renderingOrder = 2
            uContainer.addChildNode(uMesh)
            uContainer.addChildNode(uHalo)

            let mContainer = SCNNode()
            mContainer.position.z = 0.10
            let mMesh = SCNNode(geometry: sharedMatchedPerfBox)
            mMesh.renderingOrder = 5
            let mCore = SCNNode(geometry: sharedCoreBox)
            mCore.position.z = 0.24
            mCore.renderingOrder = 6
            let mHalo = SCNNode(geometry: sharedMatchedHaloPlane)
            mHalo.position.z = -0.04
            mHalo.renderingOrder = 4
            mContainer.addChildNode(mMesh)
            mContainer.addChildNode(mCore)
            mContainer.addChildNode(mHalo)

            root.addChildNode(uContainer)
            root.addChildNode(mContainer)
            highwayNode.addChildNode(root)

            notePool.append(NoteBarPoolItem(
                root: root,
                unsungContainer: uContainer,
                unsungMeshNode: uMesh,
                unsungHaloNode: uHalo,
                matchedContainer: mContainer,
                matchedMeshNode: mMesh,
                matchedCoreNode: mCore,
                matchedHaloNode: mHalo
            ))
        }
    }

    // MARK: - Layer 3: Foreground 3D Portal Ring Judgement Gate & Singing Mascot

    private func setupPlayheadAndMascot() {
        let gateZ = highwayCurveZ(atX: playheadX)
        playheadGateNode.position = SCNVector3(playheadX, 0, gateZ)
        stageRoot.addChildNode(playheadGateNode)

        let beamCyl = SCNCylinder(radius: 0.028, height: CGFloat(highwayMaxY - highwayMinY + 0.95))
        beamMat.lightingModel = .constant
        beamMat.diffuse.contents = UIColor.white
        beamMat.blendMode = .add
        beamMat.writesToDepthBuffer = false
        beamMat.transparency = 0.76
        beamCyl.materials = [beamMat]

        let beamNode = SCNNode(geometry: beamCyl)
        beamNode.position = SCNVector3(0, (highwayMinY + highwayMaxY) * 0.5, 0)
        beamNode.renderingOrder = 8
        playheadGateNode.addChildNode(beamNode)

        let portalGeo = SCNTorus(ringRadius: 0.58, pipeRadius: 0.028)
        portalTorusMat.lightingModel = .phong
        portalTorusMat.diffuse.contents = UIColor.white
        portalTorusMat.specular.contents = UIColor.white
        portalTorusMat.shininess = 90.0
        portalGeo.materials = [portalTorusMat]

        portalTorusNode.geometry = portalGeo
        portalTorusNode.eulerAngles = SCNVector3(0, 0, Float.pi * 0.5)
        portalTorusNode.position = SCNVector3(0, 1.3, 0)
        portalTorusNode.renderingOrder = 9
        playheadGateNode.addChildNode(portalTorusNode)

        singerOrbRoot.position = SCNVector3(playheadX, 1.3, gateZ + 0.22)
        stageRoot.addChildNode(singerOrbRoot)

        let auraPlane = SCNPlane(width: 1.65, height: 1.65)
        singerAuraMat.lightingModel = .constant
        singerAuraMat.blendMode = .add
        singerAuraMat.writesToDepthBuffer = false
        singerAuraMat.isDoubleSided = true
        auraPlane.materials = [singerAuraMat]
        singerAuraPlaneNode.geometry = auraPlane
        singerAuraPlaneNode.position.z = -0.05
        singerAuraPlaneNode.renderingOrder = 11
        singerOrbRoot.addChildNode(singerAuraPlaneNode)

        let coreGeo = SCNSphere(radius: 0.22)
        coreGeo.segmentCount = 20
        let coreMat = SCNMaterial()
        coreMat.lightingModel = .constant
        coreMat.diffuse.contents = UIColor.white
        coreMat.emission.contents = UIColor.white
        coreMat.isDoubleSided = true
        coreGeo.materials = [coreMat]
        singerCoreSphere.geometry = coreGeo
        singerCoreSphere.renderingOrder = 12
        singerOrbRoot.addChildNode(singerCoreSphere)

        let hatCone = SCNCone(topRadius: 0.015, bottomRadius: 0.125, height: 0.25)
        let hatMat = SCNMaterial()
        hatMat.lightingModel = .phong
        hatMat.diffuse.contents = UIColor(red: 1.0, green: 0.22, blue: 0.40, alpha: 1.0)
        hatMat.emission.contents = UIColor(red: 0.90, green: 0.18, blue: 0.35, alpha: 1.0)
        hatMat.specular.contents = UIColor.white
        hatMat.isDoubleSided = true
        hatCone.materials = [hatMat]
        let hatNode = SCNNode(geometry: hatCone)
        hatNode.position = SCNVector3(-0.04, 0.27, 0)
        hatNode.eulerAngles = SCNVector3(0, 0, 0.22)
        singerOrbRoot.addChildNode(hatNode)

        let pomGeo = SCNSphere(radius: 0.052)
        pomGeo.segmentCount = 12
        let pomMat = SCNMaterial()
        pomMat.lightingModel = .constant
        pomMat.emission.contents = UIColor(red: 1.0, green: 0.94, blue: 0.45, alpha: 1.0)
        pomMat.isDoubleSided = true
        pomGeo.materials = [pomMat]
        let pomNode = SCNNode(geometry: pomGeo)
        pomNode.position = SCNVector3(0, 0.135, 0)
        hatNode.addChildNode(pomNode)

        let ringGeo1 = SCNTorus(ringRadius: 0.39, pipeRadius: 0.022)
        outerRingMat.lightingModel = .constant
        outerRingMat.blendMode = .add
        ringGeo1.materials = [outerRingMat]
        outerHaloRing.geometry = ringGeo1
        outerHaloRing.eulerAngles = SCNVector3(0.85, 0.3, 0)
        outerHaloRing.renderingOrder = 13
        singerOrbRoot.addChildNode(outerHaloRing)

        let ringGeo2 = SCNTorus(ringRadius: 0.30, pipeRadius: 0.017)
        innerRingMat.lightingModel = .constant
        innerRingMat.blendMode = .add
        ringGeo2.materials = [innerRingMat]
        innerHaloRing.geometry = ringGeo2
        innerHaloRing.eulerAngles = SCNVector3(-0.7, 0, 0.6)
        innerHaloRing.renderingOrder = 13
        singerOrbRoot.addChildNode(innerHaloRing)

        let trail = SCNParticleSystem()
        trail.particleImage = starSprite
        trail.birthRate = 48
        trail.particleLifeSpan = 0.80
        trail.particleLifeSpanVariation = 0.20
        trail.emittingDirection = SCNVector3(-1.0, 0.08, 0.26)
        trail.spreadingAngle = 34
        trail.particleVelocity = 2.6
        trail.particleVelocityVariation = 0.8
        trail.particleSize = 0.11
        trail.particleSizeVariation = 0.04
        trail.particleColorVariation = SCNVector4(0.10, 0.18, 0.18, 0)
        trail.blendMode = .additive
        trail.isAffectedByGravity = false
        singerOrbRoot.addParticleSystem(trail)
        self.trailParticleSystem = trail
    }

    // MARK: - Layer 4: Foreground Pop-Forward Z-Staircase Lyrics

    private func setupLyricStaircase() {
        lyricBackGlowMat.lightingModel = .constant
        lyricBackGlowMat.blendMode = .add
        lyricBackGlowMat.writesToDepthBuffer = false
        lyricBackGlowMat.isDoubleSided = true
        lyricBackGlowMat.transparency = 0.28

        let sharedBackGlowPlane = SCNPlane(width: 1.0, height: 1.0)
        sharedBackGlowPlane.materials = [lyricBackGlowMat]

        let sparkPlane = SCNPlane(width: 0.26, height: 0.26)
        let sparkMat = SCNMaterial()
        sparkMat.lightingModel = .constant
        sparkMat.diffuse.contents = starSprite
        sparkMat.emission.contents = UIColor(red: 1.0, green: 0.92, blue: 0.45, alpha: 1.0)
        sparkMat.transparency = 0.80
        sparkMat.blendMode = .add
        sparkMat.writesToDepthBuffer = false
        sparkMat.isDoubleSided = true
        sparkPlane.materials = [sparkMat]

        for _ in 0..<4 {
            let slot = LyricSlot3D()

            slot.backGlowNode.geometry = sharedBackGlowPlane
            slot.backGlowNode.position.z = -0.15
            slot.backGlowNode.renderingOrder = 20

            let uUnitPlane = SCNPlane(width: 1.0, height: 1.0)
            slot.unsungMat.lightingModel = .constant
            slot.unsungMat.writesToDepthBuffer = false
            slot.unsungMat.isDoubleSided = true
            uUnitPlane.materials = [slot.unsungMat]
            slot.unsungNode.geometry = uUnitPlane
            slot.unsungNode.renderingOrder = 22

            let sUnitPlane = SCNPlane(width: 1.0, height: 1.0)
            slot.sungMat.lightingModel = .constant
            slot.sungMat.writesToDepthBuffer = false
            slot.sungMat.isDoubleSided = true
            sUnitPlane.materials = [slot.sungMat]
            slot.sungNode.geometry = sUnitPlane
            slot.sungNode.position.z = 0.03
            slot.sungNode.renderingOrder = 24

            slot.wipeSparkNode.geometry = sparkPlane
            slot.wipeSparkNode.position.z = 0.07
            slot.wipeSparkNode.renderingOrder = 26
            slot.wipeSparkNode.isHidden = true

            slot.root.addChildNode(slot.backGlowNode)
            slot.root.addChildNode(slot.unsungNode)
            slot.root.addChildNode(slot.sungNode)
            slot.root.addChildNode(slot.wipeSparkNode)
            slot.root.opacity = 0.0
            stageRoot.addChildNode(slot.root)
            lyricSlots.append(slot)
        }
    }

    private func preparedLine(for index: Int) -> PreparedLyricLine? {
        guard index >= 0 && index < song.lines.count else { return nil }
        if let cached = lyricCache[index] {
            return cached
        }
        let built = HoloTextureFactory.prepareLyricLine(song.lines[index], theme: colorTheme)
        lyricCache[index] = built
        return built
    }

    // MARK: - Countdown & Score Board

    private func setupCountdownGems() {
        countdownRoot.position = SCNVector3(-1.8, -0.25, 2.5)
        countdownRoot.isHidden = true
        stageRoot.addChildNode(countdownRoot)

        countdownMat.lightingModel = .constant
        countdownMat.diffuse.contents = UIColor.white
        let sharedGem = SCNSphere(radius: 0.12)
        sharedGem.segmentCount = 16
        sharedGem.materials = [countdownMat]

        for i in 0..<3 {
            let node = SCNNode(geometry: sharedGem)
            node.position = SCNVector3(Float(i) * 0.44, 0, 0)
            node.renderingOrder = 28
            countdownRoot.addChildNode(node)
            countdownGems.append(node)
        }
    }

    private func setupFloatingScoreBoard() {
        let plane = SCNPlane(width: 2.75, height: 0.58)
        scoreMaterial.lightingModel = .constant
        scoreMaterial.writesToDepthBuffer = false
        scoreMaterial.isDoubleSided = true
        let initialTex = HoloTextureFactory.makeScoreBoardTexture(score: 0, combo: 0, theme: colorTheme)
        scoreMaterial.diffuse.contents = initialTex
        scoreMaterial.emission.contents = initialTex
        plane.materials = [scoreMaterial]

        scorePlaneNode.geometry = plane
        scorePlaneNode.position = SCNVector3(-2.95, 2.38, 1.65)
        scorePlaneNode.renderingOrder = 30
        stageRoot.addChildNode(scorePlaneNode)
    }

    // MARK: - Render-Thread Frame Update (Called Exclusively via SCNSceneRendererDelegate!)

    func updateOnRenderThread(
        timeMs: Double,
        spectrum: (bass: Float, mid: Float, high: Float)
    ) {
        commandLock.lock()
        let themeToApply = pendingTheme
        let depthToApply = pendingDepthPreset
        let manualBursts = pendingManualBurstCount
        let mirrorToApply = pendingMirrorMode
        let scaleToApply = pendingStageScale
        let hFitToApply = pendingHorizontalFit
        let vOffToApply = pendingVerticalOffset
        let parallaxToApply = pendingAutoParallax
        let viewportToApply = pendingViewportSize
        pendingTheme = nil
        pendingDepthPreset = nil
        pendingManualBurstCount = 0
        pendingMirrorMode = nil
        pendingStageScale = nil
        pendingHorizontalFit = nil
        pendingVerticalOffset = nil
        pendingAutoParallax = nil
        pendingViewportSize = nil
        commandLock.unlock()

        var needsProjectionUpdate = false
        if let vp = viewportToApply, vp != currentViewportSize {
            currentViewportSize = vp
            needsProjectionUpdate = true
        }
        if let m = mirrorToApply {
            currentMirrorMode = m
            needsProjectionUpdate = true
        }
        if let sc = scaleToApply {
            currentStageScale = sc
            needsProjectionUpdate = true
        }
        if let hf = hFitToApply {
            currentHorizontalFit = hf
            needsProjectionUpdate = true
        }
        if let vo = vOffToApply {
            currentVerticalOffset = vo
        }
        if let ap = parallaxToApply {
            autoParallaxEnabled = ap
        }

        if let t = themeToApply {
            applyColorThemeInternal(t)
        }
        if let d = depthToApply {
            applyDepthPresetInternal(d, animated: true)
            needsProjectionUpdate = false
        }
        if needsProjectionUpdate {
            rebuildCameraProjection()
        }
        if manualBursts > 0 {
            triggerManualPerfectShowcaseInternal()
        }

        if lastUpdateTimeMs < 0 || timeMs < lastUpdateTimeMs - 150.0 || timeMs - lastUpdateTimeMs > 1500.0 {
            triggeredNoteIds.removeAll()
            triggeredCelebrationIds.removeAll()
            for note in song.notes where note.endMs < timeMs - 80.0 {
                triggeredNoteIds.insert(note.id)
            }
            for ev in song.celebrations where ev.triggerMs < timeMs - 80.0 {
                triggeredCelebrationIds.insert(ev.id)
            }
        }
        lastUpdateTimeMs = timeMs

        let tSec = Float(timeMs * 0.001)
        let hostSec = Float(CACurrentMediaTime())
        celebrationFlashIntensity = max(0.0, celebrationFlashIntensity - 0.032)

        // Vertical grounding + gentle 3D motion-parallax breathing:
        // Continuously reveals true multi-plane 3D separation inside the 45° wooden box so it NEVER flattens onto the back wall!
        stageRoot.position.y = currentVerticalOffset
        if autoParallaxEnabled && depthPreset != .classicGridStage {
            let ampYaw: Float = (depthPreset == .hyperPopOut) ? 0.145 : 0.105
            stageRoot.eulerAngles.y = sin(hostSec * 0.68) * ampYaw
            stageRoot.eulerAngles.x = 0.035 + cos(hostSec * 0.46) * 0.028
        } else {
            stageRoot.eulerAngles = SCNVector3Zero
        }

        updateFarStageAndVolumetricCore(tSec: tSec, spectrum: spectrum)
        updateNoteHighway(timeMs: timeMs)
        updateMascotAndNoteBursts(timeMs: timeMs, tSec: tSec)
        updateLyricStaircase(timeMs: timeMs, tSec: tSec)
        updateCountdown(timeMs: timeMs)
        updateCelebrationTimeline(timeMs: timeMs)
        updateScoreDisplay(timeMs: timeMs)
    }

    private func pitchToWorldY(_ midi: Double) -> Float {
        let lo = Double(song.minMidi)
        let hi = Double(max(song.minMidi + 1, song.maxMidi))
        let norm = Float(max(0.0, min(1.0, (midi - lo) / (hi - lo))))
        return highwayMinY + norm * (highwayMaxY - highwayMinY)
    }

    private func updateFarStageAndVolumetricCore(tSec: Float, spectrum: (bass: Float, mid: Float, high: Float)) {
        let count = eqPillarNodes.count
        for (i, pNode) in eqPillarNodes.enumerated() {
            let centerDist = abs(Float(i) / Float(max(1, count - 1)) - 0.5) * 2.0
            let wave = 0.5 + 0.5 * sin(tSec * 6.5 + Float(i) * 0.55)
            let energy = spectrum.bass * (1.0 - centerDist * 0.5) + spectrum.high * centerDist + celebrationFlashIntensity * 0.85
            let targetH = max(0.18, (0.38 + energy * 2.35 * wave))
            pNode.scale = SCNVector3(1.0, targetH, 1.0)
        }

        for (idx, sNode) in spotlightNodes.enumerated() {
            let phase = tSec * 0.85 + Float(idx) * 1.4
            let swayZ = sin(phase) * (0.22 + celebrationFlashIntensity * 0.16)
            let swayX = cos(phase * 0.7) * 0.10
            sNode.eulerAngles = SCNVector3(swayX, 0, swayZ)
        }

        pedestalDiscNode.eulerAngles.y = tSec * 0.30
        pedestalRingNode.eulerAngles.y = -tSec * 0.48
        pedestalInnerRingNode.eulerAngles.y = tSec * 0.62
        let ringPulse = 1.0 + spectrum.bass * 0.10
        pedestalRingNode.scale = SCNVector3(ringPulse, 1.0, ringPulse)
        pedestalInnerRingNode.scale = SCNVector3(2.0 - ringPulse * 0.96, 1.0, 2.0 - ringPulse * 0.96)

        let sphereBeatScale = 0.96 + spectrum.bass * 0.25 + celebrationFlashIntensity * 0.22
        centerCoreRoot.scale = SCNVector3(sphereBeatScale, sphereBeatScale, sphereBeatScale)
        centerInnerCrystalNode.eulerAngles = SCNVector3(tSec * 0.9, tSec * 1.35, tSec * 0.5)
        centerOrbitRing1.eulerAngles = SCNVector3(1.12 + sin(tSec * 0.7) * 0.18, tSec * 0.88, 0.25)
        centerOrbitRing2.eulerAngles = SCNVector3(-0.95 + cos(tSec * 0.6) * 0.18, -tSec * 0.74, -0.32)
    }

    private func updateNoteHighway(timeMs: Double) {
        let isClassic = (depthPreset == .classicGridStage)
        let visibleStartMs = timeMs - (isClassic ? 1900.0 : 1450.0)
        let visibleEndMs = timeMs + (isClassic ? 4800.0 : 3950.0)
        let leftLimit: Float = isClassic ? -7.6 : -4.55
        let rightLimit: Float = isClassic ? 8.4 : 4.85

        var poolIdx = 0
        for note in song.notes {
            if note.endMs < visibleStartMs { continue }
            if note.startMs > visibleEndMs { break }
            guard poolIdx < notePool.count else { break }

            let item = notePool[poolIdx]
            poolIdx += 1

            let leftX = playheadX + Float(note.startMs - timeMs) * unitsPerMs
            let rightX = playheadX + Float(note.endMs - timeMs) * unitsPerMs
            let midX = (leftX + rightX) * 0.5
            let y = pitchToWorldY(Double(note.midiPitch))
            let curveZ = highwayCurveZ(atX: midX)
            let yaw = highwayYaw(atX: midX)

            let fadeLeft = max(0.0, min(1.0, (leftX - leftLimit) / 1.15))
            let fadeRight = max(0.0, min(1.0, (rightLimit - leftX) / 1.25))
            let alpha = CGFloat(min(fadeLeft, fadeRight))

            item.root.isHidden = alpha <= 0.02
            item.root.opacity = alpha
            item.root.position = SCNVector3(0, y, curveZ)

            if leftX >= playheadX {
                let w = max(0.18, rightX - leftX)
                item.unsungContainer.isHidden = false
                item.unsungContainer.position.x = midX
                item.unsungContainer.eulerAngles.y = yaw
                item.unsungMeshNode.scale = SCNVector3(w, 1.0, 1.0)
                item.unsungHaloNode.scale = SCNVector3(w + 0.65, 1.0, 1.0)
                item.matchedContainer.isHidden = true
            } else if rightX <= playheadX {
                let w = max(0.18, rightX - leftX)
                item.unsungContainer.isHidden = true
                item.matchedContainer.isHidden = false
                item.matchedContainer.position.x = midX
                item.matchedContainer.eulerAngles.y = yaw
                item.matchedContainer.scale = SCNVector3(1.0, 1.0, 1.0)
                item.matchedMeshNode.scale = SCNVector3(w, 1.0, 1.0)
                item.matchedCoreNode.scale = SCNVector3(max(0.10, w - 0.12), 1.0, 1.0)
                item.matchedHaloNode.scale = SCNVector3(w + 0.95, 1.0, 1.0)
            } else {
                let matchedW = max(0.10, playheadX - leftX)
                let unsungW = max(0.10, rightX - playheadX)

                item.matchedContainer.isHidden = false
                item.matchedContainer.position.x = (leftX + playheadX) * 0.5
                item.matchedContainer.eulerAngles.y = highwayYaw(atX: (leftX + playheadX) * 0.5)
                item.matchedContainer.scale = SCNVector3(1.0, 1.20, 1.22)
                item.matchedMeshNode.scale = SCNVector3(matchedW, 1.0, 1.0)
                item.matchedCoreNode.scale = SCNVector3(max(0.06, matchedW - 0.08), 1.0, 1.0)
                item.matchedHaloNode.scale = SCNVector3(matchedW + 1.05, 1.0, 1.0)

                item.unsungContainer.isHidden = false
                item.unsungContainer.position.x = (playheadX + rightX) * 0.5
                item.unsungContainer.eulerAngles.y = highwayYaw(atX: (playheadX + rightX) * 0.5)
                item.unsungMeshNode.scale = SCNVector3(unsungW, 1.0, 1.0)
                item.unsungHaloNode.scale = SCNVector3(unsungW + 0.65, 1.0, 1.0)
            }
        }

        if poolIdx < notePool.count {
            for i in poolIdx..<notePool.count {
                notePool[i].root.isHidden = true
            }
        }
    }

    private func updateMascotAndNoteBursts(timeMs: Double, tSec: Float) {
        let state = simulator.singerState(at: timeMs)
        let targetY = pitchToWorldY(state.midi)
        let gateZ = highwayCurveZ(atX: playheadX)

        playheadGateNode.position = SCNVector3(playheadX, 0, gateZ)
        let curY = singerOrbRoot.position.y
        let smoothedY = curY + (targetY - curY) * 0.38
        singerOrbRoot.position = SCNVector3(playheadX, smoothedY, gateZ + 0.22)

        portalTorusNode.position.y = smoothedY
        portalTorusNode.eulerAngles = SCNVector3(sin(tSec * 2.0) * 0.25, 0.52, Float.pi * 0.5)

        let spinSpeed: Float = state.isSinging ? 4.4 : 1.5
        outerHaloRing.eulerAngles.y = tSec * spinSpeed
        outerHaloRing.eulerAngles.x = 0.85 + sin(tSec * 2.5) * 0.22
        innerHaloRing.eulerAngles.z = -tSec * (spinSpeed * 1.3)

        let scalePulse: Float = state.isSinging ? (1.16 + 0.08 * sin(tSec * 16.0)) : 0.94
        singerCoreSphere.scale = SCNVector3(scalePulse, scalePulse, scalePulse)
        let auraPulse: Float = state.isSinging ? (1.25 + 0.14 * sin(tSec * 12.0)) : 0.74
        singerAuraPlaneNode.scale = SCNVector3(auraPulse, auraPulse, 1.0)
        trailParticleSystem?.birthRate = state.isSinging ? 65 : 16

        for note in song.notes {
            if note.endMs <= timeMs && note.endMs >= timeMs - 95.0 {
                if !triggeredNoteIds.contains(note.id) {
                    triggeredNoteIds.insert(note.id)
                    if note.triggersNoteBurst || (simulator.highDensityPerfectMode && note.isPerfectHit && note.durationMs >= 320.0) {
                        let burstY = pitchToWorldY(Double(note.midiPitch))
                        spawnPerNotePerfectBurst(atY: burstY)
                    }
                }
            }
            if note.startMs > timeMs { break }
        }
    }

    private func updateLyricStaircase(timeMs: Double, tSec: Float) {
        guard !song.lines.isEmpty else { return }

        var focusIdx = 0
        for (i, line) in song.lines.enumerated() {
            if timeMs < line.endMs + 240.0 {
                focusIdx = i
                break
            }
            focusIdx = i
        }

        let visibleIndices = [focusIdx - 1, focusIdx, focusIdx + 1, focusIdx + 2]
        let isBoxMode = (depthPreset != .classicGridStage)

        for (slotIdx, lineIdx) in visibleIndices.enumerated() {
            let slot = lyricSlots[slotIdx]
            guard let prepared = preparedLine(for: lineIdx) else {
                slot.root.opacity = 0.0
                continue
            }
            let line = song.lines[lineIdx]

            let maxW: Float = isBoxMode ? 7.35 : 11.4
            let targetBaseH: Float = isBoxMode ? 0.84 : 0.78
            if slot.boundLineIndex != lineIdx || slot.boundThemeRaw != colorTheme.rawValue || abs(slot.baseHeight - targetBaseH) > 0.25 {
                slot.boundLineIndex = lineIdx
                slot.boundThemeRaw = colorTheme.rawValue
                let rawW = targetBaseH * Float(prepared.aspectRatio)
                let clampedW = min(maxW, rawW)
                let adjustedH = targetBaseH * (clampedW / max(0.1, rawW))

                slot.fullWidth = clampedW
                slot.baseHeight = adjustedH
                slot.backGlowNode.scale = SCNVector3(clampedW + 1.5, adjustedH * 2.1, 1.0)
                slot.unsungNode.scale = SCNVector3(clampedW, adjustedH, 1.0)
                slot.unsungMat.diffuse.contents = prepared.unsungImage
                slot.unsungMat.emission.contents = prepared.unsungImage

                slot.sungMat.diffuse.contents = prepared.sungImage
                slot.sungMat.emission.contents = prepared.sungImage
            }

            let rel = lineIdx - focusIdx
            let targetPos: SCNVector3
            let targetScale: Float
            let targetOpacity: CGFloat

            switch rel {
            case -1:
                targetPos = SCNVector3(0, -0.08, isBoxMode ? 3.05 : (2.75 * zMult))
                targetScale = 0.94
                targetOpacity = 0.0
                slot.backGlowNode.isHidden = true
            case 0:
                // Hero foreground lyric hovers right near the front of the camera (`Z = +2.65`, huge forward presence!)
                let subtleFloat = sin(tSec * 2.4) * 0.025
                targetPos = SCNVector3(0, (isBoxMode ? -0.82 : -0.92) + subtleFloat, isBoxMode ? (2.32 * zMult) : (2.30 * zMult))
                targetScale = isBoxMode ? 0.98 : 1.02
                targetOpacity = 1.0
                slot.backGlowNode.isHidden = false
            case 1:
                targetPos = SCNVector3(0, isBoxMode ? -1.74 : -2.06, isBoxMode ? (1.15 * zMult) : (0.55 * zMult))
                targetScale = 0.78
                targetOpacity = 0.78
                slot.backGlowNode.isHidden = true
            default:
                targetPos = SCNVector3(0, isBoxMode ? -2.46 : -3.00, isBoxMode ? (0.05 * zMult) : (-1.05 * zMult))
                targetScale = 0.64
                targetOpacity = 0.38
                slot.backGlowNode.isHidden = true
            }

            let lerpFactor: Float = 0.18
            slot.currentPos = SCNVector3(
                slot.currentPos.x + (targetPos.x - slot.currentPos.x) * lerpFactor,
                slot.currentPos.y + (targetPos.y - slot.currentPos.y) * lerpFactor,
                slot.currentPos.z + (targetPos.z - slot.currentPos.z) * lerpFactor
            )
            slot.currentScale += (targetScale - slot.currentScale) * lerpFactor
            slot.currentOpacity += (targetOpacity - slot.currentOpacity) * CGFloat(lerpFactor)

            slot.root.position = slot.currentPos
            slot.root.scale = SCNVector3(slot.currentScale, slot.currentScale, 1.0)
            slot.root.opacity = slot.currentOpacity

            let wipeFrac: Float
            if rel < 0 {
                wipeFrac = 1.0
            } else if rel == 0 {
                wipeFrac = Float(prepared.wipeFraction(at: timeMs, line: line))
            } else {
                wipeFrac = 0.0
            }

            if wipeFrac <= 0.002 {
                slot.sungNode.isHidden = true
                slot.wipeSparkNode.isHidden = true
            } else {
                slot.sungNode.isHidden = false
                let w = max(0.01, slot.fullWidth * wipeFrac)
                slot.sungNode.scale = SCNVector3(w, slot.baseHeight, 1.0)
                slot.sungNode.position.x = -slot.fullWidth * 0.5 + w * 0.5
                let uvScale = SCNMatrix4MakeScale(wipeFrac, 1.0, 1.0)
                slot.sungMat.diffuse.contentsTransform = uvScale
                slot.sungMat.emission.contentsTransform = uvScale

                if rel == 0 && timeMs >= line.startMs && timeMs <= line.endMs {
                    slot.wipeSparkNode.isHidden = false
                    slot.wipeSparkNode.position.x = -slot.fullWidth * 0.5 + w
                    let pulse = 0.85 + 0.30 * sin(tSec * 18.0)
                    slot.wipeSparkNode.scale = SCNVector3(pulse, pulse, 1.0)
                } else {
                    slot.wipeSparkNode.isHidden = true
                }
            }
        }
    }

    private func updateCountdown(timeMs: Double) {
        let entrances: [Double] = [18699.0, 151189.0]
        var activeEntrance: Double? = nil
        for ent in entrances {
            if timeMs >= ent - 3000.0 && timeMs < ent - 80.0 {
                activeEntrance = ent
                break
            }
        }

        guard let targetMs = activeEntrance else {
            countdownRoot.isHidden = true
            return
        }

        countdownRoot.isHidden = false
        countdownRoot.position = SCNVector3(playheadX + 0.35, -0.25, 2.25 * zMult)
        let remainSec = (targetMs - timeMs) / 1000.0
        let litCount = 3 - Int(remainSec)
        for (i, gem) in countdownGems.enumerated() {
            let isLit = i <= litCount
            gem.opacity = isLit ? 1.0 : 0.22
            let sc: Float = isLit ? 1.25 : 0.75
            gem.scale = SCNVector3(sc, sc, sc)
        }
    }

    private func updateCelebrationTimeline(timeMs: Double) {
        for ev in song.celebrations {
            if ev.triggerMs <= timeMs && ev.triggerMs >= timeMs - 140.0 {
                if !triggeredCelebrationIds.contains(ev.id) {
                    triggeredCelebrationIds.insert(ev.id)
                    let (_, combo) = simulator.scoreAndCombo(at: timeMs)
                    spawnPerfectCelebration(
                        tier: ev.tier,
                        scoreGain: ev.scoreGain,
                        combo: max(2, combo),
                        spawnBalloons: ev.spawnBalloons,
                        spotlightFlare: ev.spawnSpotlightFlare
                    )
                }
            }
            if ev.triggerMs > timeMs { break }
        }
    }

    private func updateScoreDisplay(timeMs: Double) {
        let (score, combo) = simulator.scoreAndCombo(at: timeMs)
        if combo != lastRenderedCombo || abs(timeMs - lastScoreUpdateMs) >= 250.0 {
            lastRenderedCombo = combo
            lastScoreUpdateMs = timeMs
            let tex = HoloTextureFactory.makeScoreBoardTexture(score: score, combo: combo, theme: colorTheme)
            scoreMaterial.diffuse.contents = tex
            scoreMaterial.emission.contents = tex
        }
    }

    // MARK: - Pre-baked GPU-Safe 3D "完美 Match" Spawners!

    private func triggerManualPerfectShowcaseInternal() {
        manualComboCounter += 3
        let tiers: [PerfectTier] = [.heavenlyVoice, .hallOfFameSSS, .hyperCombo]
        let chosen = tiers[manualComboCounter % tiers.count]
        spawnPerfectCelebration(
            tier: chosen,
            scoreGain: 100,
            combo: manualComboCounter,
            spawnBalloons: true,
            spotlightFlare: true
        )
        spawnPerNotePerfectBurst(atY: singerOrbRoot.position.y)
    }

    private func spawnPerNotePerfectBurst(atY y: Float) {
        let gateZ = highwayCurveZ(atX: playheadX)
        let pos = SCNVector3(playheadX, y, gateZ + 0.28)

        let ringGeo = SCNTorus(ringRadius: 0.26, pipeRadius: 0.022)
        let ringMat = SCNMaterial()
        ringMat.lightingModel = .constant
        ringMat.diffuse.contents = UIColor.black
        ringMat.emission.contents = (colorTheme == .daylightCyanGold)
            ? UIColor(red: 0.25, green: 0.98, blue: 1.0, alpha: 1.0)
            : UIColor(red: 1.0, green: 0.78, blue: 0.30, alpha: 1.0)
        ringMat.blendMode = .add
        ringMat.writesToDepthBuffer = false
        ringMat.isDoubleSided = true
        ringGeo.materials = [ringMat]

        let ringNode = SCNNode(geometry: ringGeo)
        ringNode.position = pos
        ringNode.eulerAngles = SCNVector3(Float.pi * 0.42, 0.28, 0)
        ringNode.renderingOrder = 32
        stageRoot.addChildNode(ringNode)

        let expand = SCNAction.scale(to: 3.0, duration: 0.46)
        expand.timingMode = .easeOut
        let fade = SCNAction.fadeOut(duration: 0.46)
        ringNode.runAction(.sequence([.group([expand, fade]), .removeFromParentNode()]))

        guard let popImg = miniPerfectImages[colorTheme] else { return }
        let popPlane = SCNPlane(width: 1.35, height: 0.42)
        let popMat = SCNMaterial()
        popMat.lightingModel = .constant
        popMat.diffuse.contents = popImg
        popMat.emission.contents = popImg
        popMat.writesToDepthBuffer = false
        popMat.isDoubleSided = true
        popPlane.materials = [popMat]

        let popNode = SCNNode(geometry: popPlane)
        popNode.position = SCNVector3(playheadX + 0.35, y + 0.35, gateZ + 0.65)
        popNode.scale = SCNVector3(0.4, 0.4, 0.4)
        popNode.renderingOrder = 34
        stageRoot.addChildNode(popNode)

        let popIn = SCNAction.scale(to: 1.08, duration: 0.14)
        popIn.timingMode = .easeOut
        let drift = SCNAction.moveBy(x: 0.15, y: 0.55, z: CGFloat(0.65 * zMult), duration: 0.60)
        drift.timingMode = .easeOut
        let fadePop = SCNAction.sequence([.wait(duration: 0.24), .fadeOut(duration: 0.36)])
        popNode.runAction(.sequence([
            .group([popIn, drift, fadePop]),
            .removeFromParentNode()
        ]))
    }

    private func spawnPerfectCelebration(
        tier: PerfectTier,
        scoreGain: Int,
        combo: Int,
        spawnBalloons: Bool,
        spotlightFlare: Bool
    ) {
        if spotlightFlare {
            celebrationFlashIntensity = 1.0
        }

        guard let tmpl = badgeTemplates[colorTheme]?[tier] else { return }
        let scoreImg = HoloTextureFactory.makeFastBadgeScoreStrip(
            scoreGain: scoreGain,
            combo: combo,
            primaryColor: tmpl.primaryColor
        )

        let isBoxMode = (depthPreset != .classicGridStage)
        let badgeStartZ: Float = isBoxMode ? 0.55 : 0.45
        let targetZ = CGFloat(isBoxMode ? (2.45 * zMult) : (2.55 * zMult))

        let badgeRoot = SCNNode()
        badgeRoot.position = SCNVector3(0.25, 1.85, badgeStartZ)
        badgeRoot.scale = SCNVector3(0.25, 0.25, 0.25)
        stageRoot.addChildNode(badgeRoot)

        func makePlaneNode(img: UIImage, w: CGFloat, h: CGFloat, y: Float, z: Float, order: Int, additive: Bool = false) -> SCNNode {
            let p = SCNPlane(width: w, height: h)
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = additive ? UIColor.black : img
            m.emission.contents = img
            m.writesToDepthBuffer = false
            m.isDoubleSided = true
            if additive { m.blendMode = .add }
            p.materials = [m]
            let n = SCNNode(geometry: p)
            n.position = SCNVector3(0, y, z)
            n.renderingOrder = order
            return n
        }

        let bw: CGFloat = isBoxMode ? 4.3 : 5.0
        let bh: CGFloat = isBoxMode ? 1.56 : 1.82
        let backNode = makePlaneNode(img: tmpl.backAura, w: bw, h: bh, y: 0, z: -0.32, order: 40, additive: true)
        backNode.opacity = 0.78
        let midNode = makePlaneNode(img: tmpl.midTitle, w: bw, h: bh, y: 0.08, z: 0.0, order: 42)
        let frontNode = makePlaneNode(img: scoreImg, w: bw * 0.66, h: 0.46, y: -0.46, z: 0.34, order: 44)

        badgeRoot.addChildNode(backNode)
        badgeRoot.addChildNode(midNode)
        badgeRoot.addChildNode(frontNode)

        let flyForward = SCNAction.move(to: SCNVector3(0.25, isBoxMode ? 1.85 : 2.45, Float(targetZ)), duration: 0.28)
        flyForward.timingMode = .easeOut
        let scaleOvershoot = SCNAction.sequence([
            .scale(to: 1.08, duration: 0.22),
            .scale(to: 0.96, duration: 0.12),
            .scale(to: 1.00, duration: 0.85)
        ])
        let tiltRock = SCNAction.sequence([
            .rotateBy(x: -0.06, y: 0.20, z: 0.02, duration: 0.42),
            .rotateBy(x: 0.08, y: -0.38, z: -0.04, duration: 0.58),
            .rotateBy(x: -0.02, y: 0.18, z: 0.02, duration: 0.42)
        ])
        let exitMove = SCNAction.moveBy(x: 0, y: 0.55, z: CGFloat(0.8 * zMult), duration: 0.36)
        let exitFade = SCNAction.fadeOut(duration: 0.36)

        badgeRoot.runAction(.sequence([
            .group([flyForward, scaleOvershoot, tiltRock]),
            .group([exitMove, exitFade]),
            .removeFromParentNode()
        ]))

        for flankX in (isBoxMode ? [-1.55, 2.05] : [-1.85, 2.75]) as [Float] {
            let burstNode = SCNNode()
            burstNode.position = SCNVector3(flankX, 1.95, 2.1 * zMult)
            stageRoot.addChildNode(burstNode)

            let fireworks = SCNParticleSystem()
            fireworks.particleImage = starSprite
            fireworks.loops = false
            fireworks.birthRate = (tier == .hallOfFameSSS) ? 220 : 150
            fireworks.emissionDuration = 0.12
            fireworks.particleLifeSpan = 1.05
            fireworks.particleLifeSpanVariation = 0.30
            fireworks.emittingDirection = SCNVector3(flankX < 0 ? -0.45 : 0.45, 0.55, 0.35)
            fireworks.spreadingAngle = 110
            fireworks.particleVelocity = 4.6
            fireworks.particleVelocityVariation = 1.6
            fireworks.particleSize = 0.14
            fireworks.particleSizeVariation = 0.05
            fireworks.particleColor = (colorTheme == .daylightCyanGold)
                ? UIColor(red: 0.35, green: 1.0, blue: 0.92, alpha: 1.0)
                : UIColor(red: 1.0, green: 0.76, blue: 0.28, alpha: 1.0)
            fireworks.particleColorVariation = SCNVector4(0.18, 0.22, 0.22, 0)
            fireworks.blendMode = .additive
            fireworks.isAffectedByGravity = true
            burstNode.addParticleSystem(fireworks)
            burstNode.runAction(.sequence([.wait(duration: 1.5), .removeFromParentNode()]))
        }

        if spawnBalloons {
            let count = (tier == .hallOfFameSSS) ? 6 : 4
            spawn3DCelebrationBalloons(count: count)
        }
    }

    private func spawn3DCelebrationBalloons(count: Int) {
        let isBoxMode = (depthPreset != .classicGridStage)
        let xSlots: [Float] = isBoxMode ? [-3.3, 3.2, -2.5, 2.6, -3.7, 3.6] : [-5.8, 5.6, -4.4, 4.5, -6.4, 6.3]
        let zSlots: [Float] = [2.45 * zMult, 2.35 * zMult, 0.45 * zMult, 0.35 * zMult, 1.75 * zMult, 1.85 * zMult]
        let isDaylight = (colorTheme == .daylightCyanGold)

        for i in 0..<min(count, xSlots.count) {
            let isAlt = (i % 2 == 1)
            let balloonRoot = SCNNode()
            let startX = xSlots[i] + Float.random(in: -0.20...0.20)
            let startZ = zSlots[i]
            balloonRoot.position = SCNVector3(startX, -4.0, startZ)
            stageRoot.addChildNode(balloonRoot)

            let sphere = SCNSphere(radius: 0.40)
            sphere.segmentCount = 24
            let mat = SCNMaterial()
            mat.lightingModel = .phong
            if isDaylight {
                mat.diffuse.contents = isAlt
                    ? UIColor(red: 1.0, green: 0.85, blue: 0.08, alpha: 0.96)
                    : UIColor(red: 0.0, green: 0.92, blue: 1.0, alpha: 0.96)
                mat.emission.contents = isAlt
                    ? UIColor(red: 0.70, green: 0.52, blue: 0.0, alpha: 1.0)
                    : UIColor(red: 0.0, green: 0.60, blue: 0.85, alpha: 1.0)
            } else {
                mat.diffuse.contents = isAlt
                    ? UIColor(red: 1.0, green: 0.72, blue: 0.25, alpha: 0.95)
                    : UIColor(red: 1.0, green: 0.16, blue: 0.34, alpha: 0.95)
                mat.emission.contents = isAlt
                    ? UIColor(red: 0.52, green: 0.26, blue: 0.06, alpha: 1.0)
                    : UIColor(red: 0.58, green: 0.05, blue: 0.16, alpha: 1.0)
            }
            mat.specular.contents = UIColor.white
            mat.shininess = 96.0
            mat.fresnelExponent = 2.6
            let isMirrored = (currentMirrorMode == .verticalFlip || currentMirrorMode == .horizontalFlip)
            mat.cullMode = isMirrored ? .front : .back
            sphere.materials = [mat]

            let bodyNode = SCNNode(geometry: sphere)
            bodyNode.scale = SCNVector3(1.0, 1.22, 1.0)
            bodyNode.renderingOrder = 36
            balloonRoot.addChildNode(bodyNode)

            let bandGeo = SCNTorus(ringRadius: 0.395, pipeRadius: 0.022)
            let bandMat = SCNMaterial()
            bandMat.lightingModel = .constant
            bandMat.emission.contents = UIColor.white
            bandMat.isDoubleSided = true
            bandGeo.materials = [bandMat]
            let bandNode = SCNNode(geometry: bandGeo)
            bandNode.eulerAngles = SCNVector3(0.14, 0, -0.1)
            bandNode.renderingOrder = 37
            balloonRoot.addChildNode(bandNode)

            let stringCyl = SCNCylinder(radius: 0.008, height: 0.85)
            let strMat = SCNMaterial()
            strMat.lightingModel = .constant
            strMat.emission.contents = UIColor(white: 1.0, alpha: 0.65)
            strMat.isDoubleSided = true
            stringCyl.materials = [strMat]
            let strNode = SCNNode(geometry: stringCyl)
            strNode.position = SCNVector3(0, -0.88, 0)
            balloonRoot.addChildNode(strNode)

            let delay = Double(i) * 0.12
            let riseDur = 2.9 + Double.random(in: 0.0...0.5)
            let rise = SCNAction.moveBy(x: CGFloat(Float.random(in: -0.35...0.35)), y: 8.6, z: 0, duration: riseDur)
            rise.timingMode = .easeInEaseOut
            let sway = SCNAction.repeatForever(.sequence([
                .rotateBy(x: 0, y: 0.4, z: 0.14, duration: 0.65),
                .rotateBy(x: 0, y: 0.4, z: -0.14, duration: 0.65)
            ]))
            balloonRoot.runAction(sway)
            balloonRoot.runAction(.sequence([
                .wait(duration: delay),
                rise,
                .removeFromParentNode()
            ]))
        }
    }
}
