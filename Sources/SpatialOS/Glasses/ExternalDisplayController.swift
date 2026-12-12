import ARKit
import RealityKit
import UIKit

/// Stereoscopic scene renderer: one ARView per eye (side-by-side). Used for
///  • USB-C glasses (external display, optional SBS), and
///  • the phone's own screen inside a VR headset (roll-free head tracking, IPD calibration, lens-distortion
///    correction, "Exit VR" capsule in both eyes + two-finger tap to leave; optional camera passthrough).
@MainActor
final class ExternalDisplayController: UIViewController {
    private(set) var bindings: [SpatialSceneBinding] = []
    private var arViews: [ARView] = []
    private var baseLayers: [UIView] = []
    private var personLayers: [UIView] = []
    private var cameras: [PerspectiveCamera] = []
    private var viewer = ViewerPose(transform: matrix_identity_float4x4)
    private var lensPass: LensDistortionPass?
    /// Lens pass shared with the passthrough renderer so both layers are distorted identically.
    var lensPassForPassthrough: LensDistortionPass? { lensPass }

    var stereoSideBySide = false {
        didSet { if oldValue != stereoSideBySide, isViewLoaded { rebuild() } }
    }
    /// Vertical field of view per eye, degrees.
    var verticalFieldOfView: Float = 26 {
        didSet { for c in cameras { c.camera.fieldOfViewInDegrees = verticalFieldOfView } }
    }
    /// Camera passthrough layers (VR mode).
    var passthroughEnabled = false {
        didSet { if oldValue != passthroughEnabled, isViewLoaded { rebuild() } }
    }
    /// Follow the full 6-DoF pose (VR, phone on the head) instead of a level, fixed viewer.
    var followsFullPose = false
    /// Distance between the eyes in metres (55…72 mm in VR mode).
    var eyeSeparation: Float = 0.064 {
        didSet { updateViewer(viewer) }
    }
    /// Lens distortion strength (0 = off).
    var lensStrength: Float = 0 {
        didSet { lensPass?.strength = lensStrength }
    }
    /// Phone-in-headset chrome: an "Exit VR" capsule at the top centre of each eye and a two-finger tap
    /// anywhere to leave. Off for USB-C glasses.
    var showsHeadsetChrome = false {
        didSet { if oldValue != showsHeadsetChrome, isViewLoaded { updateHeadsetChrome() } }
    }

    var onBindingsChanged: (@MainActor ([SpatialSceneBinding]) -> Void)?
    /// The user asked to leave VR (Exit VR button or two-finger tap).
    var onExitRequested: (@MainActor () -> Void)?

    private var exitButtons: [VRExitButton] = []
    private var twoFingerTap: UITapGestureRecognizer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.isMultipleTouchEnabled = true
        // The eyes are laid out on the full bounds (never the safe area): no bars at the top / bottom.
        view.insetsLayoutMarginsFromSafeArea = false
        viewRespectsSystemMinimumLayoutMargins = false
        rebuild()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutViews()
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        (showsHeadsetChrome || passthroughEnabled) ? .landscapeRight : .all
    }

    private func rebuild() {
        for v in arViews { v.removeFromSuperview() }
        for v in baseLayers + personLayers { v.removeFromSuperview() }
        arViews.removeAll(); baseLayers.removeAll(); personLayers.removeAll()
        cameras.removeAll(); bindings.removeAll()
        let wantsLens = passthroughEnabled || showsHeadsetChrome || lensStrength != 0
        lensPass = wantsLens ? LensDistortionPass(strength: lensStrength) : nil

        let count = stereoSideBySide ? 2 : 1
        for _ in 0..<count {
            let base = UIView()
            base.layer.contentsGravity = .resizeAspectFill
            base.clipsToBounds = true
            base.isUserInteractionEnabled = false
            if passthroughEnabled { view.addSubview(base) }

            let arView = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
            arView.environment.background = passthroughEnabled ? .color(.clear) : .color(.black)
            arView.backgroundColor = passthroughEnabled ? .clear : .black
            arView.isOpaque = !passthroughEnabled
            arView.renderOptions.insert(.disableMotionBlur)
            arView.renderOptions.insert(.disableDepthOfField)
            arView.isUserInteractionEnabled = false
            if let pass = lensPass {
                arView.renderCallbacks.postProcess = { @Sendable context in pass.encode(context) }
            }
            view.addSubview(arView)

            let person = UIView()
            person.layer.contentsGravity = .resizeAspectFill
            person.clipsToBounds = true
            person.isUserInteractionEnabled = false
            if passthroughEnabled { view.addSubview(person) }

            let anchor = AnchorEntity(world: .zero)
            let camera = PerspectiveCamera()
            camera.camera.fieldOfViewInDegrees = verticalFieldOfView
            camera.camera.near = 0.05
            camera.camera.far = 80
            let binding = SpatialSceneBinding(isPrimary: false)
            anchor.addChild(camera)
            anchor.addChild(binding.root)
            arView.scene.addAnchor(anchor)

            arViews.append(arView); baseLayers.append(base); personLayers.append(person)
            cameras.append(camera); bindings.append(binding)
        }
        layoutViews()
        updateViewer(viewer)
        updateHeadsetChrome()
        onBindingsChanged?(bindings)
    }

    private func layoutViews() {
        let bounds = view.bounds
        let count = max(arViews.count, 1)
        let w = bounds.width / CGFloat(count)
        for i in 0..<arViews.count {
            let frame = CGRect(x: CGFloat(i) * w, y: 0, width: w, height: bounds.height)
            arViews[i].frame = frame
            if i < baseLayers.count { baseLayers[i].frame = frame }
            if i < personLayers.count { personLayers[i].frame = frame }
        }
        // "Exit VR" capsule centred at the top of each eye so both eyes fuse it into one button.
        let size = VRExitButton.preferredSize
        for (i, button) in exitButtons.enumerated() {
            let eye = i < arViews.count ? arViews[i].frame : bounds
            button.frame = CGRect(x: eye.midX - size.width / 2, y: eye.minY + 16, width: size.width, height: size.height)
        }
    }

    private func updateHeadsetChrome() {
        let wanted = showsHeadsetChrome ? max(arViews.count, 1) : 0
        while exitButtons.count > wanted {
            exitButtons.removeLast().removeFromSuperview()
        }
        while exitButtons.count < wanted {
            let button = VRExitButton(frame: CGRect(origin: .zero, size: VRExitButton.preferredSize))
            button.addTarget(self, action: #selector(exitTapped), for: .touchUpInside)
            view.addSubview(button)
            exitButtons.append(button)
        }
        for button in exitButtons { view.bringSubviewToFront(button) }
        if showsHeadsetChrome, twoFingerTap == nil {
            let tap = UITapGestureRecognizer(target: self, action: #selector(twoFingerTapped(_:)))
            tap.numberOfTouchesRequired = 2
            tap.numberOfTapsRequired = 1
            view.addGestureRecognizer(tap)
            twoFingerTap = tap
        }
        twoFingerTap?.isEnabled = showsHeadsetChrome
        layoutViews()
    }

    @objc private func exitTapped() {
        onExitRequested?()
    }

    @objc private func twoFingerTapped(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, showsHeadsetChrome else { return }
        onExitRequested?()
    }

    /// Places the virtual head at `pose`. Full-pose mode (VR) follows the head's heading and pitch but never
    /// its roll, so windows, panels and the keyboard stay perfectly upright in front of the eyes and the
    /// eye offsets stay horizontal; otherwise the view is level with a fixed horizon (glasses).
    func updateViewer(_ pose: ViewerPose) {
        viewer = pose
        let rotation: simd_quatf
        if followsFullPose {
            rotation = levelCameraRotation(forward: pose.forward, right: pose.transform.right)
        } else {
            rotation = yawFacing(-pose.horizontalForward)
        }
        let right = rotation.act(SIMD3<Float>(1, 0, 0))
        for (index, camera) in cameras.enumerated() {
            var offset: Float = 0
            if cameras.count == 2 { offset = index == 0 ? -eyeSeparation / 2 : eyeSeparation / 2 }
            camera.transform = Transform(scale: .one, rotation: rotation, translation: pose.position + right * offset)
        }
    }

    var currentViewer: ViewerPose { viewer }

    /// Updates the camera passthrough layers (same picture in both eyes).
    func setPassthrough(base: CGImage?, person: CGImage?, personAlpha: Float) {
        for v in baseLayers { v.layer.contents = base }
        for v in personLayers {
            v.layer.contents = person
            v.alpha = CGFloat(personAlpha)
        }
    }

    /// Size of one eye's viewport in points.
    var eyeViewportSize: CGSize {
        arViews.first?.bounds.size ?? view.bounds.size
    }

    /// World ray through a normalized (0…1, origin top-left) point of the left / mono image.
    func ray(throughNormalized point: CGPoint) -> Ray? {
        guard let arView = arViews.first, arView.bounds.width > 0 else { return nil }
        let p = CGPoint(x: point.x * arView.bounds.width, y: point.y * arView.bounds.height)
        guard let r = arView.ray(through: p) else { return nil }
        return Ray(origin: r.origin, direction: r.direction)
    }

    /// Attaches a physical-button interaction (Camera Control / volume) to this view.
    func addInteraction(_ interaction: UIInteraction) {
        view.addInteraction(interaction)
    }
}

/// Frosted-glass "‹ Exit VR" capsule drawn at the top of each eye in the side-by-side headset view.
@MainActor
final class VRExitButton: UIControl {
    static let preferredSize = CGSize(width: 128, height: 36)

    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let icon = UIImageView()
    private let label = UILabel()
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        backgroundColor = .clear
        blur.isUserInteractionEnabled = false
        blur.clipsToBounds = true
        blur.layer.cornerCurve = .continuous
        addSubview(blur)

        icon.image = UIImage(systemName: "chevron.backward",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        icon.tintColor = .white
        icon.contentMode = .scaleAspectFit
        label.text = "Exit VR"
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = .white

        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(label)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        // 0.5 pt specular rim + soft shadow, like the rest of the glass chrome.
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.white.withAlphaComponent(0.6).cgColor
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)

        isAccessibilityElement = true
        accessibilityLabel = "Exit VR"
        accessibilityTraits = .button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blur.frame = bounds
        blur.layer.cornerRadius = bounds.height / 2
        layer.cornerRadius = bounds.height / 2
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }
}
