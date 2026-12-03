import SwiftUI
import UIKit

/// The ••• menu's button, which UIKit draws over the glass circle so the call hears when the menu opens and
/// closes: the controls stay while it is open. SwiftUI's `Menu` says neither, and its items' `onAppear` fires
/// only at the first open.
struct CallMoreMenu: UIViewRepresentable {
    struct Item {
        let title: String
        let symbol: String
        let identifier: String
        /// A second line under the title, for what the item does beyond its name.
        var subtitle: String?
        var isEnabled = true
        let action: () -> Void
    }

    let label: String
    let items: [Item]
    let setOpen: (Bool) -> Void

    func makeUIView(context: Context) -> MenuButton {
        let button = MenuButton()
        button.showsMenuAsPrimaryAction = true
        button.accessibilityIdentifier = "calls.more"
        return button
    }

    /// The whole glass circle, which an empty button's own size of nothing would not cover.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MenuButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateUIView(_ button: MenuButton, context: Context) {
        button.setOpen = setOpen
        button.accessibilityLabel = label
        button.menu = UIMenu(children: items.map { item in
            let action = UIAction(
                title: item.title, image: UIImage(systemName: item.symbol),
                attributes: item.isEnabled ? [] : .disabled
            ) { _ in item.action() }
            action.accessibilityIdentifier = item.identifier
            action.subtitle = item.subtitle
            return action
        })
    }

    final class MenuButton: UIButton {
        var setOpen: (Bool) -> Void = { _ in }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            setOpen(true)
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            setOpen(false)
        }
    }
}
