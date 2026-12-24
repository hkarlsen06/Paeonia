import Foundation

nonisolated extension LocationProtection {
    static func uploaded(_ input: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let me = try encryption.requireIdentity()
        guard ["latitude", "longitude", "accuracy_m"].allSatisfy({ absent(input[$0]) }) else {
            throw ContentProtectionError.malformed
        }
        let mine = try Fix(input, author: me.userID, encryption: encryption)
        var result = input
        result.removeValue(forKey: "sealed_fix")
        result.removeValue(forKey: "meeting_confirmation")
        for (key, value) in mine.point.fields { result[key] = value }
        let partner = result.removeValue(forKey: "meeting_partner")
        if !absent(partner) {
            let theirs = try Fix(row(partner), author: me.partnerID, encryption: encryption)
            result["meeting_confirmation"] = try confirmation(mine, theirs, encryption)
        }
        return result
    }

    static func meetingOptions(_ input: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let me = try encryption.requireIdentity()
        let mine = try Fix(row(input["author"]), author: me.userID, encryption: encryption)
        let theirs = try Fix(row(input["partner"]), author: me.partnerID, encryption: encryption)
        return ["together_now": qualifies(mine, theirs, at: .now)]
    }

    private static func confirmation(_ mine: Fix, _ theirs: Fix, _ encryption: PaeoniaEncryption) throws -> Row? {
        let now = Date()
        guard qualifies(mine, theirs, at: now) else { return nil }
        let me = try encryption.requireIdentity()
        let own = try encryption.inspect(mine.wire)
        let partner = try encryption.inspect(theirs.wire)
        guard let couple = me.coupleID, own.device == me.deviceID, own.author == me.userID,
              partner.author == me.partnerID, own.epoch == me.epochID, partner.epoch == me.epochID else {
            return nil
        }
        let time = now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let hash = (mine.wire + "\n" + theirs.wire).transcriptHash
        let binding = try ContentBinding(
            "location_meeting", object: me.userID.encryptionID, revision: "\(hash):\(milliseconds(time))"
        )
        return [
            "p_couple_id": couple.encryptionID, "p_confirmed_at": time,
            "p_assertion": try encryption.sealEphemeral(Data(), for: binding)
        ]
    }

    /// Both meeting delivery and the local visit prompt use these accuracy and freshness windows.
    /// The last allowed millisecond is inclusive. The returned deadline is the first excluded one.
    package static func meetingFixExpiry(
        author: (accuracy: Double?, capturedAt: Int64),
        partner: (accuracy: Double?, capturedAt: Int64),
        at now: Date
    ) -> Date? {
        let time = Int64((now.timeIntervalSince1970 * 1_000).rounded())
        let authorMaxAge: Int64 = 3_600_000
        let partnerMaxAge: Int64 = 43_200_000
        let latest = time + 300_000
        guard let accuracy = author.accuracy, let otherAccuracy = partner.accuracy,
              (0...500).contains(accuracy), (0...500).contains(otherAccuracy),
              (time - authorMaxAge...latest).contains(author.capturedAt),
              (time - partnerMaxAge...latest).contains(partner.capturedAt) else { return nil }
        let last = min(author.capturedAt + authorMaxAge, partner.capturedAt + partnerMaxAge)
        return Date(timeIntervalSince1970: Double(last + 1) / 1_000)
    }

    /// Meeting delivery keeps its original whole-meter haversine cutoff.
    private static func qualifies(_ author: Fix, _ partner: Fix, at now: Date) -> Bool {
        guard meetingFixExpiry(
            author: (author.point.accuracy, author.capturedAt),
            partner: (partner.point.accuracy, partner.capturedAt),
            at: now
        ) != nil else { return false }
        let radians = Double.pi / 180
        let origin = author.point.latitude * radians
        let destination = partner.point.latitude * radians
        let north = sin((destination - origin) / 2)
        let east = sin((partner.point.longitude - author.point.longitude) * radians / 2)
        let haversine = north * north + cos(origin) * cos(destination) * east * east
        let distance = 2 * 6_371_000 * asin(min(1, sqrt(haversine)))
        return distance.rounded() < 1_000
    }
}
