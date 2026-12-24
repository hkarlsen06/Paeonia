#if DEBUG
  import SwiftUI

  /// The couple's flower on its own and on the screens that count down. `first-day-ending` shows
  /// it opening for the first time, and `visit-detail` 12 days before a visit.
  nonisolated extension DeveloperScenario {
    static let flower: [DeveloperScenario] = [
      flowerVisitFar, flowerVisitSoon, flowerVisitToday, flowerVisitChanges, flowerMilestone, flowerHalves,
    ]

    static let flowerVisitFar = DeveloperScenario(
      "flower-visit-far", "Flower · visit in 60 days", "The visit screen while the flower is a bud", .relationship
    ) { _ in DeveloperVisitScreen(content: .detail, visits: DeveloperVisitsFixture.planned(from: 60, through: 64)) }
    static let flowerVisitSoon = DeveloperScenario(
      "flower-visit-soon", "Flower · visit in 3 days", "The visit screen while the flower is almost open",
      .relationship
    ) { _ in DeveloperVisitScreen(content: .detail, visits: DeveloperVisitsFixture.planned(from: 3, through: 7)) }
    static let flowerVisitToday = DeveloperScenario(
      "flower-visit-today", "Flower · you meet today", "The flower opens all the way on the day", .relationship
    ) { _ in DeveloperVisitScreen(content: .detail, visits: DeveloperVisitsFixture.planned(from: 0, through: 3)) }
    static let flowerVisitChanges = DeveloperScenario(
      "flower-visit-changes", "Flower · canceled and planned", "A visit is canceled, and then a new one is planned",
      .relationship
    ) { _ in DeveloperFlowerChangesScreen() }
    static let flowerMilestone = DeveloperScenario(
      "flower-milestone", "Flower · next milestone", "The dates of a couple with no visit planned", .relationship
    ) { _ in DeveloperFlowerMilestoneScreen() }
    static let flowerHalves = DeveloperScenario(
      "flower-halves", "Flower · two halves", "One half opens, then the other, and the flower stands still",
      .relationship
    ) { _ in DeveloperFlowerHalvesScreen() }
  }

  private struct DeveloperFlowerChangesScreen: View {
    @State private var visits = DeveloperVisitsFixture.model(DeveloperVisitsFixture.planned(from: 5, through: 8))

    var body: some View {
      VisitDetailView(visits: visits)
        .visitsLifecycle(visits, ownerUserID: DeveloperVisitsFixture.ownerUserID) {}
        .task {
          try? await Task.sleep(for: .seconds(4))
          for visit in visits.state.visits { _ = await visits.deleteVisit(id: visit.id) }
          try? await Task.sleep(for: .seconds(4))
          let start = Date(timeIntervalSinceNow: 9 * 86_400)
          _ = await visits.saveVisit(id: nil, from: start, to: start, place: nil)
        }
    }
  }

  private struct DeveloperFlowerMilestoneScreen: View {
    @State private var bannerCenter = PaeoniaBannerCenter()

    var body: some View {
      Color.paeoniaBackgroundPrimary
        .ignoresSafeArea()
        .sheet(isPresented: .constant(true)) {
          RelationshipTimelineView(
            // 91 days ago, so the next date is 100 days together in 9 days.
            startedOn: PairingStartDate(date: Date(timeIntervalSinceNow: -91 * 86_400), calendar: .current).rawValue,
            isSaving: false, onSave: { _ in true })
        }
        .environment(bannerCenter)
        .preferredColorScheme(.dark)
    }
  }

  /// `PeonyView` with a color and an opening for each half. Nothing is drawn after the last change.
  private struct DeveloperFlowerHalvesScreen: View {
    @State private var motion: DeveloperFlowerTurn?

    private static let asleep = PeonyFlower(
      first: PeonyHalf(opening: 0.8, heart: 0, size: 0.62, lavender: 0, dimming: 0.6),
      second: PeonyHalf(opening: 0.8, heart: 0, size: 0.62, lavender: 1, dimming: 0.6),
      arrangement: .sides, stance: .init(lean: 20, spin: -8), glow: 0)

    var body: some View {
      GeometryReader { screen in
        let stage = PeonyStage(
          size: screen.size, center: CGPoint(x: screen.size.width / 2, y: screen.size.height * 0.42),
          unit: min(screen.size.width, 430) * 0.38)
        PeonyView(
          motion: motion ?? DeveloperFlowerTurn(from: Self.asleep, to: Self.asleep, since: .distantPast), stage: stage)
      }
      .background(.black)
      .ignoresSafeArea()
      .task {
        var flower = Self.asleep
        for change in [\PeonyFlower.first, \PeonyFlower.second] {
          try? await Task.sleep(for: .seconds(2))
          var next = flower
          next[keyPath: change] = PeonyHalf(lavender: flower[keyPath: change].lavender)
          motion = DeveloperFlowerTurn(from: flower, to: next, since: .now)
          flower = next
        }
      }
    }
  }

  private nonisolated struct DeveloperFlowerTurn: PeonyMotion {
    let from: PeonyFlower
    let to: PeonyFlower
    let since: Date

    func bloom(at now: Date, on stage: PeonyStage) -> PaywallArrivalBloom {
      let share = min(max(now.timeIntervalSince(since) / 0.8, 0), 1)
      return from.moved(toward: to, by: 1 - pow(1 - share, 3) * cos(share * 4)).bloom(on: stage)
    }

    func isMoving(at now: Date) -> Bool { now.timeIntervalSince(since) < 0.8 }
  }
#endif
