import CoreGraphics
import SwiftUI
import Testing
@testable import PaeoniaApp

/// The call screen's overlay: what sits over the videos keeps 16 pt apart in every layout, and the rotate-screen
/// button falls where it should while the controls hide.
struct CallOverlayChromeTests {
    private static let phones = [CGSize(width: 375, height: 812), CGSize(width: 402, height: 874),
                                 CGSize(width: 440, height: 956)]
    private static let turns = [CallTurn.none, .left, .right]
    private static let corners = [VerticalEdge.top, .bottom].flatMap { vertical in
        [HorizontalEdge.leading, .trailing].map { CallPreviewCorner(vertical: vertical, horizontal: $0) }
    }

    private static func chrome(
        _ phone: CGSize, turn: CallTurn, fallen: Bool, back: Bool = true, pill: CGFloat? = nil, notice: CGFloat? = nil,
        tuck: CallPreviewCorner? = nil
    ) -> CallOverlayChrome {
        CallOverlayChrome(.init(
            display: phone, safeArea: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0), turn: turn,
            turnedBar: turn.isSideways, fallen: fallen, title: CGSize(width: 140, height: 44),
            topButtons: CGSize(width: 96, height: 44),
            callButtons: CGSize(width: min(phone.width - 42, 430), height: 82),
            cameraRow: .init(torch: back, zoom: back), photo: true, keepsCameraGroup: back, turnButton: true,
            sharedScreenTurnButton: true, pill: pill.map { CGSize(width: $0, height: 28) },
            notices: notice.map { [CGSize(width: $0, height: 38)] } ?? [],
            tuck: tuck.map { CallOverlayChrome.Tuck(corner: $0, column: CGSize(width: 94, height: 168)) }))
    }

    @Test(arguments: turns)
    func aRectTurnsBackToWhereItWasDrawn(turn: CallTurn) {
        let display = CGSize(width: 402, height: 874)
        let rect = CGRect(x: 30, y: 700, width: 44, height: 90)
        let seen = turn.asSeen(rect, in: display)
        let middle = turn.asSeen(CGPoint(x: rect.midX - display.width / 2, y: rect.midY - display.height / 2))
        let seenDisplay = turn.asSeen(display)

        #expect(turn.onScreen(seen, in: display) == rect)
        #expect(seen.midX == seenDisplay.width / 2 + middle.x && seen.midY == seenDisplay.height / 2 + middle.y)
        #expect(turn.onScreen(middle) == CGPoint(x: rect.midX - display.width / 2, y: rect.midY - display.height / 2))
    }

    /// Every piece, and a preview in any corner, keeps 16 pt from every other piece, upright or turned, shown or
    /// hidden, on the smallest and the largest phones, with a narrow or a wide pill and notice.
    @Test func piecesKeepTheirClearanceInEveryLayout() {
        var crowded: [String] = []
        for phone in Self.phones {
            for turn in Self.turns {
                for fallen in [false, true] {
                    for (pill, notice) in [(CGFloat(60), CGFloat(120)), (200, 340)] {
                        let chrome = Self.chrome(phone, turn: turn, fallen: fallen, pill: pill, notice: notice)
                        let layout = "\(phone) \(turn) fallen \(fallen)"
                        let pieces = chrome.pieces.filter { $0.part != .micWaiting }
                        // A preview takes the shape of how the phone is held.
                        let preview = turn.isSideways ? CGSize(width: 168, height: 94) : CGSize(width: 94, height: 168)
                        let previews = Self.corners.map { chrome.room(for: $0, size: preview) }
                        for (index, piece) in pieces.enumerated() {
                            for other in pieces[(index + 1)...] where !Self.together(piece.part, other.part) {
                                let gap = CallOverlayChrome.distance(piece.rect, other.rect)
                                if gap < CallOverlayChrome.clearance - 0.01 {
                                    crowded.append("\(layout): \(piece.part) and \(other.part) \(gap)")
                                }
                            }
                            for preview in previews where CallOverlayChrome.distance(preview, piece.rect) < 15.99 {
                                crowded.append("\(layout): a preview at \(preview) and \(piece.part) at \(piece.rect)")
                            }
                        }
                    }
                }
            }
        }
        #expect(crowded.isEmpty, "\(crowded.prefix(8))")
    }

    /// Hidden, the rotate-screen button takes the display's bottom trailing corner as the phone is held, unless the
    /// photo button or the camera group crowds it there: a row above the flip button when the group is under that
    /// corner, else level with the photo button. Turned left that corner is the photo button's.
    @Test func theHiddenRotateButtonFallsToItsFirstFreePlace() throws {
        let phone = CGSize(width: 402, height: 874)
        let inset = CallHiddenCorners.captureInset(displayRadius: CallDisplayCorner.radius(of: phone))
        let corner = CGRect(x: phone.width - inset - 44, y: phone.height - inset - 44, width: 44, height: 44)

        let front = Self.chrome(phone, turn: .none, fallen: true, back: false)
        #expect(front.rect(.turnButton) == corner)

        let back = Self.chrome(phone, turn: .none, fallen: true)
        let flip = try #require(back.rect(.camera(.flip)))
        #expect(back.rect(.turnButton) == CGRect(x: flip.minX, y: flip.minY - 60, width: 44, height: 44))

        for turn in [CallTurn.left, .right] {
            let turned = Self.chrome(phone, turn: turn, fallen: true)
            let photo = try #require(turned.rect(.photo))
            let want = turn == .left
                ? CGRect(x: photo.minX - 60, y: photo.minY, width: 44, height: 44) : turn.asSeen(corner, in: phone)
            #expect(turned.rect(.turnButton) == want, "\(turn)")
        }
    }

    /// The shared screen's turn button takes the next place in the rotate button's column.
    @Test func theSharedScreensTurnButtonStacksWithTheRotateButton() throws {
        let phone = CGSize(width: 402, height: 874)
        for fallen in [false, true] {
            let chrome = Self.chrome(phone, turn: .none, fallen: fallen, back: false)
            let rotate = try #require(chrome.rect(.turnButton))
            #expect(chrome.rect(.sharedScreenTurnButton) == rotate.offsetBy(dx: 0, dy: -60))
        }
    }

    /// A preview rests only on what is under its own span: a lone flip button at the other end of the row leaves a
    /// bottom leading preview on the call's buttons' line.
    @Test func aLoneFlipButtonLiftsOnlyThePreviewOverIt() throws {
        let phone = CGSize(width: 402, height: 874)
        let chrome = Self.chrome(phone, turn: .none, fallen: false, back: false)
        let buttons = try #require(chrome.rect(.callButtons))
        let rotate = try #require(chrome.rect(.turnButton))
        let size = CGSize(width: 94, height: 168)

        let leading = chrome.room(for: CallPreviewCorner(vertical: .bottom, horizontal: .leading), size: size)
        let trailing = chrome.room(for: CallPreviewCorner(vertical: .bottom, horizontal: .trailing), size: size)

        #expect(leading.maxY == buttons.minY - 16)
        #expect(trailing.maxY == (chrome.rect(.sharedScreenTurnButton) ?? rotate).minY - 16)
    }

    /// Tucked, the previews' tab sits at the side edge at their height.
    @Test(arguments: corners)
    func theTabSitsAtTheTuckedSide(corner: CallPreviewCorner) throws {
        let phone = CGSize(width: 402, height: 874)
        let chrome = Self.chrome(phone, turn: .none, fallen: true, tuck: corner)
        let tab = try #require(chrome.rect(.previewTab))
        let column = chrome.room(for: corner, size: CGSize(width: 94, height: 168))

        #expect(corner.horizontal == .leading ? tab.minX == 0 : tab.maxX == phone.width)
        #expect(abs(tab.midY - column.midY) < 0.5)
    }

    /// Pieces that sit together by design: the photo button in the top buttons, and notices in their stack.
    private static func together(_ one: CallOverlayChrome.Part, _ other: CallOverlayChrome.Part) -> Bool {
        let pair: Set = [one, other]
        if pair == [.photo, .topButtons] { return true }
        if case .notice = one, case .notice = other { return true }
        return false
    }
}
