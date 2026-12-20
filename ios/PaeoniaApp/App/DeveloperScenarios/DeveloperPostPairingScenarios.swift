#if DEBUG
  import PencilKit
  import SwiftUI
  import UIKit

  /// The celebration and the first day sequence after it, with local data. Alex joined
  /// with Robin's code: Alex unwraps Robin's heart, draws one back, sees it land, and adds
  /// the widget, or with `hasWidget` already has it, so Continue ends the sequence.
  /// In the app, today's question opens next. With `drewBeforeJoining`, Alex took the
  /// inviter's path by mistake and drew first, so the gift starts open and offers Continue.
  @MainActor
  struct DeveloperPostPairingScenarioView: View {
    var drewBeforeJoining = false
    var hasWidget = false
    @State private var run = 0

    var body: some View {
      DeveloperPostPairingRun(drewBeforeJoining: drewBeforeJoining, hasWidget: hasWidget, onRestart: { run += 1 })
        .id(run)
    }
  }

  /// The first day's ending after the first reveal, with local data. With
  /// `asksQuestionTime` it also asks when the daily question arrives.
  @MainActor
  struct DeveloperFirstDayEndingScenarioView: View {
    let asksQuestionTime: Bool
    @State private var bannerCenter = PaeoniaBannerCenter()

    var body: some View {
      FirstDayEndingView(
        partnerName: "Robin",
        asksQuestionTime: asksQuestionTime,
        questionTimeModel: QuestionTimeModel(
          preferences: DeveloperNotificationPreferences(),
          pushAuthorization: DeveloperScenarioPushAuthorization(denied: false),
          primerStore: DeveloperLocalFlowPrimerStore()
        )
      ) { _ in }
        .environment(bannerCenter)
        .paeoniaBanner(bannerCenter)
        .preferredColorScheme(.dark)
    }
  }

  @MainActor
  private struct DeveloperPostPairingRun: View {
    let onRestart: () -> Void

    @State private var bannerCenter = PaeoniaBannerCenter()
    @State private var store: DeveloperLocalFlowCelebrationStore
    @State private var model: PostPairingFlowModel
    @State private var isCelebrating: Bool
    @State private var isFinished = false

    private static let context = PostPairingContext(
      currentUserID: DeveloperScenarioFixture.currentUserID,
      partnerUserID: DeveloperScenarioFixture.partnerUserID,
      coupleID: UUID(uuidString: "abababab-0000-4000-8000-000000000002") ?? UUID()
    )

    init(drewBeforeJoining: Bool, hasWidget: Bool, onRestart: @escaping () -> Void) {
      self.onRestart = onRestart
      let store = DeveloperLocalFlowCelebrationStore()
      if drewBeforeJoining {
        store.markCelebrationSeen(forCoupleID: Self.context.coupleID)
        store.savePostPairingProgress(PostPairingProgress(openedGift: true), forCoupleID: Self.context.coupleID)
      }
      _store = State(initialValue: store)
      _isCelebrating = State(initialValue: !drewBeforeJoining)
      _model = State(
        initialValue: PostPairingFlowModel(
          store: store,
          loader: DeveloperPostPairingLoader(
            gift: DeveloperPostPairingFixture.heart(),
            drewBeforeJoining: drewBeforeJoining
          ),
          widgetConfigurations: DeveloperWidgetConfigurations(hasWidget: hasWidget),
          drawingViewModel: WidgetDrawingViewModel(
            authorName: "Alex",
            service: DeveloperWidgetCanvasService(),
            uploader: DeveloperWidgetCanvasUploader()
          )
        )
      )
    }

    var body: some View {
      ZStack {
        if isCelebrating {
          PairingCelebrationView(
            currentDisplayName: "Alex",
            partnerDisplayName: "Robin",
            playsIntro: true,
            dismissTitle: model.gift == nil
              ? .pairingCelebrationGetStartedButton
              : .onboardingFirstDayGiftButton("Robin"),
            onDismiss: dismissCelebration
          )
          .contentMargins(for: .container, edges: .horizontal)
          .padding(.top, PaeoniaSpacing.screenTopSpacing)
          .padding(.bottom, PaeoniaSpacing.space16)
          .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
          .transition(.opacity)
        } else if isFinished {
          finished
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
          flow
            .transition(.opacity)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.paeoniaBackgroundPrimary)
      .animation(PaeoniaMotion.pairedScreenTransition, value: isCelebrating)
      .animation(PaeoniaMotion.pairedScreenTransition, value: isFinished)
      .environment(bannerCenter)
      .paeoniaBanner(bannerCenter)
      .preferredColorScheme(.dark)
      .onAppear {
        model.prepare(Self.context)
      }
    }

    private var flow: some View {
      PostPairingFlowView(
        model: model,
        partnerName: "Robin",
        currentDisplayName: "Alex",
        onFinish: { isFinished = true }
      )
    }

    /// What the root does on dismiss: the progress starts.
    private func dismissCelebration() {
      store.markCelebrationSeen(forCoupleID: Self.context.coupleID)
      store.savePostPairingProgress(PostPairingProgress(), forCoupleID: Self.context.coupleID)
      isCelebrating = false
    }

    private var destination: String {
      switch model.destination {
      case .us: "Us"
      case .firstDayChat: "Just us"
      default: "today's question"
      }
    }

    private var finished: some View {
      VStack(spacing: PaeoniaSpacing.space16) {
        Text(verbatim: "Done · opens \(destination)")
          .font(PaeoniaTypography.title)
          .foregroundStyle(.paeoniaTextPrimary)
        Button(action: onRestart) {
          Text(verbatim: "Play again")
        }
        .buttonStyle(PaeoniaSecondaryButtonStyle())
      }
      .padding(.vertical, PaeoniaSpacing.space20)
      .contentMargins(for: .container, edges: .horizontal)
    }
  }

  /// The partner's drawing, which arrives after a moment, so the celebration's button
  /// changes to name it.
  private struct DeveloperPostPairingLoader: PostPairingDataLoading {
    let gift: PKDrawing
    let drewBeforeJoining: Bool

    func partnerGift(partnerUserID _: UUID, currentUserID _: UUID) async -> PostPairingGiftLoad {
      try? await Task.sleep(for: .seconds(1.5))
      return .ready(PostPairingGift(drawing: gift, drewBeforeJoining: drewBeforeJoining))
    }
  }

  /// No widgets installed unless `hasWidget`, so the widget nudge follows a drawing back.
  private struct DeveloperWidgetConfigurations: WidgetConfigurationProviding {
    let hasWidget: Bool

    // swiftlint:disable:next async_without_await
    func installedWidgetKinds() async throws -> [String] {
      hasWidget ? [PaeoniaAppGroup.widgetKind] : []
    }
  }

  enum DeveloperPostPairingFixture {
    /// A heart at the canonical canvas size, drawn as two halves and a little
    /// sparkle, with real time offsets so the replay has a pace to follow.
    static func heart() -> PKDrawing {
      let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
      let center = CGPoint(x: 160, y: 170)
      func point(_ angle: Double) -> CGPoint {
        // The classic heart curve, scaled to the canvas.
        let x = 16 * pow(sin(angle), 3)
        let y = 13 * cos(angle) - 5 * cos(2 * angle) - 2 * cos(3 * angle) - cos(4 * angle)
        return CGPoint(x: center.x + x * 6, y: center.y - y * 6)
      }
      let right = (0...40).map { point(Double($0) / 40 * .pi) }
      let left = (0...40).map { point(-Double($0) / 40 * .pi) }
      let sparkle = [CGPoint(x: 248, y: 70), CGPoint(x: 262, y: 56), CGPoint(x: 276, y: 70), CGPoint(x: 262, y: 84),
                     CGPoint(x: 248, y: 70)]
      return PKDrawing(strokes: [
        stroke(left, color: .paeoniaInkPetal, startsAt: base),
        stroke(right, color: .paeoniaInkPetal, startsAt: base.addingTimeInterval(2.6)),
        stroke(sparkle, color: .paeoniaInkGold, startsAt: base.addingTimeInterval(5)),
      ])
    }

    private static func stroke(_ points: [CGPoint], color: UIColor, startsAt date: Date) -> PKStroke {
      let controlPoints = points.enumerated().map { index, point in
        PKStrokePoint(
          location: point,
          timeOffset: Double(index) * 0.05,
          size: CGSize(width: 8, height: 8),
          opacity: 1,
          force: 1,
          azimuth: 0,
          altitude: .pi / 2
        )
      }
      return PKStroke(
        ink: PKInk(.pen, color: color),
        path: PKStrokePath(controlPoints: controlPoints, creationDate: date)
      )
    }
  }
#endif
