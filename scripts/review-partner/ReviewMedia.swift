import Foundation
#if os(Linux)
import Crypto
import FoundationNetworking
#else
import CryptoKit
#endif

// Only the two files measured in reviewDemoMedia.ts can leave the test partner.
nonisolated struct ReviewFile {
    let length: Int
    private let digest: String

    static let beach = Self(
        length: 401_469, digest: "cd784e51b0ef927539de1ff98e9774dacdf40989855b1598837249534723c302"
    )
    static let plane = Self(
        length: 22_340, digest: "d7a71bb5ededfc77bc2abac2827388f8a8e4b44d817708cbc97ae14ad26714dc"
    )

    func validate(_ bytes: Data) throws {
        guard bytes.count == length, SHA256.hash(data: bytes).paeoniaHexString == digest else {
            throw ContentProtectionError.malformed
        }
    }
}

@MainActor
enum ReviewMedia {
    nonisolated struct Plan: Codable {
        let memoryID: UUID
        let photo: Upload
        let drawing: Upload

        init() {
            memoryID = UUID()
            photo = Upload()
            drawing = Upload()
        }
    }

    nonisolated struct Upload: Codable {
        let parent: UUID
        let reserve: SyncClientOperation
        let finalize: SyncClientOperation
        let publish: SyncClientOperation

        init() {
            parent = UUID()
            let client = UUID()
            reserve = .init(clientID: client, clientSequence: 1)
            finalize = .init(clientID: client, clientSequence: 2)
            publish = .init(clientID: client, clientSequence: 3)
        }
    }

    private static let title = "A walk through the dunes"
    private static let geometry = WidgetDrawingGeometry(
        x: 26, y: 36, width: 277, height: 241, canvasSide: 320, strokeCount: 44, pointCount: 765
    )

    private struct Samples {
        let beach: Data
        let plane: Data

        init(_ assets: URL) throws {
            beach = try Data(contentsOf: assets.appending(path: "photos/beach-dunes.jpg"))
            plane = try Data(contentsOf: assets.appending(path: "widget-drawing-plane-en.pkdrawing"))
            try ReviewFile.beach.validate(beach)
            try ReviewFile.plane.validate(plane)
            try EncryptedMediaPlayback.validateDrawing(plane)
        }
    }

    private nonisolated struct Write<Fields: Encodable>: Encodable {
        let operation: SyncClientOperation
        let fields: Fields

        func encode(to encoder: any Encoder) throws {
            try ClientOperationFields(operation).encode(to: encoder)
            try fields.encode(to: encoder)
        }
    }

    private nonisolated struct Memory: Encodable {
        let memoryID: UUID
        let title: String
        let date: String
        let assets: [UUID]

        enum CodingKeys: String, CodingKey {
            case memoryID = "p_memory_id"
            case title = "p_title"
            case date = "p_memory_date"
            case assets = "p_media_asset_ids"
        }
    }

    private nonisolated struct Canvas: Decodable {
        let canvasID: UUID
        let coupleID: UUID
        let revisionID: UUID?

        enum CodingKeys: String, CodingKey {
            case canvasID = "canvas_id"
            case coupleID = "couple_id"
            case revisionID = "active_revision_id"
        }
    }

    private nonisolated struct Drawing: Encodable {
        let canvasID: UUID
        let assetID: UUID
        let size: Int
        let hash: String
        let bounds: SealedWidgetBounds
        let validatedAt: Date
        let rendererVersion = "1"
        let validationVersion = "1"

        enum CodingKeys: String, CodingKey {
            case canvasID = "p_canvas_id"
            case assetID = "p_payload_media_asset_id"
            case size = "p_payload_bytes"
            case hash = "p_sha256_hex"
            case bounds = "p_bounds"
            case validatedAt = "p_client_decode_validated_at"
            case rendererVersion = "p_client_renderer_version"
            case validationVersion = "p_client_validation_version"
        }
    }

    static func send(
        client: PaeoniaConvexClient, couple: UUID, assets: URL, directory: URL, plan: Plan
    ) async throws {
        let identity = try client.encryption.requireOnlineIdentity()
        guard identity.coupleID == couple, identity.epochID != nil else { throw ContentProtectionError.unverified }
        let samples = try Samples(assets)
        let store = EncryptedMediaUploadStore(directory: directory.appending(path: "uploads"))
        let uploader = MediaUploader(client: client, store: store)
        var pauses = [Duration.milliseconds(500), .milliseconds(1_500)].makeIterator()
        while true {
            try Task.checkCancellation()
            guard try client.encryption.requireOnlineIdentity() == identity else {
                throw ContentProtectionError.revoked
            }
            do {
                try await sendMemory(samples.beach, couple: couple, uploader: uploader, plan: plan)
                try await sendDrawing(
                    samples.plane, couple: couple, uploader: uploader, store: store, plan: plan.drawing
                )
                return
            } catch {
                guard canRetry(error), let pause = pauses.next() else { throw error }
                try await Task.sleep(for: pause)
            }
        }
    }

    private static func canRetry(_ error: any Error) -> Bool {
        switch error {
        case PaeoniaConvexError.http(let status, _): status == 408 || (500...599).contains(status)
        case PaeoniaConvexError.server("40001", _): true
        default: PaeoniaConvexClient.isRetryableTransientError(error)
        }
    }

    private static func sendMemory(
        _ data: Data, couple: UUID, uploader: MediaUploader, plan: Plan
    ) async throws {
        struct Published: Decodable {
            let memoryID: UUID
            let author: UUID

            enum CodingKeys: String, CodingKey {
                case memoryID = "memory_id"
                case author = "created_by_user_id"
            }
        }
        let client = uploader.client
        // A committed memory can outlive its photo. Respect a later removal by either person.
        let existing: Published? = try await client.query(
            "memories:get_memory", args: ["p_memory_id": plan.memoryID]
        )
        if let existing {
            guard existing.memoryID == plan.memoryID,
                  try existing.author == client.encryption.requireOnlineIdentity().userID
            else { throw ContentProtectionError.wrongContext }
            return
        }
        let photo = try await uploader.upload(
            data, as: MediaUpload(
                parentKind: "memory_media", parentID: plan.photo.parent, purpose: "memory_photo",
                mediaType: "image", mimeType: "image/jpeg", fileExtension: "jpg", coupleID: couple,
                accessibilityText: "Sand dunes beside the sea under a cloudy sky", width: 1_143, height: 1_600
            ),
            reserveOperation: plan.photo.reserve, finalizeOperation: plan.photo.finalize
        )
        let date = PaeoniaConvexClient.formatISO8601(plan.photo.publish.localCreatedAt).prefix(10)
        let memory = Memory(
            memoryID: plan.memoryID, title: title, date: String(date), assets: [photo]
        )
        let saved: UUID = try await client.mutation(
            "memories:create_memory", args: Write(operation: plan.photo.publish, fields: memory)
        )
        guard saved == plan.memoryID else { throw ContentProtectionError.wrongContext }
    }

    private static func sendDrawing(
        _ data: Data, couple: UUID, uploader: MediaUploader, store: EncryptedMediaUploadStore, plan: Upload
    ) async throws {
        let client = uploader.client
        let canvases: [Canvas] = try await client.mutation(
            "widget:get_or_create_widget_canvas", args: ["p_couple_id": couple]
        )
        guard let canvas = canvases.first, canvas.coupleID == couple else { throw ContentProtectionError.wrongContext }
        // The reviewer may already have drawn something. Never replace it, even after a lost reply.
        guard canvas.revisionID == nil else { return }
        let asset = try await uploader.upload(
            data, as: .widgetDrawing(
                revisionID: plan.parent, coupleID: couple, pathContext: .widgetCanvas(canvas.canvasID)
            ),
            reserveOperation: plan.reserve, finalizeOperation: plan.finalize
        )
        let file = try await store.widgetReference(mediaAssetID: asset, encryption: client.encryption)
        guard file.item.parentID == plan.parent, file.item.reserveOperationID == plan.reserve.id,
              try client.encryption.inspect(file.encryptedDescriptor).binding.audience == .shared
        else { throw ContentProtectionError.wrongContext }
        let bounds = try SealedWidgetBounds.seal(
            geometry, description: "A drawing of a plane",
            scope: .init(mediaID: asset, revisionID: plan.parent, author: file.item.ownerUserID, personal: false),
            operation: plan.publish.id, encryption: client.encryption
        )
        let drawing = Drawing(
            canvasID: canvas.canvasID, assetID: asset, size: file.byteSize,
            hash: file.sha256, bounds: bounds, validatedAt: plan.publish.localCreatedAt
        )
        try await client.mutation(
            "widget:submit_widget_drawing_revision", args: Write(operation: plan.publish, fields: drawing)
        )
    }

    /// Only the disposable rehearsal signs in as the recipient.
    static func verify(client: PaeoniaConvexClient, assets: URL) async throws {
        struct ReceivedMemory: Decodable {
            let title: String
            let author: UUID
            let items: [UUID]
            let assets: [UUID]

            enum CodingKeys: String, CodingKey {
                case title
                case author = "created_by_user_id"
                case items = "memory_media_ids"
                case assets = "media_asset_ids"
            }
        }
        struct ReceivedDrawing: Decodable {
            let revisionID: UUID
            let author: UUID
            let assetID: UUID

            enum CodingKeys: String, CodingKey {
                case revisionID = "active_revision_id"
                case author = "active_revision_author_user_id"
                case assetID = "payload_media_asset_id"
            }
        }
        let samples = try Samples(assets)
        let memories: [ReceivedMemory] = try await client.query("memories:get_memories")
        let drawings: [ReceivedDrawing] = try await client.query("widget:get_widget_canvas")
        guard let author = try client.encryption.requireOnlineIdentity().partnerID,
              memories.count == 1, let memory = memories.first, memory.author == author,
              memory.title == title, let item = memory.items.first, let asset = memory.assets.first,
              let photo = try await client.authorizedMedia(
                  for: asset, use: .attachment(.init(.memory, parentID: item, authorID: author))
              ), try await photo.download() == samples.beach,
              let drawing = drawings.first, drawing.author == author,
              let plane = try await client.authorizedMedia(
                  for: drawing.assetID, use: .widgetDrawing(.init(
                      revisionID: drawing.revisionID, mediaAssetID: drawing.assetID, authorUserID: author
                  ))
              ), try await plane.download() == samples.plane
        else { throw ContentProtectionError.malformed }
    }
}
