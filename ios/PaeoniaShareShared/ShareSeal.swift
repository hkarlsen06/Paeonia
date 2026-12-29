import CryptoKit
import Foundation

/// Seals what somebody shares with a key only the app can open. The extension that writes a file can't read it
/// again, and neither can anything else that reaches the app group.
///
/// A file is the sender's HPKE key, and then the content in pieces, so a long video never lies in memory. HPKE
/// counts the pieces, and the last one is marked, so none can be moved, left out or cut off.
nonisolated enum ShareSeal {
    enum Failure: Error { case malformed }

    private static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
    private static let keyLength = 65
    static let pieceLength = 1 << 20
    private static let tagLength = 16

    /// What a file belongs to. It opens only for the same person and couple (the door), the same parcel and the
    /// same place in it.
    struct Context: Sendable {
        let door: UUID
        let parcel: UUID
        /// The manifest, sealed. It says which places the person chose, so a file can't be sent anywhere else.
        var manifest: Data?
        var name: String

        fileprivate var info: Data {
            let digest = manifest.map { Data(SHA256.hash(data: $0)).base64EncodedString() } ?? "-"
            return Data("paeonia.share.v1/\(door.uuidString)/\(parcel.uuidString)/\(name)/\(digest)".utf8)
        }
    }

    // MARK: - Sealing

    /// Seals a file as its content comes. The file is whole only after `finish`. One caller at a time.
    final class Sealer: @unchecked Sendable {
        private var sender: HPKE.Sender
        private let output: FileHandle
        private var waiting = Data()

        init(_ file: URL, for key: P256.KeyAgreement.PublicKey, in context: Context) throws {
            sender = try HPKE.Sender(recipientKey: key, ciphersuite: suite, info: context.info)
            guard sender.encapsulatedKey.count == keyLength else { throw Failure.malformed }
            output = try create(file)
            try output.write(contentsOf: sender.encapsulatedKey)
        }

        func append(_ data: Data) throws {
            waiting.append(data)
            // One piece stays, because the last is marked.
            while waiting.count > pieceLength {
                try Task.checkCancellation()
                try autoreleasepool { try seal(waiting.prefix(pieceLength), isLast: false) }
                waiting = Data(waiting.dropFirst(pieceLength))
            }
        }

        func append(contentsOf file: URL) throws {
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            while let data = try input.read(upToCount: pieceLength), !data.isEmpty { try append(data) }
        }

        func finish() throws {
            try seal(waiting, isLast: true)
            waiting = Data()
            try output.close()
        }

        private func seal(_ piece: Data, isLast: Bool) throws {
            try output.write(contentsOf: sender.seal(piece, authenticating: mark(isLast)))
        }
    }

    // MARK: - Opening

    static func open(_ file: URL, with key: P256.KeyAgreement.PrivateKey, in context: Context) throws -> Data {
        var opened = Data()
        try open(file, with: key, in: context) { opened.append($0) }
        return opened
    }

    /// Writes the content to `output`, or nothing when a piece of it is wrong.
    static func open(
        _ file: URL, to output: URL, with key: P256.KeyAgreement.PrivateKey, in context: Context
    ) throws {
        do {
            let handle = try create(output)
            defer { try? handle.close() }
            try open(file, with: key, in: context) { try handle.write(contentsOf: $0) }
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private static func open(
        _ file: URL, with key: P256.KeyAgreement.PrivateKey, in context: Context, write: (Data) throws -> Void
    ) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let sent = try read(keyLength, from: input)
        guard sent.count == keyLength else { throw Failure.malformed }
        var recipient = try HPKE.Recipient(
            privateKey: key, ciphersuite: suite, info: context.info, encapsulatedKey: sent)
        let length = pieceLength + tagLength
        var piece = try read(length, from: input)
        while true {
            try Task.checkCancellation()
            // One piece ahead, to know which is the last.
            let next = try read(length, from: input)
            try autoreleasepool { try write(recipient.open(piece, authenticating: mark(next.isEmpty))) }
            if next.isEmpty { return }
            piece = next
        }
    }

    /// A read can end early in the middle of a file, and only an empty one means the end.
    private static func read(_ length: Int, from input: FileHandle) throws -> Data {
        var data = Data()
        while data.count < length, let more = try input.read(upToCount: length - data.count), !more.isEmpty {
            data.append(more)
        }
        return data
    }

    private static func mark(_ isLast: Bool) -> Data { Data([isLast ? 1 : 0]) }

    /// iOS can open the file from the first unlock after a restart, so the app can send with the phone locked.
    private static func create(_ file: URL) throws -> FileHandle {
        guard FileManager.default.createFile(
            atPath: file.path, contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        ) else { throw CocoaError(.fileWriteUnknown) }
        return try FileHandle(forWritingTo: file)
    }
}
