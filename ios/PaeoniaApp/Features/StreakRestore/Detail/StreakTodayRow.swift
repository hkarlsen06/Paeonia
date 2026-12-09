import SwiftUI

/// Today on the streak sheet: both partners' photos with a thread between them, and
/// who still has to do something before the day ends. Each half of the thread
/// belongs to one partner. It lights up in their colour once they have done
/// something, and until then it burns down toward their photo like a fuse. The
/// thread hangs slack and pulls tight as they show up, and glows once both have.
struct StreakTodayRow: View {
    let streak: CoupleStreak
    let people: StreakPeople

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// False until the sheet has had a beat to land, so the thread starts slack and
    /// pulls tight in front of the couple.
    @State private var settled = false

    private static let avatarSize: CGFloat = 44
    private static let threadLength: CGFloat = 136
    private static let threadWidth: CGFloat = 2
    private static let sparkWidth: CGFloat = 6
    private static let knotSize: CGFloat = 7
    /// How far the thread hangs below the photos' centres when neither has shown up.
    private static let slack: CGFloat = 18
    /// A full fuse is a whole day.
    private static let fuseLength: TimeInterval = 86_400

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let today = streak.today(at: timeline.date)
            VStack(spacing: PaeoniaSpacing.space16) {
                thread(today, now: timeline.date)
                    .accessibilityHidden(true)
                lines(today, now: timeline.date)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: today)
        }
        .onAppear(perform: settle)
    }

    private func thread(_ today: StreakToday, now: Date) -> some View {
        let fuse = today.deadline.map { min(max($0.timeIntervalSince(now) / Self.fuseLength, 0), 1) } ?? 0
        let bothDone = today.ownDone && today.partnerDone
        let doneCount = [today.ownDone, today.partnerDone].filter { $0 }.count
        let sag = settled ? Self.slack * [1, 0.55, 0][doneCount] : Self.slack
        return HStack(spacing: 0) {
            avatar(people.currentName, people.currentPhotoAssetID, tint: .paeoniaMe, done: today.ownDone)
            ZStack {
                threadHalf(.leading, sag: sag, done: today.ownDone, tint: .paeoniaMe, fuse: fuse)
                threadHalf(.trailing, sag: sag, done: today.partnerDone, tint: .paeoniaPartner, fuse: fuse)
                // The knot where the two halves meet, once the thread is tight.
                Circle()
                    .fill(PaeoniaPalette.petalLight)
                    .frame(width: Self.knotSize, height: Self.knotSize)
                    .shadow(color: PaeoniaPalette.petalLight.paeoniaShade(.dense), radius: 5)
                    .scaleEffect(bothDone && settled ? 1 : 0.01)
                    .opacity(bothDone && settled ? 1 : 0)
            }
            .frame(width: Self.threadLength, height: Self.avatarSize)
            .shadow(color: bothDone && settled ? PaeoniaPalette.petalLight.paeoniaShade(.strong) : .clear, radius: 6)
            avatar(people.partnerName, people.partnerPhotoAssetID, tint: .paeoniaPartner, done: today.partnerDone)
        }
        // Room below for the slack thread, so it does not run into the words.
        .padding(.bottom, Self.slack / 2)
    }

    @ViewBuilder
    private func threadHalf(
        _ side: StreakThreadHalf.Side, sag: CGFloat, done: Bool, tint: Color, fuse: Double
    ) -> some View {
        let half = StreakThreadHalf(side: side, sag: sag)
        if done {
            half.stroke(tint, style: StrokeStyle(lineWidth: Self.threadWidth, lineCap: .round))
        } else {
            ZStack {
                half.stroke(.paeoniaBorder, style: StrokeStyle(lineWidth: Self.threadWidth, lineCap: .round))
                if fuse > 0 {
                    half.trim(from: 0, to: fuse)
                        .stroke(
                            tint.paeoniaShade(.strong),
                            style: StrokeStyle(lineWidth: Self.threadWidth, lineCap: .round)
                        )
                    // A dot of round cap at the burning end.
                    half.trim(from: max(fuse - 0.001, 0), to: fuse)
                        .stroke(
                            PaeoniaPalette.petalLight,
                            style: StrokeStyle(lineWidth: Self.sparkWidth, lineCap: .round)
                        )
                        .shadow(color: PaeoniaPalette.petalLight.paeoniaShade(.dense), radius: 4)
                }
            }
        }
    }

    private func avatar(_ name: String, _ photoAssetID: UUID?, tint: Color, done: Bool) -> some View {
        PaeoniaProfilePhotoAvatar(mediaAssetID: photoAssetID, name: name, tint: tint, size: Self.avatarSize)
            .saturation(done ? 1 : 0.3)
            .opacity(done ? 1 : 0.55)
    }

    private func settle() {
        guard !settled else { return }
        if reduceMotion {
            settled = true
        } else {
            withAnimation(PaeoniaMotion.meaningfulMoment.delay(0.35)) {
                settled = true
            }
        }
    }

    private func lines(_ today: StreakToday, now: Date) -> some View {
        VStack(spacing: PaeoniaSpacing.space2) {
            Text(headline(today))
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)

            if let deadline = today.deadline {
                HStack {
                    Text(.streakDetailTimeLeft)
                    Text(timerInterval: now...deadline, countsDown: true, showsHours: true)
                        .monospacedDigit()
                        .fixedSize()
                }
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func headline(_ today: StreakToday) -> LocalizedStringResource {
        if today.isResting { return .streakTogetherResting }
        switch (today.ownDone, today.partnerDone) {
        case (true, true): return .streakTodayBothDone
        case (true, false): return .streakTodayWaitingForPartner(people.partnerName)
        case (false, true): return .streakTodayYourTurn
        case (false, false): return .streakTodayNeitherDone
        }
    }
}

/// One partner's half of the thread, from their photo to the middle. The whole
/// thread is one curve that hangs `sag` points below the ends at its middle, and
/// each half starts at its photo, so a trimmed half burns back toward the photo.
nonisolated struct StreakThreadHalf: Shape {
    enum Side { case leading, trailing }

    let side: Side
    var sag: CGFloat

    var animatableData: CGFloat {
        get { sag }
        set { sag = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let start = CGPoint(x: rect.minX, y: rect.midY)
        let end = CGPoint(x: rect.maxX, y: rect.midY)
        // A quadratic curve's middle sits halfway to its control point.
        let control = CGPoint(x: rect.midX, y: rect.midY + sag * 2)
        let middle = CGPoint(x: rect.midX, y: rect.midY + sag)
        let photo = side == .leading ? start : end
        var path = Path()
        path.move(to: photo)
        path.addQuadCurve(
            to: middle,
            control: CGPoint(x: (photo.x + control.x) / 2, y: (photo.y + control.y) / 2)
        )
        return path
    }
}

#if DEBUG
#Preview {
    var streak = CoupleStreak.none
    streak.currentCount = 12
    streak.currentUserContributedToday = true
    streak.endsAt = .now.addingTimeInterval(7 * 3_600)
    return StreakTodayRow(
        streak: streak,
        people: StreakPeople(currentName: "Alex", partnerName: "Robin")
    )
    .padding()
    .background(.paeoniaSurfacePrimary)
    .preferredColorScheme(.dark)
}
#endif
