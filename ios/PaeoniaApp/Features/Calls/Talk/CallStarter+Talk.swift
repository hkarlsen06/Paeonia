import SwiftUI

/// "Want to talk?" next to calling: an ask leaves a row in "Just us" and sends the partner an alert
/// with Now, In 10 min and Tonight (`backend/convex/talk.ts`).
extension CallStarter {
    nonisolated enum TalkNotice: Equatable, Sendable {
        /// The ask went out.
        case asked(partnerName: String)
        case failed(PaeoniaFailure)
    }

    /// Asks the partner to talk, with the alert at `deliverAt` when given. An ask that is still open
    /// comes back instead of a new one, so a second tap sends no second alert.
    func askToTalk(partnerName: String, at deliverAt: Date? = nil) {
        Task {
            do {
                try await talk.ask(messageID: UUID(), deliverAt: deliverAt)
                talkNotice = .asked(partnerName: partnerName)
            } catch {
                talkNotice = .failed(PaeoniaFailure(error))
            }
        }
    }

    /// Answers the partner's open ask with a time.
    func answerTalk(_ messageID: UUID, with answer: TalkAnswer) {
        Task {
            do {
                try await talk.answer(messageID: messageID, with: answer)
            } catch {
                talkNotice = .failed(PaeoniaFailure(error))
            }
        }
    }
}

/// Which "Tonight" answer waits for the app, left by the button under the ask's notification. The
/// signed-in app shows the time picker for it (`View.talkPrompts`).
@MainActor
@Observable
final class TalkTonightRequests {
    static let shared = TalkTonightRequests()

    private(set) var waiting: UUID?

    func leave(_ messageID: UUID) {
        waiting = messageID
    }

    func take() -> UUID? {
        defer { waiting = nil }
        return waiting
    }
}

private func noticeTitle(_ notice: CallStarter.TalkNotice?) -> LocalizedStringResource {
    switch notice {
    case let .asked(partnerName)?: .callsTalkAskedTitle(partnerName)
    case .failed(.offline)?: .commonOfflineTitle
    case .failed(.other)?, nil: .commonLoadFailedTitle
    }
}

private func noticeMessage(_ notice: CallStarter.TalkNotice?) -> LocalizedStringResource {
    switch notice {
    case .asked?, nil: .callsTalkAskedMessage
    case .failed(.offline)?: .callsFailedOffline
    case .failed(.other)?: .callsFailedOther
    }
}

extension View {
    /// The alert after an ask or a failed answer, the "Tonight" time picker and the plan editor, for `starter`.
    func talkPrompts(_ starter: CallStarter?, partnerName: String) -> some View {
        alert(
            Text(noticeTitle(starter?.talkNotice)),
            isPresented: Binding(
                get: { starter?.talkNotice != nil },
                set: { if !$0 { starter?.talkNotice = nil } }
            )
        ) {
            Button(role: .cancel) {
                starter?.talkNotice = nil
            } label: {
                Text(.commonDone)
            }
        } message: {
            Text(noticeMessage(starter?.talkNotice))
        }
        .sheet(
            isPresented: Binding(
                get: { starter?.tonightAsk != nil },
                set: { if !$0 { starter?.tonightAsk = nil } }
            )
        ) {
            if let starter, let messageID = starter.tonightAsk {
                TalkTonightPicker { date in
                    starter.tonightAsk = nil
                    starter.answerTalk(messageID, with: .tonight(date))
                }
            }
        }
        .onChange(of: TalkTonightRequests.shared.waiting, initial: true) { _, waiting in
            guard waiting != nil, let messageID = TalkTonightRequests.shared.take() else { return }
            starter?.tonightAsk = messageID
        }
        .planEditorSheet(starter, partnerName: partnerName)
    }

    private func planEditorSheet(_ starter: CallStarter?, partnerName: String) -> some View {
        sheet(
            isPresented: Binding(
                get: { starter?.planEditor != nil },
                set: { if !$0 { starter?.planEditor = nil } }
            )
        ) {
            if let target = starter?.planEditor {
                CallPlanEditor(target: target, partnerName: partnerName)
            }
        }
    }
}
