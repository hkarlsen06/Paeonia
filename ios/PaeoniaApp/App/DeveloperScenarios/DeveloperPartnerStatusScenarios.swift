#if DEBUG
  import Foundation

  /// The partner's battery and weather on the Us tab, from a fixed reading.
  nonisolated struct DeveloperMemberStatusGateway: MemberStatusGateway {
    let reading: PartnerStatusReading
    var delay = Duration.zero

    func reportBattery(_: OwnBatteryReport) -> Bool { true }

    func refreshPartnerStatus() {}

    func setSharesBattery(_ shares: Bool) -> Bool { shares }

    func setTalkStatus(_ change: TalkStatusChange) -> TalkStatus {
      TalkStatus(busy: change.busy, busyUntil: change.until)
    }

    /// One reading, and a stream that stays open, as a live subscription does.
    func readings() -> AsyncStream<PartnerStatusReading?> {
      let (reading, delay) = (reading, delay)
      return AsyncStream { continuation in
        guard delay > .zero else {
          continuation.yield(reading)
          return
        }
        Task {
          try? await Task.sleep(for: delay)
          continuation.yield(reading)
        }
      }
    }
  }

  enum DeveloperPartnerStatusFixture {
    /// Robin's phone at 64 % and snow where Robin is, both a few minutes old, and Robin last in the
    /// app 24 minutes ago. `-paeonia-scenario-old-status YES` has a long weather name and readings as
    /// old as they show.
    static var shared: PartnerStatusReading {
      if UserDefaults.standard.bool(forKey: "paeonia-scenario-old-status") {
        return PartnerStatusReading(
          sharesBattery: true,
          battery: LockScreenSnapshot.Battery(
            level: 100, charging: true, reportedAt: .now.addingTimeInterval(-638 * 60)),
          weather: LockScreenSnapshot.Weather(
            temperatureC: -12.4, condition: "scatteredThunderstorms", symbol: "cloud.sun.bolt.fill", isDaylight: true,
            reportedAt: .now.addingTimeInterval(-158 * 60)
          ),
          partnerTimeZoneID: "Europe/Oslo", partnerLastInAppAt: .now.addingTimeInterval(-632 * 60)
        )
      }
      return PartnerStatusReading(
        sharesBattery: true,
        battery: LockScreenSnapshot.Battery(level: 64, charging: false, reportedAt: .now.addingTimeInterval(-6 * 60)),
        weather: LockScreenSnapshot.Weather(
          temperatureC: -3.4, condition: "snow", symbol: "cloud.snow.fill", isDaylight: true,
          reportedAt: .now.addingTimeInterval(-20 * 60)
        ),
        partnerTimeZoneID: "Europe/Oslo",
        partnerLastInAppAt: .now.addingTimeInterval(-24 * 60)
      )
    }

    /// Robin's weather and battery, and Robin busy for the next two hours.
    static var busy: PartnerStatusReading {
      var reading = shared
      reading.partnerTalkStatus = TalkStatus(busy: true, busyUntil: .now.addingTimeInterval(2 * 3_600))
      return reading
    }

    /// Robin's weather and battery, and you busy for the next two hours.
    static var ownBusy: PartnerStatusReading {
      var reading = shared
      reading.ownTalkStatus = TalkStatus(busy: true, busyUntil: .now.addingTimeInterval(2 * 3_600))
      return reading
    }

    /// Robin keeps the battery private and one of the two does not share their location.
    static var none: PartnerStatusReading {
      PartnerStatusReading(sharesBattery: true, battery: nil, weather: nil, partnerTimeZoneID: "Europe/Oslo")
    }

    @MainActor
    static func model(for scenario: DeveloperScenario) -> PartnerStatusModel {
      switch scenario {
      case .homePartnerStatusNone: model(none)
      case .homePartnerBusy: model(busy)
      case .homeOwnBusy: model(ownBusy)
      default: model(shared)
      }
    }

    @MainActor
    static func model(_ reading: PartnerStatusReading, delay: Duration = .zero) -> PartnerStatusModel {
      PartnerStatusModel(
        gateway: DeveloperMemberStatusGateway(reading: reading, delay: delay),
        sendBattery: { _ in }, followBatteryClosely: { _ in }, saveWeatherMark: false)
    }
  }

  nonisolated extension DeveloperScenario {
    /// Robin's weather and battery by their avatar. A tap on it opens the sheet.
    static let homePartnerStatus = DeveloperScenario(
      "home-partner-status", "Home · partner's weather and battery",
      "−3° and snow, battery 64 %, by Robin's avatar. Tap it for the sheet", .relationship
    ) { DeveloperPairedScenarioHost(scenario: $0) }
    /// Robin shows as busy, so the capsule by Robin's avatar has a dot.
    static let homePartnerBusy = DeveloperScenario(
      "home-partner-busy", "Home · partner busy",
      "A dot by Robin's avatar while Robin shows as busy. Tap it for the sheet", .relationship
    ) { DeveloperPairedScenarioHost(scenario: $0) }
    /// You show as busy, so your own avatar says so too.
    static let homeOwnBusy = DeveloperScenario(
      "home-own-busy", "Home · you busy",
      "\"Busy\" under your own avatar while you show as busy. Tap it to show as free", .relationship
    ) { DeveloperPairedScenarioHost(scenario: $0) }
    /// The same Home with nothing to show, so no capsule by Robin's avatar.
    static let homePartnerStatusNone = DeveloperScenario(
      "home-partner-status-none", "Home · no partner weather or battery",
      "Robin shares neither battery nor weather, so nothing shows by Robin's avatar", .relationship
    ) { DeveloperPairedScenarioHost(scenario: $0) }
  }
#endif
