import QuartzCore
import UIKit

/// Drives the spatial runtime at the display's native rate. Requesting a 120 Hz range keeps the
/// ProMotion panel at 120 Hz (together with `CADisableMinimumFrameDurationOnPhone` in Info.plist).
@MainActor
final class DisplayLinkDriver: NSObject {
    private var link: CADisplayLink?
    var onTick: (@MainActor (CADisplayLink) -> Void)?
    private(set) var targetFramesPerSecond = 120

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Thermal throttling: lowers the display-link ceiling (120 → 90 → 60 → 30 fps).
    func setMaximumFramesPerSecond(_ fps: Int) {
        guard fps != targetFramesPerSecond else { return }
        targetFramesPerSecond = fps
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: Float(min(30, fps)), maximum: Float(fps), preferred: Float(fps))
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        onTick?(link)
    }
}
