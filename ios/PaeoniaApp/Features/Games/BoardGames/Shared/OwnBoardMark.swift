import Observation
import SwiftUI

/// What this phone knows of the mark this person drew for their pieces.
enum OwnBoardMark: Equatable {
    /// The copy on this phone has not been read yet. That takes a moment after launch.
    case reading
    /// This phone has no copy, so whether they have a mark is not known.
    case unread
    /// They have not drawn one.
    case missing
    /// Their mark as a template image for a row. Nil when the drawing can't be opened.
    case drawn(UIImage?)

    /// The mark in `marks`, which is this phone's copy of the couple's marks.
    init(in marks: RemoteBoardGameMarks?, userID: UUID) async {
        guard let marks else {
            self = .unread
            return
        }
        guard let mine = marks.mine else {
            self = .missing
            return
        }
        guard let data = Data(base64Encoded: mine.drawing) else {
            self = .drawn(nil)
            return
        }
        let key = BoardMarkImages.key(of: mine, owner: userID.uuidString)
        self = .drawn(await BoardMarkRenderer.iconImage(from: data, cacheKey: key))
    }
}

/// This person's own mark for the rows that show it. It is read from this phone and drawn
/// when the tabs load, so a row has it on its first frame, also without a connection.
@Observable
final class OwnBoardMarkModel {
    private(set) var mark: OwnBoardMark = .reading
    private var userID: UUID?
    /// Counts the reads, so a slow one never replaces a later one.
    private var reads = 0
    private let dependencies: GamesDependencies

    init(dependencies: GamesDependencies) {
        self.dependencies = dependencies
    }

    func configure(userID newUserID: UUID?) {
        guard userID != newUserID else { return }
        userID = newUserID
        mark = .reading
    }

    /// While the tabs change to another account, the new one never gets the previous one's mark.
    func mark(of person: UUID?) -> OwnBoardMark {
        person == userID ? mark : .reading
    }

    func reload() async {
        guard let userID else { return }
        reads += 1
        let read = reads
        let marks = await dependencies.boardGamesCache.document(ownerUserID: userID).marks
        let newMark = await OwnBoardMark(in: marks, userID: userID)
        guard self.userID == userID, reads == read, mark != newMark else { return }
        mark = newMark
    }

    /// Only the board screens follow the marks, so a phone that has never read them reads
    /// them once from the server.
    func fetchIfUnread() async {
        guard let userID else { return }
        let cache = dependencies.boardGamesCache
        guard await cache.document(ownerUserID: userID).marks == nil,
              (try? await cache.fetchMarks(from: dependencies.boardGamesGateway, ownerUserID: userID)) == true
        else { return }
        await reload()
    }
}

/// The picture for a row about this person's mark: the mark itself, or `symbol` when
/// they have none. The content gets nil while the phone's copy is being read, so the
/// symbol never shows first and then turns into the mark. The content hides it from
/// VoiceOver, because the row's text says the same.
struct OwnBoardMarkPicture<Content: View>: View {
    let mark: OwnBoardMark
    let symbol: String
    /// The sheet where they draw it is open over the row.
    let isEditing: Bool
    @ViewBuilder let content: (Image?) -> Content

    /// The phone got its first copy while the row showed the symbol. The mark waits until
    /// the row is out of sight or the person changes it.
    @State private var keepsSymbol = false

    var body: some View {
        content(image)
            .onChange(of: mark) { previous, _ in keepsSymbol = previous == .unread && !isEditing }
            .onChange(of: isEditing) { keepsSymbol = false }
            .onDisappear { keepsSymbol = false }
    }

    private var image: Image? {
        switch mark {
        case .reading: nil
        // swiftlint:disable:next accessibility_label_for_image
        case let .drawn(image?) where !keepsSymbol: Image(uiImage: image).interpolation(.high)
        // swiftlint:disable:next accessibility_label_for_image
        case .unread, .missing, .drawn: Image(systemName: symbol)
        }
    }
}
