import SwiftUI

/// Sheet for editing a visit, or planning one from the dates timeline. The visit screen plans
/// the first visit in place with the same fields (`VisitDraftFields`).
/// Owns its whole presentation, so callers only need `.sheet { VisitEditorView(...) }`.
struct VisitEditorView: View {
    /// Nil while planning a new visit.
    let visit: Visit?
    let visits: VisitsViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var draft: VisitDraft
    @State private var isConfirmingDelete = false
    @State private var isWorking = false

    init(visit: Visit?, visits: VisitsViewModel) {
        self.visit = visit
        self.visits = visits
        _draft = State(initialValue: VisitDraft(visit: visit))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if unavailable {
                    Text(.visitsPlaceUnavailableHere)
                        .padding()
                } else {
                    editorContent
                }
            }
            .paeoniaScreenBackground(.paeoniaSurfacePrimary)
            .navigationTitle(Text(visit == nil ? .homeVisitPlanAction : .visitEditorEditTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .paeoniaBanner(bannerCenter)
        .presentationDetents([.large])
        .presentationBackground(.paeoniaSurfacePrimary)
        .interactiveDismissDisabled(isWorking)
        .alert(Text(.visitEditorDeleteConfirmTitle), isPresented: $isConfirmingDelete) {
            Button(role: .destructive, action: delete) {
                Text(.visitEditorDelete)
            }
            Button(role: .cancel) {} label: {
                Text(.homeMilestoneEditorCancelAction)
            }
        } message: {
            Text(.visitEditorDeleteConfirmMessage)
        }
    }

    private var editorContent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
            VisitDraftFields(draft: $draft, knownPlaces: visits.state.knownPlaces, isDeleted: isDeleted)

            if visit != nil {
                Button(role: .destructive) {
                    isConfirmingDelete = true
                } label: {
                    Text(.visitEditorDelete)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .disabled(isWorking)
            }
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.top, PaeoniaSpacing.space16)
        .padding(.bottom, PaeoniaSpacing.space40)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(action: { dismiss() }) {
                Text(.homeMilestoneEditorCancelAction)
            }
            .disabled(isWorking)
            .tint(.paeoniaTextPrimary)
        }

        ToolbarItem(placement: .confirmationAction) {
            PaeoniaToolbarConfirmation(.homeMilestoneEditorSaveAction, action: save)
            .disabled(!draft.isRangeValid || isWorking || isDeleted || unavailable)
            .accessibilityIdentifier("visit.editor.save")
        }
    }

    private var unavailable: Bool {
        guard let visit else { return false }
        return visit.unreadable == true || visits.state.isVisitUnavailable(visit.id)
    }

    /// The visit being edited is gone, deleted by the partner while this sheet was open.
    /// Once this phone saves or deletes, `isWorking` stays on until the sheet closes.
    private var isDeleted: Bool {
        guard let visit, !isWorking else { return false }
        return !visits.state.visits.contains { $0.id == visit.id }
    }

    private func save() {
        isWorking = true
        Task {
            if await visits.saveVisit(id: visit?.id, from: draft.start, to: draft.end, place: draft.place) {
                PaeoniaHaptics.memorySaved()
                dismiss()
            } else {
                isWorking = false
            }
        }
    }

    private func delete() {
        guard let visit else { return }
        isWorking = true
        Task {
            if await visits.deleteVisit(id: visit.id) {
                PaeoniaHaptics.destructiveActionConfirmed()
                dismiss()
            } else {
                isWorking = false
            }
        }
    }
}
