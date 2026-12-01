import SwiftUI

/// Fills the screen around a picture shown whole in a band of it with the same video, darkened and blurred, as
/// Photos and FaceTime fill around a picture of another shape. It is one more view of frames already decoded,
/// kept at an eighth of the size and scaled up under the system's blur, so it costs little.
struct CallVideoBackdrop: View {
    let engine: any CallEngineActions
    let video: CallStageVideo

    private static let shrink: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            CallBackdropVideoView(engine: engine, video: video)
                .frame(width: proxy.size.width / Self.shrink, height: proxy.size.height / Self.shrink)
                .scaleEffect(Self.shrink)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .overlay { Rectangle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark) }
        .overlay { Color.black.opacity(0.3) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct CallBackdropVideoView: UIViewRepresentable {
    let engine: any CallEngineActions
    let video: CallStageVideo

    func makeUIView(context _: Context) -> UIView {
        let view = engine.makeBackdropView(video)
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_: UIView, context _: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView _: UIView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}
