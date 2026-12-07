import XCTest
@testable import Habla

/// Characterization tests for the deterministic surroundings adaptation. They pin what
/// `InsertionContext.adapt` does TODAY on the cases its rules describe, so a structural
/// refactor can prove it changed nothing. Expectations were confirmed against the live
/// implementation on 2026-12-07, before the simplification pass.
final class InsertionAdaptTests: XCTestCase {

    private func adapt(_ t: String, _ b: String, _ a: String = "") -> String {
        InsertionContext.adapt(t, before: b, after: a)
    }

    // MARK: Sentence starts keep the capital and the period

    func testEmptyField() {
        XCTAssertEqual(adapt("Hello there.", ""), "Hello there.")
    }

    func testAfterSentenceEnd() {
        XCTAssertEqual(adapt("Next one.", "First done. "), "Next one.")
        XCTAssertEqual(adapt("Next one.", "First done! "), "Next one.")
    }

    func testAfterNewline() {
        XCTAssertEqual(adapt("New line.", "some text\n"), "New line.")
    }

    // MARK: Mid-sentence lowercases, with the sparing rules

    func testMidSentenceLowercasesAndSpaces() {
        XCTAssertEqual(adapt("World peace.", "hello "), "world peace.")
        XCTAssertEqual(adapt("World peace.", "hello"), " world peace.")
    }

    func testMidSentenceSparesIAndAcronyms() {
        XCTAssertEqual(adapt("I think so.", "and "), "I think so.")
        XCTAssertEqual(adapt("I'll go.", "and "), "I'll go.")
        XCTAssertEqual(adapt("NASA rules.", "and "), "NASA rules.")
    }

    // MARK: Continuations after the caret

    func testPeriodDroppedWhenSentenceContinues() {
        XCTAssertEqual(adapt("Big.", "a ", " dog runs"), "big")
        XCTAssertEqual(adapt("Big.", "a ", ", they said"), "big")
    }

    func testPeriodDroppedBeforeExistingTerminator() {
        XCTAssertEqual(adapt("Done.", "it is ", "."), "done")
        XCTAssertEqual(adapt("Done.", "it is ", "?"), "done")
    }

    func testSpaceAddedBeforeContinuingWord() {
        XCTAssertEqual(adapt("big", "a ", "dog"), "big ")
    }

    // MARK: Dictating just before the mark that closes the previous sentence

    func testLongDictationClosesPreviousSentence() {
        XCTAssertEqual(adapt("The tools all broke down.", "the main condition", "."),
                       ". The tools all broke down")
        // "And" is a clause opener, so the same shape extends instead of closing.
        XCTAssertEqual(adapt("And the tools all broke.", "the main condition", "."),
                       ", and the tools all broke")
    }

    func testClauseOpenerExtendsWithComma() {
        XCTAssertEqual(adapt("Which includes the new filters.", "a beautiful app", "."),
                       ", which includes the new filters")
    }

    func testBecauseExtendsWithoutComma() {
        XCTAssertEqual(adapt("Because the cache is warm now.", "it starts fast", "."),
                       " because the cache is warm now")
    }

    func testShortPhraseBeforeMarkStaysContinuation() {
        XCTAssertEqual(adapt("For now.", "wait here", "."), " for now")
    }

    func testQuestionBeforeMarkIsOwnSentence() {
        XCTAssertEqual(adapt("Which one do you mean?", "pick any", "."),
                       ". Which one do you mean?")
    }

    // MARK: Spacing edges

    func testNoSpaceAfterOpeningBracketOrQuote() {
        XCTAssertEqual(adapt("Note this.", " ("), "note this.")
    }

    func testTrailingSpaceSettingSurvives() {
        XCTAssertEqual(adapt("Hello there. ", ""), "Hello there. ")
        // ...but never before a hugging mark.
        XCTAssertEqual(adapt("quick edit ", "the ", "."), "quick edit")
    }
}
