import SwiftUI

/// An ask for location that a partner left in "Just us" (`backend/convex/locationAsk.ts`). The row's
/// sender asked. It stays open for a day, or until the partner turns sharing on.
nonisolated struct ThreadChatLocationAsk: Codable, Equatable, Hashable, Sendable {
    nonisolated enum State: String, Codable, Sendable {
        case asked
        case accepted
        /// This person said "Not now". The server never sends it to the one who asked.
        case declined
        case expired
    }

    let state: State
    let expiresAt: Date

    enum CodingKeys: String, CodingKey {
        case state
        case expiresAt = "expires_at"
    }

    /// Only an open ask makes the chat wait for the partner, as on the server.
    var marksUnread: Bool { state == .asked }

    /// The line outside the chat, such as on the Just us card.
    var preview: String { String(localized: .locationAskPreview) }

    /// An ask that ran out reads the same to the one who made it as one still open.
    func title(isFromCurrentUser: Bool, partnerName: String) -> LocalizedStringResource {
        switch state {
        case .accepted where isFromCurrentUser: .locationAskRowAcceptedOwn(partnerName)
        case .accepted: .locationAskRowAccepted
        case .declined: .locationAskRowDeclined(partnerName)
        case .asked where !isFromCurrentUser: .locationAskRowAsked(partnerName)
        case .expired where !isFromCurrentUser: .locationAskRowExpired(partnerName)
        case .asked, .expired: .locationAskRowAskedOwn(partnerName)
        }
    }
}

nonisolated enum LocationAskAnswer: Equatable, Sendable {
    /// Opens the explanation of what sharing means. Sharing starts only from there.
    case share
    case notNow(UUID)
}

/// What the person tapped under the partner's ask. The chat's rows leave it here, and the page carries
/// it out (`LocationAskAnswering`).
@MainActor
@Observable
final class LocationAskAnswers {
    var waiting: LocationAskAnswer?
}

extension EnvironmentValues {
    @Entry var locationAskAnswers: LocationAskAnswers?
}

/// An ask for location in the middle of "Just us". The partner's open ask shows Share location and
/// Not now, which look the same, because sharing has to be a free choice. It has no reply, edit,
/// reaction or report actions.
struct ThreadChatLocationAskRow: View {
    let message: ThreadChatMessage
    let isOwn: Bool
    let partnerName: String

    @Environment(\.locationAskAnswers) private var answers

    var body: some View {
        if let ask = message.locationAsk {
            let waitsForMe = !isOwn && ask.state == .asked
            VStack(spacing: PaeoniaSpacing.space8) {
                HStack(spacing: PaeoniaSpacing.space4) {
                    Image(systemName: "location")
                        .foregroundStyle(waitsForMe ? Color.paeoniaAccentPrimary : .paeoniaTextSecondary)
                        .accessibilityHidden(true)
                    Text(ask.title(isFromCurrentUser: isOwn, partnerName: partnerName))
                        .foregroundStyle(waitsForMe ? Color.paeoniaTextPrimary : .paeoniaTextSecondary)
                    Text(verbatim: "·")
                        .foregroundStyle(.paeoniaTextTertiary)
                        .accessibilityHidden(true)
                    Text(message.createdAt, format: .dateTime.hour().minute())
                        .foregroundStyle(.paeoniaTextTertiary)
                }
                .font(PaeoniaTypography.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityElement(children: .combine)

                if waitsForMe {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: PaeoniaSpacing.space8) { buttons }
                        VStack(spacing: PaeoniaSpacing.space8) { buttons }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(PaeoniaSpacing.space12)
            .accessibilityIdentifier("chat.locationAskRow")
        }
    }

    @ViewBuilder private var buttons: some View {
        Button { answers?.waiting = .share } label: {
            Label(.locationAskShare, systemImage: "location.fill")
        }
        .buttonStyle(PaeoniaGlassPillButtonStyle())
        .accessibilityIdentifier("locationAsk.share")
        Button { answers?.waiting = .notNow(message.id) } label: {
            Label(.locationAskNotNow, systemImage: "xmark")
        }
        .buttonStyle(PaeoniaGlassPillButtonStyle())
        .accessibilityIdentifier("locationAsk.notNow")
    }
}

/// Carries out the answer a row in the chat left in `answers`.
struct LocationAskAnswering: ViewModifier {
    let answers: LocationAskAnswers
    let partnerName: String

    @Environment(\.locationAskGateway) private var gateway
    @Environment(\.threadChatContext) private var context
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    func body(content: Content) -> some View {
        content
            .onChange(of: answers.waiting) { _, new in
                guard case let .notNow(messageID) = new else { return }
                answers.waiting = nil
                Task {
                    do {
                        try await gateway.decline(messageID: messageID)
                    } catch {
                        bannerCenter.showLocationAskFailure(error)
                    }
                }
            }
            .sheet(isPresented: Binding(
                get: { answers.waiting == .share }, set: { if !$0 { answers.waiting = nil } }
            )) {
                LocationSharingPrimerView(
                    partnerName: partnerName,
                    onShare: {
                        answers.waiting = nil
                        Task { await context.actionBridge?.shareLocation?() }
                    },
                    // Leaves the ask open, so they can still answer it in the chat.
                    onNotNow: { answers.waiting = nil }
                )
                .analyticsScreen("location_primer")
            }
    }
}

extension PaeoniaBannerCenter {
    func showLocationAskFailure(_ error: any Error) {
        show(.error(message: String(
            localized: PaeoniaFailure(error) == .offline ? .commonOfflineMessage : .commonActionFailedMessage)))
    }
}
