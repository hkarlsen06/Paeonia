import Foundation
import PencilKit

/// A doodle from the welcome widget on its way to the first drawing: PencilKit strokes
/// in the widget canvas's coordinates, a square `canvasSide` points wide.
struct WelcomeCarriedDoodle: Codable, Equatable {
    var drawingData: Data
    var canvasSide: CGFloat

    init(drawing: PKDrawing, canvasSide: CGFloat) {
        drawingData = drawing.dataRepresentation()
        self.canvasSide = canvasSide
    }

    var drawing: PKDrawing {
        (try? PKDrawing(data: drawingData)) ?? PKDrawing()
    }

    /// This doodle with `other`'s strokes on top, scaled to this one's side.
    func adding(_ other: WelcomeCarriedDoodle) -> WelcomeCarriedDoodle {
        let added = other.drawing.scaled(fromSide: other.canvasSide, toSide: canvasSide)
        return WelcomeCarriedDoodle(
            drawing: PKDrawing(strokes: drawing.strokes + added.strokes),
            canvasSide: canvasSide
        )
    }
}

/// What the signed-out flow keeps on this phone between launches: the start date picked
/// before an account exists, the made-up ID the
/// unsent welcome drawing is kept under, a welcome doodle that has not reached the
/// drawing screen yet, and the steps that follow profile setup for a new account.
protocol WelcomeFlowStoring: AnyObject {
    /// While true, work stays on the welcome canvas even after sign-in.
    var interruptedByInvite: Bool { get set }
    var startDate: PairingStartDate? { get set }
    /// Stands in for the person and the couple in the drawing draft key, since neither
    /// exists before sign-in. Random, and never sent anywhere.
    var drawingDraftID: UUID? { get set }
    /// Strokes drawn on the welcome widget before the start button is tapped, until the drawing
    /// screen adds them to its draft. Never sent anywhere on their own.
    var carriedDoodle: WelcomeCarriedDoodle? { get set }
    /// The steps before the paywall for the person who signed in to start a couple.
    var inviterSetup: InviterSetupProgress? { get set }
}

final class UserDefaultsWelcomeFlowStore: WelcomeFlowStoring {
    private let defaults: UserDefaults
    private let interruptedKey = "paeonia.welcome.interruptedByInvite"
    private let startDateKey = "paeonia.welcome.startDate"
    private let drawingDraftIDKey = "paeonia.welcome.drawingDraftID"
    private let carriedDoodleKey = "paeonia.welcome.carriedDoodle"
    private let inviterSetupKey = "paeonia.welcome.inviterSetup"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var interruptedByInvite: Bool {
        get { defaults.bool(forKey: interruptedKey) }
        set { defaults.set(newValue, forKey: interruptedKey) }
    }

    var startDate: PairingStartDate? {
        get { defaults.privateString(forKey: startDateKey).flatMap { try? PairingStartDate(rawValue: $0) } }
        set { try? defaults.setPrivateData(newValue.map { Data($0.rawValue.utf8) }, forKey: startDateKey) }
    }

    var drawingDraftID: UUID? {
        get { defaults.string(forKey: drawingDraftIDKey).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: drawingDraftIDKey) }
    }

    var carriedDoodle: WelcomeCarriedDoodle? {
        get {
            (try? defaults.privateData(forKey: carriedDoodleKey)).flatMap { data in
                try? JSONDecoder().decode(WelcomeCarriedDoodle.self, from: data)
            }
        }
        set { try? defaults.setPrivateData(newValue.map { try JSONEncoder().encode($0) }, forKey: carriedDoodleKey) }
    }

    var inviterSetup: InviterSetupProgress? {
        get {
            (try? defaults.privateData(forKey: inviterSetupKey)).flatMap { data in
                try? JSONDecoder().decode(InviterSetupProgress.self, from: data)
            }
        }
        set { try? defaults.setPrivateData(newValue.map { try JSONEncoder().encode($0) }, forKey: inviterSetupKey) }
    }
}

final class InMemoryWelcomeFlowStore: WelcomeFlowStoring {
    var interruptedByInvite = false
    var startDate: PairingStartDate?
    var drawingDraftID: UUID?
    var carriedDoodle: WelcomeCarriedDoodle?
    var inviterSetup: InviterSetupProgress?
}
