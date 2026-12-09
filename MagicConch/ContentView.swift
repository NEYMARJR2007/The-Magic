import SwiftUI
import UIKit
import AVFoundation

struct MagicConchAnswer {
    let text: String
    let spriteName: String
    let audioFileName: String
    let yCenterRef: CGFloat
    let displayDuration: TimeInterval
}

enum AssetStore {
    static let bgClean: UIImage? = load("bg_clean")
    static let conchShell: UIImage? = load("conch_shell")
    static let pullRing: UIImage? = load("pull_ring")
    static let ansYes: UIImage? = load("ans_yes")
    static let ansNoLong: UIImage? = load("ans_no_long")
    static let ansNoSharp: UIImage? = load("ans_no_sharp")
    static let ansNo: UIImage? = load("ans_no")
    static let ansIDontThinkSo: UIImage? = load("ans_i_dont_think_so")
    static let ansMaybeSomeday: UIImage? = load("ans_maybe_someday")

    static func sprite(named name: String) -> UIImage? {
        switch name {
        case "ans_yes": return ansYes
        case "ans_no_long": return ansNoLong
        case "ans_no_sharp": return ansNoSharp
        case "ans_no": return ansNo
        case "ans_i_dont_think_so": return ansIDontThinkSo
        case "ans_maybe_someday": return ansMaybeSomeday
        default: return load(name)
        }
    }

    private static func load(_ name: String) -> UIImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = UIImage(contentsOfFile: url.path) {
            return img
        }
        return UIImage(named: name)
    }
}

@MainActor
final class ConchAudioManager: NSObject, AVAudioPlayerDelegate {
    private var bgPlayer: AVAudioPlayer?
    private var introPlayer: AVAudioPlayer?
    private var voicePlayers: [String: AVAudioPlayer] = [:]
    private var activeVoicePlayer: AVAudioPlayer?
    private let speechSynthesizer = AVSpeechSynthesizer()

    private let normalBgVolume: Float = 0.26
    private let duckedBgVolume: Float = 0.12
    private var bgFadeTimer: Timer?

    private var didStartIntro = false
    private var isPlayingIntro = false
    private var shouldPlayBg = false

    override init() {
        super.init()
        configureAudioSession()
        preloadPlayers()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
    }

    private func preloadPlayers() {
        if let bgURL = findAudioURL(named: "bg_music"),
           let player = try? AVAudioPlayer(contentsOf: bgURL) {
            player.numberOfLoops = -1
            player.volume = normalBgVolume
            player.prepareToPlay()
            bgPlayer = player
        }

        if let introURL = findAudioURL(named: "spongebob_intro"),
           let player = try? AVAudioPlayer(contentsOf: introURL) {
            player.delegate = self
            player.volume = 1.0
            player.prepareToPlay()
            introPlayer = player
        }

        let voiceNames = ["yes", "no_long", "no_sharp", "no", "i_dont_think_so", "maybe_someday"]
        for name in voiceNames {
            if let url = findAudioURL(named: name),
               let player = try? AVAudioPlayer(contentsOf: url) {
                player.delegate = self
                player.volume = 1.0
                player.prepareToPlay()
                voicePlayers[name] = player
            }
        }
    }

    @objc private func handleAppDidBecomeActive() {
        if shouldPlayBg {
            try? AVAudioSession.sharedInstance().setActive(true)
            ensureBackgroundMusicPlaying()
        }
    }

    @objc private func handleAudioInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeVal) else {
            return
        }
        if type == .ended, shouldPlayBg {
            try? AVAudioSession.sharedInstance().setActive(true)
            ensureBackgroundMusicPlaying()
        }
    }

    func playIntroThenMusic() {
        guard !didStartIntro else { return }
        didStartIntro = true

        if let intro = introPlayer {
            isPlayingIntro = true
            intro.currentTime = 0
            intro.play()
        } else {
            ensureBackgroundMusicPlaying()
        }
    }

    func ensureBackgroundMusicPlaying() {
        shouldPlayBg = true
        guard let bg = bgPlayer else { return }
        if !bg.isPlaying {
            bg.volume = normalBgVolume
            bg.play()
        }
    }

    private func setBackgroundVolume(target: Float, duration: TimeInterval) {
        bgFadeTimer?.invalidate()
        guard let bg = bgPlayer else { return }
        let startVol = bg.volume
        if duration <= 0.02 || abs(target - startVol) < 0.005 {
            bg.volume = target
            return
        }
        let steps = 12
        let interval = duration / Double(steps)
        var currentStep = 0
        bgFadeTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self, weak bg] timer in
            guard let self = self, let bg = bg else {
                timer.invalidate()
                return
            }
            currentStep += 1
            let progress = Float(min(currentStep, steps)) / Float(steps)
            bg.volume = startVol + (target - startVol) * progress
            if currentStep >= steps {
                timer.invalidate()
                self.bgFadeTimer = nil
            }
        }
    }

    func playConchAnswer(_ answer: MagicConchAnswer) {
        if isPlayingIntro {
            isPlayingIntro = false
            introPlayer?.stop()
        }
        ensureBackgroundMusicPlaying()
        setBackgroundVolume(target: duckedBgVolume, duration: 0.08)

        if let player = voicePlayers[answer.audioFileName] {
            if let prev = activeVoicePlayer, prev !== player, prev.isPlaying {
                prev.stop()
                prev.currentTime = 0
            }
            if player.isPlaying {
                player.stop()
            }
            activeVoicePlayer = player
            player.currentTime = 0
            player.prepareToPlay()
            player.play()
        } else {
            speechSynthesizer.stopSpeaking(at: .immediate)
            let utterance = AVSpeechUtterance(string: answer.text)
            utterance.voice = AVSpeechSynthesisVoice(language: "he-IL")
            utterance.rate = 0.45
            speechSynthesizer.speak(utterance)
            setBackgroundVolume(target: normalBgVolume, duration: 0.35)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if self.isPlayingIntro {
                self.isPlayingIntro = false
                self.ensureBackgroundMusicPlaying()
            } else if player === self.activeVoicePlayer {
                self.activeVoicePlayer = nil
                self.setBackgroundVolume(target: self.normalBgVolume, duration: 0.35)
            }
        }
    }

    private func findAudioURL(named name: String) -> URL? {
        for ext in ["m4a", "mp3", "wav"] {
            if let url = Bundle.main.url(forResource: name, withExtension: ext) {
                return url
            }
        }
        return nil
    }
}

final class ConchStageViewController: UIViewController {
    private let audioManager = ConchAudioManager()

    private let refW: CGFloat = 1080.0
    private let refH: CGFloat = 2340.0

    private let answers: [MagicConchAnswer] = [
        MagicConchAnswer(text: "כן", spriteName: "ans_yes", audioFileName: "yes", yCenterRef: 1850.0, displayDuration: 0.90),
        MagicConchAnswer(text: "לא....", spriteName: "ans_no_long", audioFileName: "no_long", yCenterRef: 1836.0, displayDuration: 1.45),
        MagicConchAnswer(text: "לא!", spriteName: "ans_no_sharp", audioFileName: "no_sharp", yCenterRef: 1836.0, displayDuration: 1.15),
        MagicConchAnswer(text: "לא.", spriteName: "ans_no", audioFileName: "no", yCenterRef: 1850.0, displayDuration: 1.10),
        MagicConchAnswer(text: "אני לא חושבת", spriteName: "ans_i_dont_think_so", audioFileName: "i_dont_think_so", yCenterRef: 1838.0, displayDuration: 1.75),
        MagicConchAnswer(text: "אולי יום אחד", spriteName: "ans_maybe_someday", audioFileName: "maybe_someday", yCenterRef: 1838.0, displayDuration: 1.30)
    ]

    private let bgImageView = UIImageView()
    private let stringOutlineLayer = CAShapeLayer()
    private let stringFillLayer = CAShapeLayer()
    private let conchImageView = UIImageView()
    private let rippleContainer = UIView()
    private let ringHitContainer = UIView()
    private let ringImageView = UIImageView()
    private let answerImageView = UIImageView()

    private var currentScale: CGFloat = 1.0
    private var currentOffsetX: CGFloat = 0.0
    private var currentOffsetY: CGFloat = 0.0
    private var anchorPoint: CGPoint = .zero
    private var restingRingCenter: CGPoint = .zero
    private var ringEdgeRadius: CGFloat = 43.0
    private var isDraggingRing = false
    private var dragStartRingCenter: CGPoint = .zero
    private var maxPullDistanceDuringGesture: CGFloat = 0.0
    private var displayLink: CADisplayLink?
    private var answerToken = UUID()

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.14, green: 0.52, blue: 0.80, alpha: 1.0)
        view.isMultipleTouchEnabled = false

        bgImageView.image = AssetStore.bgClean
        bgImageView.contentMode = .scaleAspectFill
        bgImageView.clipsToBounds = true
        bgImageView.isOpaque = true
        view.addSubview(bgImageView)

        stringOutlineLayer.strokeColor = UIColor(red: 0.24, green: 0.14, blue: 0.16, alpha: 1.0).cgColor
        stringOutlineLayer.fillColor = UIColor.clear.cgColor
        stringOutlineLayer.lineCap = .round
        view.layer.addSublayer(stringOutlineLayer)

        stringFillLayer.strokeColor = UIColor(red: 0.94, green: 0.73, blue: 0.78, alpha: 1.0).cgColor
        stringFillLayer.fillColor = UIColor.clear.cgColor
        stringFillLayer.lineCap = .round
        view.layer.addSublayer(stringFillLayer)

        conchImageView.image = AssetStore.conchShell
        conchImageView.contentMode = .scaleToFill
        conchImageView.isUserInteractionEnabled = false
        view.addSubview(conchImageView)

        rippleContainer.isUserInteractionEnabled = false
        rippleContainer.alpha = 0.0
        view.addSubview(rippleContainer)

        ringHitContainer.backgroundColor = .clear
        ringHitContainer.isUserInteractionEnabled = true
        view.addSubview(ringHitContainer)

        ringImageView.image = AssetStore.pullRing
        ringImageView.contentMode = .scaleToFill
        ringImageView.isUserInteractionEnabled = false
        ringHitContainer.addSubview(ringImageView)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleRingPan(_:)))
        pan.maximumNumberOfTouches = 1
        ringHitContainer.addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleRingTap(_:)))
        ringHitContainer.addGestureRecognizer(tap)

        answerImageView.contentMode = .scaleToFill
        answerImageView.alpha = 0.0
        answerImageView.isUserInteractionEnabled = false
        view.addSubview(answerImageView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        audioManager.playIntroThenMusic()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        bgImageView.frame = bounds

        let scale = max(bounds.width / refW, bounds.height / refH)
        let offsetX = (bounds.width - refW * scale) / 2.0
        let offsetY = (bounds.height - refH * scale) / 2.0

        currentScale = scale
        currentOffsetX = offsetX
        currentOffsetY = offsetY

        let conchCenter = mappedPoint(rx: 545.0, ry: 1190.0)
        conchImageView.bounds = CGRect(x: 0, y: 0, width: 750.0 * scale, height: 1120.0 * scale)
        conchImageView.center = conchCenter

        anchorPoint = mappedPoint(rx: 548.0, ry: 1047.0)
        restingRingCenter = mappedPoint(rx: 572.0, ry: 972.0)
        ringEdgeRadius = 43.0 * scale

        stringOutlineLayer.lineWidth = 16.0 * scale
        stringFillLayer.lineWidth = 10.5 * scale

        let ringDiameter = 104.0 * scale
        let hitDiameter = max(180.0 * scale, 104.0)
        ringHitContainer.bounds = CGRect(x: 0, y: 0, width: hitDiameter, height: hitDiameter)
        ringImageView.bounds = CGRect(x: 0, y: 0, width: ringDiameter, height: ringDiameter)
        ringImageView.center = CGPoint(x: hitDiameter / 2.0, y: hitDiameter / 2.0)

        if !isDraggingRing && displayLink == nil {
            ringHitContainer.center = restingRingCenter
            updateStringPath(toRingCenter: restingRingCenter)
        }

        rippleContainer.bounds = CGRect(x: 0, y: 0, width: 120.0 * scale, height: 120.0 * scale)
        rippleContainer.center = CGPoint(x: anchorPoint.x + 12.0 * scale, y: anchorPoint.y - 16.0 * scale)
        rebuildRippleLayers()
    }

    private func mappedPoint(rx: CGFloat, ry: CGFloat) -> CGPoint {
        CGPoint(x: currentOffsetX + rx * currentScale, y: currentOffsetY + ry * currentScale)
    }

    private func rebuildRippleLayers() {
        rippleContainer.layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let center = CGPoint(x: rippleContainer.bounds.midX, y: rippleContainer.bounds.midY)
        for i in 0..<2 {
            let radius = (26.0 + CGFloat(i) * 14.0) * currentScale
            let arcPath = UIBezierPath(
                arcCenter: center,
                radius: radius,
                startAngle: -.pi * 0.56,
                endAngle: -.pi * 0.14,
                clockwise: true
            )
            let layer = CAShapeLayer()
            layer.path = arcPath.cgPath
            layer.strokeColor = UIColor.white.withAlphaComponent(0.82).cgColor
            layer.fillColor = UIColor.clear.cgColor
            layer.lineWidth = 4.5 * currentScale
            layer.lineCap = .round
            rippleContainer.layer.addSublayer(layer)
        }
    }

    private func updateStringPath(toRingCenter ringCenter: CGPoint) {
        let dx = ringCenter.x - anchorPoint.x
        let dy = ringCenter.y - anchorPoint.y
        let dist = hypot(dx, dy)
        let endPoint: CGPoint
        if dist > ringEdgeRadius {
            let ratio = (dist - ringEdgeRadius) / dist
            endPoint = CGPoint(x: anchorPoint.x + dx * ratio, y: anchorPoint.y + dy * ratio)
        } else {
            endPoint = ringCenter
        }

        let path = UIBezierPath()
        path.move(to: anchorPoint)
        path.addLine(to: endPoint)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stringOutlineLayer.path = path.cgPath
        stringFillLayer.path = path.cgPath
        CATransaction.commit()
    }

    @objc private func handleRingTap(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended else { return }
        let quickPullTarget = CGPoint(
            x: restingRingCenter.x + 26.0 * currentScale,
            y: restingRingCenter.y - 34.0 * currentScale
        )
        stopSpringDisplayLink()
        ringHitContainer.layer.removeAllAnimations()
        ringHitContainer.center = quickPullTarget
        updateStringPath(toRingCenter: quickPullTarget)

        startSpringDisplayLink()
        UIView.animate(
            withDuration: 0.34,
            delay: 0.0,
            usingSpringWithDamping: 0.64,
            initialSpringVelocity: 1.0,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.ringHitContainer.center = self.restingRingCenter
        } completion: { _ in
            self.stopSpringDisplayLink()
            self.ringHitContainer.center = self.restingRingCenter
            self.updateStringPath(toRingCenter: self.restingRingCenter)
        }

        triggerConchResponse()
    }

    @objc private func handleRingPan(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: view)

        switch pan.state {
        case .began:
            stopSpringDisplayLink()
            ringHitContainer.layer.removeAllAnimations()
            isDraggingRing = true
            dragStartRingCenter = ringHitContainer.center
            maxPullDistanceDuringGesture = 0.0

        case .changed:
            let newCenter = CGPoint(
                x: dragStartRingCenter.x + translation.x,
                y: dragStartRingCenter.y + translation.y
            )
            ringHitContainer.center = newCenter
            updateStringPath(toRingCenter: newCenter)

            let dist = hypot(newCenter.x - restingRingCenter.x, newCenter.y - restingRingCenter.y)
            if dist > maxPullDistanceDuringGesture {
                maxPullDistanceDuringGesture = dist
            }

        case .ended, .cancelled, .failed:
            isDraggingRing = false
            let currentCenter = ringHitContainer.center
            let releaseDistance = hypot(
                currentCenter.x - restingRingCenter.x,
                currentCenter.y - restingRingCenter.y
            )
            let effectivePull = max(releaseDistance, maxPullDistanceDuringGesture)

            startSpringDisplayLink()
            UIView.animate(
                withDuration: 0.36,
                delay: 0.0,
                usingSpringWithDamping: 0.64,
                initialSpringVelocity: 1.0,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.ringHitContainer.center = self.restingRingCenter
            } completion: { _ in
                self.stopSpringDisplayLink()
                self.ringHitContainer.center = self.restingRingCenter
                self.updateStringPath(toRingCenter: self.restingRingCenter)
            }

            if effectivePull >= 8.0 {
                triggerConchResponse()
            }

        default:
            break
        }
    }

    private func startSpringDisplayLink() {
        stopSpringDisplayLink()
        let link = CADisplayLink(target: self, selector: #selector(syncStringDuringSpring))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopSpringDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func syncStringDuringSpring() {
        if let presCenter = ringHitContainer.layer.presentation()?.position {
            updateStringPath(toRingCenter: presCenter)
        }
    }

    private func triggerConchResponse() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        spawnBubbles()

        let chosen = answers.randomElement()!
        let token = UUID()
        answerToken = token

        answerImageView.layer.removeAllAnimations()
        answerImageView.alpha = 0.0
        rippleContainer.layer.removeAllAnimations()
        rippleContainer.alpha = 1.0

        audioManager.playConchAnswer(chosen)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self = self, self.answerToken == token else { return }
            if let sprite = AssetStore.sprite(named: chosen.spriteName) {
                self.answerImageView.image = sprite
                self.answerImageView.bounds = CGRect(
                    x: 0,
                    y: 0,
                    width: sprite.size.width * self.currentScale,
                    height: sprite.size.height * self.currentScale
                )
                self.answerImageView.center = self.mappedPoint(rx: 540.0, ry: chosen.yCenterRef)
                self.answerImageView.transform = CGAffineTransform(scaleX: 0.90, y: 0.90)

                UIView.animate(withDuration: 0.10, delay: 0, options: [.curveEaseOut]) {
                    self.answerImageView.alpha = 1.0
                    self.answerImageView.transform = .identity
                }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + chosen.displayDuration) { [weak self] in
            guard let self = self, self.answerToken == token else { return }
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut]) {
                self.answerImageView.alpha = 0.0
                self.rippleContainer.alpha = 0.0
            }
        }
    }

    private func spawnBubbles() {
        for i in 0..<8 {
            let diam = CGFloat.random(in: 44...104) * currentScale
            let startX = currentOffsetX + CGFloat.random(in: 590...920) * currentScale
            let startY = currentOffsetY + CGFloat.random(in: 1020...1240) * currentScale
            let bubble = makeBubbleView(diameter: diam)
            bubble.center = CGPoint(x: startX, y: startY)
            bubble.alpha = 0.94
            view.insertSubview(bubble, belowSubview: answerImageView)

            let duration = Double.random(in: 1.45...2.15)
            let delay = Double(i) * 0.05
            UIView.animate(
                withDuration: duration,
                delay: delay,
                options: [.curveEaseOut]
            ) {
                bubble.center = CGPoint(x: startX + CGFloat.random(in: -24...24) * self.currentScale, y: -90.0)
                bubble.alpha = 0.0
            } completion: { _ in
                bubble.removeFromSuperview()
            }
        }
    }

    private func makeBubbleView(diameter: CGFloat) -> UIView {
        let v = UIView(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        v.isUserInteractionEnabled = false
        v.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        v.layer.cornerRadius = diameter / 2.0
        v.layer.borderWidth = max(1.4, diameter * 0.038)
        v.layer.borderColor = UIColor.white.withAlphaComponent(0.88).cgColor

        let glint = UIView(frame: CGRect(x: diameter * 0.20, y: diameter * 0.20, width: diameter * 0.22, height: diameter * 0.14))
        glint.backgroundColor = UIColor.white.withAlphaComponent(0.78)
        glint.layer.cornerRadius = diameter * 0.07
        glint.transform = CGAffineTransform(rotationAngle: -0.55)
        v.addSubview(glint)
        return v
    }
}

struct ConchStageRepresentable: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> ConchStageViewController {
        ConchStageViewController()
    }

    func updateUIViewController(_ uiViewController: ConchStageViewController, context: Context) {}
}

struct ContentView: View {
    var body: some View {
        ConchStageRepresentable()
            .ignoresSafeArea()
    }
}
