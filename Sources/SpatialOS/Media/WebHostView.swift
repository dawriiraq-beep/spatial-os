import QuartzCore
import UIKit
import WebKit

/// Hidden host for every live `WKWebView`.
///
/// WebKit only paints — and only produces snapshots for — web views that are part of the active, visible
/// window. A web view parked outside that tree (or inside a SwiftUI view that gets torn down / re-parented)
/// stops rendering and its texture goes black. So this container lives directly in the app's key
/// `UIWindow`, at index 0 behind the SwiftUI / ARView layer, with alpha 0.02 (the compositor still draws it,
/// the eye cannot see it) and touches disabled. Every web view inside keeps its real CSS-pixel frame
/// (960×600 for landscape apps) at full opacity of its own — the 0.02 lives on this one level only, so a
/// snapshot of the web view's layer is never multiplied down to near-black. The container's scale transform
/// keeps all of them inside the screen so WebKit treats every tile as exposed.
@MainActor
final class WebHostContainer: UIView {
    static let canvas = CGSize(width: 960, height: 960)
    static let shared = WebHostContainer(frame: CGRect(origin: .zero, size: WebHostContainer.canvas))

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
        isOpaque = false
        alpha = 0.02
        isUserInteractionEnabled = false
        clipsToBounds = false
        accessibilityElementsHidden = true
        // Multiply the alpha into each layer instead of flattening the subtree off-screen every frame.
        layer.allowsGroupOpacity = false
    }

    /// Puts the container at the very back of the app's key window. Cheap enough to call every pump tick;
    /// it re-parents only when SwiftUI / scene changes moved the window.
    func ensureInstalled() {
        guard let window = Self.hostWindow() else { return }
        if superview !== window {
            removeFromSuperview()
            window.insertSubview(self, at: 0)
        } else if window.subviews.first !== self {
            window.sendSubviewToBack(self)
        }
        fit(in: window.bounds)
    }

    private func fit(in bounds: CGRect) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let scale = min(1, min(bounds.width / Self.canvas.width, bounds.height / Self.canvas.height))
        if abs(transform.a - scale) > 0.0001 || abs(transform.d - scale) > 0.0001 {
            transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        let target = CGPoint(x: bounds.midX, y: bounds.midY)
        if center != target { center = target }
    }

    /// Adds a web view at its real CSS size (fully opaque; the container provides the near-zero alpha).
    func add(_ webView: WKWebView, size: CGSize) {
        webView.transform = .identity
        webView.frame = CGRect(origin: .zero, size: size)
        webView.alpha = 1
        webView.isHidden = false
        webView.isUserInteractionEnabled = false
        addSubview(webView)
        ensureInstalled()
    }

    func remove(_ webView: WKWebView) {
        webView.removeFromSuperview()
    }

    private static func hostWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.session.role == .windowApplication }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow ?? scene?.windows.first
    }
}

/// Independent 15 Hz clock for web capture. It is decoupled from the 120 Hz render / touch display link:
/// the touch loop never waits for a web frame, and web capture never runs inside a render tick.
///
/// Focus-based schedule: only the active window is captured at 15 fps (≤ 960 px wide). All other windows run
/// at 2 fps (0.75 of that size), and at most one background capture starts per tick (round-robin), so ten
/// open pages cost about as much as one.
@MainActor
final class WebFramePump: NSObject {
    static let shared = WebFramePump()

    private var link: CADisplayLink?
    private let clients = NSHashTable<WebWindowContent>.weakObjects()
    private var ticks = 0
    private var backgroundCursor = 0

    func register(_ content: WebWindowContent) {
        clients.add(content)
        WebHostContainer.shared.ensureInstalled()
        startIfNeeded()
    }

    func unregister(_ content: WebWindowContent) {
        clients.remove(content)
        if clients.allObjects.isEmpty { stop() }
    }

    private func startIfNeeded() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 15, preferred: 15)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        guard UIApplication.shared.applicationState != .background else { return }
        ticks += 1
        if ticks % 8 == 1 { WebHostContainer.shared.ensureInstalled() }
        let now = link.timestamp
        let all = clients.allObjects
        guard !all.isEmpty else { return }
        // Active window first (it never waits), then the background windows starting after the last one
        // that got the shared slot.
        var backgroundSlot = true
        for content in all where content.isActiveWindow {
            content.pump(now: now, mayCaptureBackground: false)
        }
        let background = all.filter { !$0.isActiveWindow }
        guard !background.isEmpty else { return }
        let start = backgroundCursor % background.count
        for offset in 0..<background.count {
            let index = (start + offset) % background.count
            if background[index].pump(now: now, mayCaptureBackground: backgroundSlot), backgroundSlot {
                backgroundSlot = false
                backgroundCursor = index + 1
            }
        }
    }
}
