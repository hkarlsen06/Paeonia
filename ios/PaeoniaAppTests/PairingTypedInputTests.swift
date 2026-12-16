import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct PairingTypedInputTests {
    @Test func aPrivateInvitationNeverBecomesAPublicCodeWhilePreparingOrRetrying() throws {
        let link = try #require(URL(string: "paeonia://join/02BCDE"))
        #expect(!PairingInviteShare.preparing.usesPublicCode)
        #expect(!PairingInviteShare.failed.usesPublicCode)
        #expect(!PairingInviteShare.ready(link).usesPublicCode)
        #expect(PairingInviteShare.ready(nil).usesPublicCode)
    }

    private let lookup = "02BCDE"
    private let privateCode = "02BCDE3W7A9F"

    @Test func onlyTheFullCodeCanAdvanceAsSomeoneTypes() async throws {
        let inbox = Inbox()
        var input = inbox.field()
        for length in 1..<privateCode.count {
            let accepted = input.edit(String(privateCode.prefix(length)))
            #expect(accepted)
            #expect(input.automaticInvite == nil)
            if length == lookup.count {
                #expect(input.invite == PendingJoinInvite(code: lookup))
            } else {
                #expect(input.invite == nil)
            }
        }
        #expect(inbox.saved.isEmpty)
        _ = input.edit(privateCode)
        let captured = try #require(input.automaticInvite)
        let reference = try #require(captured.reference)
        #expect(inbox.saved[reference] == privateCode)

        var lookedUp: [String] = []
        var joined: PendingJoinInvite?
        let submission = PairingCodeSubmission(check: { invite in
            lookedUp.append(invite.code)
            return true
        }, accept: { joined = $0 })
        await submission.submitLink(captured)
        #expect(lookedUp == [lookup])
        #expect(joined == PendingJoinInvite(code: lookup, reference: reference))
        let reopened = inbox.field(saved: joined)
        #expect(reopened.code == privateCode)
        #expect(reopened.automaticInvite == nil)
    }

    @Test func anInterruptedPasteCannotReplaceOrSubmitTheEarlierInvite() throws {
        let inbox = Inbox()
        var input = inbox.field()
        _ = input.paste(["o2b-cde 3w7-a9f"])
        let first = try #require(input.automaticInvite)
        let reference = try #require(first.reference)
        #expect(inbox.saved[reference] == privateCode)
        for items in [
            [], [lookup + " extra"], [privateCode + "Z"], ["02BCDE-3W7?9F"],
            ["paeonia://connect/02BCDE#pi1.bad"], [lookup, "3W7A9F"]
        ] {
            let accepted = input.paste(items)
            #expect(!accepted)
            #expect(input.error != nil)
            #expect(input.automaticInvite == nil)
            #expect(input.invite == first)
            #expect(inbox.saved[reference] == privateCode)
        }
        _ = input.paste(["02B CDE"])
        #expect(input.invite == PendingJoinInvite(code: lookup))
        #expect(input.automaticInvite == nil)
        #expect(inbox.saved.isEmpty)
        _ = input.paste(["https://paeonia.no/join/02BCDE", "https://apps.apple.com/"])
        #expect(input.automaticInvite == PendingJoinInvite(code: lookup))
    }

    @Test func aFailedCaptureCannotSubmitTheLookupAndMayBeRetried() throws {
        let inbox = Inbox()
        var input = inbox.field()
        _ = input.edit(lookup)
        inbox.locked = true
        let accepted = input.edit(privateCode)
        #expect(!accepted)
        #expect(input.error != nil)
        #expect(input.automaticInvite == nil)
        #expect(input.submittableInvite == nil)
        inbox.locked = false
        _ = input.paste([privateCode])
        let retry = try #require(input.automaticInvite)
        _ = input.edit(privateCode)
        #expect(input.invite == retry)
        #expect(inbox.saved.count == 1)
    }

    @Test func changingAndCancellingKeepsTheOriginalReference() throws {
        let inbox = Inbox()
        var original = inbox.field()
        _ = original.edit(privateCode)
        let saved = try #require(original.invite)
        let reference = try #require(saved.reference)
        var input = inbox.field(saved: saved)
        #expect(input.code == privateCode)
        _ = input.edit("02B-CDE 3W7-A9F")
        #expect(input.invite == saved)
        _ = input.edit(lookup)
        #expect(input.invite?.reference == nil)
        _ = input.edit(privateCode)
        _ = input.edit(lookup + "QWP335")
        #expect(input.automaticInvite == nil)
        let replacement = try #require(input.submittableInvite)
        #expect(replacement.reference != reference)
        #expect(replacement.code == lookup)
        _ = input.edit(lookup + "QWP33")
        #expect(input.invite == nil)
        #expect(inbox.saved == [reference: privateCode])
        _ = input.edit(lookup + "QWP330")
        input.discardEdits()
        #expect(inbox.saved == [reference: privateCode])
    }

    @MainActor private final class Inbox {
        var locked = false
        var saved: [UUID: String] = [:]

        func field(saved original: PendingJoinInvite? = nil) -> PairingCodeInput {
            PairingCodeInput(saved: original, capture: { code in
                guard !self.locked else { throw ContentProtectionError.locked }
                let id = UUID()
                self.saved[id] = code
                return try #require(PendingJoinInvite(code: String(code.prefix(6)), reference: id))
            }, discard: { invite in
                if let id = invite.reference { self.saved[id] = nil }
            }, reveal: { self.saved[$0] })
        }
    }
}
