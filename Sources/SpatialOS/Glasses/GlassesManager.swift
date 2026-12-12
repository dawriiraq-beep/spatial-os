@preconcurrency import AVFoundation
import Observation
import UIKit

/// Detects USB-C AR glasses (XREAL / Rokid / VITURE and generic DisplayPort-alt-mode glasses),
/// attaches the external display scene and reports the state to the app.
@MainActor
@Observable
final class GlassesManager {
    static let shared = GlassesManager()

    enum Vendor: String, Sendable {
        case xreal = "XREAL"
        case rokid = "Rokid"
        case viture = "VITURE"
        case generic = "USB-C Glasses"
    }

    private(set) var isConnected = false
    private(set) var vendor: Vendor?
    private(set) var resolutionText = ""
    private(set) var audioRouteName: String?
    /// User preference: expand to a side-by-side stereo signal.
    var stereoSideBySide = false {
        didSet { controller?.stereoSideBySide = stereoSideBySide }
    }
    /// Field of view, degrees (vertical).
    var verticalFieldOfView: Float = 26 {
        didSet { controller?.verticalFieldOfView = verticalFieldOfView }
    }

    @ObservationIgnored private(set) var controller: ExternalDisplayController?
    @ObservationIgnored private var window: UIWindow?
    @ObservationIgnored private weak var scene: UIWindowScene?
    @ObservationIgnored private var started = false

    @ObservationIgnored var onConnected: (@MainActor (ExternalDisplayController) -> Void)?
    @ObservationIgnored var onDisconnected: (@MainActor () -> Void)?

    private init() {}

    /// Starts observing hardware changes. Idempotent.
    func startMonitoring() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshAudioRoute() }
        }
        refreshAudioRoute()
        // Scenes that connected before monitoring started.
        for case let ws as UIWindowScene in UIApplication.shared.connectedScenes
        where ws.session.role == .windowExternalDisplayNonInteractive {
            attach(windowScene: ws)
        }
    }

    // MARK: Scene lifecycle (called from ExternalSceneDelegate)

    func attach(windowScene: UIWindowScene) {
        guard window == nil else { return }
        scene = windowScene
        let controller = ExternalDisplayController()
        controller.stereoSideBySide = stereoSideBySide
        controller.verticalFieldOfView = verticalFieldOfView
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = controller
        window.backgroundColor = .black
        window.isHidden = false
        self.window = window
        self.controller = controller

        let screen = windowScene.screen
        let pixels = screen.nativeBounds.size
        resolutionText = "\(Int(pixels.width))×\(Int(pixels.height)) @ \(screen.maximumFramesPerSecond) Hz"
        refreshAudioRoute()
        vendor = identifyVendor()
        isConnected = true
        onConnected?(controller)
    }

    func detach(windowScene: UIWindowScene) {
        guard scene === windowScene || scene == nil else { return }
        window?.isHidden = true
        window = nil
        controller = nil
        scene = nil
        isConnected = false
        vendor = nil
        resolutionText = ""
        onDisconnected?()
    }

    // MARK: Identification

    private func refreshAudioRoute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let usb = outputs.first { $0.portType == .usbAudio || $0.portType == .headphones && $0.portName.lowercased().contains("usb") }
        audioRouteName = usb?.portName
        if isConnected { vendor = identifyVendor() }
    }

    private func identifyVendor() -> Vendor {
        let names = (AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portName) + [UIDevice.current.name])
            .joined(separator: " ").lowercased()
        if names.contains("xreal") || names.contains("nreal") { return .xreal }
        if names.contains("rokid") { return .rokid }
        if names.contains("viture") { return .viture }
        return .generic
    }

    var displayName: String {
        guard isConnected, let vendor else { return "No glasses" }
        return vendor.rawValue
    }
}

/// Scene delegate for the external-display scene role.
@MainActor
final class ExternalSceneDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        GlassesManager.shared.attach(windowScene: windowScene)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene else { return }
        GlassesManager.shared.detach(windowScene: windowScene)
    }
}
