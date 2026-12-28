import Foundation
import UIKit

/// The players' drawn marks as template images, by owner. Rendering a mark is
/// slow, so a mark that has not changed keeps the image it already has.
struct BoardMarkImages {
    private var images: [UUID: (key: String, image: UIImage)] = [:]

    func image(for owner: UUID?) -> UIImage? {
        owner.flatMap { images[$0]?.image }
    }

    /// The images for `marks`, rendering only the marks that changed.
    func rendering(_ marks: RemoteBoardGameMarks?, userID: UUID, partnerID: UUID?) async -> BoardMarkImages {
        var rendered = BoardMarkImages()
        let owners: [(UUID?, RemoteBoardGameMark?)] = [(userID, marks?.mine), (partnerID, marks?.partner)]
        for case let (owner?, mark?) in owners {
            let key = Self.key(of: mark, owner: owner.uuidString)
            if let kept = images[owner], kept.key == key {
                rendered.images[owner] = kept
                continue
            }
            guard let data = Data(base64Encoded: mark.drawing),
                  let image = await BoardMarkRenderer.image(from: data, cacheKey: key)
            else { continue }
            rendered.images[owner] = (key, image)
        }
        return rendered
    }
}

extension BoardMarkImages {
    /// This person and their partner in the fixed couple colors, for a game without
    /// a board color choice. This person is player one.
    func coupleStyles(
        participants: GameParticipants,
        currentUserID: UUID?,
        partnerUserID: UUID?
    ) -> (mine: BoardPieceStyle, partner: BoardPieceStyle) {
        let mine = BoardPieceStyle(
            color: .boardGameMine,
            mark: image(for: currentUserID),
            initial: BoardPieceStyle.initial(of: participants.currentName),
            owner: .one
        )
        let partner = BoardPieceStyle(
            color: .boardGamePartner,
            mark: image(for: partnerUserID),
            initial: BoardPieceStyle.initial(of: participants.partnerName),
            owner: .two
        )
        return (mine, partner)
    }

    /// One person's pin: their color with their drawn mark, or their initial.
    static func coupleStyle(isMine: Bool, name: String, mark: UIImage?) -> BoardPieceStyle {
        BoardPieceStyle(
            color: isMine ? .boardGameMine : .boardGamePartner,
            mark: mark,
            initial: BoardPieceStyle.initial(of: name),
            owner: isMine ? .one : .two
        )
    }

    /// `key` names the owner. The drawing's date makes a redrawn mark a new image.
    static func image(of mark: RemoteBoardGameMark?, key: String) async -> UIImage? {
        guard let mark, let data = Data(base64Encoded: mark.drawing) else { return nil }
        return await BoardMarkRenderer.image(from: data, cacheKey: Self.key(of: mark, owner: key))
    }

    /// The renderer's cache key for one owner's drawing.
    static func key(of mark: RemoteBoardGameMark, owner: String) -> String {
        "\(owner):\(mark.updatedAt.timeIntervalSince1970)"
    }
}
