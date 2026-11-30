#if DEBUG
  import SwiftUI

  /// Knowing when to call: planned calls on Us, the plan editor, the question before calling a busy
  /// partner and the night question with the next good time. The asks to talk in "Just us" are `call-just-us-talk` in
  /// `DeveloperCallScenarios.swift`, and the busy dot on Us is `home-partner-busy`.
  nonisolated extension DeveloperScenario {
    static let knowingWhenToCall: [DeveloperScenario] = [
      callPlanUsTab, callPlanUsTabTalked, callPlanEditor, callBusyCheck, callNightNextTime,
    ]

    static let callNightNextTime = DeveloperScenario(
      "call-night-next-time", "Call · night check with the next good time",
      "It's 02:14 for Robin. Consider calling Robin in the morning instead (15:00 for you), "
        + "with Ask to talk then",
      .calls
    ) { _ in DeveloperCallLocalFlow(game: true, nightPrompt: DeveloperCallPlanFixture.nightPromptWithNextTime) }

    static let callBusyCheck = DeveloperScenario(
      "call-busy-check", "Call · partner busy", "Robin is busy until 15:00. Call anyway? With Ask to talk instead",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(game: true, busyPrompt: CallStarter.BusyPrompt(partnerName: "Robin", until: "15:00"))
    }

    static let callPlanUsTab = DeveloperScenario(
      "call-plan-us-tab", "Call · planned call on Us",
      "Sunday call · in 2 days · 20:00, with Robin's time while Robin shares where they are", .calls
    ) { _ in DeveloperCallLocalFlow(plans: DeveloperCallPlanFixture.reading(talked: false)) }

    static let callPlanUsTabTalked = DeveloperScenario(
      "call-plan-us-tab-talked", "Call · planned call talked",
      "Sunday call · Talked · 42 min, an hour after the call", .calls
    ) { _ in DeveloperCallLocalFlow(plans: DeveloperCallPlanFixture.reading(talked: true)) }

    static let callPlanEditor = DeveloperScenario(
      "call-plan-editor", "Call · plan a call", "The plan editor from the call button's long press", .calls
    ) { _ in DeveloperCallLocalFlow(plans: DeveloperCallPlanFixture.reading(talked: false), planEditor: .new) }
  }

  /// The couple's planned calls in the scenarios. Robin is in Oslo and shares where they are.
  nonisolated enum DeveloperCallPlanFixture {
    static let planID = UUID(uuidString: "ca11ca11-0000-4000-8000-0000000000a1") ?? UUID()

    /// A Sunday call two days ahead at 20:00 on this phone's clock, or one that was talked an hour ago.
    static func reading(talked: Bool, now: Date = .now, calendar: Calendar = .current) -> CallPlansReading {
      let inTwoDays = calendar.date(byAdding: .day, value: 2, to: now) ?? now
      let next = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: inTwoDays) ?? inTwoDays
      let last = now.addingTimeInterval(-3_600)
      let plan = CallPlan(
        id: planID, title: nil, repeats: .weekly, nextAt: talked ? last.addingTimeInterval(7 * 86_400) : next,
        lastOccurrenceAt: talked ? last : nil, talkedOccurrenceAt: talked ? last : nil,
        talkedSeconds: talked ? 42 * 60 : nil, fromAsk: false, savedByMe: true, localTime: "20:00",
        weekday: calendar.component(.weekday, from: next) - 1, timeZoneID: calendar.timeZone.identifier, revision: 1)
      return CallPlansReading(plans: [plan], partnerTimeZoneID: "Europe/Oslo")
    }
  }

  nonisolated extension DeveloperCallPlanFixture {
    /// 02:14 for Robin in Oslo, with this person in Tokyo, where Robin's 07:00 is 15:00.
    static var nightPromptWithNextTime: CallStarter.NightPrompt {
      let oslo = TimeZone(identifier: "Europe/Oslo") ?? .gmt
      let tokyo = TimeZone(identifier: "Asia/Tokyo") ?? .gmt
      var components = DateComponents(year: 2_026, month: 11, day: 14, hour: 1, minute: 14)
      components.timeZone = TimeZone(identifier: "UTC")
      let date = Calendar(identifier: .gregorian).date(from: components) ?? .now
      return CallStarter.NightPrompt(
        partnerName: "Robin", localTime: CallNightCheck.localTime(at: date, in: oslo),
        nextGoodTime: CallStarter.NextGoodTime(after: date, partnerName: "Robin", partner: oslo, mine: tokyo))
    }
  }

  /// Holds fixed plans and changes nothing. With a delay, the plans arrive that long after the Us
  /// tab starts reading them, as the server's answer does.
  nonisolated struct DeveloperCallPlansGateway: CallPlansGateway {
    let reading: CallPlansReading?
    var delay: Duration?

    func readings() -> AsyncStream<CallPlansReading?> {
      let shown = reading ?? CallPlansReading(plans: [], partnerTimeZoneID: nil)
      guard let delay else { return AsyncStream { $0.yield(shown) } }
      return AsyncStream { continuation in
        let task = Task {
          try? await Task.sleep(for: delay)
          continuation.yield(shown)
        }
        continuation.onTermination = { _ in task.cancel() }
      }
    }

    func save(_ draft: CallPlanDraft, id: UUID, timeZone: TimeZone) throws {}
    func skip(_ id: UUID, occurrence: Date) throws {}
    func delete(_ id: UUID) throws {}
  }
#endif
