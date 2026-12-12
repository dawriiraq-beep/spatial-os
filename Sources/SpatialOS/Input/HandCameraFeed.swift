@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// Back-camera frames for air-hand tracking (and QR scanning) **while ARKit is paused** — inside the VR headset,
/// where the head pose comes from `MotionHeadTracker` (CLAUDE.md rule 6) and ARKit must stay off.
///
/// A deliberately small `AVCaptureSession`: back wide camera, 640×480, exactly 15 fps, late frames discarded,
/// buffers left in the sensor-native orientation (landscape-right upright → Vision orientation `.up`, rule 7).
/// It never runs at the same time as ARKit: `AppModel` starts it only after ARKit is paused and restarts ARKit
/// only after `stop`'s completion (the camera is released by then), so the two never race for the camera.
///
/// Threading: configuration / start / stop run on `sessionQueue`; frames arrive on `outputQueue`. The frame
/// handler and the field of view are shared between the two and guarded by `lock` (hence `@unchecked Sendable`).
final class HandCameraFeed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Frame: Sendable {
        let buffer: UncheckedBox<CVPixelBuffer>
        /// Presentation time in seconds (host clock, same time base as `ARFrame.timestamp`).
        let timestamp: TimeInterval
        /// Horizontal field of view of the image's long side, degrees.
        let horizontalFOV: Float
        /// Buffer size in pixels (640×480 unless the VGA preset was refused).
        let width: Int
        let height: Int
    }

    static let framesPerSecond: Int32 = 15

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.spatialos.handfeed.session", qos: .userInitiated)
    private let outputQueue = DispatchQueue(label: "com.spatialos.handfeed.frames", qos: .userInitiated)
    private let lock = NSLock()
    private var handler: (@Sendable (Frame) -> Void)?
    private var fieldOfView: Float = 68
    /// Incremented by every start / stop; a delayed start that is no longer current does nothing.
    private var generation = 0
    /// Session-queue confined.
    private var configured = false

    /// Starts streaming after `delay` seconds (gives ARKit time to release the camera after `pause()`).
    /// Retries a few times if the camera is still busy.
    func start(after delay: TimeInterval, onFrame: @escaping @Sendable (Frame) -> Void) {
        lock.lock()
        handler = onFrame
        generation += 1
        let token = generation
        lock.unlock()
        sessionQueue.asyncAfter(deadline: .now() + delay) { [self] in
            self.run(token: token, attempt: 0)
        }
    }

    /// Stops streaming; `completion` runs on the main actor once the camera has been released.
    func stop(completion: @escaping @MainActor @Sendable () -> Void) {
        lock.lock()
        handler = nil
        generation += 1
        lock.unlock()
        sessionQueue.async { [self] in
            if self.session.isRunning { self.session.stopRunning() }
            Task { @MainActor in completion() }
        }
    }

    // MARK: Session queue

    private func isCurrent(_ token: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return token == generation && handler != nil
    }

    private func run(token: Int, attempt: Int) {
        guard isCurrent(token) else { return }
        if !configured { configured = configure() }
        guard configured else { return }
        if !session.isRunning { session.startRunning() }
        if !session.isRunning, attempt < 4 {
            sessionQueue.asyncAfter(deadline: .now() + 0.6) { [self] in self.run(token: token, attempt: attempt + 1) }
        }
    }

    private func configure() -> Bool {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return false
        }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.setSampleBufferDelegate(self, queue: outputQueue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return false
        }
        session.addOutput(output)
        session.commitConfiguration()
        // Exactly 15 fps (when the active format allows it): enough for hands, cool and battery friendly. Set
        // after the commit, which applies the preset's format and would reset the frame duration.
        let fps = Double(Self.framesPerSecond)
        if (try? device.lockForConfiguration()) != nil {
            let supported = device.activeFormat.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= fps && fps <= $0.maxFrameRate
            }
            if supported {
                let duration = CMTime(value: 1, timescale: Self.framesPerSecond)
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
            }
            device.unlockForConfiguration()
        }
        let fov = device.activeFormat.videoFieldOfView
        lock.lock()
        if fov > 10, fov < 150 { fieldOfView = fov }
        lock.unlock()
        return true
    }

    // MARK: AVCaptureVideoDataOutputSampleBufferDelegate (output queue)

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.lock()
        let handler = self.handler
        let fov = fieldOfView
        lock.unlock()
        guard let handler else { return }
        let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        handler(Frame(buffer: UncheckedBox(buffer), timestamp: time.isFinite ? time : 0, horizontalFOV: fov,
                      width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)))
    }
}
