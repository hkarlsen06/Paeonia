import SwiftUI

/// The phone button that calls the partner, in every game's toolbar, on Us and in "Just us". A
/// tap opens a menu: "Voice call", "Video call", "Ask to talk", "Plan a call" and "Show me as
/// busy", so a stray tap never rings the partner (2026-11-22, the developer's choice). At night for
/// the partner the menu asks the night question in place: a header with their time, Voice and Video
/// that ring without the alert, and "Ask to talk at 16:00 your time". While a call is live a tap opens
/// the call screen instead, and the phone fills in green. It fills in too while the person is in a
/// call the app runs no call for, and a tap then rejoins it.
struct CallButton: View {
    @Environment(CallStarter.self) private var starter: CallStarter?
    @Environment(PartnerStatusModel.self) private var status: PartnerStatusModel?
    @Environment(\.threadChatContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var menuTime = Date.now

    private var isInCall: Bool { starter?.center.isInCall == true }
    private var canRejoin: Bool { starter?.center.callToRejoin != nil }
    private var partnerName: String { context.participants.partnerName }

    var body: some View {
        if let starter, context.isAvailable {
            Group {
                if isInCall || canRejoin {
                    Button {
                        starter.start(partnerName: partnerName)
                    } label: {
                        phone
                    }
                } else {
                    Menu {
                        menuItems(starter, now: menuTime)
                    } label: {
                        phone
                    }
                    .task(id: scenePhase) { await keepMenuCurrent() }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(
                isInCall ? .callsOpenCall : canRejoin ? .callsRejoinCall : .callsCallPartner(partnerName)))
            .accessibilityIdentifier("calls.start")
        }
    }

    /// iPad can lay out a toolbar menu inside a TimelineView indefinitely. The menu
    /// builds its items before it opens, so refresh the partner's time at each minute.
    private func keepMenuCurrent() async {
        guard scenePhase == .active else { return }
        while !Task.isCancelled {
            let now = Date.now
            menuTime = now
            guard let minute = Calendar.current.dateInterval(of: .minute, for: now) else { return }
            do {
                try await Task.sleep(for: .seconds(minute.end.timeIntervalSince(now)))
            } catch {
                return
            }
        }
    }

    @ViewBuilder
    private func menuItems(_ starter: CallStarter, now: Date) -> some View {
        if let night = NightMenu(partner: starter.center.partnerTimeZone, partnerName: partnerName, now: now) {
            Section(night.title) {
                callItems(starter, sawNight: true)
                menuItem(
                    .callsNightMenuAskAt(night.askAtTime), systemImage: "bubble.left", identifier: "calls.talk.ask"
                ) {
                    starter.askToTalk(partnerName: partnerName, at: night.askAt)
                }
            }
        } else {
            callItems(starter, sawNight: false)
            menuItem(.callsMenuAskToTalk, systemImage: "bubble.left", identifier: "calls.talk.ask") {
                starter.askToTalk(partnerName: partnerName)
            }
        }
        menuItem(.callsMenuPlanCall, systemImage: "calendar.badge.clock", identifier: "calls.plan.new") {
            starter.planEditor = .new
        }
        if let status {
            busyMenu(status)
        }
    }

    @ViewBuilder
    private func callItems(_ starter: CallStarter, sawNight: Bool) -> some View {
        menuItem(.callsMenuVoiceCall, systemImage: "phone.fill", identifier: "calls.start.voice") {
            starter.start(partnerName: partnerName, sawNight: sawNight)
        }
        menuItem(.callsMenuVideoCall, systemImage: "video.fill", identifier: "calls.start.video") {
            starter.start(partnerName: partnerName, video: true, sawNight: sawNight)
        }
        Divider()
    }

    /// "Show me as busy" for an hour, for 4 hours or until 07:00, or, under "You show as busy
    /// until 15:00", "Show me as free". The circle shows the state the person is in now, filled while
    /// busy, not the state a tap leads to.
    @ViewBuilder
    private func busyMenu(_ status: PartnerStatusModel) -> some View {
        if let own = status.reading?.ownTalkStatus, own.isBusy(at: .now) {
            Section(PartnerStatusText.ownBusy(until: own.busyUntil)) {
                menuItem(.callsBusyShowFree, systemImage: "circle.fill", identifier: "calls.busy.off") {
                    Task { await status.setBusy(nil) }
                }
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
                    Image(systemName: "circle")
                }
            }
            .accessibilityIdentifier("calls.busy.on")
        }
    }

    private static func title(of choice: BusyChoice) -> LocalizedStringResource {
        switch choice {
        case .anHour: .callsBusyForAnHour
        case .fourHours: .callsBusyForFourHours
        case .untilMorning: .callsBusyUntilMorning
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

    /// A spinner while the first call after launch waits up to 1.5 s for the partner's time zone.
    private var phone: some View {
        Group {
            if starter?.isChecking == true {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: isInCall || canRejoin ? "phone.fill" : "phone")
                    .foregroundStyle(isInCall || canRejoin ? .paeoniaPresence : .paeoniaTextPrimary)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .paeoniaToolbarIconFrame(widestSymbol: "phone")
        .font(.system(size: 19, weight: .medium))
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

/// What the menu shows when it is night for the partner: their time, and the next good time for
/// "Ask to talk at ...", on the person's own clock.
private struct NightMenu {
    let title: String
    let askAt: Date
    let askAtTime: String

    init?(partner: TimeZone?, partnerName: String, now: Date) {
        guard let partner, CallNightCheck.isNight(at: now, in: partner) else { return nil }
        title = String(localized: .callsNightMenuTitle(CallNightCheck.localTime(at: now, in: partner), partnerName))
        askAt = CallStarter.NextGoodTime(after: now, partnerName: partnerName, partner: partner).at
        askAtTime = CallNightCheck.localTime(at: askAt, in: .current)
    }
}

/// "Call back" under a missed call in "Just us". It goes through the same start path as the
/// phone buttons, night check included, and starts video after a missed video call.
struct CallBackButton: View {
    let video: Bool
    @Environment(CallStarter.self) private var starter: CallStarter?
    @Environment(\.threadChatContext) private var context

    var body: some View {
        if let starter, context.isAvailable {
            Button {
                starter.start(partnerName: context.participants.partnerName, video: video)
            } label: {
                Label(.callsCallBack, systemImage: video ? "video.fill" : "phone.fill")
            }
            .buttonStyle(PaeoniaGlassPillButtonStyle())
            .accessibilityLabel(Text(video
                ? .callsCallBackVideoAccessibilityLabel(context.participants.partnerName)
                : .callsCallBackAccessibilityLabel(context.participants.partnerName)))
            .accessibilityIdentifier("calls.callBack")
        }
    }
}
