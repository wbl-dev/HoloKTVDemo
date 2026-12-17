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

enum HeroVisualStyle: Int, CaseIterable {
    case vinylRecord = 0    // 💿 3D 悬浮黑胶唱片（默认：实体明暗 + 唱片纹理 + 金属唱臂 + 极简律动刻度）
    case vintageMic = 1     // 🎤 3D 复古金属麦克风（强立体高光 + 极简声波环）
    case obsidianGyro = 2   // 🔮 3D 黑曜石星环仪（深色金属核心 + 双陀螺仪环）

    var title: String {
        switch self {
        case .vinylRecord:  return "💿黑胶"
        case .vintageMic:   return "🎤金麦"
        case .obsidianGyro: return "🔮星环"
        }
    }
}

final class HoloStageSceneController {
    let scene = SCNScene()
    let song: SongData
    let simulator: MatchSimulationEngine

    private(set) var colorTheme: HoloColorTheme = .daylightCyanGold
    private(set) var heroStyle: HeroVisualStyle = .vinylRecord

    // Thread-safe command queue from UIKit Main Thread -> SceneKit Render Thread
    private let commandLock = NSLock()
    private var pendingTheme: HoloColorTheme?
    private var pendingHeroStyle: HeroVisualStyle?
    private var pendingMirrorMode: OpticalMirrorMode?
    private var pendingStageScale: Float?
    private var pendingVerticalOffset: Float?
    private var pendingAutoParallax: Bool?
    private var pendingViewportSize: CGSize?

    // Optical Projection State (True 1:1 Aspect Ratio — Zero Horizontal Squashing!)
    private let templateCamera = SCNCamera()
    private var currentMirrorMode: OpticalMirrorMode = .direct
    private var currentStageScale: Float = 0.96
    private var currentVerticalOffset: Float = 0.0
    private var autoParallaxEnabled: Bool = true
    private var currentViewportSize: CGSize = CGSize(width: 852, height: 393)
    private var solidMaterials: [SCNMaterial] = []

    // Camera & Root
    let cameraNode = SCNNode()
    private let stageRoot = SCNNode()

    // MARK: - Zone 1 (Top): Minimalist Pitch Guidance Ribbon
    private let pitchZoneRoot = SCNNode()
    private let playheadX: Float = -2.20
    private let unitsPerMs: Float = 0.00185
    private let pitchMinY: Float = 1.62
    private let pitchMaxY: Float = 2.34

    private struct NotePillItem {
        let root: SCNNode
        let unsungNode: SCNNode
        let matchedNode: SCNNode
    }
    private var notePool: [NotePillItem] = []
    private let pitchGuideMat = SCNMaterial()
    private let noteUnsungMat = SCNMaterial()
    private let noteMatchedMat = SCNMaterial()
    private let playheadOrbNode = SCNNode()
    private let playheadRingNode = SCNNode()
    private let playheadOrbMat = SCNMaterial()
    private let playheadRingMat = SCNMaterial()
    private var hitSparkSystem: SCNParticleSystem?

    // Minimal Top-Right Score Text
    private let scorePlaneNode = SCNNode()
    private let scoreMaterial = SCNMaterial()
    private var lastRenderedCombo: Int = -1
    private var lastScoreUpdateMs: Double = -1000.0

    // MARK: - Zone 2 (Center): Single Solid-Shaded 3D Hero Sculpture
    private let heroAnchorRoot = SCNNode()
    private let heroParallaxNode = SCNNode()

    // Hero 1: 3D Holographic Vinyl Record
    private let vinylRoot = SCNNode()
    private let vinylSpinNode = SCNNode()
    private let vinylTopMat = SCNMaterial()
    private let vinylEdgeMat = SCNMaterial()
    private let vinylRimMat = SCNMaterial()
    private let tonearmPivotNode = SCNNode()
    private let tonearmMetalMat = SCNMaterial()
    private var vinylTickNodes: [SCNNode] = []
    private let vinylTickMat = SCNMaterial()

    // Hero 2: 3D Vintage Studio Microphone
    private let micRoot = SCNNode()
    private let micBodyMat = SCNMaterial()
    private let micGrilleMat = SCNMaterial()
    private let micAccentMat = SCNMaterial()
    private var micPulseRings: [SCNNode] = []
    private var micPulseRingMats: [SCNMaterial] = []

    // Hero 3: 3D Obsidian Gyroscope Core
    private let gyroRoot = SCNNode()
    private let gyroCoreMat = SCNMaterial()
    private let gyroRing1 = SCNNode()
    private let gyroRing2 = SCNNode()
    private let gyroRingMat1 = SCNMaterial()
    private let gyroRingMat2 = SCNMaterial()

    // MARK: - Zone 3 (Bottom): 100% Pure Black Dedicated Lyric Stage
    private final class LyricSlot3D {
        let root = SCNNode()
        let unsungNode = SCNNode()
        let unsungMat = SCNMaterial()
        let sungNode = SCNNode()
        let sungMat = SCNMaterial()

        var boundLineIndex: Int = -999
        var boundThemeRaw: Int = -1
        var fullWidth: Float = 7.4
        var baseHeight: Float = 0.78
    }
    private let activeLyricSlot = LyricSlot3D()
    private let nextLyricSlot = LyricSlot3D()
    private var lyricCache: [Int: PreparedLyricLine] = [:]

    // Event Tracking
    private var lastUpdateTimeMs: Double = -1.0
    private var triggeredNoteIds = Set<Int>()
    private let sparkSprite: UIImage

    init(song: SongData) {
        self.song = song
        self.simulator = MatchSimulationEngine(song: song)
        self.sparkSprite = HoloTextureFactory.makeStarParticleSprite()

        setupSceneAndCamera()
        setupDirectionalStudioLights()
        setupTopPitchZone()
        setupCenterHeroSculptures()
        setupBottomPureBlackLyrics()
        collectSolidMaterials()

        applyColorThemeInternal(.daylightCyanGold)
        applyHeroStyleInternal(.vinylRecord)
    }

    private func collectSolidMaterials() {
        solidMaterials = [
            pitchGuideMat,
            noteUnsungMat,
            noteMatchedMat,
            playheadOrbMat,
            playheadRingMat,
            vinylTopMat,
            vinylEdgeMat,
            vinylRimMat,
            tonearmMetalMat,
            vinylTickMat,
            micBodyMat,
            micGrilleMat,
            micAccentMat,
            gyroCoreMat,
            gyroRingMat1,
            gyroRingMat2
        ] + micPulseRingMats
    }

    // MARK: - Thread-Safe Public Enqueue API (UIKit Main Thread -> Render Thread)

    func enqueueColorTheme(_ theme: HoloColorTheme) {
        commandLock.lock()
        pendingTheme = theme
        commandLock.unlock()
    }

    func enqueueHeroStyle(_ style: HeroVisualStyle) {
        commandLock.lock()
        pendingHeroStyle = style
        commandLock.unlock()
    }

    func enqueueOpticalConfig(
        mirrorMode: OpticalMirrorMode,
        scale: Float,
        verticalOffset: Float,
        autoParallax: Bool
    ) {
        commandLock.lock()
        pendingMirrorMode = mirrorMode
        pendingStageScale = scale
        pendingVerticalOffset = verticalOffset
        pendingAutoParallax = autoParallax
        commandLock.unlock()
    }

    func enqueueViewportSize(_ size: CGSize) {
        guard size.width > 10 && size.height > 10 else { return }
        commandLock.lock()
        pendingViewportSize = size
        commandLock.unlock()
    }

    private func drainPendingCommandsOnRenderThread() {
        commandLock.lock()
        let theme = pendingTheme; pendingTheme = nil
        let style = pendingHeroStyle; pendingHeroStyle = nil
        let mirror = pendingMirrorMode; pendingMirrorMode = nil
        let scale = pendingStageScale; pendingStageScale = nil
        let vOffset = pendingVerticalOffset; pendingVerticalOffset = nil
        let parallax = pendingAutoParallax; pendingAutoParallax = nil
        let vp = pendingViewportSize; pendingViewportSize = nil
        commandLock.unlock()

        if let theme = theme {
            applyColorThemeInternal(theme)
        }
        if let style = style {
            applyHeroStyleInternal(style)
        }

        var needsProjectionUpdate = false
        if let mirror = mirror, mirror != currentMirrorMode {
            currentMirrorMode = mirror
            needsProjectionUpdate = true
        }
        if let scale = scale, abs(scale - currentStageScale) > 0.0005 {
            currentStageScale = scale
            needsProjectionUpdate = true
        }
        if let vOffset = vOffset, abs(vOffset - currentVerticalOffset) > 0.0005 {
            currentVerticalOffset = vOffset
            stageRoot.position.y = currentVerticalOffset
        }
        if let parallax = parallax {
            autoParallaxEnabled = parallax
        }
        if let vp = vp, abs(vp.width - currentViewportSize.width) > 0.5 || abs(vp.height - currentViewportSize.height) > 0.5 {
            currentViewportSize = vp
            needsProjectionUpdate = true
        }

        if needsProjectionUpdate {
            rebuildOpticalProjectionTransform()
        }
    }

    // MARK: - Scene, Camera & 1:1 Optical Projection Matrix

    private func setupSceneAndCamera() {
        // Pure OLED #000000 black background (>80% of screen stays completely dark!)
        scene.background.contents = UIColor.black

        templateCamera.fieldOfView = 46.0
        templateCamera.zNear = 0.2
        templateCamera.zFar = 50.0
        templateCamera.wantsHDR = false

        let cam = SCNCamera()
        cam.zNear = 0.2
        cam.zFar = 50.0
        cam.wantsHDR = false

        cameraNode.camera = cam
        cameraNode.position = SCNVector3(0, 0.0, 7.6)
        cameraNode.look(at: SCNVector3(0, 0.0, 0.0))
        scene.rootNode.addChildNode(cameraNode)
        scene.rootNode.addChildNode(stageRoot)

        rebuildOpticalProjectionTransform()
    }

    private func rebuildOpticalProjectionTransform() {
        var proj = templateCamera.projectionTransform(withViewportSize: currentViewportSize)
        // Uniform 1:1 scaling — circles stay true circles, lyrics stay crisp and undistorted!
        let s = max(0.35, min(1.30, currentStageScale))
        proj.m11 *= s
        proj.m22 *= s

        var flipsWinding = false
        switch currentMirrorMode {
        case .direct:
            break
        case .verticalFlip:
            proj.m22 = -proj.m22
            flipsWinding = true
        case .horizontalFlip:
            proj.m11 = -proj.m11
            flipsWinding = true
        }

        cameraNode.camera?.projectionTransform = proj
        let targetCull: SCNCullMode = flipsWinding ? .front : .back
        for mat in solidMaterials {
            mat.cullMode = targetCull
        }
    }

    /// Strong directional key + cool rim lighting with deep shadows so 3D sculptures look physically solid (NOT flat white stickers!)
    private func setupDirectionalStudioLights() {
        let keyLight = SCNLight()
        keyLight.type = .directional
        keyLight.color = UIColor(red: 1.0, green: 0.96, blue: 0.90, alpha: 1.0)
        keyLight.intensity = 1450
        let keyNode = SCNNode()
        keyNode.light = keyLight
        keyNode.position = SCNVector3(4.5, 6.0, 7.0)
        keyNode.look(at: SCNVector3(0, 0.15, 0))
        scene.rootNode.addChildNode(keyNode)

        let rimLight = SCNLight()
        rimLight.type = .directional
        rimLight.color = UIColor(red: 0.35, green: 0.85, blue: 1.0, alpha: 1.0)
        rimLight.intensity = 780
        let rimNode = SCNNode()
        rimNode.light = rimLight
        rimNode.position = SCNVector3(-5.5, -2.5, -3.5)
        rimNode.look(at: SCNVector3(0, 0.15, 0))
        scene.rootNode.addChildNode(rimNode)

        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.color = UIColor(white: 0.10, alpha: 1.0)
        let ambNode = SCNNode()
        ambNode.light = ambient
        scene.rootNode.addChildNode(ambNode)
    }

    // MARK: - Zone 1 (Top): Minimalist Pitch Guidance Ribbon

    private func setupTopPitchZone() {
        pitchZoneRoot.position = SCNVector3(0, 0, 0.55)
        stageRoot.addChildNode(pitchZoneRoot)

        // Single ultra-subtle horizontal guide rail (zero dense grid clutter!)
        pitchGuideMat.lightingModel = .constant
        pitchGuideMat.diffuse.contents = UIColor(white: 1.0, alpha: 0.14)
        pitchGuideMat.writesToDepthBuffer = false

        let guideLine = SCNBox(width: 7.4, height: 0.012, length: 0.012, chamferRadius: 0.005)
        guideLine.firstMaterial = pitchGuideMat
        let guideNode = SCNNode(geometry: guideLine)
        guideNode.position = SCNVector3(0.45, (pitchMinY + pitchMaxY) * 0.5, -0.05)
        pitchZoneRoot.addChildNode(guideNode)

        // Subtle vertical playhead tick
        let playTick = SCNBox(width: 0.016, height: 0.88, length: 0.016, chamferRadius: 0.006)
        playTick.firstMaterial = pitchGuideMat
        let tickNode = SCNNode(geometry: playTick)
        tickNode.position = SCNVector3(playheadX, (pitchMinY + pitchMaxY) * 0.5, -0.02)
        pitchZoneRoot.addChildNode(tickNode)

        // Shared unit pitch pill geometry (zero per-frame allocation)
        let unitPill = SCNBox(width: 1.0, height: 0.115, length: 0.115, chamferRadius: 0.055)
        noteUnsungMat.lightingModel = .physicallyBased
        noteUnsungMat.metalness.contents = 0.25
        noteUnsungMat.roughness.contents = 0.35

        noteMatchedMat.lightingModel = .constant

        let unsungGeo = unitPill.copy() as! SCNBox
        unsungGeo.firstMaterial = noteUnsungMat
        let matchedGeo = unitPill.copy() as! SCNBox
        matchedGeo.firstMaterial = noteMatchedMat

        for _ in 0..<24 {
            let root = SCNNode()
            root.isHidden = true

            let uNode = SCNNode(geometry: unsungGeo)
            let mNode = SCNNode(geometry: matchedGeo)
            mNode.isHidden = true

            root.addChildNode(uNode)
            root.addChildNode(mNode)
            pitchZoneRoot.addChildNode(root)
            notePool.append(NotePillItem(root: root, unsungNode: uNode, matchedNode: mNode))
        }

        // Crisp Playhead Vocal Cursor (Small glowing orb + thin ring, zero overexposure)
        playheadOrbMat.lightingModel = .constant
        let orbGeo = SCNSphere(radius: 0.105)
        orbGeo.segmentCount = 16
        orbGeo.firstMaterial = playheadOrbMat
        playheadOrbNode.geometry = orbGeo
        playheadOrbNode.position = SCNVector3(playheadX, (pitchMinY + pitchMaxY) * 0.5, 0.08)
        pitchZoneRoot.addChildNode(playheadOrbNode)

        playheadRingMat.lightingModel = .constant
        let ringGeo = SCNTorus(ringRadius: 0.175, pipeRadius: 0.016)
        ringGeo.ringSegmentCount = 24
        ringGeo.firstMaterial = playheadRingMat
        playheadRingNode.geometry = ringGeo
        playheadRingNode.eulerAngles = SCNVector3(Float.pi * 0.5, 0, 0)
        playheadOrbNode.addChildNode(playheadRingNode)

        // Minimal, restrained hit sparks (only 6 crisp particles, short life — zero screen fog!)
        let sparks = SCNParticleSystem()
        sparks.birthRate = 0
        sparks.particleLifeSpan = 0.36
        sparks.particleLifeSpanVariation = 0.10
        sparks.particleSize = 0.065
        sparks.particleVelocity = 1.4
        sparks.particleVelocityVariation = 0.5
        sparks.spreadingAngle = 180
        sparks.particleImage = sparkSprite
        sparks.blendMode = .additive
        sparks.isLightingEnabled = false
        playheadOrbNode.addParticleSystem(sparks)
        hitSparkSystem = sparks

        // Minimal Top-Right Score Text
        scoreMaterial.lightingModel = .constant
        scoreMaterial.isDoubleSided = true
        scoreMaterial.writesToDepthBuffer = false
        let scoreGeo = SCNPlane(width: 2.1, height: 0.39)
        scoreGeo.firstMaterial = scoreMaterial
        scorePlaneNode.geometry = scoreGeo
        scorePlaneNode.position = SCNVector3(3.15, 2.52, 0.25)
        scorePlaneNode.isHidden = true
        pitchZoneRoot.addChildNode(scorePlaneNode)
    }

    // MARK: - Zone 2 (Center): 3 Selectable Solid-Shaded 3D Hero Sculptures

    private func setupCenterHeroSculptures() {
        heroAnchorRoot.position = SCNVector3(0, 0.18, 0.45)
        stageRoot.addChildNode(heroAnchorRoot)
        heroAnchorRoot.addChildNode(heroParallaxNode)

        buildVinylRecordHero()
        buildVintageMicHero()
        buildObsidianGyroHero()
    }

    private func buildVinylRecordHero() {
        // Tilt 36 degrees toward viewer so the circular disc reads unmistakably as a 3D floating vinyl!
        vinylRoot.eulerAngles = SCNVector3(0.64, -0.14, 0.0)
        heroParallaxNode.addChildNode(vinylRoot)
        vinylRoot.addChildNode(vinylSpinNode)

        // Vinyl Top/Bottom Material (PBR glossy grooves + label)
        vinylTopMat.lightingModel = .physicallyBased
        vinylTopMat.metalness.contents = 0.32
        vinylTopMat.roughness.contents = 0.24

        // Dark solid metallic edge
        vinylEdgeMat.lightingModel = .physicallyBased
        vinylEdgeMat.diffuse.contents = UIColor(white: 0.10, alpha: 1.0)
        vinylEdgeMat.metalness.contents = 0.70
        vinylEdgeMat.roughness.contents = 0.28

        let discGeo = SCNCylinder(radius: 1.12, height: 0.055)
        discGeo.radialSegmentCount = 64
        // Cylinder materials: [side, top, bottom]
        discGeo.materials = [vinylEdgeMat, vinylTopMat, vinylEdgeMat]
        let discNode = SCNNode(geometry: discGeo)
        vinylSpinNode.addChildNode(discNode)

        // Crisp glowing outer neon edge rim
        vinylRimMat.lightingModel = .constant
        let rimGeo = SCNTorus(ringRadius: 1.14, pipeRadius: 0.018)
        rimGeo.ringSegmentCount = 64
        rimGeo.firstMaterial = vinylRimMat
        let rimNode = SCNNode(geometry: rimGeo)
        vinylSpinNode.addChildNode(rimNode)

        // Metallic center spindle pin
        tonearmMetalMat.lightingModel = .physicallyBased
        tonearmMetalMat.diffuse.contents = UIColor(red: 0.86, green: 0.88, blue: 0.92, alpha: 1.0)
        tonearmMetalMat.metalness.contents = 0.92
        tonearmMetalMat.roughness.contents = 0.18

        let spindleGeo = SCNCylinder(radius: 0.045, height: 0.14)
        spindleGeo.firstMaterial = tonearmMetalMat
        let spindleNode = SCNNode(geometry: spindleGeo)
        spindleNode.position = SCNVector3(0, 0.05, 0)
        vinylSpinNode.addChildNode(spindleNode)

        // Sleek Floating 3D Metallic Tonearm (geometrically connected pivot -> rod -> cartridge!)
        tonearmPivotNode.position = SCNVector3(1.22, 0.10, -0.72)
        tonearmPivotNode.eulerAngles = SCNVector3(0, -0.34, 0)
        vinylRoot.addChildNode(tonearmPivotNode)

        let pivotBaseGeo = SCNCylinder(radius: 0.13, height: 0.16)
        pivotBaseGeo.firstMaterial = tonearmMetalMat
        tonearmPivotNode.addChildNode(SCNNode(geometry: pivotBaseGeo))

        let armRodGeo = SCNCylinder(radius: 0.022, height: 1.24)
        armRodGeo.firstMaterial = tonearmMetalMat
        let armRodNode = SCNNode(geometry: armRodGeo)
        armRodNode.position = SCNVector3(0, 0.04, 0.62)
        armRodNode.eulerAngles = SCNVector3(Float.pi * 0.5, 0, 0)
        tonearmPivotNode.addChildNode(armRodNode)

        let cartridgeGeo = SCNBox(width: 0.10, height: 0.055, length: 0.22, chamferRadius: 0.015)
        cartridgeGeo.firstMaterial = vinylRimMat
        let cartridgeNode = SCNNode(geometry: cartridgeGeo)
        cartridgeNode.position = SCNVector3(0, 0.02, 1.24)
        tonearmPivotNode.addChildNode(cartridgeNode)

        // 16 Chunky, Widely-Spaced Radial Bass Ticks around outer perimeter (anti-ghosting spacing!)
        vinylTickMat.lightingModel = .constant
        let tickGeo = SCNBox(width: 0.075, height: 0.032, length: 1.0, chamferRadius: 0.014)
        tickGeo.firstMaterial = vinylTickMat

        let tickCount = 16
        for i in 0..<tickCount {
            let angle = Float(i) / Float(tickCount) * Float.pi * 2.0
            let holder = SCNNode()
            holder.eulerAngles = SCNVector3(0, angle, 0)

            let bar = SCNNode(geometry: tickGeo)
            bar.position = SCNVector3(0, 0.0, 1.32)
            bar.scale = SCNVector3(1.0, 1.0, 0.14)
            holder.addChildNode(bar)
            vinylRoot.addChildNode(holder)
            vinylTickNodes.append(bar)
        }
    }

    private func buildVintageMicHero() {
        micRoot.position = SCNVector3(0, -0.08, 0)
        heroParallaxNode.addChildNode(micRoot)

        micBodyMat.lightingModel = .physicallyBased
        micBodyMat.diffuse.contents = UIColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 1.0)
        micBodyMat.metalness.contents = 0.88
        micBodyMat.roughness.contents = 0.24

        micGrilleMat.lightingModel = .physicallyBased
        micGrilleMat.diffuse.contents = UIColor(red: 0.88, green: 0.82, blue: 0.68, alpha: 1.0)
        micGrilleMat.metalness.contents = 0.92
        micGrilleMat.roughness.contents = 0.18

        micAccentMat.lightingModel = .constant

        // Dark inner capsule core
        let coreGeo = SCNCapsule(capRadius: 0.36, height: 1.15)
        coreGeo.radialSegmentCount = 32
        coreGeo.firstMaterial = micBodyMat
        let coreNode = SCNNode(geometry: coreGeo)
        coreNode.position = SCNVector3(0, 0.32, 0)
        micRoot.addChildNode(coreNode)

        // 5 Bold metallic horizontal grille ribs (catch specular light dramatically!)
        let ribOffsets: [(Float, Float)] = [(-0.24, 0.37), (-0.10, 0.40), (0.04, 0.41), (0.18, 0.40), (0.32, 0.37)]
        for (dy, r) in ribOffsets {
            let ribGeo = SCNTorus(ringRadius: CGFloat(r), pipeRadius: 0.026)
            ribGeo.ringSegmentCount = 32
            ribGeo.firstMaterial = micGrilleMat
            let ribNode = SCNNode(geometry: ribGeo)
            ribNode.position = SCNVector3(0, 0.32 + dy, 0)
            micRoot.addChildNode(ribNode)
        }

        // Vertical chrome spine bar
        let spineGeo = SCNCapsule(capRadius: 0.032, height: 1.12)
        spineGeo.firstMaterial = micGrilleMat
        let spineNode = SCNNode(geometry: spineGeo)
        spineNode.position = SCNVector3(0, 0.32, 0.38)
        micRoot.addChildNode(spineNode)

        // U-shaped yoke mount & stem
        let yokeGeo = SCNTorus(ringRadius: 0.50, pipeRadius: 0.034)
        yokeGeo.firstMaterial = micGrilleMat
        let yokeNode = SCNNode(geometry: yokeGeo)
        yokeNode.position = SCNVector3(0, 0.18, 0)
        yokeNode.eulerAngles = SCNVector3(Float.pi * 0.5, 0, 0)
        micRoot.addChildNode(yokeNode)

        let stemGeo = SCNCylinder(radius: 0.065, height: 0.62)
        stemGeo.firstMaterial = micBodyMat
        let stemNode = SCNNode(geometry: stemGeo)
        stemNode.position = SCNVector3(0, -0.58, 0)
        micRoot.addChildNode(stemNode)

        let baseGeo = SCNCylinder(radius: 0.42, height: 0.06)
        baseGeo.firstMaterial = micGrilleMat
        let baseNode = SCNNode(geometry: baseGeo)
        baseNode.position = SCNVector3(0, -0.90, 0)
        micRoot.addChildNode(baseNode)

        // 2 Subtle vocal pulse halo rings around the capsule
        for i in 0..<2 {
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.writesToDepthBuffer = false
            micPulseRingMats.append(mat)

            let rGeo = SCNTorus(ringRadius: 0.72 + CGFloat(i) * 0.24, pipeRadius: 0.016)
            rGeo.ringSegmentCount = 48
            rGeo.firstMaterial = mat
            let rNode = SCNNode(geometry: rGeo)
            rNode.position = SCNVector3(0, 0.32, 0)
            rNode.eulerAngles = SCNVector3(Float.pi * 0.5, 0, 0)
            micRoot.addChildNode(rNode)
            micPulseRings.append(rNode)
        }
    }

    private func buildObsidianGyroHero() {
        heroParallaxNode.addChildNode(gyroRoot)

        gyroCoreMat.lightingModel = .physicallyBased
        gyroCoreMat.diffuse.contents = UIColor(red: 0.06, green: 0.08, blue: 0.12, alpha: 1.0)
        gyroCoreMat.metalness.contents = 0.94
        gyroCoreMat.roughness.contents = 0.16

        let sphereGeo = SCNSphere(radius: 0.54)
        sphereGeo.segmentCount = 40
        sphereGeo.firstMaterial = gyroCoreMat
        gyroRoot.addChildNode(SCNNode(geometry: sphereGeo))

        gyroRingMat1.lightingModel = .physicallyBased
        gyroRingMat1.metalness.contents = 0.85
        gyroRingMat1.roughness.contents = 0.20

        gyroRingMat2.lightingModel = .physicallyBased
        gyroRingMat2.metalness.contents = 0.85
        gyroRingMat2.roughness.contents = 0.20

        let r1Geo = SCNTorus(ringRadius: 0.90, pipeRadius: 0.036)
        r1Geo.ringSegmentCount = 56
        r1Geo.firstMaterial = gyroRingMat1
        gyroRing1.geometry = r1Geo
        gyroRing1.eulerAngles = SCNVector3(0.55, 0.25, 0.0)
        gyroRoot.addChildNode(gyroRing1)

        let r2Geo = SCNTorus(ringRadius: 1.16, pipeRadius: 0.028)
        r2Geo.ringSegmentCount = 56
        r2Geo.firstMaterial = gyroRingMat2
        gyroRing2.geometry = r2Geo
        gyroRing2.eulerAngles = SCNVector3(-0.62, -0.35, 0.40)
        gyroRoot.addChildNode(gyroRing2)
    }

    // MARK: - Zone 3 (Bottom): 100% Pure Black Dedicated Lyric Stage

    private func setupBottomPureBlackLyrics() {
        configureLyricSlot(activeLyricSlot, baseHeight: 0.82, yPos: -1.62, zPos: 1.10)
        configureLyricSlot(nextLyricSlot, baseHeight: 0.46, yPos: -2.28, zPos: 1.10)
    }

    private func configureLyricSlot(_ slot: LyricSlot3D, baseHeight: Float, yPos: Float, zPos: Float) {
        slot.baseHeight = baseHeight
        slot.root.position = SCNVector3(0, yPos, zPos)
        slot.root.isHidden = true
        stageRoot.addChildNode(slot.root)

        let unitPlane = SCNPlane(width: 1.0, height: 1.0)
        let uGeo = unitPlane.copy() as! SCNPlane
        slot.unsungMat.lightingModel = .constant
        slot.unsungMat.isDoubleSided = true
        slot.unsungMat.writesToDepthBuffer = false
        uGeo.firstMaterial = slot.unsungMat
        slot.unsungNode.geometry = uGeo

        let sGeo = unitPlane.copy() as! SCNPlane
        slot.sungMat.lightingModel = .constant
        slot.sungMat.isDoubleSided = true
        slot.sungMat.writesToDepthBuffer = false
        sGeo.firstMaterial = slot.sungMat
        slot.sungNode.geometry = sGeo
        slot.sungNode.position = SCNVector3(0, 0, 0.015)

        slot.root.addChildNode(slot.unsungNode)
        slot.root.addChildNode(slot.sungNode)
    }

    // MARK: - Theme & Hero Style Switching

    private func applyHeroStyleInternal(_ style: HeroVisualStyle) {
        heroStyle = style
        vinylRoot.isHidden = (style != .vinylRecord)
        micRoot.isHidden = (style != .vintageMic)
        gyroRoot.isHidden = (style != .obsidianGyro)
    }

    private func applyColorThemeInternal(_ theme: HoloColorTheme) {
        colorTheme = theme
        lyricCache.removeAll()
        activeLyricSlot.boundThemeRaw = -1
        nextLyricSlot.boundThemeRaw = -1
        lastRenderedCombo = -1

        // Rebuild vinyl top texture with crisp theme colors
        vinylTopMat.diffuse.contents = HoloTextureFactory.makeVinylRecordTexture(
            title: song.title,
            artist: song.artist,
            theme: theme
        )

        switch theme {
        case .daylightCyanGold:
            let cyan = UIColor(red: 0.14, green: 0.86, blue: 0.98, alpha: 1.0)
            let gold = UIColor(red: 1.0, green: 0.82, blue: 0.24, alpha: 1.0)
            let dimCyan = UIColor(red: 0.14, green: 0.54, blue: 0.70, alpha: 0.82)

            noteUnsungMat.diffuse.contents = dimCyan
            noteUnsungMat.emission.contents = UIColor(red: 0.05, green: 0.26, blue: 0.36, alpha: 1.0)
            noteMatchedMat.diffuse.contents = gold
            playheadOrbMat.diffuse.contents = gold
            playheadRingMat.diffuse.contents = cyan
            hitSparkSystem?.particleColor = gold

            vinylRimMat.diffuse.contents = cyan
            vinylTickMat.diffuse.contents = cyan.withAlphaComponent(0.78)

            micAccentMat.diffuse.contents = gold
            for (idx, m) in micPulseRingMats.enumerated() {
                m.diffuse.contents = (idx == 0 ? gold : cyan).withAlphaComponent(0.65)
            }

            gyroRingMat1.diffuse.contents = gold
            gyroRingMat1.emission.contents = UIColor(red: 0.32, green: 0.22, blue: 0.04, alpha: 1.0)
            gyroRingMat2.diffuse.contents = cyan
            gyroRingMat2.emission.contents = UIColor(red: 0.04, green: 0.26, blue: 0.34, alpha: 1.0)

        case .darkNeonRuby:
            let rose = UIColor(red: 1.0, green: 0.34, blue: 0.58, alpha: 1.0)
            let warmGold = UIColor(red: 1.0, green: 0.78, blue: 0.38, alpha: 1.0)
            let dimPlum = UIColor(red: 0.56, green: 0.22, blue: 0.42, alpha: 0.82)

            noteUnsungMat.diffuse.contents = dimPlum
            noteUnsungMat.emission.contents = UIColor(red: 0.24, green: 0.08, blue: 0.18, alpha: 1.0)
            noteMatchedMat.diffuse.contents = rose
            playheadOrbMat.diffuse.contents = warmGold
            playheadRingMat.diffuse.contents = rose
            hitSparkSystem?.particleColor = warmGold

            vinylRimMat.diffuse.contents = rose
            vinylTickMat.diffuse.contents = rose.withAlphaComponent(0.78)

            micAccentMat.diffuse.contents = rose
            for (idx, m) in micPulseRingMats.enumerated() {
                m.diffuse.contents = (idx == 0 ? rose : warmGold).withAlphaComponent(0.65)
            }

            gyroRingMat1.diffuse.contents = rose
            gyroRingMat1.emission.contents = UIColor(red: 0.34, green: 0.06, blue: 0.16, alpha: 1.0)
            gyroRingMat2.diffuse.contents = warmGold
            gyroRingMat2.emission.contents = UIColor(red: 0.32, green: 0.20, blue: 0.06, alpha: 1.0)
        }
    }

    // MARK: - Per-Frame Update (Runs on SceneKit Render Thread!)

    func updateOnRenderThread(timeMs: Double, spectrum: (bass: Float, mid: Float, high: Float)) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.0

        drainPendingCommandsOnRenderThread()

        if lastUpdateTimeMs >= 0 && abs(timeMs - lastUpdateTimeMs) > 600.0 {
            triggeredNoteIds.removeAll()
        }
        lastUpdateTimeMs = timeMs

        let tSec = Float(timeMs / 1000.0)

        updateCenterHero(tSec: tSec, bass: spectrum.bass, mid: spectrum.mid, high: spectrum.high)
        updateTopPitchRibbon(timeMs: timeMs, tSec: tSec)
        updateBottomLyrics(timeMs: timeMs)
        updateScoreDisplay(timeMs: timeMs)

        SCNTransaction.commit()
    }

    private func updateCenterHero(tSec: Float, bass: Float, mid: Float, high: Float) {
        // Gentle 3D parallax breathing ONLY on the 3D hero sculpture — lyrics stay 100% tack-sharp!
        if autoParallaxEnabled {
            let yaw = sin(tSec * 0.55) * 0.16
            let pitch = cos(tSec * 0.38) * 0.06
            heroParallaxNode.eulerAngles = SCNVector3(pitch, yaw, 0)
        } else {
            heroParallaxNode.eulerAngles = SCNVector3Zero
        }

        switch heroStyle {
        case .vinylRecord:
            // Smooth 33 RPM-like vinyl spin
            vinylSpinNode.eulerAngles.y = -tSec * 1.45
            // Subtle tonearm tracking sway
            tonearmPivotNode.eulerAngles.y = -0.34 + sin(tSec * 0.35) * 0.04
            // 16 chunky spaced radial bass ticks with smooth musical wave modulation
            let count = vinylTickNodes.count
            for i in 0..<count {
                let phase = Float(i) / Float(count) * Float.pi * 2.0
                let wave = 0.5 + 0.5 * sin(phase * 2.0 + tSec * 3.8)
                let bandEnergy: Float = (i % 3 == 0) ? bass : ((i % 3 == 1) ? mid : high)
                let level = min(1.0, bandEnergy * (0.55 + 0.45 * wave))
                let len = 0.12 + level * 0.40
                let bar = vinylTickNodes[i]
                bar.scale = SCNVector3(1.0, 1.0, len)
                bar.position.z = 1.24 + len * 0.5
            }

        case .vintageMic:
            micRoot.eulerAngles.y = sin(tSec * 0.85) * 0.26
            for (idx, ring) in micPulseRings.enumerated() {
                let phase = (tSec * 0.9 + Float(idx) * 0.5).truncatingRemainder(dividingBy: 1.0)
                let sc = 0.82 + phase * 0.65 + mid * 0.18
                ring.scale = SCNVector3(sc, sc, 1.0)
                ring.opacity = CGFloat((1.0 - phase) * (0.35 + mid * 0.45))
            }

        case .obsidianGyro:
            let pulse = 1.0 + bass * 0.08
            gyroRoot.scale = SCNVector3(pulse, pulse, pulse)
            gyroRing1.eulerAngles = SCNVector3(0.55 + tSec * 0.52, tSec * 0.78, 0.0)
            gyroRing2.eulerAngles = SCNVector3(-0.62 - tSec * 0.42, -tSec * 0.65, 0.40)
        }
    }

    private func updateTopPitchRibbon(timeMs: Double, tSec: Float) {
        let minWin = timeMs - 850.0
        let maxWin = timeMs + 3_300.0
        let pitchSpan = max(1.0, Float(song.maxMidi - song.minMidi))

        var poolIdx = 0
        var activeY: Float? = nil

        for note in song.notes {
            if note.endMs < minWin { continue }
            if note.startMs > maxWin { break }
            guard poolIdx < notePool.count else { break }

            let norm = (Float(note.midiPitch - song.minMidi) / pitchSpan)
            let y = pitchMinY + max(0.0, min(1.0, norm)) * (pitchMaxY - pitchMinY)
            let startX = playheadX + Float(note.startMs - timeMs) * unitsPerMs
            let fullWidth = max(0.18, Float(note.durationMs) * unitsPerMs)
            let endX = startX + fullWidth

            let item = notePool[poolIdx]
            item.root.isHidden = false

            if timeMs >= note.startMs && timeMs <= note.endMs {
                activeY = y
                if !triggeredNoteIds.contains(note.id) {
                    triggeredNoteIds.insert(note.id)
                    if note.isPerfectHit {
                        hitSparkSystem?.birthRate = 28
                    }
                }
            }

            if endX <= playheadX {
                item.unsungNode.isHidden = true
                item.matchedNode.isHidden = false
                item.matchedNode.position = SCNVector3((startX + endX) * 0.5, y, 0.02)
                item.matchedNode.scale = SCNVector3(fullWidth, 1.0, 1.0)
            } else if startX >= playheadX {
                item.unsungNode.isHidden = false
                item.matchedNode.isHidden = true
                item.unsungNode.position = SCNVector3((startX + endX) * 0.5, y, 0.0)
                item.unsungNode.scale = SCNVector3(fullWidth, 1.0, 1.0)
            } else {
                let matchedW = max(0.02, playheadX - startX)
                let remainW = max(0.02, endX - playheadX)
                item.matchedNode.isHidden = false
                item.matchedNode.position = SCNVector3(startX + matchedW * 0.5, y, 0.02)
                item.matchedNode.scale = SCNVector3(matchedW, 1.0, 1.0)

                item.unsungNode.isHidden = false
                item.unsungNode.position = SCNVector3(playheadX + remainW * 0.5, y, 0.0)
                item.unsungNode.scale = SCNVector3(remainW, 1.0, 1.0)
            }

            poolIdx += 1
        }

        while poolIdx < notePool.count {
            notePool[poolIdx].root.isHidden = true
            poolIdx += 1
        }

        // Smoothly glide playhead cursor vertically to match current vocal pitch
        let targetY = activeY ?? ((pitchMinY + pitchMaxY) * 0.5 + sin(tSec * 2.0) * 0.06)
        playheadOrbNode.position.y += (targetY - playheadOrbNode.position.y) * 0.24
        playheadRingNode.eulerAngles.z = tSec * 1.8

        if let sparks = hitSparkSystem, sparks.birthRate > 0 {
            sparks.birthRate = max(0, sparks.birthRate - 3.5)
        }
    }

    private func updateBottomLyrics(timeMs: Double) {
        guard !song.lines.isEmpty else {
            activeLyricSlot.root.isHidden = true
            nextLyricSlot.root.isHidden = true
            return
        }

        // Find active line (or upcoming first line within 2.5s)
        var activeIdx = 0
        for (i, line) in song.lines.enumerated() {
            if timeMs >= line.startMs - 450.0 {
                activeIdx = i
            } else {
                break
            }
        }

        let activeLine = song.lines[activeIdx]
        bindSlot(activeLyricSlot, to: activeLine, maxWidth: 8.6)
        activeLyricSlot.root.isHidden = false
        activeLyricSlot.root.opacity = 1.0

        if let prepared = lyricCache[activeLine.index] {
            let wipe = Float(prepared.wipeFraction(at: timeMs, line: activeLine))
            applyWipe(slot: activeLyricSlot, fraction: wipe)
        }

        // Preview next lyric cleanly right below active line
        if activeIdx + 1 < song.lines.count {
            let nextLine = song.lines[activeIdx + 1]
            bindSlot(nextLyricSlot, to: nextLine, maxWidth: 7.4)
            nextLyricSlot.root.isHidden = false
            nextLyricSlot.root.opacity = 0.36
            applyWipe(slot: nextLyricSlot, fraction: 0.0)
        } else {
            nextLyricSlot.root.isHidden = true
        }
    }

    private func bindSlot(_ slot: LyricSlot3D, to line: QRCLine, maxWidth: Float) {
        if slot.boundLineIndex == line.index && slot.boundThemeRaw == colorTheme.rawValue {
            return
        }
        let prepared: PreparedLyricLine
        if let cached = lyricCache[line.index] {
            prepared = cached
        } else {
            prepared = HoloTextureFactory.prepareLyricLine(line, theme: colorTheme)
            lyricCache[line.index] = prepared
        }

        slot.boundLineIndex = line.index
        slot.boundThemeRaw = colorTheme.rawValue
        slot.unsungMat.diffuse.contents = prepared.unsungImage
        slot.sungMat.diffuse.contents = prepared.sungImage

        let rawW = slot.baseHeight * Float(prepared.aspectRatio)
        let clampedW = min(maxWidth, rawW)
        let adjustedH = (rawW > maxWidth) ? (slot.baseHeight * (maxWidth / rawW)) : slot.baseHeight
        slot.fullWidth = clampedW

        slot.unsungNode.scale = SCNVector3(clampedW, adjustedH, 1.0)
        slot.sungNode.scale = SCNVector3(clampedW, adjustedH, 1.0)
    }

    private func applyWipe(slot: LyricSlot3D, fraction: Float) {
        let f = max(0.0, min(1.0, fraction))
        if f <= 0.002 {
            slot.sungNode.isHidden = true
            return
        }
        slot.sungNode.isHidden = false
        let w = slot.fullWidth * f
        slot.sungNode.scale.x = w
        slot.sungNode.position.x = -slot.fullWidth * 0.5 + w * 0.5
        slot.sungMat.diffuse.contentsTransform = SCNMatrix4MakeScale(f, 1.0, 1.0)
    }

    private func updateScoreDisplay(timeMs: Double) {
        let stats = simulator.scoreAndCombo(at: timeMs)
        if stats.combo != lastRenderedCombo || abs(timeMs - lastScoreUpdateMs) > 650.0 {
            lastRenderedCombo = stats.combo
            lastScoreUpdateMs = timeMs
            scorePlaneNode.isHidden = false
            scoreMaterial.diffuse.contents = HoloTextureFactory.makeScoreBoardTexture(
                score: stats.score,
                combo: stats.combo,
                theme: colorTheme
            )
        }
    }
}
