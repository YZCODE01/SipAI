// ClaudeStatedModels.swift
// What the installed claude says of its own models.
//
// SipAI names a picker row, its effort levels and its fast mode from the
// model table claude ships inside its program (`ClaudeModelCatalog
// .binaryCatalog`). A claude compiled ahead of time holds no such table as
// text — but it answers for it: `initialize`, the control request every
// client of its stream-json input opens with, returns the rows of claude's
// own model menu, each with the model it runs, the levels it takes and
// whether it takes fast mode. The answer is claude's for this sign-in and
// this provider, and costs no model request and no transcript.
//
// The menu leaves out what a Mac can still hold: an older model pinned by
// its id, and — through a cloud provider — what a family's word runs, which
// can be older than the family's row. A claude started on one adds its row,
// or, where it adds none for a word, names the model it runs in its summary
// of the conversation: so each of those is asked about by itself.
//
// The rows are turned into the same `BinaryCatalog` the table is read into,
// so every rule over it stays one rule.

import Foundation
import Darwin

enum ClaudeStatedModels {
    static let request = "sipai-models"
    static let summaryRequest = "sipai-model-running"
    static let ceiling: TimeInterval = 15

    /// What the user's settings start is kept out of the question: no session
    /// is saved, no MCP server started, and no hook run — a claude started
    /// for one question would otherwise run the user's session-start hooks.
    /// `--mcp-config` takes a list, which the flag after it closes. One thing
    /// of the user's still runs: a command their settings name to fetch
    /// claude's key (`apiKeyHelper`), once a question, as for any claude that
    /// starts.
    static let arguments = ["-p", "--input-format", "stream-json",
                            "--output-format", "stream-json", "--verbose",
                            "--no-session-persistence",
                            "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
                            "--settings", #"{"disableAllHooks":true}"#]

    /// The most models asked about by themselves.
    static let askLimit = 16

    /// Ask the claude at `binary` and keep its answer as that binary's
    /// catalog (`ClaudeModelCatalog.installedCatalog`). `also` is what SipAI
    /// offers or has seen run, each asked about where the menu has no row for
    /// it. `answered` is false only when nothing came back, which is worth
    /// asking again; an answer with no models in it is an answer. Blocks for
    /// up to `ceiling` a question: never on the main actor. `environment` nil
    /// inherits this process's.
    static func learn(binary: String, environment: [String: String]?, also: [String])
    -> (answered: Bool, catalog: ClaudeModelCatalog.BinaryCatalog?) {
        // Taken first: an answer from a claude replaced meanwhile is filed
        // under the one that gave it.
        let key = ClaudeModelCatalog.binaryKey(at: binary)
        guard var rows = ask(binary: binary, environment: environment)?.rows else { return (false, nil) }
        let listed = Set(rows.flatMap { [$0["value"], $0["resolvedModel"]] }.compactMap { $0 as? String })
        for model in also.filter({ !listed.contains($0) }).prefix(rows.isEmpty ? 0 : askLimit) {
            guard let own = ask(binary: binary, environment: environment, model: model) else { break }
            rows += own.rows.filter { $0["value"] as? String == model }
            // A word it has no row for runs a model whose own row says what
            // that model takes; one with no row either stays unnamed.
            let running = own.rows.filter { $0["resolvedModel"] as? String == own.runs }
            if !running.isEmpty, let runs = own.runs {
                rows += running + [["value": model, "resolvedModel": runs]]
            }
        }
        guard let key, let stated = catalog(fromRows: rows) else { return (true, nil) }
        ClaudeModelCatalog.catalogLock.withLock {
            ClaudeModelCatalog.catalogCache = .init(key: key, catalog: stated)
        }
        return (true, stated)
    }

    /// What tells one answer from another, beside the program that gives it:
    /// who claude is signed in as (`signIn`, in any words), and what claude's
    /// own settings switch — a cloud provider, whose menu is another one, and
    /// a family's word pointed at another model, which its Default row can
    /// follow. A change in any of them is asked anew. Two stats when the
    /// settings have not moved.
    static func answerKey(signIn: String) -> String {
        let facts = ClaudeModelCatalog.childEnvironmentFacts()
        let pointed = facts.overridesByFamily.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return ([signIn, facts.provider ?? ""] + pointed).joined(separator: ",")
    }

    // MARK: - The answer, read

    /// The rows of claude's model menu out of one line of its stdout; nil
    /// for any other line.
    static func rows(fromLine line: Data) -> [[String: Any]]? {
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              obj["type"] as? String == "control_response",
              let response = obj["response"] as? [String: Any],
              response["request_id"] as? String == request
        else { return nil }
        return ((response["response"] as? [String: Any])?["models"] as? [[String: Any]]) ?? []
    }

    /// The model claude runs, out of the line that answers `summaryRequest`:
    /// "" where the answer names none, nil for any other line.
    static func running(fromLine line: Data) -> String? {
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              obj["type"] as? String == "control_response",
              let response = obj["response"] as? [String: Any],
              response["request_id"] as? String == summaryRequest
        else { return nil }
        return ((response["response"] as? [String: Any])?["model"] as? String) ?? ""
    }

    static func catalog(fromRows rows: [[String: Any]]) -> ClaudeModelCatalog.BinaryCatalog? {
        var entries: [ClaudeModelCatalog.BinaryCatalog.Entry] = []
        var aliases: [String: String] = [:]
        var defaultModel: String?
        // The Default row last: it says which model runs, and the model's own
        // row says what that model is called.
        for row in rows.filter({ !isDefault($0) }) + rows.filter(isDefault) {
            guard let value = row["value"] as? String, !value.isEmpty,
                  let resolved = row["resolvedModel"] as? String, !resolved.isEmpty
            else { continue }
            let id = ClaudeModelDisplay.splitVariant(resolved).id
            let alias = ClaudeModelDisplay.splitVariant(value).id.lowercased()
            let family = ClaudeModelDisplay.familyAlias(of: id)
            if isDefault(row) {
                defaultModel = id
            } else if !ClaudeModelDisplay.isFullId(value), family == nil || family == alias {
                // A family's own word. `opusplan` runs two models, so the
                // one it opens with does not name it.
                aliases[alias] = id
            }
            guard let named = family ?? (isDefault(row) ? nil : alias),
                  !entries.contains(where: { $0.firstPartyId == id }) else { continue }
            let entry = ClaudeModelCatalog.BinaryCatalog.Entry(
                catalogId: id, family: named, displayName: name(of: row, id: id),
                firstPartyId: id, capabilities: capabilities(of: row))
            entries.append(entry)
        }
        // A menu with no alias in it is no table of them.
        guard !entries.isEmpty, !aliases.isEmpty else { return nil }
        return .init(entries: entries, aliasDefault: aliases, aliasPerProvider: [:],
                     latestPerFamily: [:], best: nil, defaultModel: defaultModel)
    }

    private static func isDefault(_ row: [String: Any]) -> Bool {
        row["value"] as? String == "default"
    }

    /// The row's flags, in the words claude's own table uses for them.
    private static func capabilities(of row: [String: Any]) -> [String] {
        let levels = (row["supportedEffortLevels"] as? [String]) ?? []
        var flags: [String] = []
        if row["supportsEffort"] as? Bool == true || !levels.isEmpty { flags.append("effort") }
        if levels.contains("xhigh") { flags.append("xhigh_effort") }
        if levels.contains("max") { flags.append("max_effort") }
        if row["supportsFastMode"] as? Bool == true { flags.append("fast_mode") }
        return flags
    }

    /// The model's name in claude's words: what opens the row's description
    /// where that opens with the row's own short name ("Opus", "Opus 5.5 ·
    /// For complex work …"), the row's own name for one listed by its id —
    /// else the one read off the id.
    private static func name(of row: [String: Any], id: String) -> String {
        let value = (row["value"] as? String) ?? ""
        let short = (row["displayName"] as? String) ?? ""
        let opening = ((row["description"] as? String) ?? "").components(separatedBy: " · ").first?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if !short.isEmpty, opening.count <= 40, opening == short || opening.hasPrefix(short + " ") { return opening }
        if ClaudeModelDisplay.isFullId(value), !short.isEmpty, short != value { return short }
        return ClaudeModelDisplay.name(for: id)
    }

    // MARK: - The question

    /// The rows of one claude's menu, and the model it runs where it was
    /// started on a model it has no row for.
    private typealias Reply = (rows: [[String: Any]], runs: String?)

    /// What a claude started on `model`, or on none, says; nil when it did
    /// not answer within `ceiling`. Neither question sends a model request.
    private static func ask(binary: String, environment: [String: String]?,
                            model: String? = nil) -> Reply? {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: binary)
        child.arguments = arguments + (model.map { ["--model", $0] } ?? [])
        // A folder of its own, so no project's settings answer for the app.
        child.currentDirectoryURL = ClaudeAutoCompact.commandDirectory
        var env = environment ?? ProcessInfo.processInfo.environment
        env.removeValue(forKey: "CLAUDE_CODE_CHILD_SESSION")
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        // The question sends no request, so a cloud provider's credentials
        // are not needed for it. Left to fetch them, claude runs the
        // commands the user's settings name for that — a sign-in that opens
        // the browser is one — and answers only once they have ended.
        for provider in ["BEDROCK", "VERTEX", "FOUNDRY"] {
            env["CLAUDE_CODE_SKIP_\(provider)_AUTH"] = "1"
        }
        child.environment = env
        let input = Pipe(), output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { return nil }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let answers = output.fileHandleForReading.fileDescriptor
        var received = Data()
        put(request, #""subtype":"initialize""#, to: input)
        let rows = firstAnswer(from: answers, of: child, received: &received, Self.rows(fromLine:))
        var runs: String?
        if let rows, let model, !rows.isEmpty, !rows.contains(where: { $0["value"] as? String == model }) {
            put(summaryRequest, #""subtype":"get_context_usage","detail":"summary""#, to: input)
            runs = firstAnswer(from: answers, of: child, received: &received, running(fromLine:))
        }
        // Closing its input is what ends it; the rest is for one that stays.
        try? input.fileHandleForWriting.close()
        if !ended(child, within: 2) { child.terminate() }
        if !ended(child, within: 2) { kill(child.processIdentifier, SIGKILL) }
        child.waitUntilExit()
        try? output.fileHandleForReading.close()
        return rows.map { ($0, runs) }
    }

    /// One question to claude, answered under the same `id`.
    private static func put(_ id: String, _ question: String, to input: Pipe) {
        let line = #"{"type":"control_request","request_id":"\#(id)","request":{\#(question)}}"# + "\n"
        try? input.fileHandleForWriting.write(contentsOf: Data(line.utf8))
    }

    private static func ended(_ child: Process, within seconds: TimeInterval) -> Bool {
        let until = Date().addingTimeInterval(seconds)
        while child.isRunning, Date() < until { usleep(50_000) }
        return !child.isRunning
    }

    /// Lines off `fd` until one holds the answer `read` takes, the child
    /// ends, or the ceiling passes. `received` keeps what came after it.
    private static func firstAnswer<T>(from fd: Int32, of child: Process, received: inout Data,
                                       _ read: (Data) -> T?) -> T? {
        let deadline = Date().addingTimeInterval(ceiling)
        let newline = Data([0x0A])
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var childGone = false
        while Date() < deadline {
            while let end = received.range(of: newline) {
                let line = Data(received[received.startIndex..<end.lowerBound])
                received = Data(received[end.upperBound...])
                if let answer = read(line) { return answer }
            }
            var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&waiting, 1, 250) == 0 {
                // One more look once the child has gone: a program it left
                // running can hold the pipe open with nothing to say.
                if childGone { return nil }
                childGone = !child.isRunning
                continue
            }
            let (count, failure): (Int, Int32) = buffer.withUnsafeMutableBytes { raw in
                let n = Darwin.read(fd, raw.baseAddress, raw.count)
                return (n, n < 0 ? errno : 0)
            }
            if count < 0, failure == EINTR || failure == EAGAIN { continue }
            guard count > 0 else { return nil }
            received.append(contentsOf: buffer[0..<count])
        }
        return nil
    }
}
