import SwiftUI

extension View {
    /// Tells VoiceOver what changes on the call that it would not hear otherwise: the call connecting, dropping and
    /// ending, a photo or screenshot the partner took, and the partner starting to share their screen. It hangs on
    /// the overlay window, whose layer stays the same, so these reach VoiceOver from here.
    func callAnnouncements(_ model: CallOverlayModel) -> some View {
        modifier(CallAnnouncements(model: model))
    }
}

private struct CallAnnouncements: ViewModifier {
    let model: CallOverlayModel

    private var session: CallSession? { model.center.session }
    private var partnerName: String { model.participants.partnerName }

    func body(content: Content) -> some View {
        content
            .onChange(of: session.flatMap(CallStateNews.init)) { _, news in
                // A call in sleep mode ends without a sound, and so does what is said of it.
                guard let news, session?.sleep.isOn != true else { return }
                announce(news.text)
            }
            .onChange(of: session?.photoNotice) { _, notice in
                guard case let .partnerCaptured(capture) = notice else { return }
                announce(capture == .photo
                    ? .callsPhotoPartnerTook(partnerName) : .callsPhotoPartnerScreenshot(partnerName))
            }
            .onChange(of: session?.stillShowsAddress == true) { _, shows in
                if shows { announce(.callsAddressNotice) }
            }
            .onChange(of: session?.isPartnerSharingScreen == true) { _, isSharing in
                // A share that takes over this person's own says so in its own notice.
                guard isSharing, session?.isSharingScreen != true, session?.shareNotice != .partnerSharing
                else { return }
                announce(.callsAnnouncementPartnerSharing(partnerName))
            }
    }

    private func announce(_ text: LocalizedStringResource) {
        AccessibilityNotification.Announcement(String(localized: text)).post()
    }
}

/// What VoiceOver says when the call's state changes. Ringing and connecting say nothing, because the
/// person's own tap started them, and the system's call UI speaks for a call that rings.
private enum CallStateNews: Equatable {
    case connected
    case reconnecting
    case ended(CallEndReason)

    init?(_ session: CallSession) {
        switch session.phase {
        case .active: self = .connected
        case .reconnecting: self = .reconnecting
        case let .ended(reason): self = .ended(reason)
        case .ringing, .connecting: return nil
        }
    }

    var text: LocalizedStringResource {
        switch self {
        case .connected: .callsAnnouncementConnected
        case .reconnecting: .callsStatusReconnecting
        case let .ended(reason): CallStatusLine.text(for: reason)
        }
    }
}
