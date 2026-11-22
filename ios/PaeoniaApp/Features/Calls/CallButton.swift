import SwiftUI

/// The phone button that calls the partner, in every game's toolbar, on Us and in "Just us". A
/// tap starts a voice call, after the night check, and a long press offers "Voice call", "Video
/// call", "Ask to talk", "Plan a call" and "Show me as busy". While a call is live it opens the
/// call screen instead, and the phone fills in green. It fills in too while the person is in a call
/// the app runs no call for, which it then rejoins.
struct CallButton: View {
    @Environment(CallStarter.self) private var starter: CallStarter?
    @Environment(PartnerStatusModel.self) private var status: PartnerStatusModel?
    @Environment(\.threadChatContext) private var context

    private var isInCall: Bool { starter?.center.isInCall == true }
    private var canRejoin: Bool { starter?.center.callToRejoin != nil }
    private var partnerName: String { context.participants.partnerName }

    var body: some View {
        if let starter, context.isAvailable {
            Group {
                if isInCall {
                    Button {
                        starter.start(partnerName: partnerName)
                    } label: {
                        phone
                    }
                } else {
                    // A menu with a primary action, because a context menu's long press does not
                    // reach a button in a navigation bar.
                    Menu {
                        menuItems(starter)
                    } label: {
                        phone
                    } primaryAction: {
                        starter.start(partnerName: partnerName)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(
                isInCall ? .callsOpenCall : canRejoin ? .callsRejoinCall : .callsCallPartner(partnerName)))
            .accessibilityIdentifier("calls.start")
        }
    }

    @ViewBuilder
    private func menuItems(_ starter: CallStarter) -> some View {
        menuItem(.callsMenuVoiceCall, systemImage: "phone", identifier: "calls.start.voice") {
            starter.start(partnerName: partnerName)
        }
        menuItem(.callsMenuVideoCall, systemImage: "video", identifier: "calls.start.video") {
            starter.start(partnerName: partnerName, video: true)
        }
        menuItem(.callsMenuAskToTalk, systemImage: "bubble.left", identifier: "calls.talk.ask") {
            starter.askToTalk(partnerName: partnerName)
        }
        menuItem(.callsMenuPlanCall, systemImage: "calendar.badge.clock", identifier: "calls.plan.new") {
            starter.planEditor = .new
        }
        if let status {
            busyMenu(status)
        }
    }

    /// "Show me as busy" for an hour, until 07:00 or until turned off, or "Show me as free".
    @ViewBuilder
    private func busyMenu(_ status: PartnerStatusModel) -> some View {
        if status.reading?.ownTalkStatus.isBusy(at: .now) == true {
            menuItem(.callsBusyShowFree, systemImage: "circle", identifier: "calls.busy.off") {
                Task { await status.setBusy(nil) }
            }
        } else {
            Menu {
                ForEach(BusyChoice.allCases, id: \.self) { choice in
                    Button {
                        Task { await status.setBusy(choice) }
                    } label: {
                        Text(Self.title(of: choice))
                    }
                }
            } label: {
                Label {
                    Text(.callsBusyShowBusy)
                } icon: {
                    Image(systemName: "circle.fill")
                }
            }
            .accessibilityIdentifier("calls.busy.on")
        }
    }

    private static func title(of choice: BusyChoice) -> LocalizedStringResource {
        switch choice {
        case .anHour: .callsBusyForAnHour
        case .untilMorning: .callsBusyUntilMorning
        case .untilTurnedOff: .callsBusyUntilTurnedOff
        }
    }

    private func menuItem(
        _ title: LocalizedStringResource, systemImage: String, identifier: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
            }
        }
        .accessibilityIdentifier(identifier)
    }

    private var phone: some View {
        Image(systemName: isInCall || canRejoin ? "phone.fill" : "phone")
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(isInCall || canRejoin ? .paeoniaPresence : .paeoniaTextPrimary)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
    }
}

/// "Call back" under a missed call in "Just us". It goes through the same start path as the
/// phone buttons, night check included.
struct CallBackButton: View {
    @Environment(CallStarter.self) private var starter: CallStarter?
    @Environment(\.threadChatContext) private var context

    var body: some View {
        if let starter, context.isAvailable {
            Button {
                starter.start(partnerName: context.participants.partnerName)
            } label: {
                Label {
                    Text(.callsCallBack)
                } icon: {
                    Image(systemName: "phone.fill")
                }
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
            }
            .buttonStyle(.glass)
            .accessibilityLabel(Text(.callsCallBackAccessibilityLabel(context.participants.partnerName)))
            .accessibilityIdentifier("calls.callBack")
        }
    }
}
