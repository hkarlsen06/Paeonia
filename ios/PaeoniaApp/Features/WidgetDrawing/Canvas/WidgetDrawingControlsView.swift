import PencilKit
import SwiftUI

/// What the color row needs. The story editor provides it for the color of its
/// words as well as its pen.
protocol WidgetDrawingColorControlling: AnyObject {
    var colorChoices: [WidgetDrawingColorChoice] { get }
    var selectedColorChoiceID: String? { get }
    var selectedCGColor: CGColor { get }
    var isColorSelectionEnabled: Bool { get }
    /// The row also offers the colors this drawing uses.
    var drawing: PKDrawing { get }

    func selectColorChoice(_ choice: WidgetDrawingColorChoice)
    func selectCustomColor(_ color: CGColor)
}

/// What the tool, color, and size controls need from a canvas. The widget
/// canvas and the Draw & Guess canvas both provide it, so they share the
/// controls.
protocol WidgetDrawingToolControlling: WidgetDrawingColorControlling {
    var selectedTool: WidgetDrawingTool { get }
    var selectedLineStyle: InkLineStyle { get }
    /// The pen and the pencil draw lines. The paint bucket and the eraser do not.
    var isLineStyleSelectionEnabled: Bool { get }
    var toolWidthFraction: CGFloat { get }
    /// The width the selected tool draws, in canvas points.
    var toolWidth: CGFloat { get }
    /// The size slider is being dragged, so the canvas shows the size.
    var isAdjustingToolWidth: Bool { get }
    var canUndoDrawing: Bool { get }
    var canRedoDrawing: Bool { get }

    func selectTool(_ tool: WidgetDrawingTool)
    func updateToolWidthFraction(_ fraction: CGFloat)
    func setAdjustingToolWidth(_ isAdjusting: Bool)
    func selectLineStyle(_ style: InkLineStyle)
    func undoDrawing()
    func redoDrawing()
    func handlePencilDoubleTap(_ action: PencilPreferredAction)
}

extension WidgetDrawingViewModel: WidgetDrawingToolControlling {}

/// The palette and the extra colors scroll on one row, and the custom color
/// button stays at its trailing end behind a divider. The extras are this
/// person's recent picks and other colors in the drawing
/// (`DrawingRecentColors`). Every swatch takes taps over at least 44 by 44
/// points though its dot is 30. When the swatches fit, they share the scrolling
/// part's width. Otherwise it scrolls: the cells widen so the last one in view
/// is cut in half, and the side with more colors fades out.
struct WidgetDrawingColorControlsView: View {
    let viewModel: any WidgetDrawingColorControlling
    /// Glass, for a row over a photo or video, in place of the plum surface.
    var isGlass = false

    static let swatchSize: CGFloat = 30
    private static let hitTarget: CGFloat = 44
    private static let inset = PaeoniaSpacing.space8
    private static let fadeWidth = PaeoniaSpacing.space24

    @State private var fades = EdgeFades()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A row with more than the palette, such as a story's white and black, shows those once.
        let choices = Set(viewModel.colorChoices.compactMap { DrawingColor($0.uiColor.cgColor) })
        let extras = DrawingRecentColors.extras(
            recents: DrawingRecentColors.shared.colors, drawing: viewModel.drawing, shown: choices
        )
        HStack(spacing: 0) {
            GeometryReader { row in
                ScrollViewReader { proxy in
                    scrollingSwatches(extras: extras, width: row.size.width)
                        .onChange(of: row.size.width, initial: true) {
                            scrollToSelection(proxy, extras: extras, animated: false)
                        }
                        .onChange(of: extras) { _, newExtras in
                            guard viewModel.selectedColorChoiceID == nil else { return }
                            scrollToSelection(proxy, extras: newExtras, animated: !reduceMotion)
                        }
                }
            }

            DrawingControlSeparator()

            DrawingCustomColorWell(
                color: viewModel.selectedCGColor,
                isEnabled: viewModel.isColorSelectionEnabled,
                onPick: { viewModel.selectCustomColor($0) },
                onFinish: { DrawingRecentColors.shared.record($0) }
            )
            .frame(width: Self.hitTarget, height: Self.hitTarget)
        }
        .frame(height: Self.hitTarget)
        .background(isGlass ? .clear : .paeoniaSurfaceSecondary)
        .clipShape(Capsule(style: .continuous))
        .paeoniaGlassEffect(isGlass ? .regular : nil, in: Capsule(style: .continuous))
        .animation(PaeoniaMotion.pressDown) { $0.opacity(viewModel.isColorSelectionEnabled ? 1 : 0.48) }
    }

    private func scrollingSwatches(extras: [DrawingColor], width: CGFloat) -> some View {
        let cellWidth = Self.cellWidth(scrollWidth: width, count: viewModel.colorChoices.count + extras.count)
        let selectedCustomColor = viewModel.selectedColorChoiceID == nil
            ? DrawingColor(viewModel.selectedCGColor) : nil
        return ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(viewModel.colorChoices) { choice in
                    swatch(
                        choice.color,
                        isSelected: viewModel.selectedColorChoiceID == choice.id,
                        label: Text(choice.accessibilityLabel),
                        cellWidth: cellWidth
                    ) { viewModel.selectColorChoice(choice) }
                    .id(SwatchID.palette(choice.id))
                }
                ForEach(extras, id: \.self) { color in
                    swatch(
                        Color(cgColor: color.cgColor),
                        isSelected: color == selectedCustomColor,
                        label: Text(verbatim: color.accessibilityName),
                        cellWidth: cellWidth
                    ) { viewModel.selectCustomColor(color.cgColor) }
                    .id(SwatchID.extra(color))
                }
            }
            .padding(.leading, Self.inset)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onScrollGeometryChange(for: EdgeFades.self) { geometry in
            EdgeFades(
                leading: min(1, max(0, geometry.visibleRect.minX / Self.fadeWidth)),
                trailing: min(1, max(0, (geometry.contentSize.width - geometry.visibleRect.maxX) / Self.fadeWidth))
            )
        } action: { _, newFades in
            fades = newFades
        }
        .mask { fadeMask }
        .accessibilityIdentifier("widgetDrawing.colors")
    }

    /// Fills the scrolling part when every cell fits at 44 points. Otherwise
    /// the cells widen just enough that the last one in view is cut in half.
    private static func cellWidth(scrollWidth: CGFloat, count: Int) -> CGFloat {
        let available = scrollWidth - inset
        let fitting = available / CGFloat(count)
        if fitting >= hitTarget { return fitting }
        let cellsInView = (available / hitTarget - 0.5).rounded(.down) + 0.5
        return max(hitTarget, available / cellsInView)
    }

    /// Scrolls only as far as it takes to show the selected swatch whole. A
    /// new pick sits at the trailing end, which the first colors may hide.
    private func scrollToSelection(_ proxy: ScrollViewProxy, extras: [DrawingColor], animated: Bool) {
        let target: SwatchID
        if let choiceID = viewModel.selectedColorChoiceID {
            target = .palette(choiceID)
        } else if let color = DrawingColor(viewModel.selectedCGColor), extras.contains(color) {
            target = .extra(color)
        } else {
            return
        }
        // A swatch added in this update has no frame yet, so scroll after it lays out.
        Task {
            withAnimation(animated ? PaeoniaMotion.stateChange : nil) {
                proxy.scrollTo(target)
            }
        }
    }

    private func swatch(
        _ color: Color,
        isSelected: Bool,
        label: Text,
        cellWidth: CGFloat,
        select: @escaping () -> Void
    ) -> some View {
        Button {
            guard !isSelected else { return }
            select()
            PaeoniaHaptics.selection()
        } label: {
            Circle()
                .fill(color)
                .frame(width: Self.swatchSize, height: Self.swatchSize)
                .overlay {
                    Circle()
                        .stroke(.paeoniaTextPrimary, lineWidth: 2)
                        .padding(-2.5)
                        .animation(PaeoniaMotion.pressDown) { $0.opacity(isSelected ? 1 : 0) }
                }
                .frame(width: cellWidth, height: Self.hitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableIcon)
        .disabled(!viewModel.isColorSelectionEnabled)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var fadeMask: some View {
        HStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(1 - fades.leading), .black], startPoint: .leading, endPoint: .trailing
            )
            .frame(width: Self.fadeWidth)
            Rectangle()
            LinearGradient(
                colors: [.black, .black.opacity(1 - fades.trailing)], startPoint: .leading, endPoint: .trailing
            )
            .frame(width: Self.fadeWidth)
        }
    }
}

/// One id type for every swatch, so a scroll target always matches its swatch.
private enum SwatchID: Hashable {
    case palette(String)
    case extra(DrawingColor)
}

/// How far each end of the color row fades out, from 0 to 1. An end fades only
/// while colors are hidden past it.
private struct EdgeFades: Equatable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
}

/// The thin line between groups of buttons on a control row.
private struct DrawingControlSeparator: View {
    var body: some View {
        Rectangle()
            .fill(.paeoniaBorder)
            .frame(width: PaeoniaRadius.strokeDefault, height: 28)
            .padding(.horizontal, PaeoniaSpacing.space4)
            .accessibilityHidden(true)
    }
}

/// The size slider, then the line style button.
struct WidgetDrawingSizeControlsView: View {
    let viewModel: any WidgetDrawingToolControlling

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            slider
            WidgetDrawingLineStyleMenu(viewModel: viewModel)
        }
        .padding(.leading, PaeoniaSpacing.space16)
        .padding(.trailing, PaeoniaSpacing.space8)
    }

    private var slider: some View {
        Slider(
            value: Binding(
                get: { viewModel.toolWidthFraction },
                set: { viewModel.updateToolWidthFraction($0) }
            ),
            in: 0...1,
            label: {
                Text(.widgetDrawingSizeSlider)
            },
            onEditingChanged: { viewModel.setAdjustingToolWidth($0) }
        )
        .frame(minHeight: 44)
        .tint(isSizeEnabled ? .paeoniaAccentPrimary : .paeoniaTextTertiary)
        .disabled(viewModel.selectedTool.isFill)
    }

    /// The eraser has a size but no color. The paint bucket has neither.
    private var isSizeEnabled: Bool {
        viewModel.isColorSelectionEnabled && !viewModel.selectedTool.isFill
    }
}

/// While the size slider is dragged, a dot as thick as the line the tool
/// draws, on an accent bubble in the middle of the canvas. The bubble keeps the
/// dot visible over any drawing underneath.
struct WidgetDrawingSizePreview: View {
    let viewModel: any WidgetDrawingToolControlling

    var body: some View {
        ZStack {
            if viewModel.isAdjustingToolWidth {
                Circle()
                    .fill(.paeoniaAccentPrimary)
                    .frame(width: bubbleSize, height: bubbleSize)
                    .overlay { dot }
                    .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 12, x: 0, y: 4)
                    .transition(.opacity)
            }
        }
        .animation(PaeoniaMotion.stateChange, value: viewModel.isAdjustingToolWidth)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var tool: WidgetDrawingTool {
        viewModel.selectedTool
    }

    /// Fits the tool's thickest line, so the bubble keeps one size during a drag.
    private var bubbleSize: CGFloat {
        max(56, tool.drawnWidth(tool.validWidthRange.upperBound) + PaeoniaSpacing.space32)
    }

    /// The eraser has no ink, so it shows as a ring. The dark edge sits inside
    /// the dot, so the size stays exact, and keeps ink the color of the bubble
    /// visible.
    @ViewBuilder
    private var dot: some View {
        let width = tool.drawnWidth(viewModel.toolWidth)
        if tool.isEraser {
            Circle()
                .strokeBorder(.paeoniaTextInverse, lineWidth: 1.5)
                .frame(width: width, height: width)
        } else {
            Circle()
                .fill(Color(cgColor: viewModel.selectedCGColor))
                .overlay { Circle().strokeBorder(.paeoniaTextInverse.paeoniaShade(.strong), lineWidth: 1) }
                .frame(width: width, height: width)
        }
    }
}

/// Pen, pencil, paint bucket, and eraser, then undo and redo. All buttons
/// keep a 44-point minimum tap target and share the available width.
struct WidgetDrawingToolControlsView: View {
    let viewModel: any WidgetDrawingToolControlling
    var tools = WidgetDrawingTool.allCases
    /// Glass, for a row over a photo or video, in place of the plum surface.
    var isGlass = false

    private static let buttonSize: CGFloat = 44

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            ForEach(tools) { tool in
                Button {
                    guard viewModel.selectedTool != tool else { return }
                    viewModel.selectTool(tool)
                    PaeoniaHaptics.selection()
                } label: {
                    Image(systemName: tool.systemImageName)
                        .accessibilityHidden(true)
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: Self.buttonSize, height: Self.buttonSize)
                        .foregroundStyle(toolForeground(for: tool))
                        .background(toolBackground(for: tool))
                        .clipShape(Circle())
                        .animation(PaeoniaMotion.pressDown, value: viewModel.selectedTool == tool)
                        .frame(minWidth: Self.buttonSize, maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.paeoniaPressableIcon)
                .accessibilityLabel(Text(tool.accessibilityLabel))
                .accessibilityAddTraits(viewModel.selectedTool == tool ? .isSelected : [])
            }

            DrawingControlSeparator()

            undoRedoButtons
        }
        .padding(PaeoniaSpacing.space4)
        .background(isGlass ? .clear : .paeoniaSurfaceSecondary)
        .clipShape(Capsule(style: .continuous))
        .paeoniaGlassEffect(isGlass ? .regular : nil, in: Capsule(style: .continuous))
    }

    @ViewBuilder
    private var undoRedoButtons: some View {
        undoRedoButton(
            systemImageName: "arrow.uturn.backward",
            accessibilityLabel: .widgetDrawingUndoButton,
            accessibilityIdentifier: "widgetDrawing.undo",
            isEnabled: viewModel.canUndoDrawing,
            action: viewModel.undoDrawing
        )

        undoRedoButton(
            systemImageName: "arrow.uturn.forward",
            accessibilityLabel: .widgetDrawingRedoButton,
            accessibilityIdentifier: "widgetDrawing.redo",
            isEnabled: viewModel.canRedoDrawing,
            action: viewModel.redoDrawing
        )
    }

    private func undoRedoButton(
        systemImageName: String,
        accessibilityLabel: LocalizedStringResource,
        accessibilityIdentifier: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImageName)
                .font(.system(size: 16, weight: .semibold))
                .accessibilityHidden(true)
                .frame(width: Self.buttonSize, height: Self.buttonSize)
                .foregroundStyle(.paeoniaTextPrimary)
                .background(isEnabled ? Color.paeoniaSurfacePrimary : Color.clear, in: Circle())
                .opacity(isEnabled ? 1 : 0.4)
                .animation(PaeoniaMotion.pressDown, value: isEnabled)
                .frame(minWidth: Self.buttonSize, maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableIcon)
        .disabled(!isEnabled)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private func toolForeground(for tool: WidgetDrawingTool) -> Color {
        viewModel.selectedTool == tool ? .paeoniaTextInverse : .paeoniaTextSecondary
    }

    private func toolBackground(for tool: WidgetDrawingTool) -> Color {
        viewModel.selectedTool == tool ? .paeoniaAccentPrimary : .clear
    }
}
