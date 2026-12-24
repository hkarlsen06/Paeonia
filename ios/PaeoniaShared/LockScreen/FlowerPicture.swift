/// The pictures of the couple's flower that the widget shows, drawn by `scripts/render-flower-pictures`.
nonisolated enum FlowerPicture {
    /// The days with a picture of their own. The flower changes every day in the last two weeks,
    /// and more slowly before that.
    static let days = Array(0...15) + [18, 22, 27, 35, 46, 61, 91]

    static func name(daysLeft: Int) -> String {
        "FlowerDay\(days.last { $0 <= max(daysLeft, 0) } ?? 0)"
    }
}
