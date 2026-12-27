// Derived from exyte/Chat's UIList (MIT licence, Copyright (c) 2019 exyte).

import UIKit

extension ThreadChatListController: UIGestureRecognizerDelegate {
    func installGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        tableView.addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(openMenu(_:)))
        longPress.minimumPressDuration = 0.35
        // Once the menu opens, the row's own tap handlers must not also fire on release.
        longPress.cancelsTouchesInView = true
        longPress.delegate = self
        tableView.addGestureRecognizer(longPress)

        let pan = ThreadChatDirectionalPanRecognizer(target: self, action: #selector(revealTimestamps(_:)))
        pan.targetKind = .timestampRevealGutter
        pan.direction = .left
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        tableView.addGestureRecognizer(pan)
    }

    // MARK: - Older messages

    func loadOlderMessages(_ olderMessages: ThreadChatOlderMessages) {
        // Set before the task starts, so the scrolls until then start no more loads.
        olderLoadInProgress = true
        Task {
            tableView.relayoutHeadersFooters()
            await olderMessages.load()
            // A load that changed the rows clears the flag after its table update. One that changed
            // nothing produces no update, so it clears the flag here and waits for the next drag.
            guard !updateInProgress, olderLoadInProgress else { return }
            olderLoadWaitsForDrag = true
            tableView.relayoutHeadersFooters { olderLoadInProgress = false }
            tableView.relayoutHeadersFooters()
        }
    }

    // MARK: - Keyboard

    @objc private func dismissKeyboard(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    // MARK: - Menu

    @objc private func openMenu(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began,
              let indexPath = menuRow(at: recognizer.location(in: tableView)),
              let id = item(at: indexPath)?.id,
              let cell = tableView.cellForRow(at: indexPath),
              let window = tableView.window
        else { return }
        PaeoniaHaptics.menuOpened()
        let snapshot = cell.contentView.snapshotView(afterScreenUpdates: false) ?? UIView()
        // The row is drawn upside down inside the upside-down table.
        snapshot.transform = CGAffineTransform(rotationAngle: .pi)
        onOpenMenu(ThreadChatMenuSource(
            rowID: id,
            snapshot: snapshot,
            frame: cell.convert(cell.bounds, to: window),
            window: window,
            currentFrame: { [weak self] in self?.windowFrame(ofRow: id) },
            setRowHidden: { [weak self] in self?.hiddenRowID = $0 ? id : nil }
        ))
    }

    private func menuRow(at location: CGPoint) -> IndexPath? {
        guard let indexPath = tableView.indexPathForRow(at: location),
              let item = item(at: indexPath), canOpenMenu(item.id)
        else { return nil }
        return indexPath
    }

    private func windowFrame(ofRow id: String) -> CGRect? {
        guard let window = tableView.window, let indexPath = indexPath(of: id),
              let cell = tableView.cellForRow(at: indexPath)
        else { return nil }
        return cell.convert(cell.bounds, to: window)
    }

    // MARK: - Timestamp reveal

    /// A swipe left where no row is, for example between two days. Rows have their own surfaces
    /// for the same gesture.
    @objc private func revealTimestamps(_ recognizer: UIPanGestureRecognizer) {
        let value = ThreadChatDragValue(recognizer: recognizer, in: tableView)
        switch recognizer.state {
        case .began:
            timestampRevealPassedMinimumDistance = false
            timestampRevealChanged(value)
        case .changed:
            timestampRevealChanged(value)
        case .ended:
            timestampRevealChanged(value)
            timestampRevealFinished(value)
        case .possible:
            break
        default:
            timestampRevealFinished(value)
        }
    }

    private func timestampRevealChanged(_ value: ThreadChatDragValue) {
        if !timestampRevealPassedMinimumDistance {
            guard ThreadChatPanGestureResolver.hasPassedMinimumDistance(
                translation: value.translation,
                minimumDistance: ThreadChatTimestampRevealResolver.minimumDistance
            ) else { return }
            timestampRevealPassedMinimumDistance = true
        }
        onTimestampRevealChanged(value)
    }

    private func timestampRevealFinished(_ value: ThreadChatDragValue) {
        if timestampRevealPassedMinimumDistance { onTimestampRevealEnded(value) }
        timestampRevealPassedMinimumDistance = false
    }

    private func timestampRevealShouldBegin(_ recognizer: UIPanGestureRecognizer) -> Bool {
        let location = recognizer.location(in: tableView)
        guard tableView.bounds.contains(location), tableView.indexPathForRow(at: location) == nil else { return false }
        let velocity = recognizer.velocity(in: tableView.window ?? tableView)
        return ThreadChatPanGestureResolver.hasDirectionalHorizontalIntent(
            velocity: CGSize(width: velocity.x, height: velocity.y),
            direction: .left
        )
    }

    // MARK: - Delegate

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        switch recognizer {
        case is UILongPressGestureRecognizer: menuRow(at: recognizer.location(in: tableView)) != nil
        case let pan as ThreadChatDirectionalPanRecognizer: timestampRevealShouldBegin(pan)
        default: true
        }
    }

    func gestureRecognizer(
        _: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
