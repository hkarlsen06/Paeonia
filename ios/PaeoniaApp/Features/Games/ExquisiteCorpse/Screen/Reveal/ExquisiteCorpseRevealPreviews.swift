#if DEBUG
import SwiftUI

extension ExquisiteCorpseRevealContent {
    static func preview(isLoaded: Bool = true, nextIsMine: Bool = true, name: String? = nil) -> Self {
        let robin = GamePlayer(name: "Robin")
        let me = GamePlayer(name: "Hjalmar")
        return Self(
            figureID: UUID(uuidString: "5C1B7F6E-2D4A-4C0E-9F53-7A1D2E3B4C5D") ?? UUID(),
            number: 12,
            naming: name.map(ExquisiteCorpseNaming.named) ?? (nextIsMine ? .mine : .partners),
            parts: [
                Part(
                    kind: .head,
                    drawing: isLoaded ? ExquisiteCorpsePreviewDrawings.head : nil,
                    drawerIsMe: false,
                    drawer: robin,
                    idea: "a grandma"
                ),
                Part(
                    kind: .body,
                    drawing: isLoaded ? ExquisiteCorpsePreviewDrawings.body : nil,
                    drawerIsMe: true,
                    drawer: me,
                    idea: nil
                ),
                Part(
                    kind: .legs,
                    drawing: isLoaded ? ExquisiteCorpsePreviewDrawings.legs : nil,
                    drawerIsMe: false,
                    drawer: robin,
                    idea: "a flamingo"
                ),
                Part(
                    kind: .feet,
                    drawing: isLoaded ? ExquisiteCorpsePreviewDrawings.feet : nil,
                    drawerIsMe: true,
                    drawer: me,
                    idea: "duck feet"
                ),
            ],
            partnerName: "Robin",
            nextIsMine: nextIsMine
        )
    }
}

#Preview("Reveal") {
    ExquisiteCorpseRevealView(
        content: .preview(), nameDraft: .constant(""), reduceMotion: false, onContinue: {}
    )
    .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
    .preferredColorScheme(.dark)
}

#Preview("Opening") {
    ExquisiteCorpseRevealView(
        content: .preview(isLoaded: false), nameDraft: .constant(""), reduceMotion: false, onContinue: {}
    )
    .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
    .preferredColorScheme(.dark)
}

#Preview("Reduce Motion") {
    ExquisiteCorpseRevealView(
        content: .preview(nextIsMine: false), nameDraft: .constant(""), reduceMotion: true, onContinue: {}
    )
    .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
    .preferredColorScheme(.dark)
}

#Preview("Robin named it") {
    ExquisiteCorpseRevealView(
        content: .preview(nextIsMine: false, name: "Captain Teapot"), nameDraft: .constant(""), reduceMotion: true,
        onContinue: {}
    )
    .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
    .preferredColorScheme(.dark)
}

#Preview("Large text") {
    ExquisiteCorpseRevealView(
        content: .preview(), nameDraft: .constant(""), reduceMotion: true, onContinue: {}
    )
    .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
    .dynamicTypeSize(.accessibility3)
    .preferredColorScheme(.dark)
}
#endif
