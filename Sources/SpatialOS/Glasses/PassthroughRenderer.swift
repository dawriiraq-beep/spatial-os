@preconcurrency import ARKit
import CoreImage
import ImageIO
import CoreImage.CIFilterBuiltins
import Metal
import UIKit

/// Turns ARKit camera frames into the two passthrough layers of the VR renderer:
///  • `base`   — the whole camera picture (shown under the virtual world, faded by immersion);
///  • `person` — the camera picture masked by ARKit person / hand segmentation (shown above the
///    virtual world so your real hands and body stay visible inside the 360° environment).
/// Both go through the same lens pre-distortion as the rendered windows.
@MainActor
final class PassthroughRenderer {
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private var textures: (MTLTexture, MTLTexture)?
    private var textureSize = CGSize.zero
    private var lastPerson: CFTimeInterval = 0
    private(set) var lastPersonImage: CGImage?

    struct Output {
        var base: CGImage?
        var person: CGImage?
    }

    func render(frame: ARFrame, eyeViewport: CGSize, lens: LensDistortionPass?, includePerson: Bool) -> Output {
        guard eyeViewport.width > 8, eyeViewport.height > 8 else { return Output() }
        let camera = CIImage(cvPixelBuffer: frame.capturedImage)       // landscape-right = interface orientation
        let base = process(camera, eyeViewport: eyeViewport, lens: lens)

        var person: CGImage?
        if includePerson, let segmentation = frame.segmentationBuffer {
            if frame.timestamp - lastPerson >= 1.0 / 30.0 {
                lastPerson = frame.timestamp
                let extent = camera.extent
                var mask = CIImage(cvPixelBuffer: segmentation)
                mask = mask.transformed(by: CGAffineTransform(scaleX: extent.width / mask.extent.width,
                                                              y: extent.height / mask.extent.height))
                let filter = CIFilter.blendWithMask()
                filter.inputImage = camera
                filter.backgroundImage = CIImage(color: .clear).cropped(to: extent)
                filter.maskImage = mask
                if let masked = filter.outputImage {
                    lastPersonImage = process(masked, eyeViewport: eyeViewport, lens: lens)
                }
            }
            person = lastPersonImage
        } else {
            lastPersonImage = nil
        }
        return Output(base: base, person: person)
    }

    private func ensureTextures(width: Int, height: Int) -> (MTLTexture, MTLTexture)? {
        if let t = textures, Int(textureSize.width) == width, Int(textureSize.height) == height { return t }
        guard let device = MetalContext.device else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .shared
        guard let a = device.makeTexture(descriptor: d), let b = device.makeTexture(descriptor: d) else { return nil }
        textures = (a, b)
        textureSize = CGSize(width: width, height: height)
        return (a, b)
    }

    /// Aspect-fill crop to the eye viewport, lens pre-distortion, back to a CGImage.
    private func process(_ image: CIImage, eyeViewport: CGSize, lens: LensDistortionPass?) -> CGImage? {
        guard let ci = MetalContext.ciContext, let queue = MetalContext.commandQueue else { return nil }
        let outW = Int(min(eyeViewport.width * 2, 960))
        let outH = max(Int(CGFloat(outW) * eyeViewport.height / eyeViewport.width), 8)
        guard let (a, b) = ensureTextures(width: outW, height: outH) else { return nil }

        let extent = image.extent
        let scale = max(CGFloat(outW) / extent.width, CGFloat(outH) / extent.height)
        let scaledW = extent.width * scale, scaledH = extent.height * scale
        var t = CGAffineTransform(translationX: -extent.minX, y: -extent.minY).scaledBy(x: scale, y: scale)
        t = t.concatenating(CGAffineTransform(translationX: (CGFloat(outW) - scaledW) / 2,
                                              y: (CGFloat(outH) - scaledH) / 2))
        let bounds = CGRect(x: 0, y: 0, width: outW, height: outH)
        let fitted = image.transformed(by: t)
            .transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -CGFloat(outH)))

        guard let commandBuffer = queue.makeCommandBuffer() else { return nil }
        ci.render(fitted, to: a, commandBuffer: commandBuffer, bounds: bounds, colorSpace: colorSpace)
        let resultTexture: MTLTexture
        if let lens, abs(lens.strength) >= 0.001 {
            lens.encode(commandBuffer: commandBuffer, source: a, target: b)
            resultTexture = b
        } else {
            resultTexture = a
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        guard let out = CIImage(mtlTexture: resultTexture, options: [.colorSpace: colorSpace]) else { return nil }
        return ci.createCGImage(out.oriented(.downMirrored), from: bounds, format: .BGRA8, colorSpace: colorSpace)
    }
}
