import AVFoundation
import Foundation
@preconcurrency import LiveCommunicationKit
import UIKit

/// The system call UI (LiveCommunicationKit): the Lock Screen, the Dynamic Island and Recents.
final class LiveCommunicationCallSystem: CallSystem {
    private(set) weak var delegate: (any CallSystemDelegate)?
    /// LiveCommunicationKit's manager is safe to call from any thread, but is not marked
    /// `Sendable`, and its async methods leave the main actor.
    nonisolated(unsafe) private let manager: ConversationManager
    private let managerDelegate = ConversationDelegate()
    /// The calls the app asked the system to start. A start for any other call is the system's own.
    private var startsAsked: Set<UUID> = []

    init() {
        manager = ConversationManager(configuration: ConversationManager.Configuration(
            ringtoneName: CallSound.ring.fileName,
            iconTemplateImageData: Self.iconTemplate(),
            maximumConversationGroups: 1,
            maximumConversationsPerConversationGroup: 1,
            includesConversationInRecents: true,
            supportsVideo: true,
            // Contact cards need email support. iOS can then offer Paeonia on other cards too.
            supportedHandleTypes: [.generic, .emailAddress]
        ))
    }

    /// The Paeonia mark on the system call screen's button that opens the app. The system uses
    /// only the alpha, on a square of 40 points. Cached on disk per app build so cold launch
    /// reads ~1.5 KB instead of rasterizing and PNG-encoding on the main thread every launch.
    private static func iconTemplate() -> Data? {
        let cacheURL = iconTemplateCacheURL()
        if let cacheURL, let cached = try? Data(contentsOf: cacheURL), !cached.isEmpty {
            return cached
        }
        let mark = UIImage(resource: .paeoniaMark)
        let side: CGFloat = 120
        let width = side * 0.9
        let height = width * mark.size.height / mark.size.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { _ in
            mark.draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
        }
        if let cacheURL, !png.isEmpty {
            Task.detached(priority: .utility) {
                try? png.write(to: cacheURL, options: .atomic)
            }
        }
        return png
    }

    private static func iconTemplateCacheURL() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
        let safeVersion = version.replacingOccurrences(of: "/", with: "_")
        return caches.appending(path: "call-icon-template-\(safeVersion).png")
    }

    func start(delegate: any CallSystemDelegate) {
        self.delegate = delegate
        managerDelegate.system = self
        manager.delegate = managerDelegate
    }

    func startOutgoing(_ conversationID: UUID, to handle: Handle, isVideo: Bool) async throws {
        startsAsked.insert(conversationID)
        try await manager.perform([
            StartConversationAction(conversationUUID: conversationID, handles: [handle], isVideo: isVideo),
        ])
    }

    func reportIncoming(_ conversationID: UUID, from handle: Handle, isVideo: Bool) async throws {
        try await manager.reportNewIncomingConversation(
            uuid: conversationID,
            update: Conversation.Update(members: [handle], capabilities: isVideo ? [.video] : [])
        )
    }

    func reportConnecting(_ conversationID: UUID) {
        report(.conversationStartedConnecting(.now), for: conversationID)
    }

    func reportConnected(_ conversationID: UUID, at date: Date) {
        report(.conversationConnected(date), for: conversationID)
    }

    /// Says whether the call shows video, and never allows pausing or merging.
    func reportUpdated(_ conversationID: UUID, hasVideo: Bool) {
        report(.conversationUpdated(Conversation.Update(capabilities: hasVideo ? [.video] : [])), for: conversationID)
    }

    func reportRenamed(_ conversationID: UUID, to handle: Handle) {
        report(.conversationUpdated(Conversation.Update(members: [handle])), for: conversationID)
    }

    func reportEnded(_ conversationID: UUID, reason: CallEndReason) {
        guard reason != .movedElsewhere else {
            // iOS shows its own "unavailable" sheet over the app for an outgoing call that the
            // other side ends before it connects, whatever the reason, so the engine ends such a call
            // with `requestEnd`. A call that moved to another device ends here the same way,
            // connected or not, since a ring the person moved is such an outgoing call.
            Task { try? await requestEnd(conversationID) }
            return
        }
        report(.conversationEnded(.now, Self.systemReason(reason)), for: conversationID)
    }

    func requestJoin(_ conversationID: UUID) async throws {
        try await manager.perform([JoinConversationAction(conversationUUID: conversationID)])
    }

    func requestEnd(_ conversationID: UUID) async throws {
        try await manager.perform([EndConversationAction(conversationUUID: conversationID)])
    }

    func requestMute(_ conversationID: UUID, isMuted: Bool) async throws {
        try await manager.perform([MuteConversationAction(conversationUUID: conversationID, isMuted: isMuted)])
    }

    private func report(_ event: Conversation.Event, for conversationID: UUID) {
        guard let conversation = manager.conversations.first(where: { $0.uuid == conversationID }) else { return }
        manager.reportConversationEvent(event, for: conversation)
    }

    private static func systemReason(_ reason: CallEndReason) -> Conversation.EndedReason {
        switch reason {
        case .hungUp, .noAnswer, .couldNotRing, .partnerCouldNotAnswer:
            .remoteEnded
        case .missed:
            .unanswered
        // `reportEnded` ends a moved call itself, so `.movedElsewhere` never reaches here.
        case .answeredElsewhere, .movedElsewhere:
            .joinedElsewhere
        case .declinedElsewhere:
            .declinedElsewhere
        case .failed:
            .failed
        }
    }

    // MARK: The manager's callbacks

    fileprivate func perform(_ action: ConversationAction) {
        guard let request = request(for: action) else {
            // Paeonia calls cannot pause, merge, play tones or translate.
            action.fail()
            return
        }
        delegate?.handle(request)
    }

    fileprivate func timedOut(_ action: ConversationAction) {
        if let request = request(for: action) {
            delegate?.handleTimeout(request)
        }
    }

    private func request(for action: ConversationAction) -> CallSystemRequest? {
        let kind: CallSystemAction
        let fulfill: () -> Void
        switch action {
        case let action as StartConversationAction:
            kind = if startsAsked.contains(action.conversationUUID) {
                .start
            } else {
                .startFromSystem(handle: action.handles.first?.value, isVideo: action.isVideo)
            }
            fulfill = { action.fulfill(dateStarted: .now) }
        case let action as JoinConversationAction:
            kind = .join
            fulfill = { action.fulfill(dateConnected: .now) }
        case let action as EndConversationAction:
            kind = .end
            fulfill = { action.fulfill(dateEnded: .now) }
        case let action as MuteConversationAction:
            kind = .mute(action.isMuted)
            fulfill = { action.fulfill() }
        default:
            return nil
        }
        return CallSystemRequest(action: kind, conversationID: action.conversationUUID, fulfill: fulfill) {
            action.fail()
        }
    }
}

/// Receives LiveCommunicationKit's callbacks, which may arrive on any thread, and hands each to
/// the call system on the main thread in the order they came.
private nonisolated final class ConversationDelegate: ConversationManagerDelegate, @unchecked Sendable {
    /// Set once at launch. Read on the main thread only.
    nonisolated(unsafe) weak var system: LiveCommunicationCallSystem?

    func conversationManager(_ manager: ConversationManager, conversationChanged conversation: Conversation) {}

    func conversationManagerDidBegin(_ manager: ConversationManager) {}

    func conversationManagerDidReset(_ manager: ConversationManager) {
        onMain { $0.delegate?.systemReset() }
    }

    func conversationManager(_ manager: ConversationManager, perform action: ConversationAction) {
        nonisolated(unsafe) let action = action
        onMain { $0.perform(action) }
    }

    func conversationManager(_ manager: ConversationManager, timedOutPerforming action: ConversationAction) {
        nonisolated(unsafe) let action = action
        onMain { $0.timedOut(action) }
    }

    func conversationManager(_ manager: ConversationManager, didActivate audioSession: AVAudioSession) {
        onMain { $0.delegate?.audioActivated(audioSession) }
    }

    func conversationManager(_ manager: ConversationManager, didDeactivate audioSession: AVAudioSession) {
        onMain { $0.delegate?.audioDeactivated(audioSession) }
    }

    private func onMain(_ body: @escaping @MainActor (LiveCommunicationCallSystem) -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                if let system { body(system) }
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let system = self.system { body(system) }
                }
            }
        }
    }
}
