import Foundation
import Observation
import SwiftUI

/// The You page, pushed on Us from the button under your own picture, and the outline that shows
/// where that button is.
@Observable
final class YouPage {
    var isOpen = false
    /// The outline is around the button on Us.
    private(set) var isButtonOutlined = false
    /// Changes each time the person asks where the decorations are. Us scrolls up to the button.
    private(set) var decorationRequest = 0
    /// The next visit to the page outlines the row with the decorations.
    private(set) var leadsToDecoration = false
    /// The person used Paeonia while You was a tab, and hasn't been shown the button yet.
    private(set) var isIntroductionDue = YouButtonIntroduction.isDue
    @ObservationIgnored private var outline: Task<Void, Never>?

    /// "Decorate your profile photo" on the things to try. Shows the way instead of opening the
    /// page, so the person finds it by themselves the next time.
    func showWayToDecoration() {
        leadsToDecoration = true
        decorationRequest += 1
        outlineButton()
    }

    /// True once for each time the person asked for the decorations.
    func takeLeadToDecoration() -> Bool {
        defer { leadsToDecoration = false }
        return leadsToDecoration
    }

    func introduceButton() {
        isIntroductionDue = false
        YouButtonIntroduction.finish()
        outlineButton()
    }

    private func outlineButton() {
        outline?.cancel()
        isButtonOutlined = true
        outline = Task { [weak self] in
            try? await Task.sleep(for: YouOutline.duration)
            guard !Task.isCancelled else { return }
            self?.isButtonOutlined = false
        }
    }
}

/// Whether this phone still has to show where You went when it stopped being a tab. Only a phone
/// that was signed in before the version with the camera tab does.
enum YouButtonIntroduction {
    private static let key = "paeonia.you.buttonIntroduction"
    private static let due = "due"

    static var isDue: Bool { UserDefaults.standard.string(forKey: key) == due }

    /// Settles it the first time this version opens, before anyone new can sign in.
    static func prepare(isSignedIn: Bool) {
        guard UserDefaults.standard.string(forKey: key) == nil else { return }
        UserDefaults.standard.set(isSignedIn ? due : "done", forKey: key)
    }

    static func finish() {
        UserDefaults.standard.set("done", forKey: key)
    }
}

/// The outline that points at You and at its decorations row, like the one around the things to try.
struct YouOutline: View {
    static let duration = Duration.milliseconds(2_400)
    let isShown: Bool
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(Color.paeoniaAccentPrimary, lineWidth: PaeoniaRadius.strokeEmphasis)
            .opacity(isShown ? 1 : 0)
            .animation(PaeoniaMotion.meaningfulMoment, value: isShown)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
