// SkillModel+Antigravity.swift
// How the Antigravity CLI reads a SKILL.md header — its own way, measured
// on its own listing of the skills it loads (`Verification/Skills` hands it
// every shape the harness writes). The rules every agent shares are
// SkillModel.swift's; this is what agy reads differently, applied before
// those rules look, so the checks find in a header what agy finds there.
//
// Foundation only, so the headless harness compiles it with SkillModel.swift.

import Foundation

extension SkillFormat {
    /// What in `text` keeps `agent` from loading the skill — every fault
    /// some agent skips a skill over, found in the header as `agent` reads
    /// it (`skips` then says which of them `agent` skips). Every agent but
    /// the Antigravity CLI reads the header as written (`problems(in:)`);
    /// agy mends it first (`antigravityReading`) and refuses a merge key
    /// given twice in one mapping (`mergeKeyRepeated`), which the others'
    /// readers merge.
    static func problems(in text: String, readBy agent: String) -> [SkillFormatProblem] {
        guard agent == SkillAgent.antigravity else { return problems(in: text) }
        let read = antigravityReading(text)
        var out = problems(in: read)
        if mergeKeyRepeated(in: read), !out.contains(.repeatedKey("<<")) { out.append(.repeatedKey("<<")) }
        return out
    }

    /// The header as the Antigravity CLI parses it — measured on its own
    /// listing. Of a top-level `name:` or `description:`, agy reads:
    ///
    /// * a value YAML would TYPE (`2024`, `true`, a date) as the words
    ///   written;
    /// * a value under a tag (`!word`, `!!int`, `!<…>`) as the value the
    ///   tag stands on — text, unless the tag stands on a list or a map;
    /// * a one-line description YAML refuses over a colon, whole, as
    ///   written (`antigravityMendsColon`).
    ///
    /// Each such line is rewritten as agy reads it, at its own indent;
    /// every other line stays as it was.
    static func antigravityReading(_ text: String) -> String {
        let mark = text.hasPrefix("\u{FEFF}")
        let bare = mark ? String(text.dropFirst()) : text
        var lines = bare.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let close = headerEnd(lines) else { return text }
        let straight = headerLines(lines, close: close)
        var changed = false
        for entry in entries(straight, close: close) where entry.key == "name" || entry.key == "description" {
            let tagged = entry.rest.hasPrefix("!")
            let rest = tagged ? afterTag(entry.rest) : entry.rest
            // One line: a value carried onto the lines below is no value agy
            // mends, and a blank line or a comment below it carries nothing.
            let oneLine = straight[(entry.at + 1)..<entry.end].allSatisfy(isBlankOrComment)
            let value: String
            if oneLine, entry.key == "description", antigravityMendsColon(in: rest) {
                value = SkillFileEdit.yamlScalar(rest)
            } else if oneLine, !rest.isEmpty, readsAsNonText(withoutComment(rest)) {
                value = SkillFileEdit.yamlScalar(withoutComment(rest))
            } else if tagged {
                value = rest
            } else {
                continue
            }
            let indent = lines[entry.at].prefix { $0 == " " || $0 == "\t" }
            lines[entry.at] = indent + entry.key + ":" + (value.isEmpty ? "" : " " + value)
            changed = true
        }
        guard changed else { return text }
        return (mark ? "\u{FEFF}" : "") + lines.joined(separator: "\n")
    }

    /// A value with the tag it opens on taken off: a verbatim tag (`!<…>`)
    /// to its `>`, any other to the first space or tab. Nothing after it is
    /// a value agy reads as none.
    static func afterTag(_ rest: String) -> String {
        let tail: Substring
        if rest.hasPrefix("!<"), let end = rest.firstIndex(of: ">") {
            tail = rest[rest.index(after: end)...]
        } else {
            tail = rest.drop { $0 != " " && $0 != "\t" }
        }
        return tail.trimmingCharacters(in: .whitespaces)
    }

    /// Whether agy reads a one-line description that YAML refuses over a
    /// colon — one holding `: `, or ending in `:` — as the words written
    /// (measured: `Use when: asked`, `Use it when:`, `@Use when: asked`,
    /// `key: value: deeper` all load with the line whole, a comment on it
    /// included). One that opens on a quote, a `[` or `{`, a block's `|`
    /// or `>`, or a list's `- ` agy leaves to fail, and skips the skill.
    static func antigravityMendsColon(in rest: String) -> Bool {
        guard rest.contains(": ") || rest.hasSuffix(":") else { return false }
        if let first = rest.first, "\"'[{|>".contains(first) { return false }
        return !(rest == "-" || rest.hasPrefix("- "))
    }

    /// Whether one mapping of the header gives the merge key `<<` twice —
    /// at the top or in a nested block. The Antigravity CLI's YAML refuses
    /// it and skips the skill (measured, at both depths); the other
    /// agents' readers merge both, and `problems(in:)` lets it through.
    /// One `<<` taking a list of names (`<<: [*a, *b]`) is one key.
    static func mergeKeyRepeated(in text: String) -> Bool {
        let bare = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let written = bare.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let close = headerEnd(written) else { return false }
        let lines = headerLines(written, close: close)
        // The mappings open at the line being read, each by its indent, with
        // the merge keys given in it so far.
        var open: [(indent: Int, merges: Int)] = []
        for line in lines[1..<close] where !isBlankOrComment(line) {
            let indent = line.prefix { $0 == " " }.count
            open.removeAll { $0.indent > indent }
            guard let key = keyLine(String(line.dropFirst(indent)))?.key else { continue }
            if let last = open.indices.last, open[last].indent == indent {
                if key == "<<" { open[last].merges += 1 }
                if open[last].merges > 1 { return true }
            } else {
                open.append((indent, key == "<<" ? 1 : 0))
            }
        }
        return false
    }
}
