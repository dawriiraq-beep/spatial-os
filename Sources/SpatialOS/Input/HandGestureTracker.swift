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

/// Runs Vision hand-pose detection on a private serial queue (its own thread, never the main thread).
/// Confined to that queue, hence `@unchecked Sendable`; only `HandFrame` values leave it.
final class HandVisionWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.spatialos.hands.vision", qos: .userInitiated)
    private let request: VNDetectHumanHandPoseRequest

    init() {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        request = r
    }

    /// - Parameter uprightPortrait: the phone is held in portrait. The landscape camera buffer is then handed
    ///   to Vision as `.right` (EXIF 6: sensor row 0 = visual right, column 0 = visual top) so hands are
    ///   upright for the pose model, and every result point is mapped back to sensor coordinates before
    ///   `ARFrame.displayTransform` (which expects sensor-space, top-left-origin normalized points).
    func process(buffer: UncheckedBox<CVPixelBuffer>, uprightPortrait: Bool, displayTransform: CGAffineTransform,
                 viewport: CGSize, timestamp: TimeInterval, completion: @escaping @Sendable (HandFrame?) -> Void) {
        queue.async { [self] in
            let request = self.request
            let pixelBuffer = buffer.value
            let orientation: CGImagePropertyOrientation = uprightPortrait ? .right : .up
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
            guard (try? handler.perform([request])) != nil, let results = request.results, !results.isEmpty else {
                completion(HandFrame(hands: [], displayTransform: displayTransform, viewport: viewport, timestamp: timestamp))
                return
            }
            let sensorW = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
            let sensorH = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
            // Vision point (lower-left origin, in the oriented image) → sensor point (top-left origin).
            //  .up:    sensor = (vx, 1 − vy)
            //  .right: upright (top-left) = (1 − sy, sx)  ⇒  sensor = (1 − vy, 1 − vx)
            func sensor(_ p: CGPoint) -> CGPoint {
                uprightPortrait ? CGPoint(x: 1 - p.y, y: 1 - p.x) : CGPoint(x: p.x, y: 1 - p.y)
            }
            // Distances in real pixels (sensor space), normalized by the long edge as before.
            let longEdge = max(sensorW, sensorH)
            func pixels(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
                let sa = sensor(a), sb = sensor(b)
                return hypot((sa.x - sb.x) * sensorW, (sa.y - sb.y) * sensorH)
            }

            var hands: [HandSnapshot] = []
            for observation in results {
                guard let thumb = try? observation.recognizedPoint(.thumbTip),
                      let index = try? observation.recognizedPoint(.indexTip),
                      let wrist = try? observation.recognizedPoint(.wrist),
                      let middleMCP = try? observation.recognizedPoint(.middleMCP) else { continue }
                let confidence = min(thumb.confidence, index.confidence, wrist.confidence, middleMCP.confidence)
                guard confidence > 0.3 else { continue }

                let palm = max(pixels(wrist.location, middleMCP.location), 1)
                let pinchDistance = Float(pixels(thumb.location, index.location) / longEdge)

                var open = false
                if pinchDistance > 0.10,
                   let middle = try? observation.recognizedPoint(.middleTip),
                   let ring = try? observation.recognizedPoint(.ringTip),
                   let little = try? observation.recognizedPoint(.littleTip),
                   min(middle.confidence, ring.confidence, little.confidence) > 0.3 {
                    let tips = [index.location, middle.location, ring.location, little.location]
                    open = tips.allSatisfy { pixels($0, wrist.location) > palm * 1.55 }
                }
                let thumbS = sensor(thumb.location), indexS = sensor(index.location)
                let mid = CGPoint(x: (thumbS.x + indexS.x) / 2, y: (thumbS.y + indexS.y) / 2)
                hands.append(HandSnapshot(pinchPoint: mid, pinchDistance: pinchDistance, isOpenPalm: open,
                                          wrist: sensor(wrist.location), confidence: confidence))
            }
            hands.sort { $0.wrist.x < $1.wrist.x }      // stable left/right identity
            completion(HandFrame(hands: hands, displayTransform: displayTransform, viewport: viewport, timestamp: timestamp))
        }
    }
}

/// One-Euro filter (Casiez et al.): heavy smoothing while the hand is still (no jitter on the cursor), almost
/// none while it moves fast (no lag on a drag).
struct OneEuroFilter2D {
    var minCutoff: Double = 1.4
    var beta: Double = 0.012
    var derivativeCutoff: Double = 1.0
    private var value: CGPoint?
    private var derivative = CGPoint.zero
    private var lastTime: TimeInterval = 0

    init(minCutoff: Double = 1.4, beta: Double = 0.012, derivativeCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.derivativeCutoff = derivativeCutoff
    }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1 / (2 * Double.pi * cutoff)
        return 1 / (1 + tau / dt)
    }

    mutating func reset() {
        value = nil
        derivative = .zero
        lastTime = 0
    }

    mutating func filter(_ x: CGPoint, time: TimeInterval) -> CGPoint {
        guard let previous = value else {
            value = x
            lastTime = time
            return x
        }
        let dt: Double = max(time - lastTime, 1.0 / 240.0)
        lastTime = time
        let cdt = CGFloat(dt)
        let rawDerivative = CGPoint(x: (x.x - previous.x) / cdt, y: (x.y - previous.y) / cdt)
        let ad = CGFloat(Self.alpha(cutoff: derivativeCutoff, dt: dt))
        derivative = CGPoint(x: derivative.x + (rawDerivative.x - derivative.x) * ad,
                             y: derivative.y + (rawDerivative.y - derivative.y) * ad)
        let speed = Double(hypot(derivative.x, derivative.y))
        let a = CGFloat(Self.alpha(cutoff: minCutoff + beta * speed, dt: dt))
        let next = CGPoint(x: previous.x + (x.x - previous.x) * a, y: previous.y + (x.y - previous.y) * a)
        value = next
        return next
    }
}

/// Air gestures from the back camera (Vision hand pose at 30 Hz on its own queue):
///  • Air tap — quick pinch (thumb–index < 0.045)  → click buttons / links at the cursor
///  • Pinch + move                                 → drag a window by its bar, or scroll a page
///  • Pinch held still 0.45 s on a page            → grab and move the window (see `AppModel`)
///  • Open palm held 0.8 s                         → toggle the quick control center
///  • Two-hand pinch, move hands apart / near      → scale the window
/// While pinching, the cursor holds still inside a small dead zone so a tap never turns into a scroll.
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
    /// Uptime when the current pinch engaged.
    @ObservationIgnored private(set) var pinchStartTime: TimeInterval = 0
    /// The pinching hand left the dead zone (a drag, not a tap / hold).
    @ObservationIgnored private(set) var pinchDragEngaged = false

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
    @ObservationIgnored private var filter = OneEuroFilter2D()
    @ObservationIgnored private var pinchAnchor: CGPoint?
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
    /// Screen points the pinching hand may wander before a tap becomes a drag.
    static let pinchDeadZone: CGFloat = 16
    /// 30 Hz Vision pass on the back camera (60 fps), every other frame.
    private let interval: TimeInterval = 1.0 / 30.0

    func submit(frame: ARFrame, viewportSize: CGSize) {
        guard isEnabled, !inFlight, viewportSize.width > 0 else { return }
        let now = frame.timestamp
        // Small tolerance so a 60 fps camera reliably yields every second frame (30 Hz).
        guard now - lastSubmit >= interval * 0.9 else { return }
        lastSubmit = now
        inFlight = true
        let transform = frame.displayTransform(for: .portrait, viewportSize: viewportSize)
        let box = UncheckedBox(frame.capturedImage)
        worker.process(buffer: box, uprightPortrait: true, displayTransform: transform, viewport: viewportSize,
                       timestamp: now) { [weak self] result in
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
        filter.reset()
        pinchAnchor = nil
        pinchDragEngaged = false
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
        let filtered = filter.filter(raw, time: frame.timestamp)
        smoothed = filtered
        // While pinching, hold the cursor on the pinch point until the hand clearly moves (the fingertips
        // closing shifts their midpoint a little — that must not scroll the page or miss the button).
        var point = filtered
        if isPinching, let anchor = pinchAnchor, !pinchDragEngaged {
            if hypot(filtered.x - anchor.x, filtered.y - anchor.y) > Self.pinchDeadZone {
                pinchDragEngaged = true
            } else {
                point = anchor
            }
        }
        cursor = point

        if isPinching {
            if hand.pinchDistance > Self.releaseDistance {
                releaseFrames += 1
                if releaseFrames >= 2 {
                    isPinching = false
                    releaseFrames = 0
                    let end = pinchDragEngaged ? point : (pinchAnchor ?? point)
                    pinchAnchor = nil
                    pinchDragEngaged = false
                    onPinchEnded?(end)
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
                    pinchAnchor = point
                    pinchDragEngaged = false
                    pinchStartTime = ProcessInfo.processInfo.systemUptime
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
