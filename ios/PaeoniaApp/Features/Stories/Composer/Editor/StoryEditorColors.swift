import SwiftUI

/// White and black first, for words on any photo, then the drawing palette.
enum StoryEditorColors {
    static let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    static let choices: [WidgetDrawingColorChoice] = [
        WidgetDrawingColorChoice(
            id: "white", color: .white, uiColor: .white, accessibilityLabel: .storiesEditorColorWhite
        ),
        WidgetDrawingColorChoice(
            id: "black", color: .black, uiColor: .black, accessibilityLabel: .storiesEditorColorBlack
        ),
    ] + WidgetDrawingColorChoice.palette
}
