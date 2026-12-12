@preconcurrency import ARKit
import CoreGraphics
import CoreVideo
import Observation
import UIKit
@preconcurrency import Vision

/// One detected hand, in normalized image space (origin top-left, sensor orientation).
struct HandSnapshot: Sendable {
    /// Midpoint between thumb tip and index tip.
    var pinchPoint: CGPoint
    /// Thumb-tip ↔ index-tip distance divided by the image width.
    var pinchDistance: Float
    /// All four fingers extended and the hand is not pinching.
    var isOpenPalm: Bool
    /// Which side of an open hand faces the camera: the sign of (indexMCP − wrist) × (littleMCP − wrist) in the
    /// image (+1 / −1), 0 when the hand is edge-on, closed or its knuckles are not visible. Which sign is the
    /// palm depends on the hand; a *change* of sign is a palm flip either way.
    var palmSide: Float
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

/// Runs Vision hand-pose detection off the main thread on `DispatchQueue.global(qos: .userInitiated)` — below
/// the main thread's touch / render work, so the 15 Hz pass never delays the 120 Hz touch and gaze path.
/// The tracker keeps at most one pass in flight, so the shared request is never used by two threads at once
/// (hence `@unchecked Sendable`); only `HandFrame` values leave the worker.
final class HandVisionWorker: @unchecked Sendable {
    private let queue = DispatchQueue.global(qos: .userInitiated)
    private let request: VNDetectHumanHandPoseRequest

    init() {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        request = r
    }

    /// Orientation that makes the back camera's landscape sensor buffer (`ARFrame.capturedImage`) upright for
    /// the interface orientation, passed to `VNImageRequestHandler(cvPixelBuffer:orientation:)` so hands are
    /// upright for the pose model: portrait → `.right`, landscape-right (sensor-native) → `.up`.
    static func imageOrientation(for interface: UIInterfaceOrientation) -> CGImagePropertyOrientation {
        switch interface {
        case .landscapeRight: return .up
        case .landscapeLeft: return .down
        case .portraitUpsideDown: return .left
        default: return .right
        }
    }

    /// Vision point (normalized, lower-left origin, in the image as oriented for Vision) → sensor point
    /// (normalized, top-left origin), which is what `ARFrame.displayTransform` expects. With u = the upright
    /// top-left point (ux = vx, uy = 1 − vy):
    ///  .up    upright = sensor                     ⇒ sensor = (vx, 1 − vy)
    ///  .right upright = (1 − sy, sx)   (90° CW)    ⇒ sensor = (1 − vy, 1 − vx)
    ///  .down  upright = (1 − sx, 1 − sy)  (180°)   ⇒ sensor = (1 − vx, vy)
    ///  .left  upright = (sy, 1 − sx)   (90° CCW)   ⇒ sensor = (vy, vx)
    static func sensorPoint(_ p: CGPoint, orientation: CGImagePropertyOrientation) -> CGPoint {
        switch orientation {
        case .right: return CGPoint(x: 1 - p.y, y: 1 - p.x)
        case .down: return CGPoint(x: 1 - p.x, y: p.y)
        case .left: return CGPoint(x: p.y, y: p.x)
        default: return CGPoint(x: p.x, y: 1 - p.y)
        }
    }

    func process(buffer: UncheckedBox<CVPixelBuffer>, orientation: CGImagePropertyOrientation,
                 displayTransform: CGAffineTransform, viewport: CGSize, timestamp: TimeInterval,
                 completion: @escaping @Sendable (HandFrame?) -> Void) {
        queue.async { [self] in
            let request = self.request
            let pixelBuffer = buffer.value
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
            guard (try? handler.perform([request])) != nil, let results = request.results, !results.isEmpty else {
                completion(HandFrame(hands: [], displayTransform: displayTransform, viewport: viewport, timestamp: timestamp))
                return
            }
            let sensorW = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
            let sensorH = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
            func sensor(_ p: CGPoint) -> CGPoint { HandVisionWorker.sensorPoint(p, orientation: orientation) }
            // Distances in real pixels (sensor space), normalized by the long edge as before.
            let longEdge = max(sensorW, sensorH)
            func pixels(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
                let sa = sensor(a), sb = sensor(b)
                return hypot((sa.x - sb.x) * sensorW, (sa.y - sb.y) * sensorH)
            }

            var hands: [HandSnapshot] = []
            for observation in results {
                // Only the two fingertips are required: a hand held close to the camera often has its wrist
                // out of frame, and that must not hide the cursor.
                guard let thumb = try? observation.recognizedPoint(.thumbTip),
                      let index = try? observation.recognizedPoint(.indexTip) else { continue }
                let confidence = min(thumb.confidence, index.confidence)
                guard confidence > 0.3 else { continue }
                let wristPoint = (try? observation.recognizedPoint(.wrist)).flatMap { $0.confidence > 0.3 ? $0 : nil }
                let middleMCP = (try? observation.recognizedPoint(.middleMCP)).flatMap { $0.confidence > 0.3 ? $0 : nil }

                let pinchDistance = Float(pixels(thumb.location, index.location) / longEdge)
                let thumbS = sensor(thumb.location), indexS = sensor(index.location)
                let mid = CGPoint(x: (thumbS.x + indexS.x) / 2, y: (thumbS.y + indexS.y) / 2)

                var open = false
                var side: Float = 0
                if pinchDistance > 0.10, let wrist = wristPoint, let middleMCP,
                   let middle = try? observation.recognizedPoint(.middleTip),
                   let ring = try? observation.recognizedPoint(.ringTip),
                   let little = try? observation.recognizedPoint(.littleTip),
                   min(middle.confidence, ring.confidence, little.confidence) > 0.3 {
                    let palm = max(pixels(wrist.location, middleMCP.location), 1)
                    let tips = [index.location, middle.location, ring.location, little.location]
                    open = tips.allSatisfy { pixels($0, wrist.location) > palm * 1.55 }
                    if open,
                       let indexMCP = try? observation.recognizedPoint(.indexMCP),
                       let littleMCP = try? observation.recognizedPoint(.littleMCP),
                       min(indexMCP.confidence, littleMCP.confidence) > 0.3 {
                        // Knuckle triangle area in real pixels: its sign is the side facing the camera; a thin
                        // triangle (hand edge-on, mid-flip) reports 0.
                        let w = CGPoint(x: wrist.location.x * sensorW, y: wrist.location.y * sensorH)
                        let a = CGPoint(x: indexMCP.location.x * sensorW - w.x, y: indexMCP.location.y * sensorH - w.y)
                        let b = CGPoint(x: littleMCP.location.x * sensorW - w.x, y: littleMCP.location.y * sensorH - w.y)
                        let cross = a.x * b.y - a.y * b.x
                        if abs(cross) > palm * palm * 0.12 { side = cross > 0 ? 1 : -1 }
                    }
                }
                hands.append(HandSnapshot(pinchPoint: mid, pinchDistance: pinchDistance, isOpenPalm: open, palmSide: side,
                                          wrist: wristPoint.map { sensor($0.location) } ?? mid, confidence: confidence))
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

/// Air gestures from the back camera (Vision hand pose at 15 Hz, fed straight from
/// `ARSessionDelegate.session(_:didUpdate:)`, off the main thread):
///  • Air tap — quick pinch (thumb–index < 0.045)  → click buttons / links at the cursor
///  • Pinch + move                                 → drag a window by its bar, or scroll a page
///  • Pinch held still 0.45 s on a page            → grab and move the window (see `AppModel`)
///  • Palm flip (open hand turned over, < 1.2 s)    → toggle the quick control capsule (visionOS)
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
    /// An open hand turned over in front of the camera (palm ↔ back of the hand).
    @ObservationIgnored var onPalmFlip: (@MainActor () -> Void)?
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
    /// Palm-flip state: the side seen on the last stable frames, when it was last seen, and the candidate side
    /// that must hold for `flipStableFrames` frames before it counts.
    @ObservationIgnored private var stableSide: Float = 0
    @ObservationIgnored private var stableSideTime: TimeInterval = 0
    @ObservationIgnored private var pendingSide: Float = 0
    @ObservationIgnored private var pendingSideFrames = 0
    @ObservationIgnored private var flipCooldownUntil: TimeInterval = 0
    @ObservationIgnored private var lastSeparation: CGFloat = 0

    /// Pinch engages below this and releases above `releaseDistance` (hysteresis).
    static let engageDistance: Float = 0.045
    static let releaseDistance: Float = 0.07
    /// A flip must finish within this time, each side seen for this many consecutive frames (15 Hz).
    static let flipWindow: TimeInterval = 1.2
    static let flipStableFrames = 2
    /// Screen points the pinching hand may wander before a tap becomes a drag.
    static let pinchDeadZone: CGFloat = 16
    /// 15 Hz Vision pass on the back camera (60 fps): every fourth frame.
    private let interval: TimeInterval = 1.0 / 15.0

    /// - Parameter orientation: the interface orientation of the view showing the camera, used both for the
    ///   image orientation Vision sees and for `displayTransform` (sensor → screen).
    func submit(frame: ARFrame, viewportSize: CGSize, orientation: UIInterfaceOrientation) {
        guard isEnabled, !inFlight, viewportSize.width > 0, viewportSize.height > 0 else { return }
        let now = frame.timestamp
        // Small tolerance so a 60 fps camera reliably yields every fourth frame (15 Hz).
        guard now - lastSubmit >= interval * 0.9 else { return }
        lastSubmit = now
        inFlight = true
        let interface: UIInterfaceOrientation = orientation == .unknown ? .portrait : orientation
        let transform = frame.displayTransform(for: interface, viewportSize: viewportSize)
        let box = UncheckedBox(frame.capturedImage)
        worker.process(buffer: box, orientation: HandVisionWorker.imageOrientation(for: interface),
                       displayTransform: transform, viewport: viewportSize, timestamp: now) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.inFlight = false
                self.handle(result)
            }
        }
    }

    /// VR headset path (ARKit paused): a raw back-camera buffer from `HandCameraFeed`, sensor-native orientation.
    /// There is no camera image on screen to map onto, so points are reported in `viewport` units of the
    /// sensor image itself (identity display transform: x right, y down, top-left origin); `AppModel` turns
    /// them into rays with the camera's field of view.
    func submit(pixelBuffer: UncheckedBox<CVPixelBuffer>, timestamp: TimeInterval, orientation: UIInterfaceOrientation,
                viewport: CGSize) {
        guard isEnabled, !inFlight, viewport.width > 0, viewport.height > 0 else { return }
        guard timestamp - lastSubmit >= interval * 0.9 else { return }
        lastSubmit = timestamp
        inFlight = true
        let interface: UIInterfaceOrientation = orientation == .unknown ? .landscapeRight : orientation
        worker.process(buffer: pixelBuffer, orientation: HandVisionWorker.imageOrientation(for: interface),
                       displayTransform: .identity, viewport: viewport, timestamp: timestamp) { [weak self] result in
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
        stableSide = 0
        pendingSide = 0
        pendingSideFrames = 0
        flipCooldownUntil = 0
        lastSeparation = 0
        // The next frame may come from the other camera source (ARKit ↔ VR feed) with its own clock.
        lastSubmit = 0
        lostFrames = 0
        onHover?(nil)
    }

    private func screenPoint(_ p: CGPoint, _ frame: HandFrame) -> CGPoint {
        let n = p.applying(frame.displayTransform)
        return CGPoint(x: n.x * frame.viewport.width, y: n.y * frame.viewport.height)
    }

    /// Fires `onPalmFlip` when one open hand shows one side for ≥ 2 frames and then the other side for ≥ 2 frames
    /// within `flipWindow` — the visionOS "turn your hand over" gesture. Edge-on frames in between are ignored.
    private func detectPalmFlip(_ frame: HandFrame) {
        let t = frame.timestamp
        if stableSide != 0, t - stableSideTime > Self.flipWindow { stableSide = 0 }
        guard frame.hands.count == 1, let hand = frame.hands.first, hand.isOpenPalm, hand.palmSide != 0 else { return }
        if hand.palmSide == pendingSide {
            pendingSideFrames += 1
        } else {
            pendingSide = hand.palmSide
            pendingSideFrames = 1
        }
        guard pendingSideFrames >= Self.flipStableFrames else { return }
        if stableSide != 0, pendingSide != stableSide, t - stableSideTime <= Self.flipWindow, t >= flipCooldownUntil {
            flipCooldownUntil = t + 1.5
            onPalmFlip?()
        }
        stableSide = pendingSide
        stableSideTime = t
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

        // ---- palm flip → quick control capsule -----------------------------------------
        if !isPinching { detectPalmFlip(frame) }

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
                    pendingSideFrames = 0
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
