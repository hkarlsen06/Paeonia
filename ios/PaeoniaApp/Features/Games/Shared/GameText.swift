import Foundation

/// Text rules several games share: how a typed text is tidied before it is
/// sent, and the name a partner gives a finished game item, such as a Story
/// Chain story's title or an Odd Creatures creature's name. They mirror
/// `collapseWhitespace` and `requireGameTitle` in `backend/convex/lib/text.ts`,
/// which check the same rules again on the server, so change both sides
/// together. Lengths count Unicode code points (`unicodeScalars`), not the
/// characters a person sees, so a family emoji made of three people joined by
/// two joiners counts as 5.
package nonisolated enum GameText {
    package static let maxTitleLength = 40

    /// Trims the text and turns every run of whitespace, line breaks included,
    /// into one space.
    package static func collapseWhitespace(_ text: String) -> String {
        text.unicodeScalars
            .split(whereSeparator: { isWhitespace($0) })
            .map { String($0) }
            .joined(separator: " ")
    }

    /// The length that counts against a limit: code points of the collapsed text.
    package static func length(_ text: String) -> Int {
        collapseWhitespace(text).unicodeScalars.count
    }

    /// The name to send, or nil when it is empty or longer than 40 code points.
    package static func title(_ draft: String) -> String? {
        let title = collapseWhitespace(draft)
        guard !title.isEmpty, title.unicodeScalars.count <= maxTitleLength else {
            return nil
        }
        return title
    }

    /// The same set as `\s` in JavaScript, which the server uses.
    package static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            true
        default:
            false
        }
    }
}
