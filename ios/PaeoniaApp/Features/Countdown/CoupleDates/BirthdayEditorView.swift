import SwiftUI

/// Sheet for setting either partner's birthday. A wheel picker, because a graphical
/// calendar would need twenty years of paging to reach the year someone was born.
struct BirthdayEditorView: View {
    /// "Your birthday" or "Oda's birthday".
    let title: String
    /// The stored birthday, or nil when none is set yet.
    let birthday: Date?
    let onSave: (Date?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var day: Date
    @State private var isConfirmingRemove = false
    @State private var isWorking = false

    init(
        title: String,
        birthday: Date?,
        onSave: @escaping (Date?) async -> Bool
    ) {
        self.title = title
        self.birthday = birthday
        self.onSave = onSave
        _day = State(initialValue: birthday ?? Calendar.current.date(byAdding: .year, value: -20, to: Date()) ?? Date())
    }

    var body: some View {
        NavigationStack {
            editorContent
                .navigationTitle(Text(verbatim: title))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .paeoniaBanner(bannerCenter)
        .presentationDetents([.medium, .large])
        .presentationBackground(.paeoniaSurfacePrimary)
        .interactiveDismissDisabled(isWorking)
        .alert(Text(.homeMilestoneBirthdayRemoveConfirmTitle), isPresented: $isConfirmingRemove) {
            Button(role: .destructive) {
                save(nil)
            } label: {
                Text(.homeMilestoneBirthdayRemoveAction)
            }
            Button(role: .cancel) {} label: {
                Text(.homeMilestoneEditorCancelAction)
            }
        } message: {
            Text(.homeMilestoneBirthdayRemoveConfirmMessage)
        }
    }

    private var editorContent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
            DatePicker(selection: $day, in: ...Date(), displayedComponents: .date) {
                Text(verbatim: title)
            }
            .datePickerStyle(.wheel)
            .labelsHidden()
            .frame(maxWidth: .infinity)

            if birthday != nil {
                Button(role: .destructive) {
                    isConfirmingRemove = true
                } label: {
                    Text(.homeMilestoneBirthdayRemoveAction)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .disabled(isWorking)
            }

            Spacer(minLength: 0)
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.top, PaeoniaSpacing.space16)
        .background(.paeoniaSurfacePrimary)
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
            PaeoniaToolbarConfirmation(.homeMilestoneEditorSaveAction) { save(day) }
            .disabled(isWorking)
        }
    }

    private func save(_ day: Date?) {
        isWorking = true
        Task {
            if await onSave(day) {
                if day == nil {
                    PaeoniaHaptics.destructiveActionConfirmed()
                } else {
                    PaeoniaHaptics.memorySaved()
                }
                dismiss()
            }
            isWorking = false
        }
    }
}
