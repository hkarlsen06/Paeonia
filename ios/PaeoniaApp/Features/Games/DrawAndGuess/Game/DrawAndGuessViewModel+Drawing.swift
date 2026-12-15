import PencilKit
import QuartzCore
import SwiftUI

// The partner's drawing: fetching it, playing it back, and telling the server
// when the guesser first saw it.
extension DrawAndGuessViewModel {
    // MARK: - Loading

    /// The waits before each new try of a drawing download that failed.
    static let drawingDownloadRetryDelays: [Duration] = [.seconds(1), .seconds(3)]

    /// Fetches the sent drawing file, for the guesser to replay and for the drawer's
    /// own screen after a relaunch. It waits while the screen is closed or the
    /// app is in the background.
    func loadDrawingIfNeeded() {
        guard isActive, !isStopped, let userID = currentUserID, let round, let assetID = round.drawingMediaAssetID,
              loadedAssetID != assetID, loadingAssetID != assetID
        else { return }
        // A guesser who watched the drawing live already has it until the round ends
        // or the drawer leaves and the live canvas empties.
        if !round.isDrawer(userID), !round.isFinished, isWatchingLiveCanvas(of: round) { return }

        let transfer = dependencies.drawingTransfer
        let use = GameDrawingUse.drawAndGuess(roundID: round.id, drawerID: round.drawerUserID)
        guard let download = GameDrawingDownload(
            assetID, use: use, store: dependencies.drawingStore, transfer: transfer
        ) else { drawingLoadFailed = true; return }
        loadingAssetID = assetID
        drawingLoadFailed = false
        // A drawing already on the phone shows in the same update, so a reveal
        // that opens directly never starts on an empty square.
        if let cached = download.cached() {
            finishLoading(download, ownerUserID: userID, data: cached, cached: true)
            return
        }
        isLoadingDrawing = true
        drawingLoadTask = Task { [weak self, sleep] in
            // A finished round gets no later change that would fetch it again,
            // so a dropped download is tried again here.
            var data = try? await transfer.downloadDrawing(mediaAssetID: assetID, use: use)
            for delay in Self.drawingDownloadRetryDelays where data == nil {
                do { try await sleep(delay) } catch { return }
                guard download.isCurrent, self?.loadingAssetID == assetID else { break }
                data = try? await transfer.downloadDrawing(mediaAssetID: assetID, use: use)
            }
            guard !Task.isCancelled else { return }
            self?.finishLoading(download, ownerUserID: userID, data: data)
        }
    }

    /// The guesser watched this round live, the drawer is still in the live room,
    /// and the room holds all of the drawer's strokes. The live room clears the
    /// canvas when the drawer leaves, and the guesser then needs the sent drawing.
    /// A canvas left over from before a drop can miss strokes, so it counts only
    /// once a snapshot caught it up.
    ///
    /// The drawer stays in the room as `drawing` after tapping Done, but no
    /// longer has a canvas to answer a snapshot request. A guesser who comes
    /// back (a push, or the app returning from the background) joins an empty
    /// room. Without the strokes check that guesser would look at the empty live
    /// canvas and never download the drawing. A replay that is already playing
    /// never goes back to the live canvas.
    func isWatchingLiveCanvas(of round: DrawAndGuessRoundView) -> Bool {
        watchedLiveRoundIDs.contains(round.id)
            && !isReplayReady
            && live?.partnerActivity == .drawing
            && live?.isPartnerCanvasCaughtUp == true
            && live?.partnerCanvasDrawing?.strokes.isEmpty == false
    }

    /// Stops a fetch that is still running, and forgets that it was.
    func cancelDrawingLoad() {
        drawingLoadTask?.cancel()
        drawingLoadTask = nil
        loadingAssetID = nil
        isLoadingDrawing = false
    }

    private func finishLoading(_ download: GameDrawingDownload, ownerUserID: UUID, data: Data?, cached: Bool = false) {
        // A fetch that outlived its round, or this person's session, writes nothing.
        let assetID = download.assetID
        guard loadingAssetID == assetID, currentUserID == ownerUserID else { return }
        loadingAssetID = nil
        drawingLoadTask = nil
        isLoadingDrawing = false
        guard let round, round.drawingMediaAssetID == assetID,
              download.use == .drawAndGuess(roundID: round.id, drawerID: round.drawerUserID) else { return }
        guard download.isCurrent, let data, let decoded = try? PKDrawing(data: data),
              cached ? download.isCurrent : download.keep(data) else {
            // Every try failed. "Try again", the screen coming back, or the next
            // state change fetches it again.
            drawingLoadFailed = true
            return
        }
        drawingLoadFailed = false
        downloadedDrawing = decoded
        loadedAssetID = assetID
        // The drawer's final drawing replaces what the live room showed.
        liveSnapshots[round.id] = nil
        dependencies.drawingStore.removeLiveSnapshot(ownerUserID: ownerUserID, roundID: round.id)
        loadedDrawingVersion += 1
        replayTimeline = GameReplayTimeline(drawing: decoded)
        startReplayIfNeeded()
        markSeenIfNeeded()
        // The drawer may already follow the partner's replay, which needed this drawing.
        updatePartnerGuess()
    }

    // MARK: - Replay

    /// Starts the replay the first time the guesser can see it. When the guesser
    /// watched the drawing live, the live canvas stays and there is no replay.
    /// It waits while the screen is closed or the app is in the background.
    func startReplayIfNeeded() {
        guard isActive, !isStopped, phase == .guessing, let round else { return }
        if isWatchingLiveCanvas(of: round) {
            guessSource = .live
            isReplayReady = false
            return
        }
        guessSource = .replay
        guard replayClock == nil, let timeline = replayTimeline,
              loadedAssetID == round.drawingMediaAssetID
        else { return }
        replayClock = GameReplayClock(duration: timeline.duration, startingAt: monotonicNow())
        isReplayReady = true
        isFastForwarding = false
    }

    /// "Try again" on the drawing that could not load.
    func retryLoadingDrawing() {
        drawingLoadFailed = false
        loadDrawingIfNeeded()
    }

    /// The round ended, so the rest of the drawing shows at once.
    func finishReplayIfNeeded() {
        guard phase == .reveal, var clock = replayClock, !clock.isFinished(at: monotonicNow()) else { return }
        clock.finish(at: monotonicNow())
        replayClock = clock
        isFastForwarding = false
    }

    /// "Show the whole drawing" for VoiceOver.
    func showWholeDrawing() {
        guard var clock = replayClock else { return }
        clock.finish(at: monotonicNow())
        replayClock = clock
        isFastForwarding = false
    }

    /// How far the replay has come, from 0 to 1, for the progress line.
    func replayProgress(atWall wall: TimeInterval) -> Double {
        guard let clock = replayClock, clock.duration > 0 else { return 0 }
        return min(1, clock.replayTime(at: wall) / clock.duration)
    }

    func isReplayFinished(atWall wall: TimeInterval) -> Bool {
        replayClock?.isFinished(at: wall) ?? false
    }

    /// The guesser's replay for `GameReplaySurface`.
    var replayFrames: GameReplayFrames {
        GameReplayFrames(
            playback: { [weak self] wall in
                guard let self, isReplayReady, let timeline = replayTimeline, let clock = replayClock
                else { return nil }
                return .init(timeline: timeline, time: clock.replayTime(at: wall))
            },
            isFinished: { [weak self] wall in self?.isReplayFinished(atWall: wall) ?? false }
        )
    }

    /// Hold to fast-forward, release to go back to the drawn pace.
    func setFastForward(_ isOn: Bool) {
        guard var clock = replayClock, isFastForwarding != isOn else { return }
        clock.setRate(isOn ? GameReplayClock.fastForwardRate : 1, at: monotonicNow())
        replayClock = clock
        isFastForwarding = isOn
    }

    // MARK: - First look

    /// Tells the server when the guesser first saw the drawing. The speed
    /// bonus counts from it. The first call wins on the server. Nothing is
    /// seen while the screen is closed or the app is in the background. A live
    /// canvas counts once the drawer's first stroke is on it, so a drawer who
    /// has not started yet does not use up the guesser's bonus time. Someone who
    /// follows the drawing by its description has nothing to go on while the drawer
    /// still draws, because the description comes with the finished drawing, so
    /// their first look is the finished drawing.
    func markSeenIfNeeded() {
        guard isActive, !isStopped,
              let userID = currentUserID, let round, !round.isFinished, round.guesserUserID == userID,
              round.guesserFirstSeenAt == nil, !markedSeenRoundIDs.contains(round.id)
        else { return }
        switch phase {
        case .watchingLive:
            guard live?.partnerActivity == .drawing, live?.hasPartnerStrokes == true else { return }
            watchedLiveRoundIDs.insert(round.id)
            guard !followsDrawingByDescription else { return }
        case .guessing:
            guard isReplayReady || guessSource == .live else { return }
        default:
            return
        }
        markedSeenRoundIDs.insert(round.id)
        // A retry after a failed call keeps the first look, so the bonus window closes on time.
        if localFirstSeenAt[round.id] == nil {
            localFirstSeenAt[round.id] = dependencies.now()
        }
        updateSpeedBonus()
        let gateway = gateway
        let roundID = round.id
        Task { [weak self] in
            do {
                _ = try await gateway.markRoundSeen(roundID: roundID)
            } catch {
                // Try again on the next change.
                self?.markedSeenRoundIDs.remove(roundID)
            }
        }
    }
}
