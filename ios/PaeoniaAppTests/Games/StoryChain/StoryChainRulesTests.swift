import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaGameRules

/// The Story Chain rules the phone and the server both check. The server tests
/// the same rules in `backend/convex/lib/storyChain.test.ts`, with the same
/// examples where they overlap.
struct StoryChainRulesTests {
    private typealias Rules = StoryChainRules

    // MARK: Text

    @Test func collapsesEveryRunOfWhitespaceAndLineBreaksToOneSpace() {
        #expect(GameText.collapseWhitespace("  The   night\n\nbus\t left \r\n early.  ") == "The night bus left early.")
        #expect(GameText.collapseWhitespace("a\u{00A0}\u{2003}\u{3000}b") == "a b")
        #expect(GameText.collapseWhitespace(" \n\t ").isEmpty)
        #expect(GameText.collapseWhitespace("").isEmpty)
    }

    @Test func whitespaceIsTheSetTheServerUses() {
        // JavaScript's `\s` has U+FEFF and not U+0085.
        #expect(GameText.collapseWhitespace("\u{FEFF}hi\u{FEFF}") == "hi")
        #expect(GameText.collapseWhitespace("a\u{0085}b") == "a\u{0085}b")
        #expect(GameText.collapseWhitespace("a\u{200D}b") == "a\u{200D}b")
    }

    @Test func aLineHasTwoToTwoHundredFortyCodePoints() {
        #expect(!StoryChainLineCheck(draft: "").canSend)
        #expect(!StoryChainLineCheck(draft: "a").canSend)
        #expect(!StoryChainLineCheck(draft: "  a  ").canSend)
        #expect(StoryChainLineCheck(draft: "ab").canSend)
        #expect(StoryChainLineCheck(draft: "a b").canSend)
        #expect(!StoryChainLineCheck(draft: " \n ").canSend)
    }

    @Test func aLineOfEmojiIsCountedByCodePointAtTheLimit() {
        let atLimit = String(repeating: "\u{1F600}", count: 240)

        #expect(GameText.length(atLimit) == 240)
        #expect(StoryChainLineCheck(draft: atLimit).canSend)
        #expect(GameText.length(atLimit + "\u{1F600}") == 241)
        #expect(!StoryChainLineCheck(draft: atLimit + "\u{1F600}").canSend)
    }

    @Test func aJoinedEmojiCountsAsAllItsCodePoints() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let atLimit = String(repeating: "a", count: 235) + family

        #expect(GameText.length(family) == 5)
        #expect(StoryChainLineCheck(draft: atLimit).canSend)
        #expect(!StoryChainLineCheck(draft: atLimit + "a").canSend)
    }

    @Test func theLengthIsCountedAfterNormalizing() {
        let padded = "  " + String(repeating: "a", count: 240) + "\n\n"

        #expect(GameText.length(padded) == 240)
        #expect(StoryChainLineCheck(draft: padded).canSend)
        #expect(GameText.length("a\n\n\n\nb") == 3)
    }

    @Test func aTitleHasOneToFortyCodePoints() {
        #expect(GameText.title("  The night bus \n") == "The night bus")
        #expect(GameText.title("A\n\nB") == "A B")
        #expect(GameText.title("") == nil)
        #expect(GameText.title(" \n ") == nil)
        #expect(GameText.title(String(repeating: "a", count: 40)) != nil)
        #expect(GameText.title(String(repeating: "a", count: 41)) == nil)
        #expect(GameText.title(String(repeating: "\u{1F600}", count: 40)) != nil)
        #expect(GameText.title(String(repeating: "\u{1F600}", count: 41)) == nil)
    }

    @Test func overflowStartsAtTheFirstCharacterPastTheNormalizedLimit() {
        let atLimit = String(repeating: "🌙", count: 240)
        #expect(Rules.overflowStart(in: atLimit) == nil)
        let draft = atLimit + "extra"
        #expect(Rules.overflowStart(in: draft).map { String(draft[$0...]) } == "extra")
    }

    @Test func overflowIgnoresPaddingAndCountsInnerWhitespaceOnlyOnce() {
        let atLimit = " \t" + String(repeating: "a", count: 238) + " \n\t" + "b"
        #expect(GameText.length(atLimit) == 240)
        #expect(Rules.overflowStart(in: atLimit + " \n") == nil)
        let draft = atLimit + " \nextra"
        #expect(Rules.overflowStart(in: draft).map { String(draft[$0...]) } == " \nextra")
    }

    @Test func overflowKeepsEmojiAndCombiningAccentsWhole() {
        for ending in ["👨‍👩‍👧", "e\u{301}"] {
            let draft = String(repeating: "a", count: 239) + ending
            #expect(Rules.overflowStart(in: draft).map { String(draft[$0...]) } == ending)
        }
    }

    // MARK: Dare word

    @Test func aLineUsesTheDareWhenItContainsTheWordInAnyCase() {
        #expect(Rules.lineUses("Hunden løp", dare: "hund"))
        #expect(Rules.lineUses("Alle elsket gårdshunden.", dare: "hund"))
        #expect(Rules.lineUses("HAN SPISTE SMØRBRØD", dare: "smørbrød"))
        #expect(Rules.lineUses("Hun spiste smørbrød.", dare: "SMØRBRØD"))
        #expect(Rules.lineUses("The LIGHTHOUSE blinked.", dare: "lighthouse"))
        #expect(Rules.lineUses("They climbed the lighthouses.", dare: "Lighthouse"))
        #expect(Rules.lineUses("Ære være brunosten.", dare: "ÆRE"))
        #expect(Rules.lineUses("Smørbrødene var borte.", dare: "smørbrød"))
        #expect(!Rules.lineUses("Hun løp hjem.", dare: "hund"))
        #expect(!Rules.lineUses("Katten løp over tunet.", dare: "hund"))
        #expect(!Rules.lineUses("Hu nd", dare: "hund"))
        #expect(!Rules.lineUses("", dare: "hund"))
    }

    @Test func theDareCheckIgnoresHowAnAccentIsStored() {
        let composed = "caf\u{E9}"
        let decomposed = "cafe\u{301}"

        #expect(Rules.lineUses("We met at the \(decomposed).", dare: composed))
        #expect(Rules.lineUses("We met at the \(composed).", dare: decomposed))
        #expect(Rules.lineUses("WE MET AT THE CAFE\u{301}.", dare: composed))
        #expect(!Rules.lineUses("We met at the cafe.", dare: composed))
    }

    @Test func aDareWordIsOneWordOfLettersInNFCAndLowercase() {
        #expect(Rules.normalizedDareWord("lighthouse") == "lighthouse")
        #expect(Rules.normalizedDareWord("  Caf\u{E9} ") == "caf\u{E9}")
        #expect(Rules.normalizedDareWord("SMØRBRØD") == "smørbrød")
        #expect(Rules.normalizedDareWord("Åse") == "åse")
        #expect(Rules.normalizedDareWord("ÆØÅ") == "æøå")
        #expect(Rules.normalizedDareWord("cafe\u{301}") == "caf\u{E9}")
        #expect(Rules.normalizedDareWord("\u{65E5}\u{672C}") == "\u{65E5}\u{672C}")
    }

    @Test func aDareWordWithAnythingButLettersIsRejected() {
        #expect(Rules.normalizedDareWord("light house") == nil)
        #expect(Rules.normalizedDareWord("two\nwords") == nil)
        #expect(Rules.normalizedDareWord("abc123") == nil)
        #expect(Rules.normalizedDareWord("42") == nil)
        #expect(Rules.normalizedDareWord("x-ray") == nil)
        #expect(Rules.normalizedDareWord("don't") == nil)
        #expect(Rules.normalizedDareWord("hund!") == nil)
        #expect(Rules.normalizedDareWord("\u{1F600}\u{1F600}") == nil)
        // A mark with no letter of its own to join is not a letter.
        #expect(Rules.normalizedDareWord("ab\u{301}") == nil)
    }

    @Test func aDareWordHasTwoToTwentyLetters() {
        #expect(Rules.normalizedDareWord("") == nil)
        #expect(Rules.normalizedDareWord("   ") == nil)
        #expect(Rules.normalizedDareWord("a") == nil)
        #expect(Rules.normalizedDareWord("ab") == "ab")
        #expect(Rules.normalizedDareWord(String(repeating: "a", count: 20)) != nil)
        #expect(Rules.normalizedDareWord(String(repeating: "a", count: 21)) == nil)
        #expect(Rules.normalizedDareWord(String(repeating: "\u{E9}", count: 20)) != nil)
        #expect(Rules.normalizedDareWord(String(repeating: "\u{E9}", count: 21)) == nil)
    }

    // MARK: Ending

    @Test func theWriterCanEndFromLineEightAndMustEndAtLineTwenty() {
        #expect(!Rules.canEnd(lineNumber: 1))
        #expect(!Rules.canEnd(lineNumber: 7))
        #expect(Rules.canEnd(lineNumber: 8))
        #expect(Rules.canEnd(lineNumber: 19))
        #expect(Rules.canEnd(lineNumber: 20))
        #expect(!Rules.mustEnd(lineNumber: 1))
        #expect(!Rules.mustEnd(lineNumber: 19))
        #expect(Rules.mustEnd(lineNumber: 20))
    }

    // MARK: Composer

    @Test func aDraftWithoutADareCanBeSentWhenItsLengthIsRight() {
        let draft = StoryChainLineCheck(draft: "  The   night bus  ")

        #expect(draft.text == "The night bus")
        #expect(draft.length == 13)
        #expect(draft.usesDare == nil)
        #expect(!draft.isTooShort)
        #expect(!draft.isTooLong)
        #expect(draft.canSend)
        #expect(!StoryChainLineCheck(draft: "").canSend)
        #expect(StoryChainLineCheck(draft: "a").isTooShort)
        #expect(!StoryChainLineCheck(draft: " a \n").canSend)
    }

    @Test func aDraftWaitsForTheDareWord() {
        let missing = StoryChainLineCheck(draft: "The bus left early.", dare: "lighthouse")
        let used = StoryChainLineCheck(draft: "The Lighthouse was dark.", dare: "LIGHTHOUSE")
        let tooShort = StoryChainLineCheck(draft: "x", dare: "x")

        #expect(missing.usesDare == false)
        #expect(!missing.canSend)
        #expect(used.usesDare == true)
        #expect(used.canSend)
        #expect(tooShort.usesDare == true)
        #expect(!tooShort.canSend)
    }

    @Test func sendingStopsAfterTwoHundredForty() {
        func check(_ count: Int) -> StoryChainLineCheck {
            StoryChainLineCheck(draft: String(repeating: "a", count: count))
        }

        #expect(check(240).canSend)
        #expect(!check(240).isTooLong)
        #expect(check(241).isTooLong)
        #expect(!check(241).canSend)
    }
}
