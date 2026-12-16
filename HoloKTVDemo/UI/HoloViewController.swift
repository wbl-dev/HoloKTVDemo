import UIKit
import SceneKit
import UniformTypeIdentifiers
import QuartzCore

final class HoloViewController: UIViewController, SCNSceneRendererDelegate, UIDocumentPickerDelegate {

    private let song: SongData
    private let audioEngine = HoloAudioEngine()
    private let stageController: HoloStageSceneController

    private let stageContainer = UIView()
    private let scnView = SCNView(frame: .zero, options: [
        SCNView.Option.preferredRenderingAPI.rawValue: NSNumber(value: SCNRenderingAPI.metal.rawValue)
    ])

    // Optical & Wooden-Box Calibration State
    private var mirrorMode: OpticalMirrorMode = .direct
    private var activeDepthPreset: CameraDepthPreset = .boxPopForward
    private var stageScale: CGFloat = 0.95
    private var horizontalBoxFit: CGFloat = 0.80     // Fits 13cm wooden box window horizontally while keeping tall vertical height!
    private var verticalStageOffset: CGFloat = 0.02  // Keeps complete floating emitter ring cleanly inside reflection window
    private var autoParallaxEnabled: Bool = true

    // Auto-hiding Fullscreen HUD Overlay
    private let hudContainer = UIView()
    private let topBar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
    private let bottomBar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))

    private var depthSeg: UISegmentedControl!
    private var mirrorSeg: UISegmentedControl!
    private let parallaxBtn = UIButton(type: .system)
    private let scaleLabel = UILabel()
    private let playPauseButton = UIButton(type: .system)
    private let vocalModeBtn = UIButton(type: .system)
    private let timeLabel = UILabel()
    private let timelineSlider = UISlider()
    private var isScrubbingSlider = false

    private var frameCounter: Int = 0
    private var hudHideTimer: Timer?

    init() {
        let loadedSong = SongParser.loadBundledChengdu()
        self.song = loadedSong
        self.stageController = HoloStageSceneController(song: loadedSong)
        super.init(nibName: nil, bundle: nil)
        self.audioEngine.totalDurationMs = loadedSong.totalDurationMs
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var shouldAutorotate: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        UIApplication.shared.isIdleTimerDisabled = true

        setupStageView()
        setupHUD()
        setupGestures()

        applyLaunchArgumentsIfNeeded()
        syncOpticalTransform()

        audioEngine.seek(toMs: 16_200.0)
        audioEngine.play()
        updatePlayButtonAppearance()
        scheduleHUDAutoHide()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if UIScreen.main.brightness < 0.90 {
            UIScreen.main.brightness = 1.0
        }
        requestLandscapeGeometryUpdate()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        stageController.enqueueViewportSize(scnView.bounds.size)
    }

    private func applyLaunchArgumentsIfNeeded() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--hide-hud") {
            hudContainer.alpha = 0.0
        }
        if args.contains("--wood-box") {
            mirrorMode = .verticalFlip
            mirrorSeg?.selectedSegmentIndex = OpticalMirrorMode.verticalFlip.rawValue
        }
        if args.contains("--hyper-pop") {
            activeDepthPreset = .hyperPopOut
            depthSeg?.selectedSegmentIndex = CameraDepthPreset.hyperPopOut.rawValue
            stageController.enqueueDepthPreset(.hyperPopOut)
        }
    }

    private func requestLandscapeGeometryUpdate() {
        if #available(iOS 16.0, *), let windowScene = view.window?.windowScene {
            let current = windowScene.interfaceOrientation
            let targetMask: UIInterfaceOrientationMask = (current == .landscapeLeft) ? .landscapeLeft : .landscapeRight
            let prefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: targetMask)
            windowScene.requestGeometryUpdate(prefs) { _ in }
            setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }

    // MARK: - Stage View & Thread-Safe SceneKit Renderer Delegate

    private func setupStageView() {
        stageContainer.backgroundColor = .black
        stageContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stageContainer)

        scnView.backgroundColor = .black
        scnView.scene = stageController.scene
        scnView.pointOfView = stageController.cameraNode
        scnView.antialiasingMode = .none
        scnView.delegate = self
        scnView.isPlaying = true
        scnView.rendersContinuously = true
        scnView.preferredFramesPerSecond = 60
        scnView.translatesAutoresizingMaskIntoConstraints = false
        stageContainer.addSubview(scnView)

        NSLayoutConstraint.activate([
            stageContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stageContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stageContainer.topAnchor.constraint(equalTo: view.topAnchor),
            stageContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            scnView.leadingAnchor.constraint(equalTo: stageContainer.leadingAnchor),
            scnView.trailingAnchor.constraint(equalTo: stageContainer.trailingAnchor),
            scnView.topAnchor.constraint(equalTo: stageContainer.topAnchor),
            scnView.bottomAnchor.constraint(equalTo: stageContainer.bottomAnchor)
        ])
    }

    func renderer(_ renderer: any SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let nowMs = audioEngine.currentTimeMs
        let spec = audioEngine.spectrumLevels(at: nowMs)

        stageController.updateOnRenderThread(timeMs: nowMs, spectrum: spec)

        frameCounter += 1
        if frameCounter % 4 == 0 {
            let totalMs = song.totalDurationMs
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if !self.isScrubbingSlider {
                    self.timelineSlider.value = Float(nowMs)
                }
                self.timeLabel.text = "\(self.formatTime(ms: nowMs)) / \(self.formatTime(ms: totalMs))"
            }
        }
    }

    private func syncOpticalTransform() {
        let hFit: Float = (activeDepthPreset == .classicGridStage) ? 1.0 : Float(horizontalBoxFit)
        stageController.enqueueOpticalConfig(
            mirrorMode: mirrorMode,
            scale: Float(stageScale),
            horizontalFit: hFit,
            verticalOffset: Float(verticalStageOffset),
            autoParallax: autoParallaxEnabled
        )
        scaleLabel.text = "\(Int(round(stageScale * 100)))%"
    }

    // MARK: - Collapsible Hologram Studio HUD

    private func setupHUD() {
        hudContainer.backgroundColor = .clear
        hudContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hudContainer)

        NSLayoutConstraint.activate([
            hudContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hudContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hudContainer.topAnchor.constraint(equalTo: view.topAnchor),
            hudContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        topBar.layer.cornerRadius = 18
        topBar.clipsToBounds = true
        topBar.translatesAutoresizingMaskIntoConstraints = false
        hudContainer.addSubview(topBar)

        depthSeg = UISegmentedControl(items: CameraDepthPreset.allCases.map(\.title))
        depthSeg.selectedSegmentIndex = CameraDepthPreset.boxPopForward.rawValue
        depthSeg.apportionsSegmentWidthsByContent = true
        depthSeg.selectedSegmentTintColor = UIColor(red: 0.88, green: 0.54, blue: 0.14, alpha: 0.95)
        depthSeg.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 11.0, weight: .bold)], for: .normal)
        depthSeg.setContentCompressionResistancePriority(.required, for: .horizontal)
        depthSeg.addTarget(self, action: #selector(onDepthChanged(_:)), for: .valueChanged)

        let themeSeg = UISegmentedControl(items: HoloColorTheme.allCases.map(\.title))
        themeSeg.selectedSegmentIndex = HoloColorTheme.daylightCyanGold.rawValue
        themeSeg.apportionsSegmentWidthsByContent = true
        themeSeg.selectedSegmentTintColor = UIColor(red: 0.0, green: 0.68, blue: 0.82, alpha: 0.95)
        themeSeg.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 11.0, weight: .bold)], for: .normal)
        themeSeg.setContentCompressionResistancePriority(.required, for: .horizontal)
        themeSeg.addTarget(self, action: #selector(onThemeChanged(_:)), for: .valueChanged)

        mirrorSeg = UISegmentedControl(items: OpticalMirrorMode.allCases.map(\.title))
        mirrorSeg.selectedSegmentIndex = mirrorMode.rawValue
        mirrorSeg.apportionsSegmentWidthsByContent = true
        mirrorSeg.selectedSegmentTintColor = UIColor(red: 0.95, green: 0.22, blue: 0.45, alpha: 0.92)
        mirrorSeg.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 11.0, weight: .semibold)], for: .normal)
        mirrorSeg.setContentCompressionResistancePriority(.required, for: .horizontal)
        mirrorSeg.addTarget(self, action: #selector(onMirrorChanged(_:)), for: .valueChanged)

        parallaxBtn.setTitle("🌀微动", for: .normal)
        parallaxBtn.setTitleColor(.white, for: .normal)
        parallaxBtn.titleLabel?.font = .systemFont(ofSize: 11.0, weight: .semibold)
        parallaxBtn.backgroundColor = UIColor(red: 0.14, green: 0.68, blue: 0.50, alpha: 0.88)
        parallaxBtn.layer.cornerRadius = 12
        parallaxBtn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        parallaxBtn.setContentHuggingPriority(.required, for: .horizontal)
        parallaxBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        parallaxBtn.addTarget(self, action: #selector(onToggleParallax), for: .touchUpInside)

        let nudgeDownBtn = makePillButton(title: "▼前沉", bgColor: UIColor(white: 1.0, alpha: 0.15), action: #selector(onNudgeDown))
        let nudgeUpBtn = makePillButton(title: "▲上移", bgColor: UIColor(white: 1.0, alpha: 0.15), action: #selector(onNudgeUp))

        let zoomOutBtn = makePillButton(title: "－", bgColor: UIColor(white: 1.0, alpha: 0.14), action: #selector(onZoomOut))
        scaleLabel.text = "95%"
        scaleLabel.font = .monospacedDigitSystemFont(ofSize: 11.0, weight: .bold)
        scaleLabel.textColor = .white
        scaleLabel.setContentHuggingPriority(.required, for: .horizontal)
        scaleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let zoomInBtn = makePillButton(title: "＋", bgColor: UIColor(white: 1.0, alpha: 0.14), action: #selector(onZoomIn))

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let topStack = UIStackView(arrangedSubviews: [
            depthSeg,
            themeSeg,
            mirrorSeg,
            parallaxBtn,
            spacer,
            nudgeDownBtn,
            nudgeUpBtn,
            zoomOutBtn,
            scaleLabel,
            zoomInBtn
        ])
        topStack.axis = .horizontal
        topStack.alignment = .center
        topStack.spacing = 6
        topStack.translatesAutoresizingMaskIntoConstraints = false
        topBar.contentView.addSubview(topStack)

        bottomBar.layer.cornerRadius = 18
        bottomBar.clipsToBounds = true
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        hudContainer.addSubview(bottomBar)

        playPauseButton.tintColor = .white
        playPauseButton.backgroundColor = UIColor(red: 0.0, green: 0.72, blue: 0.88, alpha: 0.95)
        playPauseButton.layer.cornerRadius = 17
        playPauseButton.widthAnchor.constraint(equalToConstant: 60).isActive = true
        playPauseButton.heightAnchor.constraint(equalToConstant: 34).isActive = true
        playPauseButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .bold)
        playPauseButton.addTarget(self, action: #selector(onPlayPauseTapped), for: .touchUpInside)

        timeLabel.text = "00:16 / 04:54"
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        timeLabel.textColor = .white
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        timelineSlider.minimumValue = 0.0
        timelineSlider.maximumValue = Float(song.totalDurationMs)
        timelineSlider.value = 16_200.0
        timelineSlider.minimumTrackTintColor = UIColor(red: 0.0, green: 0.90, blue: 1.0, alpha: 1.0)
        timelineSlider.maximumTrackTintColor = UIColor(white: 1.0, alpha: 0.22)
        timelineSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        timelineSlider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        timelineSlider.addTarget(self, action: #selector(onSliderTouchDown), for: .touchDown)
        timelineSlider.addTarget(self, action: #selector(onSliderValueChanged(_:)), for: .valueChanged)
        timelineSlider.addTarget(self, action: #selector(onSliderTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        vocalModeBtn.setTitle("🎤原唱", for: .normal)
        vocalModeBtn.setTitleColor(.white, for: .normal)
        vocalModeBtn.titleLabel?.font = .systemFont(ofSize: 11.0, weight: .semibold)
        vocalModeBtn.backgroundColor = UIColor(red: 0.68, green: 0.28, blue: 0.85, alpha: 0.90)
        vocalModeBtn.layer.cornerRadius = 12
        vocalModeBtn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        vocalModeBtn.setContentHuggingPriority(.required, for: .horizontal)
        vocalModeBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        vocalModeBtn.addTarget(self, action: #selector(onToggleVocalTrack), for: .touchUpInside)

        let woodBoxPresetBtn = makePillButton(
            title: "📦一键木盒",
            bgColor: UIColor(red: 0.72, green: 0.44, blue: 0.16, alpha: 0.94),
            action: #selector(onWoodBoxPresetTapped)
        )
        let jumpVerse = makePillButton(title: "开唱 0:16", bgColor: UIColor(white: 1.0, alpha: 0.14), action: #selector(jumpToVerse))
        let jumpPreChorus = makePillButton(title: "成都 1:07", bgColor: UIColor(white: 1.0, alpha: 0.14), action: #selector(jumpToChengduHook))
        let jumpChorus = makePillButton(title: "副歌 1:23", bgColor: UIColor(white: 1.0, alpha: 0.14), action: #selector(jumpToChorus))

        let burstBtn = makePillButton(
            title: "🎉 暴击",
            bgColor: UIColor(red: 0.96, green: 0.56, blue: 0.12, alpha: 0.92),
            action: #selector(onManualPerfectBurst)
        )

        let importWavBtn = makePillButton(
            title: "📂音频",
            bgColor: UIColor(red: 0.22, green: 0.48, blue: 0.95, alpha: 0.88),
            action: #selector(onImportAudioTapped)
        )

        let bottomStack = UIStackView(arrangedSubviews: [
            playPauseButton,
            timeLabel,
            timelineSlider,
            vocalModeBtn,
            woodBoxPresetBtn,
            jumpVerse,
            jumpPreChorus,
            jumpChorus,
            burstBtn,
            importWavBtn
        ])
        bottomStack.axis = .horizontal
        bottomStack.alignment = .center
        bottomStack.spacing = 7
        bottomStack.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.contentView.addSubview(bottomStack)

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            topBar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            topBar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
            topBar.heightAnchor.constraint(equalToConstant: 46),

            topStack.leadingAnchor.constraint(equalTo: topBar.contentView.leadingAnchor, constant: 8),
            topStack.trailingAnchor.constraint(equalTo: topBar.contentView.trailingAnchor, constant: -8),
            topStack.centerYAnchor.constraint(equalTo: topBar.contentView.centerYAnchor),

            bottomBar.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
            bottomBar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            bottomBar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
            bottomBar.heightAnchor.constraint(equalToConstant: 50),

            bottomStack.leadingAnchor.constraint(equalTo: bottomBar.contentView.leadingAnchor, constant: 10),
            bottomStack.trailingAnchor.constraint(equalTo: bottomBar.contentView.trailingAnchor, constant: -10),
            bottomStack.centerYAnchor.constraint(equalTo: bottomBar.contentView.centerYAnchor)
        ])
    }

    private func makePillButton(title: String, bgColor: UIColor, action: Selector) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setTitle(title, for: .normal)
        btn.setTitleColor(.white, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 11.0, weight: .semibold)
        btn.backgroundColor = bgColor
        btn.layer.cornerRadius = 12
        btn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        btn.setContentHuggingPriority(.required, for: .horizontal)
        btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        btn.addTarget(self, action: action, for: .touchUpInside)
        return btn
    }

    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(onBackgroundTapped(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinchStage(_:)))
        view.addGestureRecognizer(pinch)

        // Single-finger vertical drag smoothly adjusts hologram vertical/front grounding inside the wooden box!
        let pan = UIPanGestureRecognizer(target: self, action: #selector(onPanAdjustStagePosition(_:)))
        pan.maximumNumberOfTouches = 1
        scnView.addGestureRecognizer(pan)
    }

    private func formatTime(ms: Double) -> String {
        let totalSec = max(0, Int(ms / 1000.0))
        return String(format: "%02d:%02d", totalSec / 60, totalSec % 60)
    }

    // MARK: - Actions & HUD Auto-Hide

    @objc private func onBackgroundTapped(_ recognizer: UITapGestureRecognizer) {
        let loc = recognizer.location(in: view)
        if hudContainer.alpha > 0.5 {
            if topBar.frame.contains(loc) || bottomBar.frame.contains(loc) {
                scheduleHUDAutoHide()
                return
            }
            setHUDVisible(false)
        } else {
            setHUDVisible(true)
            scheduleHUDAutoHide()
        }
    }

    @objc private func onPinchStage(_ recognizer: UIPinchGestureRecognizer) {
        if recognizer.state == .changed {
            stageScale = max(0.30, min(1.25, stageScale * recognizer.scale))
            recognizer.scale = 1.0
            syncOpticalTransform()
        }
    }

    @objc private func onPanAdjustStagePosition(_ recognizer: UIPanGestureRecognizer) {
        let delta = recognizer.translation(in: scnView)
        recognizer.setTranslation(.zero, in: scnView)
        let h = max(200.0, scnView.bounds.height)
        let sign: CGFloat = (mirrorMode == .verticalFlip) ? 1.0 : -1.0
        verticalStageOffset = max(-1.5, min(1.5, verticalStageOffset + sign * (delta.y / h) * 2.4))
        horizontalBoxFit = max(0.58, min(1.05, horizontalBoxFit + (delta.x / max(300.0, scnView.bounds.width)) * 0.45))
        syncOpticalTransform()
    }

    private func setHUDVisible(_ visible: Bool) {
        UIView.animate(withDuration: 0.25) {
            self.hudContainer.alpha = visible ? 1.0 : 0.0
        }
    }

    private func scheduleHUDAutoHide() {
        hudHideTimer?.invalidate()
        hudHideTimer = Timer.scheduledTimer(withTimeInterval: 4.5, repeats: false) { [weak self] _ in
            guard let self = self, !self.isScrubbingSlider else { return }
            self.setHUDVisible(false)
        }
    }

    @objc private func onToggleVocalTrack() {
        let nextAccompany = !audioEngine.isAccompanyMode
        if audioEngine.switchTrack(accompany: nextAccompany) {
            vocalModeBtn.setTitle(nextAccompany ? "🎵伴奏" : "🎤原唱", for: .normal)
            vocalModeBtn.backgroundColor = nextAccompany
                ? UIColor(red: 0.16, green: 0.58, blue: 0.78, alpha: 0.90)
                : UIColor(red: 0.68, green: 0.28, blue: 0.85, alpha: 0.90)
        }
        scheduleHUDAutoHide()
    }

    @objc private func onToggleParallax() {
        autoParallaxEnabled.toggle()
        parallaxBtn.backgroundColor = autoParallaxEnabled
            ? UIColor(red: 0.14, green: 0.68, blue: 0.50, alpha: 0.88)
            : UIColor(white: 1.0, alpha: 0.16)
        syncOpticalTransform()
        scheduleHUDAutoHide()
    }

    @objc private func onNudgeDown() {
        // Moves hologram lower in stage Y -> grounds closer to the bottom-front pivot of the 45° film!
        verticalStageOffset = max(-1.5, verticalStageOffset - 0.16)
        syncOpticalTransform()
        scheduleHUDAutoHide()
    }

    @objc private func onNudgeUp() {
        verticalStageOffset = min(1.5, verticalStageOffset + 0.16)
        syncOpticalTransform()
        scheduleHUDAutoHide()
    }

    @objc private func onWoodBoxPresetTapped() {
        // Calibrated 1-tap preset for the 13cm × 9.5cm × 10.5cm wooden hologram box:
        // - `📦盒中前跃` forward-popping gridless stage
        // - `45°↕` optical vertical flip
        // - `96%` tall vertical presence + `78%` horizontal fit (no tiny postage-stamp shrinking!)
        // - `-0.26` grounded vertical offset bringing pedestal closer to front-bottom of 45° film
        activeDepthPreset = .boxPopForward
        depthSeg.selectedSegmentIndex = CameraDepthPreset.boxPopForward.rawValue
        stageController.enqueueDepthPreset(.boxPopForward)

        mirrorMode = .verticalFlip
        mirrorSeg.selectedSegmentIndex = OpticalMirrorMode.verticalFlip.rawValue

        stageScale = 0.94
        horizontalBoxFit = 0.78
        verticalStageOffset = 0.02
        autoParallaxEnabled = true
        parallaxBtn.backgroundColor = UIColor(red: 0.14, green: 0.68, blue: 0.50, alpha: 0.88)

        syncOpticalTransform()
        scheduleHUDAutoHide()
    }

    @objc private func onThemeChanged(_ sender: UISegmentedControl) {
        if let theme = HoloColorTheme(rawValue: sender.selectedSegmentIndex) {
            stageController.enqueueColorTheme(theme)
            let isDaylight = (theme == .daylightCyanGold)
            sender.selectedSegmentTintColor = isDaylight
                ? UIColor(red: 0.0, green: 0.68, blue: 0.82, alpha: 0.95)
                : UIColor(red: 0.95, green: 0.22, blue: 0.45, alpha: 0.92)
            timelineSlider.minimumTrackTintColor = isDaylight
                ? UIColor(red: 0.0, green: 0.90, blue: 1.0, alpha: 1.0)
                : UIColor(red: 1.0, green: 0.28, blue: 0.52, alpha: 1.0)
            playPauseButton.backgroundColor = isDaylight
                ? UIColor(red: 0.0, green: 0.72, blue: 0.88, alpha: 0.95)
                : UIColor(red: 1.0, green: 0.22, blue: 0.46, alpha: 0.92)
        }
        scheduleHUDAutoHide()
    }

    @objc private func onMirrorChanged(_ sender: UISegmentedControl) {
        if let mode = OpticalMirrorMode(rawValue: sender.selectedSegmentIndex) {
            mirrorMode = mode
            syncOpticalTransform()
        }
        scheduleHUDAutoHide()
    }

    @objc private func onDepthChanged(_ sender: UISegmentedControl) {
        if let preset = CameraDepthPreset(rawValue: sender.selectedSegmentIndex) {
            activeDepthPreset = preset
            stageController.enqueueDepthPreset(preset)
            syncOpticalTransform()
        }
        scheduleHUDAutoHide()
    }

    @objc private func onZoomOut() {
        stageScale = max(0.30, stageScale - 0.05)
        syncOpticalTransform()
        scheduleHUDAutoHide()
    }

    @objc private func onZoomIn() {
        stageScale = min(1.25, stageScale + 0.05)
        syncOpticalTransform()
        scheduleHUDAutoHide()
    }

    @objc private func onPlayPauseTapped() {
        audioEngine.togglePlayPause()
        updatePlayButtonAppearance()
        scheduleHUDAutoHide()
    }

    private func updatePlayButtonAppearance() {
        playPauseButton.setTitle(audioEngine.isPlaying ? "暂停" : "播放", for: .normal)
    }

    @objc private func onSliderTouchDown() {
        isScrubbingSlider = true
        hudHideTimer?.invalidate()
    }

    @objc private func onSliderValueChanged(_ sender: UISlider) {
        audioEngine.seek(toMs: Double(sender.value))
    }

    @objc private func onSliderTouchUp() {
        isScrubbingSlider = false
        scheduleHUDAutoHide()
    }

    @objc private func jumpToVerse() {
        audioEngine.seek(toMs: 16_200.0)
        if !audioEngine.isPlaying { audioEngine.play(); updatePlayButtonAppearance() }
        scheduleHUDAutoHide()
    }

    @objc private func jumpToChengduHook() {
        audioEngine.seek(toMs: 67_200.0)
        if !audioEngine.isPlaying { audioEngine.play(); updatePlayButtonAppearance() }
        scheduleHUDAutoHide()
    }

    @objc private func jumpToChorus() {
        audioEngine.seek(toMs: 83_200.0)
        if !audioEngine.isPlaying { audioEngine.play(); updatePlayButtonAppearance() }
        scheduleHUDAutoHide()
    }

    @objc private func onManualPerfectBurst() {
        stageController.enqueueManualPerfectShowcase()
        scheduleHUDAutoHide()
    }

    @objc private func onImportAudioTapped() {
        hudHideTimer?.invalidate()
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.audio, .wav, .mp3, .mpeg4Audio], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        if audioEngine.loadAudioFile(url: url, displayName: url.lastPathComponent) {
            audioEngine.play()
            updatePlayButtonAppearance()
        }
        scheduleHUDAutoHide()
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        scheduleHUDAutoHide()
    }
}
