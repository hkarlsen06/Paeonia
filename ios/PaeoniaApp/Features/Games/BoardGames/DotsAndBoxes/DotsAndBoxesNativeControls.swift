import SwiftUI

/// Inspect any box without traversing four repeated actions for every earlier box.
/// The grid keeps its own spatial elements and actions; this form calls the same move callback.
struct DotsAndBoxesNativeControls: View {
    let board: DotsAndBoxesBoard
    let me: BoardPlayer
    let partnerName: String
    /// The lines of the partner's latest turn.
    let lastTurn: Set<Int>
    let canPlay: Bool
    let onPlay: (Int) -> Void
    @State private var inspectedBox = 0
    @State private var labelsBeforeMove: [Text] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Section {
            // Long box states need a full native list at accessibility text sizes.
            Picker(selection: $inspectedBox) {
                ForEach(0..<DotsAndBoxesBoard.boxTotal, id: \.self) { box in
                    boxLabel(box)
                        .fixedSize(horizontal: false, vertical: true)
                        .tag(box)
                        .accessibilityIdentifier("dotsAndBoxes.native.box.\(box)")
                }
            } label: {
                Label(.dotsAndBoxesControlsChooseBox, systemImage: "square.grid.3x3")
                    .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            } currentValueLabel: {
                // The full state already heads the controls below. Repeating it
                // in the picker can move them by several lines on every turn.
                EmptyView()
            }
            .pickerStyle(.navigationLink)
            .accessibilityValue(boxLabel(inspectedBox))
            .accessibilityIdentifier("dotsAndBoxes.native.box")
            .onChange(of: inspectedBox) { labelsBeforeMove = [] }
        }

        Section {
            // Adding a side can add a line of text. Closing the box can remove
            // several. Measure both states before the tap and keep the buttons
            // in place as the description changes.
            let label = boxLabel(inspectedBox)
            let choices = nextLabels
            let reserved = labelsBeforeMove + choices
            ZStack(alignment: .leading) {
                ForEach(reserved.indices, id: \.self) { index in
                    reserved[index].hidden().accessibilityHidden(true)
                }
                label
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("dotsAndBoxes.box.\(inspectedBox).state")
            }
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: label)
            ForEach(DotsAndBoxesSide.allCases) { side in
                let line = DotsAndBoxesBoard.lines(of: inspectedBox)[side.rawValue]
                Button {
                    labelsBeforeMove = [label] + choices
                    onPlay(line)
                } label: {
                    Text(side.action)
                        .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                }
                .disabled(!canPlay || board.lines[line] != nil)
                .accessibilityIdentifier("dotsAndBoxes.box.\(inspectedBox).side.\(side.rawValue)")
            }
        }
    }

    private var nextLabels: [Text] {
        guard canPlay else { return [] }
        return DotsAndBoxesBoard.lines(of: inspectedBox).compactMap { line in
            guard let next = board.applying(line) else { return nil }
            return DotsAndBoxesAccessibilityLayer.boxLabel(
                board: next, box: inspectedBox, me: me, partnerName: partnerName, lastTurn: []
            )
        }
    }

    private func boxLabel(_ box: Int) -> Text {
        DotsAndBoxesAccessibilityLayer.boxLabel(
            board: board, box: box, me: me, partnerName: partnerName, lastTurn: lastTurn
        )
    }
}
