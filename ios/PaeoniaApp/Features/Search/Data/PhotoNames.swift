import Foundation

/// Everyday words, in English and Norwegian, for the names Apple's image recognition gives things in a
/// photo. Its list of names is fixed, so the words are too. They are only searched, never shown.
nonisolated enum PhotoNames {
    /// The words a search finds this name by. Empty for a name that says too little.
    static func words(for name: String) -> String {
        guard !vague.contains(name) else { return "" }
        let own = name.split(separator: "_").filter { !qualifiers.contains(String($0)) }.joined(separator: " ")
        return everyday[name].map { own + " " + $0 } ?? own
    }

    /// Names of whole groups. The recogniser adds them to the name of the thing itself, so they count
    /// for less than that.
    static func isBroad(_ name: String) -> Bool { broad.contains(name) }

    private static let vague: Set<String> = [
        "arthropods", "celestial_body", "celestial_body_other", "consumer_electronics", "container", "conveyance",
        "cord", "domicile", "engine_vehicle", "frozen", "housewares", "interior_room", "interior_shop", "land",
        "liquid", "machine", "material", "matches", "media", "optical_equipment", "pole", "portal", "raw_glass",
        "recreation", "structure", "textile", "tool", "ungulates", "utensil", "wood_natural", "wood_processed",
    ]
    private static let qualifiers: Set<String> = [
        "construction", "cooking", "drinking", "jockey", "other", "real", "regular", "single", "veggie",
    ]
    private static let broad: Set<String> = [
        "adult", "animal", "appliance", "art", "baked_goods", "building", "canine", "clothing", "decoration", "dessert",
        "drink", "feline", "food", "footwear", "fruit", "furniture", "insect", "mammal", "music", "musical_instrument",
        "outdoor", "people", "plant", "reptile", "seafood", "sky", "sport", "sports_equipment", "tableware",
        "vegetable", "vegetation", "vehicle", "water", "water_body", "watercraft",
    ]

    /// `Resources/Search/PhotoNames.txt`, one name to a line: `apartment=flat leilighet`.
    private static let everyday: [String: String] = {
        guard let file = Bundle.main.url(forResource: "PhotoNames", withExtension: "txt"),
              let list = try? String(contentsOf: file, encoding: .utf8) else { return [:] }
        let names = list.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "=")
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }
        return Dictionary(names, uniquingKeysWith: { first, _ in first })
    }()
}
