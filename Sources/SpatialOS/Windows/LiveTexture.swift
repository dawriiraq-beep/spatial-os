import CoreImage
import CoreVideo
import Metal
import RealityKit
import UIKit

struct PixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer
}

enum LiveTextureError: Error {
    case noMetalDevice
    case noCommandQueue
    case placeholderFailed
}

/// Shared Metal objects for main-thread texture work (panels, passthrough, assistant snapshots).
@MainActor
enum MetalContext {
    static let device: MTLDevice? = MTLCreateSystemDefaultDevice()
    static let commandQueue: MTLCommandQueue? = device?.makeCommandQueue()
    static let ciContext: CIContext? = {
        guard let device else { return nil }
        return CIContext(mtlDevice: device, options: [
            .cacheIntermediates: false,
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
            .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any
        ])
    }()
    static let library: MTLLibrary? = device?.makeDefaultLibrary()
}

/// One frame waiting to be drawn into a drawable's texture by the upload worker.
struct TextureUploadJob: @unchecked Sendable {
    let image: CIImage
    let texture: MTLTexture
    let width: Int
    let height: Int
}

/// Background GPU uploader. Scales / flips each frame into its drawable texture entirely off the main thread,
/// so the 120 Hz render + touch loop never waits on a texture upload. `CIContext` and `MTLCommandQueue` are
/// thread-safe; all work is serialized on one queue.
final class TextureUploadWorker: @unchecked Sendable {
    static let shared = TextureUploadWorker()

    private let queue = DispatchQueue(label: "com.spatialos.texture-upload", qos: .userInitiated)
    private let commandQueue: MTLCommandQueue?
    private let context: CIContext?
    private let colorSpace: CGColorSpace

    private init() {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        colorSpace = space
        let device = MTLCreateSystemDefaultDevice()
        commandQueue = device?.makeCommandQueue()
        if let device {
            context = CIContext(mtlDevice: device, options: [
                .cacheIntermediates: false,
                .workingColorSpace: space,
                .outputColorSpace: space
            ])
        } else {
            context = nil
        }
    }

    /// Draws `job` on the worker queue, then calls `completion` on the main actor once the GPU has finished
    /// writing the texture.
    func upload(_ job: TextureUploadJob, completion: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            self.render(job)
            Task { @MainActor in completion() }
        }
    }

    /// Aspect-fits the image into the texture over a near-black background and flips it from CoreImage's
    /// bottom-left origin to the texture's top-left origin.
    private func render(_ job: TextureUploadJob) {
        guard let context, let commandQueue, let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        let image = job.image
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite else { return }

        let target = CGRect(x: 0, y: 0, width: job.width, height: job.height)
        let scale = min(target.width / extent.width, target.height / extent.height)
        var transform = CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        transform = transform.scaledBy(x: scale, y: scale)
        let offsetX = (target.width - extent.width * scale) / 2
        let offsetY = (target.height - extent.height * scale) / 2
        transform = transform.concatenating(CGAffineTransform(translationX: offsetX, y: offsetY))
        let fitted = image.transformed(by: transform)
        let background = CIImage(color: CIColor(red: 0.02, green: 0.02, blue: 0.02, alpha: 1)).cropped(to: target)
        let composed = fitted.composited(over: background)
        let flipped = composed.transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -target.height))

        context.render(flipped, to: job.texture, commandBuffer: commandBuffer, bounds: target, colorSpace: colorSpace)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }
}

/// A RealityKit texture refreshed through a `DrawableQueue` with CVPixelBuffers (PC mirror video) or
/// CGImages (web captures). The main thread only takes a drawable and hands the frame to
/// `TextureUploadWorker`; scaling, the GPU upload and the colour readback happen in the background and the
/// drawable is presented back on the main actor. No texture is re-created per frame.
@MainActor
final class LiveTexture {
    let resource: TextureResource
    let pixelWidth: Int
    let pixelHeight: Int
    private let queue: TextureResource.DrawableQueue
    private(set) var framesPresented = 0
    /// Latest frame for the vision assistant.
    private(set) var lastImage: CIImage?
    /// A frame is still being drawn on the worker; newer frames are dropped until it is presented.
    private(set) var isUploading = false

    init(width: Int, height: Int) throws {
        guard MetalContext.device != nil else { throw LiveTextureError.noMetalDevice }
        guard MetalContext.commandQueue != nil else { throw LiveTextureError.noCommandQueue }
        pixelWidth = max(width, 16)
        pixelHeight = max(height, 16)

        let descriptor = TextureResource.DrawableQueue.Descriptor(
            pixelFormat: .bgra8Unorm,
            width: pixelWidth,
            height: pixelHeight,
            usage: [.renderTarget, .shaderRead, .shaderWrite],
            mipmapsMode: .none)
        queue = try TextureResource.DrawableQueue(descriptor)
        queue.allowsNextDrawableTimeout = true

        guard let placeholder = LiveTexture.makePlaceholder() else { throw LiveTextureError.placeholderFailed }
        resource = try TextureResource(image: placeholder, withName: nil, options: .init(semantic: .raw))
        resource.replace(withDrawables: queue)
    }

    private static func makePlaceholder() -> CGImage? {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(UIColor(white: 0.02, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()
    }

    func present(pixelBuffer: CVPixelBuffer) {
        submit(CIImage(cvPixelBuffer: pixelBuffer))
    }

    func present(cgImage: CGImage) {
        submit(CIImage(cgImage: cgImage))
    }

    /// Queues `image` for upload. Returns false (frame dropped) while the previous frame is still in flight.
    @discardableResult
    func submit(_ image: CIImage) -> Bool {
        guard !isUploading else { return false }
        guard let drawable = try? queue.nextDrawable() else { return false }
        isUploading = true
        framesPresented += 1
        lastImage = image
        let job = TextureUploadJob(image: image, texture: drawable.texture, width: pixelWidth, height: pixelHeight)
        let drawableBox = UncheckedBox(drawable)
        TextureUploadWorker.shared.upload(job) { [weak self] in
            drawableBox.value.present()
            self?.isUploading = false
        }
        return true
    }

    /// JPEG of the most recent frame (max edge 1280 px) for the AI assistant.
    func snapshotJPEG(maxEdge: CGFloat = 1280) -> Data? {
        guard let ci = MetalContext.ciContext, let image = lastImage else { return nil }
        let extent = image.extent
        let scale = min(1, maxEdge / max(extent.width, extent.height))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return ci.jpegRepresentation(of: scaled, colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                     options: [:])
    }
}
