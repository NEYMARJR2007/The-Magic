import SwiftUI
import UIKit
import AVFoundation

struct ConchStageContainer: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> ConchStageViewController {
        return ConchStageViewController()
    }

    func updateUIViewController(_ uiViewController: ConchStageViewController, context: Context) {}
}

final class ConchStageViewController: UIViewController, AVAudioPlayerDelegate {
    private struct ConchAnswer {
        let imageName: String
        let soundName: String
        let yCenterDesign: CGFloat
        let displayDuration: TimeInterval
    }

    private let answers: [ConchAnswer] = [
        ConchAnswer(imageName: "ans_yes", soundName: "yes", yCenterDesign: 1850.0, displayDuration: 1.25),
        ConchAnswer(imageName: "ans_no", soundName: "no", yCenterDesign: 1836.0, displayDuration: 1.50),
        ConchAnswer(imageName: "ans_no_sharp", soundName: "no_sharp", yCenterDesign: 1836.0, displayDuration: 1.45),
        ConchAnswer(imageName: "ans_no_long", soundName: "no_long", yCenterDesign: 1836.0, displayDuration: 1.90),
        ConchAnswer(imageName: "ans_maybe_someday", soundName: "maybe_someday", yCenterDesign: 1838.0, displayDuration: 1.50),
        ConchAnswer(imageName: "ans_i_dont_think_so", soundName: "i_dont_think_so", yCenterDesign: 1838.0, displayDuration: 1.75)
    ]

    private var shuffledIndices: [Int] = []
    private var lastAnswerIndex: Int = -1

    private let bgView = UIImageView()
    private let shellView = UIImageView()
    private let rippleContainer = UIView()
    private let stringOverlayView = UIView()
    private let stringOutlineLayer = CAShapeLayer()
    private let stringFillLayer = CAShapeLayer()
    private let ringView = UIImageView()
    private let answerView = UIImageView()

    // Exact 1080 x 2340 design coordinate space matching bg_clean.png & conch_shell.png
    private let designW: CGFloat = 1080.0
    private let designH: CGFloat = 2340.0
    private let shellBaseCenterDesign = CGPoint(x: 545.0, y: 1190.0)
    private let shellSizeDesign = CGSize(width: 750.0, height: 1120.0)
    private let anchorBaseDesign = CGPoint(x: 548.0, y: 1047.0)
    private let restRingBaseDesign = CGPoint(x: 572.0, y: 972.0)
    private let ringDiameterDesign: CGFloat = 104.0
    private let ringEdgeRadiusDesign: CGFloat = 43.0
    // v20: reference video — the string stretches almost to the screen edges (title / grass)
    private let maxPullRadiusDesign: CGFloat = 1250.0
    private let ripplePullRefDesign: CGFloat = 420.0
    private let restingRingAngle: CGFloat = -0.30

    private var currentBobOffsetY: CGFloat = 0.0
    private var ringOffsetFromRest: CGPoint = .zero
    private var ringVelocity: CGPoint = .zero
    private var isDraggingRing = false
    private var maxPullDuringDrag: CGFloat = 0.0
    private var touchStartPoint: CGPoint = .zero
    // v19: explicit intro state so background music can never start before the intro sentence ends
    private enum IntroState { case notStarted, playing, finished }
    private var introState: IntroState = .notStarted
    private var answerToken = UUID()

    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0

    private var bgPlayer: AVAudioPlayer?
    private var introPlayer: AVAudioPlayer?
    private var activeVoicePlayer: AVAudioPlayer?
    private var preloadedVoices: [String: AVAudioPlayer] = [:]

    // v21: measured in the reference — the music plays at the file's full level and is NOT
    // lowered while the conch talks (gain stayed 1.0 through every answer).
    private let normalBgVolume: Float = 1.0
    private let duckedBgVolume: Float = 1.0

    // v21: ratchet "tick" sound that the original plays while the string is being pulled
    private var ratchetPlayer: AVAudioPlayer?
    private var lastDragPoint: CGPoint = .zero
    private var lastDragTime: CFTimeInterval = 0

    private let impactSoft = UIImpactFeedbackGenerator(style: .light)
    private let impactSnap = UIImpactFeedbackGenerator(style: .medium)

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.14, green: 0.52, blue: 0.80, alpha: 1.0)
        view.isMultipleTouchEnabled = false

        setupViews()
        setupAudio()
        setupLifecycleObservers()
        startDisplayLink()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // v19: no fixed delay + "give up if not active" guard (that could skip the intro entirely
        // on a slow cold launch). The intro starts on the first moment the app is truly active.
        startIntroIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutStageElements()
    }

    deinit {
        displayLink?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    private func setupViews() {
        bgView.image = loadPNG("bg_clean")
        bgView.contentMode = .scaleAspectFill
        bgView.clipsToBounds = true
        bgView.isOpaque = true
        bgView.isUserInteractionEnabled = false
        view.addSubview(bgView)

        shellView.image = loadPNG("conch_shell")
        shellView.contentMode = .scaleToFill
        shellView.isUserInteractionEnabled = false
        view.addSubview(shellView)

        rippleContainer.isUserInteractionEnabled = false
        rippleContainer.alpha = 0.88
        view.addSubview(rippleContainer)

        // String overlay ABOVE conch shell so the string never disappears behind the shell
        stringOverlayView.backgroundColor = .clear
        stringOverlayView.isUserInteractionEnabled = false
        view.addSubview(stringOverlayView)

        stringOutlineLayer.fillColor = UIColor.clear.cgColor
        stringOutlineLayer.strokeColor = UIColor(red: 0.24, green: 0.14, blue: 0.16, alpha: 1.0).cgColor
        stringOutlineLayer.lineCap = .round
        stringOverlayView.layer.addSublayer(stringOutlineLayer)

        stringFillLayer.fillColor = UIColor.clear.cgColor
        // v20: reference = one solid light-pink stroke, no dark outline (measured rgb 240,197,205)
        stringOutlineLayer.isHidden = true
        stringFillLayer.strokeColor = UIColor(red: 240.0/255.0, green: 197.0/255.0, blue: 205.0/255.0, alpha: 1.0).cgColor
        stringFillLayer.lineCap = .round
        stringOverlayView.layer.addSublayer(stringFillLayer)

        // Authentic cartoon pull ring on top of the string
        ringView.image = loadPNG("pull_ring")
        ringView.contentMode = .scaleToFill
        ringView.isUserInteractionEnabled = false
        view.addSubview(ringView)

        answerView.contentMode = .scaleToFill
        answerView.alpha = 0.0
        answerView.isUserInteractionEnabled = false
        view.addSubview(answerView)

        layoutStageElements()
    }

    private func loadPNG(_ name: String) -> UIImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = UIImage(contentsOfFile: url.path) {
            return img
        }
        return UIImage(named: name)
    }

    private func setupAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.soloAmbient, mode: .default)
        try? session.setActive(true)

        if let bgURL = Bundle.main.url(forResource: "bg_music", withExtension: "m4a") {
            bgPlayer = try? AVAudioPlayer(contentsOf: bgURL)
            bgPlayer?.numberOfLoops = -1
            bgPlayer?.volume = normalBgVolume
            bgPlayer?.prepareToPlay()
        }

        if let introURL = Bundle.main.url(forResource: "spongebob_intro", withExtension: "m4a") {
            if let rURL = Bundle.main.url(forResource: "drag_ratchet", withExtension: "wav") {
                ratchetPlayer = try? AVAudioPlayer(contentsOf: rURL)
                ratchetPlayer?.numberOfLoops = -1
                ratchetPlayer?.volume = 0.0
                ratchetPlayer?.prepareToPlay()
            }
            introPlayer = try? AVAudioPlayer(contentsOf: introURL)
            introPlayer?.delegate = self
            introPlayer?.volume = 1.0
            introPlayer?.prepareToPlay()
        }

        for ans in answers {
            if let url = Bundle.main.url(forResource: ans.soundName, withExtension: "m4a"),
               let player = try? AVAudioPlayer(contentsOf: url) {
                player.delegate = self
                player.volume = 1.0
                player.prepareToPlay()
                preloadedVoices[ans.soundName] = player
            }
        }
    }

    private func startIntroIfNeeded() {
        guard introState != .finished, introState != .playing else { return }
        guard isViewLoaded, view.window != nil,
              UIApplication.shared.applicationState == .active else { return }

        try? AVAudioSession.sharedInstance().setActive(true)
        guard let intro = introPlayer else {
            introState = .finished
            startBackgroundMusic(volume: normalBgVolume)
            return
        }
        introState = .playing
        intro.currentTime = 0
        intro.prepareToPlay()
        // Schedule on the audio hardware clock instead of play(): the output route is already
        // running when the first sample is due, so the first syllable is never swallowed.
        intro.play(atTime: intro.deviceCurrentTime + 0.12)
    }

    private func startBackgroundMusic(volume: Float) {
        guard UIApplication.shared.applicationState == .active, let bg = bgPlayer else { return }
        bg.volume = volume
        if !bg.isPlaying { bg.play() }
    }

    /// pause() + rewind instead of stop(): stop() un-prepares AVAudioPlayer, which adds decode
    /// latency on the next play() and clips the first syllable of the answer.
    private func haltAndRewind(_ player: AVAudioPlayer?) {
        guard let player = player else { return }
        player.pause()
        player.currentTime = 0
        player.prepareToPlay()
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if player === introPlayer {
            introState = .finished
            player.prepareToPlay()
            if activeVoicePlayer == nil {
                startBackgroundMusic(volume: normalBgVolume)
            }
        } else if player === activeVoicePlayer {
            player.prepareToPlay()
            activeVoicePlayer = nil
            if UIApplication.shared.applicationState == .active {
                bgPlayer?.setVolume(normalBgVolume, fadeDuration: 0.22)
            }
        }
    }

    private func setupLifecycleObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleImmediateStopAudio),
            name: NSNotification.Name("MagicConchStopAudio"),
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleImmediateStopAudio),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleImmediateStopAudio),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: NSNotification.Name("MagicConchResumeAudio"),
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func handleImmediateStopAudio() {
        // Interrupted intro is replayed from the start next time the app is active
        if introState == .playing { introState = .notStarted }
        haltAndRewind(introPlayer)
        haltAndRewind(activeVoicePlayer)
        activeVoicePlayer = nil
        bgPlayer?.pause()
        hideCurrentAnswerImmediately()
        stopRatchet()
        if isDraggingRing { isDraggingRing = false }
    }

    @objc private func handleDidBecomeActive() {
        guard UIApplication.shared.applicationState == .active else { return }
        // v19 fix: at cold launch didBecomeActive arrived ~0.2s before the delayed intro and
        // started bg_music on top of it. Background music now only resumes after the intro.
        if introState != .finished {
            startIntroIfNeeded()
        } else if introPlayer?.isPlaying != true {
            try? AVAudioSession.sharedInstance().setActive(true)
            startBackgroundMusic(volume: (activeVoicePlayer != nil) ? duckedBgVolume : normalBgVolume)
        }
    }

    private func stageMetrics() -> (scale: CGFloat, offsetX: CGFloat, offsetY: CGFloat) {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else {
            return (1.0, 0.0, 0.0)
        }
        let scale = max(bounds.width / designW, bounds.height / designH)
        let offsetX = (bounds.width - designW * scale) * 0.5
        let offsetY = (bounds.height - designH * scale) * 0.5
        return (scale, offsetX, offsetY)
    }

    private func viewPoint(fromDesign pt: CGPoint) -> CGPoint {
        let m = stageMetrics()
        return CGPoint(x: m.offsetX + pt.x * m.scale, y: m.offsetY + pt.y * m.scale)
    }

    private func liveAnchorPoint() -> CGPoint {
        let base = viewPoint(fromDesign: anchorBaseDesign)
        return CGPoint(x: base.x, y: base.y + currentBobOffsetY)
    }

    private func liveRestRingCenter() -> CGPoint {
        let base = viewPoint(fromDesign: restRingBaseDesign)
        return CGPoint(x: base.x, y: base.y + currentBobOffsetY)
    }

    private func layoutStageElements() {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        bgView.frame = bounds
        stringOverlayView.frame = bounds

        let m = stageMetrics()
        let shellCenter = viewPoint(fromDesign: shellBaseCenterDesign)
        shellView.bounds = CGRect(
            x: 0,
            y: 0,
            width: shellSizeDesign.width * m.scale,
            height: shellSizeDesign.height * m.scale
        )
        shellView.center = CGPoint(x: shellCenter.x, y: shellCenter.y + currentBobOffsetY)

        let ringDiam = ringDiameterDesign * m.scale
        ringView.bounds = CGRect(x: 0, y: 0, width: ringDiam, height: ringDiam)

        let anchor = liveAnchorPoint()
        rippleContainer.bounds = CGRect(x: 0, y: 0, width: 120.0 * m.scale, height: 120.0 * m.scale)
        rippleContainer.center = CGPoint(x: anchor.x + 12.0 * m.scale, y: anchor.y - 16.0 * m.scale)
        rebuildRippleLayers()

        updateStringAndRingGeometry()
    }

    private func rebuildRippleLayers() {
        rippleContainer.layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let m = stageMetrics()
        let center = CGPoint(x: rippleContainer.bounds.midX, y: rippleContainer.bounds.midY)
        for i in 0..<2 {
            let radius = (26.0 + CGFloat(i) * 14.0) * m.scale
            let arcPath = UIBezierPath(
                arcCenter: center,
                radius: radius,
                startAngle: -.pi * 0.56,
                endAngle: -.pi * 0.14,
                clockwise: true
            )
            let layer = CAShapeLayer()
            layer.path = arcPath.cgPath
            layer.strokeColor = UIColor.white.withAlphaComponent(0.85).cgColor
            layer.fillColor = UIColor.clear.cgColor
            layer.lineWidth = 4.5 * m.scale
            layer.lineCap = .round
            rippleContainer.layer.addSublayer(layer)
        }
    }

    private func updateStringAndRingGeometry() {
        let m = stageMetrics()
        let anchor = liveAnchorPoint()
        let rest = liveRestRingCenter()
        let ringCenter = CGPoint(x: rest.x + ringOffsetFromRest.x, y: rest.y + ringOffsetFromRest.y)
        let ringEdgeRadius = ringEdgeRadiusDesign * m.scale

        let dx = ringCenter.x - anchor.x
        let dy = ringCenter.y - anchor.y
        let dist = hypot(dx, dy)

        let stringEnd: CGPoint
        if dist > ringEdgeRadius {
            let ratio = (dist - ringEdgeRadius) / dist
            stringEnd = CGPoint(x: anchor.x + dx * ratio, y: anchor.y + dy * ratio)
        } else {
            stringEnd = ringCenter
        }

        let linePath = UIBezierPath()
        linePath.move(to: anchor)
        linePath.addLine(to: stringEnd)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stringOutlineLayer.lineWidth = 15.0 * m.scale
        stringOutlineLayer.path = linePath.cgPath
        stringFillLayer.lineWidth = 18.0 * m.scale // measured ~18 design px in the reference
        stringFillLayer.path = linePath.cgPath
        CATransaction.commit()

        ringView.center = ringCenter
        let pullMag = hypot(ringOffsetFromRest.x, ringOffsetFromRest.y)
        if pullMag > 10.0 * m.scale {
            ringView.transform = CGAffineTransform(rotationAngle: atan2(dy, dx) + (.pi / 2.0))
        } else {
            ringView.transform = CGAffineTransform(rotationAngle: restingRingAngle)
        }
    }

    private func startDisplayLink() {
        displayLink?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(stepSimulation(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func stepSimulation(_ link: CADisplayLink) {
        if lastFrameTimestamp == 0 {
            lastFrameTimestamp = link.timestamp
            return
        }
        let dt = min(CGFloat(link.timestamp - lastFrameTimestamp), 1.0 / 30.0)
        lastFrameTimestamp = link.timestamp

        let m = stageMetrics()
        currentBobOffsetY = sin(CGFloat(link.timestamp) * 2.0) * 4.0 * m.scale

        let baseShell = viewPoint(fromDesign: shellBaseCenterDesign)
        shellView.center = CGPoint(x: baseShell.x, y: baseShell.y + currentBobOffsetY)

        let anchor = liveAnchorPoint()
        rippleContainer.center = CGPoint(x: anchor.x + 12.0 * m.scale, y: anchor.y - 16.0 * m.scale)

        // v19: sound-wave arcs pulse while the ring is being pulled (stronger the further it is pulled)
        if isDraggingRing {
            let pullFrac = min(1.0, hypot(ringOffsetFromRest.x, ringOffsetFromRest.y) / (ripplePullRefDesign * m.scale))
            let pulse = 1.0 + (0.06 + 0.16 * pullFrac) * (0.5 + 0.5 * sin(CGFloat(link.timestamp) * 14.0))
            rippleContainer.transform = CGAffineTransform(scaleX: pulse, y: pulse)
            rippleContainer.alpha = 0.88 + 0.12 * pullFrac
        }

        if !isDraggingRing {
            // v20: reference ring snaps home in ~0.2s even from a full-screen pull
            let stiffness: CGFloat = 520.0
            let damping: CGFloat = 30.0

            let ax = -stiffness * ringOffsetFromRest.x - damping * ringVelocity.x
            let ay = -stiffness * ringOffsetFromRest.y - damping * ringVelocity.y

            ringVelocity.x += ax * dt
            ringVelocity.y += ay * dt
            ringOffsetFromRest.x += ringVelocity.x * dt
            ringOffsetFromRest.y += ringVelocity.y * dt

            if hypot(ringOffsetFromRest.x, ringOffsetFromRest.y) < 0.25 &&
               hypot(ringVelocity.x, ringVelocity.y) < 2.0 {
                ringOffsetFromRest = .zero
                ringVelocity = .zero
            }
        }

        updateStringAndRingGeometry()
    }

    private func hideCurrentAnswerImmediately() {
        answerToken = UUID()
        answerView.layer.removeAllAnimations()
        answerView.alpha = 0.0
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        let p = touch.location(in: view)
        let m = stageMetrics()
        let rest = liveRestRingCenter()
        let currentRingCenter = CGPoint(x: rest.x + ringOffsetFromRest.x, y: rest.y + ringOffsetFromRest.y)
        let distToVisual = hypot(p.x - currentRingCenter.x, p.y - currentRingCenter.y)
        let distToRest = hypot(p.x - rest.x, p.y - rest.y)
        let distToAnchor = hypot(p.x - liveAnchorPoint().x, p.y - liveAnchorPoint().y)
        let grabRadius = max(260.0 * m.scale, 64.0) // never below a comfortable 64pt finger radius

        // v19: the old check measured distance to the shell's CENTER only, so most of the shell
        // body (~260x390pt) was a dead zone. Now the whole shell rectangle counts too.
        let onShell = shellView.frame.insetBy(dx: -12.0, dy: -12.0).contains(p)
        let nearRing = min(distToVisual, min(distToRest, distToAnchor)) <= grabRadius
        guard onShell || nearRing else { return }

        // Any in-flight voice from the previous answer is cut so the new answer is never masked
        haltAndRewind(activeVoicePlayer)
        activeVoicePlayer = nil

        // Clear any previous subtitle immediately when starting a new pull
        hideCurrentAnswerImmediately()

        isDraggingRing = true
        touchStartPoint = p
        maxPullDuringDrag = hypot(ringOffsetFromRest.x, ringOffsetFromRest.y)
        ringVelocity = .zero
        impactSoft.prepare()
        impactSoft.impactOccurred(intensity: 0.65)
        updateDraggedRing(to: p)
        startRatchet(at: p)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isDraggingRing, let touch = touches.first else { return }
        let p = touch.location(in: view)
        updateDraggedRing(to: p)
        updateRatchet(with: p)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishRingDrag(cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        // v19: UIKit/SwiftUI can cancel a short touch (gesture arbitration) while the app stays
        // active; that was a silent "ring snaps back with no answer" case. Only a real exit
        // (app no longer active) is treated as a cancel now.
        finishRingDrag(cancelled: UIApplication.shared.applicationState != .active)
    }

    private func startRatchet(at p: CGPoint) {
        lastDragPoint = p
        lastDragTime = CACurrentMediaTime()
        guard let r = ratchetPlayer, UIApplication.shared.applicationState == .active else { return }
        r.volume = 0.0
        if !r.isPlaying { r.currentTime = 0; r.play() }
    }

    /// Ticks get louder the faster the string is moving and fade out when the finger rests.
    private func updateRatchet(with p: CGPoint) {
        guard let r = ratchetPlayer, r.isPlaying else { return }
        let now = CACurrentMediaTime()
        let dt = max(now - lastDragTime, 1.0 / 240.0)
        let speed = hypot(p.x - lastDragPoint.x, p.y - lastDragPoint.y) / CGFloat(dt) // pt/s
        lastDragPoint = p
        lastDragTime = now
        let target = Float(min(1.0, speed / 900.0))
        r.setVolume(target, fadeDuration: 0.06)
    }

    private func stopRatchet() {
        guard let r = ratchetPlayer else { return }
        r.pause()
        r.currentTime = 0
        r.volume = 0.0
        r.prepareToPlay()
    }

    private func updateDraggedRing(to fingerPoint: CGPoint) {
        let m = stageMetrics()
        let anchor = liveAnchorPoint()
        let rest = liveRestRingCenter()

        var dx = fingerPoint.x - anchor.x
        var dy = fingerPoint.y - anchor.y
        let maxR = maxPullRadiusDesign * m.scale
        let dist = hypot(dx, dy)
        if dist > maxR && dist > 0.001 {
            dx = (dx / dist) * maxR
            dy = (dy / dist) * maxR
        }

        // v20: keep the whole ring on screen even at a full-screen pull
        let edge = ringDiameterDesign * 0.5 * m.scale
        let b = view.bounds
        let targetRingCenter = CGPoint(
            x: min(max(anchor.x + dx, b.minX + edge), b.maxX - edge),
            y: min(max(anchor.y + dy, b.minY + edge), b.maxY - edge)
        )
        ringOffsetFromRest = CGPoint(x: targetRingCenter.x - rest.x, y: targetRingCenter.y - rest.y)
        let currentPull = hypot(ringOffsetFromRest.x, ringOffsetFromRest.y)
        if currentPull > maxPullDuringDrag {
            maxPullDuringDrag = currentPull
        }
        updateStringAndRingGeometry()
    }

    private func finishRingDrag(cancelled: Bool) {
        guard isDraggingRing else { return }
        isDraggingRing = false
        stopRatchet()
        rippleContainer.transform = .identity
        rippleContainer.alpha = 0.88
        guard !cancelled else { return }

        let m = stageMetrics()
        let pullDist = max(hypot(ringOffsetFromRest.x, ringOffsetFromRest.y), maxPullDuringDrag)
        let minDragToTrigger = 14.0 * m.scale

        // If user quickly tapped the ring without dragging far, give a crisp upward flick impulse and still answer!
        if pullDist < minDragToTrigger {
            ringOffsetFromRest = CGPoint(x: 24.0 * m.scale, y: -32.0 * m.scale)
            updateStringAndRingGeometry()
        }

        // v19: removed the 0.14s debounce — a fast second tap was silently ignored ("dead" tap).
        // Every release of a grabbed ring now answers.
        impactSnap.impactOccurred(intensity: 0.9)
        triggerConchResponse()
    }

    private func nextAnswer() -> ConchAnswer {
        if shuffledIndices.isEmpty {
            var pool = Array(0..<answers.count)
            pool.shuffle()
            if let first = pool.first, first == lastAnswerIndex, pool.count > 1 {
                pool.swapAt(0, pool.count - 1)
            }
            shuffledIndices = pool
        }
        let idx = shuffledIndices.removeFirst()
        lastAnswerIndex = idx
        return answers[idx]
    }

    private func triggerConchResponse() {
        let chosen = nextAnswer()

        // User pulled during the intro: intro yields to the answer and counts as finished
        if introState != .finished {
            haltAndRewind(introPlayer)
            introState = .finished
        }
        haltAndRewind(activeVoicePlayer)
        activeVoicePlayer = nil

        var subtitleDuration = chosen.displayDuration
        if let voice = preloadedVoices[chosen.soundName] {
            // Voice FIRST, so nothing (music start / fades) sits in front of the first syllable
            voice.currentTime = 0
            voice.play()
            activeVoicePlayer = voice
            if let bg = bgPlayer, bg.isPlaying {
                bg.setVolume(duckedBgVolume, fadeDuration: 0.05)
            } else {
                startBackgroundMusic(volume: duckedBgVolume)
            }
            // Subtitle stays until the voice has really finished (old fixed values ended
            // ~0.07s early on "no" / "no_sharp")
            subtitleDuration = max(chosen.displayDuration, voice.duration + 0.08)
        }

        // Pulse sound-wave ripples next to the hole
        rippleContainer.layer.removeAllAnimations()
        rippleContainer.transform = CGAffineTransform(scaleX: 1.22, y: 1.22)
        rippleContainer.alpha = 1.0
        UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseOut]) {
            self.rippleContainer.transform = .identity
            self.rippleContainer.alpha = 0.88
        }

        spawnBubbleBurst()

        let token = UUID()
        answerToken = token
        let m = stageMetrics()

        answerView.layer.removeAllAnimations()
        if let sprite = loadPNG(chosen.imageName) {
            answerView.image = sprite
            answerView.bounds = CGRect(
                x: 0,
                y: 0,
                width: sprite.size.width * m.scale,
                height: sprite.size.height * m.scale
            )
            answerView.center = viewPoint(fromDesign: CGPoint(x: 540.0, y: chosen.yCenterDesign))
        }
        answerView.alpha = 0.0
        answerView.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)

        UIView.animate(
            withDuration: 0.14,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction]
        ) {
            self.answerView.alpha = 1.0
            self.answerView.transform = .identity
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + subtitleDuration) { [weak self] in
            guard let self = self, self.answerToken == token else { return }
            UIView.animate(
                withDuration: 0.34,
                delay: 0,
                options: [.curveEaseInOut, .allowUserInteraction]
            ) {
                self.answerView.alpha = 0.0
            }
        }
    }

    // v20: matches the reference — a single column of bubbles leaves the shell's right side,
    // each bubble grows as it rises and accelerates up past the top of the screen.
    private func spawnBubbleBurst() {
        let m = stageMetrics()
        let origin = viewPoint(fromDesign: CGPoint(x: 800.0, y: 1080.0))
        let bubbleCount = 14

        for i in 0..<bubbleCount {
            let finalDiameter = CGFloat.random(in: 95.0...165.0) * m.scale
            let bubble = UIView(frame: CGRect(x: 0, y: 0, width: finalDiameter, height: finalDiameter))
            bubble.isUserInteractionEnabled = false
            bubble.center = CGPoint(
                x: origin.x + CGFloat.random(in: -22.0...22.0) * m.scale,
                y: origin.y + CGFloat.random(in: -10.0...20.0) * m.scale
            )
            bubble.layer.cornerRadius = finalDiameter * 0.5
            bubble.layer.borderWidth = max(1.2, finalDiameter * 0.03)
            bubble.layer.borderColor = UIColor.white.withAlphaComponent(0.85).cgColor
            bubble.backgroundColor = UIColor.white.withAlphaComponent(0.14)

            let shine = UIView(frame: CGRect(
                x: finalDiameter * 0.20, y: finalDiameter * 0.18,
                width: finalDiameter * 0.24, height: finalDiameter * 0.14))
            shine.layer.cornerRadius = finalDiameter * 0.07
            shine.backgroundColor = UIColor.white.withAlphaComponent(0.75)
            shine.transform = CGAffineTransform(rotationAngle: -0.55)
            bubble.addSubview(shine)

            // starts tiny, grows to full size while rising
            bubble.transform = CGAffineTransform(scaleX: 0.18, y: 0.18)
            bubble.alpha = 0.0
            view.insertSubview(bubble, belowSubview: answerView)

            let delay = 0.05 + Double(i) * 0.045
            let targetX = bubble.center.x + CGFloat.random(in: 20.0...110.0) * m.scale
            let targetY = -finalDiameter

            UIView.animate(withDuration: 0.08, delay: delay, options: []) {
                bubble.alpha = 1.0
            }
            UIView.animate(
                withDuration: Double.random(in: 0.95...1.15),
                delay: delay,
                options: [.curveEaseIn]
            ) {
                bubble.center = CGPoint(x: targetX, y: targetY)
                bubble.transform = .identity
            } completion: { _ in
                bubble.removeFromSuperview()
            }
        }
    }
}
