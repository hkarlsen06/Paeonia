import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct PairingPrivateLinkTests {
    private let code = "01ABCD"

    @Test func sharedMessageKeepsTheOriginalLinkAndTheInstallURLSeparate() throws {
        let link = try makeLink()
        let message = PairingInviteActionCluster.message(.pairingInviteShareMessageDrawing, url: link)
        #expect(PairingInviteCode.joinLink(in: message) == link)
        let install = try #require(message.split(separator: "\n").last.flatMap { URL(string: String($0)) })
        #expect(install.host() == "apps.apple.com")
        #expect(install.query() == nil && install.fragment() == nil && !install.path().contains(code))
        #expect(!message.contains("https://paeonia.no/join/"))
        var input = PairingCodeInput()
        defer { input.discardEdits() }
        let accepted = input.edit(message)
        #expect(accepted)
        #expect(input.code == code && input.invite?.reference != nil)
    }

    @Test func ambiguousOrMalformedLinksCannotTurnIntoCodeOnlySubmissions() throws {
        let first = try makeLink().absoluteString
        let second = try makeLink().absoluteString
        var input = PairingCodeInput()
        defer { input.discardEdits() }
        for text in [
            first + " " + second, first + " https://paeonia.no/join/" + code,
            first.replacingOccurrences(of: "#", with: "?q=1#"), first + ".", String(first.dropLast())
        ] {
            let accepted = input.edit(text)
            #expect(!accepted)
            #expect(input.invite == nil)
        }
        let manual = input.edit("paeonia://join/01-abcd")
        #expect(manual)
        #expect(input.invite == PendingJoinInvite(code: code))
    }

    @Test func incompleteAndExpiredInvitationsKeepTheEarlierInviteAndOfferExplicitEntry() throws {
        let previous = try #require(PendingJoinInvite(code: "02BCDE", reference: UUID()))
        let connect = "paeonia://connect/" + code
        let publicLink = "https://paeonia.no/join/" + code
        for raw in [
            connect, connect + "#", connect + "#pi1.bad", connect + "?foo=bar", connect + "/more",
            publicLink + "#pi1.bad", "paeonia://join/01ABCD#pi1.bad",
            datedLink(days: -1), datedLink(days: 40)
        ] {
            let url = try #require(URL(string: raw))
            var app = PaeoniaAppLinks(pending: previous, opening: url)
            #expect(app.invites.feedback(for: .launching) == nil)
            #expect(app.invites.feedback(for: .unauthenticated) == .enterCode)
            #expect(app.invites.pending == previous)
            #expect(app.deepLink == nil)
            app.invites.acknowledge()
            #expect(app.invites.feedback(for: .unpaired) == nil)
            app.open(url)
            #expect(app.invites.feedback(for: .limitedAuthenticated) == .enterCode)
            #expect(app.invites.feedback(for: .paired) == .alreadyPaired)
            #expect(app.invites.feedback(for: .pairedPaywalled) == .alreadyPaired)
            #expect(app.invites.pending == previous)
            #expect(PairingInviteCode.entryText(raw) == nil)
            #expect(PendingJoinInvite(code: raw) == nil)
            var input = PairingCodeInput(saved: previous)
            let edited = input.edit(raw + " " + publicLink)
            #expect(!edited && input.invite == previous)
            #expect(input.error?.key == LocalizedStringResource.pairingJoinErrorPrivateInvite.key)
        }
    }

    @Test func aCaptureFailureNeverDegradesToManualOrOverwritesThePendingReference() throws {
        let previous = try #require(PendingJoinInvite(code: code, reference: UUID()))
        let link = try makeLink()
        var delivery = PairingInviteDelivery(pending: previous)
        let handled = delivery.open(link) { _ in throw ContentProtectionError.locked }
        #expect(handled && delivery.feedback(for: .unpaired) == .enterCode)
        #expect(delivery.pending == previous)
        let missing = delivery.open(link) { _ in nil }
        #expect(missing && delivery.feedback(for: .invitePending) == .enterCode)
        #expect(delivery.pending == previous)
        let reference = UUID()
        let captured = delivery.open(link) { _ in reference }
        #expect(captured && delivery.feedback(for: .invitePending) == .received)
        #expect(delivery.pending == PendingJoinInvite(code: code, reference: reference))
        #expect(delivery.feedback(for: .paired) == .alreadyPaired)
    }

    @Test func publicAndUnrelatedLinksKeepTheirOwnRoutes() throws {
        var app = PaeoniaAppLinks()
        app.open(try #require(URL(string: "paeonia://chat")))
        app.open(try #require(URL(string: "https://example.com/join/01ABCD#pi1.bad")))
        app.open(try #require(URL(string: "https://paeonia.no/elsewhere#pi1.bad")))
        #expect(app.deepLink == .coupleChat)
        #expect(app.invites.pending == nil && app.invites.feedback(for: .unpaired) == nil)
        for url in [try PairingJoinURL.make(inviteCode: code), try PairingJoinURL.makeAppURL(inviteCode: code)] {
            app.open(url)
            #expect(app.invites.pending == PendingJoinInvite(code: code))
            #expect(app.invites.feedback(for: .unauthenticated) == .received)
            app.invites.acknowledge()
        }
    }

    @Test func focusingAnUneditedFieldKeepsItsHelpOrSavedLink() throws {
        var recovery = PairingCodeInput(recovering: true)
        _ = recovery.edit("")
        #expect(recovery.error?.key == LocalizedStringResource.pairingJoinErrorPrivateInvite.key)
        _ = recovery.edit("0")
        #expect(recovery.error == nil)
        let pending = try #require(PendingJoinInvite(code: code, reference: UUID()))
        var edit = PairingCodeInput(saved: pending)
        _ = edit.edit(code)
        #expect(edit.invite == pending)
    }

    private func datedLink(days: Int) -> String {
        let expiry = UInt64(Date.now.addingTimeInterval(Double(days) * 86_400).timeIntervalSince1970)
        var bytes = Data(repeating: 0, count: 16)
        bytes.append(withUnsafeBytes(of: expiry.bigEndian) { Data($0) })
        bytes.append(Data(repeating: 0, count: 64))
        let fragment = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "paeonia://connect/" + code + "#pi1." + fragment
    }

    @Test func onlyTheLocalReferenceSurvivesRelaunchAndEditingTheCodeDropsIt() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsPairingJoinInviteStore(defaults: defaults)
        defer { store.clearInvite() }
        let link = try makeLink()
        let pending = try #require(PendingJoinInvite.capturing(link))
        #expect(pending.reference != nil)
        store.saveInvite(pending)
        let saved = UserDefaultsPairingJoinInviteStore(defaults: defaults).loadInvite()
        #expect(saved == pending)
        let record = try #require(try defaults.privateData(forKey: "paeonia.pairing.pendingJoinInviteCode"))
        let fragment = try #require(link.fragment())
        #expect(!record.contains(Data(fragment.utf8)))

        var edit = PairingCodeInput(saved: saved)
        let replacement = try makeLink()
        let replaced = edit.edit(replacement.absoluteString)
        #expect(replaced)
        #expect(edit.code == code && edit.invite?.reference != pending.reference)
        let next = try #require(edit.invite)
        store.saveInvite(next)
        #expect(store.loadInvite() == next)
        edit = PairingCodeInput(saved: next)
        let shortened = edit.edit("01ABC")
        let retyped = edit.edit(code)
        #expect(shortened && retyped)
        let manual = try #require(edit.invite)
        #expect(manual.reference == nil)
        store.saveInvite(manual)
        #expect(store.loadInvite() == manual)
    }

    private func makeLink() throws -> URL {
        try PrivatePairingInvitation.issue(
            id: UUID(), code: code, expiresAt: .now.addingTimeInterval(7 * 86_400),
            accountHash: String(repeating: "a", count: 64)
        ).url
    }
}
