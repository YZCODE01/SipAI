// Headless check of Claude Code's model switch in SipAI: claude's notices on
// both feeds, the reply it takes back, the switch deciding the next
// message's model, and a branch that does not inherit it. See run.sh for
// scope.
//
// Nothing here is part of the app target.
import Foundation

var failures = 0
var checks = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    checks += 1
    if ok {
        print("  ok   \(label)")
    } else {
        failures += 1
        print("  FAIL \(label)\(detail.isEmpty ? "" : " — \(detail)")")
    }
}

func note(_ text: String) { print("  NOTE \(text)") }

let args = CommandLine.arguments
let sourceRoot = args.count > 1 ? args[1] : "."
let standIn = args.count > 2 ? args[2] : ""
let claudeBinary = ProcessInfo.processInfo.environment["SIPAI_CLAUDE_BINARY"] ?? ""

signal(SIGPIPE, SIG_IGN)

let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("claudesw-\(UUID().uuidString)", isDirectory: true)
try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
SipaiPaths.dataDir = tmp.appendingPathComponent("data", isDirectory: true)
SipaiPaths.ensureDataDir()
// At exit, since `exit` runs no `defer`.
atexit { try? FileManager.default.removeItem(at: tmp) }

func source(_ path: String) -> String {
    (try? String(contentsOfFile: sourceRoot + "/" + path, encoding: .utf8)) ?? ""
}

/// The source with `//` comments cut, so a check reads code, not prose.
func codeOnly(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
        guard let slashes = line.range(of: "//") else { return line }
        return line[line.startIndex..<slashes.lowerBound]
    }.joined(separator: "\n")
}

func json(_ object: Any) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    return String(decoding: data, as: UTF8.self)
}

func noticeText(_ events: [StreamEvent]) -> [String] {
    events.compactMap { event in
        if case .userMessage(let text) = event.kind, event.isSystemNotice { return text }
        return nil
    }
}

let switchContent = "Fable 5.2's safeguards flagged this message. Switched to Opus 4.8."

// MARK: - 1. Claude's record of a switch

print("1. Claude's record of a switch")

func fallbackLine(scope: String?, retracted: [String] = ["0f8fad5b-d9cb-469f-a165-70867728950e"],
                  from: String = "claude-fable-5-2", to: String = "claude-opus-4-8") -> String {
    var object: [String: Any] = ["type": "system", "subtype": "model_refusal_fallback",
                                 "trigger": "refusal", "direction": "retry",
                                 "original_model": from, "fallback_model": to,
                                 "retracted_message_uuids": retracted, "content": switchContent,
                                 "uuid": "7c9e6679-7425-40de-944b-e07fc1f90ae7"]
    if let scope { object["scope"] = scope }
    return json(object)
}

let sessionRecord = ClaudeModelSwitch.record(line: fallbackLine(scope: "session"))
check("a switch of the session: the model that refused and the one claude runs now",
      sessionRecord?.sessionSwitch?.from == "claude-fable-5-2"
        && sessionRecord?.sessionSwitch?.to == "claude-opus-4-8")
check("and what claude took back",
      sessionRecord?.retracted == ["0f8fad5b-d9cb-469f-a165-70867728950e"])
check("an older claude's record, with no scope, switched the session",
      ClaudeModelSwitch.record(line: fallbackLine(scope: nil))?.sessionSwitch?.to == "claude-opus-4-8")
let local = ClaudeModelSwitch.record(line: fallbackLine(scope: "local"))
check("a subagent's or a side question's switch leaves the session's model, but takes its reply back",
      local != nil && local?.sessionSwitch == nil && local?.retracted.count == 1)
check("a record naming the same model twice is no switch",
      ClaudeModelSwitch.record(line: fallbackLine(scope: "session", to: "claude-fable-5-2"))?.sessionSwitch == nil)
check("any other line is no record",
      ClaudeModelSwitch.record(line: #"{"type":"system","subtype":"init","model":"claude-fable-5-2"}"#) == nil
        && ClaudeModelSwitch.record(line: "model_refusal_fallback, in words") == nil)

let held = ClaudeModelSwitch(from: "claude-fable-5-2", to: "claude-opus-4-8", pick: "fable")
check("the switch holds while the session's pick is the one it was made under",
      held.holds(forPick: "fable") && !held.holds(forPick: "opus") && !held.holds(forPick: nil))
let onDefault = ClaudeModelSwitch(from: "claude-fable-5-2", to: "claude-opus-4-8", pick: "")
check("a switch made under Default holds for Default", onDefault.holds(forPick: nil) && onDefault.holds(forPick: ""))
var released = onDefault
released.released = true
check("released, it decides nothing", !released.holds(forPick: nil))
check("it survives the round trip through config's shape",
      ClaudeModelSwitch.change(stored: ClaudeModelSwitch.stored(held)) == held
        && ClaudeModelSwitch.change(stored: ClaudeModelSwitch.stored(released)) == released)

// MARK: - 2. Claude's notices

print("2. Claude's notices")

for subtype in ["informational", "model_refusal_fallback", "model_fallback", "model_consent_fallback"] {
    check("claude's \(subtype) record is a notice in its own words",
          AgentSessionScanner.claudeNotice(ofRecord: ["type": "system", "subtype": subtype,
                                                       "content": "  \(switchContent)\n"]) == switchContent)
}
check("a meta record, an empty one and other system records are not",
      AgentSessionScanner.claudeNotice(ofRecord: ["type": "system", "subtype": "informational",
                                                   "content": "x", "isMeta": true]) == nil
        && AgentSessionScanner.claudeNotice(ofRecord: ["type": "system", "subtype": "informational",
                                                        "content": "  "]) == nil
        && AgentSessionScanner.claudeNotice(ofRecord: ["type": "system", "subtype": "api_error",
                                                        "content": "x"]) == nil
        && AgentSessionScanner.claudeNotice(ofRecord: ["type": "system", "subtype": "model_refusal_no_fallback",
                                                        "content": "x"]) == nil)
check("what claude took back, as its stdout spells it and as its transcript does",
      AgentSessionScanner.claudeRetractedMessages(ofRecord: ["subtype": "model_refusal_fallback",
                                                             "retracted_message_uuids": ["a"]]) == ["a"]
        && AgentSessionScanner.claudeRetractedMessages(ofRecord: ["subtype": "model_refusal_fallback",
                                                                  "retractedMessageUuids": ["b"]]) == ["b"])
check("a message's blocks are matched by the first 24 characters, as claude names them",
      AgentSessionScanner.claudeRecordPrefix("0f8fad5b-d9cb-469f-a165-70867728950e")
        == AgentSessionScanner.claudeRecordPrefix("0f8fad5b-d9cb-469f-a165-000000000001"))

// MARK: - 3. The live feed

print("3. The live feed")

let cwd = URL(fileURLWithPath: "/tmp")
let switchEvents = AgentEventParser.parse(line: fallbackLine(scope: "session"), fallbackCwd: cwd)
check("claude's switch is drawn live as a notice, in claude's words",
      noticeText(switchEvents) == [switchContent])
check("and opens the answer that follows rather than folding into the one before",
      switchEvents.allSatisfy { !$0.belongsToAnswer && !$0.sentIntoTurn })
let informational = json(["type": "system", "subtype": "informational", "level": "notice",
                          "content": "Fable 5.2's safeguards stopped the response above"])
check("claude's informational line too",
      noticeText(AgentEventParser.parse(line: informational, fallbackCwd: cwd))
        == ["Fable 5.2's safeguards stopped the response above"])
let partialLine = json(["type": "assistant", "uuid": "0f8fad5b-d9cb-469f-a165-70867728950e",
                        "parent_tool_use_id": NSNull(),
                        "message": ["model": "claude-fable-5-2",
                                    "content": [["type": "text", "text": "REFUSED-PARTIAL words"]]]])
let partialEvents = AgentEventParser.parse(line: partialLine, fallbackCwd: cwd)
check("a reply's rows carry the claude record they came from",
      !partialEvents.isEmpty && partialEvents.allSatisfy { $0.recordUuid == "0f8fad5b-d9cb-469f-a165-70867728950e" })

// MARK: - 4. A reopen

print("4. A reopen")

let transcript = tmp.appendingPathComponent("reopen.jsonl")
let records: [[String: Any]] = [
    ["type": "user", "uuid": "11111111-1111-4111-8111-111111111111",
     "message": ["role": "user", "content": "Look at the miner."]],
    ["type": "assistant", "uuid": "22222222-2222-4222-8222-222222222222",
     "message": ["role": "assistant", "model": "claude-fable-5-2",
                 "content": [["type": "text", "text": "STOPPED-ABOVE words"]]]],
    ["type": "system", "subtype": "informational", "level": "notice", "isMeta": false,
     "uuid": "33333333-3333-4333-8333-333333333333",
     "content": "Fable 5.2's safeguards stopped the response above · continuing once with that noted"],
    // A record claude took back — written here to hold the reader to
    // claude's own loader, which drops such a record if it is present.
    ["type": "assistant", "uuid": "44444444-4444-4444-8444-000000000000",
     "message": ["role": "assistant", "model": "claude-fable-5-2",
                 "content": [["type": "text", "text": "RETRACTED words"]]]],
    ["type": "system", "subtype": "model_refusal_fallback", "level": "warning", "scope": "session",
     "originalModel": "claude-fable-5-2", "fallbackModel": "claude-opus-4-8",
     "retractedMessageUuids": ["44444444-4444-4444-8444-555555555555"],
     "uuid": "55555555-5555-4555-8555-555555555555", "content": switchContent],
    ["type": "assistant", "uuid": "66666666-6666-4666-8666-666666666666",
     "message": ["role": "assistant", "model": "claude-opus-4-8",
                 "content": [["type": "text", "text": "ANSWER words"]]]],
]
try? (records.map(json).joined(separator: "\n") + "\n").write(to: transcript, atomically: true, encoding: .utf8)
let reopened = AgentSessionScanner.readHistory(of: transcript)
let reopenedNotices: [String] = reopened.compactMap { item in
    if case .userText(let text) = item.kind, item.isSystemNotice { return text }
    return nil
}
let reopenedReplies: [String] = reopened.compactMap { item in
    if case .assistantText(let text) = item.kind { return text }
    return nil
}
check("a reopen draws claude's two notices, as the live feed does",
      reopenedNotices == ["Fable 5.2's safeguards stopped the response above · continuing once with that noted",
                          switchContent], "\(reopenedNotices)")
check("and drops a record claude took back, by its prefix, keeping the reply claude stopped above",
      reopenedReplies == ["STOPPED-ABOVE words", "ANSWER words"], "\(reopenedReplies)")

// MARK: - 5. The model a send names

print("5. The model a send names")

var picked = AgentLaunchOptions()
picked.model = "fable"
check("with no switch, the pick", picked.flags(for: "claude_code").contains("fable"))
var following = picked
following.claudeFollowsModelSwitch = true
check("while the switch holds, no model: claude's resume runs the one it switched to",
      !following.flags(for: "claude_code").contains("--model"))
var toDefault = AgentLaunchOptions()
toDefault.claudeDefaultModel = "opus[1m]"
check("a Default pick after the switch names the configured default",
      toDefault.flags(for: "claude_code").contains("opus[1m]")
        && toDefault.flags(for: "claude_code").contains("--model"))
var pickWins = picked
pickWins.claudeDefaultModel = "opus[1m]"
check("a pick of the user's own still wins", pickWins.flags(for: "claude_code").contains("fable")
        && !pickWins.flags(for: "claude_code").contains("opus[1m]"))
var editing = following
editing.claudeSwitchedModel = "claude-opus-4-8"
check("an earlier message edited in place while the switch holds names the model claude switched to, not the pick",
      editing.flags(for: "claude_code").contains("--model")
        && editing.flags(for: "claude_code").contains("claude-opus-4-8")
        && !editing.flags(for: "claude_code").contains("fable"))
var editingAfterAPick = picked
editingAfterAPick.claudeSwitchedModel = "claude-opus-4-8"
check("…and only while it holds: a send that does not follow the switch names its pick",
      editingAfterAPick.flags(for: "claude_code").contains("fable")
        && !editingAfterAPick.flags(for: "claude_code").contains("claude-opus-4-8"))
check("no other agent is told anything of it",
      following.flags(for: "codex") == picked.flags(for: "codex")
        && editing.flags(for: "codex") == picked.flags(for: "codex"))

// MARK: - 6. Kept per session

print("6. Kept per session")

MainActor.assumeIsolated {
    try? Data("{}".utf8).write(to: SipaiPaths.configFile)
    let config = ConfigManager()
    config.setAgentSessionModelSwitch(held, for: "session-a")
    check("config keeps claude's switch, by session",
          config.agentSessionModelSwitch(for: "session-a") == held)
    check("and answers it while it holds for the pick",
          config.agentSessionModelSwitch(for: "session-a", holdingFor: "fable") == held
            && config.agentSessionModelSwitch(for: "session-a", holdingFor: "opus") == nil)
    check("it is still there after a relaunch",
          MainActor.assumeIsolated { ConfigManager() }.agentSessionModelSwitch(for: "session-a") == held)
    config.endAgentSessionModelSwitch(for: "session-a", picked: "opus")
    check("a pick of the user's own ends it", config.agentSessionModelSwitch(for: "session-a") == nil)
    config.setAgentSessionModelSwitch(held, for: "session-a")
    config.endAgentSessionModelSwitch(for: "session-a", picked: nil)
    check("a pick of Default releases it", config.agentSessionModelSwitch(for: "session-a")?.released == true
            && config.agentSessionModelSwitch(for: "session-a", holdingFor: nil) == nil)
    config.clearAgentSessionModelSwitch(for: "session-a")
    check("and it goes with the session", config.agentSessionModelSwitch(for: "session-a") == nil)
}

// MARK: - 7. A branch

print("7. A branch")

let fallbackRecord: [String: Any] = ["type": "system", "subtype": "model_refusal_fallback",
                                     "scope": "session", "sessionId": "parent",
                                     "uuid": "55555555-5555-4555-8555-555555555555",
                                     "fallbackModel": "claude-opus-4-8", "content": switchContent]
if case .keep(let line) = AgentSessionFork.verdict(forRecord: fallbackRecord, cutAtRecordUuid: "cut",
                                                    newSessionId: "branch"),
   let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] {
    check("a branch keeps the parent's switch marked as claude's own fork marks it",
          object["neutralizedByFork"] as? Bool == true && object["sessionId"] as? String == "branch")
} else {
    check("a branch keeps the parent's switch marked as claude's own fork marks it", false)
}

// MARK: - 8. Wiring

print("8. Wiring")

let runner = codeOnly(source("SipAI/Models/AgentRunner.swift"))
let parser = codeOnly(source("SipAI/Models/AgentEventParsing.swift"))
let manager = codeOnly(source("SipAI/Models/AgentManager.swift"))
let view = codeOnly(source("SipAI/Views/Chat/AgentSessionView.swift"))
let composer = codeOnly(source("SipAI/Views/Chat/AgentComposer.swift"))
let reader = codeOnly(source("SipAI/Models/AgentSession.swift"))

check("the runner reads claude's switch off its stdout, takes back what claude retracts, and keeps the switch",
      runner.contains("if let fallback = ClaudeModelSwitch.record(line: line) {")
        && runner.contains("events.removeAll { event in")
        && runner.contains("ClaudeModelSwitch(from: switched.from, to: switched.to, pick: launchedModelPick)")
        && runner.contains("onClaudeModelSwitch?(id, change)"))
if let read = runner.range(of: "if let fallback = ClaudeModelSwitch.record(line: line) {"),
   let parse = runner.range(of: "parsed = AgentEventParser.parse(line: line", options: [], range: read.upperBound..<runner.endIndex) {
    check("before the parse draws claude's notice", read.lowerBound < parse.lowerBound)
} else {
    check("before the parse draws claude's notice", false)
}
check("a turn that follows the switch files what claude runs under no alias",
      runner.contains("launchedModelAlias = options.claudeFollowsModelSwitch ? nil : launchedModelPick")
        && runner.contains("if let alias = launchedModelAlias {"))
// A later turn of the same process opens with an init naming the model
// claude switched to (a message taken after the answer, a background task's
// report): the alias is let go where the switch is read.
if let switchRead = runner.range(of: "if let switched = fallback.sessionSwitch {"),
   let handOff = runner.range(of: "onClaudeModelSwitch?(id, change)", options: [], range: switchRead.upperBound..<runner.endIndex) {
    check("…nor does the rest of the process a switch happened in: a later turn of it names the fallback model",
          runner[switchRead.upperBound..<handOff.lowerBound].contains("launchedModelAlias = nil"))
} else {
    check("…nor does the rest of the process a switch happened in: a later turn of it names the fallback model", false)
}
check("the parser stamps a record's rows with its uuid, and draws claude's notices",
      parser.contains("stamped(parseAssistant(obj, includeThinking: includeThinking), with: obj)")
        && parser.contains("stamped(parseUserToolResult(obj), with: obj)")
        && parser.contains("AgentSessionScanner.claudeNotice(ofRecord: obj)"))
check("the reader draws them and drops what claude took back",
      reader.contains("if let notice = claudeNotice(ofRecord: obj) {")
        && reader.contains("retracted.formUnion(claudeRetractedMessages(ofRecord: obj).map(claudeRecordPrefix))"))
check("the manager files the switch, and a deleted session takes it along",
      manager.contains("runner.onClaudeModelSwitch = ")
        && manager.contains("setAgentSessionModelSwitch(change, for: sessionId)")
        && manager.components(separatedBy: "clearAgentSessionModelSwitch(for: ").count == 3)
check("a send follows the switch while it holds, and names the configured default once released",
      view.contains("options.claudeFollowsModelSwitch = true")
        && view.contains("let configured = ClaudeModelCatalog.configuredDefaultModel(cwd: composerFolder)")
        && view.contains("options.claudeDefaultModel = configured ?? \"default\""))
check("the context chip's window is the switched model's while the switch holds — the model the next message"
        + " runs, whatever the pick names",
      view.contains("config.agentSessionModelSwitch(for: transcriptKey, holdingFor: launchOptions.model)?.to")
        && view.contains("selectedFullId: switchedModel ?? (ClaudeModelDisplay.isFullId(picked) ? picked : nil),"))
if let edit = view.range(of: "private func editSessionInPlace("),
   let editEnd = view.range(of: "private static var inPlaceFailureTitle", options: [], range: edit.upperBound..<view.endIndex) {
    check("an edit in place while the switch holds names the switched model for that send",
          view[edit.upperBound..<editEnd.lowerBound].contains(
            "if options.claudeFollowsModelSwitch {\n                options.claudeSwitchedModel = config.agentSessionModelSwitch(for: sessionId)?.to"))
} else {
    check("an edit in place while the switch holds names the switched model for that send", false)
}
if let fresh = view.range(of: "private func startBranchAsNewSession("),
   let freshEnd = view.range(of: "agents.runner(forDraft: draft).send(text: text, options: sending)", options: [],
                             range: fresh.upperBound..<view.endIndex) {
    let body = view[fresh.upperBound..<freshEnd.lowerBound]
    check("a new session made from an edited first message follows no switch of its parent's: it names its own pick",
          body.contains("sending.claudeFollowsModelSwitch = false") && body.contains("sending.claudeDefaultModel = nil"))
} else {
    check("a new session made from an edited first message follows no switch of its parent's: it names its own pick", false)
}
check("the chip names the model claude runs, and a pick in the model menu ends the switch",
      composer.contains("if let change = modelSwitch {\n            return ClaudeModelDisplay.name(for: change.to)")
        && composer.contains("onModelPicked?(value)")
        && view.contains("config.endAgentSessionModelSwitch(for: id, picked: picked)"))

// MARK: - 9. The real claude, through the stand-in endpoint (token-free)

print("9. The real claude, through the stand-in endpoint")

func runChild(_ executable: String, _ arguments: [String], environment: [String: String],
              directory: URL, ceiling: TimeInterval = 120) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = environment
    process.currentDirectoryURL = directory
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return "" }
    DispatchQueue.global().asyncAfter(deadline: .now() + ceiling) {
        if process.isRunning { process.terminate() }
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

if !FileManager.default.isExecutableFile(atPath: claudeBinary) || standIn.isEmpty {
    print("  SKIP no claude executable, or no stand-in endpoint")
} else {
    let requests = tmp.appendingPathComponent("records", isDirectory: true)
    try? FileManager.default.createDirectory(at: requests, withIntermediateDirectories: true)
    let server = Process()
    server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    server.arguments = ["python3", "-I", standIn, requests.path,
                        "--refuse-model", "claude-fable-5-2", "--refuse-partial"]
    server.currentDirectoryURL = tmp
    let serverOut = Pipe()
    server.standardOutput = serverOut
    server.standardError = FileHandle.nullDevice
    try? server.run()
    var port = 0
    var portBuffer = Data()
    let portDeadline = Date().addingTimeInterval(10)
    while port == 0, Date() < portDeadline {
        let chunk = serverOut.fileHandleForReading.availableData
        if chunk.isEmpty { break }
        portBuffer.append(chunk)
        for line in String(decoding: portBuffer, as: UTF8.self).split(separator: "\n")
        where line.hasPrefix("PORT=") {
            port = Int(line.dropFirst(5)) ?? 0
        }
    }
    defer { server.terminate() }
    check("the stand-in is listening", port > 0)

    let config = tmp.appendingPathComponent("claude-config", isDirectory: true)
    let folder = tmp.appendingPathComponent("work", isDirectory: true)
    try? FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { key, _ in
            !key.hasPrefix("CLAUDE") && !key.hasPrefix("ANTHROPIC_")
                && !["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"].contains(key.uppercased())
        }
        env["CLAUDE_CONFIG_DIR"] = config.path
        env["ANTHROPIC_BASE_URL"] = "http://127.0.0.1:\(port)"
        env["ANTHROPIC_API_KEY"] = "sk-ant-harness-junk"
        env["NO_PROXY"] = "127.0.0.1,localhost"
        return env
    }

    /// The models the turn's requests asked for, in order.
    func requestedModels(since before: Set<String>) -> [String] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: requests.path)) ?? [])
            .filter { !before.contains($0) }.sorted()
        return names.compactMap { name in
            guard let data = try? Data(contentsOf: requests.appendingPathComponent(name)),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (object["path"] as? String)?.contains("/messages") == true,
                  let body = object["body"] as? [String: Any] else { return nil }
            return body["model"] as? String
        }
    }

    /// One turn with the argv SipAI builds for these options; its stdout
    /// lines and the models its requests asked for.
    func turn(_ options: AgentLaunchOptions, prompt: String, resume: String? = nil) -> (lines: [String], models: [String]) {
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: requests.path)) ?? [])
        var arguments = ["-p", prompt, "--output-format", "stream-json", "--verbose",
                         "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#]
            + options.flags(for: "claude_code")
        if let resume {
            arguments += ["--resume", resume]
            if let entry = options.claudeResumeAt, !entry.isEmpty {
                arguments += [ClaudeCapabilities.resumeSessionAtFlag, entry]
            }
        }
        let output = runChild(claudeBinary, arguments, environment: environment(), directory: folder)
        return (output.split(separator: "\n").map(String.init), requestedModels(since: before))
    }

    func sessionId(of lines: [String]) -> String? {
        for line in lines {
            if let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
               object["type"] as? String == "system", object["subtype"] as? String == "init" {
                return object["session_id"] as? String
            }
        }
        return nil
    }

    var fable = AgentLaunchOptions()
    fable.model = "claude-fable-5-2"
    let first = turn(fable, prompt: "First message.")
    note("the switching turn's requests: \(first.models)")
    check("Fable refuses and claude runs the turn again on Opus 4.8",
          first.models.first == "claude-fable-5-2" && first.models.last == "claude-opus-4-8")

    // The runner's way with the turn's stdout: claude's record read off the
    // line, what it retracts taken off, the line parsed.
    var live: [StreamEvent] = []
    var switched: ClaudeModelSwitch.Record? = nil
    for line in first.lines {
        if let record = ClaudeModelSwitch.record(line: line) {
            switched = record
            let gone = Set(record.retracted.map(AgentSessionScanner.claudeRecordPrefix))
            live.removeAll { event in
                event.recordUuid.map { gone.contains(AgentSessionScanner.claudeRecordPrefix($0)) } ?? false
            }
        }
        live += AgentEventParser.parse(line: line, fallbackCwd: folder)
    }
    check("claude's record names the switch of the session to Opus 4.8",
          switched?.sessionSwitch?.from == "claude-fable-5-2" && switched?.sessionSwitch?.to == "claude-opus-4-8")
    let liveNotices = noticeText(live)
    note("claude's notices: \(liveNotices.map { String($0.prefix(60)) })")
    check("both of claude's notices are drawn live",
          liveNotices.count == 2 && liveNotices.last?.contains("Switched to Opus 4.8") == true)
    let liveReplies: [String] = live.compactMap { event in
        if case .assistantText(let text) = event.kind { return text }
        return nil
    }
    check("the reply claude took back is gone; the one it stopped above stays, and the answer follows",
          liveReplies.filter { $0.contains("REFUSED-PARTIAL") }.count == 1 && liveReplies.last == "OK",
          "\(liveReplies)")

    if let id = sessionId(of: first.lines),
       let file = (FileManager.default.enumerator(at: config.appendingPathComponent("projects"),
                                                  includingPropertiesForKeys: nil)?
           .compactMap { $0 as? URL }.first { $0.lastPathComponent == id + ".jsonl" }) {
        let history = AgentSessionScanner.readHistory(of: file)
        let reopenNotices: [String] = history.compactMap { item in
            if case .userText(let text) = item.kind, item.isSystemNotice { return text }
            return nil
        }
        let reopenReplies: [String] = history.compactMap { item in
            if case .assistantText(let text) = item.kind { return text }
            return nil
        }
        check("a reopen draws what the live feed drew", reopenNotices == liveNotices && reopenReplies == liveReplies,
              "\(reopenNotices.count) notices, replies \(reopenReplies)")

        var follow = fable
        follow.claudeFollowsModelSwitch = true
        let followed = turn(follow, prompt: "Second message.", resume: id)
        check("the next message, following the switch, goes to Opus 4.8 alone",
              followed.models == ["claude-opus-4-8"], "\(followed.models)")
        let control = turn(fable, prompt: "Third message.", resume: id)
        check("control: naming the pick again sends it back to Fable, which refuses again",
              control.models.first == "claude-fable-5-2" && control.models.last == "claude-opus-4-8",
              "\(control.models)")

        var backToDefault = AgentLaunchOptions()
        backToDefault.claudeDefaultModel = "default"
        let named = turn(backToDefault, prompt: "Fourth message.", resume: id)
        check("Default after the switch runs claude's default, not the switched model",
              named.models.count == 1 && named.models.first != "claude-opus-4-8"
                && named.models.first != "claude-fable-5-2", "\(named.models)")
        let after = turn(AgentLaunchOptions(), prompt: "Fifth message.", resume: id)
        check("and stays there once the switched model is no longer the newest",
              after.models == named.models, "\(after.models)")

        // A branch cut above the second message: its prefix holds the
        // switch. Written line by line through the real writer's rule.
        let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        let cut = lines.compactMap { line -> String? in
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  object["type"] as? String == "user",
                  let message = object["message"] as? [String: Any] else { return nil }
            let text = (message["content"] as? String)
                ?? ((message["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() ?? "")
            return text.contains("Second message.") ? object["uuid"] as? String : nil
        }.first ?? ""
        func branch(neutralize: Bool) -> String {
            let newId = UUID().uuidString.lowercased()
            var kept: [String] = []
            for line in lines {
                guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
                else { continue }
                switch AgentSessionFork.verdict(forRecord: object, cutAtRecordUuid: cut, newSessionId: newId) {
                case .stop: break
                case .drop: continue
                case .keep(let text):
                    if neutralize {
                        kept.append(text)
                    } else if var copy = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
                        copy.removeValue(forKey: "neutralizedByFork")
                        kept.append(json(copy))
                    }
                    continue
                }
                break
            }
            try? (kept.joined(separator: "\n") + "\n")
                .write(to: file.deletingLastPathComponent().appendingPathComponent(newId + ".jsonl"),
                       atomically: true, encoding: .utf8)
            return newId
        }
        let branchId = branch(neutralize: true)
        let branched = turn(AgentLaunchOptions(), prompt: "Branch message.", resume: branchId)
        check("a branch resumed with no model named does not run the parent's switched model",
              branched.models.count == 1 && branched.models.first != "claude-opus-4-8", "\(branched.models)")
        let unmarked = branch(neutralize: false)
        let inherited = turn(AgentLaunchOptions(), prompt: "Branch message.", resume: unmarked)
        check("control: the same branch with the record unmarked does",
              inherited.models == ["claude-opus-4-8"], "\(inherited.models)")
    } else {
        check("claude's transcript of the switching turn is there to reopen", false)
    }

    // An earlier message edited in place while a switch holds. A second
    // conversation: a turn on a model that answers, then the message that
    // makes claude switch — so there is an entry above the switch to go
    // back to, as there is above any flagged message but a session's first.
    var answers = AgentLaunchOptions()
    answers.model = "claude-sonnet-5-5"
    let opening = turn(answers, prompt: "Opening message.")
    let openingFile = sessionId(of: opening.lines).flatMap { id in
        FileManager.default.enumerator(at: config.appendingPathComponent("projects"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.lastPathComponent == id + ".jsonl" }
    }
    let above = ((try? String(contentsOf: openingFile ?? tmp, encoding: .utf8)) ?? "")
        .split(separator: "\n").compactMap { line -> String? in
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  object["type"] as? String == "assistant" else { return nil }
            return object["uuid"] as? String
        }.last
    if let editId = sessionId(of: opening.lines), let above {
        let flagged = turn(fable, prompt: "A message Fable refuses.", resume: editId)
        check("in a conversation that ran another model first, Fable refuses and claude switches the same way",
              flagged.models.first == "claude-fable-5-2" && flagged.models.last == "claude-opus-4-8", "\(flagged.models)")
        var edit = fable
        edit.claudeFollowsModelSwitch = true
        edit.claudeResumeAt = above
        let unnamed = turn(edit, prompt: "The message, edited.", resume: editId)
        note("resumed at the entry above the switch, no model named: \(unnamed.models)")
        check("control: resumed at the entry above the switch with no model named, claude runs the model the"
                + " conversation ran there, not the one it switched to",
              unnamed.models == ["claude-sonnet-5-5"], "\(unnamed.models)")
        edit.claudeSwitchedModel = "claude-opus-4-8"
        let namedEdit = turn(edit, prompt: "The message, edited again.", resume: editId)
        check("an edit in place with SipAI's flags while the switch holds goes to the switched model alone",
              namedEdit.models == ["claude-opus-4-8"], "\(namedEdit.models)")
        var onward = fable
        onward.claudeFollowsModelSwitch = true
        let next = turn(onward, prompt: "The next message.", resume: editId)
        check("…and the message after it, naming none, stays there",
              next.models == ["claude-opus-4-8"], "\(next.models)")
    } else {
        check("a conversation with an entry above the switch is there to go back to", false)
    }
}

print("")
print(failures == 0 ? "PASS \(checks) checks" : "FAIL \(failures) of \(checks) checks")
exit(failures == 0 ? 0 : 1)
