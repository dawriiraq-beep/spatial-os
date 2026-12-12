@preconcurrency import ARKit
import Observation
import UIKit

/// Stereoscopic VR headset mode: the iPhone sits in a phone-in-headset viewer. The scene is rendered
/// side-by-side (one ARView per eye) with roll-free head tracking, IPD calibration (55–72 mm), lens
/// correction and an "Exit VR" capsule in both eyes. The ARKit camera / LiDAR are switched off inside the
/// headset (head pose comes from the gyroscope, the backdrop is a 360° world) to keep the phone cool;
/// `process(frame:)` only runs if a caller re-enables passthrough while ARKit is still running.
@MainActor
@Observable
final class VRModeController {
    private(set) var isActive = false
    /// Interpupillary distance in millimetres, 55…72.
    var ipdMillimeters: Int {
        didSet {
            let clamped = ipdMillimeters.clamped(to: 55...72)
            if clamped != ipdMillimeters { ipdMillimeters = clamped; return }
            UserDefaults.standard.set(clamped, forKey: "vr.ipd")
            controller?.eyeSeparation = Float(clamped) / 1000
        }
    }
    /// Lens barrel-correction strength ×100 (0…50).
    var lensStrength: Int {
        didSet {
            let clamped = lensStrength.clamped(to: 0...50)
            if clamped != lensStrength { lensStrength = clamped; return }
            UserDefaults.standard.set(clamped, forKey: "vr.lens")
            controller?.lensStrength = Float(clamped) / 100
        }
    }

    @ObservationIgnored private(set) var controller: ExternalDisplayController?
    @ObservationIgnored private let passthrough = PassthroughRenderer()
    @ObservationIgnored var onControllerReady: (@MainActor (ExternalDisplayController) -> Void)?

    init() {
        let d = UserDefaults.standard
        let ipd = d.object(forKey: "vr.ipd") as? Int ?? 63
        let lens = d.object(forKey: "vr.lens") as? Int ?? 22
        ipdMillimeters = ipd.clamped(to: 55...72)
        lensStrength = lens.clamped(to: 0...50)
    }

    /// Builds the stereo renderer. The SwiftUI layer hosts `controller.view` full screen.
    func start() -> ExternalDisplayController {
        let c = ExternalDisplayController()
        c.stereoSideBySide = true
        c.passthroughEnabled = false
        c.showsHeadsetChrome = true
        c.followsFullPose = true
        c.verticalFieldOfView = 85
        c.eyeSeparation = Float(ipdMillimeters) / 1000
        c.lensStrength = Float(lensStrength) / 100
        controller = c
        isActive = true
        onControllerReady?(c)
        return c
    }

    func stop() {
        isActive = false
        controller?.setPassthrough(base: nil, person: nil, personAlpha: 0)
        controller = nil
    }

    func setViewer(_ pose: ViewerPose) {
        controller?.updateViewer(pose)
    }

    /// Feeds a new camera frame to the passthrough layers.
    func process(frame: ARFrame, immersion: Float) {
        guard isActive, let controller else { return }
        let includePerson = immersion > 0.02
        let output = passthrough.render(frame: frame, eyeViewport: controller.eyeViewportSize,
                                        lens: controller.lensPassForPassthrough, includePerson: includePerson)
        controller.setPassthrough(base: output.base, person: output.person, personAlpha: includePerson ? 1 : 0)
    }

    static func requestOrientation(landscape: Bool) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.session.role == .windowApplication }) else { return }
        let mask: UIInterfaceOrientationMask = landscape ? .landscapeRight : .portrait
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
}
