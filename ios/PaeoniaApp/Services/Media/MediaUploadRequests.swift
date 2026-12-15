import CryptoKit
import Foundation

nonisolated struct FinalizedMediaUploadResponse: Decodable, Sendable {
    let mediaAssetID: UUID
    let uploadStatus: String

    enum CodingKeys: String, CodingKey {
        case mediaAssetID = "media_asset_id"
        case uploadStatus = "upload_status"
    }
}

/// The size and hash finalize checks the stored file against.
nonisolated struct MediaUploadContent: Sendable, Equatable {
    let byteSize: Int64
    let sha256Hex: String

    init(byteSize: Int64, sha256Hex: String) {
        self.byteSize = byteSize
        self.sha256Hex = sha256Hex
    }

    init(_ data: Data) {
        byteSize = Int64(data.count)
        sha256Hex = SHA256.hash(data: data).paeoniaHexString
    }
}

nonisolated struct MediaReserveRequest: Encodable {
    let upload: MediaUpload
    let operation: SyncClientOperation
    let signedIntent: String?
    var signedRotation: String?

    enum CodingKeys: String, CodingKey {
        case encryptedReservation = "p_encrypted_reservation"
        case encryptedRotation = "p_encrypted_rotation"
        case supportDisclosure = "p_support_disclosure"
        case reservedParentKind = "p_reserved_parent_kind"
        case reservedParentID = "p_reserved_parent_id"
        case uploadPurpose = "p_upload_purpose"
        case mediaType = "p_media_type"
        case fileExtension = "p_file_extension"
        case coupleID = "p_couple_id"
        case pathContext = "p_path_context"
        case accessibilityText = "p_accessibility_text"
        case mediaAssetID = "p_media_asset_id"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(upload.parentKind, forKey: .reservedParentKind)
        try container.encode(upload.parentID, forKey: .reservedParentID)
        try container.encode(upload.purpose, forKey: .uploadPurpose)
        try container.encode(upload.mediaType, forKey: .mediaType)
        if let signedIntent {
            try container.encode(signedIntent, forKey: .encryptedReservation)
            try container.encodeIfPresent(signedRotation, forKey: .encryptedRotation)
            try container.encode(EncryptedMedia.fileExtension, forKey: .fileExtension)
        } else {
            guard upload.purpose == "problem_report_screenshot" else { throw ContentProtectionError.wrongContext }
            try container.encode(true, forKey: .supportDisclosure)
            try container.encode(upload.fileExtension, forKey: .fileExtension)
        }
        try container.encodeIfPresent(upload.coupleID, forKey: .coupleID)
        try container.encodeIfPresent(upload.pathContext, forKey: .pathContext)
        try container.encodeIfPresent(upload.accessibilityText, forKey: .accessibilityText)
        try container.encodeIfPresent(upload.mediaAssetID, forKey: .mediaAssetID)
        try ClientOperationFields(operation).encode(to: encoder)
    }
}

nonisolated struct MediaFinalizeRequest: Encodable {
    let upload: MediaUpload
    let reservation: MediaUploadReservation
    let storageID: String
    let content: MediaUploadContent
    let reserveOperationID: UUID
    let operation: SyncClientOperation
    let encryptedDescriptor: String?
    let sharedDescriptor: String?

    func validateAccess(using encryption: PaeoniaEncryption) throws {
        if let context = reservation.context, encryptedDescriptor != nil {
            try context.validate(using: encryption)
            return
        }
        // Only the explicitly selected report image has no encrypted reservation.
        guard reservation.context == nil, encryptedDescriptor == nil, sharedDescriptor == nil,
              upload.parentKind == "problem_report", upload.purpose == "problem_report_screenshot" else {
            throw ContentProtectionError.wrongContext
        }
    }

    enum CodingKeys: String, CodingKey {
        case encryptedDescriptor = "p_encrypted_descriptor"
        case sharedDescriptor = "p_shared_encrypted_descriptor"
        case supportDisclosure = "p_support_disclosure"
        case mediaAssetID = "p_media_asset_id"
        case reservedByClientOperationID = "p_reserved_by_client_operation_id"
        case bucket = "p_bucket"
        case storagePath = "p_storage_path"
        case storageID = "p_storage_id"
        case reservedParentKind = "p_reserved_parent_kind"
        case reservedParentID = "p_reserved_parent_id"
        case uploadPurpose = "p_upload_purpose"
        case mediaType = "p_media_type"
        case mimeType = "p_mime_type"
        case byteSize = "p_byte_size"
        case sha256Hex = "p_sha256_hex"
        case width = "p_width"
        case height = "p_height"
        case durationMs = "p_duration_ms"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(reservation.mediaAssetID, forKey: .mediaAssetID)
        try container.encode(reserveOperationID, forKey: .reservedByClientOperationID)
        try container.encode(reservation.bucket, forKey: .bucket)
        try container.encode(reservation.storagePath, forKey: .storagePath)
        try container.encode(storageID, forKey: .storageID)
        try container.encode(upload.parentKind, forKey: .reservedParentKind)
        try container.encode(upload.parentID, forKey: .reservedParentID)
        try container.encode(upload.purpose, forKey: .uploadPurpose)
        try container.encode(upload.mediaType, forKey: .mediaType)
        try container.encode(content.byteSize, forKey: .byteSize)
        try container.encode(content.sha256Hex, forKey: .sha256Hex)
        if let encryptedDescriptor {
            try container.encode(EncryptedMedia.mimeType, forKey: .mimeType)
            try container.encode(encryptedDescriptor, forKey: .encryptedDescriptor)
            try container.encodeIfPresent(sharedDescriptor, forKey: .sharedDescriptor)
        } else {
            guard upload.purpose == "problem_report_screenshot" else { throw ContentProtectionError.wrongContext }
            try container.encode(true, forKey: .supportDisclosure)
            try container.encode(upload.mimeType, forKey: .mimeType)
            try container.encodeIfPresent(upload.width, forKey: .width)
            try container.encodeIfPresent(upload.height, forKey: .height)
        }
        try ClientOperationFields(operation).encode(to: encoder)
    }
}
