import SwiftUI

/// The call screen's overlay as one layout: each control over the videos is a piece with the rect it draws and the
/// edge it belongs to, in the whole display as the person sees it (origin top leading, size `turn.asSeen(display)`),
/// the space `CallStageLayout` lays the pictures out in. What is drawn on the screen as it is, such as the call's
/// buttons and the shown rotate-screen button, turns into that space (`CallTurn.asSeen(_:in:)`).
///
/// The pieces are placed in the order they yield: the top bar and the call's buttons with their camera row while
/// shown, the photo button, the camera group that stays while hidden, the rotate buttons, the pill, the notices and
/// the tab of tucked previews. Each starts at its home, and one that rests on an edge moves off it until it is
/// `clearance` from every earlier piece under it (`rest`). The previews come after the pieces (`room(for:size:)`), and
/// the name's block after the previews.
nonisolated struct CallOverlayChrome: Equatable, Sendable {
    enum Part: Hashable, Sendable {
        case title, topButtons, callButtons, micWaiting
        /// A control of the camera row while shown, or of the camera group that stays while hidden.
        case camera(CallCameraControl)
        case photo, turnButton, sharedScreenTurnButton, pill
        case notice(Int)
        case previewTab
    }

    struct Piece: Equatable, Sendable {
        let part: Part
        /// What it draws, without a tap margin.
        let rect: CGRect
        let edge: Edge
    }

    /// The previews tucked away at the side of `corner`, and their column as seen.
    struct Tuck: Equatable, Sendable {
        let corner: CallPreviewCorner
        let column: CGSize
    }

    struct CameraRow: Equatable, Sendable {
        var torch = false
        var zoom = false
    }

    static let clearance = PaeoniaSpacing.space16
    /// A piece is under a picture when its span comes nearer the picture's than this, so the two clear each
    /// other across the edge or along it.
    static let reach = clearance
    private static let button = PaeoniaSpacing.compactButtonHeight

    /// The display as the person sees it.
    let seen: CGSize
    /// How far in from each edge a picture with nothing beside it sits.
    let base: EdgeInsets
    /// The safe area, as seen.
    let safe: CGRect
    private(set) var pieces: [Piece] = []
    /// Where the turned top bar runs, which it keeps while the controls hide.
    private(set) var turnedBar: CGRect?
    /// Where a view that moves to its piece is laid out: the photo button in the top bar, and the camera row's
    /// controls over the call's buttons.
    private(set) var homes: [Part: CGRect] = [:]
    /// The camera group that stays while hidden, its ends past the controls in it.
    private(set) var cameraGroup: CGRect?
    /// What stays has fallen to the edges and corners (`Input.fallen`).
    let isFallen: Bool
    let tuck: Tuck?
    let turn: CallTurn
    let display: CGSize

    init(_ input: Input) {
        let (turn, display, insets) = (input.turn, input.display, input.safeArea)
        self.turn = turn
        self.display = display
        isFallen = input.fallen
        tuck = input.tuck
        seen = turn.asSeen(display)
        safe = turn.asSeen(
            CGRect(
                x: insets.leading, y: insets.top, width: display.width - insets.leading - insets.trailing,
                height: display.height - insets.top - insets.bottom),
            in: display)
        let edge = CallHiddenCorners.edge
        let shownBase = turn.asSeen(EdgeInsets(
            top: insets.top + PaeoniaSpacing.space8, leading: insets.leading + edge,
            bottom: insets.bottom + CallScreen.bottomPadding, trailing: insets.trailing + edge))
        base = input.fallen ? EdgeInsets(top: edge, leading: edge, bottom: edge, trailing: edge) : shownBase

        // The shown layout, which while fallen is only where the moving views start.
        let stack = Self.stack(input)
        let bottom = turn.asSeen(Edge.bottom)
        var shown = (stack.parts + Self.shownTurnButtons(input, stack: stack)).map {
            Piece(part: $0.part, rect: turn.asSeen($0.rect, in: display), edge: bottom)
        }
        let bar = topBar(input, stack: stack, shown: shown, base: shownBase)
        shown += bar
        for piece in shown {
            if case .camera = piece.part { homes[piece.part] = piece.rect }
        }
        if input.photo, let buttons = bar.first(where: { $0.part == .topButtons })?.rect {
            let size = CGSize(width: Self.button, height: Self.button)
            homes[.photo] = turnedBar == nil
                ? turn.asSeen(CGRect(origin: stack.buttonsOrigin, size: size), in: display)
                : CGRect(origin: buttons.origin, size: size)
        }
        if !input.fallen {
            pieces = shown
            if let photo = homes[.photo] {
                pieces.append(Piece(part: .photo, rect: photo, edge: turnedBar == nil ? turn.asSeen(Edge.top) : .top))
            }
        }

        placeKept(input, stack: stack)
    }

    /// The photo button, the camera group, the rotate buttons, the pill, the notices and the tab, in that order.
    private mutating func placeKept(_ input: Input, stack: Stack) {
        let radius = CallDisplayCorner.radius(of: display)
        let inset = CallHiddenCorners.captureInset(displayRadius: radius)
        if input.fallen, input.photo {
            add(.photo, CGRect(x: seen.width - inset - Self.button, y: inset, width: Self.button, height: Self.button))
        }
        let groupCenter = input.fallen && input.keepsCameraGroup
            ? placeCameraGroup(input.cameraRow, seam: input.seam) : nil
        placeTurnButtons(input, inset: inset)
        var middle = groupCenter ?? seen.width / 2
        if let pill = input.pill {
            let rect = rested(pill, on: .bottom, center: middle)
            add(.pill, rect, edge: .bottom)
            middle = rect.midX
        }
        placeNotices(input.notices, center: middle)
        if let tuck = input.tuck {
            let column = room(for: tuck.corner, size: tuck.column)
            let tab = PresenceTab.size
            let leads = tuck.corner.horizontal == .leading
            let top = min(max(column.midY - tab.height / 2, base.top), seen.height - base.bottom - tab.height)
            let rect = CGRect(x: leads ? 0 : seen.width - tab.width, y: top, width: tab.width, height: tab.height)
            add(.previewTab, rect, edge: leads ? .leading : .trailing)
        }
    }

    /// The camera group at the bottom, centered on the pictures' seam or the screen; returns its center.
    private mutating func placeCameraGroup(_ row: CameraRow?, seam: CGFloat?) -> CGFloat? {
        guard let row else { return nil }
        let length = CallHiddenCorners.groupLength(screen: seen)
        let center = CallHiddenCorners.center(seam: seam, seen: seen, room: (base.leading, base.trailing))
        let origin = CGPoint(x: center - length / 2, y: seen.height - base.bottom - Self.button)
        for (control, spot) in CallCameraControls.spots(width: length, inset: 0, torch: row.torch, zoom: row.zoom) {
            add(.camera(control), spot.offsetBy(dx: origin.x, dy: origin.y), edge: .bottom)
        }
        cameraGroup = CGRect(origin: origin, size: CGSize(width: length, height: Self.button))
        return center
    }

    /// The notices as one block resting on the bottom at `center`, each centered in it.
    private mutating func placeNotices(_ notices: [CGSize], center: CGFloat) {
        guard !notices.isEmpty else { return }
        let gap = PaeoniaSpacing.space8
        let block = CGSize(
            width: notices.map(\.width).max() ?? 0,
            height: notices.map(\.height).reduce(0, +) + gap * CGFloat(notices.count - 1))
        let rect = rested(block, on: .bottom, center: center)
        var top = rect.minY
        for (index, size) in notices.enumerated() {
            let notice = CGRect(x: rect.midX - size.width / 2, y: top, width: size.width, height: size.height)
            add(.notice(index), notice, edge: .bottom)
            top += size.height + gap
        }
    }

    /// Hidden, the rotate-screen button takes the first of three places 16 pt clear of the photo button and the
    /// camera group: the display's bottom trailing corner as the phone is held, concentric with it, a row above the
    /// flip button when the group lies under that corner, or level with the photo button. The shared screen's takes
    /// the next place in that column. Shown, both are in the shown layout (`shownTurnButtons`).
    private mutating func placeTurnButtons(_ input: Input, inset: CGFloat) {
        let parts = Self.turnButtonParts(input)
        guard input.fallen, !parts.isEmpty else { return }
        let (first, isBesidePhoto) = fallenTurnSlot(inset: inset)
        let step = Self.clearance + Self.button
        for (index, part) in parts.enumerated() {
            let rect = isBesidePhoto
                ? first.offsetBy(dx: -step * CGFloat(index), dy: 0) : first.offsetBy(dx: 0, dy: -step * CGFloat(index))
            add(part, rect, edge: rect.midY > seen.height / 2 ? .bottom : .top)
        }
    }

    /// The hidden rotate button's place, and whether it is the one beside the photo button.
    private func fallenTurnSlot(inset: CGFloat) -> (CGRect, Bool) {
        let size = CGSize(width: Self.button, height: Self.button)
        let photo = rect(.photo)
        let group = pieces.filter { if case .camera = $0.part { true } else { false } }.map(\.rect)
        let blockers = [photo].compactMap(\.self) + group
        let corner = turn.asSeen(
            CGRect(origin: CGPoint(x: display.width - inset - Self.button, y: display.height - inset - Self.button),
                   size: size),
            in: display)
        let under = corner.midY > seen.height / 2 && group.contains { Self.near($0, corner, along: .horizontal) }
        let aboveFlip = rect(.camera(.flip)).map { $0.offsetBy(dx: 0, dy: -Self.clearance - Self.button) }
        let besidePhoto = photo.map {
            CGRect(x: $0.minX - Self.clearance - Self.button, y: $0.minY, width: Self.button, height: Self.button)
        }
        func clear(_ rect: CGRect?) -> Bool {
            guard let rect else { return false }
            return blockers.allSatisfy { Self.distance(rect, $0) >= Self.clearance }
        }
        if clear(corner) || besidePhoto == nil { return (corner, false) }
        if under, clear(aboveFlip), let aboveFlip { return (aboveFlip, false) }
        return (besidePhoto ?? corner, true)
    }

    private static func turnButtonParts(_ input: Input) -> [Part] {
        [input.turnButton ? Part.turnButton : nil, input.sharedScreenTurnButton ? .sharedScreenTurnButton : nil]
            .compactMap(\.self)
    }

    /// The shown rotate buttons, on the screen as it is: up the end button's line from the camera row.
    private static func shownTurnButtons(_ input: Input, stack: Stack) -> [(part: Part, rect: CGRect)] {
        guard stack.callButtons.width > 0 else { return [] }
        return turnButtonParts(input).enumerated().map { index, part in
            let top = stack.top - (clearance + button) * CGFloat(index + 1)
            return (part, CGRect(x: stack.endLine - button / 2, y: top, width: button, height: button))
        }
    }

    private mutating func add(_ part: Part, _ rect: CGRect, edge: Edge = .top) {
        pieces.append(Piece(part: part, rect: rect, edge: edge))
    }

    // MARK: - The shown layout

    /// What sits at the bottom of the screen as it is drawn: the call's buttons, the camera row over them and the
    /// microphone's wait over those, and the lines the rotate buttons and the top bar center on.
    private struct Stack {
        var parts: [(part: Part, rect: CGRect)] = []
        /// The top of the camera row, or of the call's buttons without one.
        var top: CGFloat = 0
        /// The center lines of the end and mute buttons.
        var endLine: CGFloat = 0
        var muteLine: CGFloat = 0
        var callButtons = CGRect.zero
        /// Where the upright top bar's photo and ••• buttons start.
        var buttonsOrigin = CGPoint.zero
    }

    private static func stack(_ input: Input) -> Stack {
        let (display, insets) = (input.display, input.safeArea)
        let width = input.callButtons.width
        let midX = insets.leading + (display.width - insets.leading - insets.trailing) / 2
        let bottom = display.height - insets.bottom - CallScreen.bottomPadding
        let controls = CGRect(
            x: midX - width / 2, y: bottom - input.callButtons.height, width: width, height: input.callButtons.height)
        var stack = Stack(
            top: controls.minY, endLine: controls.maxX - width / 10, muteLine: controls.minX + width / 10,
            callButtons: controls,
            buttonsOrigin: CGPoint(
                x: display.width - insets.trailing - CallHiddenCorners.edge - input.topButtons.width,
                y: insets.top + PaeoniaSpacing.space8))
        guard width > 0 else { return stack }
        stack.parts.append((.callButtons, controls))
        if let row = input.cameraRow {
            let y = controls.minY - clearance - CallCameraControls.buttonSize
            let spots = CallCameraControls.spots(
                width: width, inset: CallCameraControls.inset(rowWidth: width), torch: row.torch, zoom: row.zoom)
            for control in CallCameraControl.allCases {
                if let spot = spots[control] {
                    stack.parts.append((.camera(control), spot.offsetBy(dx: controls.minX, dy: y)))
                }
            }
            stack.top = y
        }
        if let mic = input.micWaiting {
            stack.parts.append((.micWaiting, CGRect(
                x: midX - mic.width / 2, y: stack.top - clearance - mic.height, width: mic.width, height: mic.height)))
        }
        return stack
    }

    /// The title block and the top buttons. Upright they sit in the screen's top corners. Turned, the bar runs along
    /// the edge that is the top to the person, on the center line of the end button turned left or mute turned
    /// right, from what is on that line at one end to what is at the other.
    private mutating func topBar(_ input: Input, stack: Stack, shown: [Piece], base: EdgeInsets) -> [Piece] {
        let insets = input.safeArea
        guard input.turnedBar else {
            let top = insets.top + PaeoniaSpacing.space8
            let title = CGRect(origin: CGPoint(x: insets.leading + CallHiddenCorners.edge, y: top), size: input.title)
            let buttons = CGRect(origin: stack.buttonsOrigin, size: input.topButtons)
            // Drawn upright on a turned phone, it lies along the screen's top edge, not the person's.
            let edge = turn.asSeen(Edge.top)
            return [(Part.title, title), (.topButtons, buttons)].compactMap { part, rect in
                rect.width > 0 ? Piece(part: part, rect: turn.asSeen(rect, in: display), edge: edge) : nil
            }
        }
        let line = turn == .right ? stack.muteLine : stack.endLine
        let middle = turn.asSeen(
            CGRect(x: line - Self.button / 2, y: stack.callButtons.minY, width: Self.button, height: Self.button),
            in: display
        ).midY
        let band = (middle - Self.button / 2)...(middle + Self.button / 2)
        let start = Self.rest(on: .leading, span: band, pieces: shown, base: base, seen: seen)
        let end = Self.rest(on: .trailing, span: band, pieces: shown, base: base, seen: seen)
        let bar = CGRect(x: start, y: band.lowerBound, width: max(0, end - start), height: Self.button)
        turnedBar = bar
        let buttons = CGRect(
            x: bar.maxX - input.topButtons.width, y: bar.minY, width: input.topButtons.width, height: Self.button)
        let title = CGRect(
            x: bar.minX, y: bar.minY,
            width: min(input.title.width, max(0, bar.width - buttons.width - PaeoniaSpacing.space12)),
            height: Self.button)
        return [Piece(part: .title, rect: title, edge: .top), Piece(part: .topButtons, rect: buttons, edge: .top)]
            .filter { $0.rect.width > 0 }
    }
}

nonisolated extension CallOverlayChrome {
    struct Input: Equatable, Sendable {
        var display: CGSize
        var safeArea = EdgeInsets()
        var turn = CallTurn.none
        /// The top bar runs along the edge that is the top to the person (`CallTurnedHUD`).
        var turnedBar = false
        /// What hides with the controls is gone and what stays has fallen to the edges and corners. Reduce Motion
        /// keeps the shown layout while the controls hide.
        var fallen = false
        /// The chevron with the name, and the photo and ••• buttons, as the top bar draws them.
        var title = CGSize.zero
        var topButtons = CGSize.zero
        /// The call's row of buttons at the bottom of the screen.
        var callButtons = CGSize.zero
        /// The person's camera row over the call's buttons, and which of its controls show.
        var cameraRow: CameraRow?
        var micWaiting: CGSize?
        var photo = false
        /// The camera group stays while the controls hide.
        var keepsCameraGroup = false
        var turnButton = false
        var sharedScreenTurnButton = false
        /// The pill's capsule, while it shows over the video.
        var pill: CGSize?
        var notices: [CGSize] = []
        /// The gap between two pictures side by side, from the leading edge as seen (`CallStageLayout.seam`).
        var seam: CGFloat?
        var tuck: Tuck?
    }
}
