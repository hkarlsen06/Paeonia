#if targetEnvironment(simulator)
import Foundation
import StoreKit
import StoreKitTest
import Testing
@testable import PaeoniaApp

/// An offer code redeemed in the App Store is a subscription that names no Paeonia account. StoreKit's
/// local test store makes the purchases, and only Paeonia's server is the test's.
@MainActor
@Suite(.serialized)
struct PurchaseWithoutAccountTests {
    @Test func onlyRestoreClaimsIt() async throws {
        let shop = try Shop()
        defer { shop.close() }
        let bought = try await shop.store.buyProduct(identifier: Shop.product)
        #expect(bought.appAccountToken == nil)

        // The app hears of it by itself, and must not give it to whoever is signed in.
        shop.service.configure(userID: UUID().uuidString)
        #expect(await waitUntil { @MainActor in shop.server.asks("access:get_or_create_app_account_token") > 0 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(shop.server.uploads.isEmpty)

        #expect(try await shop.service.restorePurchases())
        let upload = try #require(shop.server.uploads.last)
        let phone = try #require(AppStore.deviceVerificationID)
        #expect(upload["deviceVerificationId"] as? String == phone.uuidString)
        #expect(await shop.unfinished() == 0)
    }

    @Test func anotherAccountHavingItIsSaid() async throws {
        let shop = try Shop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: Shop.product)
        shop.server.refuse(code: "purchase_linked_to_another_account")
        shop.service.configure(userID: UUID().uuidString)
        await #expect(throws: PaeoniaPurchaseError.purchaseLinkedToAnotherAccount) {
            try await shop.service.restorePurchases()
        }
        #expect(await shop.unfinished() == 1)
    }

    /// A server from before `deviceVerificationId` refuses a call that has it, so nothing else sends it.
    @Test func aPurchaseInTheAppIsSentAsBefore() async throws {
        let shop = try Shop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(
            identifier: Shop.product, options: [.appAccountToken(shop.server.token)]
        )
        shop.service.configure(userID: UUID().uuidString)
        // StoreKit can hand over the same purchase twice, so there may be more than one.
        #expect(await waitUntil { @MainActor in !shop.server.uploads.isEmpty })
        #expect(try await shop.service.restorePurchases())
        #expect(shop.server.uploads.allSatisfy { $0["deviceVerificationId"] == nil })
    }
}

@MainActor
private final class Shop {
    static let product = "no.paeonia.couple"
    private static let products = """
    {"identifier":"PAEONIA1","nonRenewingSubscriptions":[],"products":[],"settings":{},"subscriptionGroups":[{
    "id":"21000001","localizations":[],"name":"Paeonia","subscriptions":[{"adHocOffers":[],"codeOffers":[],
    "displayPrice":"4.99","familyShareable":false,"groupNumber":1,"internalID":"21000002","introductoryOffer":null,
    "localizations":[{"description":"Couple","displayName":"Couple","locale":"en_US"}],"productID":"\(product)",
    "recurringSubscriptionPeriod":"P1M","referenceName":"Couple","subscriptionGroupID":"21000001",
    "type":"RecurringSubscription","winbackOffers":[]}]}],"version":{"major":4,"minor":0}}
    """

    let store: SKTestSession
    let server = PurchaseServer()
    let service: PaeoniaStoreKitService
    private let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).storekit")

    init() throws {
        try Data(Self.products.utf8).write(to: file)
        store = try SKTestSession(contentsOf: file)
        store.resetToDefaultState()
        store.disableDialogs = true
        store.clearTransactions()
        service = PaeoniaStoreKitService(clientProvider: PaeoniaConvexClientProvider(client: try server.client()))
    }

    func close() {
        service.stopTransactionListener()
        store.clearTransactions()
        try? FileManager.default.removeItem(at: file)
    }

    func unfinished() async -> Int {
        var count = 0
        for await _ in Transaction.unfinished { count += 1 }
        return count
    }
}

/// Answers the two calls a purchase makes, and keeps what the app sent.
private final class PurchaseServer: @unchecked Sendable {
    let token = UUID()
    private let lock = NSLock()
    private var calls: [(path: String, args: [String: Any])] = []
    private var refusal: String?

    var uploads: [[String: Any]] {
        lock.withLock { calls.filter { $0.path == "access:verify_purchase" }.map(\.args) }
    }

    func asks(_ path: String) -> Int {
        lock.withLock { calls.count { $0.path == path } }
    }

    func refuse(code: String) {
        lock.withLock { refusal = code }
    }

    func client() throws -> PaeoniaConvexClient {
        PurchaseServerProtocol.server = self
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PurchaseServerProtocol.self]
        return PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://convex.test")),
            session: URLSession(configuration: configuration)
        ) { "token" }
    }

    fileprivate func answer(_ request: URLRequest) -> String {
        let body = (try? JSONSerialization.jsonObject(with: request.bodyStreamData)) as? [String: Any]
        let path = body?["path"] as? String ?? ""
        return lock.withLock {
            calls.append((path, body?["args"] as? [String: Any] ?? [:]))
            guard path == "access:verify_purchase" else { return #"{"status":"success","value":"\#(token)"}"# }
            guard let refusal else { return #"{"status":"success","value":{"entitled":true}}"# }
            return #"{"status":"error","errorMessage":"no","errorData":{"code":"\#(refusal)","message":"no"}}"#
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
        let answer = Data(server.answer(request).utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer)
        client?.urlProtocolDidFinishLoading(self)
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
