import SwiftUI

/// What the call says beside its video, newest worries first: that this person shares their screen
/// or that their share did not start, a photo of the partner's video, an offer to turn the camera
/// off, a weak connection, that the partner turned sleep mode on or off, what the partner opened from
/// Together, and what the partner just did (`CallCallout`). The full call screen shows
/// it above its buttons and the bubble beside itself.
struct CallNotices: View {
    let session: CallSession
    let engine: any CallEngineActions
    let partnerName: String
    let callout: PresenceCallout?
    let together: CallTogetherNotice?
    let openCallout: (PresenceDestination) -> Void
    let openTogether: (CallTogetherNotice) -> Void
    let dismissTogether: () -> Void
    /// The side the stack lines up on, the bubble's side over the app.
    var alignment = HorizontalAlignment.center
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
            || cameraOffSuggestion(in: session) != nil || session.cameraNotice != nil
            || session.weakConnection != nil || session.sleepNotice != nil || callout != nil || together != nil
    }

    /// The offer only makes sense while the camera is on.
    private static func cameraOffSuggestion(in session: CallSession) -> CallCameraOffSuggestion? {
        session.camera.isOn ? session.cameraOffSuggestion : nil
    }

    var body: some View {
        if Self.showsAny(session, callout: callout, together: together) {
            VStack(alignment: alignment, spacing: PaeoniaSpacing.space8) {
                shareNotices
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
                        dismiss: engine.dismissCameraOffSuggestion)
                        .callNoticeFrame()
                        .transition(Self.arrival)
                }
                if let notice = session.cameraNotice {
                    CallCameraNoticeView(notice: notice, engine: engine)
                        .callNoticeFrame()
                        .transition(Self.arrival)
                }
                if let side = session.weakConnection {
                    CallWeakConnectionLine(side: side)
                        .callNoticeFrame()
                        .transition(Self.arrival)
                }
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
    func callNoticeFrame() -> some View {
        background {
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
        HStack(spacing: PaeoniaSpacing.space8) {
            Image(systemName: "record.circle")
                .foregroundStyle(.paeoniaError)
                .accessibilityHidden(true)
            Text(isMuted ? .callsSharingScreenMuted : .callsSharingScreen)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
            Button(action: stop) {
                Text(.callsSharingStop)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextInverse)
                    .padding(.horizontal, PaeoniaSpacing.space12)
                    .padding(.vertical, PaeoniaSpacing.space4)
                    .background(.paeoniaTextPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(.callsSharingStopAccessibilityLabel))
            .accessibilityIdentifier("calls.sharing.stop")
        }
        .padding(.leading, PaeoniaSpacing.space12)
        .padding(.trailing, PaeoniaSpacing.space8)
        .padding(.vertical, PaeoniaSpacing.space8)
        .fixedSize()
        .paeoniaGlassEffect(.regular.interactive(), in: Capsule())
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calls.sharing")
    }
}

/// Offers to turn the person's camera off while the battery is low or the phone runs hot, in one row
/// like the share's notice: the reason, Turn off camera and a ✕ for Not now. Video makes both worse,
/// and the voice can go on without it.
private struct CallCameraOffNotice: View {
    let suggestion: CallCameraOffSuggestion
    let turnOff: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
            Button(action: turnOff) {
                Text(.callsCameraOffTurnOff)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextInverse)
                    .padding(.horizontal, PaeoniaSpacing.space12)
                    .padding(.vertical, PaeoniaSpacing.space4)
                    .background(.paeoniaTextPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("calls.cameraOff.turnOff")
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(width: 36)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(.callsCameraOffNotNow))
            .accessibilityIdentifier("calls.cameraOff.notNow")
        }
        .padding(.leading, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space8)
        .fixedSize()
        .paeoniaGlassEffect(.regular.interactive(), in: Capsule())
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calls.cameraOff")
    }

    private var text: LocalizedStringResource {
        switch suggestion {
        case .lowBattery: .callsCameraOffLowBattery
        case .hot: .callsCameraOffHot
        }
    }

    private var symbol: String {
        switch suggestion {
        case .lowBattery: "battery.25percent"
        case .hot: "thermometer.high"
        }
    }

    private var tint: Color {
        switch suggestion {
        case .lowBattery: .paeoniaError
        case .hot: .paeoniaWarning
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
        .fixedSize()
        .paeoniaGlassEffect(.regular, in: Capsule())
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
            Button(action: open) {
                Text(.callsPhotoOpen)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextInverse)
                    .padding(.horizontal, PaeoniaSpacing.space12)
                    .padding(.vertical, PaeoniaSpacing.space4)
                    .background(.paeoniaTextPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(.callsPhotoOpenAccessibilityLabel))
            .accessibilityIdentifier("calls.photo.open")
        }
        .padding(PaeoniaSpacing.space8)
        .fixedSize()
        .paeoniaGlassEffect(.regular.interactive(), in: .rect(cornerRadius: PaeoniaRadius.radius16))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calls.photo.taken")
    }
}
