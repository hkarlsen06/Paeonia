import SwiftUI

/// The call screen's overlay as one layout: each control over the videos is a piece with the rect it draws and the
/// edge it belongs to, in the whole display as the person sees it (origin top leading, size `turn.asSeen(display)`),
/// the space `CallStageLayout` lays the pictures out in. What is drawn on the screen as it is, such as the call's
/// buttons and the shown rotate-screen button, turns into that space (`CallTurn.asSeen(_:in:)`).
///
/// The pieces are placed in the order they yield: the camera housing, the top bar and the call's buttons with their
/// camera row while shown, the photo button and the camera group that stays while hidden, then the partner's shared
/// screen, largest in the room those leave and centered in it, then the rotate buttons, the pill, the notices and the
/// tab of tucked previews, each in the first of its places clear of the housing and the shared screen. Each starts at
/// its home, and one that rests on an edge moves off it until it is `clearance` from every earlier piece under it
/// (`rest`). The previews come after the pieces (`room(for:size:)`), and
/// the name's block after the previews.
nonisolated struct CallOverlayChrome: Equatable, Sendable {
    enum Part: Hashable, Sendable {
        case title, topButtons, callButtons, micWaiting
        /// A control of the camera row while shown, or of the camera group that stays while hidden.
        case camera(CallCameraControl)
        case photo, turnButton, sharedScreenTurnButton, pill
        case notice(Int)
        case previewTab
        /// The Dynamic Island or the notch (`CallSensorHousing`).
        case sensorHousing

        /// The overlay's buttons, which keep `buttonGap` from each other (`gap`).
        var isButton: Bool {
            switch self {
            case .topButtons, .photo, .turnButton, .sharedScreenTurnButton, .camera: true
            default: false
            }
        }
    }

    /// A place a piece may take, and the edge it rests on there.
    typealias Spot = (rect: CGRect, edge: Edge)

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
    /// The gap between two neighboring buttons of the overlay, which the call's own buttons keep `clearance` from.
    static let buttonGap = PaeoniaSpacing.space8
    /// A piece is under a picture when its span comes nearer the picture's than this, so the two clear each
    /// other across the edge or along it.
    static let reach = clearance
    private static let button = PaeoniaSpacing.compactButtonHeight

    /// How far two pieces keep apart: `buttonGap` between two buttons, `clearance` otherwise.
    static func gap(_ one: Part, _ other: Part) -> CGFloat {
        one.isButton && other.isButton ? buttonGap : clearance
    }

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
    /// The partner's shared screen, while it is the big video.
    private(set) var sharedScreen: CGRect?
    /// What covers the shared screen because none of its places is clear of it.
    private(set) var covering: [Part] = []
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
        let housing = CallSensorHousing.rect(display: display, safeTop: insets.top).map {
            Piece(part: .sensorHousing, rect: turn.asSeen($0, in: display), edge: turn.asSeen(Edge.top))
        }
        let shown = placeShown(input, stack: stack, housing: housing, base: shownBase)
        if input.fallen {
            pieces = [housing].compactMap(\.self)
        } else {
            // The rotate buttons stay in the shown layout the top bar ends at, and move off a shared screen.
            pieces = shown.filter { !Self.turnButtonParts(input).contains($0.part) }
            if let photo = homes[.photo] {
                pieces.append(Piece(part: .photo, rect: photo, edge: turnedBar == nil ? turn.asSeen(Edge.top) : .top))
            }
        }

        placeKept(input, stack: stack)
    }

    /// The shown layout's pieces with the rotate buttons the top bar ends at, and where the photo button and the
    /// camera row's controls are laid out (`homes`).
    private mutating func placeShown(_ input: Input, stack: Stack, housing: Piece?, base: EdgeInsets) -> [Piece] {
        let bottom = turn.asSeen(Edge.bottom)
        let turnButtons = zip(Self.turnButtonParts(input), Self.shownTurnButtons(
            Self.turnButtonParts(input).count, line: stack.endLine, stack: stack)).map { (part: $0, rect: $1) }
        var shown = [housing].compactMap(\.self) + (stack.parts + turnButtons).map {
            Piece(part: $0.part, rect: turn.asSeen($0.rect, in: display), edge: bottom)
        }
        let bar = topBar(input, stack: stack, shown: shown, base: base)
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
        return shown
    }

    /// The photo button, the camera group, the shared screen, the rotate buttons, the pill, the notices and the tab,
    /// in that order.
    private mutating func placeKept(_ input: Input, stack: Stack) {
        let radius = CallDisplayCorner.radius(of: display)
        let inset = CallHiddenCorners.captureInset(displayRadius: radius)
        let groupCenter = input.fallen && input.keepsCameraGroup
            ? placeCameraGroup(input.cameraRow, seam: input.seam, stack: stack) : nil
        if input.fallen, input.photo { placePhoto(inset: inset) }
        if let screen = input.sharedScreen {
            let room = freeRoom(for: screen.ratio, within: screen.isFull ? safe : nil)
            let size = CallStageLayout.fit(screen.ratio, in: room.size)
            sharedScreen = CGRect(
                x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height)
        }
        placeTurnButtons(input, stack: stack, inset: inset)
        var middle = groupCenter ?? seen.width / 2
        if let pill = input.pill, let rect = firstClear(along(pill, middle: middle), for: [.pill]).first {
            add(.pill, rect.rect, edge: rect.edge)
            middle = rect.rect.midX
        }
        placeNotices(input.notices, center: middle)
        if let tuck = input.tuck {
            let column = room(for: tuck.corner, size: tuck.column)
            let tab = PresenceTab.size
            let leads = tuck.corner.horizontal == .leading
            let edge: Edge = leads ? .leading : .trailing
            let tops = [column.midY - tab.height / 2, base.top, seen.height - base.bottom - tab.height]
            let slots = tops.map { top in
                let top = min(max(top, base.top), seen.height - base.bottom - tab.height)
                return [Spot(
                    rect: CGRect(x: leads ? 0 : seen.width - tab.width, y: top, width: tab.width, height: tab.height),
                    edge: edge)]
            }
            if let tab = firstClear(slots, for: [.previewTab]).first { add(.previewTab, tab.rect, edge: tab.edge) }
        }
    }

    /// Where something of `size` rests: on the bottom edge at `middle`, then in the bottom corners, then the top
    /// ones.
    private func along(_ size: CGSize, middle: CGFloat) -> [[Spot]] {
        [(Edge.bottom, middle), (.bottom, 0), (.bottom, seen.width), (.top, 0), (.top, seen.width)].map { edge, x in
            [Spot(rect: rested(size, on: edge, center: x), edge: edge)]
        }
    }

    /// The first of `slots` 16 pt clear of the camera housing and the shared screen, or, with none clear of the
    /// screen, the one clear of the housing that covers least of it. `parts` are what takes each spot of a slot.
    private mutating func firstClear(_ slots: [[Spot]], for parts: [Part]) -> [Spot] {
        func clear(_ slot: [Spot], of other: CGRect?) -> Bool {
            guard let other else { return true }
            return slot.allSatisfy { Self.distance($0.rect, other) >= Self.clearance - 0.01 }
        }
        let open = slots.filter { clear($0, of: rect(.sensorHousing)) }
        let slots = open.isEmpty ? slots : open
        guard let screen = sharedScreen else { return slots.first ?? [] }
        if let clear = slots.first(where: { clear($0, of: screen) }) { return clear }
        let room = screen.insetBy(dx: -Self.clearance, dy: -Self.clearance)
        let least = slots.min { Self.covered($0.map(\.rect), room) < Self.covered($1.map(\.rect), room) } ?? []
        covering += zip(parts, least).filter { Self.covered([$1.rect], screen) > 1 }.map(\.0)
        return least
    }

    private static func covered(_ rects: [CGRect], _ area: CGRect) -> CGFloat {
        rects.map { $0.intersection(area) }.filter { !$0.isNull }.map { $0.width * $0.height }.reduce(0, +)
    }

    /// The notices as one block resting on the bottom at `center`, each centered in it.
    private mutating func placeNotices(_ notices: [CGSize], center: CGFloat) {
        guard !notices.isEmpty else { return }
        let gap = PaeoniaSpacing.space8
        let block = CGSize(
            width: notices.map(\.width).max() ?? 0,
            height: notices.map(\.height).reduce(0, +) + gap * CGFloat(notices.count - 1))
        guard let rect = firstClear(along(block, middle: center), for: [.notice(0)]).first?.rect else { return }
        var top = rect.minY
        for (index, size) in notices.enumerated() {
            let notice = CGRect(x: rect.midX - size.width / 2, y: top, width: size.width, height: size.height)
            add(.notice(index), notice, edge: rect.midY > seen.height / 2 ? .bottom : .top)
            top += size.height + gap
        }
    }

    /// Shown, the rotate-screen button sits on the end button's line above the camera row, or on mute's line clear
    /// of a shared screen. Hidden, the buttons take the first of these places whose every button is `buttonGap` clear
    /// of the photo button and the camera group: up from the display's bottom trailing corner as the phone is held,
    /// concentric with it; up from a row above the flip button when the group lies under that corner; leading from
    /// the photo button; down the trailing edge under it; up from the bottom leading corner; or down from the top
    /// leading one. Of those, the first clear of the camera housing and a shared screen wins (`firstClear`).
    private mutating func placeTurnButtons(_ input: Input, stack: Stack, inset: CGFloat) {
        let parts = Self.turnButtonParts(input)
        guard !parts.isEmpty else { return }
        let slots: [[Spot]] = if input.fallen {
            fallenTurnSlots(parts.count, inset: inset).map { rects in
                rects.map { Spot(rect: $0, edge: $0.midY > seen.height / 2 ? .bottom : .top) }
            }
        } else {
            [stack.endLine, stack.muteLine].map { line in
                Self.shownTurnButtons(parts.count, line: line, stack: stack)
                    .map { Spot(rect: turn.asSeen($0, in: display), edge: turn.asSeen(Edge.bottom)) }
            }
        }
        for (part, slot) in zip(parts, firstClear(slots, for: parts)) { add(part, slot.rect, edge: slot.edge) }
    }

    /// The hidden rotate buttons' places in order, `count` buttons each, every button `buttonGap` clear of the photo
    /// button and the camera group.
    private func fallenTurnSlots(_ count: Int, inset: CGFloat) -> [[CGRect]] {
        let step = Self.buttonGap + Self.button
        let photo = rect(.photo)
        let group = pieces.filter { if case .camera = $0.part { true } else { false } }.map(\.rect)
        let blockers = [photo].compactMap(\.self) + group
        func square(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(x: x, y: y, width: Self.button, height: Self.button)
        }
        func run(_ first: CGRect?, dx: CGFloat = 0, dy: CGFloat = 0) -> [CGRect]? {
            first.map { first in (0..<count).map { first.offsetBy(dx: dx * CGFloat($0), dy: dy * CGFloat($0)) } }
        }
        func clear(_ rects: [CGRect]?) -> Bool {
            guard let rects else { return false }
            return rects.allSatisfy { rect in blockers.allSatisfy { Self.distance(rect, $0) >= Self.buttonGap } }
        }
        let corner = turn.asSeen(
            square(display.width - inset - Self.button, display.height - inset - Self.button), in: display)
        let under = corner.midY > seen.height / 2 && group.contains { Self.near($0, corner, along: .horizontal) }
        let aboveFlip = rect(.camera(.flip)).map { $0.offsetBy(dx: 0, dy: -step) }
        let besidePhoto = photo.map { square($0.minX - step, $0.minY) }
        let fromCorner = run(corner, dy: -step)
        var slots: [[CGRect]] = clear(fromCorner) || besidePhoto == nil ? [fromCorner ?? []] : []
        if under, let rects = run(aboveFlip, dy: -step), clear(rects) { slots.append(rects) }
        let others = [
            run(besidePhoto, dx: -step), run(photo.map { $0.offsetBy(dx: 0, dy: step) }, dy: step),
            run(square(inset, seen.height - inset - Self.button), dy: -step), run(square(inset, inset), dy: step),
        ]
        return slots + others.compactMap(\.self).filter { clear($0) }
    }

    private static func turnButtonParts(_ input: Input) -> [Part] {
        [input.turnButton ? Part.turnButton : nil, input.sharedScreenTurnButton ? .sharedScreenTurnButton : nil]
            .compactMap(\.self)
    }

    /// `count` shown rotate buttons, on the screen as it is: up `line` from the camera row, `buttonGap` apart.
    private static func shownTurnButtons(_ count: Int, line: CGFloat, stack: Stack) -> [CGRect] {
        guard stack.callButtons.width > 0 else { return [] }
        return (0..<count).map { index in
            let top = stack.top - stack.turnGap - button - (buttonGap + button) * CGFloat(index)
            return CGRect(x: line - button / 2, y: top, width: button, height: button)
        }
    }

    private mutating func add(_ part: Part, _ rect: CGRect, edge: Edge = .top) {
        pieces.append(Piece(part: part, rect: rect, edge: edge))
    }
}

// MARK: - The shown layout

nonisolated extension CallOverlayChrome {
    /// The camera group, which falls straight down from its row over the call's buttons to the bottom edge of the
    /// screen, as the phone is held: the edge by the charging port, which a phone on its side sees as a side edge. Its
    /// controls keep the call's buttons' lines. Returns the center the pill takes along the edge as seen: the gap
    /// between two pictures side by side, else the middle.
    private mutating func placeCameraGroup(_ row: CameraRow?, seam: CGFloat?, stack: Stack) -> CGFloat? {
        guard row != nil, stack.callButtons.width > 0 else { return nil }
        let y = display.height - CallHiddenCorners.edge - Self.button
        for control in CallCameraControl.allCases {
            guard let home = homes[.camera(control)] else { continue }
            let drawn = turn.onScreen(home, in: display)
            add(
                .camera(control),
                turn.asSeen(CGRect(origin: CGPoint(x: drawn.minX, y: y), size: drawn.size), in: display),
                edge: turn.asSeen(Edge.bottom))
        }
        return CallHiddenCorners.center(seam: seam, width: seen.width, room: (base.leading, base.trailing), half: 0)
    }

    /// The photo button in the top trailing corner as seen, concentric with the display. Where that meets the camera
    /// group it stays on the flip button's line, `buttonGap` above it, and the group doesn't move for it.
    private mutating func placePhoto(inset: CGFloat) {
        let corner = CGRect(x: seen.width - inset - Self.button, y: inset, width: Self.button, height: Self.button)
        let group = pieces.filter { if case .camera = $0.part { true } else { false } }.map(\.rect)
        guard group.contains(where: { Self.distance($0, corner) < Self.buttonGap }), let flip = rect(.camera(.flip))
        else { return add(.photo, corner) }
        let drawn = turn.onScreen(flip, in: display)
        let above = CGRect(
            x: drawn.minX, y: drawn.minY - Self.buttonGap - Self.button, width: Self.button, height: Self.button)
        add(.photo, turn.asSeen(above, in: display), edge: turn.asSeen(Edge.bottom))
    }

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
        /// How far above `top` the first rotate button goes: a button's gap over the camera row, and over the call's
        /// buttons the call's own.
        var turnGap = CallOverlayChrome.clearance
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
            stack.turnGap = buttonGap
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
        let end = Self.rest(on: .trailing, span: band, pieces: shown, base: base, seen: seen) {
            Self.gap(.topButtons, $0)
        }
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
        /// The partner's shared screen while it is the big video.
        var sharedScreen: SharedScreen?
    }

    /// The partner's shared screen: its shape, width over height, and whether it fills the safe area.
    struct SharedScreen: Equatable, Sendable {
        var ratio: CGFloat
        var isFull = false

        /// The partner's shared screen while `stage` shows it big, or nil. A shared screen is read, not looked at,
        /// so it shows whole. Cropped like a camera, its edges went under the status bar and out of sight.
        init?(stage: CallStage, session: CallSession, mode: CallSharedScreenMode) {
            guard stage.main == .partnerScreen else { return nil }
            ratio = session.partnerScreenAspectRatio ?? CallVideoSource.phoneScreenAspectRatio
            isFull = mode == .full
        }
    }
}
