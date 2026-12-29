import Foundation
import LocalAuthentication
import Observation

/// One opening of Paeonia in the share menu.
@Observable
final class ShareModel {
    enum Screen: Equatable {
        case waiting
        /// App Lock is on. Nothing of the couple's shows, and nothing is read, before it is unlocked.
        case locked
        /// Nobody is signed in, there is no couple, or the subscription has lapsed. The app says which.
        case closed
        case choosing
        /// Nothing here can go to a chat, a story or Memories.
        case unsupported
        /// More than `SharedContent.mostMedia`.
        case tooMany
    }

    private(set) var screen = Screen.waiting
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
    @ObservationIgnored private var sendingChanged: ((Bool) -> Void)?
    @ObservationIgnored fileprivate var sending: Task<Void, any Error>?

    init(items: [NSExtensionItem], folder: ShareFolder? = .shared) {
        self.items = items
        self.folder = folder
    }

    func whenSendingChanges(_ handler: @escaping (Bool) -> Void) { sendingChanged = handler }

    // MARK: - Opening

    func start() async {
        guard screen == .waiting else { return }
        guard folder?.openDoor != nil else { return screen = .closed }
        if ShareAppLock.isOn {
            screen = .locked
            await unlock()
        } else {
            await open()
        }
    }

    func unlock() async {
        guard screen == .locked, await ShareAppLock.unlock() else { return }
        await open()
    }

    private func open() async {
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
        if case .text = content { screen = .choosing }
        guard case let .media(media) = content else { return }
        guard media.count <= SharedContent.mostMedia else {
            content = nil
            return screen = .tooMany
        }
        screen = .choosing
        for item in media { await item.look() }
    }

    // MARK: - Choosing

    var media: [SharedMedia] { if case let .media(media) = content { media } else { [] } }

    /// Story and Memories hold photos and videos, not links or texts.
    var takesOnlyChats: Bool { media.isEmpty }

    /// A story's video runs for a minute at most.
    var fitsStory: Bool { media.allSatisfy { $0.fits(.story) } }

    /// Why nothing can be sent.
    var problem: LocalizedStringResource? {
        if media.contains(where: { $0.state == .unreadable }) { return .shareErrorUnreadable }
        if media.contains(where: { $0.state == .tooBig }) { return .shareGifTooBig }
        if media.contains(where: { !$0.fits(.chat) }) { return .shareVideoTooLong }
        if case let .text(text) = content, text.unicodeScalars.count > SharedContent.longestText {
            return .shareTextTooLong
        }
        return hasFailed ? .shareErrorFailed : nil
    }

    var canSend: Bool {
        screen == .choosing && !isSending && !media.contains { $0.state != .ready || !$0.fits(.chat) }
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
    /// On when the setting can't be read, so nothing shows by mistake.
    static var isOn: Bool {
        guard let defaults = UserDefaults(suiteName: ShareFolder.appGroup) else { return true }
        return defaults.bool(forKey: "paeonia.appLock.enabled")
    }

    /// Face ID, Touch ID or the phone's passcode, every time the share menu opens.
    static func unlock() async -> Bool {
        (try? await LAContext().evaluatePolicy(
            .deviceOwnerAuthentication, localizedReason: String(localized: .shareLockedReason))) == true
    }
}
