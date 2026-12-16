import Foundation

nonisolated enum PairingInviteCodeError: Error, Equatable {
    case empty
    case invalidLength
    case invalidCharacters
    case invalidJoinURL
}

nonisolated enum PairingInviteCode {
    static let length = 6
    static let privateLength = length * 2
    /// How many days an invite works. The server accepts up to this plus one day
    /// (`backend/convex/pairing.ts`).
    static let lifetimeDays = 30

    private static let allowedCharacters = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let separatorCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "-_"))

    static func normalized(_ rawValue: String) throws -> String {
        let value = try inviteCodeCandidate(from: rawValue)
        var normalized = ""
        normalized.reserveCapacity(value.count)

        for scalar in value.unicodeScalars {
            if separatorCharacters.contains(scalar) {
                continue
            }

            let uppercased = Character(scalar).uppercased()
            switch uppercased {
            case "I", "L":
                normalized.append("1")
            case "O":
                normalized.append("0")
            default:
                normalized.append(contentsOf: uppercased)
            }
        }

        guard !normalized.isEmpty else {
            throw PairingInviteCodeError.empty
        }

        guard normalized.count == length else {
            throw PairingInviteCodeError.invalidLength
        }

        guard normalized.allSatisfy({ allowedCharacters.contains($0) }) else {
            throw PairingInviteCodeError.invalidCharacters
        }

        return normalized
    }

    /// Partial input is valid while typing. Reject the entire edit on an extra or
    /// unknown character so a paste can never submit just its first six characters.
    static func entryText(_ raw: String) -> String? {
        joinLinkCode(in: raw) ?? typedText(raw)
    }

    static func typedText(_ raw: String) -> String? {
        guard let text = entryCharacters(raw), text.count <= length else { return nil }
        return text
    }

    /// Only the editor can handle two groups. A server lookup still takes
    /// exactly one, even when someone pastes a complete private code.
    static func entryCharacters(_ raw: String) -> String? {
        var text = ""
        for scalar in raw.unicodeScalars where !separatorCharacters.contains(scalar) {
            guard scalar.isASCII, text.count < privateLength else { return nil }
            let mapped = canonicalCharacter(Character(Character(scalar).uppercased()))
            guard allowedCharacters.contains(mapped) else { return nil }
            text.append(mapped)
        }
        return text
    }

    static func joinLinkCode(in text: String) -> String? {
        // A code-only caller cannot carry the private invitation through sign-in.
        guard let link = joinLink(in: text), link.fragment() == nil else { return nil }
        return PairingJoinURL.inviteCode(from: link)
    }

    static func joinLink(in text: String) -> URL? {
        try? pastedLink(in: text)
    }

    /// A message can also contain an App Store link. Two different invites
    /// are ambiguous even when their six visible characters agree. A broken
    /// private link must never leave a public link as the only candidate.
    static func pastedLink(in text: String) throws -> URL? {
        var result: URL?
        for token in text.split(whereSeparator: \.isWhitespace) {
            // A private link ends in base64url. Trimming punctuation can remove
            // part of the key or turn a malformed link into a different one.
            let trimmed = token.contains("#") || token.contains("?")
                ? String(token) : token.trimmingCharacters(in: .punctuationCharacters)
            guard let url = URL(string: trimmed, encodingInvalidCharacters: false),
                  PairingJoinURL.recognizes(url) else {
                if trimmed.contains("#pi1.") || trimmed.lowercased().contains("paeonia://connect/") {
                    throw PairingInviteCodeError.invalidJoinURL
                }
                continue
            }
            guard PairingJoinURL.inviteCode(from: url) != nil,
                  result == nil || result?.absoluteString == url.absoluteString else {
                throw PairingInviteCodeError.invalidJoinURL
            }
            result = url
        }
        return result
    }

    private static func canonicalCharacter(_ character: Character) -> Character {
        switch character {
        case "I", "L": "1"
        case "O": "0"
        default: character
        }
    }

    private static func inviteCodeCandidate(from rawValue: String) throws -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PairingInviteCodeError.empty
        }

        guard let url = URL(string: trimmed),
              let host = url.host()?.lowercased(),
              host == PairingJoinURL.host
        else {
            return trimmed
        }

        let components = url.pathComponents.filter { $0 != "/" }
        guard url.scheme?.lowercased() == "https", url.fragment() == nil,
              url.user == nil, url.password == nil, url.port == nil, components.count == 2,
              components[0] == PairingJoinURL.joinPathComponent
        else {
            throw PairingInviteCodeError.invalidJoinURL
        }

        return components[1]
    }
}

nonisolated enum PairingJoinURL {
    static let host = "paeonia.no"
    static let joinPathComponent = "join"

    private static let webScheme = "https"
    private static let appScheme = "paeonia"
    private static let privateHost = "connect"

    static func make(inviteCode rawInviteCode: String) throws -> URL {
        let inviteCode = try PairingInviteCode.normalized(rawInviteCode)
        var components = URLComponents()
        components.scheme = webScheme
        components.host = host
        components.path = "/\(joinPathComponent)/\(inviteCode)"

        guard let url = components.url else {
            throw PairingInviteCodeError.invalidJoinURL
        }

        return url
    }

    /// The website's "Open Paeonia" action carries only the visible code.
    static func makeAppURL(inviteCode rawInviteCode: String) throws -> URL {
        let inviteCode = try PairingInviteCode.normalized(rawInviteCode)
        var components = URLComponents()
        components.scheme = appScheme
        components.host = joinPathComponent
        components.path = "/\(inviteCode)"

        guard let url = components.url else {
            throw PairingInviteCodeError.invalidJoinURL
        }

        return url
    }

    /// True even for an incomplete invitation. Other links still reach the app router.
    static func recognizes(_ url: URL) -> Bool {
        switch (url.scheme?.lowercased(), url.host()?.lowercased()) {
        case (appScheme, privateHost), (appScheme, joinPathComponent):
            true
        case (webScheme, host):
            url.pathComponents.first(where: { $0 != "/" }) == joinPathComponent
        default:
            false
        }
    }

    static func inviteCode(from url: URL) -> String? {
        guard recognizes(url), url.user == nil, url.password == nil, url.port == nil else { return nil }
        if url.host()?.lowercased() == privateHost {
            return try? PrivatePairingInvitation(url: url).code
        }

        guard url.fragment() == nil else { return nil }
        let components = url.pathComponents.filter { $0 != "/" }
        if url.scheme?.lowercased() == webScheme {
            guard components.count == 2 else { return nil }
            return try? PairingInviteCode.normalized(components[1])
        }
        guard url.query() == nil, components.count == 1 else { return nil }
        return try? PairingInviteCode.normalized(components[0])
    }
}
