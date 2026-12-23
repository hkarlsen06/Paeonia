#if DEBUG
import Foundation

/// "Open when" letters. Every letter is made up and lives in memory.
nonisolated extension DeveloperScenario {
    static let openWhenHome = DeveloperScenario(
        "open-when-home", "Open when · write one", "Start on Us. Pick the envelope, then write the letter for it",
        .localFlows
    ) { _ in DeveloperLocalFlowHost(seed: .paired, mail: .openWhen(showing: nil)) }
    static let openWhenMailbox = DeveloperScenario(
        "open-when-mailbox", "Open when · mailbox", "Three envelopes from Robin above the letters that arrived",
        .localFlows
    ) { _ in DeveloperLocalFlowHost(seed: .paired, mail: .openWhen(showing: MailPresentation())) }
    static let openWhenSent = DeveloperScenario(
        "open-when-sent", "Open when · sent", "One letter Robin keeps and one Robin opened", .localFlows
    ) { _ in DeveloperLocalFlowHost(seed: .paired, mail: .openWhen(showing: MailPresentation(tab: .sent))) }
    static let openWhenReader = DeveloperScenario(
        "open-when-reader", "Open when · envelope", "An envelope from Robin that can be opened or kept", .localFlows
    ) { _ in
        DeveloperLocalFlowHost(seed: .paired, mail: .openWhen(
            showing: MailPresentation(path: [.reader(DeveloperOpenWhenFixture.cantSleepID)])
        ))
    }
    static let openWhenPartnerNeedsUpdate = DeveloperScenario(
        "open-when-partner-needs-update", "Open when · partner's app is too old",
        "The envelope step while Robin still has an older version", .localFlows
    ) { _ in
        DeveloperLocalFlowHost(seed: .paired, mail: .openWhen(
            showing: MailPresentation(path: [.composer], tab: .sent), partnerIsUpdated: false
        ))
    }
    static let openWhen = [
        openWhenHome, openWhenMailbox, openWhenSent, openWhenReader, openWhenPartnerNeedsUpdate,
    ]
}

extension DeveloperMailSeed {
    static func openWhen(
        showing presentation: MailPresentation?, partnerIsUpdated: Bool = true
    ) -> DeveloperMailSeed {
        DeveloperMailSeed(
            letters: DeveloperOpenWhenFixture.letters(), presentation: presentation,
            deliveryOptions: MailDeliveryOptions(partnerTimeZoneID: "Asia/Tokyo", takesOpenWhen: partnerIsUpdated)
        )
    }
}

enum DeveloperOpenWhenFixture {
    nonisolated static let cantSleepID = UUID(uuidString: "8a1d3c5e-0000-4000-8000-000000000012") ?? UUID()

    /// Three Robin left, two sent to Robin, and the ordinary letters that were opened before.
    static func letters(now: Date = .now) -> [Letter] {
        let isNorwegian = Locale.current.language.languageCode == .norwegianBokmål
        let ordinary = DeveloperMailFixture.letters(now: now).filter { $0.state == .opened }
        return [
            letter(
                fromPartner: true, .missMe, .missYou, isNorwegian
                    ? "Jeg savner deg også, akkurat nå. Ta på deg den grå genseren min. Den ligger nederst i skuffen."
                    : "I miss you too, right now. Put on my grey sweater. It's at the bottom of the drawer."
            ),
            letter(
                id: cantSleepID, fromPartner: true, .cantSleep, .goodNight, isNorwegian
                    ? "Legg bort telefonen når du har lest dette. Tenk på bakken bak hytta, og på at jeg ligger der "
                        + "ved siden av deg og sovner først.\n\nVi snakkes i morgen."
                    : "Put your phone down once you've read this. Think of the hill behind the cabin, and of me next "
                        + "to you, falling asleep first.\n\nTalk tomorrow."
            ),
            letter(
                fromPartner: true,
                .own(isNorwegian ? "Åpne når du har bestått eksamen" : "Open when you've passed your exam"), .goodLuck,
                isNorwegian ? "Jeg visste det." : "I knew it."
            ),
            letter(
                fromPartner: false, .badDay, .thankYou, isNorwegian
                    ? "Du trenger ikke å fikse alt i dag." : "You don't have to fix everything today.",
                createdAt: now.addingTimeInterval(-3 * 3_600)
            ),
            letter(
                fromPartner: false, .missMe, .missYou,
                isNorwegian ? "Ring meg. Uansett når." : "Call me. Any time at all.",
                createdAt: now.addingTimeInterval(-90 * 3_600)
            ).opened(at: now.addingTimeInterval(-20 * 3_600)),
        ] + ordinary
    }

    private static func letter(
        id: UUID = UUID(), fromPartner: Bool, _ occasion: LetterOccasion, _ card: LetterTemplate.Key, _ body: String,
        createdAt: Date = .now.addingTimeInterval(-30 * 3_600)
    ) -> Letter {
        let me = DeveloperScenarioFixture.currentUserID
        let partner = DeveloperScenarioFixture.partnerUserID
        return Letter(
            id: id, authorUserID: fromPartner ? partner : me, recipientUserID: fromPartner ? me : partner,
            templateKey: card, body: body, mediaAssetID: nil, deliveryKind: .openWhen, deliverAt: nil,
            state: .sealed, deliveredAt: nil, openedAt: nil, createdAt: createdAt, occasion: occasion
        )
    }
}

nonisolated extension Letter {
    /// As the server has it once its recipient opened it. An "Open when" letter arrives then.
    func opened(at date: Date) -> Letter {
        Letter(
            id: id, authorUserID: authorUserID, recipientUserID: recipientUserID, templateKey: templateKey,
            body: body, mediaAssetID: mediaAssetID, deliveryKind: deliveryKind, deliverAt: deliverAt,
            state: .opened, deliveredAt: deliveredAt ?? date, openedAt: date, createdAt: createdAt,
            unreadable: unreadable, occasion: occasion
        )
    }
}
#endif
