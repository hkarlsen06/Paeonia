import Foundation
import Observation
import Synchronization
import Testing
@testable import PaeoniaApp

@MainActor
struct UnsavedFormsTests {
    private let forms = UnsavedForms()
    private let memory = PaeoniaDeepLink.memory(memoryID: UUID(), showsComments: false)

    private func openForm() -> UnsavedForm {
        let form = UnsavedForm(in: forms)
        form.isOnScreen = true
        form.isUnsaved = true
        return form
    }

    @Test func aLinkWaitsUntilTheFormIsSavedAndTheAppHearsOfIt() {
        let form = UnsavedForm(in: forms)
        form.isOnScreen = true
        #expect(forms.linkToOpen(memory) == memory)
        form.isUnsaved = true

        let isTold = Mutex(false)
        withObservationTracking {
            #expect(forms.linkToOpen(memory) == nil)
        } onChange: {
            isTold.withLock { $0 = true }
        }
        form.isUnsaved = false
        #expect(isTold.withLock { $0 })
        #expect(forms.linkToOpen(memory) == memory)
    }

    @Test func noLinkWaitsForAFormThatIsGone() {
        let form = openForm()
        form.isOnScreen = false
        #expect(forms.linkToOpen(memory) == memory)
        // A picture that finishes loading behind another tab.
        form.isUnsaved = false
        form.isUnsaved = true
        #expect(forms.linkToOpen(memory) == memory)

        var lost: UnsavedForm? = openForm()
        #expect(lost != nil && forms.linkToOpen(memory) == nil)
        lost = nil
        #expect(forms.linkToOpen(memory) == memory)
    }

    @Test func theNewestLinkOpensOnceEveryFormIsClosed() {
        let memoryForm = openForm()
        let report = openForm()
        // The app holds one link, so a newer one takes its place.
        var link: PaeoniaDeepLink? = memory
        #expect(forms.linkToOpen(link) == nil)
        link = .us

        memoryForm.isUnsaved = false
        #expect(forms.linkToOpen(link) == nil)
        report.isUnsaved = false
        #expect(forms.linkToOpen(link) == .us)
    }

    @Test func underJustUsOnlyALinkThatAlreadyWaitedWaits() {
        let note = openForm()
        forms.linkCame()
        note.isCovered = true
        #expect(forms.linkToOpen(memory) == nil)
        // Tapped in the chat, even when it is the one that waited.
        forms.linkCame()
        #expect(forms.linkToOpen(memory) == memory)

        note.isCovered = false
        #expect(forms.linkToOpen(memory) == nil)
        forms.linkCame()
        note.isCovered = true
        note.isOnScreen = false
        #expect(forms.linkToOpen(memory) == memory)
        // The form that went is forgotten, so it holds nothing back when it returns under the chat.
        note.isOnScreen = true
        #expect(forms.linkToOpen(memory) == memory)
    }

    @Test func aCallNeverWaits() {
        let form = openForm()
        #expect(forms.linkToOpen(.call(video: true)) == .call(video: true))
        form.isUnsaved = false
    }
}
