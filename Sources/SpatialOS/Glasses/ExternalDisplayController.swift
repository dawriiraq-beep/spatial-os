import ARKit
import RealityKit
import UIKit

/// Renders the spatial scene on the USB-C glasses display (mono, or side-by-side stereo for glasses
/// that expand a 2× wide signal into two eyes).
@MainActor
final class ExternalDisplayController: UIViewController {
    private(set) var bindings: [SpatialSceneBinding] = []
    private var arViews: [ARView] = []
    private var cameras: [PerspectiveCamera] = []
    private var viewer = ViewerPose(transform: matrix_identity_float4x4)

    var stereoSideBySide = false {
        didSet { if oldValue != stereoSideBySide, isViewLoaded { rebuild() } }
    }
    /// Vertical field of view of the glasses in degrees.
    var verticalFieldOfView: Float = 26 {
        didSet { applyFieldOfView() }
    }
    let eyeSeparation: Float = 0.064

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        rebuild()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutViews()
    }

    override var prefersStatusBarHidden: Bool { true }

    private func rebuild() {
        for v in arViews { v.removeFromSuperview() }
        arViews.removeAll()
        cameras.removeAll()
        bindings.removeAll()

        let count = stereoSideBySide ? 2 : 1
        for _ in 0..<count {
            let arView = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
            arView.environment.background = .color(.black)
            arView.renderOptions.insert(.disableMotionBlur)
            arView.renderOptions.insert(.disableDepthOfField)
            arView.isUserInteractionEnabled = false
            view.addSubview(arView)

            let anchor = AnchorEntity(world: .zero)
            let camera = PerspectiveCamera()
            camera.camera.fieldOfViewInDegrees = verticalFieldOfView
            camera.camera.near = 0.05
            camera.camera.far = 60
            let binding = SpatialSceneBinding(isPrimary: false)
            anchor.addChild(camera)
            anchor.addChild(binding.root)
            arView.scene.addAnchor(anchor)

            arViews.append(arView)
            cameras.append(camera)
            bindings.append(binding)
        }
        layoutViews()
        updateViewer(viewer)
        onBindingsChanged?(bindings)
    }

    var onBindingsChanged: (@MainActor ([SpatialSceneBinding]) -> Void)?

    private func layoutViews() {
        let bounds = view.bounds
        if arViews.count == 2 {
            arViews[0].frame = CGRect(x: 0, y: 0, width: bounds.width / 2, height: bounds.height)
            arViews[1].frame = CGRect(x: bounds.width / 2, y: 0, width: bounds.width / 2, height: bounds.height)
        } else {
            arViews.first?.frame = bounds
        }
    }

    private func applyFieldOfView() {
        for c in cameras { c.camera.fieldOfViewInDegrees = verticalFieldOfView }
    }

    /// Places the virtual head (level with the horizon) at `pose`.
    func updateViewer(_ pose: ViewerPose) {
        viewer = pose
        let forward = pose.horizontalForward
        let rotation = yawFacing(-forward)
        let right = rotation.act(SIMD3<Float>(1, 0, 0))
        for (index, camera) in cameras.enumerated() {
            var offset: Float = 0
            if cameras.count == 2 { offset = index == 0 ? -eyeSeparation / 2 : eyeSeparation / 2 }
            camera.transform = Transform(scale: .one, rotation: rotation, translation: pose.position + right * offset)
        }
    }

    var currentViewer: ViewerPose { viewer }

    /// World ray through a normalized (0…1, origin top-left) point of the left / mono image.
    func ray(throughNormalized point: CGPoint) -> Ray? {
        guard let arView = arViews.first, arView.bounds.width > 0 else { return nil }
        let p = CGPoint(x: point.x * arView.bounds.width, y: point.y * arView.bounds.height)
        guard let r = arView.ray(through: p) else { return nil }
        return Ray(origin: r.origin, direction: r.direction)
    }
}
