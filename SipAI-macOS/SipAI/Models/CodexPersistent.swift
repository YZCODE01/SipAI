// CodexPersistent.swift
// Codex's Persistent mode: a reasoning effort, `persistent`, that a model
// offers in Codex's catalog ("Keep working on long-running tasks"). Codex
// then gives the turn a time budget and the model a clock it may sleep on
// (`clock.sleep`) until a time it picks — or until the next message wakes
// it. What SipAI adds is Codex's terminal's own: `/persistent` to turn it on
// and off, and the chip saying so ("∞"). A sleep is a tool row of its own,
// live and on reopen (the item `sleep`, `CodexRecordedTools`,
// `AgentRendering`). A Chat only message is one question answered on
// `codex exec`, so Chat only neither offers Persistent nor names it
// (`ChatOnlyMode.select`, `chatOnlyLevels`, the chips as they are seeded).
// Naming none is not running none on a thread that already ran a
// Persistent turn: a resumed `codex exec` repeats the thread's last effort
// unless the command names another.
//
// Foundation only, so a harness compiles the rules on their own. The files
// the harnesses share spell the effort and the row as literals instead of
// reading them here.

import Foundation

enum CodexPersistent {
    /// The effort, as Codex's catalog and its requests spell it.
    static let effort = "persistent"
    /// Codex's terminal's command for it, typed alone.
    static let command = "/persistent"
    static func isCommand(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == command
    }

    /// `text` typed alone as `/persistent` in a Codex session outside Chat
    /// only, on a model offering it: the chips it leaves — on, from
    /// whatever the effort chip says; off, back to the effort it was turned
    /// on over where the model still offers it, else Default. nil for any
    /// other text — it is then sent as typed.
    static func typed(_ text: String, options: AgentLaunchOptions, levels: [String]) -> AgentLaunchOptions? {
        guard isCommand(text), !options.chatOnly, levels.contains(effort) else { return nil }
        var left = options
        if options.effort == effort {
            left.effort = options.effortBeforePersistent.flatMap { levels.contains($0) ? $0 : nil }
        } else {
            left.effort = effort
            left.effortBeforePersistent = options.effort ?? ""
        }
        return left
    }

    /// The levels a Chat only message offers: never Persistent.
    static func chatOnlyLevels(_ levels: [String]) -> [String] {
        levels.filter { $0 != effort }
    }

    /// The chip's name for a level: Persistent carries Codex's own mark.
    static func chipName(_ level: String, named: String) -> String {
        level == effort ? "∞ " + named : named
    }
}

extension AgentLaunchOptions {
    /// These chips as a new session starts from them. A Persistent that
    /// `/persistent` turned on stays with its session, as in Codex's
    /// terminal, so the effort is the one it was turned on over.
    var forNewSession: AgentLaunchOptions {
        guard let before = effortBeforePersistent else { return self }
        var start = self
        start.effort = before.isEmpty ? nil : before
        return start
    }
}
