import SwiftUI

extension EnvironmentValues {
    /// Where the Us tab and the plan editor read and write planned calls. Developer scenarios put
    /// in one that holds fixed plans.
    @Entry var callPlansGateway: any CallPlansGateway = LiveCallPlansGateway()
}

/// The couple's planned calls for the Us tab, followed while the tab shows (`PairedHomeView`).
@MainActor
@Observable
final class CallPlansModel {
    private(set) var reading: CallPlansReading?

    func run(_ gateway: any CallPlansGateway) async {
        for await next in gateway.readings() {
            guard !Task.isCancelled else { return }
            if let next { reading = next }
        }
    }
}

/// The planned calls on the Us tab, soonest first, one row each: "Sunday call · in 2 days · 20:00",
/// with "(14:00 for Robin)" while the partner's zone is shown, or "Talked · 42 min" after a call near
/// its time. Every plan shows, so each can be reached. A tap opens the plan to change, skip or delete
/// it. Nothing shows without a plan.
struct HomeCallPlanRow: View {
    let model: CallPlansModel
    let partnerName: String

    @Environment(CallStarter.self) private var starter: CallStarter?

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(spacing: PaeoniaSpacing.space8) {
                ForEach(shown(at: context.date), id: \.plan.id) { shown in
                    row(shown.plan, shown.line)
                }
            }
        }
        .onChange(of: model.reading) { _, reading in
            guard case let .edit(plan, _) = starter?.planEditor,
                  reading?.plans.contains(where: { $0.id == plan.id && $0.unreadable == true }) == true
            else { return }
            starter?.planEditor = nil
        }
    }

    /// The plans with a line, soonest first.
    private func shown(at now: Date) -> [(plan: CallPlan, line: CallPlanLine)] {
        guard let reading = model.reading else { return [] }
        let partnerZone = reading.partnerTimeZoneID.flatMap(TimeZone.init(identifier:))
        return reading.plans
            .compactMap { plan in
                CallPlanLine.make(
                    plan, now: now, calendar: .current, partnerTimeZone: partnerZone, partnerName: partnerName
                ).map { (plan: plan, line: $0) }
            }
            .sorted { $0.line.occurrence < $1.line.occurrence }
    }

    private func row(_ plan: CallPlan, _ line: CallPlanLine) -> some View {
        PaeoniaCard(padding: PaeoniaSpacing.space12) {
            Button {
                starter?.planEditor = .edit(plan, occurrence: line.occurrence)
            } label: {
                HStack(spacing: PaeoniaSpacing.space12) {
                    Image(systemName: "phone.badge.clock")
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(.paeoniaAccentPrimary)
                        .frame(width: 32, height: 32)
                        .background(.paeoniaSurfaceSecondary, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                        Text(verbatim: line.title)
                            .font(PaeoniaTypography.bodyEmphasis)
                            .foregroundStyle(.paeoniaTextPrimary)
                        Text(verbatim: [line.detail, line.partnerTime].compactMap(\.self).joined(separator: " "))
                            .font(PaeoniaTypography.caption)
                            .foregroundStyle(.paeoniaTextSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .paeoniaTapTarget()
            }
            .buttonStyle(.paeoniaPressableRow)
            .disabled(plan.unreadable == true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("home.callPlan")
        }
    }
}
