//
//  PlanUsageRowNote.swift
//  SipAI
//
//  What a CLI says of a usage row between its share and its reset:
//  claude's "day 5 of 7" on a weekly limit. The words are the CLI's own and
//  stay so; the one shape known here is drawn in the app's language.
//

import Foundation

enum PlanUsageRowNote {
    /// "day 5 of 7" → (5, 7). nil for any other words.
    nonisolated static func dayOfSpan(_ note: String) -> (day: Int, of: Int)? {
        let words = note.split(separator: " ")
        guard words.count == 4, words[0].lowercased() == "day", words[2].lowercased() == "of",
              let day = Int(words[1]), let of = Int(words[3]), day > 0, of > 0
        else { return nil }
        return (day, of)
    }

    /// The line under a row's bar.
    static func text(_ note: String) -> String {
        guard let span = dayOfSpan(note) else { return note }
        return String(
            localized: "Day \(span.day) of \(span.of)",
            comment: "Plan-usage row: how far into its week a limit is (the day, the week's days)")
    }
}
