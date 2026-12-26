/// What is left of a word without its ending, in Norwegian and English alike, because a search does
/// not say which language it is in: "leiligheten" and "leiligheter" share "leilighet", "adopting"
/// and "adopted" share "adopt". It is rough on purpose. Words that share a stem count as nearly the
/// same word, never as the same one.
package enum SearchStem {
    /// Longest first within what each language allows.
    private static let endings: [[UInt8]] = [
        "hetene", "ingene", "ingens", "elsene", "heten", "heter", "ingen", "inger", "elsen", "elser", "ende",
        "este", "ene", "ane", "ens", "ers", "ets", "ing", "ies", "est", "ere", "else", "ied", "het", "en", "et",
        "er", "es", "ed", "te", "de", "ne", "ly", "a", "e", "s", "y",
    ].map { Array($0.utf8) }
    private static let vowels = Set("aeiouy".utf8)
    private static let shortestStem = 3

    package static func stem(_ word: SearchWord) -> SearchWord {
        var bytes = word.bytes
        guard bytes.count > shortestStem, bytes.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }) else { return word }
        for ending in endings where bytes.count - ending.count >= shortestStem && bytes.ends(with: ending) {
            let stem = bytes.dropLast(ending.count)
            guard stem.contains(where: vowels.contains) else { continue }
            bytes = Array(stem)
            break
        }
        // "kjørt" next to "kjørte", which lost its "te" above.
        if bytes.count > shortestStem + 1, bytes.last == UInt8(ascii: "t"),
           "rlgv".utf8.contains(bytes[bytes.count - 2]) {
            bytes.removeLast()
        }
        // "running" leaves "runn".
        if bytes.count > shortestStem, let last = bytes.last, bytes[bytes.count - 2] == last, !vowels.contains(last) {
            bytes.removeLast()
        }
        // "Krangel" and "sykkel" next to "krangler" and "sykler".
        if bytes.count > shortestStem + 1, bytes.ends(with: Array("el".utf8)),
           !vowels.contains(bytes[bytes.count - 3]) {
            bytes.remove(at: bytes.count - 2)
            if bytes[bytes.count - 2] == bytes[bytes.count - 3] { bytes.remove(at: bytes.count - 2) }
        }
        return SearchWord(bytes: bytes)
    }
}
