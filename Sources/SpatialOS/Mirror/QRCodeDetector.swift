import CoreVideo
import Foundation
import ImageIO
@preconcurrency import Vision

/// Finds the SpatialOS pairing QR code in live camera frames with `VNDetectBarcodesRequest` — in ARKit's frames
/// (the room stays on screen; no second capture session, no camera hand-off) or, inside the VR headset, in the
/// hand-camera frames. Detection runs on its own serial queue; the caller keeps at most one frame in flight, so
/// the shared request is never used by two threads at once (hence `@unchecked Sendable`).
final class QRCodeDetector: @unchecked Sendable {
    /// Payload prefix printed by the PC host (`spatialos-host`).
    static let payloadPrefix = "spatialos://"

    private let queue = DispatchQueue(label: "com.spatialos.qr", qos: .userInitiated)
    private let request: VNDetectBarcodesRequest

    init() {
        let r = VNDetectBarcodesRequest()
        r.symbologies = [.qr]
        request = r
    }

    /// Calls `completion` (on the detector queue) with the first SpatialOS payload in the frame, or nil.
    func detect(_ buffer: UncheckedBox<CVPixelBuffer>, orientation: CGImagePropertyOrientation,
                completion: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            let handler = VNImageRequestHandler(cvPixelBuffer: buffer.value, orientation: orientation, options: [:])
            guard (try? handler.perform([self.request])) != nil else {
                completion(nil)
                return
            }
            let payload = self.request.results?
                .compactMap { $0.payloadStringValue }
                .first { $0.hasPrefix(Self.payloadPrefix) }
            completion(payload)
        }
    }
}
