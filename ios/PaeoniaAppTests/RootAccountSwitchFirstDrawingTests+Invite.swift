import Foundation
import Testing
@testable import PaeoniaApp

extension RootAccountSwitchFirstDrawingTests {
    @Test func leavingAnUnverifiedInviteRestoresTheDrawingAndDate() async throws {
        let phone = try PhoneWithAnotherAccount(previousDrawing: previousDrawing)
        let welcome = phone.makeWelcomeFlow()
        let drawing = try await makeFirstDrawing(in: welcome, phone: phone, widget: previousDrawing)
        let date = try #require(PairingStartDate(rawValue: "2024-02-29").date())
        welcome.saveStartDate(date)
        welcome.inviteCodeSaved()
        #expect(welcome.step == .signIn(.joining))
        var didForgetCode = false
        welcome.back { didForgetCode = true }
        #expect(didForgetCode)
        #expect(welcome.step == .drawing)
        #expect(welcome.savedStartDate == date)
        #expect(await phone.welcomeCanvas.loadSavedDrawing() == drawing)
        #expect(phone.welcomePending.hasPending)
        #expect(await phone.widgetCanvas.loadSavedDrawing() == previousDrawing)
    }

    @Test(arguments: [false, true])
    func anInviteHoldsSetupAcrossSignInAndRelaunchUntilThePersonChooses(restore: Bool) async throws {
        let phone = try PhoneWithAnotherAccount(previousDrawing: previousDrawing)
        let welcome = phone.makeWelcomeFlow()
        let drawing = try await makeFirstDrawing(in: welcome, phone: phone, widget: previousDrawing)
        welcome.saveStartDate(try #require(PairingStartDate(rawValue: "2024-02-29").date()))
        welcome.inviteCodeSaved()
        await welcome.sessionStarted(ownerUserID: userID.uuidString)
        let resumed = phone.makeWelcomeFlow()
        await resumed.sessionStarted(ownerUserID: userID.uuidString)
        #expect(resumed.interruptedByInvite)
        #expect(await phone.widgetCanvas.loadSavedDrawing() == previousDrawing)
        let held = try await phone.queue.inFlightOperations(ownerUserID: userID, kind: .setFirstDayStartedOn)
        #expect(held.isEmpty)

        if restore {
            try await resumed.restoreInterruptedSetup(ownerUserID: userID.uuidString)
        } else {
            resumed.accessChanged(to: .paired, ownerUserID: userID.uuidString)
        }
        #expect(!resumed.interruptedByInvite)
        #expect(!phone.welcomePending.hasPending)
        #expect(resumed.savedStartDate == nil)
        #expect(await phone.widgetCanvas.loadSavedDrawing() == (restore ? drawing : previousDrawing))
        let queued = try await phone.queue.inFlightOperations(ownerUserID: userID, kind: .setFirstDayStartedOn)
        #expect(queued.count == (restore ? 1 : 0))
    }

    @Test func aDifferentAccountCannotAdoptAnInterruptedSetup() async throws {
        let phone = try PhoneWithAnotherAccount(previousDrawing: previousDrawing)
        let welcome = phone.makeWelcomeFlow()
        _ = try await makeFirstDrawing(in: welcome, phone: phone, widget: previousDrawing)
        welcome.inviteCodeSaved()
        await welcome.sessionStarted(ownerUserID: userID.uuidString)
        let other = UUID().uuidString
        let resumed = phone.makeWelcomeFlow()
        await resumed.sessionStarted(ownerUserID: other)
        try await resumed.restoreInterruptedSetup(ownerUserID: other)
        #expect(!resumed.interruptedByInvite)
        #expect(!phone.welcomePending.hasPending)
        #expect(await phone.widgetCanvas.loadSavedDrawing() == previousDrawing)
    }

    @Test func anInterruptedUnsentDrawingStaysADraftUntilThePersonSendsIt() async throws {
        let phone = try PhoneWithAnotherAccount(previousDrawing: previousDrawing)
        let welcome = phone.makeWelcomeFlow()
        welcome.chooseStart(carrying: nil)
        welcome.skipStartDate()
        let drawing = welcome.drawingViewModel()
        drawing.updateDrawing(firstDayStroke())
        welcome.inviteCodeSaved()
        let key = WidgetDrawingDraftKey(ownerUserID: userID, coupleID: userID)
        await welcome.sessionStarted(ownerUserID: userID.uuidString)
        #expect(phone.drafts.draft(for: key) == nil)
        let resumed = phone.makeWelcomeFlow()
        try await resumed.restoreInterruptedSetup(ownerUserID: userID.uuidString)
        #expect(phone.drafts.draft(for: key) != nil)
        #expect(!resumed.hasWaitingDrawing)
        #expect(await phone.widgetCanvas.loadSavedDrawing() == previousDrawing)
    }

    /// Tap I'm inviting, skip the date, draw and send. Returns the drawing as saved.
    /// `widget` is the widget's drawing, which none of this may change.
    func makeFirstDrawing(
        in welcome: WelcomeFlowModel, phone: PhoneWithAnotherAccount, widget: Data?
    ) async throws -> Data {
        welcome.chooseStart(carrying: nil)
        welcome.skipStartDate()
        #expect(welcome.step == .drawing)
        let drawingScreen = welcome.drawingViewModel()
        drawingScreen.updateDrawing(firstDayStroke())
        await drawingScreen.save()
        welcome.finishDrawing()
        #expect(welcome.step == .signIn(.start))
        // Nothing on the widget changed before sign-in.
        #expect(await phone.widgetCanvas.loadSavedDrawing() == widget)
        return try #require(await phone.welcomeCanvas.loadSavedDrawing())
    }
}
