/// One typed word, and how well a word of a text fits it by spelling.
struct QueryWord {
    let word: SearchWord
    let stem: SearchWord
    let meaning: SearchMeanings.Entry?
    /// The table has the word itself, so it is unlikely to be a slip.
    let isInTable: Bool
    /// The last word while the person types, which any longer word may be the end of.
    let isUnfinished: Bool
    /// "The", "og": words that say nothing about what is looked for.
    let isCommon: Bool

    init(_ token: SearchToken, meanings: SearchMeanings?, isUnfinished: Bool) {
        word = token.word
        stem = SearchStem.stem(token.word)
        meaning = meanings?.meaning(of: token.spelling)
        isInTable = meanings?.entry(of: token.spelling) != nil
        self.isUnfinished = isUnfinished
        isCommon = Self.common.contains(word.text)
    }

    static let common = Set("""
        look looks looking looked find finding found search leter lete lette etter finne finner fant a an the
        and or but if of to in on at by for with from as is am are was were be been being do does did done has
        have had i me my you your he him his she her it its we us our they them their this that these those
        there here what which who when where why how not no yes so too very just can could will would shall
        should may might must about up out then than when again also some any en ei et og eller men hvis av til
        i pa ved for med fra som er var vaert vaere bli ble blir har hadde ha jeg meg min mitt mine du deg din
        ditt dine han ham hans hun henne hennes det den de dem deres vi oss var dette disse der her hva hvilken
        hvilket hvem nar hvor hvorfor hvordan ikke ja nei sa ogsa bare kan kunne vil ville skal skulle ma matte
        om opp ut da enn igjen noe noen seg sin sitt sine at eg ikkje say says said saying tell tells told talk
        talked talking wrote write written get gets got getting go goes going went gone much many thing things
        something si sier sa sagt fortelle fortalte fortalt snakke snakker snakket snakka skrev skrive skriver
        skrevet ga gar gikk gatt fikk mye mange ting tingen
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    func spellingFit(with other: SearchWord, stem otherStem: SearchWord, isKnown: Bool, _ tuning: SearchTuning)
        -> Float {
        if other == word { return 1 }
        if isCommon { return 0 }
        if stem.count >= 3, otherStem == stem { return tuning.stem }
        let part = word.count < other.count
            ? fitAsPart(of: other, stem: otherStem, tuning) : fitWithPart(other, stem: otherStem, tuning)
        return part ?? fitAsSlip(for: other, stem: otherStem, isKnown: isKnown, tuning)
    }

    /// The typed word is the start, the end or the middle of the other.
    private func fitAsPart(of other: SearchWord, stem otherStem: SearchWord, _ tuning: SearchTuning) -> Float? {
        let typed = word.bytes, found = other.bytes
        let share = Float(typed.count) / Float(found.count)
        if found.starts(with: typed) {
            if isUnfinished, typed.count >= 2 { return tuning.prefix * (0.75 + 0.25 * share) }
            if typed.count >= 4 { return tuning.ending * (0.7 + 0.3 * share) }
        }
        // The end of a compound says what it is: "ferie" is what "sommerferie" is.
        if stem.count >= 4, otherStem.bytes.ends(with: stem.bytes) || found.ends(with: typed) { return tuning.ending }
        return typed.count >= 4 && found.containsRun(typed) ? tuning.inside : nil
    }

    /// The other word is a part of the typed one: "flybillett" for a text that says "billett".
    private func fitWithPart(_ other: SearchWord, stem otherStem: SearchWord, _ tuning: SearchTuning) -> Float? {
        guard otherStem.count >= 4, word.count > other.count else { return nil }
        if stem.bytes.ends(with: otherStem.bytes) { return tuning.part }
        return word.bytes.starts(with: otherStem.bytes) ? tuning.part * 0.8 : nil
    }

    private func fitAsSlip(for other: SearchWord, stem otherStem: SearchWord, isKnown: Bool, _ tuning: SearchTuning)
        -> Float {
        let typed = word.bytes, found = other.bytes
        let allowed = typed.count >= 7 ? 2 : typed.count >= 4 ? 1 : 0
        guard allowed > 0, abs(typed.count - found.count) <= allowed, found.count >= 3 else { return 0 }
        var distance = typed.distance(to: found, atMost: allowed)
        // The ending may differ on top of the mistake.
        if distance == nil, abs(stem.count - otherStem.count) <= allowed, stem.count >= 4 {
            distance = stem.bytes.distance(to: otherStem.bytes, atMost: allowed).map { $0 + 1 }
        }
        guard let distance else { return 0 }
        let slip = Float(distance) / Float(typed.count)
        let start: Float = typed.first == found.first ? 1 : 0.8
        return (isKnown ? tuning.typoOfKnownWord : tuning.typo) * (1 - slip) * start
    }
}
