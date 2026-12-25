import Foundation

// Starting and stopping: the screen appeared or went away, and the app moved to
// the background.
extension MindMeldViewModel: GameScreenModel {
    var kind: GameKind { .mindMeld }

    /// The game screen went away.
    func stop(preservingPresentation: Bool = false) {
        guard isRunning else { return }
        // A reveal the person watched to its verdict is seen, as the design says
        // for leaving it with back. The queued marks outlive the screen.
        if !preservingPresentation, phase == .reveal, let id = resolution.round?.id, settledRevealRoundID == id {
            continueFromReveal()
        }
        isRunning = false
        isStopped = true
        attentionCue.reset()
        cancelTasks()
        loops.endHeartbeat()
        sendTyping(false)
        stopLive()
        showsPartnerRestartedNote = false
    }

    /// The app moved to the background or came back while the screen is open.
    func scenePhaseChanged(isActive newValue: Bool) {
        guard isRunning, newValue != isActive else { return }
        isActive = newValue
        if newValue {
            loops.beginHeartbeat()
            startLive()
            recompute()
            loops.refresh { [weak self] in await self?.refresh() }
        } else {
            loops.endHeartbeat()
            sendTyping(false)
            stopLive()
        }
    }

    func cancelTasks() {
        loops.cancelFollowing()
        for task in [startTask, typingIdleTask, partnerTypingTask] {
            task?.cancel()
        }
        startTask = nil
        typingIdleTask = nil
        partnerTypingTask = nil
        partnerTypingRound = nil
    }
}
