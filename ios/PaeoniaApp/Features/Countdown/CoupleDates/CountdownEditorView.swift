import SwiftUI

/// Sheet for adding or editing a countdown: a title, the day it counts down to, and whether
/// the day comes back every week, month or year.
/// Owns its whole presentation like `RelationshipDateEditorView`, so callers only need
/// `.sheet { CountdownEditorView(...) }`.
struct CountdownEditorView: View {
    /// Nil while adding a new countdown.
    let countdown: CustomCountdown?
    let onSave: (String, Date, CountdownRepeat?) async -> Bool
    let onDelete: () async -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var title: String
    @State private var day: Date
    @State private var repeats: CountdownRepeat?
    @State private var isConfirmingDelete = false
    @State private var isWorking = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case title
    }

    init(
        countdown: CustomCountdown?,
        onSave: @escaping (String, Date, CountdownRepeat?) async -> Bool,
        onDelete: @escaping () async -> Bool = { false }
    ) {
        self.countdown = countdown
        self.onSave = onSave
        self.onDelete = onDelete
        _title = State(initialValue: countdown?.title ?? "")
        _repeats = State(initialValue: countdown?.repeats)
        let existingDay = countdown.flatMap { try? PairingStartDate(rawValue: $0.targetDate) }?.date()
        _day = State(initialValue: existingDay ?? Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date())
    }

    var body: some View {
        NavigationStack {
            PaeoniaReadableScroll(maxWidth: .infinity) {
                editorContent
            }
            .scrollDismissesKeyboard(.immediately)
            .paeoniaScreenBackground(.paeoniaSurfacePrimary)
            .navigationTitle(
                Text(countdown == nil ? .homeMilestoneCountdownNewTitle : .homeMilestoneCountdownEditTitle)
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .paeoniaBanner(bannerCenter)
        .presentationDetents([.large])
        .presentationBackground(.paeoniaSurfacePrimary)
        .interactiveDismissDisabled(isWorking)
        .onAppear {
            if countdown == nil { focusedField = .title }
        }
        .alert(Text(.homeMilestoneCountdownDeleteConfirmTitle), isPresented: $isConfirmingDelete) {
            Button(role: .destructive, action: delete) {
                Text(.homeMilestoneCountdownDeleteAction)
            }
            Button(role: .cancel) {} label: {
                Text(.homeMilestoneEditorCancelAction)
            }
        } message: {
            Text(.homeMilestoneCountdownDeleteConfirmMessage)
        }
    }

    private var editorContent: some View {
        // The graphical calendar already has insets above and below its grid.
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            MemoryTextField(
                text: $title,
                placeholder: .homeMilestoneCountdownTitlePlaceholder,
                isFocused: $focusedField,
                field: .title,
                lineLimit: 1...2,
                characterLimit: CustomCountdown.maxTitleLength,
                onReturn: PaeoniaKeyboard.dismiss
            )

            DatePicker(selection: $day, in: earliestPickableDay..., displayedComponents: .date) {
                Text(.homeMilestoneCountdownDateLabel)
            }
            .datePickerStyle(.graphical)
            .tint(.paeoniaAccentPrimary)
            // A tap-to-dismiss gesture on the screen would swallow the calendar's taps,
            // so picking a day puts the keyboard away instead.
            .onChange(of: day) { PaeoniaKeyboard.dismiss() }
            // Only a countdown that repeats can start in the past.
            .onChange(of: repeats) { day = max(day, earliestPickableDay) }

            repeatPicker

            if countdown != nil {
                Button(role: .destructive) {
                    isConfirmingDelete = true
                } label: {
                    Text(.homeMilestoneCountdownDeleteAction)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .disabled(isWorking)
            }
        }
        .padding(.top, PaeoniaSpacing.space16)
        .padding(.bottom, PaeoniaSpacing.space40)
    }

    private var repeatPicker: some View {
        // The menu's button is as tall as one line, so a choice that wrapped would run into the row below.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        return layout {
            Text(.homeMilestoneCountdownRepeat)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            Picker(selection: $repeats) {
                Text(.homeMilestoneCountdownRepeatNever).tag(CountdownRepeat?.none)
                Text(.homeMilestoneCountdownRepeatWeekly).tag(CountdownRepeat?.some(.weekly))
                Text(.homeMilestoneCountdownRepeatMonthly).tag(CountdownRepeat?.some(.monthly))
                Text(.homeMilestoneCountdownRepeatYearly).tag(CountdownRepeat?.some(.yearly))
            } label: {
                Text(.homeMilestoneCountdownRepeat)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .tint(.paeoniaAccentPrimary)
        }
        .disabled(isWorking)
    }

    /// A countdown that repeats can start on a day in the past, such as the day they met.
    private var earliestPickableDay: Date {
        repeats != nil ? .distantPast : earliestDay
    }

    /// Today for a new countdown. A countdown whose day has passed keeps its own day
    /// reachable, so editing the title doesn't force a new date.
    private var earliestDay: Date {
        let today = Calendar.current.startOfDay(for: Date())
        guard let countdown, let existing = (try? PairingStartDate(rawValue: countdown.targetDate))?.date() else {
            return today
        }
        return min(existing, today)
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isWorking
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(action: { dismiss() }) {
                Text(.homeMilestoneEditorCancelAction)
            }
            .disabled(isWorking)
            .accessibilityIdentifier("countdown.editor.cancel")
            .tint(.paeoniaTextPrimary)
        }

        ToolbarItem(placement: .confirmationAction) {
            PaeoniaToolbarConfirmation(.homeMilestoneEditorSaveAction, action: save)
                .disabled(!canSave)
        }
    }

    private func save() {
        isWorking = true
        Task {
            if await onSave(title, day, repeats) {
                PaeoniaHaptics.memorySaved()
                dismiss()
            }
            isWorking = false
        }
    }

    private func delete() {
        isWorking = true
        Task {
            if await onDelete() {
                PaeoniaHaptics.destructiveActionConfirmed()
                dismiss()
            }
            isWorking = false
        }
    }
}
