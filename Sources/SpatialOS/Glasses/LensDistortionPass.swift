import ARKit
import Metal
import RealityKit

/// Barrel pre-distortion (Metal compute) applied to each eye as an ARView post-process so the image
/// looks undistorted through the pincushion lenses of a phone-in-headset viewer.
final class LensDistortionPass: @unchecked Sendable {
    private let lock = NSLock()
    private var strengthValue: Float
    private let pipeline: MTLComputePipelineState

    @MainActor
    init?(strength: Float) {
        guard let device = MetalContext.device,
              let function = MetalContext.library?.makeFunction(name: "lensDistort"),
              let pipeline = try? device.makeComputePipelineState(function: function) else { return nil }
        self.pipeline = pipeline
        self.strengthValue = strength
    }

    var strength: Float {
        get { lock.lock(); defer { lock.unlock() }; return strengthValue }
        set { lock.lock(); strengthValue = newValue; lock.unlock() }
    }

    /// Called on RealityKit's render thread.
    func encode(_ context: ARView.PostProcessContext) {
        encode(commandBuffer: context.commandBuffer, source: context.sourceColorTexture, target: context.targetColorTexture)
    }

    func encode(commandBuffer: MTLCommandBuffer, source: MTLTexture, target: MTLTexture) {
        var k = strength
        if abs(k) < 0.001 {
            if source.width == target.width, source.height == target.height,
               let blit = commandBuffer.makeBlitCommandEncoder() {
                blit.copy(from: source, to: target)
                blit.endEncoding()
            }
            return
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(target, index: 1)
        encoder.setBytes(&k, length: MemoryLayout<Float>.size, index: 0)
        let width = pipeline.threadExecutionWidth
        let height = max(pipeline.maxTotalThreadsPerThreadgroup / width, 1)
        encoder.dispatchThreads(MTLSize(width: target.width, height: target.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
    }
}
