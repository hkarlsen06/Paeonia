import Foundation

extension ImportProof {
    nonisolated private struct Draft: Decodable, Equatable {
        struct Question: Decodable, Equatable {
            let answer: String?
            enum CodingKeys: String, CodingKey { case answer = "answer_text" }
        }

        let question: Question?
    }

    nonisolated private struct Letter: Decodable, Equatable {
        let id: UUID
        let state: String
        let body: String?
        let template: String?

        enum CodingKeys: String, CodingKey {
            case id, state, body
            case template = "template_key"
        }
    }

    nonisolated private struct Mail: Decodable, Equatable {
        struct Page: Decodable, Equatable { let letters: [Letter] }
        let waiting: [Letter]
        let sent: Page
        let received: Page
    }

    static func checkDraft(_ alice: TestPhone, _ bob: TestPhone, _ setup: Setup) async throws {
        let draftPath = "firstDay:get_first_day_draft"
        let draft: Draft = try await alice.client.query(draftPath)
        try verify(draft.question?.answer == "draft-" + setup.marker, "personal draft")
        try verify(try alice.live(Draft.self, draftPath) == draft, "live personal draft")
        let other: Draft? = try await bob.client.query(draftPath)
        try verify(other == nil, "personal draft withheld")
    }

    static func checkPrivateAndGated(_ alice: TestPhone, _ bob: TestPhone, _ setup: Setup) async throws {
        try await checkDraft(alice, bob, setup)
        let letters = "letters:get_letters"
        let sent: Mail = try await alice.client.query(letters)
        let value = "letter-" + setup.marker
        try verify(sent.sent.letters.first?.body == value, "sent letter")
        let before: Mail = try await bob.client.query(letters)
        guard let hidden = before.waiting.first, hidden.id == setup.letter, hidden.state == "delivered",
              hidden.body == nil, hidden.template == nil else { throw Failure("unopened letter") }
        try verify(try bob.live(Mail.self, letters) == before, "live withholding")
        let opened: Letter = try await bob.client.mutation("letters:open_letter", args: ["p_letter_id": setup.letter])
        try verify(opened.state == "opened" && opened.body == value && opened.template == "miss_you", "opened letter")
        let after: Mail = try await bob.client.query(letters)
        try verify(after.received.letters == [opened] && after.waiting.isEmpty, "released letter")
        try verify(try bob.live(Mail.self, letters) == after, "live release")
    }

    nonisolated private struct Entry: Decodable, Equatable { let title: String }
    nonisolated private struct Calls: Decodable, Equatable { let plans: [Entry] }
    nonisolated private struct Visit: Decodable, Equatable {
        struct Place: Decodable, Equatable { let name: String }
        let place: Place
    }
    nonisolated private struct Trips: Decodable, Equatable {
        let visits: [Visit]
        let items: [Entry]
    }

    static func checkPlanning(_ bob: TestPhone, _ setup: Setup) async throws {
        let visits = "visits:get_visits"
        let trips: Trips = try await bob.client.query(visits)
        try verify(trips.items.first?.title == "done-" + setup.marker, "list item checked off by partner")
        try verify(trips.visits.first?.place.name == "visit-" + setup.marker, "visit place")
        try verify(try bob.live(Trips.self, visits) == trips, "live visits")
        let plans = "callPlans:get_call_plans"
        let calls: Calls = try await bob.client.query(plans)
        try verify(calls.plans.first?.title == "☎️" + setup.marker, "call plan")
        try verify(try bob.live(Calls.self, plans) == calls, "live plans")
    }
}
