import Foundation

/// The photos of one thing a search can find, with what the phone recognised in them.
nonisolated struct SearchPhotos: Sendable {
    /// Less than the couple's own words, which know what the photo is about.
    private static let thingWeight: Float = 0.7
    private static let broadWeight: Float = 0.45
    private static let textWeight: Float = 0.8

    let all: [CouplePhoto]
    private let contents: [PhotoContents?]

    init(_ photos: [(assetID: UUID, context: MediaReadContext)], in content: SearchLocalContent) {
        all = photos.map { CouplePhoto(assetID: $0.assetID, context: $0.context) }
        contents = photos.map { content.photos[$0.assetID] }
    }

    var fields: [SearchEntry.Field] {
        contents.compactMap(\.self).flatMap { found in
            found.things.map { name in
                SearchEntry.Field(
                    PhotoNames.words(for: name), weight: PhotoNames.isBroad(name) ? Self.broadWeight : Self.thingWeight
                )
            } + [found.text].compactMap(\.self).map { SearchEntry.Field($0, weight: Self.textWeight) }
        }
    }

    /// The writing in the photos, which a row can show like any other text that matched.
    var texts: [String] { contents.compactMap { $0?.text } }

    /// The photo the words were found in, else the first one.
    func match(for words: Set<SearchWord>) -> CouplePhoto? {
        let match = contents.firstIndex { found in
            guard let found else { return false }
            return (found.things.map(PhotoNames.words) + [found.text].compactMap(\.self))
                .contains { SearchText.has(words, in: $0) }
        }
        return match.map { all[$0] } ?? all.first
    }
}
