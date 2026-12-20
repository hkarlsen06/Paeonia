import SwiftUI

// MARK: - Text and who sent it

extension ThreadChatMessageRow {
    func messageText(_ text: String) -> some View {
        Group {
            if let linked = ThreadChatLinkedText.attributed(text) {
                Text(linked)
            } else {
                Text(verbatim: text)
            }
        }
        .font(PaeoniaTypography.body)
        .foregroundStyle(.paeoniaTextPrimary)
        // Links are underlined in the text's own colour, which reads on both bubbles.
        .tint(.paeoniaTextPrimary)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// VoiceOver reads who sent the message and when after it. They go in the value, so the
    /// label stays the message's own words.
    func senderAndTime(_ content: some View) -> some View {
        let sender = isCurrentUser ? String(localized: .dailyChatMessageSenderYou) : participants.partnerName
        let time = row.createdAt.formatted(.dateTime.hour().minute())
        return content.accessibilityValue(Text(verbatim: "\(sender), \(time)"))
    }
}

/// A message's text with its web links and phone numbers made tappable. Detection runs once
/// per text, not on every redraw. Addresses are left out, because the detector reads ordinary
/// Norwegian phrases that start with a number, such as "1 av en lang", as street addresses.
enum ThreadChatLinkedText {
    private final class Entry {
        let text: AttributedString?
        init(_ text: AttributedString?) { self.text = text }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 2_000
        return cache
    }()
    private static let detector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
            | NSTextCheckingResult.CheckingType.phoneNumber.rawValue
    )

    /// Nil when the text has nothing to tap.
    static func attributed(_ text: String) -> AttributedString? {
        let key = text as NSString
        if let entry = cache.object(forKey: key) { return entry.text }
        let linked = detect(in: text)
        cache.setObject(Entry(linked), forKey: key)
        return linked
    }

    /// Fast UTF-8 byte pre-screen before invoking `NSDataDetector`: skips plain chat messages
    /// without domains, URI schemes, `@` addresses, 3+ consecutive digits, or 5+ phone-grouped digits.
    private static func mayContainLinkOrPhone(_ text: String) -> Bool {
        text.utf8.withContiguousStorageIfAvailable(mayContainLinkOrPhoneUTF8)
            ?? Array(text.utf8).withUnsafeBufferPointer(mayContainLinkOrPhoneUTF8)
    }

    private static func mayContainLinkOrPhoneUTF8(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        let count = bytes.count
        var consecutiveDigits = 0
        var phoneGroupDigits = 0
        var idx = 0
        while idx < count {
            let byte = bytes[idx]
            if byte >= 0x30 && byte <= 0x39 {
                consecutiveDigits += 1
                phoneGroupDigits += 1
                if consecutiveDigits >= 3 || phoneGroupDigits >= 5 { return true }
            } else if isLinkTrigger(byte, at: idx, in: bytes) {
                return true
            } else if isPhoneSeparator(byte) {
                consecutiveDigits = 0
            } else if byte < 0x80 {
                consecutiveDigits = 0
                phoneGroupDigits = 0
            } else if let nextIndex = skipNonDigitUTF8Sequence(at: idx, in: bytes, resetPhoneGroup: &phoneGroupDigits) {
                consecutiveDigits = 0
                idx = nextIndex
                continue
            } else {
                return true
            }
            idx += 1
        }
        return false
    }

    @inline(__always)
    private static func isLinkTrigger(_ byte: UInt8, at idx: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        if byte == 0x40 { return true }
        guard idx > 0, idx + 1 < bytes.count else { return false }
        let prev = bytes[idx - 1]
        let next = bytes[idx + 1]
        if byte == 0x3A {
            let prevIsScheme = isASCIILetter(prev) || prev == 0x2B || prev == 0x2D || prev == 0x2E
            let nextIsGraphic = next != 0x20 && next != 0x09 && next != 0x0A && next != 0x0D
            return prevIsScheme && nextIsGraphic
        }
        if byte == 0x2E {
            let prevIsHost = isASCIILetter(prev) || (prev >= 0x30 && prev <= 0x39) || prev >= 0x80
            let nextIsDomain = isASCIILetter(next) || next >= 0x80
            return prevIsHost && nextIsDomain
        }
        return false
    }

    @inline(__always)
    private static func isASCIILetter(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    @inline(__always)
    private static func isPhoneSeparator(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x2D || byte == 0x2E || byte == 0x28 || byte == 0x29 || byte == 0x2B || byte == 0x2F
    }

    /// Skips UTF-8 sequences known not to be digits (NBSP, Latin-1 letters, symbols/hearts,
    /// variation selectors, 4-byte emoji); returns `nil` for other scripts so `NSDataDetector` runs.
    @inline(__always)
    private static func skipNonDigitUTF8Sequence(
        at idx: Int,
        in bytes: UnsafeBufferPointer<UInt8>,
        resetPhoneGroup phoneGroupDigits: inout Int
    ) -> Int? {
        let byte = bytes[idx]
        let count = bytes.count
        if byte == 0xC2 && idx + 1 < count && bytes[idx + 1] == 0xA0 {
            return idx + 2
        }
        guard byte == 0xC3 || byte == 0xE2 || byte >= 0xF0
            || (byte == 0xEF && idx + 1 < count && bytes[idx + 1] == 0xB8)
        else { return nil }
        phoneGroupDigits = 0
        var next = idx + 1
        while next < count && (bytes[next] & 0xC0) == 0x80 { next += 1 }
        return next
    }

    private static func detect(in text: String) -> AttributedString? {
        guard mayContainLinkOrPhone(text), let detector else { return nil }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return nil }
        var attributed = AttributedString(text)
        var found = false
        for match in matches {
            guard let range = Range(match.range, in: text),
                  let url = url(for: match, matched: String(text[range])),
                  let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed)
            else { continue }
            attributed[lower..<upper].link = url
            attributed[lower..<upper].underlineStyle = .single
            found = true
        }
        return found ? attributed : nil
    }

    private static func url(for match: NSTextCheckingResult, matched: String) -> URL? {
        switch match.resultType {
        case .link:
            return match.url
        case .phoneNumber:
            let dialable = (match.phoneNumber ?? matched).filter { $0.isNumber || $0 == "+" }
            return dialable.isEmpty ? nil : URL(string: "tel:\(dialable)")
        default:
            return nil
        }
    }
}
