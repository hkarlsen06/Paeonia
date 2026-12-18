#if DEBUG
  import SwiftUI

  nonisolated extension DeveloperScenario {
    static let encryption: [DeveloperScenario] = [
      encryptionScene("encryption-checking", "Checking", "Waiting for the device list") {
        DeveloperEncryptionScreen(fixture: .init(.checking))
      },
      encryptionScene("encryption-setup", "Setup", "Turn on encryption and wait for the partner") {
        DeveloperEncryptionScreen(fixture: .init(.setup))
      },
      encryptionScene("encryption-repair", "Restore key settings", "A device ahead of a restored backup") {
        DeveloperEncryptionScreen(fixture: .init(.repair(.init(previous: "previous", latest: "current"))))
      },
      encryptionScene("encryption-renew", "Full device list", "Recovery after many reinstalls") {
        DeveloperEncryptionScreen(fixture: .init(.renewDevices(archive: UUID())))
      },
      encryptionScene("encryption-renew-retry", "Try saving again", "The first Keychain save cannot be confirmed") {
        DeveloperEncryptionScreen(fixture: .init(.renewDevices(archive: UUID()), saveFailure: .cloudUnavailable))
      },
      encryptionScene("encryption-renew-offline", "Connection lost", "The connection drops before saving the new key") {
        DeveloperEncryptionScreen(fixture: .init(.renewDevices(archive: UUID()), saveFailure: .offline))
      },
      encryptionScene("encryption-renew-uncertain", "Save unconfirmed", "Keychain could not confirm a write") {
        DeveloperEncryptionScreen(fixture: .init(.renewDevices(archive: UUID()), saveFailure: .cloudUnconfirmed))
      },
      encryptionScene("encryption-repair-missing", "Missing key", "An older backup and a lost device") {
        DeveloperEncryptionScreen(fixture: .init(.missingRepairKey(.init(previous: "old", latest: "last"))))
      },
      encryptionScene("encryption-repair-pair", "Recheck together", "An interrupted code check after a restore") {
        DeveloperEncryptionScreen(fixture: .init(.recheckRelationship))
      },
      encryptionScene("encryption-invite", "Invitation sent", "Waiting for the other phone to open a private invite") {
        DeveloperEncryptionScreen(fixture: .connecting(true))
      },
      encryptionScene("encryption-joining", "Invitation accepted", "Waiting for the sender to finish connecting") {
        DeveloperEncryptionScreen(fixture: .connecting(false))
      },
      encryptionScene("encryption-one-code", "New code", "Only the changed phone needs an independent check") {
        DeveloperEncryptionScreen(fixture: .newPartnerCode())
      },
      encryptionScene("encryption-waiting", "Waiting", "One device request while the partner sets up") {
        DeveloperEncryptionScreen(fixture: .init(.waitingForPartner, requests: [.personal]))
      },
      encryptionScene("encryption-verify", "Compare codes", "Scan or check the shared code with encryption-partner") {
        DeveloperEncryptionScreen(fixture: .verifying())
      },
      encryptionScene("encryption-partner", "Partner’s phone", "The other direction of the same comparison") {
        DeveloperEncryptionScreen(fixture: .verifying(DeveloperEncryptionFixture.partner))
      },
      encryptionScene("encryption-changed-key", "Changed key", "Verify the partner’s replacement key") {
        DeveloperEncryptionScreen(fixture: .verifying(change: .partner))
      },
      encryptionScene("encryption-scan", "Scanned code", "Compare with a partner without using the camera") {
        DeveloperEncryptionScreen(fixture: .verifying(change: .partner))
          .environment(\.encryptionSampleScan, DeveloperEncryptionFixture.partner.comparison.makeQR())
      },
      encryptionScene("encryption-own-scan", "Same phone", "Refuse the code on this device") {
        DeveloperEncryptionScreen(fixture: .verifying())
          .environment(\.encryptionSampleScan, DeveloperEncryptionFixture.pair.comparison.makeQR())
      },
      encryptionScene("encryption-bad-scan", "Expired code", "Refuse an expired QR code") {
        DeveloperEncryptionScreen(fixture: .verifying())
          .environment(\.encryptionSampleScan, DeveloperEncryptionFixture.partner.comparison.makeQR(now: .distantPast))
      },
      encryptionScene("encryption-rescan", "Scanned again", "Check from settings after a simulated scan") {
        NavigationStack { EncryptionPairCheck(pair: DeveloperEncryptionFixture.pair) }
          .environment(\.encryptionSampleScan, DeveloperEncryptionFixture.partner.comparison.makeQR())
      },
      encryptionScene("encryption-awaiting", "Awaiting confirmation", "The partner still needs this phone’s code") {
        DeveloperEncryptionScreen(fixture: .init(.awaitingConfirmation(code: DeveloperEncryptionFixture.pair.display)))
      },
      encryptionScene("encryption-awaiting-offline", "Offline", "Waiting for a partner without a connection") {
        DeveloperEncryptionScreen(
          fixture: .init(.awaitingConfirmation(code: DeveloperEncryptionFixture.pair.display), offline: true)
        )
      },
      encryptionScene("encryption-settings", "Approved couple", "Privacy, devices and recovery for a verified pair") {
        DeveloperEncryptionScreen(fixture: .init(.ready))
      },
      encryptionScene("encryption-key-changed", "Key changed", "Settings after this phone’s key was replaced") {
        DeveloperEncryptionScreen(fixture: .init(.ready, change: .own))
      },
      encryptionScene("encryption-signed-out", "Signed out others", "After Lost a device?, waiting for the partner") {
        DeveloperEncryptionScreen(fixture: .signedOutOthers())
      },
      encryptionScene("encryption-lost-retry", "Lost device", "A save needs another attempt after removal") {
        DeveloperEncryptionScreen(fixture: .init(.ready, saveFailure: .cloudUnavailable))
      },
      encryptionScene("encryption-unconfirmed", "Unconfirmed changes", "Review two saved copies while offline") {
        DeveloperEncryptionScreen(
          fixture: .init(.ready, offline: true), review: DeveloperEncryptionFixture.unconfirmedReview()
        )
      },
      encryptionScene("encryption-history", "Earlier history", "Additional approval on the current device") {
        DeveloperEncryptionScreen(fixture: .init(.ready, missingHistory: true))
      },
      encryptionScene("encryption-unpaired", "Before pairing", "Personal device with iCloud recovery off") {
        DeveloperEncryptionScreen(fixture: .init(.ready, comparison: nil))
      },
      encryptionScene("encryption-settings-uncertain", "Save status", "Settings after an unconfirmed save") {
        DeveloperEncryptionScreen(fixture: .init(.ready, comparison: nil, saveFailure: .cloudUnconfirmed))
      },
      encryptionScene("encryption-recheck", "Check again", "Compare the partner’s code without changing access") {
        NavigationStack { EncryptionPairCheck(pair: DeveloperEncryptionFixture.pair) }
      },
      encryptionScene("encryption-guide", "Privacy guide", "What is private and how recovery works") {
        NavigationStack { EncryptionPrivacyGuide() }
      },
      encryptionScene("encryption-illustration", "Try encryption", "Seal it, Paeonia fails, the partner opens it") {
        NavigationStack { EncryptionIllustrationView() }
      },
      encryptionScene("encryption-recovery", "Recover history", "Ask another device or recover shared history") {
        DeveloperEncryptionScreen(fixture: .init(.recovery(partnerAvailable: true)))
      },
      encryptionScene("encryption-recovery-solo", "Recover alone", "Only the person’s own devices can help") {
        DeveloperEncryptionScreen(fixture: .init(.recovery(partnerAvailable: false), comparison: nil))
      },
      encryptionScene("encryption-request-device", "New device", "Code for another personal device to enter") {
        DeveloperEncryptionScreen(fixture: .init(DeveloperEncryptionFixture.request(.personal)))
      },
      encryptionScene("encryption-request-history", "Shared history", "Code for the partner to enter") {
        DeveloperEncryptionScreen(fixture: .init(DeveloperEncryptionFixture.request(.released)))
      },
      encryptionScene("encryption-request-expired", "Expired code", "Request another device code") {
        DeveloperEncryptionScreen(fixture: .init(DeveloperEncryptionFixture.request(.personal, expired: true)))
      },
      encryptionScene("encryption-request-expired-offline", "Expired offline", "Leaving while a check fails") {
        DeveloperEncryptionScreen(
          fixture: .init(DeveloperEncryptionFixture.request(.personal, expired: true), offline: true)
        )
      },
      encryptionScene("encryption-request-declined", "Declined request", "The other device said no to this one") {
        DeveloperEncryptionScreen(fixture: .declined(.personal))
      },
      encryptionScene("encryption-approve-history", "Earlier history", "A partner requesting shared history") {
        DeveloperEncryptionScreen(fixture: .init(.ready, requests: [.history]))
      },
      encryptionScene("encryption-requests", "Approve requests", "A personal device and a partner replacing a key") {
        DeveloperEncryptionScreen(fixture: .init(.ready, requests: [.personal, .released]))
      },
      encryptionScene("encryption-offline", "Offline", "Access before a fresh device check") {
        DeveloperEncryptionScreen(fixture: .init(.ready, comparison: nil, offline: true))
      },
      encryptionScene("encryption-unavailable", "Unavailable", "Retry after the first check fails") {
        DeveloperEncryptionScreen(fixture: .init(.unavailable))
      },
    ]

    private static func encryptionScene<Content: View>(
      _ id: String, _ title: String, _ detail: String,
      content: @escaping @MainActor @Sendable () -> Content
    ) -> DeveloperScenario {
      DeveloperScenario(id, "Encryption · \(title)", detail, .settings) { _ in
        content()
          .environment(\.encryptionCameraEnabled, false)
          .environment(\.openURL, OpenURLAction { _ in .discarded })
      }
    }
  }

  struct DeveloperEncryptionScreen: View {
    @State var fixture: DeveloperEncryptionFixture
    @State var review: EncryptionUnconfirmedReview?
    @State private var banners = PaeoniaBannerCenter()

    // Exercise a short phone's usable portrait area on the shared simulator.
    private let compact = ProcessInfo.processInfo.environment["PAEONIA_COMPACT_ENCRYPTION_TEST"] == "1"

    var body: some View {
      if compact {
        // Container margins are relative to the host window. Keep the same
        // 16 pt on each side as a 375 pt phone when the host is wider.
        screen
          .padding(.horizontal, PaeoniaSpacing.space16)
          .background(PaeoniaGlowBackground())
          .frame(width: 375, height: 647)
          .clipped()
      } else {
        screen
      }
    }

    private var screen: some View {
      Group {
        if fixture.state.phase == .ready, fixture.state.cloudRecoveryOffer == nil {
          NavigationStack {
            EncryptionSettingsView(model: model, review: review)
              .task { await review?.observe(changes: AsyncStream { $0.finish() }) }
          }
        } else {
          EncryptionGateContent(model: model, signOut: {})
            .environment(\.encryptionAcceptedInvite, fixture.acceptedInvite)
        }
      }
      .paeoniaBanner(banners)
      .environment(banners)
    }

    private var model: EncryptionScreenModel {
      var model = EncryptionScreenModel(state: fixture.state) { action in
        let issue = fixture.perform(action)
        if let issue, !action.reportsFailureInline(in: fixture.state) {
          banners.show(issue.banner)
        } else {
          banners.dismiss()
        }
        return issue
      }
      model.lastChecked = fixture.offline ? nil : DeveloperScenarioFixture.now
      model.needsConnection = fixture.offline
      model.deviceChange = fixture.deviceChange
      model.deferCloudRecovery = { fixture.deferCloudRecovery(for: $0) }
      model.keySavedHere = { device in
        guard fixture.state.devices.contains(where: { $0.id == device && $0.current }) else { return nil }
        return fixture.state.cloudRecoveryEnabled
      }
      return model
    }
  }
#endif
