import Foundation

// The page: the story as the page draws it, and the lines that write themselves in.
extension StoryChainViewModel {
    /// The page tells the view model that the line finished writing itself in.
    func arrivalFinished(lineID: UUID) {
        guard arrivingLineID == lineID else { return }
        arrivingLineID = nil
        recompute()
    }

    // MARK: - Building the page

    func makePage() -> StoryChainPageContent {
        guard let userID = currentUserID, let story else {
            return StoryChainPageContent(opening: nil, lines: [], ghost: nil, arrivingLineID: nil)
        }
        var lines = story.story.pageContent(
            currentUserID: userID,
            youName: participants.currentName,
            partnerName: participants.partnerName
        ).lines
        // A line the partner sent live shows before Convex has it. The same line
        // from Convex then replaces it with the same id, so nothing moves.
        if let sent = liveSentLine {
            lines.append(pageLine(
                id: sent.lineID ?? UUID(),
                number: sent.number,
                text: sent.text,
                isMine: false,
                previousDare: story.story.lines.last?.dareWord,
                createdAt: partnerMessage?.receivedAt ?? now
            ))
        }
        return StoryChainPageContent(
            opening: story.story.openingText,
            lines: lines,
            ghost: partnerGhost,
            arrivingLineID: arrivingLineID
        )
    }

    private func pageLine( // swiftlint:disable:this function_parameter_count
        id: UUID,
        number: Int,
        text: String,
        isMine: Bool,
        previousDare: String?,
        createdAt: Date
    ) -> StoryChainPageLine {
        StoryChainPageLine(
            id: id,
            number: number,
            text: text,
            isMine: isMine,
            // Only a dare the line really contains is underlined.
            usedDare: previousDare.flatMap { StoryChainRules.lineUses(text, dare: $0) ? $0 : nil },
            authorName: isMine ? participants.currentName : participants.partnerName,
            createdAt: createdAt
        )
    }

    // MARK: - Arrivals

    /// A line already watched live settles into place without replaying it.
    func beginArrival(of lineID: UUID, number: Int) {
        animatedLineIDs.insert(lineID)
        if let story, watchedDraftKey == StoryChainWritingKey(storyID: story.id, number: number) {
            return
        }
        arrivingLineID = lineID
        arrivalStartedOnPartnersTurn = phase == .waitingForLine
    }

    /// The phase the bottom of the page shows. A line the partner sent while this
    /// person waited lands before the composer or the title field rises in, even
    /// when the server passed the turn while the line was still writing itself in.
    var bottomPhase: StoryChainPhase {
        guard page.arrivingLineID != nil, arrivalStartedOnPartnersTurn,
              phase == .writing || phase == .naming
        else { return phase }
        return .waitingForLine
    }

    /// The screen is open and it is this person's turn to write or name. The
    /// partner's newest line writes itself in once unless its draft was visible.
    func startArrivalIfNeeded() {
        guard isRunning, isActive, arrivingLineID == nil, phase == .writing || phase == .naming,
              let line = story?.story.lines.last, line.authorUserID != currentUserID,
              !animatedLineIDs.contains(line.id)
        else { return }
        beginArrival(of: line.id, number: line.number)
    }
}
