@preconcurrency import ARKit
import CoreGraphics
import CoreVideo
import Observation
@preconcurrency import Vision

/// One hand-pose measurement derived from the back-camera image.
struct HandSample: Sendable {
    /// Midpoint between thumb tip and index tip in normalized image space (origin top-left).
    var pinchPoint: CGPoint
    /// thumb–index distance divided by palm length; ~0.1 when pinched, ≥0.6 when open.
    var pinchRatio: Float
    var confidence: Float
    var displayTransform: CGAffineTransform
    var viewport: CGSize
}

/// Runs Vision hand-pose detection off the main actor.
actor HandPoseProcessor {
    private let request: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 1
        return r
    }()

    func process(buffer: UncheckedBox<CVPixelBuffer>, displayTransform: CGAffineTransform, viewport: CGSize) -> HandSample? {
        let pixelBuffer = buffer.value
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let observation = request.results?.first else { return nil }

        guard let thumb = try? observation.recognizedPoint(.thumbTip),
              let index = try? observation.recognizedPoint(.indexTip),
              let wrist = try? observation.recognizedPoint(.wrist),
              let middle = try? observation.recognizedPoint(.middleMCP) else { return nil }
        let confidence = min(thumb.confidence, index.confidence, wrist.confidence, middle.confidence)
        guard confidence > 0.3 else { return nil }

        let w = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
        let h = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            hypot((a.x - b.x) * w, (a.y - b.y) * h)
        }
        let palm = max(distance(wrist.location, middle.location), 1)
        let ratio = Float(distance(thumb.location, index.location) / palm)
        let mid = CGPoint(x: (thumb.location.x + index.location.x) / 2,
                          y: 1 - (thumb.location.y + index.location.y) / 2)
        return HandSample(pinchPoint: mid, pinchRatio: ratio, confidence: confidence,
                          displayTransform: displayTransform, viewport: viewport)
    }
}

/// Air Pinch / drag recognizer: turns thumb–index pinches seen by the back camera into pointer events
/// on screen coordinates, so windows can be tapped and dragged without touching the display.
@MainActor
@Observable
final class HandTracker {
    var isEnabled = true {
        didSet { if !isEnabled { reset() } }
    }
    private(set) var cursor: CGPoint?
    private(set) var isPinching = false
    private(set) var handVisible = false

    @ObservationIgnored var onPinchBegan: (@MainActor (CGPoint) -> Void)?
    @ObservationIgnored var onPinchMoved: (@MainActor (CGPoint) -> Void)?
    @ObservationIgnored var onPinchEnded: (@MainActor (CGPoint) -> Void)?
    @ObservationIgnored var onHover: (@MainActor (CGPoint?) -> Void)?

    private let processor = HandPoseProcessor()
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var lastSubmit: TimeInterval = 0
    @ObservationIgnored private var smoothed: CGPoint?
    @ObservationIgnored private var lostFrames = 0
    @ObservationIgnored private var pinchFrames = 0
    @ObservationIgnored private var releaseFrames = 0

    private let engageRatio: Float = 0.32
    private let releaseRatio: Float = 0.52

    func submit(frame: ARFrame, viewportSize: CGSize) {
        guard isEnabled, !inFlight, viewportSize.width > 0 else { return }
        let now = frame.timestamp
        guard now - lastSubmit >= 1.0 / 30.0 else { return }
        lastSubmit = now
        inFlight = true
        let transform = frame.displayTransform(for: .portrait, viewportSize: viewportSize)
        let box = UncheckedBox(frame.capturedImage)
        Task { [weak self] in
            guard let self else { return }
            let sample = await self.processor.process(buffer: box, displayTransform: transform, viewport: viewportSize)
            self.inFlight = false
            self.handle(sample)
        }
    }

    func reset() {
        if isPinching, let c = cursor { onPinchEnded?(c) }
        isPinching = false
        handVisible = false
        cursor = nil
        smoothed = nil
        pinchFrames = 0
        releaseFrames = 0
        onHover?(nil)
    }

    private func handle(_ sample: HandSample?) {
        guard isEnabled else { return }
        guard let sample else {
            lostFrames += 1
            if lostFrames > 5 { reset() }
            return
        }
        lostFrames = 0
        handVisible = true

        let normalized = sample.pinchPoint.applying(sample.displayTransform)
        let raw = CGPoint(x: normalized.x * sample.viewport.width, y: normalized.y * sample.viewport.height)
        let point: CGPoint
        if let previous = smoothed {
            // Speed-adaptive smoothing: steady when still, responsive when moving.
            let speed = hypot(raw.x - previous.x, raw.y - previous.y) / max(sample.viewport.width, 1)
            let alpha = min(1, 0.30 + speed * 9)
            point = CGPoint(x: previous.x + (raw.x - previous.x) * alpha, y: previous.y + (raw.y - previous.y) * alpha)
        } else {
            point = raw
        }
        smoothed = point
        cursor = point

        if isPinching {
            if sample.pinchRatio > releaseRatio {
                releaseFrames += 1
                if releaseFrames >= 2 {
                    isPinching = false
                    releaseFrames = 0
                    onPinchEnded?(point)
                    return
                }
            } else {
                releaseFrames = 0
            }
            onPinchMoved?(point)
        } else {
            if sample.pinchRatio < engageRatio {
                pinchFrames += 1
                if pinchFrames >= 2 {
                    pinchFrames = 0
                    isPinching = true
                    onPinchBegan?(point)
                    return
                }
            } else {
                pinchFrames = 0
            }
            onHover?(point)
        }
    }
}
