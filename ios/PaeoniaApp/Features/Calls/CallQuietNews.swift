import SwiftUI

/// The offer on a call where both have been muted for a while (`CallEngine.followQuiet`). Its words say no more than
/// the two mute buttons do.
struct CallQuietOffer: View {
    let engine: any CallEngineActions

    var body: some View {
        CallNoticeRow {
            CallNoticeMessage(text: .callsQuietBothMuted, symbol: CallQuietSymbol.turnOn, tint: .paeoniaMe)
        } actions: {
            CallNoticeButton(title: .callsQuietTurnOn) { engine.setQuietScreen(true) }
                .accessibilityIdentifier("calls.quiet.offer.turnOn")
            CallNoticeDismiss(label: .commonClose, action: engine.dismissQuietOffer)
                .accessibilityIdentifier("calls.quiet.offer.close")
        }
        .accessibilityIdentifier("calls.quiet.offer")
    }
}

/// Lower light, and not the moon, which is sleep mode's.
nonisolated enum CallQuietSymbol {
    static let turnOn = "sun.min.fill"
    static let turnOff = "sun.max.fill"
}

extension View {
    /// Tells VoiceOver that the quiet screen came or went. It hangs on the overlay window, as `callAnnouncements` does,
    /// so it also reaches a person with the small call.
    func callQuietNews(_ model: CallOverlayModel) -> some View {
        modifier(CallQuietNews(model: model))
    }
}

private struct CallQuietNews: ViewModifier {
    let model: CallOverlayModel

    private var session: CallSession? { model.center.session }

    func body(content: Content) -> some View {
        content
            .onChange(of: session?.quiet.isOn) { old, isOn in
                guard old != nil, let isOn, session?.phase.isUnderWay == true else { return }
                let text: LocalizedStringResource = isOn ? .callsQuietTurnOn : .callsQuietTurnOff
                AccessibilityNotification.Announcement(String(localized: text)).post()
            }
    }
}
