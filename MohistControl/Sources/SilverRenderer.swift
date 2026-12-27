import MetalKit

// A single mesh lives for the lifetime of the cover. Both the icon compiler and
// the view render the same silver using the same shaders.
final class SilverRenderer {
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let depthState: MTLDepthStencilState
    let samples: Int

    init(device: MTLDevice, shader: String, samples: Int) throws {
        self.samples = samples
        let library = try device.makeLibrary(source: shader, options: nil)
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = library.makeFunction(name: "strandVertex")
        pipeline.fragmentFunction = library.makeFunction(name: "strandFragment")
        pipeline.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline.depthAttachmentPixelFormat = .depth32Float
        pipeline.rasterSampleCount = samples
        self.pipeline = try device.makeRenderPipelineState(descriptor: pipeline)
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .less
        depth.isDepthWriteEnabled = true
        guard let state = device.makeDepthStencilState(descriptor: depth),
              let queue = device.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        self.depthState = state
        self.queue = queue
    }

    func encode(_ points: [SilverPoint], pass: MTLRenderPassDescriptor, buffer: MTLBuffer) -> MTLCommandBuffer? {
        let size = points.count * MemoryLayout<SilverPoint>.stride
        guard size <= buffer.length, let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        points.withUnsafeBytes { raw in buffer.contents().copyMemory(from: raw.baseAddress!, byteCount: size) }
        var intervals = UInt32(Relic.intervals)
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setVertexBytes(&intervals, length: MemoryLayout<UInt32>.size, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                               instanceCount: points.count / (Relic.intervals + 1) * Relic.intervals)
        encoder.endEncoding()
        return command
    }
}
