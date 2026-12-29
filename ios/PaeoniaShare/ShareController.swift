import SwiftUI
import UIKit

/// Paeonia in iOS's share menu. iOS makes one for each time the menu opens.
@objc(ShareController) final class ShareController: UIViewController {
    private var model: ShareModel?
    private var isDone = false
    private var observers: [any NSObjectProtocol] = []
    /// How many are open now. iOS can show two from the same process.
    private static var open = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        Self.open += 1
        SharedContent.removeLeftovers()
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let model = ShareModel(items: items)
        self.model = model
        follow(.NSExtensionHostWillResignActive) { $0.otherAppWillResignActive() }
        follow(.NSExtensionHostDidEnterBackground) { $0.otherAppDidEnterBackground() }
        follow(.NSExtensionHostWillEnterForeground) { $0.otherAppWillEnterForeground() }
        follow(.NSExtensionHostDidBecomeActive) { $0.otherAppDidBecomeActive() }
        let screen = UIHostingController(rootView: ShareScreen(model: model, actions: ShareScreen.Actions(
            close: { [weak self] in self?.close() },
            finish: { [weak self] in self?.finish() },
            openApp: { [weak self] in self?.openApp() }
        )))
        addChild(screen)
        screen.view.frame = view.bounds
        screen.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(screen.view)
        screen.didMove(toParent: self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // A swipe down must not lose what is being sealed.
        model?.whenSendingChanges { [weak self] in self?.isModalInPresentation = $0 }
    }

    isolated deinit {
        Self.open -= 1
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// What happens to the app the menu is open in. Done in the same turn, so it shows in the app switcher's picture.
    /// On an iPad this process can have a menu in each of two apps, and hears about both. Only what is surely about
    /// the other one is left out, so the lock never depends on what iOS sends along.
    private func follow(_ name: Notification.Name, _ change: @escaping @MainActor (ShareModel) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
            [weak self] notification in
            let sender = (notification.object as? NSExtensionContext).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let model = self.model else { return }
                if let sender, let own = self.extensionContext, sender != ObjectIdentifier(own) { return }
                change(model)
            }
        })
    }

    /// Nothing was handed over.
    private func close() {
        guard !isDone else { return }
        isDone = true
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    /// iOS starts Paeonia for the share only when this process is gone (`ShareWake`), and otherwise keeps it for as
    /// long as the other app is in front. Nothing is left to do here, since the parcel is handed over.
    private func finish() {
        guard !isDone else { return }
        isDone = true
        extensionContext?.completeRequest(returningItems: nil) { @Sendable _ in
            // The menu slides away first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if Self.open <= 1 { exit(0) } }
        }
    }

    private func openApp() {
        guard let url = URL(string: "paeonia://") else { return }
        view.window?.windowScene?.open(url, options: nil) { [weak self] _ in self?.close() }
    }
}
