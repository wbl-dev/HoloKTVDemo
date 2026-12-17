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

enum HeroModelPreset: Int, CaseIterable {
    case gramophone = 0     // 🎺 复古黄铜留声机（Apple 精模 USDZ）
    case astronaut = 1      // 🧑‍🚀 悬浮宇航员（Apple 精模 USDZ）

    var title: String {
        switch self {
        case .gramophone: return "🎺留声机"
        case .astronaut:  return "🧑‍🚀宇航员"
        }
    }

    var resourceName: String {
        switch self {
        case .gramophone: return "gramophone"
        case .astronaut:  return "astronaut"
        }
    }
}

final class HoloStageSceneController {
    let scene = SCNScene()
    let song: SongData
    let simulator: MatchSimulationEngine

    private(set) var colorTheme: HoloColorTheme = .daylightCyanGold
    private(set) var activePreset: HeroModelPreset = .gramophone

    // Thread-safe command queue from UIKit Main Thread -> SceneKit Render Thread
    private let commandLock = NSLock()
    private var pendingTheme: HoloColorTheme?
    private var pendingPreset: HeroModelPreset?
    private var pendingCustomModelURL: URL?
    private var pendingMirrorMode: OpticalMirrorMode?
    private var pendingStageScale: Float?
    private var pendingVerticalOffset: Float?
    private var pendingAutoSpin: Bool?
    private var pendingViewportSize: CGSize?

    // Optical Projection State (True 1:1 Aspect Ratio)
    private let templateCamera = SCNCamera()
    private var currentMirrorMode: OpticalMirrorMode = .direct
    private var currentStageScale: Float = 0.96
    private var currentVerticalOffset: Float = 0.0
    private var autoSpinEnabled: Bool = true
    private var currentViewportSize: CGSize = CGSize(width: 852, height: 393)
    private var baseSolidMaterials: [SCNMaterial] = []
    private var loadedModelMaterials: [SCNMaterial] = []

    // Camera & Root
    let cameraNode = SCNNode()
    private let stageRoot = SCNNode()

    // MARK: - Zone 1 (Top): Minimalist Pitch Guidance Ribbon
    private let pitchZoneRoot = SCNNode()
    private let playheadX: Float = -2.20
    private let unitsPerMs: Float = 0.00185
    private let pitchMinY: Float = 1.66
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

    // MARK: - Zone 2 (Center): High-Poly Studio USDZ 3D Asset Showcase
    private let heroAnchorRoot = SCNNode()
    private let heroSpinContainer = SCNNode()
    private var currentModelNode: SCNNode?
    private var cachedPresetNodes: [HeroModelPreset: (node: SCNNode, materials: [SCNMaterial])] = [:]
    private let subtleHaloRingMat = SCNMaterial()
    private let subtleHaloRingNode = SCNNode()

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
    private var launchHostTime: CFTimeInterval = CACurrentMediaTime()
    private var triggeredNoteIds = Set<Int>()
    private var pendingLoadedHero: (node: SCNNode, materials: [SCNMaterial])?
    private let sparkSprite: UIImage

    init(song: SongData) {
        self.song = song
        self.simulator = MatchSimulationEngine(song: song)
        self.sparkSprite = HoloTextureFactory.makeStarParticleSprite()

        setupSceneAndCamera()
        setupStudioPBRIBLAndLights()
        setupTopPitchZone()
        setupCenterHeroStage()
        setupBottomPureBlackLyrics()
        collectBaseMaterials()

        applyColorThemeInternal(.daylightCyanGold)
        loadBundledPresetInternal(.gramophone)
    }

    private func collectBaseMaterials() {
        baseSolidMaterials = [
            pitchGuideMat,
            noteUnsungMat,
            noteMatchedMat,
            playheadOrbMat,
            playheadRingMat,
            subtleHaloRingMat
        ]
    }

    // MARK: - Thread-Safe Public Enqueue API

    func enqueueColorTheme(_ theme: HoloColorTheme) {
        commandLock.lock()
        pendingTheme = theme
        commandLock.unlock()
    }

    func enqueueHeroPreset(_ preset: HeroModelPreset) {
        commandLock.lock()
        pendingPreset = preset
        pendingCustomModelURL = nil
        commandLock.unlock()
    }

    func enqueueCustomUSDZModel(url: URL) {
        commandLock.lock()
        pendingCustomModelURL = url
        pendingPreset = nil
        commandLock.unlock()
    }

    func enqueueOpticalConfig(
        mirrorMode: OpticalMirrorMode,
        scale: Float,
        verticalOffset: Float,
        autoSpin: Bool
    ) {
        commandLock.lock()
        pendingMirrorMode = mirrorMode
        pendingStageScale = scale
        pendingVerticalOffset = verticalOffset
        pendingAutoSpin = autoSpin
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
        let preset = pendingPreset; pendingPreset = nil
        let customURL = pendingCustomModelURL; pendingCustomModelURL = nil
        let loadedHero = pendingLoadedHero; pendingLoadedHero = nil
        let mirror = pendingMirrorMode; pendingMirrorMode = nil
        let scale = pendingStageScale; pendingStageScale = nil
        let vOffset = pendingVerticalOffset; pendingVerticalOffset = nil
        let spin = pendingAutoSpin; pendingAutoSpin = nil
        let vp = pendingViewportSize; pendingViewportSize = nil
        commandLock.unlock()

        if let loadedHero = loadedHero {
            mountHeroModel(node: loadedHero.node, materials: loadedHero.materials)
        }
        if let theme = theme {
            applyColorThemeInternal(theme)
        }
        if let customURL = customURL {
            loadCustomUSDZInternal(url: customURL)
        } else if let preset = preset {
            loadBundledPresetInternal(preset)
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
        if let spin = spin {
            autoSpinEnabled = spin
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
        // Pure OLED #000000 black background for clean Pepper's Ghost floating illusion
        scene.background.contents = UIColor.black

        templateCamera.fieldOfView = 45.0
        templateCamera.zNear = 0.2
        templateCamera.zFar = 60.0
        templateCamera.wantsHDR = false

        let cam = SCNCamera()
        cam.zNear = 0.2
        cam.zFar = 60.0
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
        applyCullMode(flipsWinding: flipsWinding)
    }

    private func applyCullMode(flipsWinding: Bool) {
        let targetCull: SCNCullMode = flipsWinding ? .front : .back
        for mat in baseSolidMaterials {
            mat.cullMode = targetCull
        }
        for mat in loadedModelMaterials {
            if !mat.isDoubleSided {
                mat.cullMode = targetCull
            }
        }
    }

    /// Studio Image-Based Lighting + 3-Point Key/Rim/Fill so PBR USDZ brass, wood & spacesuit shine photorealistically
    private func setupStudioPBRIBLAndLights() {
        scene.lightingEnvironment.contents = HoloTextureFactory.makeStudioEnvironmentMap()
        scene.lightingEnvironment.intensity = 2.35

        let keyLight = SCNLight()
        keyLight.type = .directional
        keyLight.color = UIColor(red: 1.0, green: 0.96, blue: 0.90, alpha: 1.0)
        keyLight.intensity = 1850
        let keyNode = SCNNode()
        keyNode.light = keyLight
        keyNode.position = SCNVector3(4.5, 5.5, 6.5)
        keyNode.look(at: SCNVector3(0, 0.2, 0))
        scene.rootNode.addChildNode(keyNode)

        let rimLight = SCNLight()
        rimLight.type = .directional
        rimLight.color = UIColor(red: 0.45, green: 0.90, blue: 1.0, alpha: 1.0)
        rimLight.intensity = 950
        let rimNode = SCNNode()
        rimNode.light = rimLight
        rimNode.position = SCNVector3(-5.0, 2.5, -4.5)
        rimNode.look(at: SCNVector3(0, 0.2, 0))
        scene.rootNode.addChildNode(rimNode)

        let fillLight = SCNLight()
        fillLight.type = .directional
        fillLight.color = UIColor(red: 1.0, green: 0.88, blue: 0.76, alpha: 1.0)
        fillLight.intensity = 680
        let fillNode = SCNNode()
        fillNode.light = fillLight
        fillNode.position = SCNVector3(-3.5, -3.0, 5.0)
        fillNode.look(at: SCNVector3(0, 0.2, 0))
        scene.rootNode.addChildNode(fillNode)
    }

    // MARK: - Zone 1 (Top): Minimalist Pitch Guidance Ribbon

    private func setupTopPitchZone() {
        pitchZoneRoot.position = SCNVector3(0, 0, 0.55)
        stageRoot.addChildNode(pitchZoneRoot)

        pitchGuideMat.lightingModel = .constant
        pitchGuideMat.diffuse.contents = UIColor(white: 1.0, alpha: 0.14)
        pitchGuideMat.writesToDepthBuffer = false

        let guideLine = SCNBox(width: 7.4, height: 0.012, length: 0.012, chamferRadius: 0.005)
        guideLine.firstMaterial = pitchGuideMat
        let guideNode = SCNNode(geometry: guideLine)
        guideNode.position = SCNVector3(0.45, (pitchMinY + pitchMaxY) * 0.5, -0.05)
        pitchZoneRoot.addChildNode(guideNode)

        let playTick = SCNBox(width: 0.016, height: 0.84, length: 0.016, chamferRadius: 0.006)
        playTick.firstMaterial = pitchGuideMat
        let tickNode = SCNNode(geometry: playTick)
        tickNode.position = SCNVector3(playheadX, (pitchMinY + pitchMaxY) * 0.5, -0.02)
        pitchZoneRoot.addChildNode(tickNode)

        let unitPill = SCNBox(width: 1.0, height: 0.11, length: 0.11, chamferRadius: 0.052)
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

        playheadOrbMat.lightingModel = .constant
        let orbGeo = SCNSphere(radius: 0.10)
        orbGeo.segmentCount = 16
        orbGeo.firstMaterial = playheadOrbMat
        playheadOrbNode.geometry = orbGeo
        playheadOrbNode.position = SCNVector3(playheadX, (pitchMinY + pitchMaxY) * 0.5, 0.08)
        pitchZoneRoot.addChildNode(playheadOrbNode)

        playheadRingMat.lightingModel = .constant
        let ringGeo = SCNTorus(ringRadius: 0.17, pipeRadius: 0.015)
        ringGeo.ringSegmentCount = 24
        ringGeo.firstMaterial = playheadRingMat
        playheadRingNode.geometry = ringGeo
        playheadRingNode.eulerAngles = SCNVector3(Float.pi * 0.5, 0, 0)
        playheadOrbNode.addChildNode(playheadRingNode)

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

    // MARK: - Zone 2 (Center): High-Poly USDZ 3D Model Showcase

    private func setupCenterHeroStage() {
        heroAnchorRoot.position = SCNVector3(0, 0.22, 0.40)
        stageRoot.addChildNode(heroAnchorRoot)
        heroAnchorRoot.addChildNode(heroSpinContainer)

        // Single ultra-subtle grounding halo ring right below the floating 3D model
        subtleHaloRingMat.lightingModel = .constant
        subtleHaloRingMat.writesToDepthBuffer = false
        let haloGeo = SCNTorus(ringRadius: 0.88, pipeRadius: 0.012)
        haloGeo.ringSegmentCount = 56
        haloGeo.firstMaterial = subtleHaloRingMat
        subtleHaloRingNode.geometry = haloGeo
        subtleHaloRingNode.position = SCNVector3(0, -1.08, 0)
        heroAnchorRoot.addChildNode(subtleHaloRingNode)
    }

    private func loadBundledPresetInternal(_ preset: HeroModelPreset) {
        activePreset = preset
        if let cached = cachedPresetNodes[preset] {
            mountHeroModel(node: cached.node, materials: cached.materials)
            return
        }
        guard let url = Bundle.main.url(forResource: preset.resourceName, withExtension: "usdz") else {
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self, let loaded = self.loadAndNormalizeUSDZ(at: url, targetExtent: 2.38) else { return }
            self.commandLock.lock()
            self.cachedPresetNodes[preset] = loaded
            if self.activePreset == preset {
                self.pendingLoadedHero = loaded
            }
            self.commandLock.unlock()
        }
    }

    private func loadCustomUSDZInternal(url: URL) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self, let loaded = self.loadAndNormalizeUSDZ(at: url, targetExtent: 2.38) else { return }
            self.commandLock.lock()
            self.pendingLoadedHero = loaded
            self.commandLock.unlock()
        }
    }

    private func mountHeroModel(node: SCNNode, materials: [SCNMaterial]) {
        currentModelNode?.removeFromParentNode()
        currentModelNode = node
        loadedModelMaterials = materials
        heroSpinContainer.addChildNode(node)

        let flipsWinding = (currentMirrorMode == .verticalFlip || currentMirrorMode == .horizontalFlip)
        applyCullMode(flipsWinding: flipsWinding)
    }

    /// Loads any .usdz/.scn/.obj model, auto-centers its pivot, and scales it to fit the hero showcase cleanly.
    private func loadAndNormalizeUSDZ(at url: URL, targetExtent: Float) -> (node: SCNNode, materials: [SCNMaterial])? {
        guard let loadedScene = try? SCNScene(url: url, options: [
            .checkConsistency: true
        ]) else {
            return nil
        }

        let wrapper = SCNNode()
        let contentContainer = SCNNode()
        for child in loadedScene.rootNode.childNodes {
            contentContainer.addChildNode(child)
        }

        // Compute world bounding box of the imported hierarchy
        let (minV, maxV) = contentContainer.boundingBox
        let dx = maxV.x - minV.x
        let dy = maxV.y - minV.y
        let dz = maxV.z - minV.z
        let maxDim = max(0.0001, max(dx, max(dy, dz)))

        let scaleFactor = targetExtent / maxDim
        let cx = (minV.x + maxV.x) * 0.5
        let cy = (minV.y + maxV.y) * 0.5
        let cz = (minV.z + maxV.z) * 0.5

        contentContainer.scale = SCNVector3(scaleFactor, scaleFactor, scaleFactor)
        contentContainer.position = SCNVector3(-cx * scaleFactor, -cy * scaleFactor, -cz * scaleFactor)
        wrapper.addChildNode(contentContainer)

        // Collect all materials so mirror-mode winding flips never invert USDZ faces
        var mats: [SCNMaterial] = []
        wrapper.enumerateChildNodes { node, _ in
            if let geoMats = node.geometry?.materials {
                mats.append(contentsOf: geoMats)
            }
        }
        return (wrapper, mats)
    }

    // MARK: - Zone 3 (Bottom): 100% Pure Black Dedicated Lyric Stage

    private func setupBottomPureBlackLyrics() {
        configureLyricSlot(activeLyricSlot, baseHeight: 0.80, yPos: -1.64, zPos: 1.10)
        configureLyricSlot(nextLyricSlot, baseHeight: 0.45, yPos: -2.28, zPos: 1.10)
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

    // MARK: - Theme Switching

    private func applyColorThemeInternal(_ theme: HoloColorTheme) {
        colorTheme = theme
        lyricCache.removeAll()
        activeLyricSlot.boundThemeRaw = -1
        nextLyricSlot.boundThemeRaw = -1
        lastRenderedCombo = -1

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
            subtleHaloRingMat.diffuse.contents = cyan.withAlphaComponent(0.32)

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
            subtleHaloRingMat.diffuse.contents = rose.withAlphaComponent(0.32)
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

        updateCenterHeroModel(tSec: tSec, bass: spectrum.bass)
        updateTopPitchRibbon(timeMs: timeMs, tSec: tSec)
        updateBottomLyrics(timeMs: timeMs)
        updateScoreDisplay(timeMs: timeMs)

        SCNTransaction.commit()
    }

    private func updateCenterHeroModel(tSec: Float, bass: Float) {
        let elapsed = Float(CACurrentMediaTime() - launchHostTime)
        if autoSpinEnabled {
            // Smooth 360° museum showcase spin starting front-facing!
            heroSpinContainer.eulerAngles.y = 0.28 + elapsed * 0.36
            heroSpinContainer.position.y = sin(elapsed * 1.15) * 0.05
        } else {
            // Gentle front-facing breathing sway
            heroSpinContainer.eulerAngles.y = sin(elapsed * 0.55) * 0.28
            heroSpinContainer.position.y = sin(elapsed * 1.0) * 0.04
        }

        let ringPulse = 0.96 + bass * 0.10
        subtleHaloRingNode.scale = SCNVector3(ringPulse, 1.0, ringPulse)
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
