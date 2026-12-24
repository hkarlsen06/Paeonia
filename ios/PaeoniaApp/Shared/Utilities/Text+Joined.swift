import SwiftUI

extension Text {
    /// The most pieces one interpolation joins. Formatting a string with about
    /// 150 or more arguments overflows, and the whole text then draws
    /// nothing, so longer ones are joined in groups.
    private static let piecesPerJoin = 64

    /// Joins texts through string interpolation, which keeps each piece's style
    /// and tag. Text addition (`+`) is deprecated. Joins in groups of at most
    /// `piecesPerJoin`, then joins the groups the same way.
    package static func joined(_ texts: [Text]) -> Text {
        guard texts.count > piecesPerJoin else { return interpolated(texts) }
        let groups = stride(from: 0, to: texts.count, by: piecesPerJoin).map { start in
            interpolated(Array(texts[start..<min(start + piecesPerJoin, texts.count)]))
        }
        return joined(groups)
    }

    private static func interpolated(_ texts: [Text]) -> Text {
        var interpolation = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: texts.count)
        for text in texts {
            interpolation.appendInterpolation(text)
        }
        return Text(LocalizedStringKey(stringInterpolation: interpolation))
    }
}
