import Foundation

extension ImportProof {
    /// The normal session is locked when the account closes. Read imported content using
    /// only the installation that was approved before closure, then withdraw that approval.
    static func checkClosedExport(_ phone: TestPhone, _ setup: Setup, _ home: URL) async throws {
        let identity = try phone.client.encryption.requireIdentity()
        _ = try ImportTransport.exchange(["event": "close"])
        phone.client.encryption.lock()
        let service = exports(phone)
        let job = try await service.requestExport(includeFiles: false)
        _ = try ImportTransport.exchange(["event": "assemble"])
        guard let ready = try await service.loadExport(), ready.isReady(), ready.id == job.id,
              ready.ownerArchiveID != nil else { throw Failure("closed account status") }
        let live = try phone.live(RemoteDataExport.self, "dataExportStatus:get_data_export")
        try verify(live.export == ready, "current export locator")
        let checked = exports(phone, parts: Parts(inspection: (setup, ready.partCount)))
        let copy = try await checked.downloadFiles(of: ready) { _ in }
        defer { copy.workspace.remove() }
        try verify(copy.identity?.userID == setup.owner && copy.identity?.deviceID == identity.deviceID &&
            copy.identity?.coupleID == nil && copy.identity?.partnerID == nil, "owner-only authorization")
        try checkAuthorContents(copy, setup)
        try verify((try? phone.client.encryption.requireIdentity()) == nil, "app remained locked")
        try await service.transfer(ready).recheck(copy)
        let fresh = try TestPhone("owner", user: setup.owner, home: home)
        try await verifyPartial(exports(fresh), ready, setup)
        _ = try ImportTransport.exchange(["event": "revoke", "device": identity.deviceID.encryptionID])
        do {
            try await service.transfer(ready).recheck(copy)
            throw Failure("sharing after revocation")
        } catch DataExportServiceError.notAvailable {}
        try await verifyPartial(service, ready, setup)
    }

    static func checkExportAfterPairing(_ phone: TestPhone, _ setup: Setup, current: String) async throws {
        let service = exports(phone)
        let job = try await service.requestExport(includeFiles: false)
        _ = try ImportTransport.exchange(["event": "assemble"])
        guard let ready = try await service.loadExport(), ready.isReady(), ready.id == job.id,
              ready.ownerArchiveID == nil else { throw Failure("current account export") }
        let checked = exports(phone, parts: Parts(inspection: (setup, ready.partCount)))
        let copy = try await checked.downloadFiles(of: ready) { _ in }
        defer { copy.workspace.remove() }
        try verify(copy.identity == phone.client.encryption.requireIdentity(), "current installation")
        try checkAuthorContents(copy, setup, current: current)
    }

    private static func checkAuthorContents(
        _ copy: DataExportReceipt, _ setup: Setup, current: String? = nil
    ) throws {
        let bytes = try copy.files.map { try Data(contentsOf: $0) }.reduce(Data(), +)
        for (field, value) in [
            ("interrupted game", "chili-" + setup.marker),
            ("name", "Åse Ek"), ("note", "note-" + setup.marker),
            ("chat", "chat-13-" + setup.marker), ("answer", "daily-" + setup.marker)
        ] {
            try verify(bytes.contains(Data(value.utf8)), "imported owner " + field)
        }
        if let current { try verify(bytes.contains(Data(current.utf8)), "new relationship note") }
        for value in [setup.otherNote, "new-answer-" + setup.marker, "p1."] {
            try verify(!bytes.contains(Data(value.utf8)), "author scope")
        }
    }

    private static func exports(_ phone: TestPhone, parts: Parts = Parts()) -> DataExportService {
        DataExportService(client: phone.client, downloader: parts, ownerVault: { _ in phone.coordinator.vault })
    }

    private static func verifyPartial(_ service: DataExportService, _ job: DataExport, _ setup: Setup) async throws {
        let copy = try await service.downloadFiles(of: job) { _ in }
        defer { copy.workspace.remove() }
        let bytes = try copy.files.map { try Data(contentsOf: $0) }.reduce(Data(), +)
        try verify(copy.identity == nil && copy.needsRecovery, "no device authorization")
        try verify(bytes.contains(Data("missing_key".utf8)), "missing keys")
        for value in [setup.marker, setup.otherNote, "Åse Ek", "p1."] {
            try verify(!bytes.contains(Data(value.utf8)), "partial export scope")
        }
    }

    private nonisolated struct Parts: DataExportFileDownloading {
        var inspection: (Setup, Int)?

        func download(
            _ link: DataExportDownloadLink, proof: String, to directory: URL,
            onBytes: @escaping @Sendable (Int64) -> Void
        ) throws -> URL {
            let request = ["event": "part", "url": link.url.absoluteString, "proof": proof]
            let bytes = try JSONDecoder().decode(Data.self, from: ImportTransport.exchange(request))
            let url = directory.appending(path: UUID().uuidString)
            try bytes.write(to: url)
            if let (setup, count) = inspection {
                // Inspect the rows before the app can redact a field or mark it as unavailable.
                try DataExportPart.read(url, link: link, partCount: count) { entry, input in
                    let data = try entry.read(from: input)
                    try verify(!data.contains(Data(setup.marker.utf8)) &&
                        !data.contains(Data(setup.otherNote.utf8)), "cleartext in export response")
                    if entry.kind == .rows {
                        try checkAuthors(JSONSerialization.jsonObject(with: data), owner: setup.owner)
                    }
                }
            }
            onBytes(Int64(bytes.count))
            return url
        }

        private func checkAuthors(_ value: Any, owner: UUID) throws {
            if let text = value as? String, text.hasPrefix("p1.") {
                try verify(try ContentCipher.inspect(text).author == owner, "partner envelope in export")
            } else if let row = value as? [String: Any] {
                for field in row.values { try checkAuthors(field, owner: owner) }
            } else if let list = value as? [Any] {
                for item in list { try checkAuthors(item, owner: owner) }
            }
        }
    }
}
