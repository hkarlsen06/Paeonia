import Observation
import OSLog
import SwiftUI
import UIKit

/// The one way the app starts a call: the phone buttons, Call back in "Just us", a start request
/// from outside the app's screens, and the night check before any of them rings.
/// `View.callOverlay` makes one for the signed-in app and puts it in the environment, and shows
/// its night question.
@MainActor
@Observable
final class CallStarter {
    /// "It's 02:14 for Robin. Call anyway?", with the next good time for both of them.
    nonisolated struct NightPrompt: Equatable, Sendable {
        let partnerName: String
        let localTime: String
        var nextGoodTime: NextGoodTime?
    }

    /// "Consider calling Robin in the morning instead (15:00 for you)" under the night question,
    /// which "Ask to talk then" asks for (`CallNightCheck.nextSharedDaytime`).
    nonisolated struct NextGoodTime: Equatable, Sendable {
        let at: Date
        let line: String

        /// The next good time after `date`, worded for the person. The partner's morning shows only
        /// the person's own time, since 07:00 is the same rule for everyone.
        init(after date: Date, partnerName: String, partner: TimeZone, mine: TimeZone = .current) {
            at = CallNightCheck.nextSharedDaytime(after: date, mine: mine, partner: partner)
            let partnerTime = CallNightCheck.localTime(at: at, in: partner)
            let myTime = CallNightCheck.localTime(at: at, in: mine)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = partner
            let parts = calendar.dateComponents([.hour, .minute], from: at)
            line = parts.hour == CallNightCheck.endHour && parts.minute == 0
                ? String(localized: .callsNightPartnerMorning(partnerName, myTime))
                : String(localized: .callsNightSharedTime(myTime, partnerTime, partnerName))
        }

        init(at: Date, line: String) {
            self.at = at
            self.line = line
        }
    }

    /// "Robin is busy until 15:00. Call anyway?", or without a time while busy until turned off.
    nonisolated struct BusyPrompt: Equatable, Sendable {
        let partnerName: String
        let until: String?
    }

    /// What one start carries from the tap to the ring.
    private struct Start {
        var video = false
        /// Set when the start came from outside the app's screens. It must still stand when the
        /// call rings.
        var request: CallStartRequest?
        /// The person tapped Voice or Video under the call menu's night header, so they already saw
        /// the partner's time and the night question stays down.
        var sawNight = false
        /// The call answers the partner's ask to talk, or comes at a planned call's time. The two
        /// agreed to talk, so neither the busy nor the night question asks.
        var isAgreed = false

        var asksIfBusy: Bool { !isAgreed }
        var asksAtNight: Bool { !isAgreed && !sawNight }
    }

    let center: CallCenter
    /// Shows the call full. `View.callOverlay` sets it.
    @ObservationIgnored weak var overlay: CallOverlayModel?
    /// Set while the night question shows.
    var nightPrompt: NightPrompt?
    /// Set while the question before calling a busy partner shows.
    var busyPrompt: BusyPrompt?
    /// The partner's free or busy, from the live partner status. `CallOverlayHost` sets it.
    @ObservationIgnored var partnerTalkStatus: () -> TalkStatus? = { nil }
    /// The partner's time zone is being read, so the phone button shows a spinner.
    private(set) var isChecking = false
    /// A start that came while the time zone was being read. The last one goes ahead once it is
    /// read, so a tap during the wait counts.
    @ObservationIgnored private var startDuringCheck: Start?
    /// The start the night question asks about.
    @ObservationIgnored private var asked = Start()
    /// The start request under way. Nil once it is canceled, which stops it before it rings.
    @ObservationIgnored private var request: CallStartRequest?
    /// Asks to talk and answers them (`CallStarter+Talk.swift`).
    @ObservationIgnored let talk: any TalkGateway
    /// What the last ask or answer came to, shown as an alert.
    var talkNotice: TalkNotice?
    /// The partner's ask whose "Tonight" time picker shows.
    var tonightAsk: UUID?
    /// The planned call the plan editor shows, or `.new`.
    var planEditor: CallPlanEditorTarget?

    init(
        center: CallCenter, nightPrompt: NightPrompt? = nil, busyPrompt: BusyPrompt? = nil,
        talk: any TalkGateway = LiveTalkGateway()
    ) {
        self.center = center
        self.nightPrompt = nightPrompt
        self.busyPrompt = busyPrompt
        self.talk = talk
    }

    /// Answers the partner's ringing call, and opens the call screen while any other call is live.
    /// Rejoins a call the person is still in at once. Otherwise asks first when it is night for the
    /// partner, then calls. With `video` the call is a video call, and this person's camera turns
    /// on when the start answers or rejoins a call instead, because they tapped Video. `sawNight` is
    /// for a tap under the call menu's night header (`CallButton`), which skips the night question.
    /// `isAgreed` is for Call now under the partner's ask to talk, which skips both questions.
    func start(
        partnerName: String, video: Bool = false, sawNight: Bool = false, isAgreed: Bool = false,
        now: @escaping () -> Date = Date.init
    ) {
        begin(Start(video: video, sawNight: sawNight, isAgreed: isAgreed), partnerName: partnerName, now: now)
    }

    /// Holds a request `CallOverlayHost` just took, before the sheets over the app close, so
    /// going to the background or a change of couple while they close cancels it.
    func hold(_ request: CallStartRequest) {
        self.request = request
    }

    /// Whether `request` is the one under way, not canceled.
    func holds(_ request: CallStartRequest) -> Bool {
        self.request?.id == request.id
    }

    /// Starts the call a held request from outside the app's screens asked for. `CallOverlayHost`
    /// took the request, which set its deadline. The request stops without a sound when it was
    /// canceled or no longer stands by the time the call would ring (`stands`).
    func start(_ request: CallStartRequest, partnerName: String) {
        guard self.request?.id == request.id else { return }
        begin(
            Start(video: request.video, request: request, isAgreed: request.source == .agreed),
            partnerName: partnerName, now: Date.init)
    }

    /// Stops the start request under way and takes its night question down. Going to the
    /// background, signing out and a change of couple call it.
    func cancelRequest() {
        guard request != nil else { return }
        request = nil
        if asked.request != nil {
            nightPrompt = nil
            busyPrompt = nil
        }
    }

    /// Call anyway, from the night question.
    func callAtNight() {
        nightPrompt = nil
        call(asked)
    }

    /// Ask to talk then, from the night question: the ask waits to alert the partner until the next
    /// good time.
    func askToTalkThen() {
        guard let prompt = nightPrompt else { return }
        nightPrompt = nil
        askToTalk(partnerName: prompt.partnerName, at: prompt.nextGoodTime?.at)
    }

    /// Call anyway, from the question before calling a busy partner. It asks nothing more.
    func callWhileBusy() {
        busyPrompt = nil
        call(asked)
    }

    /// Ask to talk instead, from the question before calling a busy partner.
    func askInsteadOfCalling() {
        guard let prompt = busyPrompt else { return }
        busyPrompt = nil
        askToTalk(partnerName: prompt.partnerName)
    }

    private func begin(_ start: Start, partnerName: String, now: @escaping () -> Date) {
        let mayJoin = start.request?.source.mayJoinLiveCall ?? true
        if let session = center.session, session.direction == .incoming, session.phase == .ringing {
            overlay?.showFull()
            guard mayJoin else { return }
            guard start.request != nil else {
                center.engine.answer(withVideo: start.video)
                return
            }
            // A request answers only for the partner it named, and only while it still stands, since
            // answering with video turns this person's camera on.
            Task {
                guard await namesPartner(start), stands(start), let now = center.session, now.id == session.id,
                      now.direction == .incoming, now.phase == .ringing
                else { return }
                center.engine.answer(withVideo: start.video)
            }
            return
        }
        guard !center.isInCall else {
            overlay?.showFull()
            return
        }
        if center.callToRejoin != nil {
            if mayJoin {
                call(start)
            }
            return
        }
        guard !isChecking else {
            startDuringCheck = start
            return
        }
        isChecking = true
        startDuringCheck = nil
        Task {
            defer { isChecking = false }
            await askAtNight(start, partnerName: partnerName, now: now)
        }
    }

    /// Calls, after the busy question while the partner shows as busy, or the night question when
    /// it is night for the partner and the person did not already see that. A busy partner said so
    /// themselves, so that question comes first and alone. A call the two agreed on asks neither.
    private func askAtNight(_ start: Start, partnerName: String, now: () -> Date) async {
        // The engine refuses a call back to a name that is no longer the partner's, so the night
        // question would ask about a call that cannot start.
        guard await namesPartner(start) else {
            call(start)
            return
        }
        if start.asksIfBusy, let status = partnerTalkStatus(), status.isBusy(at: now()) {
            asked = start
            busyPrompt = BusyPrompt(
                partnerName: partnerName, until: status.busyUntil?.formatted(date: .omitted, time: .shortened))
            closeQuestionAtDeadline(of: start.request)
            return
        }
        guard start.asksAtNight else {
            call(start)
            return
        }
        let timeZone = await center.engine.partnerTimeZone()
        var start = start
        if let later = startDuringCheck {
            // The partner was not busy a moment ago, so only the name and the night count for it.
            startDuringCheck = nil
            guard await namesPartner(later) else {
                call(later)
                return
            }
            start = later
        }
        guard stands(start) else { return }
        let date = now()
        if let timeZone, start.asksAtNight, CallNightCheck.isNight(at: date, in: timeZone) {
            asked = start
            nightPrompt = NightPrompt(
                partnerName: partnerName, localTime: CallNightCheck.localTime(at: date, in: timeZone),
                nextGoodTime: NextGoodTime(after: date, partnerName: partnerName, partner: timeZone))
            closeQuestionAtDeadline(of: start.request)
        } else {
            call(start)
        }
    }

    /// Takes a request's night question down when its deadline passes, so "Call anyway" is never
    /// a button that does nothing.
    private func closeQuestionAtDeadline(of request: CallStartRequest?) {
        guard let request, let deadline = request.deadline else { return }
        CallStartRequests.log.notice("start request waits for the busy or night question")
        Task {
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            if self.request?.id == request.id, asked.request?.id == request.id {
                cancelRequest()
            }
        }
    }

    /// Whether a call back names the partner: by their current name or the one their last ring
    /// showed. A start without a name, such as a tap in the app, names them.
    private func namesPartner(_ start: Start) async -> Bool {
        guard let handle = start.request?.requestedHandle else { return true }
        return await CallPartner.current()?.answersCallBack(to: handle, lastRing: CallPartner.lastRing) == true
    }

    private func call(_ start: Start) {
        guard !center.isInCall, stands(start) else {
            if start.request != nil {
                CallStartRequests.log.notice("start request stopped: in a call=\(self.center.isInCall)")
            }
            return
        }
        center.engine.startCall(video: start.video, requestedHandle: start.request?.requestedHandle) { [weak self] in
            self?.stands(start) ?? false
        }
    }

    /// A start from a button in the app always stands. A start request stands until it is
    /// canceled or its deadline passes, and only while the app is open and unlocked. A system
    /// question, such as the one for the microphone, leaves the app inactive for a moment after it
    /// closes, so only the background counts as not open.
    private func stands(_ start: Start) -> Bool {
        guard let asked = start.request else { return true }
        guard let request, request.id == asked.id, let deadline = request.deadline, Date.now < deadline else {
            return false
        }
        return UIApplication.shared.applicationState != .background && !AppLockModel.shared.isLocked
    }
}

private func nightTitle(_ prompt: CallStarter.NightPrompt?) -> LocalizedStringResource {
    guard let prompt else { return .callsNightCall }
    return .callsNightTitle(prompt.localTime, prompt.partnerName)
}

private func busyTitle(_ prompt: CallStarter.BusyPrompt?) -> LocalizedStringResource {
    guard let prompt else { return .callsNightCall }
    guard let until = prompt.until else { return .callsBusyTitle(prompt.partnerName) }
    return .callsBusyUntilTitle(prompt.partnerName, until)
}

extension View {
    /// The question before calling a busy partner, for `starter`: Call rings, Ask to talk instead
    /// asks, Cancel does nothing.
    func callBusyCheck(_ starter: CallStarter?) -> some View {
        alert(
            Text(busyTitle(starter?.busyPrompt)),
            isPresented: Binding(
                get: { starter?.busyPrompt != nil },
                set: { if !$0 { starter?.busyPrompt = nil } }
            )
        ) {
            Button {
                starter?.callWhileBusy()
            } label: {
                Text(.callsNightCall)
            }
            Button {
                starter?.askInsteadOfCalling()
            } label: {
                Text(.callsBusyAskInstead)
            }
            Button(role: .cancel) {
                starter?.busyPrompt = nil
            } label: {
                Text(.commonCancel)
            }
        }
    }

    /// The night question for `starter`. Call rings, Cancel does nothing.
    func callNightCheck(_ starter: CallStarter?) -> some View {
        alert(
            Text(nightTitle(starter?.nightPrompt)),
            isPresented: Binding(
                get: { starter?.nightPrompt != nil },
                set: { if !$0 { starter?.nightPrompt = nil } }
            )
        ) {
            Button {
                starter?.callAtNight()
            } label: {
                Text(.callsNightCall)
            }
            if starter?.nightPrompt?.nextGoodTime != nil {
                Button {
                    starter?.askToTalkThen()
                } label: {
                    Text(.callsNightAskThen)
                }
            }
            Button(role: .cancel) {
                starter?.nightPrompt = nil
            } label: {
                Text(.commonCancel)
            }
        } message: {
            if let line = starter?.nightPrompt?.nextGoodTime?.line {
                Text(verbatim: line)
            }
        }
    }
}
