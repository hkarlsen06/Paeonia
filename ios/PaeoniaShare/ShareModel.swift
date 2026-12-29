import Foundation
import LocalAuthentication
import Observation

/// One opening of Paeonia in the share menu.
@Observable
final class ShareModel {
    enum Screen: Equatable {
        case waiting
        /// Nobody is signed in, there is no couple, or the subscription has lapsed. The app says which.
        case closed
        case choosing
        /// Nothing here can go to a chat, a story or Memories.
        case unsupported
        /// More than `SharedContent.mostMedia`.
        case tooMany
    }

    private(set) var screen = Screen.waiting
    /// App Lock is on. Nothing of the couple's shows, not even that there is one, whatever the screen is. What is
    /// being sealed goes on.
    private(set) var isLocked = false
    /// Hides everything for the picture in the app switcher: while the other app is in the background, and with App
    /// Lock on as soon as it isn't in front.
    private(set) var isCovered = false
    private(set) var content: SharedContent?
    private(set) var questions: [ShareDoor.Question] = []
    private(set) var places: Set<SharedParcel.Place> = []
    var memoryTitle = ""
    private(set) var isSending = false
    private(set) var hasFailed = false
    /// Nothing stops iOS from starting Paeonia for this, as far as can be known here.
    private(set) var sendsByItself = false

    /// Fixed for this opening, so a second tap on Send can't make a second parcel.
    @ObservationIgnored private let parcelID = UUID()
    @ObservationIgnored private let items: [NSExtensionItem]
    @ObservationIgnored private let folder: ShareFolder?
    @ObservationIgnored private var door: ShareDoor?
    @ObservationIgnored private var hasOpened = false
    @ObservationIgnored private var isAsking = false
    /// The other app has been in the background, so the next time it is in front the lock asks by itself.
    @ObservationIgnored private var wasAway = false
    @ObservationIgnored private var sendingChanged: ((Bool) -> Void)?
    @ObservationIgnored fileprivate var sending: Task<Void, any Error>?

    init(items: [NSExtensionItem], folder: ShareFolder? = .shared) {
        self.items = items
        self.folder = folder
    }

    func whenSendingChanges(_ handler: @escaping (Bool) -> Void) { sendingChanged = handler }

    // MARK: - Opening

    func start() async {
        guard !hasOpened, !isLocked else { return }
        if ShareAppLock.isOn {
            isLocked = true
            await unlock()
        } else {
            await open()
        }
    }

    func unlock() async {
        guard isLocked, !isAsking else { return }
        isAsking = true
        let isUnlocked = await ShareAppLock.unlock()
        isAsking = false
        guard isUnlocked, !wasAway else { return }
        isLocked = false
        if hasOpened { closeIfOver() } else { await open() }
    }

    /// The person may have signed out, or the couple ended, while they were away.
    private func closeIfOver() {
        if screen == .choosing, folder?.openDoor != door?.id { screen = .closed }
    }

    /// The app switcher, Control Center or the Face ID prompt. This alone never locks.
    func otherAppWillResignActive() {
        if ShareAppLock.isOn { isCovered = true }
    }

    /// Also with App Lock off, because the person can turn it on before they come back.
    func otherAppDidEnterBackground() {
        isCovered = true
        wasAway = true
        lockAfterAway()
    }

    func otherAppWillEnterForeground() { lockAfterAway() }

    func otherAppDidBecomeActive() {
        lockAfterAway()
        isCovered = false
        guard wasAway else { return }
        wasAway = false
        if isLocked { Task { await unlock() } } else { closeIfOver() }
    }

    private func lockAfterAway() {
        if wasAway, ShareAppLock.isOn { isLocked = true }
    }

    private func open() async {
        hasOpened = true
        // The keychain survives when the app is deleted. The file in the app group doesn't.
        guard let door = try? ShareKeychainItem.door.read().map({ try JSONDecoder().decode(ShareDoor.self, from: $0) }),
              door.id == folder?.openDoor
        else { return screen = .closed }
        self.door = door
        questions = door.questions
        // Something from a while ago that still waits says that iOS didn't start it then.
        sendsByItself = door.startsApp && !ProcessInfo.processInfo.isLowPowerModeEnabled
            && folder?.readyParcels().contains { $0.handedOverAt < .now.addingTimeInterval(-60) } == false
        content = await SharedContent.read(items)
        if content == nil { return screen = .unsupported }
        guard media.count <= SharedContent.mostMedia else {
            content = nil
            return screen = .tooMany
        }
        screen = .choosing
        for item in media {
            await item.look()
            // Ticked before the menu knew how long the video is.
            if !fitsStory { places.remove(.story) }
        }
    }

    // MARK: - Choosing

    var media: [SharedMedia] { content?.media ?? [] }

    /// The link or the text that goes with what is ticked now. A story and a memory take none.
    var text: String? { places.isEmpty || places.contains(where: \.isChat) ? content?.text : nil }

    /// Story and Memories hold photos and videos, not links or texts.
    var takesOnlyChats: Bool { media.isEmpty }

    /// A story's video runs for a minute at most.
    var fitsStory: Bool { media.allSatisfy { $0.fits(.story) } }

    /// Why nothing can be sent.
    var problem: LocalizedStringResource? {
        if media.contains(where: { $0.state == .unreadable }) { return .shareErrorUnreadable }
        if media.contains(where: { $0.state == .tooBig }) { return .shareGifTooBig }
        if media.contains(where: { !$0.fits(.chat) }) { return .shareVideoTooLong }
        if let text, text.unicodeScalars.count > SharedContent.longestText { return .shareTextTooLong }
        return hasFailed ? .shareErrorFailed : nil
    }

    var canSend: Bool {
        screen == .choosing && !isLocked && !isSending && !media.contains { $0.state != .ready || !$0.fits(.chat) }
            && (problem == nil || hasFailed)
    }

    func toggle(_ place: SharedParcel.Place) {
        hasFailed = false
        if places.remove(place) == nil { places.insert(place) }
    }

    // MARK: - Sending

    /// With nothing ticked it goes to "Just us", as the button says. True when the app has it.
    func send() async -> Bool {
        guard canSend, let door, let folder, let content else { return false }
        isSending = true
        hasFailed = false
        sendingChanged?(true)
        defer {
            isSending = false
            sendingChanged?(false)
        }
        let order: [SharedParcel.Place] = [.justUs, .story, .memories] + questions.map { .question($0.id) }
        let chosen = order.filter { places.contains($0) }
        var parcel = SharedParcel(id: parcelID, sharedAt: .now, places: chosen.isEmpty ? [.justUs] : chosen)
        parcel.memoryTitle = memoryTitle
        let sending = Task { [parcel] in
            try await SharePacker.handOver(content, as: parcel, through: door, in: folder)
        }
        self.sending = sending
        do {
            try await sending.value
        } catch is CancellationError {
            return false
        } catch {
            if folder.openDoor != door.id { screen = .closed } else { hasFailed = true }
            return false
        }
        return true
    }
}

extension ShareModel {
    /// The person changed their mind while a film was being made ready. Returns when nothing of it is left.
    func stopSending() async {
        sending?.cancel()
        _ = await sending?.result
    }
}

/// The app's own lock, as the person set it in Paeonia.
enum ShareAppLock {
    /// Off when nobody has turned it on, which is when there is no value. On when the value is something else than
    /// yes or no, so nothing shows by mistake.
    static var isOn: Bool {
        guard let defaults = UserDefaults(suiteName: ShareFolder.appGroup) else { return true }
        guard let value = defaults.object(forKey: "paeonia.appLock.enabled") else { return false }
        return value as? Bool ?? true
    }

    /// Face ID, Touch ID or the phone's passcode, every time the share menu opens or comes back.
    static func unlock() async -> Bool {
        // iOS refuses to ask before the menu is all the way up, so this waits for that, for two seconds at most.
        for _ in 0..<20 {
            do {
                return try await LAContext().evaluatePolicy(
                    .deviceOwnerAuthentication, localizedReason: String(localized: .shareLockedReason))
            } catch LAError.notInteractive {
                try? await Task.sleep(for: .milliseconds(100))
            } catch {
                return false
            }
        }
        return false
    }
}
