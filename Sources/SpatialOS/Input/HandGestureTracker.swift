@preconcurrency import ARKit
import CoreGraphics
import CoreVideo
import Observation
@preconcurrency import Vision

/// One detected hand, in normalized image space (origin top-left, sensor orientation).
struct HandSnapshot: Sendable {
    /// Midpoint between thumb tip and index tip.
    var pinchPoint: CGPoint
    /// Thumb-tip ↔ index-tip distance divided by the image width.
    var pinchDistance: Float
    /// All four fingers extended and the hand is not pinching.
    var isOpenPalm: Bool
    var wrist: CGPoint
    var confidence: Float
}

/// Everything the main actor needs from one Vision pass. Plain value types only (Sendable).
struct HandFrame: Sendable {
    var hands: [HandSnapshot]
    var displayTransform: CGAffineTransform
    var viewport: CGSize
    var timestamp: TimeInterval
}

/// Runs Vision hand-pose detection on a private serial queue. Confined to that queue, hence
/// `@unchecked Sendable`; only `HandFrame` values leave it.
final class HandVisionWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.spatialos.hands.vision", qos: .userInitiated)
    private let request: VNDetectHumanHandPoseRequest

    init() {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        request = r
    }

    func process(buffer: UncheckedBox<CVPixelBuffer>, displayTransform: CGAffineTransform, viewport: CGSize,
                 timestamp: TimeInterval, completion: @escaping @Sendable (HandFrame?) -> Void) {
        queue.async { [self] in
            let request = self.request
            let pixelBuffer = buffer.value
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            guard (try? handler.perform([request])) != nil, let results = request.results, !results.isEmpty else {
                completion(HandFrame(hands: [], displayTransform: displayTransform, viewport: viewport, timestamp: timestamp))
                return
            }
            let w = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
            let h = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
            func pixels(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot((a.x - b.x) * w, (a.y - b.y) * h) }

            var hands: [HandSnapshot] = []
            for observation in results {
                guard let thumb = try? observation.recognizedPoint(.thumbTip),
                      let index = try? observation.recognizedPoint(.indexTip),
                      let wrist = try? observation.recognizedPoint(.wrist),
                      let middleMCP = try? observation.recognizedPoint(.middleMCP) else { continue }
                let confidence = min(thumb.confidence, index.confidence, wrist.confidence, middleMCP.confidence)
                guard confidence > 0.3 else { continue }

                let palm = max(pixels(wrist.location, middleMCP.location), 1)
                let pinchDistance = Float(pixels(thumb.location, index.location) / w)

                var open = false
                if pinchDistance > 0.10,
                   let middle = try? observation.recognizedPoint(.middleTip),
                   let ring = try? observation.recognizedPoint(.ringTip),
                   let little = try? observation.recognizedPoint(.littleTip),
                   min(middle.confidence, ring.confidence, little.confidence) > 0.3 {
                    let tips = [index.location, middle.location, ring.location, little.location]
                    open = tips.allSatisfy { pixels($0, wrist.location) > palm * 1.55 }
                }
                let mid = CGPoint(x: (thumb.location.x + index.location.x) / 2,
                                  y: 1 - (thumb.location.y + index.location.y) / 2)
                hands.append(HandSnapshot(pinchPoint: mid, pinchDistance: pinchDistance, isOpenPalm: open,
                                          wrist: CGPoint(x: wrist.location.x, y: 1 - wrist.location.y),
                                          confidence: confidence))
            }
            hands.sort { $0.wrist.x < $1.wrist.x }      // stable left/right identity
            completion(HandFrame(hands: hands, displayTransform: displayTransform, viewport: viewport, timestamp: timestamp))
        }
    }
}

/// Air gestures from the back camera:
///  • Pinch (thumb–index < 0.045)            → click at the cursor
///  • Pinch + move                            → drag / resize a window
///  • Open palm held 0.8 s                    → toggle the quick control center
///  • Two-hand pinch, move hands apart / near → scale the window
/// When no hand is visible the app falls back to gaze dwell (see `AppModel`).
@MainActor
@Observable
final class HandGestureTracker {
    var isEnabled = true {
        didSet { if !isEnabled { reset() } }
    }
    private(set) var cursor: CGPoint?
    private(set) var isPinching = false
    private(set) var isTwoHand = false
    private(set) var handVisible = false

    @ObservationIgnored var onPinchBegan: (@MainActor (CGPoint) -> Void)?
    @ObservationIgnored var onPinchMoved: (@MainActor (CGPoint) -> Void)?
    @ObservationIgnored var onPinchEnded: (@MainActor (CGPoint) -> Void)?
    @ObservationIgnored var onPinchCancelled: (@MainActor (CGPoint) -> Void)?
    @ObservationIgnored var onHover: (@MainActor (CGPoint?) -> Void)?
    @ObservationIgnored var onOpenPalm: (@MainActor () -> Void)?
    @ObservationIgnored var onTwoHandBegan: (@MainActor () -> Void)?
    /// Ratio of the hand separation to the previous frame (>1 = hands moving apart).
    @ObservationIgnored var onTwoHandScale: (@MainActor (CGFloat) -> Void)?
    @ObservationIgnored var onTwoHandEnded: (@MainActor () -> Void)?

    private let worker = HandVisionWorker()
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var lastSubmit: TimeInterval = 0
    @ObservationIgnored private var smoothed: CGPoint?
    @ObservationIgnored private var lostFrames = 0
    @ObservationIgnored private var engageFrames = 0
    @ObservationIgnored private var releaseFrames = 0
    @ObservationIgnored private var palmStart: TimeInterval?
    @ObservationIgnored private var palmFired = false
    @ObservationIgnored private var lastSeparation: CGFloat = 0

    /// Pinch engages below this and releases above `releaseDistance` (hysteresis).
    static let engageDistance: Float = 0.045
    static let releaseDistance: Float = 0.07
    static let palmHold: TimeInterval = 0.8
    /// 25 Hz keeps battery use moderate.
    private let interval: TimeInterval = 1.0 / 25.0

    func submit(frame: ARFrame, viewportSize: CGSize) {
        guard isEnabled, !inFlight, viewportSize.width > 0 else { return }
        let now = frame.timestamp
        guard now - lastSubmit >= interval else { return }
        lastSubmit = now
        inFlight = true
        let transform = frame.displayTransform(for: .portrait, viewportSize: viewportSize)
        let box = UncheckedBox(frame.capturedImage)
        worker.process(buffer: box, displayTransform: transform, viewport: viewportSize, timestamp: now) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.inFlight = false
                self.handle(result)
            }
        }
    }

    func reset() {
        if isTwoHand { onTwoHandEnded?() }
        if isPinching, let c = cursor { onPinchCancelled?(c) }
        isPinching = false
        isTwoHand = false
        handVisible = false
        cursor = nil
        smoothed = nil
        engageFrames = 0
        releaseFrames = 0
        palmStart = nil
        palmFired = false
        lastSeparation = 0
        onHover?(nil)
    }

    private func screenPoint(_ p: CGPoint, _ frame: HandFrame) -> CGPoint {
        let n = p.applying(frame.displayTransform)
        return CGPoint(x: n.x * frame.viewport.width, y: n.y * frame.viewport.height)
    }

    private func handle(_ frame: HandFrame?) {
        guard isEnabled else { return }
        guard let frame, !frame.hands.isEmpty else {
            lostFrames += 1
            if lostFrames > 5 { reset() }
            return
        }
        lostFrames = 0
        handVisible = true

        // ---- two-hand pinch → scale --------------------------------------------------
        if frame.hands.count >= 2 {
            let a = frame.hands[0], b = frame.hands[1]
            let threshold = isTwoHand ? Self.releaseDistance : Self.engageDistance
            if a.pinchDistance < threshold && b.pinchDistance < threshold {
                let pa = screenPoint(a.pinchPoint, frame), pb = screenPoint(b.pinchPoint, frame)
                let separation = hypot(pa.x - pb.x, pa.y - pb.y)
                if !isTwoHand {
                    if isPinching, let c = cursor { onPinchCancelled?(c) }
                    isPinching = false
                    isTwoHand = true
                    lastSeparation = separation
                    palmStart = nil
                    onTwoHandBegan?()
                } else if lastSeparation > 20, separation > 20 {
                    onTwoHandScale?(separation / lastSeparation)
                    lastSeparation = separation
                }
                cursor = CGPoint(x: (pa.x + pb.x) / 2, y: (pa.y + pb.y) / 2)
                return
            }
        }
        if isTwoHand {
            isTwoHand = false
            lastSeparation = 0
            onTwoHandEnded?()
        }

        // ---- open palm hold → control center -------------------------------------------
        if !isPinching, frame.hands.contains(where: { $0.isOpenPalm }) {
            if palmStart == nil { palmStart = frame.timestamp }
            if let start = palmStart, !palmFired, frame.timestamp - start >= Self.palmHold {
                palmFired = true
                onOpenPalm?()
            }
        } else {
            palmStart = nil
            palmFired = false
        }

        // ---- single-hand pinch / drag -----------------------------------------------------
        guard let hand = frame.hands.min(by: { $0.pinchDistance < $1.pinchDistance }) else { return }
        let raw = screenPoint(hand.pinchPoint, frame)
        let point: CGPoint
        if let previous = smoothed {
            let speed = hypot(raw.x - previous.x, raw.y - previous.y) / max(frame.viewport.width, 1)
            let alpha = min(1, 0.30 + speed * 9)
            point = CGPoint(x: previous.x + (raw.x - previous.x) * alpha, y: previous.y + (raw.y - previous.y) * alpha)
        } else {
            point = raw
        }
        smoothed = point
        cursor = point

        if isPinching {
            if hand.pinchDistance > Self.releaseDistance {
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
            if hand.pinchDistance < Self.engageDistance {
                engageFrames += 1
                if engageFrames >= 2 {
                    engageFrames = 0
                    isPinching = true
                    palmStart = nil
                    onPinchBegan?(point)
                    return
                }
            } else {
                engageFrames = 0
            }
            onHover?(point)
        }
    }
}
