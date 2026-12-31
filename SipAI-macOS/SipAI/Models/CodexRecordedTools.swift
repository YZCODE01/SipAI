// CodexRecordedTools.swift
// What a Codex tool row is made of, on both of codex's feeds — the live
// items (`codex exec --json`, the app-server) and the session file's
// records — so a row reads the same while the turn runs and after a
// reopen.
//
// Codex's code mode runs a script (an `exec` call) that calls the real
// tools inside it. The live feed sends what the script ran as items of
// their own — a command, a file change, a search, an image viewed — and
// never the script. The session file keeps the script as the model's call,
// and what it ran as `item_completed` records in the shape of those items.
// A direct call (`exec_command`, `apply_patch`, `view_image`) is recorded
// the same way, its record carrying the call's own id. So a reopen draws
// the records, and draws a call only where codex recorded nothing for it:
// an older codex wrote no command records, and its scripts are all there
// is of what ran.

import Foundation

/// A Codex tool row's input, in ONE shape whichever feed the row came off.
enum CodexToolInput {
    /// The row names codex gives a file change: `codex exec`'s item type
    /// and its older spelling.
    static let fileChangeNames: Set<String> = ["file_change", "patch_apply"]

    /// A file change's files, from a live item's `changes`: `codex exec`
    /// lists `{path, kind}`, and the app-server's list comes through
    /// `CodexAppServer.execItem` in that shape with each file's `diff` and
    /// `move_path` beside. Sorted by path, as `fileChange(fromRecordChanges:)`
    /// is: the record keeps the files as a map, whose order does not
    /// survive reading it.
    static func fileChange(fromItemChanges raw: Any?) -> [String: Any] {
        let changes: [[String: Any]] = (raw as? [Any] ?? []).compactMap { entry in
            guard let change = entry as? [String: Any],
                  let path = change["path"] as? String, !path.isEmpty else { return nil }
            var out: [String: Any] = ["path": path, "kind": change["kind"] as? String ?? "update"]
            if let moved = change["move_path"] as? String, !moved.isEmpty { out["move_path"] = moved }
            if let diff = change["diff"] as? String { out["diff"] = diff }
            return out
        }
        return ["changes": changes.sorted { ($0["path"] as? String ?? "") < ($1["path"] as? String ?? "") }]
    }

    /// The same files from the session file's record, which maps each
    /// path to what happened to it: `{type: "add", content}`, `{type:
    /// "update", unified_diff, move_path}`, `{type: "delete", content}`.
    /// The live item's `diff` is the added file's content and the edited
    /// file's unified diff, which is what this hands on under that name.
    static func fileChange(fromRecordChanges raw: Any?) -> [String: Any] {
        let map = raw as? [String: Any] ?? [:]
        let changes: [[String: Any]] = map.keys.sorted().compactMap { path in
            guard !path.isEmpty, let change = map[path] as? [String: Any] else { return nil }
            var out: [String: Any] = ["path": path, "kind": change["type"] as? String ?? "update"]
            if let moved = change["move_path"] as? String, !moved.isEmpty { out["move_path"] = moved }
            if let diff = (change["unified_diff"] as? String) ?? (change["content"] as? String) {
                out["diff"] = diff
            }
            return out
        }
        return ["changes": changes]
    }

    /// A command as the session file's record keeps it — `[shell, flag,
    /// command]`, the command codex ran inside a login shell — as the
    /// command alone: what the live row shows once `CodexEventParser`
    /// takes the same wrapper off the live item's string.
    static func command(fromRecordCommand raw: Any?) -> String {
        if let text = raw as? String { return text }
        let parts = (raw as? [Any] ?? []).compactMap { $0 as? String }
        if parts.count == 3, shells.contains(parts[0]), parts[1] == "-lc" || parts[1] == "-c" {
            return parts[2]
        }
        return parts.joined(separator: " ")
    }

    private static let shells: Set<String> = ["/bin/zsh", "/bin/bash", "/bin/sh", "zsh", "bash", "sh"]

    /// The row an image codex viewed is drawn as (`view_image`, called
    /// directly or from a script): the app-server's `imageView` item, in
    /// exec's spelling — `codex exec` itself prints none — and the
    /// session file's `ImageView` record.
    static let imageViewName = "image_view"

    /// The viewed file as the live item names it — a plain path — from the
    /// record, which names it as a `file://` URL.
    static func imagePath(fromRecordPath raw: Any?) -> String {
        guard let text = raw as? String else { return "" }
        guard text.hasPrefix("file://") else { return text }
        if let url = URL(string: text), url.isFileURL { return url.path }
        let rest = String(text.dropFirst("file://".count))
        return rest.removingPercentEncoding ?? rest
    }
}

/// Codex's own reviewer. Where codex's settings name it (`approvals_reviewer
/// = "auto_review"`, its default on OpenAI's service in a folder it trusts),
/// a model answers what a turn asks for in the user's place and no card
/// comes. What it would not allow is said in codex's words, in ONE spelling
/// on both feeds: the live one sends a notice beside the item, and the
/// session file keeps only what the model was told.
enum CodexApprovalReview {
    private static let refused = "Automatic approval review denied"
    private static let timedOut =
        "Automatic approval review timed out while evaluating the requested approval."

    /// The line while the reviewer looks at `count` requests, as codex's
    /// terminal says it; nil while it looks at none.
    static func line(reviewing count: Int) -> String? {
        guard count > 1 else {
            return count < 1 ? nil : String(
                localized: "Reviewing approval request",
                comment: "Under a running Codex turn: Codex's own reviewer decides on one request; Codex's own words")
        }
        return String(localized: "Reviewing \(count) approval requests",
                      comment: "Under a running Codex turn: its own reviewer decides on several; placeholder is how many")
    }

    /// The row for a notice the live feed sends of a review. Nil for an
    /// approval, which codex's terminal does not say either. The risk and
    /// authorization a request was refused at are left out: the session file
    /// keeps the reason alone, and a reopened row says what the live one did.
    static func row(liveNotice message: String?) -> String? {
        let words = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !words.hasPrefix("Automatic approval review approved (") else { return nil }
        guard words.hasPrefix(refused + " ("), let levels = words.range(of: "): ") else { return words }
        return refused + ": " + words[levels.upperBound...]
    }

    /// The rows a call's output in the session file holds, one per request
    /// the reviewer would not allow.
    ///
    /// The model reads the reason as the whole output — a refused edit or
    /// MCP tool — or inside the error a command failed on, where Rust's debug
    /// spelling wraps it twice; a script's output holds either for each
    /// command it tried.
    static func rows(recordedOutput raw: Any?) -> [String] {
        let texts = (raw as? String).map { [$0] } ?? (raw as? [Any] ?? [])
            .compactMap { ($0 as? [String: Any])?["text"] as? String }
        return texts.flatMap { text -> [String] in
            let body = text.hasPrefix(scriptError) ? String(text.dropFirst(scriptError.count)) : text
            if let row = row(toldTheModel: body) { return [row] }
            return refusedCommands(in: text).compactMap { row(toldTheModel: $0) }
        }
    }

    /// Whether a command's output says codex did not run it: refused by the
    /// reviewer, the user or codex's own rules. The live item then ends
    /// `declined`, and codex records no command.
    static func saysDeclined(_ output: String) -> Bool {
        output.hasPrefix("exec_command failed: " + commandError)
    }

    private static let scriptError = "Script error:\n"
    private static let commandError = #"CreateProcess { message: "Rejected("#

    /// What the model is told, as the live feed's notice says it.
    private static func row(toldTheModel text: String) -> String? {
        /// The text up to codex's instructions to the model, which follow
        /// the reason on a line of their own.
        func reason(after lead: String) -> String? {
            guard text.hasPrefix(lead) else { return nil }
            let rest = text.dropFirst(lead.count)
            let instructions = ["The agent must not attempt", "The action was not executed", "The action did not run"]
                .compactMap { rest.range(of: "\n" + $0)?.lowerBound }.min()
            let end = instructions ?? rest.firstIndex(of: "\n") ?? rest.endIndex
            return rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let why = reason(after: "This action was rejected due to unacceptable risk.\nReason: ") {
            return refused + ": " + why
        }
        let failed = "Automatic approval review failed: "
        if let why = reason(after: failed) { return failed + why }
        return text.hasPrefix("The automatic permission approval review did not finish") ? timedOut : nil
    }

    /// The text inside each refused command's error, both spellings taken off.
    private static func refusedCommands(in text: String) -> [String] {
        var out: [String] = []
        var rest = text[...]
        while let error = rest.range(of: commandError) {
            // From the quote that opens the error's own message.
            guard let quote = rest[..<error.upperBound].lastIndex(of: "\""),
                  let message = quoted(rest[quote...]) else { break }
            if let inner = message.text.firstIndex(of: "\""), let told = quoted(message.text[inner...]) {
                out.append(told.text)
            }
            rest = message.rest
        }
        return out
    }

    /// A string in Rust's debug spelling, read from its opening quote, and
    /// what follows its closing one.
    private static func quoted(_ text: Substring) -> (text: String, rest: Substring)? {
        var out = "", escaped = false
        for index in text.indices.dropFirst() {
            let character = text[index]
            if escaped {
                out.append(["n": "\n", "t": "\t", "r": "\r"][character] ?? character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                return (out, text[text.index(after: index)...])
            } else {
                out.append(character)
            }
        }
        return nil
    }
}

/// The calls a reopen of a Codex session holds back until codex says what
/// they ran — one per `CodexSessionScanner.RolloutDecoder`, fed the calls,
/// their outputs, codex's records and the turn's end.
///
/// - A record of a command, a file change or an image viewed is a row (the
///   live item's), and a call the record speaks for — by its id for a
///   direct call; for a script, any such record, or a search's, that lands
///   while it is open — is not.
/// - A call codex recorded nothing for is drawn where it ran: once its
///   output has landed, at the next call or the agent's next words. One
///   whose output says it still runs (a background terminal, a script
///   that yielded) waits for its record, or for the turn's end.
/// - A command codex would not run has no record: its row is the live item's,
///   `declined`, off its output. What codex's reviewer said of a call it
///   refused follows the call's row (`CodexApprovalReview`).
/// - A script that calls no tool (`tools.…`) is never drawn: the live feed
///   sends nothing for one.
/// - Codex's own plumbing — `wait` on a script, `write_stdin` — is never a
///   row; the live feed sends no item for either.
/// - The model sleeping (`clock.sleep`) is one row, as the live feed's
///   sleep item is: codex's record of the sleep, written when it ends.
///   Where the turn or the reading of the file ends first — the user
///   stopped the sleep, which leaves no record, or it is still under way —
///   the row is the call's. A call that ends mid-turn with no record is one
///   codex refused, and no row.
struct CodexRecordedTools {
    private struct Held {
        let callId: String
        let row: AgentSessionHistoryItem
        /// The whole command of a direct `exec_command`; its row shows the
        /// start of it.
        var command: String?
        let isScript: Bool
        let drivesTools: Bool
        /// A `clock.sleep` call, drawn only by its record or by the end of
        /// the turn.
        var isSleep = false
        var finished = false
        var running = false
        /// Codex would not run the command (`CodexApprovalReview.saysDeclined`).
        var declined = false
        /// What codex's reviewer said of what the call asked for.
        var reviews: [String] = []
    }

    private var held: [Held] = []
    /// Direct calls drawn as their own row because their output landed with
    /// no record: a record that comes after all adds its output to that row.
    private var drawnCalls: Set<String> = []
    /// Set by a reader that starts past the file's start — the watcher of a
    /// turn run elsewhere, which starts where the reading of the file it
    /// joins ended — until the turn's end. A call made before it started was
    /// drawn by that reading, so a record of one is not a row of its own:
    /// drawn here as well, the session showed the command twice.
    var joinedMidTurn = false

    init() {}

    /// Item kinds codex records that are not a tool's work.
    private static let notToolItems: Set<String> = [
        "UserMessage", "AgentMessage", "Reasoning", "ContextCompaction",
        "EnteredReviewMode", "ExitedReviewMode", "Plan", "HookPrompt",
    ]

    /// Codex's own calls that are never a row. Its tools carry no
    /// namespace; an MCP server's tool of the same name carries the
    /// server's, and is drawn.
    static func isPlumbing(name: String, namespace: String?) -> Bool {
        namespace == nil && ["wait", "write_stdin", "sleep"].contains(name)
    }

    /// The model's sleep: `sleep` in codex's `clock` namespace, a direct
    /// call (a script has no sleep of its own).
    static func isSleep(name: String, namespace: String?) -> Bool {
        name == sleepName && namespace == "clock"
    }

    /// The row a sleep is drawn as on both feeds, and its input: how long
    /// the model asked for.
    static let sleepName = "sleep"
    static func sleepInput(durationMs: Any?) -> [String: Any] {
        ["duration_ms": (durationMs as? NSNumber)?.intValue ?? 0]
    }

    /// The calls whose work codex records as an item of its own: the
    /// code-mode script, and the direct command, patch and image calls.
    static func isRecorded(name: String, namespace: String?) -> Bool {
        namespace == nil && ["exec", "exec_command", "apply_patch", "view_image"].contains(name)
    }

    /// Hold a call until codex says what it ran.
    mutating func hold(callId: String, row: AgentSessionHistoryItem, command: String?,
                       isScript: Bool, input: String) {
        held.append(Held(callId: callId, row: row, command: command, isScript: isScript,
                         drivesTools: !isScript || input.contains("tools.")))
    }

    /// Hold a sleep's call (`arguments`: the call's own, a JSON text) until
    /// codex's record of the sleep, or the end of the turn.
    mutating func holdSleep(callId: String, arguments: Any?) {
        let asked = (arguments as? String)
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
        let row = AgentSessionHistoryItem(kind: .toolUse(
            id: callId, name: Self.sleepName, input: Self.sleepInput(durationMs: asked?["duration_ms"])))
        held.append(Held(callId: callId, row: row, isScript: false, drivesTools: true, isSleep: true))
    }

    /// A call's output has landed — a string, or the content items a
    /// script's output is kept as. A still-running one keeps waiting:
    /// codex's own words to the model for a command left in a background
    /// terminal, and for a script that yielded. Returns what codex's reviewer
    /// said of a call whose row is drawn already.
    mutating func output(callId: String, raw: Any?) -> [AgentSessionHistoryItem] {
        let reviews = CodexApprovalReview.rows(recordedOutput: raw)
        guard let index = held.firstIndex(where: { $0.callId == callId }) else { return Self.notices(reviews) }
        let text = (raw as? String) ?? (raw as? [Any] ?? [])
            .compactMap { ($0 as? [String: Any])?["text"] as? String }
            .joined(separator: "\n")
        held[index].finished = true
        held[index].running = text.contains("Script running with cell ID")
            || text.contains("Process running with session ID")
        held[index].declined = CodexApprovalReview.saysDeclined(text)
        held[index].reviews = reviews
        return []
    }

    /// Codex's reviewer's words, as the live turn draws them: a notice of the
    /// turn's own, which neither opens an answer nor stands for the user's.
    private static func notices(_ words: [String]) -> [AgentSessionHistoryItem] {
        words.map {
            var row = AgentSessionHistoryItem(kind: .userText($0), isSystemNotice: true)
            row.sentIntoTurn = true
            row.belongsToAnswer = true
            return row
        }
    }

    /// The next call, or the agent's words: what finished with nothing
    /// recorded for it is drawn where it ran.
    mutating func boundary() -> [AgentSessionHistoryItem] {
        var out: [AgentSessionHistoryItem] = []
        var kept: [Held] = []
        for call in held {
            if call.finished, !call.running {
                // A sleep that ended with no record is one codex refused.
                if !call.isSleep { out += draw(call) }
            } else {
                kept.append(call)
            }
        }
        held = kept
        return out
    }

    /// The turn has ended (or a reading of the file has): everything still
    /// held is drawn, so nothing that ran is lost. What follows is read from
    /// its start.
    mutating func turnEnded() -> [AgentSessionHistoryItem] {
        let out = held.flatMap { draw($0) }
        held = []
        joinedMidTurn = false
        return out
    }

    /// One of codex's `item_completed` records: the rows it draws, or nil
    /// for a record that is not a command or a file change (its reader
    /// reads it as before — a search's is a row of the reader's own, which
    /// takes the place of the script it ran in).
    mutating func record(_ item: [String: Any]) -> [AgentSessionHistoryItem]? {
        guard let type = item["type"] as? String, !Self.notToolItems.contains(type) else { return nil }
        let id = item["id"] as? String ?? ""
        let name: String
        let input: [String: Any]
        let output: String
        let failed: Bool
        // A sleep's record speaks for its own call alone: a script cannot
        // sleep, so one still open beside it keeps waiting for its own.
        var speaksForScripts = true
        switch type {
        case "CommandExecution":
            // The user's own `!` command: drawn from the message codex keeps
            // of it, never as the agent's.
            if (item["source"] as? String) == "user_shell" { return [] }
            name = "command_execution"
            input = ["command": CodexToolInput.command(fromRecordCommand: item["command"])]
            output = item["aggregated_output"] as? String ?? ""
            let exit = (item["exit_code"] as? NSNumber)?.intValue ?? 0
            failed = (item["status"] as? String) == "failed" || exit != 0
        case "FileChange":
            name = "file_change"
            input = CodexToolInput.fileChange(fromRecordChanges: item["changes"])
            failed = (item["status"] as? String) == "failed"
            output = failed ? (item["stderr"] as? String ?? "") : ""
        case "ImageView":
            name = CodexToolInput.imageViewName
            input = ["path": CodexToolInput.imagePath(fromRecordPath: item["path"])]
            output = ""
            failed = false
        case "Extension" where (item["kind"] as? String) == "clock.sleep":
            // The model sleeping in Persistent mode: the row the live feed
            // draws for it.
            name = Self.sleepName
            // The record spells the field as the app-server's item does.
            input = Self.sleepInput(durationMs: item["durationMs"] ?? item["duration_ms"])
            output = ""
            failed = false
            speaksForScripts = false
        default:
            // A search's record is drawn by the reader, in place of the
            // script that ran it. A record of anything else no row is drawn
            // from (an image viewed, an MCP tool, a subagent) leaves the
            // script alone: dropped there, a script that did only that
            // would vanish from the reopened session.
            if CodexSessionScanner.isWebSearchItem(item) { held.removeAll { $0.isScript } }
            return nil
        }
        func spokenFor(_ call: Held) -> Bool { call.callId == id || (speaksForScripts && call.isScript) }
        let seen = drawnCalls.contains(id) || held.contains(where: spokenFor)
        held.removeAll(where: spokenFor)
        if !seen, joinedMidTurn { return [] }
        let rowId = id.isEmpty ? UUID().uuidString : id
        let result = AgentSessionHistoryItem(
            kind: .toolResult(toolUseId: rowId, content: output, isError: failed))
        if drawnCalls.contains(id) { return [result] }
        return [AgentSessionHistoryItem(kind: .toolUse(id: rowId, name: name, input: input)), result]
    }

    private mutating func draw(_ call: Held) -> [AgentSessionHistoryItem] {
        guard call.drivesTools else { return [] }
        if !call.isScript { drawnCalls.insert(call.callId) }
        var rows = [call.row]
        // A command codex would not run: what the live item draws.
        if call.declined, let command = call.command {
            let id = call.callId
            rows = [.toolUse(id: id, name: "command_execution", input: ["command": command]),
                    .toolResult(toolUseId: id, content: "declined", isError: false)]
                .map { AgentSessionHistoryItem(kind: $0) }
        }
        return rows + Self.notices(call.reviews)
    }
}

extension CodexSessionScanner.RolloutDecoder {
    /// The end of a reading of the file: what its last turn still held is
    /// drawn. A reader that reads the file to its end calls this after the
    /// last line; a watcher of a turn running elsewhere is told by the
    /// turn's own end.
    mutating func finish() -> [AgentSessionHistoryItem] {
        recordedTools.turnEnded()
    }
}
