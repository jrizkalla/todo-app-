//
//  AISummary.swift
//  TODO
//
//  Created by John Rizkalla on 8/9/26.
//

import Foundation
import SwiftData

struct AISummary: Codable {
    var quickSummary: String?
    var detailedSummary: [String] = []

    /// `quickSummary` as the Today screen shows it: plain text, and only if
    /// it is near the length it was asked for. `nil` otherwise, and the screen
    /// greets the user and says where the day stands itself.
    ///
    /// Rejected rather than cut down: a cut headline reads as cut, ending
    /// mid-thought or losing the half that said where the day stands.
    /// Markdown is dropped because the headline is drawn as one styled line,
    /// where bold would only add noise.
    ///
    /// - Parameter words: the length the prompt asked for. Anything within
    ///   `headlineWordTolerance` of it is used.
    func headline(words: Int) -> String? {
        guard let quickSummary else { return nil }
        return Self.headline(quickSummary, words: words)
    }

    static func headline(_ text: String, words: Int) -> String? {
        let plain = (try? AttributedString(markdown: text)).map { String($0.characters) } ?? text
        let tokens = plain
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”").union(.whitespacesAndNewlines))
            .split(whereSeparator: \.isWhitespace)
        guard headlineWordRange(for: words).contains(wordCount(tokens)) else { return nil }
        return tokens.joined(separator: " ")
    }

    /// How far a headline may miss the length it was asked for and still be
    /// used. Kept out of the prompt: a small model told it has slack takes it,
    /// and then some.
    static let headlineWordTolerance = 2

    /// The lengths a headline asked for `words` words may be.
    static func headlineWordRange(for words: Int) -> ClosedRange<Int> {
        max(words - headlineWordTolerance, 1)...max(words + headlineWordTolerance, 1)
    }

    /// Words in `text`, as the headline's length is judged.
    static func wordCount(_ text: String) -> Int {
        wordCount(text.split(whereSeparator: \.isWhitespace))
    }

    /// A dash or other punctuation standing on its own is not a word.
    private static func wordCount(_ tokens: [Substring]) -> Int {
        tokens.filter { $0.contains { $0.isLetter || $0.isNumber } }.count
    }
}


/// The last generated summary, cached so reopening Today does not re-run the
/// model against an unchanged day.
///
/// Every attribute carries a default: CloudKit mirroring requires attributes to
/// be optional or defaulted, and this is in the same store as everything else.
/// `ModelTests.schemaIsCloudKitCompatible` is what enforces that.
@Model
final class SavedAISummary {
    var uuid: UUID = UUID()
    var generatedOn: Date = Date()

    var summary: AISummary = AISummary()

    /// What the prompt looked like when `summary` was generated.
    ///
    /// Defaulted to an empty fingerprint so a summary saved before this existed
    /// simply fails to match and is regenerated once, rather than needing a
    /// migration.
    var fingerprint: SummaryFingerprint = SummaryFingerprint()

    init(summary: AISummary, fingerprint: SummaryFingerprint = SummaryFingerprint()) {
        uuid = UUID()
        generatedOn = Date()
        self.summary = summary
        self.fingerprint = fingerprint
    }
}
