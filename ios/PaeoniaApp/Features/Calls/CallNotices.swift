import SwiftUI

/// What the call says beside its video, newest worries first: that this person shares their screen
/// or that their share did not start, that the partner's phone still has their address, a photo of the
/// partner's video, an offer to turn the camera off, a weak connection, that the partner turned sleep mode
/// on or off, what the partner opened from Together, what the partner just did (`CallCallout`), and the
/// offer of the quiet screen. The full call screen shows it above its buttons and the bubble beside itself.
struct CallNotices: View {
    let session: CallSession
    let engine: any CallEngineActions
    let partnerName: String
    let callout: PresenceCallout?
    let together: CallTogetherNotice?
    let openCallout: (PresenceDestination) -> Void
    let openTogether: (CallTogetherNotice) -> Void
    let dismissTogether: () -> Void
    let turnOffFront: () -> Void
    /// The side the stack lines up on, the bubble's side over the app.
    var alignment = HorizontalAlignment.center
    /// The offer of the quiet screen is about the full call screen, so only that one shows it.
    var offersQuiet = false
    /// Told each notice's size, top to bottom, so the call screen can lay them out (`CallOverlayChrome`).
    var measured: (([CGSize]) -> Void)?

    /// Whether any notice shows. An ended call shows none.
    static func showsAny(_ session: CallSession, callout: PresenceCallout?, together: CallTogetherNotice?) -> Bool {
        if case .ended = session.phase { return false }
        return session.isSharingScreen || hasNews(session, callout: callout, together: together)
    }

    /// Whether a notice other than the share's own shows, which the bubble's tab marks while it is
    /// tucked away.
    static func hasNews(_ session: CallSession, callout: PresenceCallout?, together: CallTogetherNotice?) -> Bool {
        if case .ended = session.phase { return false }
        return session.shareNotice != nil || session.photoNotice != nil
            || cameraOffSuggestion(in: session) != nil || session.cameraNotice != nil || session.stillShowsAddress
            || session.weakConnection != nil || session.videoPausedFor != nil || session.sleepNotice != nil
            || callout != nil || together != nil
    }

    /// The offer only makes sense while the camera is on.
    private static func cameraOffSuggestion(in session: CallSession) -> CallCameraOffSuggestion? {
        session.camera.isOn ? session.cameraOffSuggestion : nil
    }

    var body: some View {
        if Self.showsAny(session, callout: callout, together: together) || (offersQuiet && session.quiet.isOffered) {
            VStack(alignment: alignment, spacing: PaeoniaSpacing.space8) {
                shareNotices
                addressNotice
                if let notice = session.photoNotice {
                    CallPhotoNoticeView(
                        notice: notice, partnerName: partnerName,
                        open: { openCallout(.link(.memory(memoryID: $0, showsComments: false))) })
                        .callNoticeFrame()
                        .transition(Self.arrival)
                }
                if let suggestion = Self.cameraOffSuggestion(in: session) {
                    CallCameraOffNotice(
                        suggestion: suggestion, turnOff: { engine.setCameraOn(false) },
                        turnOffFront: turnOffFront,
                        dismiss: engine.dismissCameraOffSuggestion)
                        .callNoticeFrame()
                        .transition(Self.arrival)
                }
                if let notice = session.cameraNotice {
                    CallCameraNoticeView(notice: notice, engine: engine)
                        .callNoticeFrame()
                        .transition(Self.arrival)
                }
                weakConnectionNotice
                if let notice = session.sleepNotice {
                    CallNoticeLine(
                        text: notice.text(partnerName: partnerName), symbol: "moon.fill",
                        identifier: "calls.sleep.notice")
                        .callNoticeFrame()
                        .transition(Self.arrival)
                }
                partnerNotices
            }
            .coordinateSpace(.named(CallNoticeFrames.space))
            .onPreferenceChange(CallNoticeFrames.self) { frames in
                measured?(frames.sorted { $0.minY < $1.minY }.map(\.size))
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("calls.notices")
        }
    }

    @ViewBuilder
    private var addressNotice: some View {
        if session.stillShowsAddress {
            CallNoticeRow {
                CallNoticeMessage(
                    text: .callsAddressNotice, symbol: "location.slash.fill", tint: .paeoniaWarning)
            } actions: {
                CallNoticeDismiss(label: .commonClose, action: engine.dismissAddressNotice)
            }
            .accessibilityIdentifier("calls.addressNotice")
            .callNoticeFrame()
            .transition(Self.arrival)
        }
    }

    @ViewBuilder
    private var weakConnectionNotice: some View {
        if let side = session.videoPausedFor {
            CallWeakUploadLine(side: side)
                .callNoticeFrame()
                .transition(Self.arrival)
        } else if let side = session.weakConnection {
            CallWeakConnectionLine(side: side)
                .callNoticeFrame()
                .transition(Self.arrival)
        }
    }

    @ViewBuilder
    private var partnerNotices: some View {
        if let together {
            CallCallout(
                callout: .together(together), partnerName: partnerName,
                open: { _ in openTogether(together) }, dismiss: dismissTogether)
                .callNoticeFrame()
                .transition(Self.arrival)
        }
        if let callout {
            CallCallout(callout: callout, partnerName: partnerName, open: openCallout)
                .callNoticeFrame()
                .transition(Self.arrival)
        }
        if offersQuiet, session.quiet.isOffered {
            CallQuietOffer(engine: engine)
                .callNoticeFrame()
                .transition(Self.arrival)
        }
    }

    @ViewBuilder
    private var shareNotices: some View {
        if session.isSharingScreen {
            CallSharingNotice(isMuted: session.isMuted, stop: engine.stopScreenShare)
                .callNoticeFrame()
                .transition(Self.arrival)
        }
        if let notice = session.shareNotice {
            CallShareNoticeLine(notice: notice, partnerName: partnerName)
                .callNoticeFrame()
                .transition(Self.arrival)
        }
    }

    private static let arrival = AnyTransition.paeoniaPop
}

/// Each notice's frame in the stack, for `CallNotices.measured`.
private struct CallNoticeFrames: PreferenceKey {
    static let space = "callNotices"
    static let defaultValue: [CGRect] = []

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value += nextValue()
    }
}

private extension View {
    /// Each notice is as wide as its words, up to the room it has (`CallNoticeWidth`), and says where it is.
    func callNoticeFrame() -> some View {
        modifier(CallNoticeWidth())
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: CallNoticeFrames.self, value: [proxy.frame(in: .named(CallNoticeFrames.space))])
            }
        }
    }
}

/// "You're sharing your screen", with Stop. iOS shows its own red sign as well, but that one is easy
/// to miss in the Dynamic Island. Muted, it says the screen's sound still goes to the partner, because
/// mute silences only the voice (`CallScreenAudio`).
private struct CallSharingNotice: View {
    let isMuted: Bool
    let stop: () -> Void

    var body: some View {
        CallNoticeRow {
            CallNoticeMessage(
                text: isMuted ? .callsSharingScreenMuted : .callsSharingScreen, symbol: "record.circle",
                tint: .paeoniaRecording)
        } actions: {
            CallNoticeButton(title: .callsSharingStop, action: stop)
                .accessibilityLabel(Text(.callsSharingStopAccessibilityLabel))
                .accessibilityIdentifier("calls.sharing.stop")
        }
        .accessibilityIdentifier("calls.sharing")
    }
}

/// Offers a thermal or battery camera action, or hints about active system camera effects, in one row:
/// the reason, an action button when one applies, and a ✕ for Not now.
private struct CallCameraOffNotice: View {
    let suggestion: CallCameraOffSuggestion
    let turnOff: () -> Void
    let turnOffFront: () -> Void
    let dismiss: () -> Void

    var body: some View {
        CallNoticeRow {
            CallNoticeMessage(text: text, symbol: symbol, tint: .paeoniaWarning)
        } actions: {
            if let actionTitle {
                CallNoticeButton(title: actionTitle, action: performAction)
                    .accessibilityIdentifier("calls.cameraOff.turnOff")
            }
            CallNoticeDismiss(label: .callsCameraOffNotNow, action: dismiss)
                .accessibilityIdentifier("calls.cameraOff.notNow")
        }
        .accessibilityIdentifier("calls.cameraOff")
    }

    private var actionTitle: LocalizedStringResource? {
        switch suggestion {
        case .lowBattery, .hot: .callsCameraOffTurnOff
        case .warmDualCamera: .callsCameraOffTurnOffFront
        case .cameraEffects: nil
        }
    }

    private func performAction() {
        switch suggestion {
        case .lowBattery, .hot: turnOff()
        case .warmDualCamera: turnOffFront()
        case .cameraEffects: break
        }
    }

    private var text: LocalizedStringResource {
        switch suggestion {
        case .lowBattery: .callsCameraOffLowBattery
        case .warmDualCamera: .callsCameraOffWarmDual
        case .cameraEffects: .callsCameraOffEffects
        case .hot: .callsCameraOffHot
        }
    }

    private var symbol: String {
        switch suggestion {
        case .lowBattery: "battery.25percent"
        case .warmDualCamera: "thermometer.medium"
        case .cameraEffects: "sparkles"
        case .hot: "thermometer.high"
        }
    }
}

/// A small plain line while the connection is weak, so a blurry or late picture has a reason. The partner's side
/// names no one, because a phone can't tell its own bad download from the partner's bad upload.
private struct CallWeakConnectionLine: View {
    let side: CallWeakSide

    var body: some View {
        CallNoticeLine(
            text: side == .mine ? .callsWeakConnectionMine : .callsWeakConnectionPartner,
            symbol: "wifi.exclamationmark", identifier: "calls.weakConnection")
    }
}

/// In place of the weak connection's line while the connection is too weak for this phone's video, so the person
/// knows why the partner sees their camera paused (`CallUplink`).
private struct CallWeakUploadLine: View {
    let side: CallWeakSide

    var body: some View {
        CallNoticeLine(
            text: side == .mine ? .callsWeakConnectionVideoPaused : .callsWeakConnectionVideoPausedPartner,
            symbol: "wifi.exclamationmark", identifier: "calls.weakUpload")
    }
}

/// A share that did not start or ended without this person's tap (`CallShareNotice`). It goes away after a
/// few seconds, or at the next tap on Share.
private struct CallShareNoticeLine: View {
    let notice: CallShareNotice
    let partnerName: String

    var body: some View {
        CallNoticeLine(text: notice.text(partnerName: partnerName), symbol: symbol, identifier: "calls.sharing.notice")
    }

    private var symbol: String {
        switch notice {
        case .unavailable, .didNotStart, .stopped: "exclamationmark.circle"
        case .stoppedForSleep: "moon.fill"
        case .partnerSharing, .partnerStopped: CallTopBarButtons.shareSymbol
        }
    }
}

/// One plain line of news on the call, with a symbol.
struct CallNoticeLine: View {
    let text: LocalizedStringResource
    let symbol: String
    let identifier: String

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol)
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .foregroundStyle(.paeoniaTextPrimary)
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space8)
        // Wraps at the notice's width (`CallNoticeWidth`), so a long line stays on screen.
        .fixedSize(horizontal: false, vertical: true)
        .paeoniaGlassEffect(.regular, in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}

/// A photo of the partner's video was saved in a memory, with Open, or did not save. On the partner's
/// phone it says they took one.
private struct CallPhotoNoticeView: View {
    let notice: CallPhotoNotice
    let partnerName: String
    let open: (_ memoryID: UUID) -> Void

    var body: some View {
        switch notice {
        case let .taken(_, thumbnail, memoryID):
            CallPhotoTakenNotice(thumbnail: UIImage(data: thumbnail), open: { open(memoryID) })
        case .partnerCaptured(.photo):
            CallNoticeLine(
                text: .callsPhotoPartnerTook(partnerName), symbol: "camera.fill", identifier: "calls.photo.partnerTook")
        case .partnerCaptured(.screenshot):
            CallNoticeLine(
                text: .callsPhotoPartnerScreenshot(partnerName), symbol: "camera.viewfinder",
                identifier: "calls.photo.partnerScreenshot")
        case .failed:
            CallNoticeLine(
                text: .callsPhotoFailed, symbol: "exclamationmark.circle", identifier: "calls.photo.failed")
        }
    }
}

/// "Saved in a memory", with the photo and Open, which opens the memory.
private struct CallPhotoTakenNotice: View {
    let thumbnail: UIImage?
    let open: () -> Void

    var body: some View {
        CallNoticeRow(cornerRadius: PaeoniaRadius.radius16) {
            HStack(spacing: PaeoniaSpacing.space8) {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 36, height: 36)
                        .clipShape(.rect(cornerRadius: PaeoniaRadius.radius8))
                        .accessibilityHidden(true)
                }
                Text(.callsPhotoSaved)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextPrimary)
            }
            .padding([.leading, .vertical], PaeoniaSpacing.space8)
        } actions: {
            CallNoticeButton(title: .callsPhotoOpen, action: open)
                .accessibilityLabel(Text(.callsPhotoOpenAccessibilityLabel))
                .accessibilityIdentifier("calls.photo.open")
        }
        .accessibilityIdentifier("calls.photo.taken")
    }
}
