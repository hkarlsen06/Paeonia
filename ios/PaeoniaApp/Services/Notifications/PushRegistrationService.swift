import Foundation
#if DEBUG
import OSLog
#endif

/// Registers this device's APNs token so the backend can send the silent push
/// that wakes the app to sync a partner's new drawing, and its PushKit token so
/// the partner's calls ring it.
nonisolated protocol PushRegistering: Sendable {
    func registerDevice(pushToken: String) async
    /// PushKit gave this phone a new VoIP token, or took it away (nil).
    func updateVoIPPushToken(_ token: String?) async
}

actor ConvexPushRegistrationService: PushRegistering {
    /// Sandbox for development builds, production otherwise — this selects the
    /// correct APNs endpoint server-side.
    nonisolated static var apnsEnvironment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }

    private let client: PaeoniaConvexClient
    private let currentAccountID: @Sendable () async -> String?
    private let fingerprintStore: PushRegistrationFingerprintStore
    /// The APNs token iOS delivered last in this run. A new VoIP token registers again with it.
    private var pushToken: String?
    private var voipPushToken: String?
    /// When the server last said whether it still sends to this phone.
    private var lastCheck: Date?

    #if DEBUG
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app",
        category: "Push"
    )
    #endif

    init(
        client: PaeoniaConvexClient,
        currentAccountID: @escaping @Sendable () async -> String? = { PaeoniaClerk.currentAccountID() },
        fingerprintStore: PushRegistrationFingerprintStore = PushRegistrationFingerprintStore(channel: .device)
    ) {
        self.client = client
        self.currentAccountID = currentAccountID
        self.fingerprintStore = fingerprintStore
    }

    func updateVoIPPushToken(_ token: String?) async {
        guard token != voipPushToken else {
            return
        }
        voipPushToken = token
        // The APNs token usually arrives first. If it has not, its registration sends both.
        if let pushToken {
            await registerDevice(pushToken: pushToken)
        }
    }

    func registerDevice(pushToken: String) async {
        self.pushToken = pushToken
        // iOS re-delivers the APNs token on every foreground; without an active
        // session there is nobody to register for, so skip rather than send an
        // anonymous request and let a later authenticated activation register.
        guard let accountID = await currentAccountID() else {
            return
        }

        let fingerprint = fingerprint(accountID: accountID, token: pushToken)
        let now = Date()
        guard await needsRegistration(fingerprint, now: now), !client.encryption.isSigningOut else {
            return
        }

        do {
            let deviceID: UUID = try await client.mutation(
                "identity:register_user_device",
                args: RegisterDeviceRequest(
                    pushToken: pushToken,
                    apnsEnvironment: Self.apnsEnvironment,
                    locale: Locale.current.identifier,
                    timeZoneID: TimeZone.current.identifier,
                    appVersion: Self.appVersion,
                    voipPushToken: voipPushToken
                )
            )
            fingerprintStore.recordSent(
                PushRegistrationRecord(fingerprint: fingerprint, sentAt: now, deviceID: deviceID)
            )
        } catch {
            // Best effort: a failed registration just means no silent push yet;
            // on-open sync still delivers the partner's drawing.
            #if DEBUG
            logger.error("Device registration failed: \(error.logDescription)")
            #endif
        }
    }

    /// APNs can refuse a token that iOS still hands out. The server then stops sending to this phone, and
    /// only a new registration starts it again. Without an answer, the daily one has to do.
    private func needsRegistration(_ fingerprint: String, now: Date) async -> Bool {
        guard let last = fingerprintStore.lastSent(),
              !PushRegistrationGate.shouldSend(current: fingerprint, lastSent: last, now: now)
        else { return true }
        if let lastCheck, now.timeIntervalSince(lastCheck) < PushRegistrationGate.checkInterval { return false }
        lastCheck = now
        let isOn: Bool? = try? await client.query(
            "identity:is_user_device_on", args: RegisteredDeviceRequest(deviceID: last.deviceID)
        )
        // Sign-out disables this very device before the account's token goes away. A late
        // answer must not undo that, or replace a newer registration.
        return isOn == false && fingerprintStore.lastSent() == last
    }

    private func fingerprint(accountID: String, token: String) -> String {
        PushRegistrationGate.fingerprint(
            PushRegistrationInputs(
                userID: accountID,
                platform: "ios",
                token: token,
                apnsEnvironment: Self.apnsEnvironment,
                locale: Locale.current.identifier,
                timeZoneID: TimeZone.current.identifier,
                appVersion: Self.appVersion,
                voipToken: voipPushToken
            )
        )
    }

    nonisolated static var appVersion: String? {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// Stops the signed-in account's alerts on this phone. The backend keeps a
    /// device until another account registers the same token, so without this
    /// the partner's alerts keep arriving after sign-out.
    ///
    /// Call it before signing out of Clerk, while requests still carry the
    /// account's token. It waits at most `timeout` and never fails sign-out.
    /// The stored registration is cleared either way, so the next sign-in
    /// registers the phone again.
    nonisolated static func disableRegisteredDevice(
        client: PaeoniaConvexClient,
        fingerprintStore: PushRegistrationFingerprintStore = PushRegistrationFingerprintStore(channel: .device),
        timeout: Duration = .seconds(3)
    ) async {
        defer { fingerprintStore.reset() }
        guard let deviceID = fingerprintStore.lastSent()?.deviceID else {
            return
        }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                let _: Bool? = try? await client.mutation(
                    "identity:disable_user_device",
                    args: RegisteredDeviceRequest(deviceID: deviceID)
                )
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
            }
            await group.next()
            group.cancelAll()
        }
    }
}

/// Used when no Convex client is configured.
nonisolated struct NoOpPushRegistration: PushRegistering {
    func registerDevice(pushToken: String) {}
    func updateVoIPPushToken(_ token: String?) {}
}

nonisolated enum PushRegistrationServiceFactory {
    /// The one registration for the app, shared by the APNs callback and PushKit, so a
    /// registration always carries both tokens.
    static let shared: any PushRegistering = makeDefault()

    static func makeDefault() -> any PushRegistering {
        guard let client = try? PaeoniaConvexClientProvider.shared.client() else {
            return NoOpPushRegistration()
        }
        return ConvexPushRegistrationService(client: client)
    }
}

nonisolated private struct RegisteredDeviceRequest: Encodable {
    let deviceID: UUID

    enum CodingKeys: String, CodingKey {
        case deviceID = "p_device_id"
    }
}

nonisolated struct RegisterDeviceRequest: Encodable {
    let platform = "ios"
    let pushToken: String
    let apnsEnvironment: String
    let locale: String?
    let timeZoneID: String?
    let appVersion: String?
    let voipPushToken: String?

    enum CodingKeys: String, CodingKey {
        case platform = "p_platform"
        case pushToken = "p_push_token"
        case apnsEnvironment = "p_apns_environment"
        case locale = "p_locale"
        case timeZoneID = "p_time_zone_id"
        case appVersion = "p_app_version"
        case voipPushToken = "p_voip_push_token"
        case takesOpenWhen = "p_open_when"
        case takesLocationAsks = "p_location_asks"
    }

    // The backend requires `p_voip_push_token` and accepts null, so a phone with no PushKit
    // token sends an explicit null. The synthesized encoder would leave the key out, and Convex
    // would reject the whole registration. The other optional fields may be left out.
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(platform, forKey: .platform)
        try container.encode(pushToken, forKey: .pushToken)
        try container.encode(apnsEnvironment, forKey: .apnsEnvironment)
        try container.encodeIfPresent(locale, forKey: .locale)
        try container.encodeIfPresent(timeZoneID, forKey: .timeZoneID)
        try container.encodeIfPresent(appVersion, forKey: .appVersion)
        try container.encode(voipPushToken, forKey: .voipPushToken)
        // This version knows "Open when" letters, so the partner may send one.
        try container.encode(true, forKey: .takesOpenWhen)
        // This version shows an ask for location in the chat, so the partner may make one.
        try container.encode(true, forKey: .takesLocationAsks)
    }
}
