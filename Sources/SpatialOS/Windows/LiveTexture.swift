import CoreImage
import CoreImage.CIFilterBuiltins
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

/// Shared Metal objects for texture uploads.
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

/// A RealityKit texture that can be refreshed every frame with a CVPixelBuffer (video)
/// or CGImage (web snapshots) through a DrawableQueue — no CPU readback, no texture re-creation.
@MainActor
final class LiveTexture {
    let resource: TextureResource
    let pixelWidth: Int
    let pixelHeight: Int
    private let queue: TextureResource.DrawableQueue
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private(set) var framesPresented = 0
    /// Average colour (linear) of the latest frames; drives ambient light spill in IMAX mode.
    private(set) var averageColor = SIMD3<Float>(0.1, 0.1, 0.12)
    /// Latest frame for the vision assistant.
    private(set) var lastImage: CIImage?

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
        present(image: CIImage(cvPixelBuffer: pixelBuffer))
    }

    func present(cgImage: CGImage) {
        present(image: CIImage(cgImage: cgImage))
    }

    /// Aspect-fit the image into the texture, flipping from CoreImage's bottom-left origin to the
    /// texture's top-left origin, and upload it through a drawable.
    func present(image: CIImage) {
        guard let ci = MetalContext.ciContext, let commandQueue = MetalContext.commandQueue else { return }
        guard let drawable = try? queue.nextDrawable() else { return }
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }

        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return }
        let target = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        let scale = min(target.width / extent.width, target.height / extent.height)
        let scaledW = extent.width * scale
        let scaledH = extent.height * scale
        var transform = CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        transform = transform.scaledBy(x: scale, y: scale)
        let offsetX = (target.width - scaledW) / 2
        let offsetY = (target.height - scaledH) / 2
        transform = transform.concatenating(CGAffineTransform(translationX: offsetX, y: offsetY))
        let fitted = image.transformed(by: transform)
        let background = CIImage(color: CIColor(red: 0.02, green: 0.02, blue: 0.02, alpha: 1)).cropped(to: target)
        let composed = fitted.composited(over: background)
        // CoreImage renders bottom-up into Metal textures; flip so row 0 is the top of the picture.
        let flipped = composed.transformed(by: CGAffineTransform(scaleX: 1, y: -1)
            .translatedBy(x: 0, y: -target.height))

        ci.render(flipped, to: drawable.texture, commandBuffer: commandBuffer, bounds: target, colorSpace: colorSpace)
        commandBuffer.commit()
        drawable.present()
        framesPresented += 1
        lastImage = image
        if framesPresented % 15 == 1 { updateAverage(image) }
    }

    private func updateAverage(_ image: CIImage) {
        guard let ci = MetalContext.ciContext else { return }
        let filter = CIFilter.areaAverage()
        filter.inputImage = image
        filter.extent = image.extent
        guard let output = filter.outputImage else { return }
        var pixel = [UInt8](repeating: 0, count: 4)
        ci.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                  format: .RGBA8, colorSpace: colorSpace)
        let linear = { (v: UInt8) -> Float in powf(Float(v) / 255, 2.2) }
        averageColor = SIMD3<Float>(linear(pixel[0]), linear(pixel[1]), linear(pixel[2]))
    }

    /// JPEG of the most recent frame (max edge 1280 px) for the AI assistant.
    func snapshotJPEG(maxEdge: CGFloat = 1280) -> Data? {
        guard let ci = MetalContext.ciContext, let image = lastImage else { return nil }
        let extent = image.extent
        let scale = min(1, maxEdge / max(extent.width, extent.height))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return ci.jpegRepresentation(of: scaled, colorSpace: colorSpace, options: [:])
    }
}
