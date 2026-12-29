import Foundation
import UIKit

/// How it went each time the app tried to take in a parcel that still waits.
nonisolated struct ShareTries: Codable, Equatable, Sendable {
    /// The app closed in the middle of the last try. The parcel may be the reason, so the next try waits until the
    /// app has been on the screen for a moment.
    var isHeldBack = false
    /// Times the app closed in the middle while it was on the screen. In the background iOS closes it for reasons
    /// of its own, so those don't count.
    var crashes = 0
    /// Days with a try that failed, as on a full phone. When the parcel only waits, for the subscription or for the
    /// couple's keys, there is no try.
    var failedDays = 0
    var lastFailure: Date?

    var isHopeless: Bool { crashes >= 3 || failedDays >= 7 }

    mutating func addFailure(at date: Date) {
        if lastFailure.map({ Calendar.current.isDate($0, inSameDayAs: date) }) != true { failedDays += 1 }
        lastFailure = date
    }
}

/// One try. It is noted before it starts, or a parcel that makes the app crash would keep Paeonia from opening.
@MainActor
final class ShareTry {
    private let parcel: UUID
    private let folder: ShareFolder
    private let before: ShareTries
    private var task: BackgroundTaskToken?
    private let center: NotificationCenter
    private var observer: (any NSObjectProtocol)?

    init(_ parcel: UUID, in folder: ShareFolder, isOnScreen: Bool, center: NotificationCenter = .default) {
        self.parcel = parcel
        self.folder = folder
        self.center = center
        before = folder.tries(of: parcel)
        var tries = before
        tries.isHeldBack = true
        if isOnScreen { tries.crashes += 1 }
        folder.setTries(tries, of: parcel)
        // From then on iOS may close the app at any time, which says nothing about the parcel.
        observer = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { [weak self] _ in MainActor.assumeIsolated { self?.takeBack() } }
        task = BackgroundTaskToken(name: "Take in a share") { [weak self] in self?.takeBack() }
    }

    /// As if the try never was.
    func takeBack() { folder.setTries(before, of: parcel) }

    /// True when it has failed so often that it is time to give up.
    func fail(at date: Date) -> Bool {
        var tries = before
        tries.isHeldBack = false
        tries.addFailure(at: date)
        folder.setTries(tries, of: parcel)
        return tries.isHopeless
    }

    func end() {
        task?.end()
        if let observer { center.removeObserver(observer) }
        observer = nil
    }
}

nonisolated extension ShareFolder {
    private func triesFile(_ parcel: UUID) -> URL { root.appending(path: "tries/\(parcel.uuidString)") }
    private var lostFile: URL { root.appending(path: "lost") }

    func tries(of parcel: UUID) -> ShareTries {
        (try? Data(contentsOf: triesFile(parcel))).flatMap { try? JSONDecoder().decode(ShareTries.self, from: $0) }
            ?? ShareTries()
    }

    func setTries(_ tries: ShareTries, of parcel: UUID) {
        guard tries != ShareTries() else { return forgetTries(of: parcel) }
        let file = triesFile(parcel)
        // The folder's own folder goes at a sign-out, and nothing may bring it back.
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: false)
        try? JSONEncoder().encode(tries).write(
            to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func forgetTries(of parcel: UUID) { try? FileManager.default.removeItem(at: triesFile(parcel)) }

    /// Something was given up, and the person doesn't know yet.
    func noteLost() { try? Data().write(to: lostFile) }

    /// True once.
    func takeLost() -> Bool { (try? FileManager.default.removeItem(at: lostFile)) != nil }
}
