//
//  SummaryHeadlineTests.swift
//  TODOTests
//

import Testing
@testable import TODO

/// The Today headline's length check: asked for a number of words, used only
/// if it lands within two of it.
struct SummaryHeadlineTests {
    @Test func headlineOfTheAskedLengthIsUsed() {
        let text = "Good morning John, three meetings and rain ahead."
        #expect(AISummary.headline(text, words: 8) == text)
    }

    @Test func twoWordsEitherSideIsUsed() {
        #expect(AISummary.headline("one two three four five six", words: 8) != nil)
        #expect(AISummary.headline("one two three four five six seven eight nine ten", words: 8) != nil)
    }

    @Test func threeWordsOverIsRejected() {
        let text = "Good afternoon John, work still ahead — passport and bill matter now"
        #expect(AISummary.wordCount(text) == 11)
        #expect(AISummary.headline(text, words: 8) == nil)
    }

    @Test func threeWordsUnderIsRejected() {
        #expect(AISummary.headline("Afternoon, nothing left today.", words: 8) == nil)
    }

    @Test func aShortTargetStillAllowsOneWord() {
        #expect(AISummary.headlineWordRange(for: 2) == 1...4)
        #expect(AISummary.headline("Done.", words: 2) == "Done.")
    }

    @Test func markdownAndQuotesAreDropped() {
        #expect(AISummary.headline("\"Good morning, **rain** ahead\"", words: 4)
                == "Good morning, rain ahead")
    }

    @Test func lonePunctuationIsNotCountedAsAWord() {
        let text = "Good evening John — tomorrow starts early, rest up"
        #expect(AISummary.wordCount(text) == 8)
        #expect(AISummary.headline(text, words: 6) == text)
    }

    @Test func emptyIsNil() {
        #expect(AISummary.headline("  ", words: 8) == nil)
        #expect(AISummary(quickSummary: nil).headline(words: 8) == nil)
    }

    @Test func summarySchemaBuildsWithAndWithoutMemory() throws {
        _ = try AISummaryService.summarySchema(remembering: true)
        _ = try AISummaryService.summarySchema(remembering: false)
    }

    @Test func everyAllowedLengthBuildsASchema() throws {
        for words in 3...20 {
            _ = try AISummaryService.headlineSchema(headlineWords: words)
        }
    }

    /// The summary's facts go in its schema, not in tags or JSON text.
    @Test func memoryIsAskedForAsAList() {
        let instructions = AISummaryService.getInstructions(for: .midday, remembering: true)
        #expect(!instructions.contains("<memory>"))
        #expect(!instructions.contains("JSON"))
        #expect(instructions.contains("memory list"))
    }

    @Test func headlineIsAskedForAtTheExactLengthAndNoSlack() {
        let texts = [
            AISummaryService.headlineInstructions(words: 5),
            AISummaryService.headlinePrompt(name: "Sam", now: .now, bullets: ["One thing."], words: 5),
        ]
        for text in texts {
            #expect(text.contains("exactly 5 words"))
            // The tolerance stays out of the prompt.
            for slack in ["3 words", "7 words", "at most"] {
                #expect(!text.contains(slack))
            }
        }
    }

    @Test func headlinePromptCarriesTheBulletsAndTheName() {
        let prompt = AISummaryService.headlinePrompt(
            name: "Sam", now: .now, bullets: ["Two left.", "Rain at five."], words: 8
        )
        #expect(prompt.contains("Sam"))
        #expect(prompt.contains("- Two left.\n- Rain at five."))
        let anonymous = AISummaryService.headlinePrompt(name: nil, now: .now, bullets: [], words: 8)
        #expect(anonymous.contains("do not know the user's name"))
    }

    /// The summary itself no longer writes the headline.
    @Test func summaryInstructionsLeaveTheHeadlineOut() {
        for phase in SummaryPhase.allCases {
            #expect(!AISummaryService.getInstructions(for: phase).contains("quickSummary"))
        }
    }
}
