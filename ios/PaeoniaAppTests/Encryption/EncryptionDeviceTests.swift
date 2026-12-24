import CryptoKit
import Darwin
import Dispatch
import Foundation
import OSLog
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Run alone with PAEONIA_E2EE_DEVICE_BENCHMARK=1. All identities are ephemeral.
/// The only filesystem root used by the workloads is the newly created test directory.
nonisolated struct EncryptionDeviceTests {
    private typealias Row = [String: Any]
    private static let mebibyte = 1_048_576
    private static let fileBytes = 80 * mebibyte

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PAEONIA_E2EE_DEVICE_BENCHMARK"] == "1"))
    func syntheticRoundTrips() throws {
        let files = FileManager.default
        var root = files.temporaryDirectory.appending(path: "paeonia-test-" + UUID().uuidString)
        try files.createDirectory(
            at: root, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700]
        )
        defer {
            do { try files.removeItem(at: root) } catch { Issue.record("Synthetic workspace cleanup failed.") }
        }
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try root.setResourceValues(flags)
        let pair = EncryptionFixture.Pair()
        let sender = PaeoniaEncryption(retries: ContentRetryStore(directory: root.appending(path: "sender")))
        let receiver = PaeoniaEncryption(retries: ContentRetryStore(directory: root.appending(path: "receiver")))
        sender.install(pair.session(for: pair.alice))
        receiver.install(pair.session(for: pair.bob))
        var report = Report()
        defer { report.attach() }
        try autoreleasepool { try chats(sender, receiver, report: &report) }
        try autoreleasepool { try canvas(sender, receiver, report: &report) }
        try stream(in: root, report: &report)
    }

    private func chats(_ sender: PaeoniaEncryption, _ receiver: PaeoniaEncryption, report: inout Report) throws {
        let thread = UUID().encryptionID
        let author = try sender.requireIdentity().userID.encryptionID
        let messages = (1...100).map { "Synthetic message \($0) — testing a short reply 🌺" }
        let bytes = messages.reduce(0) { $0 + $1.utf8.count }
        let rows = try report.measure("chat_seal", bytes: bytes, count: messages.count) {
            try messages.map { text -> Row in
                let id = UUID().encryptionID
                var request: Row = ["p_thread_id": thread, "p_body": text, "p_client_operation_id": id]
                try ChatProtection.protect(
                    path: "threads:send_thread_message", arguments: &request, encryption: sender
                )
                guard let body = request["p_body"] as? String, body != text,
                      let proof = request["p_message_auth"] as? String
                else { throw ContentProtectionError.malformed }
                return [
                    "message_id": id, "body": body, "body_revision": id, "thread_id": thread,
                    "message_auth": ChatPlacementFixture.projection(proof, route: "thread:" + thread, wire: body),
                    "sender_user_id": author, "media": [], "reactions": [],
                ]
            }
        }
        let opened = try report.measure("chat_open", bytes: bytes, count: messages.count) {
            var page: Any = ["messages": rows]
            try ChatProtection.reveal(path: "threads:get_thread_messages", value: &page, encryption: receiver)
            return ((page as? Row)?["messages"] as? [Row])?.compactMap { $0["body"] as? String }
        }
        #expect(opened == messages)
    }

    private func canvas(_ sender: PaeoniaEncryption, _ receiver: PaeoniaEncryption, report: inout Report) throws {
        let item = try MediaFileIdentity(
            id: UUID(), ownerUserID: sender.requireIdentity().userID, parentID: UUID(), reserveOperationID: UUID(),
            purpose: "game_drawing_payload", mediaType: "drawing_payload"
        )
        // Measure the encrypted drawing payload, independent of PencilKit rendering.
        let bytes = randomBytes(27 * Self.mebibyte / 10)
        let metadata = EncryptedMediaMetadata(mimeType: "application/octet-stream", fileExtension: "pkdrawing")
        let upload = try report.measure("canvas_seal", bytes: bytes.count) {
            try EncryptedMedia.seal(bytes, metadata: metadata, item: item, audience: .shared, encryption: sender)
        }
        #expect(upload.data.count == (try EncryptedMediaStream.ciphertextLength(for: bytes.count)))
        let restored = try report.measure("canvas_open", bytes: bytes.count) {
            try EncryptedMedia.open(upload.data, reference: upload.reference, encryption: receiver)
        }
        let matches = restored == bytes
        #expect(matches)
    }

    private func stream(in root: URL, report: inout Report) throws {
        let source = root.appending(path: "synthetic-source")
        let sealed = root.appending(path: "synthetic-sealed")
        let clear = root.appending(path: "synthetic-open")
        let key = SymmetricKey(size: .bits256)
        let context = Data("synthetic-stream:\(UUID().uuidString):\(Self.fileBytes)".utf8)
        let expected = try generateFile(source)
        try report.measure("stream_seal", bytes: Self.fileBytes) {
            try EncryptedMediaStream.sealFile(
                source, to: sealed, key: key, context: context, plaintextLength: Self.fileBytes
            )
        }
        let length = try EncryptedMediaStream.ciphertextLength(for: Self.fileBytes)
        try checkOutput(sealed, bytes: length, plaintext: false)
        let digest = try report.measure("stream_open", bytes: Self.fileBytes) {
            try EncryptedMediaStream.openFile(
                sealed, to: clear, key: key, context: context, plaintextLength: Self.fileBytes
            )
        }
        try checkOutput(clear, bytes: Self.fileBytes, plaintext: true)
        #expect(try hashFile(clear) == expected)
        #expect(try hashFile(sealed) == digest)
    }

    private func checkOutput(_ url: URL, bytes: Int, plaintext: Bool) throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isExcludedFromBackupKey])
        #expect(values.fileSize == bytes)
        #expect(values.isExcludedFromBackup == true)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #if os(iOS) && !targetEnvironment(simulator)
        let applied = try url.resourceValues(forKeys: [.fileProtectionKey]).fileProtection
        #expect(applied == (plaintext ? .complete : .completeUntilFirstUserAuthentication))
        #endif
    }

    private func randomBytes(_ count: Int) -> Data {
        var bytes = Data(count: count)
        bytes.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress { arc4random_buf(base, buffer.count) }
        }
        return bytes
    }

    private func generateFile(_ url: URL) throws -> SHA256.Digest {
        try Data().write(to: url, options: [.withoutOverwriting, .completeFileProtection])
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        var hash = SHA256()
        for _ in 0..<(Self.fileBytes / Self.mebibyte) {
            try Task.checkCancellation()
            try autoreleasepool {
                let data = randomBytes(Self.mebibyte)
                hash.update(data: data)
                try output.write(contentsOf: data)
            }
        }
        return hash.finalize()
    }

    private func hashFile(_ url: URL) throws -> SHA256.Digest {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            let finished = try autoreleasepool {
                guard let data = try input.read(upToCount: Self.mebibyte), !data.isEmpty else { return true }
                hash.update(data: data)
                return false
            }
            if finished { return hash.finalize() }
        }
    }
}

private extension EncryptionDeviceTests {
    /// Sample this test process only. Include a new kernel high-water mark if one
    /// was set during a phase, without attributing an earlier peak to that phase.
    struct Footprint {
        let current: UInt64
        let lifetimePeak: UInt64

        init() throws {
            var info = task_vm_info_data_t()
            let capacity = MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride
            var count = mach_msg_type_number_t(capacity)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) { words in
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), words, &count)
                }
            }
            guard result == KERN_SUCCESS, info.phys_footprint > 0 else { throw CocoaError(.featureUnsupported) }
            current = info.phys_footprint
            lifetimePeak = UInt64(clamping: info.ledger_phys_footprint_peak)
        }
    }

    struct Report {
        private static let logger = Logger(subsystem: "no.paeonia.tests", category: "EncryptionDeviceTests")
        private var rows = ["phase,count,plaintext_bytes,wall_ns,start_bytes,peak_bytes,end_bytes"]

        mutating func measure<T>(_ name: String, bytes: Int, count: Int = 1, _ body: () throws -> T) throws -> T {
            let start = try Footprint()
            let maximum = Mutex(start.current)
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now(), repeating: .milliseconds(2))
            timer.setEventHandler {
                guard let sample = try? Footprint() else { return }
                maximum.withLock { $0 = max($0, sample.current) }
            }
            timer.resume()
            defer { timer.cancel() }
            let clock = ContinuousClock.now
            let value = try body()
            let elapsed = clock.duration(to: .now).components
            let end = try Footprint()
            let nanos = elapsed.seconds * 1_000_000_000 + elapsed.attoseconds / 1_000_000_000
            let high = end.lifetimePeak > start.lifetimePeak ? end.lifetimePeak : 0
            let peak = maximum.withLock { max($0, end.current, high) }
            let row = "\(name),\(count),\(bytes),\(nanos),\(start.current),\(peak),\(end.current)"
            rows.append(row)
            Self.logger.notice("PAEONIA_E2EE_METRIC \(row, privacy: .public)")
            if name.hasPrefix("stream_") {
                #expect(peak - start.current < UInt64(bytes), "Observed a whole-file increase in process footprint")
            }
            return value
        }

        func attach() {
            let csv = rows.joined(separator: "\n") + "\n"
            Attachment.record(Data(csv.utf8), named: "PaeoniaEncryptionDevice.csv")
        }
    }
}
