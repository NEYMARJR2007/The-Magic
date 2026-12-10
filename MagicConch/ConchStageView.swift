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
    }

    private let answers: [ConchAnswer] = [
        ConchAnswer(imageName: "ans_yes", soundName: "yes"),
        ConchAnswer(imageName: "ans_no", soundName: "no"),
        ConchAnswer(imageName: "ans_no_sharp", soundName: "no_sharp"),
        ConchAnswer(imageName: "ans_no_long", soundName: "no_long"),
        ConchAnswer(imageName: "ans_maybe_someday", soundName: "maybe_someday"),
        ConchAnswer(imageName: "ans_i_dont_think_so", soundName: "i_dont_think_so")
    ]

    private var shuffledIndices: [Int] = []
    private var lastAnswerIndex: Int = -1

    private let bgView = UIImageView()
    private let shellView = UIImageView()
    private let answerView = UIImageView()

    private let stringOutlineLayer = CAShapeLayer()
    private let stringFillLayer = CAShapeLayer()
    private let ringLayer = CAShapeLayer()

    // Design coordinates in 1080 x 2400 space
    private let designW: CGFloat = 1080.0
    private let designH: CGFloat = 2400.0
    private let shellBaseCenterDesign = CGPoint(x: 540.0, y: 1125.0)
    private let shellSizeDesign = CGSize(width: 720.0, height: 840.0)
    private let anchorOffsetFromShellCenterDesign = CGPoint(x: 8.0, y: -78.0)
    private let restRingOffsetFromAnchorDesign = CGPoint(x: 8.0, y: -62.0)
    private let maxPullRadiusDesign: CGFloat = 460.0
    private let triggerThresholdDesign: CGFloat = 95.0

    private var currentBobOffsetY: CGFloat = 0.0
    private var ringOffsetFromRest: CGPoint = .zero
    private var ringVelocity: CGPoint = .zero
    private var isDraggingRing = false
    private var didPlayIntro = false

    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0

    private var bgPlayer: AVAudioPlayer?
    private var introPlayer: AVAudioPlayer?
    private var activeVoicePlayer: AVAudioPlayer?
    private var preloadedVoices: [String: AVAudioPlayer] = [:]

    private let impactSoft = UIImpactFeedbackGenerator(style: .light)
    private let impactSnap = UIImpactFeedbackGenerator(style: .medium)

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.10, green: 0.43, blue: 0.68, alpha: 1.0)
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
            playIntroAndMusic()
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
        bgView.image = UIImage(named: "bg_clean")
        bgView.contentMode = .scaleAspectFill
        bgView.clipsToBounds = true
        view.addSubview(bgView)

        shellView.image = UIImage(named: "conch_shell")
        shellView.contentMode = .scaleAspectFit
        shellView.isUserInteractionEnabled = false
        view.addSubview(shellView)

        answerView.contentMode = .scaleAspectFit
        answerView.alpha = 0.0
        answerView.isUserInteractionEnabled = false
        view.addSubview(answerView)

        stringOutlineLayer.fillColor = UIColor.clear.cgColor
        stringOutlineLayer.strokeColor = UIColor(red: 0.28, green: 0.16, blue: 0.18, alpha: 1.0).cgColor
        stringOutlineLayer.lineCap = .round
        view.layer.addSublayer(stringOutlineLayer)

        stringFillLayer.fillColor = UIColor.clear.cgColor
        stringFillLayer.strokeColor = UIColor(red: 0.96, green: 0.76, blue: 0.80, alpha: 1.0).cgColor
        stringFillLayer.lineCap = .round
        view.layer.addSublayer(stringFillLayer)

        ringLayer.fillRule = .evenOdd
        ringLayer.fillColor = UIColor.white.cgColor
        ringLayer.strokeColor = UIColor(red: 0.28, green: 0.16, blue: 0.18, alpha: 1.0).cgColor
        ringLayer.shadowColor = UIColor.black.cgColor
        ringLayer.shadowOpacity = 0.22
        ringLayer.shadowRadius = 4.0
        ringLayer.shadowOffset = CGSize(width: 0, height: 2)
        view.layer.addSublayer(ringLayer)

        layoutStageElements()
    }

    private func setupAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.soloAmbient, mode: .default)
        try? session.setActive(true)

        if let bgURL = Bundle.main.url(forResource: "bg_music", withExtension: "m4a") {
            bgPlayer = try? AVAudioPlayer(contentsOf: bgURL)
            bgPlayer?.numberOfLoops = -1
            bgPlayer?.volume = 0.50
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
            bgPlayer?.volume = 0.14
            bgPlayer?.play()
            intro.currentTime = 0
            intro.play()
        } else {
            bgPlayer?.volume = 0.50
            bgPlayer?.play()
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if player === introPlayer || player === activeVoicePlayer {
            activeVoicePlayer = nil
            bgPlayer?.setVolume(0.50, fadeDuration: 0.25)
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
        if didPlayIntro {
            try? AVAudioSession.sharedInstance().setActive(true)
            if bgPlayer?.isPlaying == false {
                bgPlayer?.volume = 0.50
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
        let m = stageMetrics()
        let baseShell = viewPoint(fromDesign: shellBaseCenterDesign)
        return CGPoint(
            x: baseShell.x + anchorOffsetFromShellCenterDesign.x * m.scale,
            y: baseShell.y + currentBobOffsetY + anchorOffsetFromShellCenterDesign.y * m.scale
        )
    }

    private func liveRestRingCenter() -> CGPoint {
        let m = stageMetrics()
        let anchor = liveAnchorPoint()
        return CGPoint(
            x: anchor.x + restRingOffsetFromAnchorDesign.x * m.scale,
            y: anchor.y + restRingOffsetFromAnchorDesign.y * m.scale
        )
    }

    private func layoutStageElements() {
        let bounds = view.bounds
        bgView.frame = bounds

        let m = stageMetrics()
        let shellCenter = viewPoint(fromDesign: shellBaseCenterDesign)
        shellView.bounds = CGRect(
            x: 0,
            y: 0,
            width: shellSizeDesign.width * m.scale,
            height: shellSizeDesign.height * m.scale
        )
        shellView.center = CGPoint(x: shellCenter.x, y: shellCenter.y + currentBobOffsetY)

        let answerCenter = viewPoint(fromDesign: CGPoint(x: 540.0, y: 1740.0))
        answerView.bounds = CGRect(x: 0, y: 0, width: 780.0 * m.scale, height: 185.0 * m.scale)
        answerView.center = answerCenter

        updateStringAndRingGeometry()
    }

    private func updateStringAndRingGeometry() {
        let m = stageMetrics()
        let anchor = liveAnchorPoint()
        let rest = liveRestRingCenter()
        let ringCenter = CGPoint(x: rest.x + ringOffsetFromRest.x, y: rest.y + ringOffsetFromRest.y)

        let outerRadius: CGFloat = 24.0 * m.scale
        let innerRadius: CGFloat = 11.5 * m.scale

        let dx = ringCenter.x - anchor.x
        let dy = ringCenter.y - anchor.y
        let dist = hypot(dx, dy)

        let stringEnd: CGPoint
        if dist > outerRadius * 0.65 {
            let ux = dx / dist
            let uy = dy / dist
            stringEnd = CGPoint(
                x: ringCenter.x - ux * (outerRadius - 2.0 * m.scale),
                y: ringCenter.y - uy * (outerRadius - 2.0 * m.scale)
            )
        } else {
            stringEnd = ringCenter
        }

        let linePath = UIBezierPath()
        linePath.move(to: anchor)
        linePath.addLine(to: stringEnd)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        stringOutlineLayer.lineWidth = 10.5 * m.scale
        stringOutlineLayer.path = linePath.cgPath

        stringFillLayer.lineWidth = 6.5 * m.scale
        stringFillLayer.path = linePath.cgPath

        let ringPath = UIBezierPath(
            arcCenter: ringCenter,
            radius: outerRadius,
            startAngle: 0,
            endAngle: .pi * 2.0,
            clockwise: true
        )
        ringPath.append(
            UIBezierPath(
                arcCenter: ringCenter,
                radius: innerRadius,
                startAngle: 0,
                endAngle: .pi * 2.0,
                clockwise: false
            )
        )
        ringLayer.lineWidth = 3.0 * m.scale
        ringLayer.path = ringPath.cgPath

        CATransaction.commit()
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
        currentBobOffsetY = sin(CGFloat(link.timestamp) * 2.1) * 4.5 * m.scale
        let baseShell = viewPoint(fromDesign: shellBaseCenterDesign)
        shellView.center = CGPoint(x: baseShell.x, y: baseShell.y + currentBobOffsetY)

        if !isDraggingRing {
            let stiffness: CGFloat = 290.0
            let damping: CGFloat = 21.0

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
        let grabRadius = 270.0 * m.scale

        guard min(distToVisual, min(distToRest, distToShell)) <= grabRadius else { return }

        isDraggingRing = true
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
        finishRingDrag()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishRingDrag()
    }

    private func updateDraggedRing(to fingerPoint: CGPoint) {
        let m = stageMetrics()
        let rest = liveRestRingCenter()
        var dx = fingerPoint.x - rest.x
        var dy = fingerPoint.y - rest.y
        let maxR = maxPullRadiusDesign * m.scale
        let dist = hypot(dx, dy)
        if dist > maxR {
            dx = (dx / dist) * maxR
            dy = (dy / dist) * maxR
        }
        ringOffsetFromRest = CGPoint(x: dx, y: dy)
        updateStringAndRingGeometry()
    }

    private func finishRingDrag() {
        guard isDraggingRing else { return }
        isDraggingRing = false

        let m = stageMetrics()
        let pullDist = hypot(ringOffsetFromRest.x, ringOffsetFromRest.y)
        let threshold = triggerThresholdDesign * m.scale

        if pullDist >= threshold {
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
            bgPlayer?.setVolume(0.14, fadeDuration: 0.06)
            voice.currentTime = 0
            voice.play()
            activeVoicePlayer = voice
        }

        spawnBubbleBurst()

        answerView.layer.removeAllAnimations()
        answerView.image = UIImage(named: chosen.imageName)
        answerView.alpha = 0.0
        answerView.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)

        UIView.animate(
            withDuration: 0.24,
            delay: 0,
            usingSpringWithDamping: 0.68,
            initialSpringVelocity: 0.6,
            options: [.allowUserInteraction]
        ) {
            self.answerView.alpha = 1.0
            self.answerView.transform = .identity
        }

        UIView.animate(
            withDuration: 0.45,
            delay: 1.85,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.answerView.alpha = 0.0
        }
    }

    private func spawnBubbleBurst() {
        let m = stageMetrics()
        let origin = viewPoint(fromDesign: CGPoint(x: 615.0, y: 1120.0))
        let bubbleCount = 8

        for i in 0..<bubbleCount {
            let diameter = CGFloat.random(in: 24.0...52.0) * m.scale
            let bubble = UIView(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
            bubble.center = CGPoint(
                x: origin.x + CGFloat.random(in: -30.0...45.0) * m.scale,
                y: origin.y + CGFloat.random(in: -45.0...45.0) * m.scale
            )
            bubble.layer.cornerRadius = diameter * 0.5
            bubble.layer.borderWidth = 2.0 * m.scale
            bubble.layer.borderColor = UIColor.white.withAlphaComponent(0.85).cgColor
            bubble.backgroundColor = UIColor.white.withAlphaComponent(0.22)

            let shine = UIView(
                frame: CGRect(
                    x: diameter * 0.22,
                    y: diameter * 0.20,
                    width: diameter * 0.24,
                    height: diameter * 0.24
                )
            )
            shine.layer.cornerRadius = diameter * 0.12
            shine.backgroundColor = UIColor.white.withAlphaComponent(0.85)
            bubble.addSubview(shine)

            view.addSubview(bubble)

            let targetX = bubble.center.x + CGFloat.random(in: -85.0...125.0) * m.scale
            let targetY = bubble.center.y - CGFloat.random(in: 300.0...540.0) * m.scale
            let delay = Double(i) * 0.04

            UIView.animate(
                withDuration: Double.random(in: 0.90...1.35),
                delay: delay,
                options: [.curveEaseOut]
            ) {
                bubble.center = CGPoint(x: targetX, y: targetY)
                bubble.alpha = 0.0
                bubble.transform = CGAffineTransform(scaleX: 1.18, y: 1.18)
            } completion: { _ in
                bubble.removeFromSuperview()
            }
        }
    }
}
