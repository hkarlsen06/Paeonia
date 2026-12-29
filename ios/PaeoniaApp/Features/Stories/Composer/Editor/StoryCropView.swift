import SwiftUI

/// Cropping a new story: the whole photo or video fitted, the kept part framed with corner
/// handles, and the rest darkened. Any shape works, down to a fifth of each side. The words and
/// the drawing show faintly where they sit now, so the person sees what a crop cuts off.
struct StoryCropView<Media: View>: View {
    let editor: StoryEditorModel
    @ViewBuilder let media: () -> Media

    /// The crop when the current drag began.
    @GestureState private var dragStart: CGRect?
    @Environment(\.displayScale) private var displayScale

    private static var handleSize: CGFloat { 44 }
    private static var margin: CGFloat { PaeoniaSpacing.space24 }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            GeometryReader { proxy in
                let area = CGRect(origin: .zero, size: proxy.size).insetBy(dx: Self.margin, dy: Self.margin)
                let source = StoryEditorLayout.fitted(editor.sourceSize, in: area)
                canvas(source: source, in: proxy.size)
            }
            HStack {
                Button { editor.resetCrop() } label: { Text(.storiesEditorCropReset) }
                    .accessibilityIdentifier("story.editor.cropReset")
                Spacer()
                Button { editor.finishCropping() } label: { Text(.commonDone) }
                    .accessibilityIdentifier("story.editor.cropDone")
            }
            .buttonStyle(.glass)
            .font(PaeoniaTypography.button)
            // Larger words would break in the middle.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .lineLimit(1)
            .padding(.horizontal, PaeoniaSpacing.space16)
            .padding(.bottom, PaeoniaSpacing.space8)
        }
    }

    private func canvas(source: CGRect, in size: CGSize) -> some View {
        let crop = Self.rect(editor.draftCrop, in: source)
        return ZStack(alignment: .topLeading) {
            media()
                .frame(width: source.width, height: source.height)
                .offset(x: source.minX, y: source.minY)
                .accessibilityHidden(true)
            currentEdits(source: source)
            Path { path in
                path.addRect(source)
                path.addRect(crop)
            }
            .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
            frame(crop, source: source)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// The kept part's border, which moves it, and its corners, which size it.
    @ViewBuilder
    private func frame(_ crop: CGRect, source: CGRect) -> some View {
        Rectangle()
            .strokeBorder(.white, lineWidth: 1.5)
            .frame(width: crop.width, height: crop.height)
            .contentShape(Rectangle())
            .offset(x: crop.minX, y: crop.minY)
            .gesture(drag(.whole, source: source))
            .accessibilityElement()
            .accessibilityLabel(Text(.storiesEditorCropArea))
            .accessibilityAction(named: Text(.storiesEditorCropMore)) { editor.scaleDraftCrop(by: 0.8) }
            .accessibilityAction(named: Text(.storiesEditorCropLess)) { editor.scaleDraftCrop(by: 1.25) }
        ForEach(StoryCropHandle.corners, id: \.self) { handle in
            StoryCropCorner(handle: handle)
                .frame(width: Self.handleSize, height: Self.handleSize)
                .contentShape(Rectangle())
                .offset(
                    x: handle.point(in: crop).x - Self.handleSize / 2,
                    y: handle.point(in: crop).y - Self.handleSize / 2
                )
                .gesture(drag(handle, source: source))
                .accessibilityHidden(true)
        }
    }

    /// Where the words and the drawing sit before this crop, scaled down with the picture.
    @ViewBuilder
    private func currentEdits(source: CGRect) -> some View {
        let edits = editor.edits
        if edits.hasOverlay, edits.frameSize.width > 0 {
            let frame = Self.rect(edits.crop ?? StoryEditorLayout.whole, in: source)
            StoryEditsOverlay(edits: edits, drawingImage: editor.drawingImage(scale: displayScale)) { item in
                StoryTextLabel(item: item, frameWidth: edits.frameSize.width)
            }
            .scaleEffect(frame.width / edits.frameSize.width, anchor: .topLeading)
            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
            .offset(x: frame.minX, y: frame.minY)
            .opacity(0.6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func drag(_ handle: StoryCropHandle, source: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($dragStart) { value, held, _ in
                let start = held ?? editor.draftCrop
                held = start
                let delta = CGSize(
                    width: value.translation.width / source.width, height: value.translation.height / source.height
                )
                editor.setDraftCrop(handle.drag(start, by: delta))
            }
    }

    private static func rect(_ share: CGRect, in source: CGRect) -> CGRect {
        CGRect(
            x: source.minX + share.minX * source.width, y: source.minY + share.minY * source.height,
            width: share.width * source.width, height: share.height * source.height
        )
    }
}

/// What a drag on the crop frame moves.
enum StoryCropHandle: Hashable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing
    /// The whole frame, without changing its size.
    case whole

    static let corners: [StoryCropHandle] = [.topLeading, .topTrailing, .bottomLeading, .bottomTrailing]
    /// The smallest crop, as a share of each side of the source.
    static let minimumShare: CGFloat = 0.2

    func point(in rect: CGRect) -> CGPoint {
        switch self {
        case .topLeading: CGPoint(x: rect.minX, y: rect.minY)
        case .topTrailing: CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomLeading: CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomTrailing: CGPoint(x: rect.maxX, y: rect.maxY)
        case .whole: CGPoint(x: rect.midX, y: rect.midY)
        }
    }

    /// `crop` dragged by `delta`, in 0...1 of the source. It stays inside the source and at
    /// least `minimumShare` of each side.
    func drag(_ crop: CGRect, by delta: CGSize) -> CGRect {
        let minimum = Self.minimumShare
        var minX = crop.minX
        var minY = crop.minY
        var maxX = crop.maxX
        var maxY = crop.maxY
        switch self {
        case .whole:
            let dx = min(max(delta.width, -minX), 1 - maxX)
            let dy = min(max(delta.height, -minY), 1 - maxY)
            return crop.offsetBy(dx: dx, dy: dy)
        case .topLeading, .bottomLeading:
            minX = min(max(minX + delta.width, 0), maxX - minimum)
        case .topTrailing, .bottomTrailing:
            maxX = max(min(maxX + delta.width, 1), minX + minimum)
        }
        switch self {
        case .topLeading, .topTrailing:
            minY = min(max(minY + delta.height, 0), maxY - minimum)
        case .bottomLeading, .bottomTrailing:
            maxY = max(min(maxY + delta.height, 1), minY + minimum)
        case .whole:
            break
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// A white corner bracket, drawn inside its tap area on the corner's two sides.
private struct StoryCropCorner: View {
    let handle: StoryCropHandle

    var body: some View {
        Canvas { context, size in
            let corner = CGPoint(x: size.width / 2, y: size.height / 2)
            let length: CGFloat = 18
            let dx: CGFloat = handle == .topLeading || handle == .bottomLeading ? length : -length
            let dy: CGFloat = handle == .topLeading || handle == .topTrailing ? length : -length
            var path = Path()
            path.move(to: CGPoint(x: corner.x + dx, y: corner.y))
            path.addLine(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + dy))
            context.stroke(
                path, with: .color(.white), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
            )
        }
    }
}
