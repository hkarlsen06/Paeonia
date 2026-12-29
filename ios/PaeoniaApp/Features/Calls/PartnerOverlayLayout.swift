import SwiftUI

/// A screen can lend the partner a spot without changing the person's choice.
nonisolated struct PartnerOverlayLayout: Equatable {
    enum Visit: Hashable {
        case screen(ObjectIdentifier)
        case gameChat, justUs
    }

    /// Which screen to lay out on.
    enum Ground {
        /// The one in front, clear of a pop-up over it.
        case front
        /// The one in front, as if no pop-up were over it.
        case underPopup
        /// The app's own screen, as if nothing were over it.
        case underCovers
    }

    var visit: Visit?
    private var slots: [PartnerOverlayRegion: CGRect] = [:]
    var portrait: CGRect? { slots[.playerPortrait] }
    var toolbarAvatar: CGRect? { slots[.toolbarAvatar] }
    /// Where the avatar comes to rest in the toolbar of the chat that slides in.
    var slidingToolbarAvatar: CGRect? { slots[.slidingToolbarAvatar] }
    /// Where the screen has the partner's own picture, whichever side the avatar stands on elsewhere.
    var partnerPicture: CGRect? { slots[.partnerPicture] }
    var video: CGRect? { slots[.boardVideo] }
    var videoInSideColumn = false
    var column: CGRect?
    var tools: CGRect?
    var openSpace: CGRect? { slots[.openSpace] }
    var boardHeader: CGRect?
    var occupied: [CGRect] = []
    /// The camera's own buttons beside and below the avatar.
    private var cornerButtons: [CGRect] = []
    private var finishButton: CGRect?
    /// The menu, popover, dialog or alert over the screen.
    var popup: CGRect?
    var isCover = false
    /// What a full-size cover keeps for its bar, and where its button row has room for the avatar.
    fileprivate var coverBar: CGRect?
    private var openBarSlots: [HorizontalEdge: CGRect] = [:]
    /// Where the avatar was in the toolbar when a screen started to push or pop.
    private var heldSlot: CGRect?
    var prefersTop = false
    var compact = false
    var controlsTop: CGFloat?
    /// How far a card or a notice over the app's screens has moved them down.
    var pageTop: CGFloat = 0
    var slide: CGFloat = 0
    var followsFinger = false

    @MainActor
    init(
        scene: PartnerOverlayScene, frame: CGRect, controlsTop: CGFloat?, panelTop: CGFloat?,
        ground: Ground = .front
    ) {
        let cover = ground == .underCovers ? nil : scene.cover
        func local(_ rect: CGRect) -> CGRect {
            rect.offsetBy(dx: -frame.minX, dy: -frame.minY)
        }
        // Under a sheet too, so the avatar still glides when one opens or closes.
        pageTop = max(0, scene.pageTop - frame.minY) + scene.cardHeight
        if ground == .front, let popup = scene.popup {
            self.popup = local(popup)
            occupied.append(local(popup))
        }
        if let cover {
            self.cover(with: local(cover.frame), bar: cover.bar, in: frame.size, local: local)
        } else {
            self.controlsTop = controlsTop.map { $0 - frame.minY }
            for edge in HorizontalEdge.allCases { openBarSlots[edge] = scene.pushedBar?.slot(at: edge).map(local) }
            heldSlot = (scene.cardSlot.map { $0.offsetBy(dx: 0, dy: scene.cardMove) } ?? scene.heldSlot).map(local)
            slide = scene.slide.progress
            followsFinger = scene.slide.interactive
            if let panelTop {
                self.controlsTop = min(self.controlsTop ?? frame.height, panelTop - frame.minY)
                visit = .gameChat
                prefersTop = true
                return
            }
        }
        // Keep a screen's identity stable as its other controls appear and disappear.
        var columnVisit: Visit?
        let marks = scene.marks.sorted { $0.value.order < $1.value.order }
        for (id, mark) in marks where mark.owner == cover?.id && frame.intersects(mark.frame) {
            if scene.leaving.contains(id) { continue }
            include(mark.region, id: id, rect: local(mark.frame))
            if mark.region == .column { columnVisit = .screen(id) }
            if mark.region == .cornerButtons { cornerButtons.append(local(mark.frame)) }
            if mark.region == .finishButton { finishButton = local(mark.frame) }
        }
        if !isCover { followCard(scene.cardSlidingSlot.map(local), by: scene.cardMove) }
        visit = cover.map { .screen($0.id) } ?? columnVisit ?? visit
    }

    private mutating func cover(
        with rect: CGRect, bar: PartnerOverlayCovers.Bar?, in size: CGSize, local: (CGRect) -> CGRect
    ) {
        isCover = true
        compact = true
        prefersTop = true
        // Stay outside a partial sheet. On a full sheet keep below its own bar.
        if rect.width < size.width * 0.9 || rect.minY > size.height * 0.25 {
            guard !rect.isEmpty else { return }
            occupied.append(rect)
            column = rect
        } else {
            let top = CGRect(x: 0, y: 0, width: size.width, height: max(0, rect.minY) + PaeoniaSpacing.buttonHeight)
            occupied.append(top)
            coverBar = top
            for edge in HorizontalEdge.allCases { openBarSlots[edge] = bar?.slot(at: edge).map(local) }
        }
    }

    /// "Just us" moves with the card too, and its toolbar measures wrong on the way.
    private mutating func followCard(_ slot: CGRect?, by move: CGFloat) {
        guard let slot else { return }
        slots[.slidingToolbarAvatar] = slot.offsetBy(dx: 0, dy: move)
    }

    private mutating func include(_ region: PartnerOverlayRegion, id: ObjectIdentifier, rect: CGRect) {
        switch region {
        case .controls: controlsTop = min(controlsTop ?? rect.minY, rect.minY)
        case .column, .writing:
            column = column?.union(rect) ?? rect
            visit = .screen(id)
            prefersTop = prefersTop || region == .writing
        case .boardHeader, .boardSideHeader:
            videoInSideColumn = region == .boardSideHeader
            boardHeader = rect
            visit = .screen(id)
            occupied.append(rect)
        case .playfield, .avoid, .tools:
            visit = visit ?? .screen(id)
            if region == .tools { tools = rect }
            occupied.append(rect)
        case .banner, .cornerButtons, .finishButton: occupied.append(rect)
        // A notice asks where these are (`PartnerTopRow`), and the avatar never moves for them.
        case .title, .barButtons: break
        case .boardVideo, .playerPortrait, .toolbarAvatar, .slidingToolbarAvatar, .partnerPicture, .openSpace:
            slots[region] = rect
        }
    }

    /// The place in the top row the front screen has for the avatar at `edge`.
    func avatarSlot(at edge: HorizontalEdge) -> CGRect? {
        // A player's portrait holds the avatar on a board. Other fixed content is below the bar.
        guard visit == nil || isCover || portrait == nil else { return nil }
        return heldSlot ?? partnerPicture ?? toolbarAvatar ?? openBarSlots[edge]
    }

    /// Nothing can hang from the avatar at `center` without covering a button.
    func hasButtons(below center: CGPoint) -> Bool {
        cornerButtons.contains { $0.minX < center.x && $0.maxX > center.x && $0.minY > center.y }
    }

    /// A notice beside the avatar at `center` would cover the way out. Docked on the other side of the row, it
    /// stops before the button by itself.
    func hasFinishButton(beside center: CGPoint, isDocked: Bool) -> Bool {
        guard let finishButton else { return false }
        let reach = PresenceAvatar.outerSize
        guard center.y > finishButton.minY - reach.height, center.y < finishButton.maxY + reach.height
        else { return false }
        let gap = max(finishButton.minX - center.x, center.x - finishButton.maxX)
        return !isDocked || gap < reach.width
    }

    /// A tab at `edge` can sit at height `y` up in the cover's bar, where the bar has no button.
    func barIsOpen(at y: CGFloat, edge: HorizontalEdge) -> Bool {
        guard let coverBar, openBarSlots[edge] != nil else { return false }
        return y > coverBar.minY && y < coverBar.maxY
    }

    var currentVisit: Visit? { slide == 1 ? .justUs : visit }
    /// The cover this is the layout of, or nil on the app's own screens.
    var coverID: Visit? { isCover ? visit : nil }
}

nonisolated struct PartnerPosition: Equatable {
    var center: CGPoint
    var edge: HorizontalEdge
    var scale: CGFloat = 1
    var docked = false
    var needsTab = false

    var spot: CallBubbleSpot { CallBubbleSpot(edge: edge, height: .center(center.y), x: center.x) }

    /// On the way from here to `end`, as far as a finger or a slide has come.
    func moved(toward end: Self, by progress: CGFloat) -> Self {
        func between(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * progress }
        return Self(
            CGPoint(x: between(center.x, end.center.x), y: between(center.y, end.center.y)),
            edge: end.edge, scale: between(scale, end.scale))
    }

    func frame(of base: CGSize) -> CGRect {
        CGRect(origin: center, size: .zero).insetBy(dx: -base.width * scale / 2, dy: -base.height * scale / 2)
    }

    init(_ center: CGPoint, edge: HorizontalEdge, scale: CGFloat = 1, docked: Bool = false, needsTab: Bool = false) {
        self.center = center
        self.edge = edge
        self.scale = scale
        self.docked = docked
        self.needsTab = needsTab
    }
}

nonisolated extension CallBubblePlacement {
    enum Item: Equatable {
        case avatar
        case voice
        case video
        case share

        var resizes: Bool { self == .video || self == .share }
    }

    /// A swipe borrows both layouts. No landing or resize is written back when it reverses.
    func position(
        _ item: Item, float: CallFloat, base: CGSize, avoiding other: CGRect? = nil, pillHeight: CGFloat = 0
    ) -> PartnerPosition {
        if item != .avatar, float.isTucked {
            let chosen = layout.currentVisit.flatMap { float.adjustments[$0]?.spot } ?? float.spot
            return PartnerPosition(center(of: chosen, bubble: PresenceTab.size), edge: chosen.edge)
        }
        let progress = layout.slide
        if progress == 0 {
            return resolve(item, float: float, base: base, other: other, chat: false, pillHeight: pillHeight)
        }
        // The slot belongs to the tab sliding away. Chat has a toolbar of its own.
        let destination = CallBubblePlacement(size: size, layout: layout).fitting(layout.slidingToolbarAvatar)
        let end = destination.resolve(item, float: float, base: base, other: other, chat: true, pillHeight: pillHeight)
        guard progress < 1 else { return end }
        return resolve(item, float: float, base: base, other: other, chat: false, pillHeight: pillHeight)
            .moved(toward: end, by: progress)
    }

    private func resolve(
        _ item: Item, float: CallFloat, base: CGSize, other: CGRect?, chat: Bool, pillHeight: CGFloat = 0
    ) -> PartnerPosition {
        let manual = (chat ? .justUs : layout.visit).flatMap { float.adjustments[$0] }
        let home = manual?.spot ?? float.spot
        let requested = manual?.scale ?? float.scale
        if manual?.spot == nil,
           let dock = chat ? (item == .avatar ? toolbarAvatar : nil)
               : dock(item, base: base, scale: requested, pillHeight: pillHeight),
           item == .avatar || !meetsPopup(dock, base: base) { return dock }
        if manual?.spot == nil, item == .video, let picture = videoSpace(
            for: base, edge: home.edge, scale: requested, chat: chat, pillHeight: pillHeight
        ) { return picture }
        let high = (chat || layout.prefersTop) && manual?.spot == nil
        let target = high ? CallBubbleSpot(edge: home.edge, height: .top) : home
        var avoid = chat ? [] : layout.occupied
        if let other, !other.isEmpty { avoid.append(other) }
        let obstacles = avoid.map { $0.insetBy(dx: -PaeoniaSpacing.space8, dy: -PaeoniaSpacing.space8) }
        let minScale: CGFloat = item.resizes ? CallBubble.videoScales.lowerBound : 1
        var scale = min(max(requested ?? 1, minScale), item.resizes ? CallBubble.videoScales.upperBound : 1)
        if item.resizes {
            let share: CGFloat = high || layout.compact ? 0.4 : 1
            scale = min(scale, max(minScale, min(area.width * 0.8 / max(1, base.width),
                                                  area.height * share / max(1, base.height))))
        }
        let attempt = { (value: CGFloat) -> PartnerPosition? in
            let size = CGSize(width: base.width * value, height: base.height * value)
            return clearSpot(target, size: size, avoiding: obstacles).map {
                PartnerPosition($0, edge: $0.x < area.midX ? .leading : .trailing, scale: value)
            }
        }
        if let fit = attempt(scale) { return fit }
        if scale > minScale, var fit = attempt(minScale) {
            // The largest picture that clears the fixed controls, to within a point.
            while (scale - fit.scale) * max(base.width, base.height) > 1 {
                let next = (fit.scale + scale) / 2
                if let larger = attempt(next) { fit = larger } else { scale = next }
            }
            return fit
        }
        // A person can still pull the tab out when there isn't a clean spot.
        let size = CGSize(width: base.width * minScale, height: base.height * minScale)
        let fallback = center(of: target, bubble: size)
        let tooLarge = size.width > area.width || size.height > area.height
        return PartnerPosition(fallback, edge: home.edge, scale: minScale, needsTab: tooLarge || manual?.spot == nil)
    }

    /// The pop-up would be under the window at `position`.
    private func meetsPopup(_ position: PartnerPosition, base: CGSize) -> Bool {
        layout.popup?.intersects(position.frame(of: base)) == true
    }

    private func dock(_ item: Item, base: CGSize, scale: CGFloat?, pillHeight: CGFloat) -> PartnerPosition? {
        if item == .avatar, let toolbarAvatar { return toolbarAvatar }
        if item == .avatar, let photo = layout.portrait {
            let point = CGPoint(x: photo.midX, y: photo.midY)
            guard area.contains(point) else { return nil }
            return PartnerPosition(point, edge: point.x < area.midX ? .leading : .trailing, docked: true)
        }
        if item == .video, layout.videoInSideColumn, let header = layout.boardHeader {
            return boardColumnVideo(for: base, header: header, scale: scale, pillHeight: pillHeight)
        }
        guard item == .video || item == .voice, let slot = layout.video?.intersection(area),
              !slot.isEmpty, base.width > 0, base.height > 0 else { return nil }
        let minimumHeight = item == .video ? min(base.height * CallBubble.videoScales.lowerBound, 80) : base.height
        let reserve = max(0, min(pillHeight, slot.height - minimumHeight))
        let preferred = item == .video ? (scale ?? CallBubble.videoScales.upperBound) : 1
        let fit = min(preferred, slot.width / base.width, (slot.height - reserve) / base.height)
        // A fixed player row can hold a slightly smaller face than a free-floating video.
        if item == .video {
            guard base.width * fit >= PaeoniaSpacing.compactButtonHeight,
                  base.height * fit >= minimumHeight else { return nil }
        } else if fit < 1 { return nil }
        let center = CGPoint(x: slot.midX, y: slot.midY - reserve / 2)
        return PartnerPosition(center, edge: .trailing, scale: fit, docked: true)
    }

    /// Keep a tucked tab clear of the playfield whenever its own side has a gap. Without one it still
    /// keeps clear of a cover's bar, whose buttons it would hide.
    func tabHeight(at y: CGFloat, edge: HorizontalEdge) -> CGFloat {
        guard layout.slide == 0 else { return y }
        return tabHeight(at: y, edge: edge, clearOf: layout.occupied)
            ?? layout.coverBar.flatMap { tabHeight(at: y, edge: edge, clearOf: [$0]) } ?? y
    }

    private func tabHeight(at y: CGFloat, edge: HorizontalEdge, clearOf occupied: [CGRect]) -> CGFloat? {
        let half = PresenceTab.size.height / 2
        let width = PresenceTab.size.width
        let x = edge == .leading ? width : size.width - width
        let blocks = occupied.filter { $0.minX <= x && $0.maxX >= x }
            .map { $0.insetBy(dx: 0, dy: -(half + PaeoniaSpacing.space4)) }
        let choices = [y, area.minY + half, area.maxY - half] + blocks.flatMap { [$0.minY, $0.maxY] }
        return choices.filter { candidate in
            candidate >= area.minY + half && candidate <= area.maxY - half
                && !blocks.contains { candidate > $0.minY && candidate < $0.maxY }
        }.min { abs($0 - y) < abs($1 - y) }
    }

    /// The avatar's tab stays at the height the avatar left from, up in a cover's bar too when the bar
    /// has no button at that edge. Unless the person chose the height, it also keeps clear of the
    /// field that a cover usually has first under its bar, and of the row after it, which is where a
    /// calendar has the arrow to the next month.
    func avatarTabHeight(at y: CGFloat, edge: HorizontalEdge, isChosen: Bool) -> CGFloat {
        if layout.barIsOpen(at: y, edge: edge) { return y }
        let clear = tabHeight(at: y, edge: edge)
        guard !isChosen, let bar = layout.coverBar else { return clear }
        let half = PresenceTab.size.height / 2
        return max(clear, min(bar.maxY + Self.firstRows + PaeoniaSpacing.space4 + half, area.maxY - half))
    }

    /// From a cover's button row to the end of the first field and the row after it.
    private static let firstRows =
        PaeoniaSpacing.buttonHeight + PaeoniaSpacing.compactButtonHeight + 3 * PaeoniaSpacing.space16

    /// Only the edges of the usable area and of the fixed obstacles can be nearer
    /// than the other clear positions. Prefer the shortest move from the chosen spot.
    private func clearSpot(_ target: CallBubbleSpot, size: CGSize, avoiding obstacles: [CGRect]) -> CGPoint? {
        guard size.width <= area.width, size.height <= area.height else { return nil }
        let start = center(of: target, bubble: size)
        let room = area.insetBy(dx: size.width / 2, dy: size.height / 2)
        let blocked = obstacles.map { $0.insetBy(dx: -size.width / 2, dy: -size.height / 2) }
        func clear(_ point: CGPoint) -> Bool {
            !blocked.contains { point.x > $0.minX && point.x < $0.maxX && point.y > $0.minY && point.y < $0.maxY }
        }
        if clear(start) { return start }
        let xs = [start.x, room.minX, room.maxX] + blocked.flatMap { [$0.minX, $0.maxX] }
        let ys = [start.y, room.minY, room.maxY] + blocked.flatMap { [$0.minY, $0.maxY] }
        var best: CGPoint?
        var distance = CGFloat.infinity
        for x in xs where x >= room.minX && x <= room.maxX {
            for y in ys where y >= room.minY && y <= room.maxY {
                let point = CGPoint(x: x, y: y)
                let cost = hypot(x - start.x, y - start.y)
                if cost < distance, clear(point) {
                    best = point
                    distance = cost
                }
            }
        }
        return best
    }
}

extension View {
    /// The overlay lives in a different window, so the chat's transaction doesn't reach it.
    func movingPartner(
        in layout: PartnerOverlayLayout, held: Bool, panel: PartnerOverlayScene.Slide = .init(), reduceMotion: Bool
    ) -> some View {
        let follows = layout.followsFinger || held || reduceMotion
        // The page moves a little at a time, and the avatar with it.
        return animation(nil, value: layout.pageTop)
            .animation(follows ? nil : PaeoniaMotion.panelSlide, value: layout.slide)
            // Together with the game, which grows back as its chat goes down.
            .animation(follows ? nil : PaeoniaMotion.panelSlide, value: layout.visit == .gameChat)
            .animation(follows || panel.interactive ? nil : PaeoniaMotion.dragRelease, value: panel.progress)
            .animation(follows ? nil : PaeoniaMotion.callOverlay, value: layout)
    }
}
