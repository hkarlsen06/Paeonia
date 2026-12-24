import MetalKit
import SwiftUI

/// The peony, drawn with Metal while the arrival runs. It mounts while setup is still on screen,
/// so the shaders are ready before the first frame. It draws nothing until then, because its
/// textures take about 100 MB.
struct PaywallArrivalBloomView: UIViewRepresentable {
    /// Nil until the arrival starts.
    let clock: PaywallArrivalClock?
    let stage: ArrivalStage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = PaywallArrivalBloomRenderer.colorFormat
        view.depthStencilPixelFormat = PaywallArrivalBloomRenderer.depthFormat
        view.sampleCount = PaywallArrivalBloomRenderer.sampleCount
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        // The view lowers this to what the screen can show.
        view.preferredFramesPerSecond = 120
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = context.coordinator
        context.coordinator.prepare(view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.clock = clock
        context.coordinator.stage = stage
        let isRunning = clock?.isRunning == true
        view.enableSetNeedsDisplay = !isRunning
        view.isPaused = !isRunning
        if !isRunning { view.setNeedsDisplay() }
    }

    static func dismantleUIView(_ view: MTKView, coordinator: Coordinator) {
        view.isPaused = true
        view.delegate = nil
        coordinator.preparation?.cancel()
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        var clock: PaywallArrivalClock?
        var stage: ArrivalStage?
        private(set) var preparation: Task<Void, Never>?
        private var renderer: PaywallArrivalBloomRenderer?

        func prepare(_ view: MTKView) {
            guard let device = view.device else { return }
            preparation = Task { [weak self, weak view] in
                let renderer = await Self.renderer(on: device)
                guard !Task.isCancelled else { return }
                self?.renderer = renderer
                view?.setNeedsDisplay()
            }
        }

        @concurrent
        private static func renderer(on device: MTLDevice) async -> sending PaywallArrivalBloomRenderer? {
            guard let library = device.makeDefaultLibrary() else { return nil }
            return PaywallArrivalBloomRenderer(device: device, library: library)
        }

        func mtkView(_: MTKView, drawableSizeWillChange _: CGSize) {}

        func draw(in view: MTKView) {
            guard let renderer, let clock, let stage, stage.size.width > 0,
                  let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable
            else { return }
            let bloom = PaywallArrivalBloom(at: clock.time(at: .now), on: stage)
            renderer.draw(bloom, into: pass) { $0.present(drawable) }
        }
    }
}
