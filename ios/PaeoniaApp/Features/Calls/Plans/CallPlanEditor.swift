import SwiftUI

/// What the plan editor opens on: a new weekly call, or one of the couple's plans.
nonisolated enum CallPlanEditorTarget: Equatable, Sendable {
    case new
    /// `occurrence` is the time the Us tab showed, which may be one that just passed.
    case edit(CallPlan, occurrence: Date)
}

/// Plans a call every week on this phone's clock, or changes, skips or deletes one. A one-off plan,
/// from an answer to an ask, keeps its date, so only its title and time change. Its sheet comes
/// from `View.talkPrompts`, so the call button's menu and the Us tab open the same one.
struct CallPlanEditor: View {
    let target: CallPlanEditorTarget
    let partnerName: String

    @Environment(\.callPlansGateway) private var gateway
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var weekday: Int
    @State private var time: Date
    /// The date of a one-off plan on this phone's clock. Nil for a weekly plan.
    private let oneOffDate: String?
    @State private var failure: PaeoniaFailure?
    @State private var isSaving = false

    init(target: CallPlanEditorTarget, partnerName: String, calendar: Calendar = .current) {
        self.target = target
        self.partnerName = partnerName
        switch target {
        case .new:
            let evening = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: .now) ?? .now
            _title = State(initialValue: "")
            _weekday = State(initialValue: 0)
            _time = State(initialValue: evening)
            oneOffDate = nil
        case let .edit(plan, occurrence):
            // The partner's plan with a hidden zone has only its next time, read on this phone's clock.
            _title = State(initialValue: plan.title ?? "")
            _weekday = State(initialValue: calendar.component(.weekday, from: occurrence) - 1)
            _time = State(initialValue: occurrence)
            oneOffDate = plan.repeats == .once ? Self.dateString(occurrence, calendar: calendar) : nil
        }
    }

    /// "YYYY-MM-DD" of `date` on `calendar`.
    static func dateString(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 1, parts.day ?? 1)
    }

    private var planID: UUID? {
        if case let .edit(plan, _) = target { plan.id } else { nil }
    }

    var body: some View {
        NavigationStack {
            form
                .paeoniaGroupedList()
                .disabled(isSaving)
                .navigationTitle(Text(planID == nil ? .callsPlanNewTitle : .callsPlanEditTitle))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .cancel) {
                            dismiss()
                        } label: {
                            Text(.commonCancel)
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(role: .confirm) {
                            save()
                        } label: {
                            Text(.callsPlanSave)
                        }
                        .accessibilityIdentifier("calls.plan.save")
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.paeoniaBackgroundPrimary)
    }

    private var form: some View {
        Form {
            Group {
                fields
                planActions
                if let failure {
                    Text(failure == .offline ? .callsFailedOffline : .callsFailedOther)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
    }

    private var fields: some View {
        Section {
            TextField(text: $title) {
                Text(.callsPlanTitlePlaceholder)
            }
            .accessibilityIdentifier("calls.plan.title")
            if oneOffDate == nil {
                Picker(selection: $weekday) {
                    ForEach(0..<7, id: \.self) { day in
                        Text(verbatim: Calendar.current.weekdaySymbols[day]).tag(day)
                    }
                } label: {
                    Text(.callsPlanWeekday)
                }
            }
            DatePicker(selection: $time, displayedComponents: .hourAndMinute) {
                Text(.callsPlanTime)
            }
        } footer: {
            // A one-off plan reminds at its time, not 10 minutes before.
            if oneOffDate == nil {
                Text(.callsPlanFooter(partnerName))
            }
        }
    }

    /// Skip and Delete, for a plan that exists.
    @ViewBuilder
    private var planActions: some View {
        if case let .edit(plan, occurrence) = target {
            Section {
                if plan.repeats == .weekly {
                    Button {
                        // The next time, not the one the row shows, which for 3 hours after a time is that time.
                        let next = plan.nextAt ?? occurrence
                        run { gateway in try await gateway.skip(plan.id, occurrence: next) }
                    } label: {
                        Text(.callsPlanSkipNext)
                    }
                    .accessibilityIdentifier("calls.plan.skip")
                }
                Button(role: .destructive) {
                    run { gateway in try await gateway.delete(plan.id) }
                } label: {
                    Text(.callsPlanDelete)
                }
                .accessibilityIdentifier("calls.plan.delete")
            }
        }
    }

    private func save() {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let day: CallPlanDraft.Day = oneOffDate.map { .once(date: $0) } ?? .weekly(weekday: weekday)
        let draft = CallPlanDraft(title: title, day: day, hour: parts.hour ?? 20, minute: parts.minute ?? 0)
        let id = planID ?? UUID()
        run { gateway in try await gateway.save(draft, id: id, timeZone: .current) }
    }

    /// Runs one change, closes on success, and says what went wrong otherwise.
    private func run(_ change: @escaping @Sendable (any CallPlansGateway) async throws -> Void) {
        isSaving = true
        failure = nil
        let gateway = gateway
        Task {
            defer { isSaving = false }
            do {
                try await change(gateway)
                dismiss()
            } catch {
                failure = PaeoniaFailure(error)
            }
        }
    }
}
