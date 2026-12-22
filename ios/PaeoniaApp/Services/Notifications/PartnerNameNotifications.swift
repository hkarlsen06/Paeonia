import Foundation
import Synchronization

/// Keeps the partner's name where the notification extension reads it, for a person who turned on
/// `NotificationPreferenceKind.partnerName`. The file exists only while the setting is on.
nonisolated final class PartnerNameNotifications: Sendable {
    static let shared = PartnerNameNotifications(file: NotificationPartnerName.fileURL)

    /// The person has answered the card on Us, or had the setting on once.
    static let offerAnsweredKey = "paeonia.partnerNameNotifications.offerAnswered"

    private struct State {
        /// Nil until this phone has read the setting. The file then says what it was.
        var isOn: Bool?
        var name: String?
    }

    let file: URL?
    private let defaults: UserDefaults
    private let state = Mutex(State())

    init(file: URL?, defaults: UserDefaults = .standard) {
        self.file = file
        self.defaults = defaults
    }

    /// The setting as the server has it.
    func remember(_ isOn: Bool) {
        if isOn { defaults.set(true, forKey: Self.offerAnsweredKey) }
        state.withLock {
            $0.isOn = isOn
            save($0)
        }
    }

    /// What this person calls their partner now. Nil while the app shows nothing private, which
    /// leaves the file alone.
    func follow(_ name: String?) {
        state.withLock {
            $0.name = name?.trimmedNonEmpty
            save($0)
        }
    }

    /// For a privacy purge. A setting read that finishes later finds no name to write.
    func forget() {
        state.withLock {
            $0 = State()
            removeFile()
        }
    }

    private func save(_ state: State) {
        guard let file else { return }
        if state.isOn == false {
            removeFile()
            return
        }
        let saved = NotificationPartnerName.read(from: file)
        guard let name = state.name, name != saved, state.isOn == true || saved != nil else { return }
        try? AppStoragePrivacy.write(Data(name.utf8), to: file)
    }

    private func removeFile() {
        guard let file else { return }
        try? FileManager.default.removeItem(at: file)
    }
}
