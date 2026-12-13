import SwiftUI

/// The partner's local time under their name on the call screens, in a glass capsule with a sun by
/// day and a moon at night (`CallNightCheck`), so a glance tells whether it is late for them.
struct CallPartnerTime: View {
    let timeZone: TimeZone
    let partnerName: String

    var body: some View {
        TimelineView(.everyMinute) { context in
            HStack(spacing: 6) {
                Image(systemName: CallNightCheck.isNight(at: context.date, in: timeZone)
                    ? "moon.stars.fill" : "sun.max.fill")
                    .symbolRenderingMode(.hierarchical)
                    .accessibilityHidden(true)
                Text(.callsPartnerTime(CallNightCheck.localTime(at: context.date, in: timeZone), partnerName))
            }
            .font(.footnote.weight(.medium))
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.paeoniaTextPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .paeoniaGlassEffect(.regular, in: Capsule())
        }
    }
}
