import MetalKit
import SwiftUI

/// What a flower on screen does over time.
nonisolated protocol PeonyMotion: Equatable, Sendable {
    func bloom(at now: Date, on stage: PeonyStage) -> PaywallArrivalBloom
    /// False once the flower stands still for good. The view then stops drawing.
    func isMoving(at now: Date) -> Bool
}

extension PeonyFlower: PeonyMotion {
    nonisolated func bloom(at _: Date, on stage: PeonyStage) -> PaywallArrivalBloom { bloom(on: stage) }
    nonisolated func isMoving(at _: Date) -> Bool { false }
}

/// The couple's flower, drawn with Metal while it moves. A flower that stands still is drawn once
/// and then costs nothing, so a screen can keep it for hours.
///
/// It takes about 5 MB, and 8 bytes for every pixel the view covers. The colors of all four
/// samples and the depth only exist on the graphics chip while a frame is drawn. The paywall's
/// arrival fills the window and keeps them in memory.
struct PeonyView<Motion: PeonyMotion>: UIViewRepresentable {
    let motion: Motion
    let stage: PeonyStage
    var framesPerSecond = 120
    /// The first frame can be drawn now. A motion that starts earlier loses its beginning.
    var onReady: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(motion: motion, stage: stage, onReady: onReady) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = PaywallArrivalBloomRenderer.colorFormat
        // `PeonyAttachments` takes the place of the view's own.
        view.depthStencilPixelFormat = .invalid
        view.sampleCount = 1
        view.isOpaque = false
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        if let layer = view.layer as? CAMetalLayer {
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer.maximumDrawableCount = 2
        }
        view.preferredFramesPerSecond = framesPerSecond
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = context.coordinator
        context.coordinator.prepare(view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onReady = onReady
        view.preferredFramesPerSecond = framesPerSecond
        guard coordinator.motion != motion || coordinator.stage != stage else { return }
        coordinator.motion = motion
        coordinator.stage = stage
        coordinator.resume(view)
    }

    static func dismantleUIView(_ view: MTKView, coordinator: Coordinator) {
        view.isPaused = true
        view.delegate = nil
        coordinator.preparation?.cancel()
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        var motion: Motion
        var stage: PeonyStage
        var onReady: () -> Void
        private(set) var preparation: Task<Void, Never>?
        private var renderer: PaywallArrivalBloomRenderer?
        private var attachments: PeonyAttachments?
        private var missedDraws = 0

        init(motion: Motion, stage: PeonyStage, onReady: @escaping () -> Void) {
            self.motion = motion
            self.stage = stage
            self.onReady = onReady
        }

        func prepare(_ view: MTKView) {
            guard let device = view.device else { return }
            preparation = Task { [weak self, weak view] in
                let renderer = await PaywallArrivalBloomRenderer.prepared(on: device)
                guard !Task.isCancelled, let self, let view, let renderer else { return }
                self.renderer = renderer
                onReady()
                resume(view)
            }
        }

        /// Runs while the flower moves. A still one is drawn once.
        func resume(_ view: MTKView) {
            guard renderer != nil else { return }
            missedDraws = 0
            setRunning(motion.isMoving(at: .now), view)
            if view.isPaused { view.setNeedsDisplay() }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange _: CGSize) {
            if view.isPaused { view.setNeedsDisplay() }
        }

        func draw(in view: MTKView) {
            let now = Date.now
            if !view.isPaused, !motion.isMoving(at: now) { setRunning(false, view) }
            guard let renderer, stage.size.width > 0, stage.size.height > 0 else { return }
            guard let drawable = view.currentDrawable else { return drawLater(view) }
            missedDraws = 0
            if attachments?.fit(drawable.texture) != true { attachments = PeonyAttachments(for: drawable.texture) }
            guard let attachments else { return }
            renderer.draw(motion.bloom(at: now, on: stage), into: attachments.pass(into: drawable.texture)) {
                $0.present(drawable)
            }
        }

        /// A still flower is drawn only once, so when Metal has nothing to draw into, it tries again.
        private func drawLater(_ view: MTKView) {
            guard view.isPaused, missedDraws < 5 else { return }
            missedDraws += 1
            Task { [weak view] in
                try? await Task.sleep(for: .milliseconds(200))
                if let view, view.isPaused { view.setNeedsDisplay() }
            }
        }

        private func setRunning(_ isRunning: Bool, _ view: MTKView) {
            view.enableSetNeedsDisplay = !isRunning
            view.isPaused = !isRunning
        }
    }
}

private extension PaywallArrivalBloomRenderer {
    @concurrent
    nonisolated static func prepared(on device: MTLDevice) async -> sending PaywallArrivalBloomRenderer? {
        guard let library = device.makeDefaultLibrary() else { return nil }
        return PaywallArrivalBloomRenderer(device: device, library: library)
    }
}

/// The multisampled color and the depth of one frame. Nothing reads them after it.
nonisolated struct PeonyAttachments {
    private let color: MTLTexture
    private let depth: MTLTexture

    init?(for texture: MTLTexture) {
        func attachment(_ format: MTLPixelFormat) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = .type2DMultisample
            descriptor.pixelFormat = format
            descriptor.width = texture.width
            descriptor.height = texture.height
            descriptor.sampleCount = PaywallArrivalBloomRenderer.sampleCount
            descriptor.usage = .renderTarget
            #if targetEnvironment(simulator)
            // The simulator has no memoryless textures.
            descriptor.storageMode = .private
            #else
            descriptor.storageMode = .memoryless
            #endif
            return texture.device.makeTexture(descriptor: descriptor)
        }
        guard let color = attachment(PaywallArrivalBloomRenderer.colorFormat),
              let depth = attachment(PaywallArrivalBloomRenderer.depthFormat)
        else { return nil }
        self.color = color
        self.depth = depth
    }

    func fit(_ texture: MTLTexture) -> Bool { color.width == texture.width && color.height == texture.height }

    func pass(into texture: MTLTexture) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].resolveTexture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        return pass
    }
}

#Preview("Woven, and one side asleep") {
    let stage = PeonyStage(size: CGSize(width: 320, height: 320), center: CGPoint(x: 160, y: 160), unit: 110)
    VStack {
        PeonyView(motion: PeonyFlower(hasStem: true), stage: stage)
            .frame(width: stage.size.width, height: stage.size.height)
        PeonyView(
            motion: PeonyFlower(
                second: PeonyHalf(opening: 0.8, heart: 0, size: 0.7, lavender: 1, dimming: 0.6),
                arrangement: .sides, stance: .init(lean: 20, spin: -8), glow: 0),
            stage: stage
        )
        .frame(width: stage.size.width, height: stage.size.height)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.black)
}
