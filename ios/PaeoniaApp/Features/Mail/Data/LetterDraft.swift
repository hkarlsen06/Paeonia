import Foundation

/// The photo in a letter being written, compressed once when it was picked. Its bytes live in
/// their own file, named by `id`, so typing never writes them again.
nonisolated struct LetterPhoto: Codable, Equatable, Sendable {
    /// New each time a photo is picked, so a different photo is a different send.
    let id: UUID
    let mimeType: String
    let fileExtension: String
    let width: Int
    let height: Int
}

/// What a letter says and when it arrives, as the composer builds it.
nonisolated struct LetterContent: Codable, Equatable, Sendable {
    var templateKey: LetterTemplate.Key
    var body: String
    var delivery: LetterDelivery = .now
    var photo: LetterPhoto?
    /// The photo a sent letter already has on the server, kept as it is while the letter is
    /// changed. Never set together with `photo`, which replaces it.
    var storedPhotoID: UUID?

    init(templateKey: LetterTemplate.Key, body: String) {
        self.templateKey = templateKey
        self.body = body
    }

    /// The note as the server stores it.
    var trimmedBody: String {
        LetterBody.trimmed(body)
    }

    var canSend: Bool {
        LetterBody.canSend(body)
    }

    /// Whether `letter`, as its author reads it from the server, holds what the author made
    /// here: the card, the note, and a photo or none. `LetterDraft.isStored` tells one photo from
    /// another. A letter an earlier try already stored keeps what that try sent. When it arrives is
    /// left out on purpose. The server and the app both move a set time that has passed, and a letter
    /// that went at another time lost nothing the author wrote.
    /// An envelope this phone can't read is no reason to send the letter twice.
    func matches(_ letter: Letter) -> Bool {
        let hasPhoto = photo != nil || storedPhotoID != nil
        return letter.templateKey == templateKey && letter.body == trimmedBody
            && (letter.mediaAssetID != nil) == hasPhoto && matchesEnvelope(letter)
    }

    private func matchesEnvelope(_ letter: Letter) -> Bool {
        let isOpenWhen = letter.deliveryKind == .openWhen
        guard isOpenWhen, let written = letter.occasion else { return isOpenWhen == (delivery.kind == .openWhen) }
        return written == delivery.occasion?.settled
    }
}

/// The client operations of one send. A retry reuses them, so the server sees the same
/// photo reservation and the same send again.
nonisolated struct LetterSendOperations: Codable, Equatable, Sendable {
    let reserve: SyncClientOperation
    let finalize: SyncClientOperation
    let send: SyncClientOperation
}

nonisolated struct LetterSend: Codable, Equatable, Sendable {
    let id: UUID
    let content: LetterContent
    let operations: LetterSendOperations
    /// Only with a hidden letter.
    var goodbye: SentGoodbye?
}

/// A hidden letter's time once a longer visit moved it to `to`. A new time is always worked out from
/// what its author asked for, and the goodbye it was asked for with, as the server does.
nonisolated struct MovedLetterTime: Codable, Equatable, Sendable {
    let asked: Date
    let before: LetterGoodbye
    var to: Date
}

/// The parts of writing a letter. `MailComposerView` puts them in order. A saved draft holds the number.
nonisolated enum LetterComposerStep: Int, Codable, Sendable {
    case template
    case note
    case photo
    case delivery
    /// The envelope, picked before anything is written.
    case envelope
}

/// The letter one person is writing. There is at most one per person on a phone, and only
/// `LetterComposer` writes it.
nonisolated struct LetterDraft: Codable, Equatable, Sendable {
    var content: LetterContent
    /// The step the author was on, where the composer opens again.
    var step: LetterComposerStep = .note
    /// The last send that started and was not seen to finish. It is saved before the request
    /// goes out and stays until the server is seen to have the letter, so every later send of
    /// this draft carries the same letter id and the server stores the letter once.
    var pendingSend: LetterSend?
    var changing: UUID?
    /// True once the author picked when the letter arrives, so a default never moves it again.
    var deliveryIsChosen = false
    /// The letter being changed waits for the next meeting, so keeping that needs no new check.
    var keepsMeeting = false
    /// A save of this change may have reached the server, but no answer said so. The letter may
    /// already hold it, so discarding the change cannot promise the letter stays as it was.
    var unconfirmed = false
    /// Only the envelope is picked, so there is no letter to write on yet. Nil once a card is
    /// picked, and in a draft from a version before "Open when" letters.
    var awaitsCard: Bool?
    /// Set for a hidden letter, which arrives after the partners have said goodbye and never at
    /// once. Nil for every other letter, and in a draft from a version before these.
    var goodbye: LetterGoodbye?
    /// Counts only while the letter still arrives at `to`. Nil in a draft from a version before
    /// hidden letters.
    var movedTime: MovedLetterTime?

    /// The send to make now. A draft that started a send keeps that send's letter id, even when
    /// the letter changed since, as when a set time that passed was moved. An operation is reused
    /// while its part of the letter is unchanged and is new otherwise, because the server refuses
    /// an operation sent again with another request.
    func nextSend(partnerZone: TimeZone? = nil, makeOperation: () -> SyncClientOperation) -> LetterSend {
        let sentGoodbye = goodbye.map { SentGoodbye($0, arrives: content.delivery, partnerZone: partnerZone) }
        guard let pendingSend else {
            return LetterSend(
                id: changing ?? UUID(),
                content: content,
                operations: LetterSendOperations(
                    reserve: makeOperation(), finalize: makeOperation(), send: makeOperation()
                ),
                goodbye: sentGoodbye
            )
        }
        if pendingSend.content == content, pendingSend.goodbye == sentGoodbye { return pendingSend }
        let samePhoto = pendingSend.content.photo == content.photo
        let operations = pendingSend.operations
        return LetterSend(
            id: pendingSend.id,
            content: content,
            operations: LetterSendOperations(
                reserve: samePhoto ? operations.reserve : makeOperation(),
                finalize: samePhoto ? operations.finalize : makeOperation(),
                send: makeOperation()
            ),
            goodbye: sentGoodbye
        )
    }
}

nonisolated extension LetterDraft {
    /// A change to `letter`, which this person sent and which has not arrived, starting from
    /// what it says now. Nil for a letter that arrived or that this phone cannot read.
    /// `goodbye` is the one a hidden letter waits for.
    init?(changing letter: Letter, goodbye: LetterGoodbye? = nil) {
        guard letter.state == .sealed, let templateKey = letter.templateKey, let body = letter.body,
              let kind = letter.deliveryKind
        else { return nil }
        var content = LetterContent(templateKey: templateKey, body: body)
        content.storedPhotoID = letter.mediaAssetID
        switch kind {
        case .now:
            content.delivery = .now
        case .morning:
            content.delivery = .morning
        case .together:
            content.delivery = .together
        case .at:
            guard let deliverAt = letter.deliverAt else { return nil }
            content.delivery = .at(deliverAt)
        case .openWhen:
            // An envelope this phone can't read is written again.
            content.delivery = .openWhen(letter.occasion ?? .own(""))
        }
        self.init(content: content)
        changing = letter.id
        deliveryIsChosen = true
        keepsMeeting = kind == .together
        self.goodbye = goodbye
        if let goodbye, let asked = letter.askedDeliverAt, let deliverAt = letter.deliverAt {
            movedTime = MovedLetterTime(asked: asked, before: goodbye, to: deliverAt)
        }
    }

    /// Whether `letter`, the letter being changed as the server has it, already holds this change:
    /// the card, the note, the kept photo or none, and when it arrives. Only a change that was sent
    /// can have landed. A change with a newly picked photo is left to its next save, since a letter
    /// that still has the old photo looks the same. The app moves a time that passed on in the
    /// draft, so a letter whose time has come is held against the time that was sent.
    func landed(in letter: Letter, now: Date) -> Bool {
        guard letter.id == changing, let sent = pendingSend?.content, content.photo == nil, content.matches(letter),
              letter.mediaAssetID == content.storedPhotoID
        else { return false }
        let hasGone = letter.state != .sealed || letter.deliverAt.map { $0 <= now } == true
        return letter.arrives(as: hasGone ? sent.delivery : content.delivery)
    }

    /// Whether `letter`, which a try of the pending send stored, holds everything the author made here.
    /// The app names an uploaded photo after the operation that reserved it (`MediaUpload.context`),
    /// and a newly picked photo gets a new one (`nextSend`), so an earlier photo tells itself apart.
    func isStored(as letter: Letter) -> Bool {
        guard content.matches(letter) else { return false }
        guard let photo = content.photo else { return true }
        return pendingSend?.content.photo == photo && pendingSend?.operations.reserve.id == letter.mediaAssetID
    }

    /// When the letter arrives as long as its author has picked no time.
    func unpickedDelivery(now: Date, partnerZone: TimeZone?) -> LetterDelivery {
        goodbye.map { .at($0.evening(after: now, partnerZone: partnerZone)) } ?? .now
    }

    /// What its author asked for, when the letter now arrives at `date`. The time a longer visit gave it
    /// isn't one they picked for after the visit.
    private func asked(at date: Date, before goodbye: LetterGoodbye) -> MovedLetterTime {
        if let movedTime, movedTime.to == date { return movedTime }
        return MovedLetterTime(asked: date, before: goodbye, to: date)
    }

    /// The server moved the letter from `date` to `later`, and this phone may not know the longer visit yet.
    mutating func move(from date: Date, to later: Date) {
        guard let goodbye else { return }
        var time = asked(at: date, before: goodbye)
        time.to = later
        movedTime = time
        content.delivery = .at(later)
    }

    /// Puts `goodbye` in place of the one the letter waited for. The letter then arrives that
    /// evening, or by the time its author picked (`LetterGoodbye.arrival`). A visit that got shorter
    /// again never brings the letter forward.
    mutating func setGoodbye(_ goodbye: LetterGoodbye, now: Date, partnerZone: TimeZone?) {
        let earlier = self.goodbye ?? goodbye
        self.goodbye = goodbye
        guard case let .at(date) = content.delivery else { return }
        guard deliveryIsChosen else {
            content.delivery = unpickedDelivery(now: now, partnerZone: partnerZone)
            return
        }
        var time = asked(at: date, before: earlier)
        let zone = LetterDelivery.at(time.asked).toldZone(partnerZone: partnerZone) ?? .current
        time.to = max(date, goodbye.arrival(asked: time.asked, before: time.before, zone: zone))
        movedTime = time
        content.delivery = .at(time.to)
    }

    /// When a birthday card arrives because its author has not picked a time, so the delivery
    /// step can name the day. Nil otherwise.
    var birthdayArrival: Date? {
        guard !deliveryIsChosen, content.templateKey == .birthday, case let .at(date) = content.delivery else {
            return nil
        }
        return date
    }
}

/// A draft as the phone stored it, with the purge generation it was read in. Writes made from
/// it carry that generation, so none of them lands after a privacy purge.
nonisolated struct StoredLetterDraft: Sendable {
    var draft: LetterDraft?
    /// Nil when the draft has no photo, or when its photo file is gone.
    var photo: Data?
    var generation: Int
}
