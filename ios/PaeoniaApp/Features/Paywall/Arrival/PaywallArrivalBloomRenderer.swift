import Metal
import simd

/// Draws `PaywallArrivalBloom` with Metal: a shadow map, then the light, the petals and the pollen,
/// premultiplied over whatever the layer covers.
nonisolated final class PaywallArrivalBloomRenderer {
    static let colorFormat = MTLPixelFormat.bgra8Unorm
    static let depthFormat = MTLPixelFormat.depth32Float
    static let sampleCount = 4
    /// The most petals one flower may have. The arrival's has `PaywallArrivalScore.petalCount`, and
    /// the couple's own (`PeonyFlower`) adds a stem and sepals.
    static let petalCapacity = 64

    private static let shadowSide = 1_024
    private static let framesInFlight = 3

    fileprivate struct Pipelines {
        let shadow, backdrop, petals, motes: MTLRenderPipelineState
    }

    fileprivate struct FrameBuffers {
        let petals, motes: MTLBuffer
    }

    private let queue: MTLCommandQueue
    private let pipelines: Pipelines
    private let drawsInFront: MTLDepthStencilState
    private let ignoresDepth: MTLDepthStencilState
    private let shadowMap: MTLTexture
    private let indices: MTLBuffer
    private let indexCount: Int
    private let markPoints: MTLBuffer
    private let markColors: MTLBuffer
    private let frames: [FrameBuffers]
    private let freeFrames = DispatchSemaphore(value: framesInFlight)
    private var frameIndex = 0

    init?(device: MTLDevice, library: MTLLibrary) {
        let frames = (0..<Self.framesInFlight).compactMap { _ -> FrameBuffers? in
            guard let petals = device.makeBuffer(
                length: Self.petalCapacity * MemoryLayout<PaywallArrivalBloom.Petal>.stride),
                  let motes = device.makeBuffer(
                      length: PaywallArrivalScore.pollenCount * MemoryLayout<PaywallArrivalBloom.Mote>.stride)
            else { return nil }
            return FrameBuffers(petals: petals, motes: motes)
        }
        let grid = Self.gridIndices()
        guard frames.count == Self.framesInFlight,
              let queue = device.makeCommandQueue(),
              let pipelines = try? Self.pipelines(device: device, library: library),
              let drawsInFront = Self.depthState(device, compare: .lessEqual, writes: true),
              let ignoresDepth = Self.depthState(device, compare: .always, writes: false),
              let shadowMap = Self.shadowMap(device),
              let indices = device.makeBuffer(bytes: grid, length: grid.count * MemoryLayout<UInt16>.stride),
              let markPoints = device.makeBuffer(
                  bytes: PaywallArrivalMarkGrid.points,
                  length: PaywallArrivalMarkGrid.points.count * MemoryLayout<SIMD2<Float>>.stride),
              let markColors = device.makeBuffer(
                  bytes: PaywallArrivalMarkGrid.colors,
                  length: PaywallArrivalMarkGrid.colors.count * MemoryLayout<SIMD4<Float>>.stride)
        else { return nil }
        self.queue = queue
        self.pipelines = pipelines
        self.drawsInFront = drawsInFront
        self.ignoresDepth = ignoresDepth
        self.shadowMap = shadowMap
        self.indices = indices
        indexCount = grid.count
        self.markPoints = markPoints
        self.markColors = markColors
        self.frames = frames
    }

    /// `finish` gets the command buffer before it commits, to present it or wait for it.
    func draw(_ bloom: PaywallArrivalBloom, into pass: MTLRenderPassDescriptor, finish: (MTLCommandBuffer) -> Void) {
        guard let commands = queue.makeCommandBuffer() else { return }
        freeFrames.wait()
        commands.addCompletedHandler { [freeFrames] _ in freeFrames.signal() }
        let buffers = frames[frameIndex]
        frameIndex = (frameIndex + 1) % frames.count
        Self.copy(bloom.petals, to: buffers.petals)
        Self.copy(bloom.motes, to: buffers.motes)

        drawShadows(of: bloom, from: buffers, in: commands)
        drawScene(bloom, from: buffers, into: pass, in: commands)
        finish(commands)
        commands.commit()
    }
}

// MARK: - Passes

private nonisolated extension PaywallArrivalBloomRenderer {
    func drawShadows(of bloom: PaywallArrivalBloom, from buffers: FrameBuffers, in commands: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = shadowMap
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        pass.depthAttachment.clearDepth = 1
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if !bloom.petals.isEmpty {
            encoder.setRenderPipelineState(pipelines.shadow)
            encoder.setDepthStencilState(drawsInFront)
            encoder.setVertexBuffer(buffers.petals, offset: 0, index: 0)
            encoder.setVertexBuffer(markPoints, offset: 0, index: 2)
            drawGrids(bloom.petals.count, with: encoder)
        }
        encoder.endEncoding()
    }

    func drawScene(
        _ bloom: PaywallArrivalBloom, from buffers: FrameBuffers, into pass: MTLRenderPassDescriptor,
        in commands: MTLCommandBuffer
    ) {
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var scene = bloom.scene
        let sceneLength = MemoryLayout<PaywallArrivalBloom.Scene>.stride
        encoder.setVertexBytes(&scene, length: sceneLength, index: 1)
        encoder.setFragmentBytes(&scene, length: sceneLength, index: 1)

        if bloom.isLitFromBehind {
            encoder.setDepthStencilState(ignoresDepth)
            encoder.setRenderPipelineState(pipelines.backdrop)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        if !bloom.petals.isEmpty {
            encoder.setRenderPipelineState(pipelines.petals)
            encoder.setDepthStencilState(drawsInFront)
            encoder.setVertexBuffer(buffers.petals, offset: 0, index: 0)
            encoder.setVertexBuffer(markPoints, offset: 0, index: 2)
            encoder.setVertexBuffer(markColors, offset: 0, index: 3)
            encoder.setFragmentTexture(shadowMap, index: 0)
            drawGrids(bloom.petals.count, with: encoder)
        }
        if !bloom.motes.isEmpty {
            encoder.setRenderPipelineState(pipelines.motes)
            encoder.setDepthStencilState(ignoresDepth)
            encoder.setVertexBuffer(buffers.motes, offset: 0, index: 0)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: bloom.motes.count)
        }
        encoder.endEncoding()
    }

    func drawGrids(_ count: Int, with encoder: MTLRenderCommandEncoder) {
        encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: indices, indexBufferOffset: 0,
            instanceCount: count)
    }
}

// MARK: - Setup

private nonisolated extension PaywallArrivalBloomRenderer {
    static func copy<Element>(_ elements: [Element], to buffer: MTLBuffer) {
        elements.withUnsafeBytes { bytes in
            guard let source = bytes.baseAddress else { return }
            buffer.contents().copyMemory(from: source, byteCount: min(bytes.count, buffer.length))
        }
    }

    static func gridIndices() -> [UInt16] {
        let columns = PaywallArrivalMarkGrid.columns
        return (0..<PaywallArrivalMarkGrid.rows - 1).flatMap { row in
            (0..<columns - 1).flatMap { column in
                let corner = row * columns + column
                return [corner, corner + 1, corner + columns, corner + 1, corner + columns + 1, corner + columns]
                    .map(UInt16.init)
            }
        }
    }

    static func shadowMap(_ device: MTLDevice) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: depthFormat, width: shadowSide, height: shadowSide, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }

    static func depthState(_ device: MTLDevice, compare: MTLCompareFunction, writes: Bool) -> MTLDepthStencilState? {
        let descriptor = MTLDepthStencilDescriptor()
        descriptor.depthCompareFunction = compare
        descriptor.isDepthWriteEnabled = writes
        return device.makeDepthStencilState(descriptor: descriptor)
    }

    static func pipelines(device: MTLDevice, library: MTLLibrary) throws -> Pipelines {
        func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.rasterSampleCount = sampleCount
            descriptor.depthAttachmentPixelFormat = depthFormat
            let color = descriptor.colorAttachments[0]
            color?.pixelFormat = colorFormat
            // Colors are premultiplied, so a color with no alpha adds light.
            color?.isBlendingEnabled = true
            color?.sourceRGBBlendFactor = .one
            color?.sourceAlphaBlendFactor = .one
            color?.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        let shadow = MTLRenderPipelineDescriptor()
        shadow.vertexFunction = library.makeFunction(name: "arrivalShadowVertex")
        shadow.depthAttachmentPixelFormat = depthFormat
        return Pipelines(
            shadow: try device.makeRenderPipelineState(descriptor: shadow),
            backdrop: try pipeline("arrivalBackdropVertex", "arrivalBackdropFragment"),
            petals: try pipeline("arrivalPetalVertex", "arrivalPetalFragment"),
            motes: try pipeline("arrivalMoteVertex", "arrivalMoteFragment"))
    }
}
