import AVFoundation
import EeveeSpotifyC
import MediaPlayer
import UIKit

/// Apple Music-style pill slider that smoothly thickens with a spring animation on touch
/// and emits continuous scrub values without native UISlider thumb jitter.
final class AppleMusicFluidSlider: UIControl {
    private let trackContainer = UIView()
    private let trackBackground = UIView()
    private let fillView = UIView()
    private let impactFeedback = UIImpactFeedbackGenerator(style: .light)

    private var _value: CGFloat = 0
    private(set) var isInteracting = false
    private let restingHeight: CGFloat = 7.0
    private let expandedHeight: CGFloat = 13.0

    var value: CGFloat {
        get { _value }
        set {
            let clamped = max(0, min(1, newValue))
            guard abs(clamped - _value) > 0.0002 else { return }
            _value = clamped
            updateFillFrame()
        }
    }

    var onValueChanged: ((CGFloat) -> Void)?
    var onInteractionChanged: ((Bool, CGFloat) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        overrideUserInterfaceStyle = .dark
        EeveeMarkGlassOwnView(self)
        isExclusiveTouch = true

        trackContainer.isUserInteractionEnabled = false
        trackContainer.clipsToBounds = true
        trackContainer.layer.cornerCurve = .continuous
        addSubview(trackContainer)

        trackBackground.isUserInteractionEnabled = false
        trackBackground.backgroundColor = UIColor.white.withAlphaComponent(0.20)
        trackContainer.addSubview(trackBackground)

        fillView.isUserInteractionEnabled = false
        fillView.backgroundColor = UIColor.white.withAlphaComponent(0.70)
        trackContainer.addSubview(fillView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = isInteracting ? expandedHeight : restingHeight
        trackContainer.frame = CGRect(
            x: 0,
            y: (bounds.height - h) * 0.5,
            width: bounds.width,
            height: h
        )
        trackContainer.layer.cornerRadius = h * 0.5
        trackBackground.frame = trackContainer.bounds
        updateFillFrame()
    }

    private func updateFillFrame() {
        let w = trackContainer.bounds.width * _value
        fillView.frame = CGRect(x: 0, y: 0, width: w, height: trackContainer.bounds.height)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isEnabled else { return false }
        isInteracting = true
        impactFeedback.prepare()
        impactFeedback.impactOccurred(intensity: 0.5)
        updateValue(for: touch)
        animateInteraction(true)
        onInteractionChanged?(true, _value)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        updateValue(for: touch)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if let touch {
            updateValue(for: touch)
        }
        finishInteraction()
    }

    override func cancelTracking(with event: UIEvent?) {
        finishInteraction()
    }

    private func updateValue(for touch: UITouch) {
        guard bounds.width > 1 else { return }
        let x = touch.location(in: self).x
        let next = max(0, min(1, x / bounds.width))
        if abs(next - _value) > 0.0005 {
            _value = next
            updateFillFrame()
            onValueChanged?(_value)
        }
    }

    private func finishInteraction() {
        guard isInteracting else { return }
        isInteracting = false
        animateInteraction(false)
        onInteractionChanged?(false, _value)
    }

    private func animateInteraction(_ active: Bool) {
        let h = active ? expandedHeight : restingHeight
        UIView.animate(
            withDuration: active ? 0.24 : 0.38,
            delay: 0,
            usingSpringWithDamping: active ? 0.72 : 0.80,
            initialSpringVelocity: 0.3,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.trackContainer.frame = CGRect(
                x: 0,
                y: (self.bounds.height - h) * 0.5,
                width: self.bounds.width,
                height: h
            )
            self.trackContainer.layer.cornerRadius = h * 0.5
            self.trackBackground.frame = self.trackContainer.bounds
            self.trackBackground.backgroundColor = UIColor.white.withAlphaComponent(active ? 0.28 : 0.20)
            self.fillView.backgroundColor = UIColor.white.withAlphaComponent(active ? 0.96 : 0.70)
            self.updateFillFrame()
        }
    }
}

/// Synchronized Apple Music-style volume bar backed by a hidden MPVolumeView slider
/// and live AVAudioSession.outputVolume KVO for physical volume button sync.
final class AppleMusicVolumeBarView: UIView {
    private let minIcon = UIImageView()
    private let maxIcon = UIImageView()
    private let slider = AppleMusicFluidSlider()
    private let systemVolumeView = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 120, height: 30))
    private var volumeObservation: NSKeyValueObservation?
    private var isDragging = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        overrideUserInterfaceStyle = .dark
        EeveeMarkGlassOwnView(self)

        let symConfig = UIImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
        minIcon.image = UIImage(systemName: "speaker.fill", withConfiguration: symConfig)
        minIcon.tintColor = UIColor.white.withAlphaComponent(0.54)
        minIcon.contentMode = .scaleAspectFit
        addSubview(minIcon)

        maxIcon.image = UIImage(systemName: "speaker.wave.3.fill", withConfiguration: symConfig)
        maxIcon.tintColor = UIColor.white.withAlphaComponent(0.54)
        maxIcon.contentMode = .scaleAspectFit
        addSubview(maxIcon)

        slider.value = CGFloat(AVAudioSession.sharedInstance().outputVolume)
        slider.onValueChanged = { [weak self] newValue in
            self?.applySystemVolume(Float(newValue))
        }
        slider.onInteractionChanged = { [weak self] active, finalValue in
            guard let self else { return }
            self.isDragging = active
            self.animateIcons(expanded: active)
            if !active {
                self.applySystemVolume(Float(finalValue))
            }
        }
        addSubview(slider)

        systemVolumeView.alpha = 0.01
        systemVolumeView.isUserInteractionEnabled = false
        addSubview(systemVolumeView)

        volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let newVolume = change.newValue else { return }
            DispatchQueue.main.async {
                guard let self, !self.isDragging else { return }
                self.slider.value = CGFloat(newVolume)
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        volumeObservation?.invalidate()
    }

    func refreshFromSystem() {
        guard !isDragging else { return }
        slider.value = CGFloat(AVAudioSession.sharedInstance().outputVolume)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let iconSize: CGFloat = 16
        let gap: CGFloat = 13
        minIcon.frame = CGRect(x: 0, y: (bounds.height - iconSize) * 0.5, width: iconSize, height: iconSize)
        maxIcon.frame = CGRect(x: bounds.width - iconSize, y: (bounds.height - iconSize) * 0.5, width: iconSize, height: iconSize)
        let sliderX = iconSize + gap
        let sliderW = max(40, bounds.width - 2 * (iconSize + gap))
        slider.frame = CGRect(x: sliderX, y: 0, width: sliderW, height: bounds.height)
    }

    private func applySystemVolume(_ volume: Float) {
        let clamped = max(0, min(1, volume))
        for subview in systemVolumeView.subviews {
            if let mpSlider = subview as? UISlider {
                mpSlider.setValue(clamped, animated: false)
                mpSlider.sendActions(for: .valueChanged)
                return
            }
        }
    }

    private func animateIcons(expanded: Bool) {
        UIView.animate(withDuration: 0.24, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            let color = UIColor.white.withAlphaComponent(expanded ? 0.95 : 0.54)
            self.minIcon.tintColor = color
            self.maxIcon.tintColor = color
            let scale: CGFloat = expanded ? 1.12 : 1.0
            self.minIcon.transform = CGAffineTransform(scaleX: scale, y: scale)
            self.maxIcon.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }
}

/// Transport control button with Apple Music's circular translucent press halo and spring bounce.
final class AppleMusicTransportButton: UIButton {
    private let haloView = UIView()
    private let feedback = UIImpactFeedbackGenerator(style: .light)
    private let haloDiameter: CGFloat

    init(haloDiameter: CGFloat) {
        self.haloDiameter = haloDiameter
        super.init(frame: .zero)
        overrideUserInterfaceStyle = .dark
        EeveeMarkGlassOwnView(self)
        tintColor = .white
        adjustsImageWhenHighlighted = false

        haloView.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        haloView.alpha = 0
        haloView.isUserInteractionEnabled = false
        haloView.layer.cornerRadius = haloDiameter * 0.5
        insertSubview(haloView, at: 0)

        addTarget(self, action: #selector(handlePressDown), for: [.touchDown, .touchDragEnter])
        addTarget(self, action: #selector(handlePressUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        haloView.bounds = CGRect(x: 0, y: 0, width: haloDiameter, height: haloDiameter)
        haloView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        haloView.layer.cornerRadius = haloDiameter * 0.5
    }

    func setSymbol(_ name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight = .bold, animated: Bool = false) {
        let cfg = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let img = UIImage(systemName: name, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate)
        if animated {
            UIView.transition(with: self, duration: 0.16, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.setImage(img, for: .normal)
            }
        } else {
            setImage(img, for: .normal)
        }
    }

    @objc private func handlePressDown() {
        feedback.impactOccurred(intensity: 0.55)
        UIView.animate(withDuration: 0.13, delay: 0, options: [.allowUserInteraction, .curveEaseOut, .beginFromCurrentState]) {
            self.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
            self.haloView.alpha = 1.0
            self.haloView.transform = CGAffineTransform(scaleX: 1.05, y: 1.05)
        }
    }

    @objc private func handlePressUp() {
        UIView.animate(
            withDuration: 0.36,
            delay: 0,
            usingSpringWithDamping: 0.66,
            initialSpringVelocity: 0.55,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.transform = .identity
            self.haloView.alpha = 0.0
            self.haloView.transform = .identity
        }
    }
}

/// Refined Apple Music-style circular/rounded-square icon button with subtle translucent fill
/// over the vibrant fluid backdrop (avoiding heavy muddy blur borders).
final class AppleMusicIconPillButton: UIView {
    enum Shape {
        case circle
        case roundedSquare(CGFloat)
    }

    private let platterView = UIView()
    let button = UIButton(type: .custom)
    private let feedback = UIImpactFeedbackGenerator(style: .light)
    private let shape: Shape
    private var isPressed = false
    private let warningFeedback = UINotificationFeedbackGenerator()

    /// Expands the interactive touch target around compact pill glyphs to meet Apple HIG (48x48pt).
    var minimumHitTargetSize = CGSize(width: 48, height: 48)

    var restingFillColor: UIColor = .clear {
        didSet { updateVisualState(animated: false) }
    }

    var activeFillColor: UIColor = UIColor.white.withAlphaComponent(0.24) {
        didSet { updateVisualState(animated: false) }
    }

    var inactiveTintColor: UIColor = UIColor.white.withAlphaComponent(0.68) {
        didSet { updateVisualState(animated: false) }
    }

    var activeTintColor: UIColor = .white {
        didSet { updateVisualState(animated: false) }
    }

    var isSelectedState: Bool = false {
        didSet {
            guard isSelectedState != oldValue else { return }
            updateVisualState(animated: true)
        }
    }

    init(shape: Shape = .circle, restingFillColor: UIColor = .clear) {
        self.shape = shape
        self.restingFillColor = restingFillColor
        super.init(frame: .zero)
        backgroundColor = .clear
        overrideUserInterfaceStyle = .dark
        EeveeMarkGlassOwnView(self)

        platterView.isUserInteractionEnabled = false
        platterView.layer.cornerCurve = .continuous
        addSubview(platterView)

        button.tintColor = inactiveTintColor
        button.adjustsImageWhenHighlighted = false
        button.addTarget(self, action: #selector(handleDown), for: [.touchDown, .touchDragEnter])
        button.addTarget(self, action: #selector(handleUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        addSubview(button)

        updateVisualState(animated: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        platterView.frame = bounds
        switch shape {
        case .circle:
            platterView.layer.cornerRadius = min(bounds.width, bounds.height) * 0.5
        case .roundedSquare(let radius):
            platterView.layer.cornerRadius = radius
        }
        button.frame = bounds
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let extraX = max(0, (minimumHitTargetSize.width - bounds.width) * 0.5)
        let extraY = max(0, (minimumHitTargetSize.height - bounds.height) * 0.5)
        return bounds.insetBy(dx: -extraX, dy: -extraY).contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
        if self.point(inside: point, with: event) {
            return button
        }
        return nil
    }

    func setSymbol(_ name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight = .semibold) {
        let cfg = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let img = UIImage(systemName: name, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate)
        button.setImage(img, for: .normal)
    }

    func shakeRejected() {
        warningFeedback.notificationOccurred(.warning)
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.values = [0, -5, 5, -3.5, 3.5, -1.5, 0]
        anim.duration = 0.34
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(anim, forKey: "eeveeShakeRejected")
    }

    func pulse() {
        feedback.impactOccurred(intensity: 0.65)
        UIView.animate(withDuration: 0.12, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
            self.transform = CGAffineTransform(scaleX: 1.24, y: 1.24)
        } completion: { _ in
            UIView.animate(
                withDuration: 0.36,
                delay: 0,
                usingSpringWithDamping: 0.60,
                initialSpringVelocity: 0.6,
                options: [.allowUserInteraction]
            ) {
                self.transform = .identity
            }
        }
    }

    private func updateVisualState(animated: Bool) {
        let targetBg: UIColor
        if isPressed {
            targetBg = isSelectedState ? activeFillColor : UIColor.white.withAlphaComponent(0.24)
        } else {
            targetBg = isSelectedState ? activeFillColor : restingFillColor
        }
        let targetTint = isSelectedState ? activeTintColor : inactiveTintColor

        let apply = {
            self.platterView.backgroundColor = targetBg
            self.button.tintColor = targetTint
        }
        if animated {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState], animations: apply)
        } else {
            apply()
        }
    }

    @objc private func handleDown() {
        isPressed = true
        updateVisualState(animated: true)
        UIView.animate(withDuration: 0.12, delay: 0, options: [.allowUserInteraction, .curveEaseOut, .beginFromCurrentState]) {
            self.transform = CGAffineTransform(scaleX: 0.90, y: 0.90)
        }
    }

    @objc private func handleUp() {
        isPressed = false
        updateVisualState(animated: true)
        UIView.animate(
            withDuration: 0.30,
            delay: 0,
            usingSpringWithDamping: 0.72,
            initialSpringVelocity: 0.4,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.transform = .identity
        }
    }
}

/// Compact native dark sheet hosting EeveeSpotify's Speed & Pitch DSP controls directly
/// from the Apple Music player's More menu.
final class AppleMusicSpeedPitchSheetViewController: UIViewController {
    private let titleLabel = UILabel()
    private let resetButton = UIButton(type: .system)
    private let speedTitle = UILabel()
    private let speedValue = UILabel()
    private let speedSlider = UISlider()
    private let pitchTitle = UILabel()
    private let pitchValue = UILabel()
    private let pitchSlider = UISlider()
    private let followsLabel = UILabel()
    private let followsSwitch = UISwitch()
    private let feedback = UISelectionFeedbackGenerator()

    private var shownSpeed = 1.0
    private var shownPitch = 0.0

    init() {
        super.init(nibName: nil, bundle: nil)
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        EeveeMarkGlassOwnView(view)
        view.backgroundColor = UIColor(red: 0.10, green: 0.10, blue: 0.13, alpha: 1.0)

        titleLabel.text = "speed_pitch".localized
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.textColor = .white
        view.addSubview(titleLabel)

        resetButton.setTitle("reset_data".localized, for: .normal)
        resetButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        resetButton.tintColor = UIColor(red: 0.98, green: 0.18, blue: 0.32, alpha: 1.0)
        resetButton.addTarget(self, action: #selector(handleResetAll), for: .touchUpInside)
        view.addSubview(resetButton)

        for label in [speedTitle, pitchTitle] {
            label.font = .systemFont(ofSize: 15, weight: .medium)
            label.textColor = UIColor.white.withAlphaComponent(0.72)
            view.addSubview(label)
        }
        for label in [speedValue, pitchValue] {
            label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
            label.textColor = .white
            label.textAlignment = .right
            view.addSubview(label)
        }
        speedTitle.text = "speed_pitch_speed".localized
        pitchTitle.text = "speed_pitch_pitch".localized

        speedSlider.minimumValue = Float(SpeedPitch.speedRange.lowerBound)
        speedSlider.maximumValue = Float(SpeedPitch.speedRange.upperBound)
        speedSlider.tintColor = .white
        speedSlider.addTarget(self, action: #selector(handleSpeedChanged), for: .valueChanged)
        view.addSubview(speedSlider)

        pitchSlider.minimumValue = Float(SpeedPitch.pitchRange.lowerBound)
        pitchSlider.maximumValue = Float(SpeedPitch.pitchRange.upperBound)
        pitchSlider.tintColor = .white
        pitchSlider.addTarget(self, action: #selector(handlePitchChanged), for: .valueChanged)
        view.addSubview(pitchSlider)

        followsLabel.text = "speed_pitch_follows".localized
        followsLabel.font = .systemFont(ofSize: 16, weight: .medium)
        followsLabel.textColor = .white
        view.addSubview(followsLabel)

        followsSwitch.onTintColor = UIColor(red: 0.98, green: 0.18, blue: 0.32, alpha: 1.0)
        followsSwitch.addTarget(self, action: #selector(handleFollowsChanged), for: .valueChanged)
        view.addSubview(followsSwitch)

        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let pad: CGFloat = 22
        let w = view.bounds.width - pad * 2
        var y = view.safeAreaInsets.top + 20

        let resetSize = resetButton.sizeThatFits(CGSize(width: 120, height: 32))
        resetButton.frame = CGRect(x: view.bounds.width - pad - resetSize.width, y: y, width: resetSize.width, height: 32)
        titleLabel.frame = CGRect(x: pad, y: y, width: max(100, resetButton.frame.minX - pad - 12), height: 32)
        y += 50

        speedTitle.frame = CGRect(x: pad, y: y, width: w * 0.5, height: 22)
        speedValue.frame = CGRect(x: pad + w * 0.5, y: y, width: w * 0.5, height: 22)
        y += 28
        speedSlider.frame = CGRect(x: pad, y: y, width: w, height: 34)
        y += 52

        pitchTitle.frame = CGRect(x: pad, y: y, width: w * 0.5, height: 22)
        pitchValue.frame = CGRect(x: pad + w * 0.5, y: y, width: w * 0.5, height: 22)
        y += 28
        pitchSlider.frame = CGRect(x: pad, y: y, width: w, height: 34)
        y += 56

        let swSize = followsSwitch.sizeThatFits(.zero)
        followsSwitch.frame = CGRect(x: view.bounds.width - pad - swSize.width, y: y + (36 - swSize.height) * 0.5, width: swSize.width, height: swSize.height)
        followsLabel.frame = CGRect(x: pad, y: y, width: max(100, followsSwitch.frame.minX - pad - 12), height: 36)
    }

    private func refresh() {
        let speedAvailable = SpeedPitch.speedAvailable
        let pitchAvailable = SpeedPitch.pitchAvailable
        shownSpeed = SpeedPitch.speed
        shownPitch = SpeedPitch.semitones
        followsSwitch.isOn = UserDefaults.speedPitchOptions.pitchFollowsSpeed
        followsSwitch.isEnabled = speedAvailable
        speedSlider.isEnabled = speedAvailable
        speedSlider.value = Float(shownSpeed)

        let following = speedAvailable && followsSwitch.isOn && shownSpeed != 1
        let pitchFree = pitchAvailable && !following
        pitchSlider.isEnabled = pitchFree
        pitchSlider.value = Float(following ? 0 : shownPitch)

        let unavailable = "speed_pitch_unavailable".localized
        speedValue.text = speedAvailable ? String(format: "%.2f\u{00D7}", shownSpeed) : unavailable
        if !pitchAvailable {
            pitchValue.text = unavailable
        } else if following {
            pitchValue.text = "speed_pitch_follows_value".localized
        } else if shownPitch == 0 {
            pitchValue.text = "0"
        } else {
            let formatted = (shownPitch > 0 ? "+" : "") + String(format: "%.0f", shownPitch)
            pitchValue.text = "speed_pitch_semitones".localizeWithFormat(formatted)
        }
    }

    @objc private func handleSpeedChanged() {
        let snapped = SpeedPitch.snapped(Double(speedSlider.value))
        guard snapped != shownSpeed else { return }
        if snapped == 1 || shownSpeed == 1 { feedback.selectionChanged() }
        shownSpeed = snapped
        SpeedPitch.speed = snapped
        refresh()
    }

    @objc private func handlePitchChanged() {
        let rounded = Double(pitchSlider.value).rounded()
        guard rounded != shownPitch else { return }
        if rounded == 0 || shownPitch == 0 { feedback.selectionChanged() }
        shownPitch = rounded
        SpeedPitch.semitones = rounded
        refresh()
    }

    @objc private func handleFollowsChanged() {
        UserDefaults.speedPitchOptions.pitchFollowsSpeed = followsSwitch.isOn
        SpeedPitch.applyPitchFollowsSpeed(followsSwitch.isOn)
        feedback.selectionChanged()
        refresh()
    }

    @objc private func handleResetAll() {
        feedback.selectionChanged()
        SpeedPitch.speed = 1.0
        SpeedPitch.semitones = 0.0
        refresh()
    }
}
