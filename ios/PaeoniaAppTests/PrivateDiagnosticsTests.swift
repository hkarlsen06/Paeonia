import Foundation
import Testing
@testable import PaeoniaApp

struct PrivateDiagnosticsTests {
    private let marker = "PRIVATE_MARKER_6348"

    @Test func serverArgumentsCannotBecomeDiagnostics() throws {
        let errors: [any Error] = [
            PaeoniaConvexError.server(code: "22023", message: "\(marker) and \"quoted\"\n\(marker)"),
            PaeoniaConvexError.server(code: nil, message: marker),
            PaeoniaConvexError.server(code: marker, message: marker),
            PaeoniaConvexError.http(status: 500, body: marker),
            NSError(domain: marker, code: 5, userInfo: [NSLocalizedDescriptionKey: marker]),
            DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: marker))
        ]
        for error in errors {
            let failure = try #require(
                FailedServerCall(kind: "mutation", path: "threads:send_thread_message", error: error)
            )
            #expect(!failure.localizedDescription.contains(marker))
            #expect(!String(describing: failure.properties).contains(marker))
            #expect(!String(describing: failure).contains(marker))
            #expect(!error.logDescription.contains(marker))
        }
    }

    @Test func knownCodeSurvivesAndExpectedRetriesStayQuiet() throws {
        let error = PaeoniaConvexError.server(code: "22023", message: marker)
        let failure = try #require(FailedServerCall(kind: "mutation", path: "letters:send_letter", error: error))
        #expect(failure.reason.contains("22023"))
        for retry in [URLError(.notConnectedToInternet), URLError(.cancelled)] {
            #expect(FailedServerCall(kind: "mutation", path: "letters:send_letter", error: retry) == nil)
        }
        let throttled = PaeoniaConvexError.server(code: PaeoniaConvexError.tooManyRequestsCode, message: marker)
        #expect(FailedServerCall(kind: "mutation", path: "letters:send_letter", error: throttled) == nil)
    }

    @Test func identifiersAreLimitedToKnownTelemetry() {
        let paths = [
            "threads:\(marker)", "identity:launch", "encryption:get_key_bundle", "topics:set_private_topics_consent"
        ]
        for path in paths {
            #expect(FailedServerCall(kind: "query", path: path, error: URLError(.timedOut)) == nil)
        }
        #expect(FailedServerCall(kind: marker, path: "letters:send_letter", error: URLError(.timedOut)) == nil)
    }

    @Test func storeErrorIncludesOnlyRecognizedCodes() {
        let error = NSError(domain: marker, code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Domain=\(marker) Code=12 "
                + "Domain=NSCocoaErrorDomain Code=259 NSSQLiteErrorDomain=26"
        ])
        let failure = LocalStoreOpenFailure(error)
        #expect(!failure.codes.contains(marker))
        #expect(!String(describing: failure.properties).contains(marker))
        #expect(failure.codes.contains("NSCocoaErrorDomain 259"))
        #expect(failure.codes.contains("NSSQLiteErrorDomain 26"))
    }

    @Test func staleQueueAndCrashFilesAreDiscardedWithoutTouchingOtherData() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let key = "phc_test"
        let queue = root.appending(path: key)
        let crashes = root.appending(path: "com.plausiblelabs.crashreporter.data")
        let unrelated = root.appending(path: "store")
        for url in [queue, crashes, unrelated] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(marker.utf8).write(to: url.appending(path: "example"))
        }
        #expect(throws: CocoaError.self) {
            try AnalyticsPolicy.clearQueue(support: root, caches: root, projectKey: ".")
        }
        try AnalyticsPolicy.clearQueue(support: root, caches: root, projectKey: key)
        try AnalyticsPolicy.clearQueue(support: root, caches: root, projectKey: key)
        #expect(!fm.fileExists(atPath: queue.path))
        #expect(!fm.fileExists(atPath: crashes.path))
        #expect(fm.fileExists(atPath: unrelated.path))
        #expect(!AnalyticsPolicy.screens.contains(marker))
        #expect(AnalyticsPolicy.screens.contains("games"))
    }
}
