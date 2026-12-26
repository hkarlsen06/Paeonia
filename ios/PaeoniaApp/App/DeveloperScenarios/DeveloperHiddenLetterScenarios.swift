#if DEBUG
import SwiftUI

/// A letter hidden for the first evening apart. Each opens the real paired tabs on local fixtures.
nonisolated extension DeveloperScenario {
    static let hiddenLetter: [DeveloperScenario] = [
        hiddenLetterOffer, hiddenLetterPage, hiddenLetterPhoto, hiddenLetterTwoClocks, hiddenLetterOffline,
        hiddenLetterHidden, hiddenLetterDayAfter,
    ]

    static let hiddenLetterOffer = DeveloperScenario(
        "hidden-letter-offer", "Hidden letter · offer", "Together in Bergen, and the visit card offers one", .localFlows
    ) { _ in
        DeveloperHiddenLetterFixture.flow(visits: VisitsLocalState(visits: DeveloperHiddenLetterFixture.together()))
    }
    static let hiddenLetterPage = DeveloperScenario(
        "hidden-letter-page", "Hidden letter · page", "The page with words on the paper", .localFlows
    ) { _ in
        DeveloperHiddenLetterFixture.flow(
            visits: VisitsLocalState(visits: DeveloperHiddenLetterFixture.together()),
            draft: DeveloperHiddenLetterFixture.draft()
        )
    }
    static let hiddenLetterPhoto = DeveloperScenario(
        "hidden-letter-photo", "Hidden letter · photo", "The page with a photo on the paper", .localFlows
    ) { _ in
        DeveloperHiddenLetterFixture.flow(
            visits: VisitsLocalState(visits: DeveloperHiddenLetterFixture.together()),
            draft: DeveloperHiddenLetterFixture.draft(hasPhoto: true)
        )
    }
    static let hiddenLetterTwoClocks = DeveloperScenario(
        "hidden-letter-two-clocks", "Hidden letter · two clocks",
        "This phone remembers that Robin lives in New York", .localFlows
    ) { _ in
        DeveloperHiddenLetterFixture.flow(
            visits: DeveloperHiddenLetterFixture.remembering("America/New_York"),
            draft: DeveloperHiddenLetterFixture.draft(),
            deliveryOptions: MailDeliveryOptions(partnerTimeZoneID: "America/New_York", takesOpenWhen: true)
        )
    }
    static let hiddenLetterOffline = DeveloperScenario(
        "hidden-letter-offline", "Hidden letter · no connection",
        "The first try to hide the letter fails, so the paper comes back", .localFlows
    ) { _ in
        DeveloperHiddenLetterFixture.flow(
            visits: VisitsLocalState(visits: DeveloperHiddenLetterFixture.together()),
            draft: DeveloperHiddenLetterFixture.draft(), losesFirstSend: true
        )
    }
    static let hiddenLetterHidden = DeveloperScenario(
        "hidden-letter-hidden", "Hidden letter · hidden",
        "The letter is hidden and they are still together, so Us says nothing about it", .localFlows
    ) { _ in
        DeveloperHiddenLetterFixture.flow(
            visits: DeveloperHiddenLetterFixture.hidden(in: 2, visits: DeveloperHiddenLetterFixture.together()),
            letters: [DeveloperHiddenLetterFixture.letter(in: 2)]
        )
    }
    static let hiddenLetterDayAfter = DeveloperScenario(
        "hidden-letter-day-after", "Hidden letter · the day after",
        "The first day apart, and Us says when your letter arrives", .localFlows
    ) { _ in
        DeveloperHiddenLetterFixture.flow(
            visits: DeveloperHiddenLetterFixture.hidden(
                in: -1, visits: DeveloperHiddenLetterFixture.together(from: -4, through: -1)
            ),
            letters: [DeveloperHiddenLetterFixture.letter(in: 0)]
        )
    }
}

@MainActor
private enum DeveloperHiddenLetterFixture {
    private static let visitID = UUID()
    private static let letterID = UUID()

    static func flow(
        visits: VisitsLocalState, letters: [Letter] = [], draft: LetterDraft? = nil,
        deliveryOptions: MailDeliveryOptions? = MailDeliveryOptions(
            partnerTimeZoneID: TimeZone.current.identifier, takesOpenWhen: true
        ),
        losesFirstSend: Bool = false
    ) -> DeveloperLocalFlowHost {
        // The question about names in notifications would take the visit card's place. This launch has it answered.
        UserDefaults.standard.register(defaults: [PartnerNameNotifications.offerAnsweredKey: true])
        let mail = DeveloperMailSeed(
            letters: letters, draft: draft, deliveryOptions: deliveryOptions,
            draftPhoto: draft?.content.photo == nil ? nil : photo, isHidingLetter: draft != nil,
            losesFirstSend: losesFirstSend
        )
        return DeveloperLocalFlowHost(seed: .paired, homeLaunch: .duringReveal, mail: mail, visits: visits)
    }

    /// A visit in Bergen, by default one that started yesterday.
    static func together(from start: Int = -1, through end: Int = 2) -> CoupleVisits {
        DeveloperVisitsFixture.planned(from: start, through: end, id: visitID)
    }

    private static func goodbye(in days: Int) -> LetterGoodbye {
        let day = Calendar.current.date(byAdding: .day, value: days, to: .now) ?? .now
        return LetterGoodbye(day: LockScreenCalendarDate(containing: day, in: .current), visitIDs: [visitID])
    }

    static func hidden(in days: Int, visits: CoupleVisits) -> VisitsLocalState {
        var notes = GoodbyeNotes()
        notes.follow(GoodbyeLetter(letterID: letterID, goodbye: goodbye(in: days)))
        return VisitsLocalState(visits: visits, goodbyeNotes: notes)
    }

    /// Robin's zone from when they were apart, before this visit.
    static func remembering(_ zoneID: String) -> VisitsLocalState {
        VisitsLocalState(visits: together(), goodbyeNotes: GoodbyeNotes(partnerZoneID: zoneID))
    }

    /// The author's own words, so they are in the app's language.
    private static var words: String {
        Bundle.main.preferredLocalizations.first == "nb"
            ? "Skjerfet ditt henger fortsatt over stolen. Jeg lar det henge til du er her igjen."
            : "Your scarf is still on the chair. I'll leave it there until you're back."
    }

    static func draft(hasPhoto: Bool = false) -> LetterDraft {
        var content = LetterContent(templateKey: .missYou, body: words)
        content.delivery = .at(goodbye(in: 2).evening(after: .now))
        if hasPhoto {
            content.photo = LetterPhoto(
                id: UUID(), mimeType: "image/jpeg", fileExtension: "jpg", width: 1_200, height: 900
            )
        }
        var draft = LetterDraft(content: content)
        draft.goodbye = goodbye(in: 2)
        return draft
    }

    static func letter(in days: Int) -> Letter {
        Letter(
            id: letterID, authorUserID: DeveloperScenarioFixture.currentUserID,
            recipientUserID: DeveloperScenarioFixture.partnerUserID, templateKey: .missYou, body: words,
            mediaAssetID: nil, deliveryKind: .at, deliverAt: goodbye(in: days).evening(after: .now), state: .sealed,
            deliveredAt: nil, openedAt: nil, createdAt: .now.addingTimeInterval(-3_600)
        )
    }

    /// Two hills and an evening sun.
    private static var photo: Data? {
        let size = CGSize(width: 1_200, height: 900)
        return UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.9) { context in
            UIColor(red: 0.98, green: 0.72, blue: 0.62, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.withAlphaComponent(0.9).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 720, y: 260, width: 210, height: 210))
            UIColor(red: 0.45, green: 0.32, blue: 0.5, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: -300, y: 520, width: 1_200, height: 800))
            UIColor(red: 0.27, green: 0.18, blue: 0.36, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 420, y: 620, width: 1_200, height: 700))
        }
    }
}
#endif
