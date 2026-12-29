#if targetEnvironment(simulator)
import CryptoKit
import Foundation
import StoreKit
import StoreKitTest
import Testing
@testable import PaeoniaApp
@testable import PaeoniaBackend
@testable import PaeoniaCrypto

/// StoreKit's local test store, with the app's purchase service and claims in front of a server the
/// test answers for. StoreKit has one store for the whole process, so its tests are all in the one
/// serialized suite, `PurchaseWithoutAccountTests`.
@MainActor
final class PurchaseShop {
    static let product = "no.paeonia.couple"
    private static let products = """
    {"identifier":"PAEONIA1","nonRenewingSubscriptions":[],"products":[{"displayPrice":"1.99",
    "familyShareable":false,"internalID":"21000003","localizations":[{"description":"Streak","displayName":"Streak",
    "locale":"en_US"}],"productID":"no.paeonia.streak.restore","referenceName":"Streak","type":"Consumable"}],
    "settings":{},"subscriptionGroups":[{
    "id":"21000001","localizations":[],"name":"Paeonia","subscriptions":[{"adHocOffers":[],"codeOffers":[],
    "displayPrice":"4.99","familyShareable":false,"groupNumber":1,"internalID":"21000002","introductoryOffer":null,
    "localizations":[{"description":"Couple","displayName":"Couple","locale":"en_US"}],"productID":"\(product)",
    "recurringSubscriptionPeriod":"P1M","referenceName":"Couple","subscriptionGroupID":"21000001",
    "type":"RecurringSubscription","winbackOffers":[]}]}],"version":{"major":4,"minor":0}}
    """

    let store: SKTestSession
    let server = PurchaseServer()
    let encryption = PaeoniaEncryption.inMemory()
    let service: PaeoniaStoreKitService
    let claims: SubscriptionClaims
    let provider: PaeoniaConvexClientProvider
    private let defaults: NotesDefaults
    private let suite = "purchase-shop.\(UUID().uuidString)"
    private let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).storekit")

    init() throws {
        try Data(Self.products.utf8).write(to: file)
        store = try SKTestSession(contentsOf: file)
        store.resetToDefaultState()
        store.disableDialogs = true
        store.clearTransactions()
        defaults = try #require(NotesDefaults(suiteName: suite))
        provider = PaeoniaConvexClientProvider(client: try server.client(encryption: encryption))
        service = PaeoniaStoreKitService(clientProvider: provider, defaults: defaults)
        claims = Self.makeClaims(service, provider, defaults)
        signIn(server.account)
    }

    /// The purchase service after the app was closed and opened again.
    func relaunchedService() -> PaeoniaStoreKitService {
        service.stopTransactionListener()
        return PaeoniaStoreKitService(clientProvider: provider, defaults: defaults)
    }

    /// The claims after the app was closed and opened again.
    func relaunchedClaims(looks: [Duration] = [.zero]) -> SubscriptionClaims {
        Self.makeClaims(service, provider, defaults, looks: looks)
    }

    private static func makeClaims(
        _ service: PaeoniaStoreKitService, _ provider: PaeoniaConvexClientProvider, _ defaults: UserDefaults,
        looks: [Duration] = [.zero]
    ) -> SubscriptionClaims {
        SubscriptionClaims(
            service: service, clientProvider: provider,
            notes: SubscriptionClaimNotes(defaults: defaults), looks: looks
        )
    }

    /// Runs when a claim is about to be sent, between the server's answer about access and the request.
    func beforeSending(_ change: @escaping () -> Void) { defaults.onSet = change }

    /// Opens the keys of someone without a partner, as the app has done before it shows the paywall.
    func signIn(_ account: UUID) {
        let archive = UUID()
        let key = SymmetricKey(size: .bits256)
        let identity = EncryptionIdentity(
            userID: account, deviceID: UUID(), coupleID: nil, partnerID: nil, epochID: nil
        )
        encryption.install(EncryptionSession(
            identity: identity, archiveID: archive, archiveKey: key, signingKey: P256.Signing.PrivateKey(),
            archives: [archive: key], epochs: [:], signers: [:]
        ))
    }

    func close() {
        server.release()
        service.stopTransactionListener()
        store.clearTransactions()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: file)
    }

    /// Buys the subscription, and waits until StoreKit lists it, because a claim in a test looks once.
    @discardableResult
    func buy(for token: UUID? = nil) async throws -> Transaction {
        let bought = try await store.buyProduct(
            identifier: Self.product, options: token.map { [.appAccountToken($0)] } ?? []
        )
        #expect(await waitUntil { @MainActor in
            for await result in Transaction.currentEntitlements {
                let listed = result.unsafePayloadValue
                if listed.id == bought.id, listed.purchaseDate == bought.purchaseDate { return true }
            }
            return false
        })
        return bought
    }

    /// Pays for a streak, and leaves the payment unfinished as a server's no does.
    func buyStreak() async throws {
        _ = try await store.buyProduct(
            identifier: "no.paeonia.streak.restore", options: [.appAccountToken(server.token)]
        )
        #expect(await waitUntil { @MainActor in await self.unfinished() == 1 })
    }

    /// StoreKit takes in a refund a moment after the store has made it.
    func hasEntitlement() async -> Bool {
        for await _ in Transaction.currentEntitlements { return true }
        return false
    }

    /// StoreKit can list a payment as unfinished a moment after the app has finished it.
    func hasFinishedAll() async -> Bool {
        await waitUntil { @MainActor in await self.unfinished() == 0 }
    }

    func unfinished() async -> Int {
        var count = 0
        for await _ in Transaction.unfinished { count += 1 }
        return count
    }
}

private final class NotesDefaults: UserDefaults, @unchecked Sendable {
    var onSet: (() -> Void)?

    override func set(_ value: Any?, forKey defaultName: String) {
        super.set(value, forKey: defaultName)
        onSet?()
    }
}

/// Answers the calls a purchase makes, and keeps what the app sent.
final class PurchaseServer: @unchecked Sendable {
    let account = UUID()
    let token = UUID()
    private let lock = NSLock()
    private var calls: [(path: String, args: [String: Any])] = []
    private var refusal: String?
    private var streakRefusal: (code: String, message: String)?
    private var opensNothing = false
    private var heldPath: String?
    private var held: [@Sendable () -> Void] = []
    private var signedInAs: UUID?
    private var hasAccess = false
    private var isDown = false
    private var losesNextAccountToken = false

    var uploads: [[String: Any]] {
        lock.withLock { calls.filter { $0.path == "access:verify_purchase" }.map(\.args) }
    }

    func asks(_ path: String) -> Int {
        lock.withLock { calls.count { $0.path == path } }
    }

    /// Nil takes purchases again.
    func refuse(code: String?) {
        lock.withLock { refusal = code }
    }

    /// The server's words for not using a streak payment. Nil brings the streak back.
    func refuseStreakPayment(_ message: String?, code: String = "no_streak_to_restore") {
        lock.withLock { streakRefusal = message.map { (code, $0) } }
    }

    /// Apple says that the purchase no longer gives anything.
    func openNothing() {
        lock.withLock { opensNothing = true }
    }

    /// What the server says about access, and for whom.
    func answerAccess(hasAccess: Bool = false, for account: UUID? = nil, isDown: Bool = false) {
        lock.withLock { (self.hasAccess, signedInAs, self.isDown) = (hasAccess, account, isDown) }
    }

    /// The next question about the account's token gets no answer, as on a cold start without a connection.
    func loseNextAccountToken() {
        lock.withLock { losesNextAccountToken = true }
    }

    var hasLostAccountToken: Bool {
        lock.withLock { !losesNextAccountToken }
    }

    /// Keeps the answers to `path` until `release()`.
    func hold(_ path: String) {
        lock.withLock { heldPath = path }
    }

    func release() {
        let waiting = lock.withLock {
            defer { held = [] }
            heldPath = nil
            return held
        }
        waiting.forEach { $0() }
    }

    func client(encryption: PaeoniaEncryption) throws -> PaeoniaConvexClient {
        PurchaseServerProtocol.server = self
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PurchaseServerProtocol.self]
        return PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://convex.test")),
            session: URLSession(configuration: configuration),
            encryption: encryption
        ) { "token" }
    }

    fileprivate func receive(_ request: URLRequest, answer: @escaping @Sendable (Data) -> Void) {
        let body = (try? JSONSerialization.jsonObject(with: request.bodyStreamData)) as? [String: Any]
        let path = body?["path"] as? String ?? ""
        let send: @Sendable () -> Void = { [self] in answer(Data(reply(to: path).utf8)) }
        let isHeld = lock.withLock {
            calls.append((path, body?["args"] as? [String: Any] ?? [:]))
            guard path == heldPath else { return false }
            held.append(send)
            return true
        }
        if !isHeld { send() }
    }

    private func reply(to path: String) -> String {
        lock.withLock {
            switch path {
            case "access:verify_purchase":
                guard let refusal else { return #"{"status":"success","value":{"entitled":\#(!opensNothing)}}"# }
                return #"{"status":"error","errorMessage":"no","errorData":{"code":"\#(refusal)","message":"no"}}"#
            case "access:redeem_streak_restore":
                guard let streakRefusal else { return #"{"status":"success","value":{"restoredCount":12}}"# }
                return """
                {"status":"error","errorMessage":"no","errorData":{"code":"\(streakRefusal.code)",
                "message":"\(streakRefusal.message)"}}
                """
            case "access:get_access_snapshot":
                guard !isDown else { return #"{"status":"error","errorMessage":"down"}"# }
                return """
                {"status":"success","value":[{"account_status":"active","user_entitlement":{
                "user_id":"\((signedInAs ?? account).uuidString)","is_entitled":\(hasAccess)}}]}
                """
            default:
                guard !losesNextAccountToken else {
                    losesNextAccountToken = false
                    return #"{"status":"error","errorMessage":"down"}"#
                }
                return #"{"status":"success","value":"\#(token)"}"#
            }
        }
    }
}

// URLProtocol declares these as class members.
// swiftlint:disable static_over_final_class
private final class PurchaseServerProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static weak var server: PurchaseServer?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let server = Self.server, let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        server.receive(request) { [self] answer in
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: answer)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
// swiftlint:enable static_over_final_class

private extension URLRequest {
    /// URLSession hands a URLProtocol the body as a stream.
    var bodyStreamData: Data {
        guard let stream = httpBodyStream else { return httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
#endif
