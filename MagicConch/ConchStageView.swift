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
        ConchAnswer(imageName: "ans_no", soundName: "no", yCenterDesign: 1850.0, displayDuration: 1.50),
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
    private let maxPullRadiusDesign: CGFloat = 335.0
    private let restingRingAngle: CGFloat = -0.30

    private var currentBobOffsetY: CGFloat = 0.0
    private var ringOffsetFromRest: CGPoint = .zero
    private var ringVelocity: CGPoint = .zero
    private var isDraggingRing = false
    private var maxPullDuringDrag: CGFloat = 0.0
    private var touchStartPoint: CGPoint = .zero
    private var didPlayIntro = false
    private var answerToken = UUID()
    private var lastTriggerTime: CFTimeInterval = 0

    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0

    private var bgPlayer: AVAudioPlayer?
    private var introPlayer: AVAudioPlayer?
    private var activeVoicePlayer: AVAudioPlayer?
    private var preloadedVoices: [String: AVAudioPlayer] = [:]

    private let normalBgVolume: Float = 0.36
    private let duckedBgVolume: Float = 0.13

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
        if !didPlayIntro {
            didPlayIntro = true
            // Short 0.26s hardware warm-up delay so iOS never clips the first syllable "קונכייה"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
                guard let self = self, UIApplication.shared.applicationState == .active else { return }
                self.playIntroAndMusic()
            }
        }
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
        stringFillLayer.strokeColor = UIColor(red: 0.94, green: 0.73, blue: 0.78, alpha: 1.0).cgColor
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

    private func playIntroAndMusic() {
        try? AVAudioSession.sharedInstance().setActive(true)
        if let intro = introPlayer {
            intro.currentTime = 0
            intro.play()
        } else {
            bgPlayer?.volume = normalBgVolume
            bgPlayer?.play()
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if player === introPlayer {
            if UIApplication.shared.applicationState == .active && activeVoicePlayer == nil {
                bgPlayer?.volume = normalBgVolume
                bgPlayer?.play()
            }
        } else if player === activeVoicePlayer {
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
        introPlayer?.stop()
        activeVoicePlayer?.stop()
        activeVoicePlayer = nil
        bgPlayer?.stop()
    }

    @objc private func handleDidBecomeActive() {
        guard UIApplication.shared.applicationState == .active else { return }
        if didPlayIntro && introPlayer?.isPlaying != true {
            try? AVAudioSession.sharedInstance().setActive(true)
            if bgPlayer?.isPlaying == false {
                bgPlayer?.volume = (activeVoicePlayer != nil) ? duckedBgVolume : normalBgVolume
                bgPlayer?.play()
            }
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
        stringFillLayer.lineWidth = 9.5 * m.scale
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

        if !isDraggingRing {
            let stiffness: CGFloat = 310.0
            let damping: CGFloat = 21.5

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
        let shellCenter = shellView.center

        let distToVisual = hypot(p.x - currentRingCenter.x, p.y - currentRingCenter.y)
        let distToRest = hypot(p.x - rest.x, p.y - rest.y)
        let distToShell = hypot(p.x - shellCenter.x, p.y - shellCenter.y)
        let grabRadius = 260.0 * m.scale

        guard min(distToVisual, min(distToRest, distToShell)) <= grabRadius else { return }

        // Clear any previous subtitle immediately when starting a new pull
        hideCurrentAnswerImmediately()

        isDraggingRing = true
        touchStartPoint = p
        maxPullDuringDrag = hypot(ringOffsetFromRest.x, ringOffsetFromRest.y)
        ringVelocity = .zero
        impactSoft.prepare()
        impactSoft.impactOccurred(intensity: 0.65)
        updateDraggedRing(to: p)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isDraggingRing, let touch = touches.first else { return }
        updateDraggedRing(to: touch.location(in: view))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishRingDrag(cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishRingDrag(cancelled: true)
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

        let targetRingCenter = CGPoint(x: anchor.x + dx, y: anchor.y + dy)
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
        guard !cancelled else { return }

        let m = stageMetrics()
        let pullDist = max(hypot(ringOffsetFromRest.x, ringOffsetFromRest.y), maxPullDuringDrag)
        let minDragToTrigger = 14.0 * m.scale

        // If user quickly tapped the ring without dragging far, give a crisp upward flick impulse and still answer!
        if pullDist < minDragToTrigger {
            ringOffsetFromRest = CGPoint(x: 24.0 * m.scale, y: -32.0 * m.scale)
            updateStringAndRingGeometry()
        }

        let now = CACurrentMediaTime()
        if now - lastTriggerTime >= 0.14 {
            lastTriggerTime = now
            impactSnap.impactOccurred(intensity: 0.9)
            triggerConchResponse()
        }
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

        if introPlayer?.isPlaying == true {
            introPlayer?.stop()
        }
        activeVoicePlayer?.stop()

        if let voice = preloadedVoices[chosen.soundName] {
            if bgPlayer?.isPlaying == false {
                bgPlayer?.volume = duckedBgVolume
                bgPlayer?.play()
            } else {
                bgPlayer?.setVolume(duckedBgVolume, fadeDuration: 0.05)
            }
            voice.currentTime = 0
            voice.play()
            activeVoicePlayer = voice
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

        DispatchQueue.main.asyncAfter(deadline: .now() + chosen.displayDuration) { [weak self] in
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

    private func spawnBubbleBurst() {
        let m = stageMetrics()
        let origin = viewPoint(fromDesign: CGPoint(x: 690.0, y: 1120.0))
        let bubbleCount = 8

        for i in 0..<bubbleCount {
            let diameter = CGFloat.random(in: 42.0...96.0) * m.scale
            let bubble = UIView(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
            bubble.isUserInteractionEnabled = false
            bubble.center = CGPoint(
                x: origin.x + CGFloat.random(in: -40.0...160.0) * m.scale,
                y: origin.y + CGFloat.random(in: -80.0...90.0) * m.scale
            )
            bubble.layer.cornerRadius = diameter * 0.5
            bubble.layer.borderWidth = max(1.5, diameter * 0.036)
            bubble.layer.borderColor = UIColor.white.withAlphaComponent(0.88).cgColor
            bubble.backgroundColor = UIColor.white.withAlphaComponent(0.18)

            let shine = UIView(
                frame: CGRect(
                    x: diameter * 0.20,
                    y: diameter * 0.20,
                    width: diameter * 0.22,
                    height: diameter * 0.14
                )
            )
            shine.layer.cornerRadius = diameter * 0.07
            shine.backgroundColor = UIColor.white.withAlphaComponent(0.78)
            shine.transform = CGAffineTransform(rotationAngle: -0.55)
            bubble.addSubview(shine)

            view.insertSubview(bubble, belowSubview: answerView)

            let targetX = bubble.center.x + CGFloat.random(in: -30.0...30.0) * m.scale
            let targetY = -90.0
            let delay = Double(i) * 0.05

            UIView.animate(
                withDuration: Double.random(in: 1.50...2.15),
                delay: delay,
                options: [.curveEaseOut]
            ) {
                bubble.center = CGPoint(x: targetX, y: targetY)
                bubble.alpha = 0.0
            } completion: { _ in
                bubble.removeFromSuperview()
            }
        }
    }
}
