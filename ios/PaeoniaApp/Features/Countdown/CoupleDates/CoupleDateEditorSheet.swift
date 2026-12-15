import SwiftUI

/// Which editor the milestones timeline has open.
enum CoupleDateEditor: Identifiable, Hashable {
    case newCountdown
    case countdown(UUID)
    case birthday(UUID)
    case newVisit
    /// The visit as it was tapped, so the editor stays when the visit is deleted while it is open.
    case visit(Visit)

    /// The editor for a tapped row. Milestones have none.
    init?(_ event: CoupleDateEvent) {
        switch event.kind {
        case .milestone:
            return nil
        case let .countdown(countdown):
            guard countdown.unreadable != true else { return nil }
            self = .countdown(countdown.id)
        case let .birthday(userID):
            self = .birthday(userID)
        case let .visit(visit):
            guard visit.unreadable != true else { return nil }
            self = .visit(visit)
        }
    }

    var id: Self { self }
}

/// Opens the countdown or birthday editor and saves through `CoupleDatesViewModel`, or the
/// visit editor, which saves through the `VisitsViewModel` in the environment.
struct CoupleDateEditorSheet: View {
    let editor: CoupleDateEditor
    let coupleDates: CoupleDatesViewModel
    let names: CoupleDateNames

    @Environment(VisitsViewModel.self) private var visits: VisitsViewModel?

    var body: some View {
        switch editor {
        case .newCountdown:
            CountdownEditorView(countdown: nil) { title, day, repeats in
                await coupleDates.saveCountdown(id: nil, title: title, on: day, repeats: repeats)
            }
        case let .countdown(id):
            let countdown = coupleDates.dates.countdowns.first { $0.id == id }
            if countdown?.unreadable == true {
                Text(.plansUnavailableHere)
                    .padding()
            } else {
                CountdownEditorView(
                    countdown: countdown,
                    onSave: { title, day, repeats in
                        await coupleDates.saveCountdown(id: id, title: title, on: day, repeats: repeats)
                    },
                    onDelete: {
                        await coupleDates.deleteCountdown(id: id)
                    }
                )
            }
        case let .birthday(userID):
            BirthdayEditorView(
                title: CoupleDateNames.birthdayTitle(for: userID, names: names),
                birthday: coupleDates.dates.birthdays[userID]
                    .flatMap { try? PairingStartDate(rawValue: $0) }?
                    .date(),
                onSave: { day in
                    await coupleDates.setBirthday(day, for: userID)
                }
            )
        case .newVisit:
            if let visits {
                VisitEditorView(visit: nil, visits: visits)
            }
        case let .visit(visit):
            if let visits {
                VisitEditorView(visit: visit, visits: visits)
            }
        }
    }
}
