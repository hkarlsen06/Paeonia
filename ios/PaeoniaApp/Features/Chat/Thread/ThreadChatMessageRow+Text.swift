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

/// A message's text with its web links, phone numbers and addresses made tappable.
/// Detection runs once per text, not on every redraw.
enum ThreadChatLinkedText {
    private final class Entry {
        let text: AttributedString?
        init(_ text: AttributedString?) { self.text = text }
    }

    private static let cache = NSCache<NSString, Entry>()
    private static let detector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
            | NSTextCheckingResult.CheckingType.phoneNumber.rawValue
            | NSTextCheckingResult.CheckingType.address.rawValue
    )

    /// Nil when the text has nothing to tap.
    static func attributed(_ text: String) -> AttributedString? {
        let key = text as NSString
        if let entry = cache.object(forKey: key) { return entry.text }
        let linked = detect(in: text)
        cache.setObject(Entry(linked), forKey: key)
        return linked
    }

    private static func detect(in text: String) -> AttributedString? {
        guard let detector else { return nil }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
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
        case .address:
            var components = URLComponents(string: "https://maps.apple.com/")
            components?.queryItems = [URLQueryItem(name: "q", value: matched)]
            return components?.url
        default:
            return nil
        }
    }
}
