#if DEBUG
  import SwiftUI

  /// Knowing when to call: planned calls on Us, the plan editor and the question before calling a
  /// busy partner. The asks to talk in "Just us" are `call-just-us-talk` in
  /// `DeveloperCallScenarios.swift`, and the busy dot on Us is `home-partner-busy`.
  nonisolated extension DeveloperScenario {
    static let knowingWhenToCall: [DeveloperScenario] = [
      callPlanUsTab, callPlanUsTabTalked, callPlanEditor, callBusyCheck,
    ]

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

  /// Holds fixed plans and changes nothing.
  nonisolated struct DeveloperCallPlansGateway: CallPlansGateway {
    let reading: CallPlansReading?

    func readings() -> AsyncStream<CallPlansReading?> {
      AsyncStream { continuation in
        continuation.yield(reading ?? CallPlansReading(plans: [], partnerTimeZoneID: nil))
      }
    }

    func save(_ draft: CallPlanDraft, id: UUID, timeZone: TimeZone) throws {}
    func skip(_ id: UUID, occurrence: Date) throws {}
    func delete(_ id: UUID) throws {}
  }
#endif
