import Foundation

package nonisolated enum ExquisiteCorpsePartKind: Int, Codable, CaseIterable, Sendable {
    case head
    case body
    case legs
    case feet

    package var next: ExquisiteCorpsePartKind? {
        Self(rawValue: rawValue + 1)
    }

    package var hasStrip: Bool {
        next != nil
    }

    /// The drawer is told where the next drawer's view starts.
    package var showsFoldLine: Bool {
        hasStrip
    }
}

nonisolated extension RemoteExquisiteCorpseFigure {
    package func startsNextFigure(_ userID: UUID?) -> Bool {
        starterUserID != userID
    }
}
