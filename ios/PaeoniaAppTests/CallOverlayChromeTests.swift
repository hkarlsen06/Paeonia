import CoreGraphics
import SwiftUI
import Testing
@testable import PaeoniaApp

/// The call screen's overlay: what sits over the videos keeps 16 pt apart, and buttons 8 pt, in every layout, and
/// the rotate-screen button falls where it should while the controls hide.
struct CallOverlayChromeTests {
    private static let phones = [CGSize(width: 375, height: 812), CGSize(width: 402, height: 874),
                                 CGSize(width: 440, height: 956)]
    private static let turns = [CallTurn.none, .left, .right]
    private static let corners = [VerticalEdge.top, .bottom].flatMap { vertical in
        [HorizontalEdge.leading, .trailing].map { CallPreviewCorner(vertical: vertical, horizontal: $0) }
    }

    private static func chrome(
        _ phone: CGSize, turn: CallTurn, fallen: Bool, back: Bool = true, pill: CGFloat? = nil, notice: CGFloat? = nil,
        tuck: CallPreviewCorner? = nil, seam: CGFloat? = nil
    ) -> CallOverlayChrome {
        CallOverlayChrome(.init(
            display: phone, safeArea: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0), turn: turn,
            turnedBar: turn.isSideways, fallen: fallen, title: CGSize(width: 140, height: 44),
            topButtons: CGSize(width: 96, height: 44),
            callButtons: 82,
            cameraRow: .init(torch: back, zoom: back), photo: true, keepsCameraGroup: back, turnButton: true,
            sharedScreenTurnButton: true, pill: pill.map { CGSize(width: $0, height: 28) },
            notices: notice.map { [CGSize(width: $0, height: 38)] } ?? [], seam: seam,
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

    /// Every piece, and a preview in any corner, keeps 16 pt from every other piece, and a button 8 pt from another
    /// button, upright or turned, shown or hidden, on the smallest and the largest phones, with a narrow or a wide
    /// pill and notice.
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
                                if gap < CallOverlayChrome.gap(piece.part, other.part) - 0.01 {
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
    /// photo button or the camera group crowds it there: a button above the flip button when the group is under that
    /// corner, else level with the photo button. Turned left that corner is the photo button's.
    @Test func theHiddenRotateButtonFallsToItsFirstFreePlace() throws {
        let phone = CGSize(width: 402, height: 874)
        let inset = CallHiddenCorners.captureInset(displayRadius: CallDisplayCorner.radius(of: phone))
        let corner = CGRect(x: phone.width - inset - 44, y: phone.height - inset - 44, width: 44, height: 44)

        let front = Self.chrome(phone, turn: .none, fallen: true, back: false)
        #expect(front.rect(.turnButton) == corner)

        let back = Self.chrome(phone, turn: .none, fallen: true)
        let flip = try #require(back.rect(.camera(.flip)))
        #expect(back.rect(.turnButton) == CGRect(x: flip.minX, y: flip.minY - 52, width: 44, height: 44))

        // Turned left the photo button has the corner the group's flip button is under, so the turn button goes
        // where nothing is within 8 pt of it.
        let turnedLeft = Self.chrome(phone, turn: .left, fallen: true)
        let turn = try #require(turnedLeft.rect(.turnButton))
        for piece in turnedLeft.pieces where piece.part.isButton && piece.part != .turnButton
            && piece.part != .sharedScreenTurnButton {
            #expect(CallOverlayChrome.distance(turn, piece.rect) >= 8 - 0.01, "\(piece.part)")
        }
    }

    /// The call's buttons, the camera row and the upright top bar share one rail, the screen's side inset
    /// (`CallSides.inset`): mute and the flashlight button start on it, and the end button, the flip button
    /// and ••• end on it, with the slider 8 pt from each, upright and turned, shown and hidden (the developer,
    /// 2026-12-05). Hidden, the row has fallen straight down to the bottom edge without leaving the rail, and where
    /// the photo button would meet it, it stays in flip's column 8 pt above flip.
    @Test(arguments: turns)
    func theControlsShareOneRail(turn: CallTurn) throws {
        let phone = CGSize(width: 402, height: 874)
        let rail = (leading: CallSides.inset, trailing: phone.width - CallSides.inset)
        // The column of a button flush with the rail's trailing side, as flip is.
        let column = rail.trailing - CallCameraControls.buttonSize / 2
        for fallen in [false, true] {
            let chrome = Self.chrome(phone, turn: turn, fallen: fallen)
            let buttons = turn.onScreen(
                try #require(Self.chrome(phone, turn: turn, fallen: false).rect(.callButtons)), in: phone)
            let (torch, zoom, flip) = (
                turn.onScreen(try #require(chrome.rect(.camera(.flashlight))), in: phone),
                turn.onScreen(try #require(chrome.rect(.camera(.zoom))), in: phone),
                turn.onScreen(try #require(chrome.rect(.camera(.flip))), in: phone))
            let layout = "\(turn) fallen \(fallen)"
            #expect(abs(buttons.minX - rail.leading) < 0.01 && abs(buttons.maxX - rail.trailing) < 0.01,
                    "\(layout) call buttons \(buttons.minX)...\(buttons.maxX)")
            #expect(abs(torch.minX - rail.leading) < 0.01, "\(layout) flashlight starts at \(torch.minX)")
            #expect(abs(flip.maxX - rail.trailing) < 0.01, "\(layout) flip ends at \(flip.maxX)")
            #expect(abs(zoom.minX - torch.maxX - 8) < 0.01 && abs(flip.minX - zoom.maxX - 8) < 0.01, "\(layout)")
            if fallen {
                #expect(abs(flip.maxY - (phone.height - CallSides.inset)) < 0.01, "\(layout)")
            }
            if fallen, turn == .left {
                let photo = turn.onScreen(try #require(chrome.rect(.photo)), in: phone)
                #expect(abs(photo.midX - column) < 0.01 && abs(flip.minY - photo.maxY - 8) < 0.01, "\(layout)")
            }
            if !fallen, turn == .none {
                let top = try #require(chrome.rect(.topButtons))
                #expect(abs(top.maxX - rail.trailing) < 0.01, "••• ends at \(top.maxX)")
            }
            if !fallen, turn == .left {
                // The photo button, More, the rotate buttons and flip form one column on the rail, 8 pt apart.
                let stacked = try [CallOverlayChrome.Part.topButtons, .sharedScreenTurnButton, .turnButton,
                                   .camera(.flip)].map { turn.onScreen(try #require(chrome.rect($0)), in: phone) }
                for (above, below) in zip(stacked, stacked.dropFirst()) {
                    #expect(abs(above.midX - column) < 0.01 && abs(below.minY - above.maxY - 8) < 0.01, "\(layout)")
                }
            }
        }
    }

    /// On an iPad the call's buttons and the camera row fill a centered column `PaeoniaSpacing.focusedContentWidth`
    /// wide, so five buttons don't spread across the screen, while ••• keeps the screen's side inset.
    @Test func anIPadCentersTheButtonsColumn() throws {
        let pad = CGSize(width: 1_024, height: 1_366)
        let chrome = Self.chrome(pad, turn: .none, fallen: false)
        let width = PaeoniaSpacing.focusedContentWidth
        let column = ((pad.width - width) / 2)...((pad.width + width) / 2)
        let buttons = try #require(chrome.rect(.callButtons))
        let torch = try #require(chrome.rect(.camera(.flashlight)))
        let flip = try #require(chrome.rect(.camera(.flip)))
        let top = try #require(chrome.rect(.topButtons))
        #expect(abs(buttons.minX - column.lowerBound) < 0.01 && abs(buttons.maxX - column.upperBound) < 0.01)
        #expect(abs(torch.minX - column.lowerBound) < 0.01 && abs(flip.maxX - column.upperBound) < 0.01)
        #expect(abs(top.maxX - (pad.width - CallSides.inset)) < 0.01)
    }

    /// The shared screen's turn button takes the next place in the rotate button's column.
    @Test func theSharedScreensTurnButtonStacksWithTheRotateButton() throws {
        let phone = CGSize(width: 402, height: 874)
        for fallen in [false, true] {
            let chrome = Self.chrome(phone, turn: .none, fallen: fallen, back: false)
            let rotate = try #require(chrome.rect(.turnButton))
            #expect(chrome.rect(.sharedScreenTurnButton) == rotate.offsetBy(dx: 0, dy: -52))
        }
    }

    /// Turned with the controls hidden, the pill centers on the gap between two pictures side by side, whether or not
    /// the camera group stays.
    @Test(arguments: [false, true])
    func theHiddenPillCentersOnTheGapBetweenThePictures(back: Bool) throws {
        let phone = CGSize(width: 402, height: 874)
        let chrome = Self.chrome(phone, turn: .left, fallen: true, back: back, pill: 120, seam: 386.7)
        let pill = try #require(chrome.rect(.pill))

        #expect(abs(pill.midX - 386.7) < 0.5)
    }

    /// A preview rests only on what is under its own span: a lone flip button in the middle of the row leaves a
    /// bottom corner's preview on the call's buttons' line.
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
