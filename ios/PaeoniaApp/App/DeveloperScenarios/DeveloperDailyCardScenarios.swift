#if DEBUG
  import SwiftUI

  /// The daily question card's envelope on its own. The envelope holds Robin's answer,
  /// so it opens once it can be read. Answer first and it stays sealed until Robin
  /// answers. Let Robin answer first and it opens as the card shrinks.
  nonisolated extension DeveloperScenario {
    static let dailyCard: [DeveloperScenario] = [
      dailyCardSealMoment, dailyCardSealMomentUs, dailyCardSealMomentUsPicture, dailyCardEnvelopeStages,
      dailyCardLoadsAnsweredUs,
    ]

    static let dailyCardSealMoment = DeveloperScenario(
      "daily-card-seal-moment", "Questions · seal moment",
      "Answer today's question and let Robin answer, in either order", .questions
    ) { _ in DeveloperDailyCardSealScenarioView() }

    static let dailyCardSealMomentUs = DeveloperScenario(
      "daily-card-seal-moment-us", "Us · seal moment",
      "The card as the Us tab shows it. Robin has answered, and your answer lands after two seconds", .questions
    ) { _ in DeveloperDailyCardSealScenarioView(autoplays: true, isInline: true) }

    static let dailyCardSealMomentUsPicture = DeveloperScenario(
      "daily-card-seal-moment-us-picture", "Us · seal moment, picture card",
      "The picture card, as Us shows it on an iPad or without the map. Your answer lands after two seconds",
      .questions
    ) { _ in DeveloperDailyCardSealScenarioView(autoplays: true) }

    static let dailyCardLoadsAnsweredUs = DeveloperScenario(
      "daily-card-loads-answered-us", "Us · loads an answered day",
      "The card as the Us tab shows it, loading until today's answered question arrives after two seconds",
      .questions
    ) { _ in DeveloperDailyCardLoadScenarioView() }

    static let dailyCardEnvelopeStages = DeveloperScenario(
      "daily-card-envelope-stages", "Questions · envelope stages",
      "The envelope closed, opening and open, at the sizes the app shows it", .questions
    ) { _ in DeveloperEnvelopeStagesScenarioView() }
  }

  /// A row of the three stages at the short card's size and at Home's, then one large open
  /// envelope to look at closely.
  private struct DeveloperEnvelopeStagesScenarioView: View {
    private let widths: [CGFloat] = [36, 112]

    var body: some View {
      ScrollView {
        VStack(spacing: PaeoniaSpacing.space40) {
          ForEach(widths, id: \.self) { width in
            HStack(alignment: .bottom, spacing: PaeoniaSpacing.space16) {
              ForEach([DailyPromptEnvelopeOpening.closed, .flapOpening, .letterOut], id: \.self) { opening in
                DailyPromptEnvelope(width: width, opening: opening)
                  .padding(.top, width * 0.4)
              }
            }
          }
          DailyPromptEnvelope(width: 300, opening: .letterOut)
            .padding(.top, 220)
        }
        .padding(.vertical, PaeoniaSpacing.space20)
        .contentMargins(for: .container, edges: .horizontal)
        .frame(maxWidth: .infinity)
      }
      .background(.paeoniaBackgroundPrimary)
      .preferredColorScheme(.dark)
    }
  }

  /// A launch that reads today's question from the cache after the card has drawn its
  /// loading look: the day is already answered, so the card arrives as the short card.
  private struct DeveloperDailyCardLoadScenarioView: View {
    @State private var state = DailyChallengeCardState(kind: .loading)

    var body: some View {
      PaeoniaReadableScroll(maxWidth: .infinity) {
        DailyPromptCard(state: state, partnerName: "Robin")
          .environment(\.dailyPromptIsInline, true)
          .padding(.vertical, PaeoniaSpacing.space20)
      }
      .background(.paeoniaBackgroundPrimary)
      .preferredColorScheme(.dark)
      .task {
        try? await Task.sleep(for: .seconds(2))
        state = DailyChallengeCardState(kind: .complete)
      }
    }
  }

  private struct DeveloperDailyCardSealScenarioView: View {
    /// Robin has answered, and this person's answer lands after two seconds.
    var autoplays = false
    /// Lays the card out as the Us tab's map layout does.
    var isInline = false

    @State private var isFinished = false
    @State private var robinAnswered = false

    private var state: DailyChallengeCardState {
      var state = DailyChallengeCardState(
        kind: isFinished
          ? .complete
          : .active(prompt: "What is one small thing your partner did recently that stayed with you?"),
        hasPartnerAnsweredToday: robinAnswered
      )
      state.todayPrompt = "A small thing that stayed"
      return state
    }

    var body: some View {
      PaeoniaReadableScroll(maxWidth: .infinity) {
        VStack(spacing: PaeoniaSpacing.space12) {
          DailyPromptCard(state: state, partnerName: "Robin")
            .environment(\.dailyPromptIsInline, isInline)
            .padding(.bottom, PaeoniaSpacing.space12)

          if !isFinished {
            button("Answer today's question") { isFinished = true }
          }
          if !robinAnswered {
            button("Robin answers") { robinAnswered = true }
          }
          button("Start over") {
            isFinished = false
            robinAnswered = false
          }
        }
        .padding(.vertical, PaeoniaSpacing.space20)
      }
      .background(.paeoniaBackgroundPrimary)
      .preferredColorScheme(.dark)
      .task {
        guard autoplays else { return }
        robinAnswered = true
        try? await Task.sleep(for: .seconds(2))
        isFinished = true
      }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
      Button(action: action) {
        Text(verbatim: title)
      }
      .buttonStyle(PaeoniaSecondaryButtonStyle())
    }
  }
#endif
