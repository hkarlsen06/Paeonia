import SwiftUI
import Testing
import UIKit
@testable import PaeoniaApp

/// The views that look different from a certain moment on, drawn for real: each looks as it should
/// before the moment, and changes when it comes while nothing else redraws it.
@MainActor
struct TimedViewTests {
    enum Timed: CaseIterable {
        /// The streak gets its hourglass.
        case streak
        /// An ask to talk that waited for the morning shows its answers.
        case talk
        /// The partner's old location dims.
        case mapPin
        /// A request to open the account on this device expires.
        case accessRequest
    }

    @Test(arguments: Timed.allCases, [false, true])
    func theViewChangesAtItsMoment(timed: Timed, momentArrivesLater: Bool) async throws {
        let moment = Date.now.addingTimeInterval(3)
        let screen = TimedScreen(view: view(timed, at: momentArrivesLater ? moment + 86_400 : moment))
        let window = try show(screen)
        defer { hide(window) }
        try await Task.sleep(for: .milliseconds(500))
        screen.view = view(timed, at: moment)
        try await Task.sleep(for: .milliseconds(700))
        let before = picture(of: window)

        try await Task.sleep(for: .seconds(max(0, moment.timeIntervalSinceNow) + 0.1))
        let opensNow = try show(TimedScreen(view: view(timed, at: moment)))
        defer { hide(opensNow) }
        try await Task.sleep(for: .milliseconds(700))
        let after = picture(of: opensNow)
        #expect(before != after)
        let hasChanged = await waitUntil(timeout: .seconds(4)) { @MainActor in picture(of: window) == after }
        #expect(hasChanged)
    }

    /// Under a portrait, nothing shows until "1 min ago" does. In a stack, as here, SwiftUI runs no task on a
    /// view without content. Alone in a window it does, so there this would pass without checking anything.
    @Test func aMinuteViewThatStartsEmptyShowsItsContentAndReportsWhenItGoes() async throws {
        let shows = Date.now.addingTimeInterval(1.5)
        let goes = shows.addingTimeInterval(1.5)
        var heights: [CGFloat] = []
        let window = try show(TimedScreen(view: AnyView(VStack {
            MinuteView(minute: 0.5) { now in
                if now >= shows, now < goes { Color.red.frame(width: 20, height: 20) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.append($0) }
        })))
        defer { hide(window) }
        _ = await waitUntil(timeout: .seconds(6)) { @MainActor in heights.count == 3 }
        #expect(heights == [0, 20, 0])
    }

    private func view(_ timed: Timed, at moment: Date) -> AnyView {
        switch timed {
        case .streak:
            let endsAt = moment.addingTimeInterval(StreakPillState.atRiskLeadTime)
            return AnyView(DailyStreakToolbarLabel(
                state: StreakPillState(count: 12, isRestorable: false, restorableCount: 0, endsAt: endsAt)))
        case .talk:
            let talk = ThreadChatTalk(state: .asked, expiresAt: moment.addingTimeInterval(7_200), deliverAt: moment)
            let message = ThreadChatMessage(
                id: UUID(), threadID: UUID(), subjectID: ThreadChatSubject.couple.id, senderUserID: UUID(), body: "",
                createdAt: Date(timeIntervalSince1970: 1_790_000_000), clientOperationID: nil, delivery: .sent,
                talk: talk)
            return AnyView(ThreadChatTalkRow(message: message, isOwn: false))
        case .mapPin:
            let capturedAt = moment.addingTimeInterval(-LocationDisplayRecency.staleAfter)
            return AnyView(MapAvatarPin(
                name: "Robin", assetID: nil, tint: .paeoniaPartner, capturedAt: capturedAt, dimsWhenStale: true))
        case .accessRequest:
            return AnyView(EncryptionRequestStep(
                model: EncryptionScreenModel(state: EncryptionAccessState()), code: "123456", expires: moment,
                scope: .personal, signOut: OnboardingStepAction(title: .commonBack) {}))
        }
    }

    private func show(_ screen: TimedScreen) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: TimedScreenView(screen: screen))
        window.isHidden = false
        return window
    }

    private func hide(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func picture(of window: UIWindow) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }.pngData()
    }
}

@Observable
private final class TimedScreen {
    var view: AnyView

    init(view: AnyView) {
        self.view = view
    }
}

private struct TimedScreenView: View {
    let screen: TimedScreen

    var body: some View {
        screen.view.background(.black)
    }
}
