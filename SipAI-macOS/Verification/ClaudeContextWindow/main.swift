// Headless check of Claude Code's auto-compact window in SipAI: the window
// claude states during a turn, what the composer's context chip divides by,
// and the Help card's change through claude's own /autocompact. See run.sh
// for scope.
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

// A write to a claude that has already exited must not end the harness.
signal(SIGPIPE, SIG_IGN)

let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("claudecw-\(UUID().uuidString)", isDirectory: true)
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

typealias Answer = ClaudeAutoCompact.Answer

// MARK: - 1. Which claude has the window

print("1. Which claude has the window")

check("a claude at the floor whose --help lists the flag has it",
      ClaudeAutoCompact.offered(installedClaude: "2.1.335", flagListed: true))
check("a newer one, as `claude --version` prints it, has it",
      ClaudeAutoCompact.offered(installedClaude: "2.1.400 (Claude Code)", flagListed: true))
check("one below the floor has not, flag or no flag",
      !ClaudeAutoCompact.offered(installedClaude: "2.1.334", flagListed: true))
check("one whose --help does not list the flag has not",
      !ClaudeAutoCompact.offered(installedClaude: "2.1.337", flagListed: false))
check("a version not read yet has not",
      !ClaudeAutoCompact.offered(installedClaude: nil, flagListed: true))
let helpText = """
Options:
  --autocompact <auto|tokens>           Auto-compact window size (auto, or at
                                        least 100k tokens)
  --tools <tools...>                    Specify the list of available tools
"""
check("--help that lists the flag is read as listing it",
      ChatOnlyAvailability.claudeHelp(fromHelpText: helpText).listsAutocompact)
check("a description that only mentions the flag is not",
      !ChatOnlyAvailability.claudeHelp(
          fromHelpText: "  --other <x>   works like --autocompact\n").listsAutocompact)

// MARK: - 2. The request, and claude's answer

print("2. The request, and claude's answer")

let request = ClaudeAutoCompact.requestLine(requestId: "req-1")
let requestObject = (try? JSONSerialization.jsonObject(with: Data(request.utf8))) as? [String: Any]
let requestBody = requestObject?["request"] as? [String: Any]
check("the request is one line of claude's stream-json input",
      request.hasSuffix("\n") && !request.dropLast().contains("\n"))
check("it is claude's get_context_usage control request, naming its id",
      requestObject?["type"] as? String == "control_request"
        && requestObject?["request_id"] as? String == "req-1"
        && requestBody?["subtype"] as? String == "get_context_usage")
check("it asks for the summary, which makes no request of its own",
      requestBody?["detail"] as? String == "summary")
let firstAsk = ClaudeAutoCompact.Ask.make(), secondAsk = ClaudeAutoCompact.Ask.make()
check("each turn's question has an id of its own, not sent yet",
      firstAsk.requestId != secondAsk.requestId && !firstAsk.sent)

/// An answer in the shape claude's `control_response` takes (synthetic
/// figures, claude's field names).
func answerLine(id: String, body: [String: Any], subtype: String = "success") -> String {
    var response: [String: Any] = ["subtype": subtype, "request_id": id]
    if subtype == "success" { response["response"] = body } else { response["error"] = "refused" }
    return json(["type": "control_response", "response": response])
}

let automaticBody: [String: Any] = [
    "model": "claude-example-1", "rawMaxTokens": 400_000, "maxTokens": 400_000,
    "autoCompactThreshold": 367_000, "autocompactSource": "experiment",
    "isAutoCompactEnabled": true, "autoWindow": 400_000, "totalTokens": 18_117,
    "percentage": 4, "categories": [] as [Any]]
let automatic = ClaudeAutoCompact.answer(line: answerLine(id: "req-1", body: automaticBody),
                                         requestId: "req-1")
check("claude's answer is read: the model, the window, where it compacts, who set it",
      automatic == Answer(model: "claude-example-1", window: 400_000, threshold: 367_000,
                          source: "experiment", compactsAutomatically: true,
                          automaticWindow: 400_000),
      String(describing: automatic))
check("the window is claude's own choice for the model", automatic?.setter == .automatic)
check("another request's answer is not this turn's",
      ClaudeAutoCompact.answer(line: answerLine(id: "req-2", body: automaticBody),
                               requestId: "req-1") == nil)
check("a refusal is no answer",
      ClaudeAutoCompact.answer(line: answerLine(id: "req-1", body: [:], subtype: "error"),
                               requestId: "req-1") == nil)
check("a line read off the terminal — bytes before it, a carriage return after — still reads",
      ClaudeAutoCompact.answer(line: "\u{4}\u{8}\u{8}" + answerLine(id: "req-1", body: automaticBody) + "\r",
                               requestId: "req-1") == automatic)
var noRaw = automaticBody
noRaw.removeValue(forKey: "rawMaxTokens")
check("with no rawMaxTokens, maxTokens is the window, as claude's own client reads it",
      ClaudeAutoCompact.answer(line: answerLine(id: "req-1", body: noRaw), requestId: "req-1")?.window
        == 400_000)
var zero = automaticBody
zero["rawMaxTokens"] = 0
zero["maxTokens"] = 0
check("a window that is no positive number is no answer",
      ClaudeAutoCompact.answer(line: answerLine(id: "req-1", body: zero), requestId: "req-1") == nil)
let settingsBody: [String: Any] = [
    "model": "claude-example-1", "rawMaxTokens": 1_000_000, "maxTokens": 1_000_000,
    "autoCompactThreshold": 967_000, "autocompactSource": "settings",
    "isAutoCompactEnabled": true, "autoWindow": NSNull()]
let fromSettings = ClaudeAutoCompact.answer(line: answerLine(id: "r", body: settingsBody), requestId: "r")
check("a window set in claude's settings is the settings'",
      fromSettings?.setter == .settings && fromSettings?.window == 1_000_000
        && fromSettings?.automaticWindow == nil)
var envBody = settingsBody
envBody["autocompactSource"] = "env"
envBody["rawMaxTokens"] = 600_000
check("one set by CLAUDE_CODE_AUTO_COMPACT_WINDOW is the environment's",
      ClaudeAutoCompact.answer(line: answerLine(id: "r", body: envBody), requestId: "r")?.setter
        == .environment)
let offBody: [String: Any] = [
    "model": "claude-example-1", "rawMaxTokens": 1_000_000, "maxTokens": 1_000_000,
    "autocompactSource": "auto", "isAutoCompactEnabled": false]
let off = ClaudeAutoCompact.answer(line: answerLine(id: "r", body: offBody), requestId: "r")
check("auto-compact off: the model's whole window, and nowhere it compacts",
      off?.window == 1_000_000 && off?.threshold == nil && off?.compactsAutomatically == false)

// MARK: - 3. What is kept, per model

print("3. What is kept, per model")

if let automatic {
    check("an answer survives the round trip through config's shape",
          ClaudeAutoCompact.answer(stored: ClaudeAutoCompact.stored(automatic),
                                   model: automatic.model) == automatic)
}
if let automatic, let fromSettings {
    check("a later answer keeps the automatic window an earlier one stated",
          ClaudeAutoCompact.merged(fromSettings, over: automatic).automaticWindow == 400_000)
    var other = fromSettings
    other.model = "claude-example-2"
    check("but never another model's",
          ClaudeAutoCompact.merged(other, over: automatic).automaticWindow == nil)
    var worked = automatic
    worked.folder = "/work/project"
    check("the folder a message came from survives the round trip too",
          ClaudeAutoCompact.answer(stored: ClaudeAutoCompact.stored(worked), model: worked.model)?.folder
            == "/work/project")
    let read = ClaudeAutoCompact.answer(read: "Auto-compact window for Example 1: auto (400k tokens)",
                                        model: automatic.model)
    check("a read never replaces what a message stated",
          read.map { ClaudeAutoCompact.merged($0, over: automatic) } == automatic)
    if let read {
        check("a message replaces a read",
              ClaudeAutoCompact.merged(fromSettings, over: read).said == nil
                && ClaudeAutoCompact.merged(fromSettings, over: read).window == 1_000_000)
        check("and claude's words of a read survive the round trip",
              ClaudeAutoCompact.answer(stored: ClaudeAutoCompact.stored(read), model: read.model)?.said
                == "Auto-compact window for Example 1: auto (400k tokens)")
    }
}

func plant(_ object: [String: Any]) -> ConfigManager {
    let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    try? data.write(to: SipaiPaths.configFile, options: .atomic)
    return MainActor.assumeIsolated { ConfigManager() }
}

func storedOnDisk() -> [String: Any] {
    guard let data = try? Data(contentsOf: SipaiPaths.configFile),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return [:] }
    return (object["agent_model_autocompact_windows"] as? [String: Any]) ?? [:]
}

MainActor.assumeIsolated {
    guard let automatic, let fromSettings else { return }
    let config = plant([:])
    config.setAgentModelAutoCompactWindow(automatic)
    check("config keeps what claude stated, by model",
          config.agentModelAutoCompactWindow(forModelId: "claude-example-1") == automatic)
    check("on disk, under its own key",
          (storedOnDisk()["claude-example-1"] as? [String: Any])?["window"] as? Int == 400_000)
    config.setAgentModelAutoCompactWindow(fromSettings)
    check("a newer answer replaces it, keeping the automatic window",
          config.agentModelAutoCompactWindow(forModelId: "claude-example-1")?.window == 1_000_000
            && config.agentModelAutoCompactWindow(forModelId: "claude-example-1")?.automaticWindow
                == 400_000)
    let reread = MainActor.assumeIsolated { ConfigManager() }
    check("and it is still there after a relaunch",
          reread.agentModelAutoCompactWindow(forModelId: "claude-example-1")?.window == 1_000_000)
    check("the card lists every model kept",
          config.agentModelAutoCompactWindows().map(\.model) == ["claude-example-1"])
    config.clearAgentModelAutoCompactWindow(forModelId: "claude-example-1")
    check("a model can be forgotten",
          config.agentModelAutoCompactWindow(forModelId: "claude-example-1") == nil
            && storedOnDisk().isEmpty)
    check("an empty id answers nothing", config.agentModelAutoCompactWindow(forModelId: "") == nil)
}

// MARK: - 4. What the chip divides by

print("4. What the chip divides by")

func resolve(agent: String = "claude_code", alias: String?, fullId: String? = nil,
             numerator: String? = nil, aliasMap: [String: String] = [:],
             binary: [String: Int] = [:], learned: [String: Int] = [:],
             compaction: [String: Int] = [:], catalog: [String: Int] = [:]) -> Int? {
    ContextWindowResolver.resolve(
        agentKey: agent, selectedAlias: alias, selectedFullId: fullId,
        numeratorModel: numerator, recordedWindow: 0,
        aliasToId: { aliasMap[$0] },
        compactionWindow: { compaction[$0] },
        binaryWindow: { binary[$0] },
        learnedWindow: { learned[$0] },
        catalogWindow: { selection in selection.flatMap { catalog[$0] } })
}

check("the window claude works within comes first: its 400k, not the model's 1M",
      resolve(alias: "fable", aliasMap: ["fable": "claude-example-1"],
              binary: ["claude-example-1": 1_000_000],
              compaction: ["claude-example-1": 400_000]) == 400_000)
check("with auto-compact off claude states the whole window, and the chip divides by that",
      resolve(alias: "fable", aliasMap: ["fable": "claude-example-1"],
              binary: ["claude-example-1": 1_000_000],
              compaction: ["claude-example-1": 1_000_000]) == 1_000_000)
check("the SELECTED model's window, not the window of the model behind the number",
      resolve(alias: "opus", numerator: "claude-example-1",
              aliasMap: ["opus": "claude-example-2"],
              binary: ["claude-example-1": 1_000_000, "claude-example-2": 1_000_000],
              compaction: ["claude-example-1": 400_000, "claude-example-2": 1_000_000])
        == 1_000_000)
check("a model claude stated nothing for: its whole window, as before",
      resolve(alias: "fable", aliasMap: ["fable": "claude-example-1"],
              binary: ["claude-example-1": 1_000_000]) == 1_000_000)
check("the number's model when the selection resolves nowhere",
      resolve(alias: "mystery", numerator: "claude-example-1",
              compaction: ["claude-example-1": 400_000]) == 400_000)
check("codex is untouched: its catalog answers",
      resolve(agent: "codex", alias: "gpt-x", compaction: ["gpt-x": 1],
              catalog: ["gpt-x": 258_400]) == 258_400)

// MARK: - 5. Changing it through claude's /autocompact

print("5. Changing it through claude's /autocompact")

/// Claude's sentence says the change is in force — the one outcome that updates the card's row.
func changeLanded(_ text: String) -> Bool { ClaudeAutoCompact.changeOutcome(text) == .landed }

let raise = ClaudeAutoCompact.commandArguments(.window(1_000_000), model: "claude-example-1")
check("the command is claude's own, for the model: /autocompact 1000000 --model <id>",
      Array(raise.prefix(4)) == ["-p", "/autocompact 1000000", "--model", "claude-example-1"])
check("it leaves no transcript and starts no MCP server",
      raise.contains("--no-session-persistence") && raise.contains("--strict-mcp-config")
        && raise.contains(#"{"mcpServers":{}}"#))
check("its answer arrives as stream-json",
      raise.contains("stream-json") && raise.contains("--verbose"))
// A claude started only to run the one command would otherwise run the
// user's session-start hooks each time the card or a session opens.
let hooksOff = ["--settings", #"{"disableAllHooks":true}"#]
check("neither a change nor a read runs the user's own hooks: claude's own switch for them, for that process"
        + " alone — after the MCP list, which a flag has to close",
      Array(raise.suffix(3)) == [#"{"mcpServers":{}}"#] + hooksOff
        && Array(ClaudeAutoCompact.readArguments(model: "m").suffix(3)) == [#"{"mcpServers":{}}"#] + hooksOff)
check("back to automatic is /autocompact auto",
      ClaudeAutoCompact.commandArguments(.automatic, model: "m")[1] == "/autocompact auto")
check("claude's answer to a change that landed reads as landed",
      changeLanded("Auto-compact window for Fable 5.2 set to 1m tokens")
        && changeLanded("Auto-compact window for Fable 5.2 set to auto")
        && changeLanded(
            "Auto-compact window for Haiku 4.5 set to 1m tokens (capped to model limit of 200k)"))
check("a value claude could not use does not, though claude answered without an error",
      !changeLanded(
          "Couldn't parse '5k'. Expected 'auto' or at least 100k tokens (e.g. 500k, 200000, or 200 as shorthand)"))
check("nor does a reading of the setting",
      !changeLanded("Auto-compact window for Fable 5.2: 1m tokens (from settings)\nMore."))
check("a change a setting of the folder's own outranks is no change in force",
      ClaudeAutoCompact.changeOutcome(
          "Auto-compact window for Opus 5.5 set to 1m tokens, but a higher-priority override is active (600k tokens)")
        == .outranked
        && ClaudeAutoCompact.changeOutcome(
            "Auto-compact window for Opus 5.5 set to auto in settings, but a higher-priority override is active (600k tokens)")
        == .outranked)
check("and a refusal is a refusal",
      ClaudeAutoCompact.changeOutcome("Couldn't parse 'x'. Expected 'auto' or at least 100k tokens") == .refused)
if let automatic {
    let raised = ClaudeAutoCompact.afterChange(.window(2_000_000), model: automatic.model,
                                               wholeWindow: 1_000_000, previous: automatic)
    check("after a raise: the window the setting names, capped at the model's whole window",
          raised?.window == 1_000_000 && raised?.setter == .settings)
    check("where it compacts is left for claude to state at the next message",
          raised?.threshold == nil)
    check("the automatic window is kept for the way back", raised?.automaticWindow == 400_000)
    let back = ClaudeAutoCompact.afterChange(.automatic, model: automatic.model,
                                             wholeWindow: 1_000_000, previous: raised)
    check("back to automatic: the automatic window claude last stated",
          back?.window == 400_000 && back?.setter == .automatic)
    check("and with none known, nothing until the next message",
          ClaudeAutoCompact.afterChange(.automatic, model: "m", wholeWindow: 1_000_000,
                                        previous: fromSettings) == nil)
    check("the card offers the whole window when claude works within less",
          ClaudeAutoCompact.offer(for: automatic, wholeWindow: 1_000_000)
            == .init(wholeWindow: 1_000_000, backToAutomatic: false))
}
if let fromSettings {
    check("and the way back when a setting is in force",
          ClaudeAutoCompact.offer(for: fromSettings, wholeWindow: 1_000_000)
            == .init(wholeWindow: nil, backToAutomatic: true))
    var partway = fromSettings
    partway.window = 700_000
    check("both, for a setting below the whole window",
          ClaudeAutoCompact.offer(for: partway, wholeWindow: 1_000_000)
            == .init(wholeWindow: 1_000_000, backToAutomatic: true))
    var fromEnvironment = fromSettings
    fromEnvironment.source = "env"
    fromEnvironment.window = 600_000
    check("nothing when the environment sets it: a setting would change nothing",
          ClaudeAutoCompact.offer(for: fromEnvironment, wholeWindow: 1_000_000)
            == .init(wholeWindow: nil, backToAutomatic: false))
}
if let off {
    check("nothing while auto-compact is off: claude already uses the whole window",
          ClaudeAutoCompact.offer(for: off, wholeWindow: 1_000_000)
            == .init(wholeWindow: nil, backToAutomatic: false))
}

// MARK: - 5b. Reading it without a message

print("5b. Reading it without a message")

check("the read is claude's own command with no value, for the model",
      Array(ClaudeAutoCompact.readArguments(model: "claude-example-1").prefix(4))
        == ["-p", "/autocompact", "--model", "claude-example-1"]
        && ClaudeAutoCompact.readArguments(model: "m").contains("--no-session-persistence"))
let readAuto = ClaudeAutoCompact.answer(
    read: "Auto-compact window for Opus 5.5: auto (400k tokens)\nAuto-compact summarizes the conversation.",
    model: "claude-opus-5-5")
check("claude's own choice, read: the window it names, its own, no compaction point",
      readAuto?.window == 400_000 && readAuto?.setter == .automatic && readAuto?.threshold == nil
        && readAuto?.automaticWindow == 400_000 && readAuto?.folder == nil
        && readAuto?.said == "Auto-compact window for Opus 5.5: auto (400k tokens)")
let readSettings = ClaudeAutoCompact.answer(read: "Auto-compact window for Opus 5.5: 1m tokens (from settings)",
                                            model: "claude-opus-5-5")
check("a setting, read", readSettings?.window == 1_000_000 && readSettings?.setter == .settings)
check("the environment, read",
      ClaudeAutoCompact.answer(read: "Auto-compact window for Opus 5.5: 600k tokens (from CLAUDE_CODE_AUTO_COMPACT_WINDOW)",
                               model: "m")?.setter == .environment)
check("a setting above the model's window is the model's window",
      ClaudeAutoCompact.answer(
          read: "Auto-compact window for Opus 5.5: 2m tokens (from settings) \u{00B7} capped to 1m by model",
          model: "m")?.window == 1_000_000)
check("claude's rounded figures are read as written",
      ClaudeAutoCompact.tokens("1.1m") == 1_100_000 && ClaudeAutoCompact.tokens("123.5k") == 123_500
        && ClaudeAutoCompact.tokens("367k") == 367_000 && ClaudeAutoCompact.tokens("x") == nil)
check("a bare auto is the model's whole window: no answer",
      ClaudeAutoCompact.answer(read: "Auto-compact window for Haiku 4.5: auto", model: "m") == nil)
check("nor is any other line",
      ClaudeAutoCompact.answer(read: "Unknown command: /autocompact", model: "m") == nil
        && ClaudeAutoCompact.answer(read: "Auto-compact window for X: soon", model: "m") == nil)
check("auto-compact off, read, is said",
      ClaudeAutoCompact.answer(read: "Auto-compact window for X: 600k tokens (from settings)\nAuto-compact is off (see /config)",
                               model: "m")?.compactsAutomatically == false)

// MARK: - 6. Wiring — what a headless run cannot reach

print("6. Wiring")

let runner = codeOnly(source("SipAI/Models/AgentRunner.swift"))
let manager = codeOnly(source("SipAI/Models/AgentManager.swift"))
let view = codeOnly(source("SipAI/Views/Chat/AgentSessionView.swift"))
let composer = codeOnly(source("SipAI/Views/Chat/AgentComposer.swift"))
let settings = codeOnly(source("SipAI/Views/Settings/SettingsView.swift"))
let card = codeOnly(source("SipAI/Views/Settings/ClaudeContextWindowCard.swift"))
let launch = codeOnly(source("SipAI/Models/AgentLaunchOptions.swift"))

check("a claude turn asks only where the input is held open and claude has the window",
      runner.contains("claudeContextWindowAsk = claudeTakesInput && claudeShell == nil")
        && runner.contains("ClaudeAutoCompact.offered("))
check("it asks once a main-loop call has answered, on the turn's own input",
      runner.contains("if var ask = claudeContextWindowAsk, !ask.sent, let input = claudeInput {")
        && runner.contains("input.write(ClaudeAutoCompact.requestLine(requestId: ask.requestId))"))
check("the answer is read off claude's stdout and handed on",
      runner.contains("ClaudeAutoCompact.answer(line: line, requestId: ask.requestId)")
        && runner.contains("onClaudeContextWindow?(answer)"))
check("the manager files it in config",
      manager.contains("runner.onClaudeContextWindow = ")
        && manager.contains("config?.setAgentModelAutoCompactWindow("))
if let asked = launch.range(of: "if let w = compactionWindow(id), w > 0 { return w }"),
   let table = launch.range(of: "if let w = binaryWindow(id), w > 0 { return w }") {
    check("the resolver asks for the window claude works within before the model's whole window",
          asked.lowerBound < table.lowerBound)
} else {
    check("the resolver asks for the window claude works within, and the model's whole window", false)
}
check("the session view hands the resolver what config keeps",
      view.contains("compactionWindow: { config.agentModelAutoCompactWindow(forModelId: $0)?.window }"))
check("the chip's ? opens claude's own Help topic on a claude session, codex's on a codex one",
      composer.contains("let topic: HelpTopic = isCodex ? .codexContextWindow\n                : isClaude ? .claudeContextWindow : nil")
        && composer.contains("topic.open()")
        && !composer.contains("guard isCodex, let window = contextWindowTokens"))
check("the topic names its card, and the card carries that id",
      settings.contains("case .claudeContextWindow: return 25")
        && settings.contains("FAQ(id: HelpTopic.claudeContextWindow.faqId")
        && settings.contains("case .claudeContextWindow:\n                        ClaudeContextWindowCard()"))
check("the card changes the window through claude's command, and reads claude's answer",
      card.contains("ClaudeAutoCompact.commandArguments(")
        && card.contains("AgentCLIProbe.run(")
        && card.contains("ClaudeAutoCompact.changeOutcome("))
check("the card never writes claude's settings itself",
      !card.contains("settings.json") && !card.contains(".write(to:")
        && !card.contains("JSONSerialization.data"))
check("the card asks nothing of a claude without the window",
      card.contains("ClaudeAutoCompact.offered("))
/// The user-visible text of each localized sentence on a line: the key,
/// up to its translator's comment.
func sentenceKeys(_ text: String) -> [String] {
    text.split(separator: "\n").compactMap { line -> String? in
        guard let open = line.range(of: "localized: \"") ?? line.range(of: "Text(\"") else { return nil }
        let rest = line[open.upperBound...]
        return String(rest.range(of: "comment:").map { rest[..<$0.lowerBound] } ?? rest)
    }
}
let cardSentences = sentenceKeys(card)
check("every sentence on the card takes the agent's label",
      !cardSentences.isEmpty && cardSentences.allSatisfy { !$0.contains("Claude Code") }
        && card.contains("config.agentLabel(for: \"claude_code\""),
      cardSentences.first { $0.contains("Claude Code") } ?? "")
check("--help's flag is scraped beside the others",
      launch.contains("listsAutocompact: listed(\"--autocompact\"))"))
let reads = codeOnly(source("SipAI/Models/ClaudeAutoCompactReads.swift"))
check("a read asks nothing of a claude without the window, and runs claude's own read",
      reads.contains("ClaudeAutoCompact.offered(") && reads.contains("guard offered else { return }")
        && reads.contains("ClaudeAutoCompact.readArguments(model: model)")
        && reads.contains("ClaudeAutoCompact.answer(read: text, model: model)"))
check("a read fills only models no message has stated",
      reads.contains("kept.said == nil { continue }"))
check("the card reads claude's models as it opens, and the composer the session's",
      card.contains("reads.fill(models: offeredModels, config: config)")
        && composer.contains("ClaudeAutoCompactReads.shared.fill(models: [model], config: config)"))
check("a change runs in the folder the model last worked in",
      card.contains("let folder = answer.folder.flatMap {") && card.contains("currentDirectory: folder,")
        && runner.contains("answer.folder = cwd.path"))
check("only claude's word that the change is in force updates the row",
      card.contains("ClaudeAutoCompact.changeOutcome(text) == .landed"))

// MARK: - 7. The real claude, through the stand-in endpoint (token-free)

print("7. The real claude, through the stand-in endpoint")

/// A short-lived child, read to its end with a bound.
func runChild(_ executable: String, _ arguments: [String], environment: [String: String],
              directory: URL, input: String? = nil, ceiling: TimeInterval = 90) -> String {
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

func resultText(_ output: String) -> String? {
    for line in output.split(separator: "\n") {
        guard let start = line.firstIndex(of: "{"),
              let object = (try? JSONSerialization.jsonObject(with: Data(line[start...].utf8)))
                as? [String: Any],
              object["type"] as? String == "result" else { continue }
        return object["result"] as? String
    }
    return nil
}

let version = claudeBinary.isEmpty ? "" : runChild(claudeBinary, ["--version"],
    environment: ProcessInfo.processInfo.environment, directory: tmp, ceiling: 20)
let help = claudeBinary.isEmpty ? "" : runChild(claudeBinary, ["--help"],
    environment: ProcessInfo.processInfo.environment, directory: tmp, ceiling: 20)
let installedHasIt = ClaudeAutoCompact.offered(
    installedClaude: version.trimmingCharacters(in: .whitespacesAndNewlines),
    flagListed: ChatOnlyAvailability.claudeHelp(fromHelpText: help).listsAutocompact)

if claudeBinary.isEmpty || standIn.isEmpty {
    print("  SKIP no claude executable, or no stand-in endpoint")
} else if !installedHasIt {
    print("  SKIP the installed claude (\(version.trimmingCharacters(in: .whitespacesAndNewlines))) has no auto-compact window to check")
} else {
    // The stand-in: a local Messages endpoint that records each request.
    let records = tmp.appendingPathComponent("records", isDirectory: true)
    try? FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
    let server = Process()
    server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    server.arguments = ["python3", "-I", standIn, records.path]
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

    let config = tmp.appendingPathComponent("claude-config", isDirectory: true)
    let folder = tmp.appendingPathComponent("work", isDirectory: true)
    try? FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    /// The child's environment: claude pointed at the stand-in, a junk
    /// key, a throwaway config folder, nothing of this session's.
    func environment(_ extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { key, _ in
            !key.hasPrefix("CLAUDE") && !key.hasPrefix("ANTHROPIC_")
                && !["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"].contains(key.uppercased())
        }
        env["CLAUDE_CONFIG_DIR"] = config.path
        env["ANTHROPIC_BASE_URL"] = "http://127.0.0.1:\(port)"
        env["ANTHROPIC_API_KEY"] = "sk-ant-harness-junk"
        env["NO_PROXY"] = "127.0.0.1,localhost"
        for (key, value) in extra { env[key] = value }
        return env
    }

    /// One turn as SipAI runs it with the input held open: the prompt as
    /// claude's stream-json input, the question asked once a main-loop
    /// event carries usage — the runner's trigger — and claude's answer
    /// read off stdout.
    func turn(model: String = "opus", flags: [String] = [],
              extraEnvironment: [String: String] = [:]) -> Answer? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: claudeBinary)
        process.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                             "--verbose", "--replay-user-messages", "--model", model,
                             "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#] + flags
        process.environment = environment(extraEnvironment)
        process.currentDirectoryURL = folder
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) {
            if process.isRunning { process.terminate() }
        }
        let writer = input.fileHandleForWriting
        writer.write(Data(ClaudeSteer.userLine(text: "Reply with the single word OK.").utf8))
        var ask = ClaudeAutoCompact.Ask.make()
        var answer: Answer? = nil
        var buffer = Data()
        reading: while true {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...newline)
                if !ask.sent, AgentEventParser.parse(line: line, fallbackCwd: folder)
                    .contains(where: { ($0.contextTokens ?? 0) > 0 }) {
                    writer.write(Data(ClaudeAutoCompact.requestLine(requestId: ask.requestId).utf8))
                    ask.sent = true
                }
                if ask.sent, let found = ClaudeAutoCompact.answer(line: line, requestId: ask.requestId) {
                    answer = found
                    break reading
                }
            }
        }
        try? writer.close()
        _ = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return answer
    }

    func requestsSoFar() -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: records.path)) ?? []).count
    }

    func transcripts() -> Int {
        let projects = config.appendingPathComponent("projects", isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        return folders.reduce(0) { count, name in
            count + ((try? FileManager.default.contentsOfDirectory(
                atPath: projects.appendingPathComponent(name).path)) ?? [])
                .filter { $0.hasSuffix(".jsonl") }.count
        }
    }

    /// Requests the model was sent, and transcripts left, by the Help
    /// card's commands — each must leave both alone.
    var changeRequests = 0, changeTranscripts = 0

    /// The Help card's command, with the argv the card builds — a change,
    /// or with no setting the read.
    func change(_ setting: ClaudeAutoCompact.Setting?, model: String,
                environment extra: [String: String] = [:], directory: URL? = nil) -> String? {
        let requests = requestsSoFar(), files = transcripts()
        let arguments = setting.map { ClaudeAutoCompact.commandArguments($0, model: model) }
            ?? ClaudeAutoCompact.readArguments(model: model)
        let text = resultText(runChild(claudeBinary, arguments,
                                       environment: environment(extra), directory: directory ?? folder))
        changeRequests += requestsSoFar() - requests
        changeTranscripts += transcripts() - files
        return text
    }

    check("the stand-in is listening", port > 0)

    let first = turn()
    check("claude answers the turn's question with a window and the model it ran",
          (first?.window ?? 0) > 0 && !(first?.model.isEmpty ?? true), String(describing: first))
    if let first {
        let whole = ClaudeModelCatalog.contextWindow(forModelId: first.model, binary: claudeBinary)
        note("claude's own choice for \(first.model): \(first.window) tokens, compacting at "
             + "\(first.threshold.map(String.init) ?? "—") (\(first.source)); the model's whole window: "
             + "\(whole.map(String.init) ?? "unknown")")
        check("where it compacts is inside the window", (first.threshold ?? 0) < first.window)

        let settingsTurn = turn(flags: ["--settings", #"{"autoCompactWindow":1000000}"#])
        check("a window set in claude's settings comes back as the settings'",
              settingsTurn?.window == 1_000_000 && settingsTurn?.setter == .settings,
              String(describing: settingsTurn))
        let envTurn = turn(extraEnvironment: ["CLAUDE_CODE_AUTO_COMPACT_WINDOW": "600000"])
        check("one set by CLAUDE_CODE_AUTO_COMPACT_WINDOW comes back as the environment's",
              envTurn?.window == 600_000 && envTurn?.setter == .environment, String(describing: envTurn))
        let offTurn = turn(flags: ["--settings", #"{"autoCompactEnabled":false}"#])
        check("with auto-compact off claude states the model's whole window and no threshold",
              offTurn?.compactsAutomatically == false && offTurn?.threshold == nil
                && (whole == nil || offTurn?.window == whole), String(describing: offTurn))

        let raised = change(.window(1_000_000), model: first.model)
        check("the card's raise is answered by claude as landed",
              raised.map(changeLanded) == true, raised ?? "no answer")
        let written = (try? Data(contentsOf: config.appendingPathComponent("settings.json")))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        let modelSettings = written?["modelSettings"] as? [String: Any]
        check("claude wrote it to its own settings, for that model",
              modelSettings?.values.contains { ($0 as? [String: Any])?["autoCompactWindow"] as? Int
                  == 1_000_000 } == true, String(describing: written))
        let afterRaise = turn(model: first.model)
        check("the next turn works within the whole window, set in the settings",
              afterRaise?.window == 1_000_000 && afterRaise?.setter == .settings,
              String(describing: afterRaise))
        let back = change(.automatic, model: first.model)
        check("back to automatic is answered as landed",
              back.map(changeLanded) == true, back ?? "no answer")
        // Claude's own choice is a default its server rolls out (`experiment`), and a process
        // that has not got it works within the model's own window (`model-default`): the
        // window may differ from the first turn's, the setter may not.
        let afterBack = turn(model: first.model)
        check("and the next turn is on claude's own choice again",
              afterBack?.setter == .automatic && (afterBack?.window ?? 0) > 0,
              String(describing: afterBack))
        if let afterBack {
            note("claude's own choice after going back: \(afterBack.window) tokens (\(afterBack.source))")
        }
        let refused = change(.window(5), model: first.model)
        check("a value claude cannot use is answered in words, not as landed",
              refused != nil && refused.map(changeLanded) == false, refused ?? "no answer")

        // The read, on a config of its own: what the card shows for a model
        // no message has stated.
        let fresh = tmp.appendingPathComponent("claude-config-read", isDirectory: true)
        try? FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        let freshOnly = ["CLAUDE_CONFIG_DIR": fresh.path]
        // A session-start hook of the user's own in that config: a claude
        // started the plain way runs it (the control); the card's commands
        // must not.
        let hookRan = tmp.appendingPathComponent("session-start-hook-ran")
        func settingsWithHook(_ extra: [String: Any] = [:]) -> Data {
            var object: [String: Any] = ["hooks": ["SessionStart": [["hooks": [
                ["type": "command", "command": "/usr/bin/touch '\(hookRan.path)'"]]]]]]
            for (key, value) in extra { object[key] = value }
            return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        }
        try? settingsWithHook().write(to: fresh.appendingPathComponent("settings.json"))
        _ = runChild(claudeBinary, ["-p", "/autocompact", "--model", first.model, "--output-format", "stream-json",
                                    "--verbose", "--no-session-persistence"],
                     environment: environment(freshOnly), directory: folder)
        let hookRunsUnasked = FileManager.default.fileExists(atPath: hookRan.path)
        try? FileManager.default.removeItem(at: hookRan)
        let readNothing = change(nil, model: first.model, environment: freshOnly)
        let readAnswer = readNothing.flatMap { ClaudeAutoCompact.answer(read: $0, model: first.model) }
        note("claude's read with nothing set: \(readNothing?.split(separator: "\n").first.map(String.init) ?? "no answer")")
        check("claude's own read with nothing set is claude's own choice, with a figure",
              readAnswer?.setter == .automatic && (readAnswer?.window ?? 0) > 0, readNothing ?? "no answer")
        try? settingsWithHook(["autoCompactWindow": 1_000_000]).write(to: fresh.appendingPathComponent("settings.json"))
        let readSet = change(nil, model: first.model, environment: freshOnly)
            .flatMap { ClaudeAutoCompact.answer(read: $0, model: first.model) }
        check("and with a setting, the setting's window, from the settings",
              readSet?.window == 1_000_000 && readSet?.setter == .settings, String(describing: readSet))

        // A folder whose own settings set the window: claude says the change
        // the card makes there is outranked.
        let project = tmp.appendingPathComponent("project", isDirectory: true)
        try? FileManager.default.createDirectory(at: project.appendingPathComponent(".claude"),
                                                 withIntermediateDirectories: true)
        try? Data(#"{"autoCompactWindow":600000}"#.utf8)
            .write(to: project.appendingPathComponent(".claude/settings.json"))
        let outranked = change(.window(1_000_000), model: first.model, environment: freshOnly, directory: project)
        check("in a folder whose own settings set the window, claude says the change is outranked",
              outranked.map(ClaudeAutoCompact.changeOutcome) == .outranked, outranked ?? "no answer")
        let readThere = change(nil, model: first.model, environment: freshOnly, directory: project)
            .flatMap { ClaudeAutoCompact.answer(read: $0, model: first.model) }
        check("and a read there names the folder's window",
              readThere?.window == 600_000 && readThere?.setter == .settings, String(describing: readThere))
        check("no change or read sent the model a request", changeRequests == 0,
              "\(changeRequests) requests over the changes and reads")
        check("no change or read left a transcript", changeTranscripts == 0,
              "\(changeTranscripts) transcripts over the changes and reads")
        check("a session-start hook of the user's own runs for a claude started the plain way (the control)",
              hookRunsUnasked)
        check("and for none of the card's reads or changes — in the folder of its own, or in a project's",
              !FileManager.default.fileExists(atPath: hookRan.path))
    }
}

print("")
print(failures == 0 ? "PASS \(checks) checks" : "FAIL \(failures) of \(checks) checks")
exit(failures == 0 ? 0 : 1)
