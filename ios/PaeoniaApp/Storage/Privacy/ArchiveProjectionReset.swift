import Foundation
import SwiftData

/// Forget readable projections of an archive this installation can no longer open.
/// The caller commits these changes together with the other history resets.
nonisolated enum ArchiveProjectionReset {
    static func redact(owner: UUID, couple: UUID?, lostArchive: Bool = false, in context: ModelContext) throws {
        try redactNames(owner: owner, couple: couple, in: context)
        guard let couple else { return }
        let visibility = FetchDescriptor<LocalLocationVisibilitySnapshot>(predicate: #Predicate {
            $0.ownerUserID == owner && $0.coupleID == couple
        })
        for row in try context.fetch(visibility) {
            if lostArchive {
                row.viewerSharingEnabled = false
                row.viewerPausedUntil = nil
                row.visibilityStateRawValue = PartnerLocationVisibilityState.disabled.rawValue
            }
            row.partnerLatitude = nil
            row.partnerLongitude = nil
            row.partnerAccuracyMeters = nil
            row.partnerCapturedAt = nil
            row.partnerLocationUpdatedAt = nil
            row.partnerLocationIsStale = false
        }

        let locations = FetchDescriptor<LocalOwnLocationSnapshot>(predicate: #Predicate {
            $0.ownerUserID == owner && $0.coupleID == couple
        })
        let pending: Set<UUID>
        if lostArchive {
            try retireLocationWrites(owner: owner, couple: couple, in: context)
            pending = []
        } else {
            pending = try pendingFixes(owner: owner, couple: couple, in: context)
        }
        for row in try context.fetch(locations) where row.pendingOperationID.map(pending.contains) != true {
            context.delete(row)
        }
    }

    /// Opt-ins, pauses and resumes read the choice version at send time. Never sign one
    /// from a lost archive with the new device, even on a fast clock. Withdrawals still run.
    private static func retireLocationWrites(owner: UUID, couple: UUID, in context: ModelContext) throws {
        let fix = SyncPendingOperationKind.updateLatestPartnerLocation.rawValue
        let consent = SyncPendingOperationKind.updateLocationSharingPreference.rawValue
        let request = FetchDescriptor<LocalPendingSyncOperation>(predicate: #Predicate {
            $0.ownerUserID == owner && ($0.operationKindRawValue == fix || $0.operationKindRawValue == consent)
                && $0.requestData != nil
        })
        let decoder = JSONDecoder()
        for operation in try context.fetch(request) {
            guard let data = operation.requestData else { continue }
            if operation.operationKind == .updateLocationSharingPreference {
                guard let choice = try? decoder.decode(LocationSharingOperationPayload.self, from: data),
                      choice.coupleID == couple, choice.isEnabled else { continue }
            } else {
                guard let reference = try? decoder.decode(LatestLocationReference.self, from: data),
                      reference.coupleID == couple else { continue }
            }
            context.delete(operation)
        }
        PendingSyncOperationCache.invalidate(container: context.container, ownerUserID: owner)
    }

    /// The pin holds the unsent fix. Remove older builds' duplicate coordinates
    /// here because compaction may precede the first outbox drain.
    private static func pendingFixes(owner: UUID, couple: UUID, in context: ModelContext) throws -> Set<UUID> {
        let kind = SyncPendingOperationKind.updateLatestPartnerLocation.rawValue
        let request = FetchDescriptor<LocalPendingSyncOperation>(predicate: #Predicate {
            $0.ownerUserID == owner && $0.operationKindRawValue == kind && $0.requestData != nil
        })
        var pending = Set<UUID>()
        for operation in try context.fetch(request) {
            guard let data = operation.requestData,
                  let reference = try? JSONDecoder().decode(LatestLocationReference.self, from: data),
                  reference.coupleID == couple,
                  let status = SyncPendingOperationStatus(rawValue: operation.statusRawValue) else { continue }
            try operation.removeLegacyCoordinates()
            switch status {
            case .queued, .sending, .retrying, .failedRetryable: pending.insert(operation.clientOperationID)
            case .succeeded, .failedTerminal, .unconfirmed: continue
            }
        }
        return pending
    }

    private static func redactNames(owner: UUID, couple: UUID?, in context: ModelContext) throws {
        let access = FetchDescriptor<LocalAccessSyncSnapshot>(predicate: #Predicate { $0.ownerUserID == owner })
        guard let row = try context.fetch(access).first else { return }
        // A pending restore refers to a former partner, even while unpaired.
        if let request = row.restoreRequestData {
            var value = try? JSONSerialization.jsonObject(with: request) as? [String: Any]
            value?["partner_name"] = nil
            row.restoreRequestData = try value.map { try JSONSerialization.data(withJSONObject: $0) }
        }
        guard let couple, let data = row.relationshipStateData else { return }
        // Keep the relationship, including any fields written by a different build.
        guard var state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawID = state["couple_id"] as? String, let id = UUID(uuidString: rawID) else {
            row.relationshipStateData = nil
            return
        }
        guard id == couple else { return }
        state["partner_account_name"] = nil
        state["partner_nickname"] = nil
        row.relationshipStateData = try JSONSerialization.data(withJSONObject: state)
    }
}
