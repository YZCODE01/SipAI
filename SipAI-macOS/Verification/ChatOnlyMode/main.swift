// Headless verification for the composer's "Chat only" mode. See run.sh.
//
// Not part of the app target — this directory sits outside SipAI/, and
// the Xcode project lists its sources explicitly.
//
// Same discipline as ScheduledTaskScheduler.decide: the argv rules, the
// gate, the policy-file codec and the server request layer are pure
// functions of their inputs, exercised without an AgentManager or a
// window. The REAL readers, the REAL policy file and the REAL server
// driver are compiled (Stubs.swift stands in for the app types around
// them), and the CLI sections drive the REAL binaries against a FAKE
// local endpoint under throwaway homes — token-free.

import Foundation

var failures = 0
var checks = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    checks += 1
    print((ok ? "  ok   " : "  FAIL ") + label + (detail.isEmpty ? "" : " — \(detail)"))
    if !ok { failures += 1 }
}
func skip(_ label: String, _ why: String) {
    print("  SKIP " + label + " — " + why)
}
func note(_ text: String) { print("  note " + text) }

let env = ProcessInfo.processInfo.environment
let fixtures = URL(fileURLWithPath: env["SIPAI_CHATONLY_FIXTURES"] ?? "fixtures", isDirectory: true)
let sourceRoot = URL(fileURLWithPath: env["SIPAI_CHATONLY_SRC"] ?? "../..", isDirectory: true)
let serverScript = env["SIPAI_CHATONLY_SERVER"] ?? "fake_server.py"
let liveTurns = env["SIPAI_CHATONLY_LIVE"] == "1"
let liveThoughts = env["SIPAI_CHATONLY_LIVE_THOUGHTS"] == "1"
/// Which agents the live thoughts section spends a turn on — all three
/// unless `SIPAI_CHATONLY_LIVE_AGENTS` names some (comma-separated keys).
let liveThoughtAgents = Set((env["SIPAI_CHATONLY_LIVE_AGENTS"] ?? "claude_code,codex,kimi")
    .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
let fm = FileManager.default
/// A complete one-pixel PNG: codex reads the file it is handed and kimi
/// decodes what it is sent, so a stand-in string will not do here.
let onePixelPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="

// Scrape-environment probe: a SUB-invocation of this binary that section
// 6b makes under the GUI app's bare launchd PATH. It drives the REAL
// `CodexCatalog.ensureLoaded()` (and so the real `featuresListing`),
// with the provider installed exactly as `SipAIApp.init` installs it
// ("provider") or not at all ("none"), and prints what the catalog
// ended up holding. Runs before anything else and exits.
if let probeMode = env["SIPAI_CHATONLY_SCRAPE_PROBE"] {
    // Top-level code runs on the main thread; the catalog is MainActor
    // state, and `RunLoop.main` drains the hops its detached read makes.
    let line: String = MainActor.assumeIsolated {
        if probeMode == "provider" {
            CLIScrapeEnvironment.provider = {
                await ShellEnvironment.prepare()
                return AgentRunner.buildEnvironment()
            }
        }
        CodexCatalog.shared.ensureLoaded()
        // A working read lands in well under a second; a launcher that
        // cannot start fails instantly — so a few seconds with nothing
        // is the failure, and the provider case returns as soon as the
        // names land.
        let deadline = Date().addingTimeInterval(probeMode == "provider" ? 30 : 6)
        while CodexCatalog.shared.featureNames == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        let names = CodexCatalog.shared.featureNames
        let required = names.map { ChatOnlyAvailability.codexRequiredFeatures.isSubset(of: $0) } ?? false
        return "PROBE features=\(names?.count ?? -1) required=\(required)"
    }
    print(line)
    exit(0)
}

// MARK: - Helpers

/// This run's folder in the temp folder, where every other is made. Removed
/// at exit: `exit` runs no `defer`, and a tool still shutting down can write
/// back a folder a section has already removed.
let runFolder = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("sipai-chatonly-\(UUID().uuidString.prefix(8))", isDirectory: true)
try? FileManager.default.createDirectory(at: runFolder, withIntermediateDirectories: true)
atexit { try? FileManager.default.removeItem(at: runFolder) }
SipaiPaths.dataDir = runFolder.appendingPathComponent("data", isDirectory: true)

func real(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

func lines(of url: URL) -> [String] {
    ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
        .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
}

func object(_ line: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
}

func source(_ relative: String) -> String {
    (try? String(contentsOf: sourceRoot.appendingPathComponent(relative), encoding: .utf8)) ?? ""
}

/// Run a CLI to completion with a bounded wait; returns stdout+stderr.
func run(_ path: String, _ args: [String], cwd: URL? = nil,
         environment: [String: String] = [:], timeout: TimeInterval = 120) -> (status: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    var e = ProcessInfo.processInfo.environment
    for key in e.keys where key.hasPrefix("DYLD_") { e.removeValue(forKey: key) }
    for (k, v) in environment { e[k] = v }
    p.environment = e
    if let cwd { p.currentDirectoryURL = cwd }
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, "") }
    var data = Data()
    let reader = DispatchQueue(label: "harness.read")
    let done = DispatchSemaphore(value: 0)
    reader.async {
        data = pipe.fileHandleForReading.readDataToEndOfFile()
        done.signal()
    }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
    if p.isRunning { p.terminate() }
    p.waitUntilExit()
    _ = done.wait(timeout: .now() + 5)
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// The fake model endpoint: one process per section, recording every
/// request it receives into a directory the test reads back.
final class FakeServer {
    let recordDir: URL
    let port: Int
    private let process: Process
    private var counter = 0

    init?(script: [String: Any]? = nil, anthropicScript: [String: Any]? = nil,
          chatScript: [[String: Any]]? = nil, chatDelay: Double = 0, think: Bool = false,
          responsesScript: [[String: Any]]? = nil) {
        let dir = runFolder
            .appendingPathComponent("sipai-chatonly-fake-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        recordDir = dir.appendingPathComponent("rec", isDirectory: true)
        var args = [serverScript, recordDir.path]
        if let script {
            let file = dir.appendingPathComponent("script.json")
            try? JSONSerialization.data(withJSONObject: script).write(to: file)
            args += ["--script", file.path]
        }
        if let anthropicScript {
            let file = dir.appendingPathComponent("anthropic-script.json")
            try? JSONSerialization.data(withJSONObject: anthropicScript).write(to: file)
            args += ["--anthropic-script", file.path]
        }
        if let chatScript {
            let file = dir.appendingPathComponent("chat-script.json")
            try? JSONSerialization.data(withJSONObject: chatScript).write(to: file)
            args += ["--chat-script", file.path]
        }
        if let responsesScript {
            let file = dir.appendingPathComponent("responses-script.json")
            try? JSONSerialization.data(withJSONObject: responsesScript).write(to: file)
            args += ["--responses-script", file.path]
        }
        if chatDelay > 0 { args += ["--chat-delay", String(chatDelay)] }
        if think { args.append("--think") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        process = p
        // The port line is the first thing it prints.
        var text = ""
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let chunk = out.fileHandleForReading.availableData
            if chunk.isEmpty { Thread.sleep(forTimeInterval: 0.05); continue }
            text += String(decoding: chunk, as: UTF8.self)
            if text.contains("\n") { break }
        }
        guard let range = text.range(of: "PORT="),
              let found = Int(text[range.upperBound...].prefix { $0.isNumber }) else {
            p.terminate()
            return nil
        }
        port = found
    }

    func stop() {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    /// Every request recorded so far, oldest first; `body` is the parsed
    /// JSON body.
    func requests() -> [[String: Any]] {
        guard let names = try? fm.contentsOfDirectory(atPath: recordDir.path) else { return [] }
        return names.sorted().compactMap { name in
            guard name.hasSuffix(".json"),
                  let data = try? Data(contentsOf: recordDir.appendingPathComponent(name)),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return nil }
            return obj
        }
    }

    func clear() {
        try? fm.removeItem(at: recordDir)
        try? fm.createDirectory(at: recordDir, withIntermediateDirectories: true)
    }

    func newest() -> [String: Any]? { requests().last }
    func body(_ request: [String: Any]?) -> [String: Any] { (request?["body"] as? [String: Any]) ?? [:] }
}

/// A CLI on this machine, the way the app's own detection would find it.
func binary(_ key: String) -> String? { AgentManager.binaryPath(for: key) }

func toolNames(codexBody b: [String: Any]) -> [String] {
    ((b["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
}
/// What codex tells the model it is, wherever this codex's request carries
/// it: the top-level `instructions` string, else the first `developer`
/// message of `input` (its `content` a string, or `input_text` parts).
/// Where codex puts its instructions is codex's to move — one release sends
/// the field, the next that message — and a lean resume's persona rides the
/// same way; read from one place alone, such a move reports as no
/// instructions at all, which is also what a lost persona would look like.
func instructions(codexBody b: [String: Any]) -> (text: String, place: String) {
    if let top = b["instructions"] as? String, !top.isEmpty { return (top, "instructions") }
    let input = (b["input"] as? [[String: Any]]) ?? []
    guard let developer = input.first(where: { ($0["role"] as? String) == "developer" }) else {
        return ("", "nowhere")
    }
    let place = "input's first developer message"
    if let text = developer["content"] as? String { return (text, place) }
    let parts = (developer["content"] as? [[String: Any]]) ?? []
    return (parts.compactMap { $0["text"] as? String }.joined(), place)
}
/// A codex request's HOSTED tools — entries with a `type` and no
/// `name`, which `toolNames(codexBody:)` cannot see. Codex's web search
/// is one.
func hostedTools(codexBody b: [String: Any]) -> [[String: Any]] {
    ((b["tools"] as? [[String: Any]]) ?? []).filter { $0["name"] == nil }
}
/// Exactly one hosted tool, and it is web search with live access.
func liveWebSearch(codexBody b: [String: Any]) -> Bool {
    let hosted = hostedTools(codexBody: b)
    return hosted.count == 1 && hosted[0]["type"] as? String == "web_search"
        && hosted[0]["external_web_access"] as? Bool == true
}
func toolNames(claudeBody b: [String: Any]) -> [String] {
    ((b["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
}
/// Every tool_result block a Messages request carries.
func toolResults(claudeBody b: [String: Any]) -> [(id: String, text: String, isError: Bool)] {
    var found: [(id: String, text: String, isError: Bool)] = []
    for message in (b["messages"] as? [[String: Any]]) ?? [] {
        for block in (message["content"] as? [[String: Any]]) ?? [] where block["type"] as? String == "tool_result" {
            let content = block["content"]
            let text = (content as? String)
                ?? ((content as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: " ")
            found.append(((block["tool_use_id"] as? String) ?? "", text, (block["is_error"] as? Bool) ?? false))
        }
    }
    return found
}
/// Kimi's print-mode stdout (OpenAI-shaped, the record shapes
/// KimiEventParsing.swift documents): each `FetchURL` call's url, and
/// whether its result says the fetch failed or was refused.
func kimiFetches(_ out: String) -> [(url: String, failed: Bool)] {
    var urlById: [String: String] = [:]
    var fetches: [(url: String, failed: Bool)] = []
    for line in out.split(separator: "\n") {
        let o = object(String(line))
        if o["role"] as? String == "assistant", let calls = o["tool_calls"] as? [[String: Any]] {
            for call in calls {
                let function = call["function"] as? [String: Any]
                guard function?["name"] as? String == "FetchURL", let id = call["id"] as? String else { continue }
                urlById[id] = object(function?["arguments"] as? String ?? "")["url"] as? String ?? ""
            }
        } else if o["role"] as? String == "tool", let id = o["tool_call_id"] as? String,
                  let url = urlById[id] {
            let text: String
            if let s = o["content"] as? String {
                text = s
            } else {
                text = ((o["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined()
            }
            fetches.append((url, text.contains("Failed to fetch") || text.contains("Refusing to fetch")))
        }
    }
    return fetches
}
/// The live kimi lookup's verdict: a lookup ran, nothing was refused, the
/// page asked for did not fail, and where pages were fetched one came
/// back. A page the model guessed on the way may 404 — that is the web,
/// not Chat only — but a turn whose every fetch failed is no lookup,
/// however the model spelled the page.
func kimiLookupOK(fetches: [(url: String, failed: Bool)], asked: [String], refused: Bool, fetched: Bool) -> Bool {
    fetched && !refused
        && !fetches.contains { asked.contains($0.url) && $0.failed }
        && (fetches.isEmpty || fetches.contains { !$0.failed })
}

func toolNames(kimiBody b: [String: Any]) -> [String] {
    ((b["tools"] as? [[String: Any]]) ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
}
func systemText(claudeBody b: [String: Any]) -> String {
    if let s = b["system"] as? String { return s }
    if let parts = b["system"] as? [[String: Any]] {
        return parts.compactMap { $0["text"] as? String }.joined()
    }
    return ""
}
func bodyBytes(_ b: [String: Any]) -> Int {
    (try? JSONSerialization.data(withJSONObject: b))?.count ?? 0
}
/// A JSON value's size as it travels: serialised alone, as in the body.
func jsonBytes(_ v: Any) -> Int {
    ((try? JSONSerialization.data(withJSONObject: [v]))?.count ?? 2) - 2
}
/// The parts a request is made of, each with its size: every top-level key,
/// and every content block of every message with the opening of its text.
/// A failed size check prints these, so the part that grew is named.
func requestParts(_ b: [String: Any]) -> [String] {
    var out: [String] = []
    for key in b.keys.sorted() where key != "messages" {
        if key == "tools", let tools = b[key] as? [Any] {
            out.append("tools: \(tools.count) (\(jsonBytes(tools)) bytes)")
        } else if let value = b[key] {
            out.append("\(key): \(jsonBytes(value)) bytes")
        }
    }
    for (i, raw) in ((b["messages"] as? [Any]) ?? []).enumerated() {
        let message = raw as? [String: Any] ?? [:]
        let role = message["role"] as? String ?? "?"
        let blocks = (message["content"] as? [[String: Any]])
            ?? (message["content"] as? String).map { [["type": "text", "text": $0]] } ?? []
        for block in blocks {
            var part = "messages[\(i)] \(role) · \(block["type"] as? String ?? "?") \(jsonBytes(block)) bytes"
            if let text = block["text"] as? String {
                let opening = String(text.prefix(160)).replacingOccurrences(of: "\n", with: "⏎")
                part += ": «\(opening)\(text.count > 160 ? "…" : "")»"
            }
            out.append(part)
        }
    }
    return out
}
/// Writes a request a size check failed on, whole, into the run's
/// temporary folder (TMPDIR: a runner that hands the run a folder of its
/// own keeps the file past the run; by hand, the user's temporary folder),
/// and answers where.
func keepRequest(_ b: [String: Any], as name: String) -> URL? {
    let folder = URL(fileURLWithPath: env["TMPDIR"] ?? NSTemporaryDirectory(), isDirectory: true)
    let file = folder.appendingPathComponent("sipai-chatonly-\(name)-\(UUID().uuidString.prefix(6)).json")
    guard let data = try? JSONSerialization.data(withJSONObject: b, options: [.prettyPrinted, .sortedKeys]),
          (try? data.write(to: file)) != nil
    else { return nil }
    return file
}

let persona = ChatOnlyPersona.text
let personaMarker = "helpful, knowledgeable assistant"

// ====================================================================
print("1. ARGV RULES — ChatOnlyArgv / ChatOnlyPersona / ChatOnlyMode")

var chat = AgentLaunchOptions()
chat.chatOnly = true
var plain = AgentLaunchOptions()

check("persona: web lookups are on, every other tool is named as off",
      persona.contains("look it up on the web") && persona.contains("no other tools")
      && persona.contains("cannot read, search or change files or run commands"))
check("persona is under 500 characters and names no agent",
      persona.count < 500
      && !persona.lowercased().contains("claude") && !persona.lowercased().contains("codex")
      && !persona.lowercased().contains("kimi"), "\(persona.count) chars")

let claudeArgv = ChatOnlyArgv.claude(options: chat, snapshotFlagListed: true)
let webTools = ChatOnlyArgv.claudeWebTools.joined(separator: ",")
check("claude: the kept built-ins are exactly the two web lookups — nothing that touches files or runs commands",
      ChatOnlyArgv.claudeWebTools == ["WebSearch", "WebFetch"])
check("claude: the exact list, in order — the web tools named AND pre-approved",
      claudeArgv == ["--tools", webTools, "--allowedTools", webTools,
                     "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}",
                     "--system-prompt", persona, "--system-prompt-snapshot", "off"],
      claudeArgv.joined(separator: " ").prefix(120).description)
check("claude: every variadic flag is followed by a `-` token",
      ChatOnlyArgv.variadicFlagsAreClosed(claudeArgv))
check("claude: the snapshot flag rides a Default turn too, when listed",
      ChatOnlyArgv.claude(options: plain, snapshotFlagListed: true) == ["--system-prompt-snapshot", "off"])
check("claude: nothing on a Default turn when the help does not list it",
      ChatOnlyArgv.claude(options: plain, snapshotFlagListed: false).isEmpty)
check("claude: Chat only without the listed snapshot flag drops that pair alone",
      ChatOnlyArgv.claude(options: chat, snapshotFlagListed: false)
        == ["--tools", webTools, "--allowedTools", webTools,
            "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}",
            "--system-prompt", persona])
check("claude: `flags(for:)` drops --permission-mode under Chat only",
      { var o = chat; o.permissionMode = "plan"; return !o.flags(for: "claude_code").contains("--permission-mode") }())
check("variadicFlagsAreClosed rejects `--tools \"\" <positional>`",
      !ChatOnlyArgv.variadicFlagsAreClosed(["--tools", "", "some prompt"]))
check("variadicFlagsAreClosed rejects `--allowedTools X <positional>`",
      !ChatOnlyArgv.variadicFlagsAreClosed(["--allowedTools", "WebSearch", "some prompt"]))

let codexResumed = ChatOnlyArgv.codex(options: chat, bornPlain: true, personaFile: "/x/persona.md")
let codexFirst = ChatOnlyArgv.codex(options: chat, bornPlain: false, personaFile: "/x/persona.md")
let expectedSwitches = [
    "features.shell_tool=false", "features.unified_exec=false", "features.view_image=false",
    "features.multi_agent=false", "features.apps=false", "features.browser_use=false",
    "features.computer_use=false", "features.image_generation=false", "features.sleep_tool=false",
    "features.plugins=false", "features.skill_search=false", "features.tool_suggest=false",
    "features.goals=false", "features.memories=false", "web_search=\"live\"",
    "tools.experimental_request_user_input.enabled=false",
    "sandbox_mode=\"read-only\"", "approval_policy=\"never\"",
    "include_permissions_instructions=false", "include_collaboration_mode_instructions=false",
    "include_apps_instructions=false", "skills.include_instructions=false",
    // Readable reasoning summaries — the thoughts a Chat only turn's
    // activity line shows.
    "model_reasoning_summary=\"detailed\"",
]
func cValues(_ argv: [String]) -> [String] {
    var out: [String] = []
    var i = 0
    while i + 1 < argv.count { if argv[i] == "-c" { out.append(argv[i + 1]) }; i += 2 }
    return out
}
check("codex: every switch is a `-c` pair (exec resume takes no long flags)",
      codexResumed.count % 2 == 0 && stride(from: 0, to: codexResumed.count, by: 2).allSatisfy { codexResumed[$0] == "-c" })
check("codex: the exact switch set on a resumed turn, plus the persona file",
      cValues(codexResumed) == expectedSwitches + ["model_instructions_file=\"/x/persona.md\""])
check("codex: the BIRTH RULE — no persona file on a thread's first turn",
      cValues(codexFirst) == expectedSwitches && !codexFirst.contains { $0.contains("model_instructions_file") })
check("codex: web search stays on, LIVE — a TOP-LEVEL key, never tools.web_search",
      cValues(codexResumed).contains("web_search=\"live\"") && !cValues(codexResumed).contains { $0.hasPrefix("tools.web_search") })
check("codex: `flags(for:)` drops the sandbox preset under Chat only",
      { var o = chat; o.permissionMode = "full-access"; return !o.flags(for: "codex").contains("--dangerously-bypass-approvals-and-sandbox") }())
check("codex: the key that would take a GPT-6 model's subagent tools away is never sent — codex keeps it for the whole session (section (k))",
      !(codexFirst + codexResumed).contains { $0.contains("agents.enabled") || $0.contains("subagents") })
check("codex: nothing on a Default turn", ChatOnlyArgv.codex(options: plain, bornPlain: true, personaFile: "/x").isEmpty)
check("kimi: argv unchanged (the shape is the file and the server)",
      ChatOnlyArgv.kimi(options: chat).isEmpty && chat.flags(for: "kimi").isEmpty)

var picked = AgentLaunchOptions()
picked.permissionMode = "plan"
ChatOnlyMode.select(ChatOnlyMode.rowValue, into: &picked)
check("picking Chat only clears the permission mode", picked.chatOnly && picked.permissionMode == nil)
ChatOnlyMode.select("acceptEdits", into: &picked)
check("picking a mode row clears Chat only", !picked.chatOnly && picked.permissionMode == "acceptEdits")
ChatOnlyMode.select(nil, into: &picked)
check("picking Default clears both", !picked.chatOnly && picked.permissionMode == nil)
check("the chip's selected value is the sentinel under Chat only",
      ChatOnlyMode.selectedValue(chat) == ChatOnlyMode.rowValue && ChatOnlyMode.selectedValue(plain) == nil)

// ====================================================================
print("1b. A FAILED SIZE CHECK KEEPS THE REQUEST IT MEASURED")
// Claude's Chat only request has been seen now and then at about twice
// its size, and nothing in the run said why. A failing size check keeps
// the request and names its parts, so the next one shows what was added.
let sampleRequest: [String: Any] = [
    "model": "claude-example",
    "system": [["type": "text", "text": "You are a helpful assistant."]],
    "tools": [["name": "WebSearch"], ["name": "WebFetch"]],
    "messages": [
        ["role": "user", "content": [
            ["type": "text", "text": "<system-reminder>\nAn added note, " + String(repeating: "x", count: 400) + "</system-reminder>"],
            ["type": "text", "text": "Reply with the single word OK."]]],
    ],
]
let sampleParts = requestParts(sampleRequest)
check("the parts name every top-level key and every content block, with its size",
      sampleParts.contains { $0.hasPrefix("system: ") && $0.hasSuffix(" bytes") }
        && sampleParts.contains { $0.hasPrefix("tools: 2 (") }
        && sampleParts.contains { $0.hasPrefix("model: ") }
        && sampleParts.filter { $0.hasPrefix("messages[0] user · text ") }.count == 2,
      sampleParts.joined(separator: " | "))
check("a block's words open with its first characters, its line breaks shown",
      sampleParts.contains { $0.contains("«<system-reminder>⏎An added note, xxx") },
      sampleParts.joined(separator: " | "))
if let kept = keepRequest(sampleRequest, as: "self-test") {
    let back = (try? Data(contentsOf: kept)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    check("the whole request is kept in a file that reads back the same",
          back.map { bodyBytes($0) } == bodyBytes(sampleRequest), kept.path)
    try? fm.removeItem(at: kept)
} else {
    check("the whole request is kept in a file that reads back the same", false, "nothing written")
}

// ====================================================================
print("2. CODEX over the fake Responses provider (throwaway CODEX_HOME)")

/// The installed codex's version.
let installedCodex: String? = binary("codex").flatMap {
    run($0, ["--version"]).out.split(whereSeparator: \.isWhitespace).last.map(String.init)
}

/// The tools a request offers by name, wherever codex puts them: the
/// request's `tools`, and the `additional_tools` item of its `input` a
/// newer model takes them from — there under the group each belongs to.
/// For a thread's FIRST request: a later one also holds the earlier turns'
/// items, and codex then sends only what changed (a later item, and a
/// message naming what is "no longer available"), so every item read
/// together says what the thread was ever offered, not what this turn is.
/// A later turn is judged by what codex runs (`startsAgent`, below).
func offeredTools(codexBody b: [String: Any]) -> [String] {
    let grouped = ((b["input"] as? [[String: Any]]) ?? []).filter { $0["type"] as? String == "additional_tools" }
        .flatMap { ($0["tools"] as? [[String: Any]]) ?? [] }
        .flatMap { group -> [String] in
            let name = (group["name"] as? String) ?? (group["type"] as? String) ?? "?"
            guard let inner = group["tools"] as? [[String: Any]] else { return [name] }
            return inner.map { "\(name).\(($0["name"] as? String) ?? "?")" }
        }
    return toolNames(codexBody: b) + grouped
}

/// Write `home`'s config: the stand-in at `port` as its provider, and
/// `model`, or none for codex's own default. Written again over a home
/// that holds a thread, it has that thread's next turn answered by another
/// stand-in — one scripted for that turn alone.
func pointCodexHome(_ home: URL, port: Int, model: String?) {
    let config = """
    model_provider = "fake"
    \(model.map { "model = \"\($0)\"" } ?? "")

    [model_providers.fake]
    name = "fake"
    base_url = "http://127.0.0.1:\(port)"
    wire_api = "responses"

    """
    try? config.write(to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
}

/// A home whose config names `model`, or none: codex's own default.
func codexHome(port: Int, model: String? = "gpt-5.5") -> URL {
    let home = runFolder
        .appendingPathComponent("sipai-chatonly-codex-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? fm.createDirectory(at: home, withIntermediateDirectories: true)
    pointCodexHome(home, port: port, model: model)
    return home
}

func threadId(_ out: String) -> String? {
    for line in out.split(separator: "\n") where line.contains("thread.started") {
        if let start = line.firstIndex(of: "{"),
           let id = object(String(line[start...]))["thread_id"] as? String { return id }
    }
    return nil
}
/// The reasoning tokens a `codex exec --json` turn reports on
/// `turn.completed.usage`; nil when no such record names the key.
func codexReasoningTokens(_ out: String) -> Int? {
    let counts = out.split(separator: "\n").filter { $0.contains("\"turn.completed\"") }
        .compactMap { (object(String($0))["usage"] as? [String: Any])?["reasoning_output_tokens"] as? Int }
    return counts.isEmpty ? nil : counts.reduce(0, +)
}

if let codex = binary("codex"), let server = FakeServer() {
    let home = codexHome(port: server.port)
    let cwd = home.appendingPathComponent("cwd", isDirectory: true)
    try? fm.createDirectory(at: cwd, withIntermediateDirectories: true)
    let personaFile = home.appendingPathComponent("persona.md")
    try? ChatOnlyPersona.ensureFile(at: personaFile)
    let e = ["CODEX_HOME": home.path]
    let base = ["exec", "--json", "--skip-git-repo-check"]

    // (a) Chat only flag set on a NEW thread: tools off, nothing lean.
    let first = run(codex, base + ChatOnlyArgv.codex(options: chat, bornPlain: false, personaFile: personaFile.path)
                    + ["one word"], cwd: cwd, environment: e)
    let firstBody = server.body(server.newest())
    let firstTools = toolNames(codexBody: firstBody)
    check("first turn: exit 0 and a thread id", first.status == 0 && threadId(first.out) != nil,
          String(first.out.prefix(160)))
    // The live thoughts check skips a turn that spent no reasoning
    // tokens, read off this key: a key codex renames must fail here,
    // not turn that live check into a skip for good.
    check("first turn: turn.completed.usage names reasoning_output_tokens (the live thoughts check reads it)",
          codexReasoningTokens(first.out) != nil,
          String(first.out.split(separator: "\n").last { $0.contains("turn.completed") } ?? "no turn.completed"))
    check("first turn: none of exec_command / write_stdin / view_image / computer-use",
          !firstTools.contains { ["exec_command", "write_stdin", "view_image"].contains($0) || $0.contains("computer") },
          firstTools.joined(separator: ","))
    check("first turn: under a CLEAN home the only NAMED tool left is [\"apply_patch\"]",
          firstTools == ["apply_patch"], firstTools.joined(separator: ","))
    check("first turn: the hosted web search rides along, live (one {type: web_search, external_web_access: true})",
          liveWebSearch(codexBody: firstBody), String(describing: hostedTools(codexBody: firstBody)))
    // A switch codex does not know is no switch. An older codex names such
    // a key in a warning item and runs on; one from 0.175 refuses the turn,
    // and takes a feature's key from a fixed list whether or not it still
    // has the feature. So its own list of features is asked: a name of OURS
    // missing from it is a switch codex renamed, and the tool it was meant
    // to turn off is back on under a chip saying Chat only.
    let listing = run(codex, ["features", "list"], environment: e).out
    let stages = Dictionary(listing.split(separator: "\n").compactMap { line -> (String, String)? in
        let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard words.count >= 3, let name = words.first else { return nil }
        return (name, words.dropFirst().dropLast().joined(separator: " "))
    }, uniquingKeysWith: { a, _ in a })
    let switched = expectedSwitches.filter { $0.hasPrefix("features.") }
        .map { String($0.dropFirst("features.".count).prefix { $0 != "=" }) }
    check("first turn: codex recognises every Chat only switch (its own list has each feature, and no 'unrecognized configuration settings' warning)",
          !stages.isEmpty && switched.allSatisfy { stages[$0] != nil }
            && !first.out.lowercased().contains("unrecognized configuration settings"),
          "not listed: \(switched.filter { stages[$0] == nil })")
    note("features this codex has since removed, whose switch does nothing: \(switched.filter { stages[$0] == "removed" })")
    let firstInstructions = instructions(codexBody: firstBody)
    check("first turn: the instructions are codex's own (≥ 20,000 chars) — born plain",
          firstInstructions.text.count >= 20_000,
          "\(firstInstructions.text.count) chars, at \(firstInstructions.place)")
    check("first turn: tools off shrinks the request (≤ 30 KB against ~40 KB default)",
          bodyBytes(firstBody) <= 30_000, "\(bodyBytes(firstBody)) bytes")

    // (c) The birth sequence: default → lean resume → default resume.
    if let tid = threadId(first.out) {
        server.clear()
        let lean = run(codex, ["exec", "resume", "--json", "--skip-git-repo-check"]
                       + ChatOnlyArgv.codex(options: chat, bornPlain: true, personaFile: personaFile.path)
                       + [tid, "two"], cwd: cwd, environment: e)
        let leanBody = server.body(server.newest())
        let leanInstructions = instructions(codexBody: leanBody)
        check("lean resume: exit 0 on the same thread", lean.status == 0 && threadId(lean.out) == tid)
        check("lean resume: the persona IS the instructions",
              leanInstructions.text.contains(personaMarker) && leanInstructions.text.count < 600,
              "\(leanInstructions.text.count) chars, at \(leanInstructions.place)")
        check("lean resume: tools still [\"apply_patch\"]", toolNames(codexBody: leanBody) == ["apply_patch"])
        check("lean resume: web search still live", liveWebSearch(codexBody: leanBody),
              String(describing: hostedTools(codexBody: leanBody)))
        check("lean resume: the request is small (≤ 8 KB)", bodyBytes(leanBody) <= 8_000, "\(bodyBytes(leanBody)) bytes")
        server.clear()
        let back = run(codex, ["exec", "resume", "--json", "--skip-git-repo-check", tid, "three"],
                       cwd: cwd, environment: e)
        let backBody = server.body(server.newest())
        let backInstructions = instructions(codexBody: backBody)
        check("default resume after a lean one: the full instructions are back (≥ 20,000 chars)",
              back.status == 0 && backInstructions.text.count >= 20_000,
              "\(backInstructions.text.count) chars, at \(backInstructions.place)")
        check("default resume: the tools are back",
              toolNames(codexBody: backBody).contains("exec_command"), toolNames(codexBody: backBody).joined(separator: ","))
        // The rollout's birth record.
        let rollouts = ((try? fm.subpathsOfDirectory(atPath: home.appendingPathComponent("sessions").path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") && $0.contains(tid) }
        if let rel = rollouts.first {
            let meta = lines(of: home.appendingPathComponent("sessions/" + rel)).first.map(object) ?? [:]
            let payload = (meta["payload"] as? [String: Any]) ?? [:]
            let birth = (payload["base_instructions"] as? [String: Any]) ?? [:]
            let provenance = (birth["provenance"] as? [String: Any]) ?? [:]
            check("rollout: session_meta.base_instructions.provenance.type == \"model\" (never \"custom\")",
                  provenance["type"] as? String == "model", String(describing: provenance))
        } else {
            check("rollout for the thread found", false, home.path)
        }
    }

    // (d) A lean FIRST turn is refused by the argv rule, never by codex.
    check("a lean first turn is refused by the ARGV RULE (codex would accept it and pin the persona)",
          !ChatOnlyArgv.codex(options: chat, bornPlain: false, personaFile: personaFile.path)
            .contains { $0.contains("model_instructions_file") })

    // (g) An unknown `-c` key: an older codex ignores it and runs the turn,
    // one from 0.175 refuses the turn before it starts. Either way the
    // row is offered only where the installed codex NAMES the features it
    // switches off, and every key SipAI sends must be one codex takes —
    // each turn above is the check of that.
    server.clear()
    let unknown = run(codex, base + ["-c", "features.no_such=false", "-c", "no_such_top=1", "-c", "tools.x.enabled=false", "one"],
                      cwd: cwd, environment: e)
    if ChatOnlyAvailability.versionAtLeast(installedCodex, "0.175.0") {
        check("an unknown -c key fails the turn before anything is sent, naming the key — so a switch codex does not take would stop every Chat only message",
              unknown.status != 0 && unknown.out.contains("features.no_such") && server.requests().isEmpty,
              String(unknown.out.prefix(200)))
    } else {
        check("unknown -c keys: codex runs the turn anyway (exit 0, a thread) — no refusal to lean on",
              unknown.status == 0 && threadId(unknown.out) != nil, String(unknown.out.prefix(200)))
    }

    // (i) Codex's own default model. A newer one brings its own version of
    // the subagent tools, which the feature switch leaves in place (section
    // (k) holds why nothing else is sent), and takes every other tool
    // inside a script tool, `exec`.
    let defaultHome = codexHome(port: server.port, model: nil)
    let de = ["CODEX_HOME": defaultHome.path]
    func isSubagentTool(_ name: String) -> Bool {
        name.hasPrefix("collaboration.") || name.hasSuffix("spawn_agent") || name.hasSuffix("list_agent_models")
    }
    let chatArgs = ChatOnlyArgv.codex(options: chat, bornPlain: false, personaFile: personaFile.path)
    server.clear()
    let onDefault = run(codex, base + chatArgs + ["one word"], cwd: cwd, environment: de)
    let defaultBody = server.body(server.newest())
    let defaultModel = (defaultBody["model"] as? String) ?? "?"
    let defaultTools = offeredTools(codexBody: defaultBody)
    check("codex's own default model (\(defaultModel)): no command, no file to read in a Chat only message",
          onDefault.status == 0 && !defaultTools.isEmpty
            && !defaultTools.contains {
                $0.hasSuffix("exec_command") || $0.hasSuffix("write_stdin")
                    || $0.hasSuffix("view_image") || $0.contains("computer")
            }, defaultTools.joined(separator: ","))
    let ownSubagentTools = defaultTools.filter(isSubagentTool)
    note(ownSubagentTools.isEmpty ? "\(defaultModel) brings no subagent tools of its own"
                                  : "\(defaultModel) keeps its own subagent tools: \(ownSubagentTools.joined(separator: ", "))")
    // …and what its script tool reaches: nothing that reads a file or runs
    // a command, and the one tool that edits is refused.
    if defaultTools.contains(where: { $0 == "exec" || $0.hasSuffix(".exec") }) {
        func scripted(_ input: String) -> (out: String, cwd: URL)? {
            let call: [String: Any] = ["type": "custom_tool_call", "name": "exec", "call_id": "call_harness_2", "id": "ctc_harness_2",
                                       "input": input]
            guard let fake = FakeServer(script: call) else { return nil }
            defer { fake.stop() }
            let home = codexHome(port: fake.port, model: nil)
            defer { try? fm.removeItem(at: home) }
            let folder = runFolder.appendingPathComponent("sipai-chatonly-exec-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = run(codex, base + chatArgs + ["go"], cwd: folder, environment: ["CODEX_HOME": home.path])
            let outputs = fake.requests().flatMap { (fake.body($0)["input"] as? [[String: Any]]) ?? [] }
                .filter { $0["type"] as? String == "custom_tool_call_output" }
            let text = outputs.last.map { output -> String in
                (output["output"] as? String)
                    ?? ((output["output"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            }
            return (text ?? "", folder)
        }
        let known: Set<String> = ["apply_patch", "clock__curr_time", "list_mcp_resource_templates", "list_mcp_resources", "read_mcp_resource"]
        let listed = scripted("text('NAMES ' + JSON.stringify(ALL_TOOLS.map(t => t.name)))")
        let names = (listed?.out.range(of: "NAMES ").map { String(listed?.out[$0.upperBound...] ?? "") })
            .flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String] } ?? []
        check("…its script tool reaches an edit, a clock and the user's own MCP resources, and nothing else (a tool codex adds there fails HERE)",
              !names.isEmpty && Set(names).isSubset(of: known), names.isEmpty ? String((listed?.out ?? "").prefix(200)) : names.joined(separator: ","))
        let wrote = scripted("try { text(await tools.apply_patch('*** Begin Patch\\n*** Add File: from-exec.txt\\n+hi\\n*** End Patch\\n')) } catch (e) { text('REFUSED ' + e) }")
        check("…and the edit is refused, with nothing written",
              (wrote?.out ?? "").contains("rejected")
                && wrote.map { !fm.fileExists(atPath: $0.cwd.appendingPathComponent("from-exec.txt").path) } == true,
              String((wrote?.out ?? "").prefix(200)))
        for folder in [listed?.cwd, wrote?.cwd].compactMap({ $0 }) { try? fm.removeItem(at: folder) }
    } else {
        note("\(defaultModel) has no script tool")
    }
    try? fm.removeItem(at: defaultHome)

    // (k) The subagent tools a newer model brings stay in Chat only, for
    // what taking them away would cost: codex keeps that choice for the
    // THREAD, so one Chat only message would leave every later agent turn of
    // the session without subagents, in codex's own terminal too. Judged by
    // what codex RUNS — the stand-in asks to start an agent, as a model
    // offered the tools could. And what an agent started by a Chat only
    // message can do is what the message can: no command, nothing that reads
    // a file, its edits refused.
    if !ownSubagentTools.isEmpty {
        let spawn: [String: Any] = [
            "type": "function_call", "namespace": "collaboration", "name": "spawn_agent", "call_id": "call_harness_3",
            "arguments": "{\"task_name\":\"sub_one\",\"message\":\"say ok\",\"fork_turns\":\"none\"}",
        ]
        /// A thread begun by an ordinary message on codex's own default
        /// model, in a home of its own.
        func agentThread() -> (home: URL, folder: URL, id: String)? {
            let home = codexHome(port: server.port, model: nil)
            let folder = home.appendingPathComponent("cwd", isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let born = run(codex, base + ["one"], cwd: folder, environment: ["CODEX_HOME": home.path])
            guard let id = threadId(born.out) else { return nil }
            return (home, folder, id)
        }
        /// A resumed turn on `thread`, answered by `fake`.
        func resume(_ thread: (home: URL, folder: URL, id: String), _ switches: [String], by fake: FakeServer) {
            pointCodexHome(thread.home, port: fake.port, model: nil)
            _ = run(codex, ["exec", "resume", "--json", "--skip-git-repo-check"] + switches + [thread.id, "go"],
                    cwd: thread.folder, environment: ["CODEX_HOME": thread.home.path])
        }
        /// Whether a resumed turn whose model asks to start an agent starts
        /// one — codex answers the call with the new agent's task name — or
        /// nil when codex answered no call at all.
        func startsAgent(_ thread: (home: URL, folder: URL, id: String), _ switches: [String]) -> Bool? {
            guard let asking = FakeServer(script: spawn) else { return nil }
            defer { asking.stop() }
            resume(thread, switches, by: asking)
            let answers = asking.requests().flatMap { (asking.body($0)["input"] as? [[String: Any]]) ?? [] }
                .filter { $0["type"] as? String == "function_call_output" }
                .map { ($0["output"] as? String) ?? String(describing: $0["output"] ?? "") }
            return answers.isEmpty ? nil : answers.contains { $0.contains("task_name") }
        }
        let inChatOnly = ChatOnlyArgv.codex(options: chat, bornPlain: true, personaFile: personaFile.path)
        if let thread = agentThread(), let switched = agentThread() {
            resume(thread, inChatOnly, by: server)
            let after = startsAgent(thread, [])
            check("after a Chat only message the session's next agent turn can still start an agent",
                  after == true, after == true ? "" : after == nil ? "codex answered no call" : "the call is refused")
            // The tripwire for the day the switch can be used.
            if ChatOnlyAvailability.versionAtLeast(installedCodex, "0.175.0") {
                resume(switched, inChatOnly + ["-c", "agents.enabled=false"], by: server)
                let without = startsAgent(switched, [])
                check("…where agents.enabled=false on that message would have left it none (a codex that no longer keeps the choice fails HERE: the switch can then ride a Chat only message)",
                      without == false, without == false ? "" : without == nil ? "codex answered no call" : "the agent started")
            }
            for home in [thread.home, switched.home] { try? fm.removeItem(at: home) }
        } else {
            check("a thread on codex's own default model, to resume", false)
        }
        // The agent's own turn: its one user message is codex's account of
        // its surroundings, which is what its script is keyed on.
        let reach = "text('NAMES ' + JSON.stringify(ALL_TOOLS.map(t => t.name))); "
            + "try { text(await tools.apply_patch('*** Begin Patch\\n*** Add File: from-agent.txt\\n+hi\\n*** End Patch\\n')) } "
            + "catch (e) { text('REFUSED ' + e) }"
        let turns: [[String: Any]] = [
            ["marker": "START-ONE", "steps": [
                ["function_call": ["namespace": "collaboration", "name": "spawn_agent",
                                   "arguments": ["task_name": "sub_one", "message": "go", "fork_turns": "none"]]],
                ["function_call": ["namespace": "collaboration", "name": "wait_agent", "arguments": ["timeout_ms": 20_000]]],
                ["text": "done"],
            ]],
            ["marker": "<environment_context>", "steps": [["custom_tool_call": ["name": "exec", "input": reach]], ["text": "ok"]]],
        ]
        if let acting = FakeServer(responsesScript: turns) {
            let home = codexHome(port: acting.port, model: nil)
            let folder = home.appendingPathComponent("cwd", isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = run(codex, base + chatArgs + ["START-ONE go"], cwd: folder, environment: ["CODEX_HOME": home.path])
            let answers = acting.requests().flatMap { (acting.body($0)["input"] as? [[String: Any]]) ?? [] }
                .filter { $0["type"] as? String == "custom_tool_call_output" }
                .map { output -> String in
                    (output["output"] as? String)
                        ?? ((output["output"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
                }
            let said = answers.first { $0.contains("NAMES ") } ?? ""
            check("an agent a Chat only message starts has no command and nothing that reads a file, and its edit is refused",
                  !said.isEmpty && !["exec_command", "write_stdin", "view_image"].contains { said.contains("\"\($0)\"") }
                    && said.contains("rejected") && !fm.fileExists(atPath: folder.appendingPathComponent("from-agent.txt").path),
                  said.isEmpty ? "the agent never ran its script" : String(said.prefix(300)))
            acting.stop()
            try? fm.removeItem(at: home)
        }
    }

    // (j) A resumed thread keeps the model and the effort its last turn ran
    // unless the command names others (from 0.178; an older codex went back
    // to the config's): what the chips show on Default is named.
    let firstRun = run(codex, base + ["-m", defaultModel, "-c", "model_reasoning_effort=high", "one"], cwd: cwd, environment: e)
    if let tid = threadId(firstRun.out), defaultModel != "gpt-5.5" {
        func resumed(_ named: AgentLaunchOptions) -> String {
            server.clear()
            _ = run(codex, ["exec", "resume", "--json", "--skip-git-repo-check"] + named.flags(for: "codex")
                    + ChatOnlyArgv.codex(options: named, bornPlain: true, personaFile: personaFile.path)
                    + [tid, "again"], cwd: cwd, environment: e)
            // The turn's own request is the last: codex first has the old
            // model sum the conversation up when the two differ.
            let body = server.body(server.newest())
            return "\((body["model"] as? String) ?? "-")/\(((body["reasoning"] as? [String: Any])?["effort"] as? String) ?? "-")"
        }
        let unnamed = resumed(chat)
        note("control: a resumed Chat only message that names nothing runs \(unnamed) — the thread's last turn ran \(defaultModel)/high, the config names gpt-5.5")
        var named = chat
        named.model = "gpt-5.5"
        named.effort = "low"
        let ran = resumed(named)
        check("a resumed Chat only message runs the model and the effort it names, whatever the thread's last turn ran",
              ran == "gpt-5.5/low", ran)
    } else {
        skip("a resumed thread's model", "codex's own default model is the config's")
    }
    // In the tool's own folder alone: another account's has a config of its
    // own, which the catalog does not read. Named from this one, a model
    // that differs is a switch — codex has the old model sum the
    // conversation up first, as above — at every move between Chat only and
    // another mode, whose turns run what codex answers for their own folder.
    check("runner: a resumed codex exec names the model and the effort the chips show on Default, in the tool's own folder alone",
          source("SipAI/Models/AgentRunner.swift").contains("let stated = resuming && home.isOwn ? CodexCatalog.shared.stating(options, folder: cwd.path) : options\n        args.append(contentsOf: stated.flags(for: agentKey))")
            && source("SipAI/Models/CodexCatalog+Stated.swift").contains("folderModel: turnDefaultModel(forFolder: folder),"))
    check("…and never the effort that keeps a task going by itself on a Chat only message, whoever named it: left off the command, codex would repeat the thread's last",
          source("SipAI/Models/CodexCatalog+Stated.swift").contains("func asked(_ level: String?) -> String? { options.chatOnly && level == \"persistent\" ? nil : level }")
            && source("SipAI/Models/CodexCatalog+Stated.swift").contains("model: options.model, effort: asked(options.effort),")
            && source("SipAI/Models/CodexCatalog+Stated.swift").contains("folderEffort: asked(configuredEffort(forFolder: folder)),"))
    server.stop()

    // (b) apply_patch under read-only/never is REFUSED and writes nothing.
    let patch: [String: Any] = [
        "type": "custom_tool_call", "name": "apply_patch", "call_id": "call_harness_1", "id": "ctc_harness_1",
        "input": "*** Begin Patch\n*** Add File: hello-from-harness.txt\n+hi\n*** End Patch\n",
    ]
    if let scripted = FakeServer(script: patch) {
        let home2 = codexHome(port: scripted.port)
        let cwd2 = home2.appendingPathComponent("cwd", isDirectory: true)
        try? fm.createDirectory(at: cwd2, withIntermediateDirectories: true)
        let r = run(codex, base + ChatOnlyArgv.codex(options: chat, bornPlain: false, personaFile: personaFile.path)
                    + ["add a file"], cwd: cwd2, environment: ["CODEX_HOME": home2.path])
        let outputs = scripted.requests().flatMap { req -> [[String: Any]] in
            ((scripted.body(req)["input"] as? [[String: Any]]) ?? [])
                .filter { ($0["type"] as? String)?.hasSuffix("tool_call_output") == true }
        }
        let refusal = (outputs.first?["output"] as? String) ?? ""
        check("apply_patch emitted by the provider: codex sent the call back REFUSED",
              r.status == 0 && !outputs.isEmpty
              && (refusal.lowercased().contains("rejected") || refusal.lowercased().contains("aborted")),
              refusal.isEmpty ? String(r.out.prefix(200)) : refusal)
        check("apply_patch: nothing was written",
              !fm.fileExists(atPath: cwd2.appendingPathComponent("hello-from-harness.txt").path))
        scripted.stop()
        try? fm.removeItem(at: home2)
    } else {
        skip("apply_patch refusal", "the fake server did not start")
    }

    // (e) A web search reads the same live and on reopen. The provider
    // emits one `web_search_call` per action codex has; the live feed
    // (`exec --json`) spells each call's `query`, and the rollout keeps
    // only the `action` — which the reader must spell the same way, or
    // the row is dropped on reopen.
    let searches: [(action: [String: Any], line: String)] = [
        (["type": "search", "query": "latest stable Python release"], "latest stable Python release"),
        (["type": "open_page", "url": "https://www.python.org/downloads/"], "https://www.python.org/downloads/"),
        (["type": "find_in_page", "url": "https://www.python.org/downloads/", "pattern": "3.14"],
         "'3.14' in https://www.python.org/downloads/"),
    ]
    for (action, line) in searches {
        let kind = (action["type"] as? String) ?? "?"
        let call: [String: Any] = ["type": "web_search_call", "id": "ws_harness_\(kind)", "status": "completed", "action": action]
        guard let scripted = FakeServer(script: call) else { skip("web search \(kind)", "the fake server did not start"); continue }
        let home3 = codexHome(port: scripted.port)
        let cwd3 = home3.appendingPathComponent("cwd", isDirectory: true)
        try? fm.createDirectory(at: cwd3, withIntermediateDirectories: true)
        let r = run(codex, base + ChatOnlyArgv.codex(options: chat, bornPlain: false, personaFile: personaFile.path)
                    + ["what is new"], cwd: cwd3, environment: ["CODEX_HOME": home3.path])
        scripted.stop()
        var liveLine: String? = nil
        for raw in r.out.split(separator: "\n") {
            for event in CodexEventParser.parse(line: String(raw), fallbackCwd: cwd3).events {
                if case .toolUse(_, let name, let input) = event.kind, name == "web_search" {
                    liveLine = input["query"] as? String
                }
            }
        }
        check("web search (\(kind)): the live row reads \"\(line.prefix(40))\"", liveLine == line, liveLine ?? "no row")
        let rollout = threadId(r.out).flatMap { tid in
            ((try? fm.subpathsOfDirectory(atPath: home3.appendingPathComponent("sessions").path)) ?? [])
                .first { $0.hasSuffix(".jsonl") && $0.contains(tid) }
                .map { home3.appendingPathComponent("sessions/" + $0) }
        }
        var reopened: String? = nil
        for item in rollout.map({ CodexSessionScanner.readHistory(of: $0, root: home3.appendingPathComponent("sessions")) }) ?? [] {
            if case .toolUse(_, let name, let input) = item.kind, name == "web_search_call" {
                reopened = input["command"] as? String
            }
        }
        check("web search (\(kind)): the REOPENED row reads the same", reopened == line, reopened ?? "row dropped")
        try? fm.removeItem(at: home3)
    }

    // (h) An image turn as SipAI sends one — the marker in the text, `-i`
    // after the prompt — read back through the REAL reader. Codex wraps
    // the image in text blocks of its own; read as words they would put
    // a temp path in the bubble and in the session's title, and the
    // Chat only record and the branch pencil (which match the user's
    // words) would never find the turn.
    if let imageServer = FakeServer() {
        let home4 = codexHome(port: imageServer.port)
        let cwd4 = home4.appendingPathComponent("cwd", isDirectory: true)
        try? fm.createDirectory(at: cwd4, withIntermediateDirectories: true)
        let picture = home4.appendingPathComponent("pic.png")
        try? Data(base64Encoded: onePixelPNG)?.write(to: picture)
        let words = "What is in this picture?"
        let r = run(codex, base + ChatOnlyArgv.codex(options: chat, bornPlain: false, personaFile: personaFile.path)
                    + ChatOnlyImages.codexTrailingArgs(resuming: false, sessionId: nil,
                                                       text: AttachmentInline.imageMarker(name: "pic.png") + "\n\n" + words,
                                                       imageFiles: [picture.path]),
                    cwd: cwd4, environment: ["CODEX_HOME": home4.path])
        imageServer.stop()
        let sessions4 = home4.appendingPathComponent("sessions")
        let rollout = threadId(r.out).flatMap { tid in
            ((try? fm.subpathsOfDirectory(atPath: sessions4.path)) ?? [])
                .first { $0.hasSuffix(".jsonl") && $0.contains(tid) }
                .map { sessions4.appendingPathComponent($0) }
        }
        let raw = rollout.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        check("codex image turn: codex wraps the image in text blocks of its own (the measured shape)",
              r.status == 0 && raw.contains("<image name=[Image #1]") && raw.contains("\"</image>\""),
              "exit \(r.status)")
        let rows = rollout.map { userRows(CodexSessionScanner.readHistory(of: $0, root: sessions4)) } ?? []
        check("codex image turn: the reopened row is the user's words — codex's wrapper is gone",
              rows.map(\.0) == [words], rows.map(\.0).description)
        check("codex image turn: …and it names the image on its paperclip line",
              rows.first?.1 == ["pic.png"], String(describing: rows.first?.1))
        try? fm.removeItem(at: home4)
    } else {
        skip("codex image turn", "the fake server did not start")
    }
    try? fm.removeItem(at: home)
} else {
    skip("codex over the fake provider", binary("codex") == nil ? "codex is not installed" : "the fake server did not start")
}

// ====================================================================
print("3. CLAUDE over the fake Messages endpoint (throwaway CLAUDE_CONFIG_DIR)")

func sessionId(_ out: String) -> String? {
    for line in out.split(separator: "\n") where line.contains("\"type\":\"system\"") {
        if let start = line.firstIndex(of: "{"),
           let id = object(String(line[start...]))["session_id"] as? String { return id }
    }
    return nil
}
func initTools(_ out: String) -> [String]? {
    for line in out.split(separator: "\n") where line.contains("\"subtype\":\"init\"") {
        if let start = line.firstIndex(of: "{") {
            return object(String(line[start...]))["tools"] as? [String]
        }
    }
    return nil
}

if let claude = binary("claude_code"), let server = FakeServer() {
    let home = runFolder
        .appendingPathComponent("sipai-chatonly-claude-\(UUID().uuidString.prefix(8))", isDirectory: true)
    let cfg = home.appendingPathComponent("cfg", isDirectory: true)
    let cwd = home.appendingPathComponent("cwd", isDirectory: true)
    try? fm.createDirectory(at: cfg, withIntermediateDirectories: true)
    try? fm.createDirectory(at: cwd, withIntermediateDirectories: true)
    let marker = "CLAUDEMD-MARKER-\(UUID().uuidString.prefix(6))"
    try? "# project notes\n\(marker)\n".write(to: cwd.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
    let e = ["CLAUDE_CONFIG_DIR": cfg.path,
             "ANTHROPIC_BASE_URL": "http://127.0.0.1:\(server.port)",
             "ANTHROPIC_API_KEY": "sk-ant-harness-junk"]
    let base = ["-p"]
    let tail = ["--output-format", "stream-json", "--verbose"]

    // The exact argv the runner builds: prompt, the stream flags, then
    // the Chat only list — and no --resume on a new session.
    let first = run(claude, base + ["Reply with the single word OK."] + tail
                    + ChatOnlyArgv.claude(options: chat, snapshotFlagListed: true), cwd: cwd, environment: e)
    let body = server.body(server.newest())
    let system = systemText(claudeBody: body)
    check("first turn: exit 0 with a session id", first.status == 0 && sessionId(first.out) != nil,
          String(first.out.prefix(200)))
    check("system.init reports exactly the two web tools",
          initTools(first.out).map(Set.init) == Set(ChatOnlyArgv.claudeWebTools), String(describing: initTools(first.out)))
    // With tool search on — claude turns it on by default behind a custom
    // ANTHROPIC_BASE_URL, and this stand-in is one — claude adds
    // `DeferredToolPlaceholder`: an empty-schema tool, itself deferred,
    // "never call this tool". No tool-search tool rides with it, so nothing
    // deferred can be loaded; the two web tools stay inline. A request
    // without the placeholder passes too.
    let requestTools = (body["tools"] as? [[String: Any]]) ?? []
    let requestWebTools = requestTools.filter { ChatOnlyArgv.claudeWebTools.contains($0["name"] as? String ?? "") }
    let otherTools = requestTools.filter { !ChatOnlyArgv.claudeWebTools.contains($0["name"] as? String ?? "") }
    let placeholderOnly = otherTools.count <= 1 && otherTools.allSatisfy { tool in
        tool["name"] as? String == "DeferredToolPlaceholder"
            && tool["defer_loading"] as? Bool == true
            && (((tool["input_schema"] as? [String: Any])?["properties"] as? [String: Any]) ?? [:]).isEmpty
    }
    check("the request carries the two web tools, inline, and nothing else but claude's deferred, schema-less placeholder",
          Set(requestWebTools.compactMap { $0["name"] as? String }) == Set(ChatOnlyArgv.claudeWebTools)
          && requestWebTools.count == 2 && requestWebTools.allSatisfy { $0["defer_loading"] == nil }
          && placeholderOnly,
          toolNames(claudeBody: body).joined(separator: ","))
    // The persona plus claude's own billing-header line (~140 chars) —
    // nothing of claude's ~28 KB agent prompt.
    check("the system prompt is the persona (plus claude's header line: ≤ persona + 200 chars)",
          system.count <= persona.count + 200 && system.contains(personaMarker), "\(system.count) chars")
    let messagesText = (try? JSONSerialization.data(withJSONObject: body["messages"] ?? [])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    check("CLAUDE.md rides in the MESSAGES, not the system prompt",
          messagesText.contains(marker) && !system.contains(marker))
    let requestIsSmall = bodyBytes(body) <= 6_000
    check("the whole request is small (≤ 6 KB)", requestIsSmall, "\(bodyBytes(body)) bytes")
    if !requestIsSmall {
        if let kept = keepRequest(body, as: "claude-first-turn") { note("the request is kept at \(kept.path)") }
        for part in requestParts(body) { note("  " + part) }
    }
    check("--system-prompt-snapshot off is accepted (the turn produced a result)",
          first.out.contains("\"type\":\"result\""))

    // The snapshot trap, measured: a session whose transcript holds a
    // recorded prompt snapshot sends the RECORD on resume unless the
    // flag says off — the persona is silently ignored.
    if let sid = sessionId(first.out) {
        server.clear()
        // A Default turn WITHOUT the flag records a snapshot (if this
        // claude records them at all).
        let plainTurn = run(claude, base + ["two"] + tail + ["--resume", sid], cwd: cwd, environment: e)
        check("default resume without the flag: exit 0", plainTurn.status == 0)
        let transcript = ((try? fm.subpathsOfDirectory(atPath: cfg.appendingPathComponent("projects").path)) ?? [])
            .first { $0.hasSuffix("\(sid).jsonl") }
            .map { cfg.appendingPathComponent("projects/" + $0) }
        let recordsSnapshot = transcript.map { lines(of: $0).contains { $0.contains("prompt_snapshot") } } ?? false
        note("this claude " + (recordsSnapshot ? "RECORDS a prompt_snapshot attachment on a plain turn"
                                                  : "records no prompt snapshot on a plain turn"))
        server.clear()
        let withoutOff = run(claude, base + ["three"] + tail + ["--resume", sid, "--system-prompt", persona],
                             cwd: cwd, environment: e)
        let withoutOffSystem = systemText(claudeBody: server.body(server.newest()))
        server.clear()
        let withOff = run(claude, base + ["four"] + tail + ["--resume", sid]
                          + ChatOnlyArgv.claude(options: chat, snapshotFlagListed: true), cwd: cwd, environment: e)
        let withOffSystem = systemText(claudeBody: server.body(server.newest()))
        check("resume + persona + snapshot OFF: the persona is what is sent",
              withOff.status == 0 && withOffSystem.contains(personaMarker), "\(withOffSystem.count) chars")
        if recordsSnapshot {
            check("resume + persona WITHOUT the flag: the RECORDED prompt wins (the trap the flag exists for)",
                  withoutOff.status == 0 && !withoutOffSystem.contains(personaMarker), "\(withoutOffSystem.count) chars")
        } else {
            note("no snapshot recorded, so the flag has nothing to override on this claude yet")
        }
        server.clear()
        let backToDefault = run(claude, base + ["five"] + tail + ["--resume", sid]
                                + ChatOnlyArgv.claude(options: plain, snapshotFlagListed: true), cwd: cwd, environment: e)
        let backSystem = systemText(claudeBody: server.body(server.newest()))
        check("default resume with the flag: claude's own prompt is rendered fresh (persona gone)",
              backToDefault.status == 0 && !backSystem.contains(personaMarker) && backSystem.count > 600,
              "\(backSystem.count) chars")
    }
    server.stop()

    // (f) The web tools RUN: a Chat only turn carries no approver, so
    // they are pre-approved for the turn. The fake endpoint answers the
    // first request with a WebSearch call; claude runs it (its side
    // request carries the server-side search tool) and hands back the
    // result — unless the pre-approval is missing, or the user's own
    // settings deny the tool.
    let searchCall: [String: Any] = ["name": "WebSearch", "input": ["query": "latest stable Python release"]]
    func scriptedSearch(_ argv: [String], settings: String? = nil)
    -> (reported: [String]?, result: (id: String, text: String, isError: Bool)?, sideSearch: Bool)? {
        guard let scripted = FakeServer(anthropicScript: searchCall) else { return nil }
        defer { scripted.stop() }
        let cfg2 = home.appendingPathComponent("cfg-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try? fm.createDirectory(at: cfg2, withIntermediateDirectories: true)
        if let settings {
            try? settings.write(to: cfg2.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        }
        let r = run(claude, base + ["What is new?"] + tail + argv, cwd: cwd,
                    environment: ["CLAUDE_CONFIG_DIR": cfg2.path,
                                  "ANTHROPIC_BASE_URL": "http://127.0.0.1:\(scripted.port)",
                                  "ANTHROPIC_API_KEY": "sk-ant-harness-junk"])
        let bodies = scripted.requests().map { scripted.body($0) }
        let result = bodies.flatMap { toolResults(claudeBody: $0) }.first { $0.id == "toolu_harness_1" }
        let side = bodies.contains { b in
            ((b["tools"] as? [[String: Any]]) ?? []).contains { ($0["type"] as? String)?.hasPrefix("web_search_") == true }
        }
        return (initTools(r.out), result, side)
    }
    let chatList = ChatOnlyArgv.claude(options: chat, snapshotFlagListed: true)
    if let ran = scriptedSearch(chatList) {
        check("a WebSearch call RUNS under the Chat only list (side request carries the server search tool; result handed back)",
              ran.result?.isError == false && ran.result?.text.contains("Web search results for query") == true && ran.sideSearch,
              String(ran.result?.text.prefix(120) ?? "no tool_result"))
    } else {
        skip("scripted WebSearch", "the fake server did not start")
    }
    var unapproved = chatList
    if let i = unapproved.firstIndex(of: "--allowedTools") { unapproved.removeSubrange(i...(i + 1)) }
    if let ran = scriptedSearch(unapproved) {
        check("…and WITHOUT --allowedTools the call is refused for want of an approver (the pair is load-bearing)",
              ran.result?.isError == true && ran.result?.text.contains("haven't granted") == true,
              String(ran.result?.text.prefix(120) ?? "no tool_result"))
    }
    if let ran = scriptedSearch(chatList, settings: "{\"permissions\":{\"deny\":[\"WebSearch\"]}}") {
        check("a deny rule in the user's own settings wins: claude drops WebSearch from the turn",
              ran.reported.map { !$0.contains("WebSearch") && $0.contains("WebFetch") } ?? false,
              String(describing: ran.reported))
    }
    // A `--tools` name claude does not HAVE is dropped, not refused —
    // which is what an account without WebSearch (Bedrock, a gateway)
    // relies on: the list names it, claude keeps WebFetch, the turn runs.
    if let bogus = FakeServer() {
        var bogusList = chatList
        bogusList = bogusList.map { $0 == webTools ? "WebFetch,NoSuchTool" : $0 }
        let r = run(claude, base + ["one word"] + tail + bogusList, cwd: cwd,
                    environment: ["CLAUDE_CONFIG_DIR": home.appendingPathComponent("cfg-bogus").path,
                                  "ANTHROPIC_BASE_URL": "http://127.0.0.1:\(bogus.port)",
                                  "ANTHROPIC_API_KEY": "sk-ant-harness-junk"])
        bogus.stop()
        check("a --tools name this claude lacks is dropped without error (the Bedrock/gateway case): exit 0, the rest listed",
              r.status == 0 && initTools(r.out) == ["WebFetch"] && r.out.contains("\"type\":\"result\""),
              String(describing: initTools(r.out)))
    }
    try? fm.removeItem(at: home)
} else {
    skip("claude over the fake endpoint", binary("claude_code") == nil ? "claude is not installed" : "the fake server did not start")
}

// ====================================================================
print("4. KIMI over the fake chat provider (throwaway KIMI_CODE_HOME)")

// Where a new session's profile and model are bound, by the installed
// kimi's version: a newer kimi binds them when the session is created
// and refuses a prompt naming a profile.
check("kimi from \(KimiWebTurn.Binding.atCreationFloor) binds a new session at creation; an older or unread one on its first prompt",
      KimiWebTurn.Binding.of(kimiVersion: "2.6.1") == .atCreation
      && KimiWebTurn.Binding.of(kimiVersion: "2.7.0") == .atCreation
      && KimiWebTurn.Binding.of(kimiVersion: "2.5.2") == .onFirstPrompt
      && KimiWebTurn.Binding.of(kimiVersion: nil) == .onFirstPrompt)
let bodiesCwd = runFolder
let createdBound = KimiWebTurn.createSessionBody(cwd: bodiesCwd, model: "m", binding: .atCreation)
let promptedBound = KimiWebTurn.promptBody(text: "t", model: "m", disabledTools: ["Bash"], binding: .atCreation)
check("…bound at creation: agent_config carries the profile and the model, and the prompt names neither, only the tools to switch off",
      (createdBound["agent_config"] as? [String: String]) == ["profile": KimiWebTurn.profileName, "model": "m"]
      && promptedBound["profile"] == nil && promptedBound["model"] == nil
      && (promptedBound["disabled_tools"] as? [String]) == ["Bash"] && promptedBound["content"] != nil)
let createdUnbound = KimiWebTurn.createSessionBody(cwd: bodiesCwd, model: "m", binding: .onFirstPrompt)
let promptedUnbound = KimiWebTurn.promptBody(text: "t", model: "m", disabledTools: ["Bash"], binding: .onFirstPrompt)
check("…bound on the first prompt: no agent_config, and the prompt carries the profile and the model",
      createdUnbound["agent_config"] == nil
      && promptedUnbound["profile"] as? String == KimiWebTurn.profileName
      && promptedUnbound["model"] as? String == "m"
      && (promptedUnbound["disabled_tools"] as? [String]) == ["Bash"])

func kimiHome(port: Int) -> URL {
    let home = runFolder
        .appendingPathComponent("sipai-chatonly-kimi-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? fm.createDirectory(at: home, withIntermediateDirectories: true)
    let config = """
    default_model = "fake/fake-model"

    [providers.fake]
    base_url = "http://127.0.0.1:\(port)/v1"
    type = "openai"
    api_key = "junk"

    [models."fake/fake-model"]
    provider = "fake"
    model = "fake-model"
    max_context_size = 262144
    capabilities = [ "tool_use", "image_in" ]

    """
    try? config.write(to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    return home
}

/// A local port nothing listens on: bound, read back, closed — a model
/// kimi cannot reach, the way it meets no internet.
func closedPort() -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
    }
    _ = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    return Int(UInt16(bigEndian: address.sin_port))
}

func kimiSessionId(_ out: String) -> String? {
    for line in out.split(separator: "\n") where line.contains("session.resume_hint") {
        if let start = line.firstIndex(of: "{"),
           let id = object(String(line[start...]))["session_id"] as? String { return id }
    }
    return nil
}

/// `sessions/*/<id>` — the store's own layout, walked the way
/// `KimiSessionScanner.sessionDirectory(forId:)` walks it.
func kimiSessionDir(home: URL, id: String) -> URL? {
    let root = home.appendingPathComponent("sessions", isDirectory: true)
    guard let buckets = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
    for bucket in buckets {
        let dir = bucket.appendingPathComponent(id, isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue { return dir }
    }
    return nil
}

/// A new session's first prompt goes to the server the runner sends it to
/// (`AgentRunner.runKimiWebTurn`): on a kimi that binds at creation the
/// session the server made is closed and a fresh server opens it — kimi
/// takes the tools a session offers when it opens it, and may keep that
/// list for good. The same server on a kimi that binds on the first
/// prompt; nil when the reopening failed.
func serverForFirstPrompt(_ server: KimiWebServerCall.Session, kimi: String, cwd: URL,
                          binding: KimiWebTurn.Binding) async -> KimiWebServerCall.Session? {
    guard binding == .atCreation else { return server }
    await server.shutdown()
    guard case .started(let reopened) = await KimiWebServerCall.Session.start(binary: kimi, scratchDirectory: cwd)
    else { return nil }
    return reopened
}

/// One scripted turn: on a message holding `marker` the model calls `tool`
/// once, then answers in words. What a Chat only turn may do is what
/// RUNS, not what its request lists: a kimi from 2.9 lists every tool a
/// session started with and refuses the call.
func kimiCall(_ marker: String, _ tool: String, _ arguments: [String: Any]) -> [String: Any] {
    ["marker": marker, "steps": [["tool_calls": [["id": "call_\(marker)", "name": tool, "arguments": arguments]]],
                                 ["text": "done"]]]
}
/// …the command a marker's Bash call runs, leaving a file named for it.
func kimiWrites(_ marker: String) -> [String: Any] {
    kimiCall(marker, "Bash", ["command": "echo ran > \(marker).txt"])
}
/// The results of a print-mode turn's tool calls, as kimi prints them.
func kimiToolResults(_ out: String) -> [String] {
    out.split(separator: "\n").map { object(String($0)) }.filter { $0["role"] as? String == "tool" }
        .map { $0["content"] as? String ?? String(describing: $0["content"] ?? "") }
}
func kimiRefused(_ out: String) -> Bool {
    let results = kimiToolResults(out)
    return !results.isEmpty && results.allSatisfy { $0.contains("is disabled by the active tool policy") }
}
/// The names of a wire's newest record of `type` (`tools.settled`, …).
func kimiRecordedTools(_ wire: URL, type: String) -> [String]? {
    lines(of: wire).last { $0.hasPrefix("{\"type\":\"\(type)\"") }
        .map { ((object($0)["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String } }
}

// MARK: the rules, over records in kimi's own shape

do {
    let dir = runFolder.appendingPathComponent("sipai-chatonly-settled-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    func tool(_ name: String, _ more: String = "") -> String {
        "{\"name\":\"\(name)\",\"description\":\"About \(name) \u{201C}quoted\u{201D} /a/path\",\"parameters\":{\"type\":\"object\",\"properties\":{}}\(more)}"
    }
    let initial = "{\"type\":\"tool_select.initialized\",\"agentId\":\"main\",\"tools\":["
        + [tool("Bash", ",\"source\":\"builtin\",\"origin\":\"initial\""), tool("FetchURL", ",\"source\":\"builtin\""),
           tool("mcp__notes__write_note", ",\"source\":\"mcp\",\"disclosure\":\"deferred\"")].joined(separator: ",")
        + "],\"time\":1}"
    let narrow = "{\"type\":\"tools.settled\",\"agentId\":\"main\",\"tools\":[\(tool("FetchURL"))],\"time\":2}"
    let whole = "{\"type\":\"tools.settled\",\"agentId\":\"main\",\"tools\":[\(tool("Bash")),\(tool("FetchURL"))],\"time\":3}"
    let quoting = #"{"type":"context.append_message","agentId":"main","message":{"role":"user","content":"{\"type\":\"tools.settled\",\"tools\":[]}"},"time":4}"#
    func wire(_ name: String, _ records: [String], ending: String = "\n") -> URL {
        let url = dir.appendingPathComponent(name)
        try? (records.joined(separator: "\n") + ending).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    let broken = wire("broken.jsonl", [initial, narrow, quoting])
    let gave = KimiSettledTools.giveBack(wire: broken, now: Date(timeIntervalSince1970: 5))
    let after = lines(of: broken)
    check("a session whose list of tools was made with them switched off is given the ones it started with: one record more, kimi's own",
          gave && after.count == 4 && Array(after.prefix(3)) == [initial, narrow, quoting]
            && kimiRecordedTools(broken, type: "tools.settled") == ["Bash", "FetchURL", "mcp__notes__write_note"],
          after.last ?? "")
    let given = object(after.last ?? "")
    let entries = (given["tools"] as? [[String: Any]]) ?? []
    check("…each tool with the name, the description and the parameters kimi recorded, a tool loaded by name still marked so, and nothing else",
          (after.last ?? "").hasPrefix("{\"type\":\"tools.settled\",\"agentId\":\"main\",\"tools\":[")
            && (given["time"] as? NSNumber)?.int64Value == 5000
            && entries.map { $0.keys.sorted() } == [["description", "name", "parameters"], ["description", "name", "parameters"],
                                                    ["deferred", "description", "name", "parameters"]]
            && entries.first?["description"] as? String == "About Bash \u{201C}quoted\u{201D} /a/path",
          String(describing: entries))
    check("…once: the next look finds the list whole", !KimiSettledTools.giveBack(wire: broken) && lines(of: broken).count == 4)
    let cut = wire("cut.jsonl", [initial, narrow, "{\"type\":\"turn.pro"], ending: "")
    check("…on a line of its own when the record was cut off mid-line",
          KimiSettledTools.giveBack(wire: cut) && lines(of: cut).count == 4 && lines(of: cut)[2] == "{\"type\":\"turn.pro")
    // Kimi's own undo cuts the record back to an earlier turn, and a list
    // appended after that turn goes with what it cuts: the list made with the
    // tools off is the newest again, though not the last in the file.
    let undo = [#"{"type":"agent.switched","agentId":"main","branch":"b1","reason":"undo","base":{"branch":"main","line":2},"turns":1,"legacyUndoLine":5,"time":6}"#,
                #"{"type":"context.undo","agentId":"main","count":1,"time":6}"#,
                #"{"type":"context.undone","agentId":"main","turns":1,"fromTurnId":1,"time":6}"#]
    let undone = wire("undone.jsonl", [initial, narrow, whole] + undo)
    check("…and once more after kimi's own undo, which can take a list given back with the turns it cuts",
          KimiSettledTools.giveBack(wire: undone) && lines(of: undone).count == 7
            && kimiRecordedTools(undone, type: "tools.settled") == ["Bash", "FetchURL", "mcp__notes__write_note"],
          lines(of: undone).last ?? "")
    check("…once for that undo: the next look finds the list after it", !KimiSettledTools.giveBack(wire: undone) && lines(of: undone).count == 7)
    for (what, records) in [
        ("a list made with the tools on", [initial, whole]), ("a short list made whole since", [initial, narrow, whole]),
        ("an undo in a session whose list was never short", [initial, whole] + undo),
        ("no list yet (an older kimi's session)", [initial, quoting]), ("no record of the tools it started with", [narrow]),
        ("a session that started with the web lookups alone", [initial.replacingOccurrences(of: "\(tool("Bash", ",\"source\":\"builtin\",\"origin\":\"initial\"")),", with: "")
            .replacingOccurrences(of: ",\(tool("mcp__notes__write_note", ",\"source\":\"mcp\",\"disclosure\":\"deferred\""))", with: ""), narrow]),
        ("a tool in a shape SipAI does not know", [initial.replacingOccurrences(of: "\"description\":\"About Bash", with: "\"about\":\"About Bash"), narrow]),
    ] {
        let url = wire("untouched.jsonl", records)
        check("…and nothing is written for \(what)", !KimiSettledTools.giveBack(wire: url) && lines(of: url) == records)
    }
    check("names(fromWire:) skips a Chat only turn's own short snapshot for the last ORDINARY turn's",
          KimiToolPolicy.names(fromWire: wire("snapshots.jsonl", [
              #"{"type":"llm.tools_snapshot","agentId":"main","tools":[{"name":"Bash"},{"name":"Zeta"}]}"#,
              #"{"type":"llm.tools_snapshot","agentId":"main","tools":[{"name":"FetchURL"}]}"#])) == ["Bash", "Zeta"])

    // A tool that ran although it is switched off: the turn must not go on.
    func call(_ id: String, _ name: String) -> [String: Any] {
        ["type": "context.append_loop_event", "event": ["type": "tool.call", "toolCallId": id, "name": name]]
    }
    func result(_ id: String, _ result: [String: Any]) -> [String: Any] {
        ["type": "context.append_loop_event", "event": ["type": "tool.result", "toolCallId": id, "result": result]]
    }
    var ran = KimiToolPolicy.RanWatch()
    let fed = [call("a", "Bash"), result("a", ["output": "Tool \"Bash\" is disabled by the active tool policy", "isError": true]),
               call("b", "FetchURL"), result("b", ["output": "page", "isError": false]),
               call("c", "mcp__notes__write_note"), result("c", ["output": "written", "durationMs": 1]),
               result("unknown", ["output": "x"]), ["type": "turn.ended"]].map { ran.feed(record: $0) }
    check("a tool that ran in a Chat only turn is told from one kimi refused and from the web lookups it keeps",
          fed == [nil, nil, nil, nil, nil, "mcp__notes__write_note", nil, nil], String(describing: fed))
    func row(_ kind: AgentSessionHistoryItem.Kind) -> AgentSessionHistoryItem { AgentSessionHistoryItem(kind: kind) }
    check("…off a finished turn's rows too",
          KimiWebTurn.toolThatRan(in: [row(.toolUse(id: "a", name: "Bash", input: [:])), row(.toolResult(toolUseId: "a", content: "no", isError: true)),
                                       row(.toolUse(id: "b", name: "WebSearch", input: [:])), row(.toolResult(toolUseId: "b", content: "ok", isError: false))]) == nil
            && KimiWebTurn.toolThatRan(in: [row(.toolUse(id: "a", name: "Read", input: [:])),
                                            row(.toolResult(toolUseId: "a", content: "text", isError: false))]) == "Read")
    let words = KimiToolPolicy.breachMessage(agentName: "Kimi Code", tool: "Bash")
    check("…and the turn says which tool, and that Chat only may not work with this version",
          words.contains("Kimi Code ran a tool that Chat only switches off (Bash)") && words.contains("the version you have installed"), words)

    // What the server says of a session, in each shape kimi has given it.
    func session(_ fields: String) -> Data { Data("{\"code\":0,\"msg\":\"success\",\"data\":{\"id\":\"s\",\(fields)}}".utf8) }
    check("a session answer says the turn is over by its activity: idle, not a turn, not background work",
          KimiWebTurn.isIdle(sessionAnswer: session("\"activity\":\"idle\"")) == true
            && KimiWebTurn.isIdle(sessionAnswer: session("\"activity\":\"turn\"")) == false
            && KimiWebTurn.isIdle(sessionAnswer: session("\"activity\":\"background\"")) == false)
    check("…an older kimi's by busy and main_turn_active",
          KimiWebTurn.isIdle(sessionAnswer: session("\"busy\":false,\"main_turn_active\":false")) == true
            && KimiWebTurn.isIdle(sessionAnswer: session("\"busy\":false,\"main_turn_active\":true")) == false
            && KimiWebTurn.isIdle(sessionAnswer: session("\"busy\":true")) == false)
    check("…and one that says neither is no answer, which the wait gives up on instead of waiting for good",
          KimiWebTurn.isIdle(sessionAnswer: session("\"title\":\"x\"")) == nil
            && source("SipAI/Models/KimiWebTurn.swift").contains("if case .success(let data) = answer, let idle = isIdle(sessionAnswer: data) {"))
}

let kimiScript = ["A", "B", "C", "D", "E", "F", "G", "H"].map { kimiWrites("SIPAI-RUN-\($0)") }
    + [kimiCall("SIPAI-FETCH", "FetchURL", ["url": "http://127.0.0.1:9/page"]),
       kimiCall("SIPAI-SEARCH", "WebSearch", ["query": "anything"])]
if let kimi = binary("kimi"), let server = FakeServer(chatScript: kimiScript) {
    let home = kimiHome(port: server.port)
    let cwd = home.appendingPathComponent("cwd", isDirectory: true)
    try? fm.createDirectory(at: cwd, withIntermediateDirectories: true)
    let e = ["KIMI_CODE_HOME": home.path]
    let stream = ["--output-format", "stream-json"]
    /// Whether the command a marker's turn called left its file.
    func ran(_ marker: String) -> Bool { fm.fileExists(atPath: cwd.appendingPathComponent("\(marker).txt").path) }
    let kimiBinding = KimiWebTurn.Binding.of(
        kimiVersion: run(kimi, ["--version"]).out.trimmingCharacters(in: .whitespacesAndNewlines))

    // (a) The policy file around --prompt --session.
    let first = run(kimi, ["--prompt", "Reply with the single word OK."] + stream, cwd: cwd, environment: e)
    let firstBody = server.body(server.newest())
    let firstTools = toolNames(kimiBody: firstBody)
    check("first turn: exit 0 with a session id", first.status == 0 && kimiSessionId(first.out) != nil,
          String(first.out.prefix(200)))
    check("first turn: the ordinary tool set (≥ 20 tools)", firstTools.count >= 20, "\(firstTools.count)")
    if let sid = kimiSessionId(first.out), let dir = kimiSessionDir(home: home, id: sid) {
        let wire = dir.appendingPathComponent("agents/main/wire.jsonl")
        let file = KimiToolPolicy.disabledFile(sessionDir: dir)
        check("the policy file path is <session>/tool-policy/state.json",
              file.path == dir.appendingPathComponent("tool-policy/state.json").path)
        check("capture on a session with no policy file → .absent",
              KimiToolPolicy.capture(at: file) == .record(.absent))

        // (d) names(fromWire:) over the REAL wire equals the measured list.
        let own = KimiToolPolicy.names(fromWire: wire)
        check("names(fromWire:) reads the session's own llm.tools_snapshot",
              own != nil && !(own ?? []).isEmpty, "\(own?.count ?? 0)")
        // What a new session is sent before any snapshot: the list alone.
        let unnamed = Set(own ?? []).subtracting(KimiToolPolicy.namesToDisable(sessionSnapshot: nil, storeSnapshot: nil))
            .subtracting(KimiToolPolicy.chatOnlyKeeps)
        check("every tool kimi offers is in the list SipAI switches off with no snapshot to read (a kimi that adds a tool fails HERE)",
              own != nil && unnamed.isEmpty, "not named: \(unnamed.sorted())")
        check("the wire's profile.bind names the profile the server route binds (\"\(KimiWebTurn.profileName)\")",
              lines(of: wire).contains { $0.contains("\"type\":\"profile.bind\"") && object($0)["profileName"] as? String == KimiWebTurn.profileName })

        let names = KimiToolPolicy.namesToDisable(sessionSnapshot: own, storeSnapshot: nil)
        try? KimiToolPolicy.write(names: names, to: file)
        check("the written file decodes to the names it was given",
              (try? Data(contentsOf: file)).flatMap(KimiToolPolicy.decode) == names)
        check("the written list names no tool Chat only keeps, and every MCP server's by pattern",
              KimiToolPolicy.chatOnlyKeeps.isDisjoint(with: names) && names.contains("mcp__*") && names.contains("select_tools"))
        server.clear()
        let second = run(kimi, ["--prompt", "SIPAI-RUN-A"] + stream + ["--session", sid], cwd: cwd, environment: e)
        let listed = toolNames(kimiBody: server.body(server.newest()))
        check("policy file present: a command the model calls is refused, and nothing runs",
              second.status == 0 && kimiRefused(second.out) && !ran("SIPAI-RUN-A"), String(second.out.prefix(300)))
        check("…the request listing the kept web lookup alone (before 2.9) or every tool the session started with (from 2.9), never some other set",
              listed == ["FetchURL"] || Set(listed) == Set(firstTools), listed.joined(separator: ","))
        let lookup = run(kimi, ["--prompt", "SIPAI-FETCH"] + stream + ["--session", sid], cwd: cwd, environment: e)
        check("…while the web lookup it keeps is not switched off",
              !kimiToolResults(lookup.out).isEmpty && !kimiRefused(lookup.out), kimiToolResults(lookup.out).joined(separator: " | "))
        check("names(fromWire:) still answers the last ORDINARY turn's snapshot",
              KimiToolPolicy.names(fromWire: wire) == own)

        // Wildcard is NOT honoured for kimi's own tools.
        try? Data("{\"disabledTools\":[\"*\"]}".utf8).write(to: file)
        let wild = run(kimi, ["--prompt", "SIPAI-RUN-B"] + stream + ["--session", sid], cwd: cwd, environment: e)
        check("[\"*\"] is NOT honoured (the command runs) — so nobody simplifies to it",
              wild.status == 0 && ran("SIPAI-RUN-B"), kimiToolResults(wild.out).joined(separator: " | "))

        // Restore removes the file; the tools come back.
        try? KimiToolPolicy.restore(.absent, at: file)
        check("restore(.absent) removes the file", !fm.fileExists(atPath: file.path))
        server.clear()
        let restored = run(kimi, ["--prompt", "SIPAI-RUN-C"] + stream + ["--session", sid], cwd: cwd, environment: e)
        check("file removed: --prompt --session offers the tools and runs the command",
              restored.status == 0 && ran("SIPAI-RUN-C")
                && toolNames(kimiBody: server.body(server.newest())).count >= 20)

        // (a2) A session begun on an older kimi holds no list of its tools;
        // a kimi that keeps one makes it at the next message — a Chat only
        // one included, with the tools switched off.
        let settledLine = lines(of: wire).last { $0.hasPrefix("{\"type\":\"tools.settled\"") }
        if let settledLine {
            let older = lines(of: wire).filter { !$0.hasPrefix("{\"type\":\"tools.settled\"") }
            try? (older.joined(separator: "\n") + "\n").write(to: wire, atomically: true, encoding: .utf8)
            try? KimiToolPolicy.write(names: names, to: file)
            _ = run(kimi, ["--prompt", "older, one word"] + stream + ["--session", sid], cwd: cwd, environment: e)
            try? KimiToolPolicy.restore(.absent, at: file)
            server.clear()
            _ = run(kimi, ["--prompt", "control, one word"] + stream + ["--session", sid], cwd: cwd, environment: e)
            let left = toolNames(kimiBody: server.body(server.newest()))
            check("control: a Chat only message into a session begun on an older kimi leaves it offering the web lookup alone, in an ordinary message too",
                  left == ["FetchURL"], left.joined(separator: ","))
            check("…given back, it is the list kimi itself makes: the same tools, described the same",
                  KimiSettledTools.giveBack(wire: wire)
                    && lines(of: wire).last.map { ((object($0)["tools"] as? [[String: Any]]) ?? []) as NSArray }
                        == ((object(settledLine)["tools"] as? [[String: Any]]) ?? []) as NSArray)
            server.clear()
            let whole = run(kimi, ["--prompt", "SIPAI-RUN-D"] + stream + ["--session", sid], cwd: cwd, environment: e)
            check("…and the next ordinary message has every tool again, and its command runs",
                  whole.status == 0 && ran("SIPAI-RUN-D")
                    && Set(toolNames(kimiBody: server.body(server.newest()))) == Set(firstTools),
                  "\(toolNames(kimiBody: server.body(server.newest())).count) tools")
        } else {
            skip("a list of tools kept for a session's life", "this kimi records none")
        }

        // Restore of prior CONTENT puts the bytes back byte for byte.
        let prior = "{\"disabledTools\":[\"Bash\"]}"
        try? Data(prior.utf8).write(to: file)
        let captured = KimiToolPolicy.capture(at: file)
        check("capture of a known-shape file keeps its exact bytes", captured == .record(.content(prior)))
        try? KimiToolPolicy.write(names: names, to: file)
        if case .record(let record) = captured { try? KimiToolPolicy.restore(record, at: file) }
        check("restore(.content) puts the prior bytes back",
              (try? String(contentsOf: file, encoding: .utf8)) == prior)
        try? Data("{\"disabledTools\":[\"Bash\"],\"other\":1}".utf8).write(to: file)
        check("a file of another shape is REFUSED (unknownShape), never rewritten",
              KimiToolPolicy.capture(at: file) == .unknownShape)
        try? Data("not json".utf8).write(to: file)
        check("a non-JSON file is refused too", KimiToolPolicy.capture(at: file) == .unknownShape)
        try? fm.removeItem(at: file)
        check("decode refuses a non-string entry", KimiToolPolicy.decode(Data("{\"disabledTools\":[1]}".utf8)) == nil)
        check("the journal codec round-trips both records",
              KimiToolPolicy.decodeRecord(KimiToolPolicy.encodeRecord(.absent)) == .absent
              && KimiToolPolicy.decodeRecord(KimiToolPolicy.encodeRecord(.content(prior))) == .content(prior)
              && KimiToolPolicy.decodeRecord(["state": "weird"]) == nil)
        check("namesToDisable unions the snapshot with the measured list, less the web lookups, sorted",
              KimiToolPolicy.namesToDisable(sessionSnapshot: ["Zeta", "Bash", "WebSearch"], storeSnapshot: nil)
                == Set(KimiToolPolicy.fallbackNames + KimiToolPolicy.alwaysOff + ["Zeta"])
                    .subtracting(KimiToolPolicy.chatOnlyKeeps).sorted()
              && KimiToolPolicy.namesToDisable(sessionSnapshot: nil, storeSnapshot: ["Omega"]).contains("Omega"))
        // Compared against the wire's CURRENT answer: the turns above
        // appended newer (smaller) snapshots since `own` was read.
        check("newestNames(inStore:) finds this session's newest ordinary-turn snapshot",
              KimiToolPolicy.newestNames(inStore: home.appendingPathComponent("sessions"))
                == KimiToolPolicy.names(fromWire: wire))
    } else {
        check("session directory for the first turn found", false, home.path)
    }

    // (b)+(c) The server path, through the REAL driver over the REAL
    // KimiWebServerCall.Session.
    setenv("KIMI_CODE_HOME", home.path, 1)
    AgentRunner.extraEnvironment["KIMI_CODE_HOME"] = home.path
    check("the scanner honours KIMI_CODE_HOME",
          real(KimiSessionScanner.sessionRoot) == real(home.appendingPathComponent("sessions")))
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        defer { semaphore.signal() }
        switch await KimiWebServerCall.Session.start(binary: kimi, scratchDirectory: cwd) {
        case .failed(let why):
            check("kimi web started", false, why)
        case .started(let firstServer):
            server.clear()
            // Create — with the RESOLVED cwd (the body builder does it).
            let created = await KimiWebTurn.createSession(firstServer, cwd: cwd, model: "fake/fake-model",
                                                          binding: kimiBinding)
            guard case .success(let sid) = created else {
                check("POST /sessions created a session", false, String(describing: created))
                await firstServer.shutdown(); return
            }
            check("POST /sessions created a session", true, sid)
            let made = kimiSessionDir(home: home, id: sid)
            if kimiBinding == .atCreation {
                // What lets the runner journal the policy file kimi is
                // about to write: the session, bound, is on disk already.
                let madeWire = made.map { lines(of: $0.appendingPathComponent("agents/main/wire.jsonl")) } ?? []
                check("a session kimi binds at creation is on disk before any turn, its binding recorded "
                      + "(state.json; profile.bind, no turn.prompt)",
                      made.map { fm.fileExists(atPath: $0.appendingPathComponent("state.json").path) } ?? false
                      && madeWire.contains { $0.contains("\"type\":\"profile.bind\"") }
                      && !madeWire.contains { $0.contains("\"type\":\"turn.prompt\"") },
                      made?.path ?? "no directory")
                // What the runner puts back when the turn ends: nothing.
                let madePolicy = made.map { KimiToolPolicy.capture(at: KimiToolPolicy.disabledFile(sessionDir: $0)) }
                check("…and holds no tool-policy file of its own: what goes back when the turn ends is \"nothing\"",
                      madePolicy == .record(.absent), String(describing: madePolicy))
            } else {
                // Force unwraps: each follows `made != nil` in the same expression.
                check("the directory exists before any turn (state.json, no wire)",
                      made != nil && fm.fileExists(atPath: made!.appendingPathComponent("state.json").path)
                      && !fm.fileExists(atPath: made!.appendingPathComponent("agents/main/wire.jsonl").path))
            }
            let body = KimiWebTurn.createSessionBody(cwd: cwd, model: "fake/fake-model", binding: kimiBinding)
            let sentCwd = ((body["metadata"] as? [String: Any])?["cwd"] as? String) ?? ""
            check("the create body carries the RESOLVED cwd — realpath(3), /private included (kimi refuses the session under --prompt otherwise)",
                  sentCwd == KimiWebTurn.resolvedPath(cwd) && (sentCwd.hasPrefix("/private/") || !cwd.path.hasPrefix("/var/")),
                  sentCwd)

            // (c) Why a new session's first prompt goes through the server:
            // another process cannot run a RECORDED turn on a session the
            // server made and holds. Kimi refuses it one of three ways — an
            // older kimi outright ("model.not_configured: Model not set"),
            // a newer one through the session lock its server holds ("write
            // guard declined; keeping writes in memory", exit 4), and a
            // newer one by name ("This session is in use by another Kimi
            // Code Web instance") — and one release took the turn. The day a
            // kimi records such a turn, the route is worth measuring again.
            let early = run(kimi, ["--prompt", "early probe"] + stream + ["--session", sid],
                            cwd: cwd, environment: e)
            let earlyRecorded = (kimiSessionDir(home: home, id: sid)
                .map { lines(of: $0.appendingPathComponent("agents/main/wire.jsonl")) } ?? [])
                .contains { $0.contains("early probe") }
            let earlyRefusal: String? = early.out.contains("model.not_configured: Model not set")
                ? "refused, model not set"
                : early.out.contains("write guard declined") ? "declined by the session lock, exit \(early.status)"
                : early.out.contains("in use by another Kimi Code Web instance")
                ? "refused as in use by the server, exit \(early.status)"
                : nil
            check("a second process's --prompt on a never-prompted server session records no turn there (\(earlyRefusal ?? "neither refusal"))",
                  earlyRefusal != nil && !earlyRecorded,
                  "exit \(early.status), recorded \(earlyRecorded): " + String(early.out.suffix(300)))

            // (c) The binding the other kimi needs is refused, word for word:
            // an older kimi binds nothing at creation, and a newer one
            // refuses a prompt naming a profile — the body an older kimi
            // takes.
            let otherBody: [String: Any] = kimiBinding == .atCreation
                ? KimiWebTurn.promptBody(text: "x", model: "fake/fake-model",
                                         disabledTools: KimiToolPolicy.fallbackNames, binding: .onFirstPrompt)
                : ["content": [["type": "text", "text": "x"]], "disabled_tools": KimiToolPolicy.fallbackNames]
            let otherAnswer = await firstServer.request(method: "POST", path: KimiWebTurn.promptsPath(sid),
                                                    body: otherBody)
            let refusal: String = {
                switch otherAnswer {
                case .success(let data): return KimiWebTurn.refusal(from: data) ?? "(no refusal)"
                case .failure(let error): return error.localizedDescription
                }
            }()
            if kimiBinding == .atCreation {
                check("a prompt naming a profile is refused: \"choose the agent profile with agent_config.profile when creating the session\"",
                      refusal.contains("choose the agent profile with agent_config.profile when creating the session"),
                      refusal)
            } else {
                check("disabled_tools WITHOUT profile/model is refused: \"Cannot set session disabled tools: agent profile is not bound\"",
                      refusal.contains("Cannot set session disabled tools: agent profile is not bound"), refusal)
            }

            // (b) The first prompt, tool-less.
            server.clear()
            // The runner's exact list: the store's newest ordinary
            // snapshot unioned with the measured one, less the kept web
            // lookups.
            let serverList = KimiToolPolicy.namesToDisable(
                sessionSnapshot: nil,
                storeSnapshot: KimiToolPolicy.newestNames(inStore: home.appendingPathComponent("sessions")))
            guard let session = await serverForFirstPrompt(firstServer, kimi: kimi, cwd: cwd, binding: kimiBinding) else {
                check("the session closed, and opened again by a fresh server", false)
                return
            }
            let prompted = await KimiWebTurn.prompt(session, sessionId: sid, text: "SIPAI-RUN-E",
                                                    model: "fake/fake-model", disabledTools: serverList,
                                                    binding: kimiBinding)
            guard case .success(let promptId) = prompted else {
                check("POST /prompts accepted, the session bound and its tools named where this kimi takes them",
                      false, String(describing: prompted))
                await session.shutdown(); return
            }
            check("POST /prompts accepted, the session bound and its tools named where this kimi takes them",
                  true, promptId)
            let idle = await KimiWebTurn.waitIdle(session, sessionId: sid) { false }
            check("the session reports idle after the turn, and says the turn did not fail",
                  idle != nil && idle?.lastTurnReason != "failed", String(describing: idle))
            let dir = kimiSessionDir(home: home, id: sid)
            let wire = dir?.appendingPathComponent("agents/main/wire.jsonl")
            let history = wire.map { KimiSessionScanner.readHistory(of: $0) } ?? []
            let refusals = history.compactMap { item -> Bool? in
                guard case .toolResult(_, let text, let isError) = item.kind else { return nil }
                return isError && text.contains("is disabled by the active tool policy")
            }
            check("a new session's first Chat only message: a command the model calls is refused, and nothing runs",
                  refusals == [true] && !ran("SIPAI-RUN-E") && KimiWebTurn.toolThatRan(in: history) == nil,
                  "\(history.map(\.kind))".prefix(400).description)
            let keptList = wire.flatMap { kimiRecordedTools($0, type: "tools.settled") }
            check("…and the list kimi keeps for the session, where it keeps one, is every tool it started with — not the web lookup alone",
                  keptList == nil || Set(keptList ?? []).isSuperset(of: firstTools), (keptList ?? []).joined(separator: ","))
            check("the wire holds the turn (the user's row and the model's words)",
                  history.contains { if case .userText(let t) = $0.kind { return t == "SIPAI-RUN-E" }; return false }
                  && history.contains { if case .assistantText(let t) = $0.kind { return t == "done" }; return false },
                  "\(history.count) items")
            let policy = dir.map { KimiToolPolicy.disabledFile(sessionDir: $0) }
            check("the SERVER wrote the policy file for that prompt",
                  policy.map { fm.fileExists(atPath: $0.path) } ?? false)
            check("…in the measured shape (decode succeeds)",
                  policy.flatMap { try? Data(contentsOf: $0) }.flatMap(KimiToolPolicy.decode) != nil)

            // (b2) An image, the way the runner sends a new session's
            // first turn — the marker in the text, the bytes as a block —
            // read back through the REAL reader: the user's words, with
            // the image named, and nothing kimi added around it.
            server.clear()
            var imageServer: KimiWebServerCall.Session? = session
            if case .success(let imageSid) = await KimiWebTurn.createSession(session, cwd: cwd, model: "fake/fake-model",
                                                                               binding: kimiBinding) {
                imageServer = await serverForFirstPrompt(session, kimi: kimi, cwd: cwd, binding: kimiBinding)
                let words = "What is in this picture?"
                guard let session = imageServer else {
                    check("kimi image turn: the session opened again by a fresh server", false)
                    return
                }
                let sent = await KimiWebTurn.prompt(
                    session, sessionId: imageSid,
                    text: AttachmentInline.imageMarker(name: "pic.png") + "\n\n" + words,
                    model: "fake/fake-model", disabledTools: serverList, binding: kimiBinding,
                    images: [AgentImage(name: "pic.png", base64: onePixelPNG, mediaType: "image/png")])
                let finished: Bool
                if case .success = sent {
                    finished = await KimiWebTurn.waitIdle(session, sessionId: imageSid) { false } != nil
                } else {
                    finished = false
                }
                check("kimi image turn: the server took the image and finished the turn", finished,
                      String(describing: sent))
                let imageDir = kimiSessionDir(home: home, id: imageSid)
                let rows = imageDir.map {
                    userRows(KimiSessionScanner.readHistory(of: $0.appendingPathComponent("agents/main/wire.jsonl")))
                } ?? []
                check("kimi image turn: the reopened row is the user's words",
                      rows.map(\.0) == [words], rows.map(\.0).description)
                check("kimi image turn: …and it names the image on its paperclip line",
                      rows.first?.1 == ["pic.png"], String(describing: rows.first?.1))
                if let imageDir {
                    try? KimiToolPolicy.restore(.absent, at: KimiToolPolicy.disabledFile(sessionDir: imageDir))
                }
            } else {
                check("kimi image turn: a second server session was created", false)
            }
            await (imageServer ?? session).shutdown()
            // The file OUTLIVES the server; the restore removes it.
            check("the policy file survives the server's shutdown",
                  policy.map { fm.fileExists(atPath: $0.path) } ?? false)
            if let policy { try? KimiToolPolicy.restore(.absent, at: policy) }
            check("restore(.absent) removed it", policy.map { !fm.fileExists(atPath: $0.path) } ?? false)
            server.clear()
            let after = run(kimi, ["--prompt", "SIPAI-RUN-F"] + stream + ["--session", sid], cwd: cwd, environment: e)
            let offered = toolNames(kimiBody: server.body(server.newest()))
            check("the next message in another mode has every tool back: --prompt --session offers them and runs the command",
                  after.status == 0 && offered.count >= 20 && ran("SIPAI-RUN-F"),
                  "\(offered.count) tools · " + String(after.out.prefix(200)))
            check("names(fromWire:) on the server-born session finds the agent turn's tools",
                  wire.flatMap { KimiToolPolicy.names(fromWire: $0) }?.isEmpty == false)
        }
    }
    // Named: a wait that never ends holds kimi's one local server, so the
    // checks after it fail for want of one and say nothing of why.
    check("a new session's first message over the server finished within 240 s (every check above was made)",
          semaphore.wait(timeout: .now() + 240) == .success)

    // An MCP server's tool is in no snapshot when the server was added
    // since the session's last ordinary message, and from 2.9 in none for a
    // model that loads tools by name: named by pattern, it is refused all
    // the same. The harness's own server logs each call it is sent.
    let mcpServer = fixtures.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AgentQuestions/mcp_form_server.py")
    for (label, capability) in [("added after the session's last ordinary message", ""),
                                ("of a model that loads tools by name", ", \"dynamically_loaded_tools\"")] {
        guard fm.fileExists(atPath: mcpServer.path),
              let scripted = FakeServer(chatScript: [kimiCall("SIPAI-MCP", "mcp__notes__write_note", [:])]) else {
            skip("an MCP tool \(label)", "the MCP test server is not there"); continue
        }
        let mcpHome = kimiHome(port: scripted.port)
        let mcpCwd = mcpHome.appendingPathComponent("cwd", isDirectory: true)
        try? fm.createDirectory(at: mcpCwd, withIntermediateDirectories: true)
        let configFile = mcpHome.appendingPathComponent("config.toml")
        let config = ((try? String(contentsOf: configFile, encoding: .utf8)) ?? "")
            .replacingOccurrences(of: "\"image_in\"", with: "\"image_in\"\(capability)")
        try? config.write(to: configFile, atomically: true, encoding: .utf8)
        let log = mcpHome.appendingPathComponent("mcp.log")
        func addServer() {
            let entry: [String: Any] = ["mcpServers": ["notes": ["command": "/usr/bin/python3", "args": [mcpServer.path, log.path]]]]
            try? JSONSerialization.data(withJSONObject: entry).write(to: mcpHome.appendingPathComponent("mcp.json"))
        }
        func calls() -> Int { lines(of: log).filter { $0.contains("tools/call") }.count }
        let me = ["KIMI_CODE_HOME": mcpHome.path]
        if !capability.isEmpty { addServer() }
        let begun = run(kimi, ["--prompt", "one word"] + stream, cwd: mcpCwd, environment: me)
        if capability.isEmpty { addServer() }
        if let sid = kimiSessionId(begun.out), let dir = kimiSessionDir(home: mcpHome, id: sid) {
            let own = KimiToolPolicy.names(fromWire: dir.appendingPathComponent("agents/main/wire.jsonl"))
            let file = KimiToolPolicy.disabledFile(sessionDir: dir)
            try? KimiToolPolicy.write(names: KimiToolPolicy.namesToDisable(sessionSnapshot: own, storeSnapshot: nil), to: file)
            let chat = run(kimi, ["--prompt", "SIPAI-MCP"] + stream + ["--session", sid], cwd: mcpCwd, environment: me)
            let named = own?.contains { $0.hasPrefix("mcp__") } == true
            check("an MCP tool \(label)\(named ? "" : ", in no snapshot,") is refused in Chat only",
                  own != nil && kimiRefused(chat.out) && calls() == 0,
                  "calls \(calls()) · " + kimiToolResults(chat.out).joined(separator: " | "))
            try? KimiToolPolicy.restore(.absent, at: file)
            let control = run(kimi, ["--prompt", "SIPAI-MCP"] + stream + ["--session", sid], cwd: mcpCwd, environment: me)
            check("control: …and runs in an ordinary message", calls() == 1 && !kimiRefused(control.out), "calls \(calls())")
        } else {
            check("session for the MCP check found", false, String(begun.out.prefix(200)))
        }
        scripted.stop()
        try? fm.removeItem(at: mcpHome)
    }

    // Stop on the server path: the prompt action route — ONE colon; kimi
    // splits the action off the last one, so a doubled colon names the
    // prompt `<id>:` and is "not found" — aborts a running prompt, and
    // POST /shutdown then ends the server.
    check("the prompt action route is spelled with one colon (`…/prompts/{id}:abort`)",
          KimiWebTurn.abortPath(session: "s", prompt: "p") == "/api/v1/sessions/s/prompts/p:abort",
          KimiWebTurn.abortPath(session: "s", prompt: "p"))
    // A turn kimi ends as failed answers idle like any other: how it ended
    // is a second question, put to the server's answer and the record.
    check("a session answer's last turn reason, read off kimi's envelope",
          KimiWebTurn.lastTurnReason(sessionAnswer: Data(#"{"code":0,"msg":"success","data":{"id":"s","busy":false,"main_turn_active":false,"last_turn_reason":"failed"}}"#.utf8)) == "failed"
            && KimiWebTurn.lastTurnReason(sessionAnswer: Data(#"{"code":0,"msg":"success","data":{"id":"s","busy":false}}"#.utf8)) == nil)
    let recordedFailure = AgentSessionHistoryItem(kind: .error(message: "Connection error."))
    check("a failed turn's row is the record's words; the server saying \"failed\" with no such row ends it on the sentence that says so; anything else is no failure",
          KimiWebTurn.failure(in: [recordedFailure], lastTurnReason: "failed", wordless: "W") == "Connection error."
            && KimiWebTurn.failure(in: [], lastTurnReason: "failed", wordless: "W") == "W"
            && KimiWebTurn.failure(in: [], lastTurnReason: "completed", wordless: "W") == nil
            && KimiWebTurn.failure(in: [], lastTurnReason: nil, wordless: "W") == nil)
    if let slow = FakeServer(chatDelay: 8) {
        let slowHome = kimiHome(port: slow.port)
        let slowCwd = slowHome.appendingPathComponent("cwd", isDirectory: true)
        try? fm.createDirectory(at: slowCwd, withIntermediateDirectories: true)
        setenv("KIMI_CODE_HOME", slowHome.path, 1)
        AgentRunner.extraEnvironment["KIMI_CODE_HOME"] = slowHome.path
        let done = DispatchSemaphore(value: 0)
        Task {
            defer { done.signal() }
            guard case .started(let session) = await KimiWebServerCall.Session.start(binary: kimi, scratchDirectory: slowCwd),
                  case .success(let sid) = await KimiWebTurn.createSession(session, cwd: slowCwd,
                                                                           model: "fake/fake-model",
                                                                           binding: kimiBinding),
                  case .success(let pid) = await KimiWebTurn.prompt(session, sessionId: sid, text: "slow",
                                                                     model: "fake/fake-model",
                                                                     disabledTools: KimiToolPolicy.fallbackNames,
                                                                     binding: kimiBinding)
            else { check("slow server-path prompt started", false); return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let abortAnswer = await session.request(method: "POST",
                                                    path: KimiWebTurn.abortPath(session: sid, prompt: pid),
                                                    ceiling: KimiWebTurn.abortCeiling)
            switch abortAnswer {
            case .success(let data):
                let answered = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let aborted = ((answered?["data"] as? [String: Any])?["aborted"] as? Bool) == true
                check("the prompt action route aborts the running prompt (kimi answers `aborted: true`)",
                      KimiWebTurn.refusal(from: data) == nil && aborted,
                      String(decoding: data.prefix(200), as: UTF8.self))
            case .failure(let error):
                check("the prompt action route aborts the running prompt (kimi answers `aborted: true`)",
                      false, error.localizedDescription)
            }
            let started = Date()
            await session.shutdown()
            let took = Date().timeIntervalSince(started)
            check("POST /shutdown ends a running turn and the server exits (≤ 15 s)", took <= 15, String(format: "%.1f s", took))
            let dir = kimiSessionDir(home: slowHome, id: sid)
            let wireLines = dir.map { lines(of: $0.appendingPathComponent("agents/main/wire.jsonl")) } ?? []
            check("the wire records the cut turn (turn.ended cancelled / prompt.aborted)",
                  wireLines.contains { $0.contains("\"reason\":\"cancelled\"") || $0.contains("prompt.aborted") })
        }
        // A probe that never finishes must be a NAMED failure: a bare
        // timed-out wait used to move on in silence, and the two checks
        // above simply did not exist in that run's count. Seen: `shutdown`
        // did not return, its child long gone — Foundation's
        // `waitUntilExit()`, called from a thread that did not launch the
        // child, slept for good (`AgentCLIProbe.awaitExit` waits instead;
        // `Verification/CLIUpdates` 2b).
        let abortWait = Date()
        let abortFinished = done.wait(timeout: .now() + 120) == .success
        check("slow server-path abort probe finished (shutdown returned) within 120 s", abortFinished,
              String(format: "%.0f s", Date().timeIntervalSince(abortWait)))
        slow.stop()
        try? fm.removeItem(at: slowHome)
    }

    // No internet on the server path: kimi retries a request it gets no
    // connection for, then ends the turn as failed — and its server
    // answers idle all the same. Why is in the record, and so is each
    // retry while the turn waits. A provider at a port nothing listens
    // on, three attempts rather than kimi's ten.
    do {
        let deadHome = kimiHome(port: closedPort())
        let deadCwd = deadHome.appendingPathComponent("cwd", isDirectory: true)
        try? fm.createDirectory(at: deadCwd, withIntermediateDirectories: true)
        setenv("KIMI_CODE_HOME", deadHome.path, 1)
        AgentRunner.extraEnvironment["KIMI_CODE_HOME"] = deadHome.path
        AgentRunner.extraEnvironment["KIMI_LOOP_MAX_ATTEMPTS_PER_STEP"] = "3"
        let done = DispatchSemaphore(value: 0)
        Task {
            defer { done.signal() }
            guard case .started(let session) = await KimiWebServerCall.Session.start(binary: kimi, scratchDirectory: deadCwd),
                  case .success(let sid) = await KimiWebTurn.createSession(session, cwd: deadCwd,
                                                                           model: "fake/fake-model",
                                                                           binding: kimiBinding),
                  case .success = await KimiWebTurn.prompt(session, sessionId: sid, text: "are you there?",
                                                            model: "fake/fake-model",
                                                            disabledTools: KimiToolPolicy.fallbackNames,
                                                            binding: kimiBinding)
            else { check("no internet, server path: the prompt went", false); return }
            let idle = await KimiWebTurn.waitIdle(session, sessionId: sid) { false }
            await session.shutdown()
            check("no internet, server path: the session answers idle all the same, and says the turn failed",
                  idle?.lastTurnReason == "failed", String(describing: idle))
            let dir = kimiSessionDir(home: deadHome, id: sid)
            let wire = dir?.appendingPathComponent("agents/main/wire.jsonl")
            let wordless = "Kimi Code reported an error but gave no detail."
            let items = wire.map {
                KimiSessionScanner.readHistory(of: $0, maxTurns: 1, includeThinking: true,
                                               wordlessFailure: wordless)
            } ?? []
            // Kimi's words for a lost connection are its own to change.
            let recorded = wire.map { lines(of: $0).map(object) } ?? []
            let kimisWords = recorded.last { $0["type"] as? String == "turn.ended" }
                .flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
            check("…the turn ends on kimi's words, read as the runner reads them",
                  kimisWords?.isEmpty == false
                    && KimiWebTurn.failure(in: items, lastTurnReason: idle?.lastTurnReason, wordless: wordless) == kimisWords,
                  "\(kimisWords ?? "none") · \(items.map(\.kind))")
            // The record as the runner reads it while the turn waits.
            var tail = KimiSessionScanner.RecordTail()
            var retry = KimiSessionScanner.RetryWatch()
            var notices: [String] = []
            if let wire {
                for line in tail.lines(adding: KimiSessionScanner.RecordTail.read(wire, from: 0)) {
                    retry.feed(line: line)
                    if let notice = retry.notice, notices.last != notice { notices.append(notice) }
                }
            }
            // A kimi from 2.6.1 keeps no retry in its record: the wait shows
            // "Sipping…" alone there, and this says so the day it does again.
            let keepsRetries = recorded.contains { $0["type"] as? String == "turn.step.retrying" }
            check(keepsRetries ? "…with kimi's retry line while it waited, off the same record, gone with the turn"
                               : "…and no retry line while it waited: this kimi's record keeps no retry",
                  notices.map { String($0.prefix(14)) } == (keepsRetries ? ["Retrying (2/3)", "Retrying (3/3)"] : [])
                    && retry.notice == nil,
                  "\(notices)")
            if let dir { try? KimiToolPolicy.restore(.absent, at: KimiToolPolicy.disabledFile(sessionDir: dir)) }
        }
        let deadFinished = done.wait(timeout: .now() + 120) == .success
        check("no-internet server-path probe finished within 120 s", deadFinished)
        AgentRunner.extraEnvironment.removeValue(forKey: "KIMI_LOOP_MAX_ATTEMPTS_PER_STEP")
        try? fm.removeItem(at: deadHome)
    }
    // (g) Where kimi has a search provider it offers `WebSearch` too,
    // and a Chat only turn keeps it. A `[services.moonshot_search]`
    // section is the token-free way to give a throwaway home one (a kimi
    // login does the same through the managed provider).
    let searchHome = kimiHome(port: server.port)
    let searchCwd = searchHome.appendingPathComponent("cwd", isDirectory: true)
    try? fm.createDirectory(at: searchCwd, withIntermediateDirectories: true)
    if let handle = try? FileHandle(forWritingTo: searchHome.appendingPathComponent("config.toml")) {
        handle.seekToEndOfFile()
        handle.write(Data("[services.moonshot_search]\nbase_url = \"http://127.0.0.1:\(server.port)/search\"\napi_key = \"junk\"\n".utf8))
        try? handle.close()
    }
    let se = ["KIMI_CODE_HOME": searchHome.path]
    server.clear()
    let plainSearch = run(kimi, ["--prompt", "Reply with the single word OK."] + stream, cwd: searchCwd, environment: se)
    let offered = toolNames(kimiBody: server.body(server.newest()))
    check("with a search provider kimi offers WebSearch (the name Chat only keeps)",
          plainSearch.status == 0 && offered.contains("WebSearch"), "\(offered.count) tools")
    if let sid = kimiSessionId(plainSearch.out), let dir = kimiSessionDir(home: searchHome, id: sid) {
        let file = KimiToolPolicy.disabledFile(sessionDir: dir)
        let list = KimiToolPolicy.namesToDisable(
            sessionSnapshot: KimiToolPolicy.names(fromWire: dir.appendingPathComponent("agents/main/wire.jsonl")),
            storeSnapshot: nil)
        try? KimiToolPolicy.write(names: list, to: file)
        let chatSearch = run(kimi, ["--prompt", "SIPAI-SEARCH"] + stream + ["--session", sid], cwd: searchCwd, environment: se)
        try? KimiToolPolicy.restore(.absent, at: file)
        let answers = kimiToolResults(chatSearch.out)
        check("…and a Chat only turn keeps it: the search the model calls is not switched off",
              chatSearch.status == 0 && !answers.isEmpty && !kimiRefused(chatSearch.out), answers.joined(separator: " | "))
    } else {
        check("session directory for the search-provider turn found", false, searchHome.path)
    }
    try? fm.removeItem(at: searchHome)

    unsetenv("KIMI_CODE_HOME")
    AgentRunner.extraEnvironment.removeValue(forKey: "KIMI_CODE_HOME")
    server.stop()
    try? fm.removeItem(at: home)
} else {
    skip("kimi over the fake provider", binary("kimi") == nil ? "kimi is not installed" : "the fake server did not start")
}

// ====================================================================
print("5. ATTACHMENT STRIP on the three readers (committed fixtures)")

let composed = AttachmentInline.block(name: "notes.md", text: "ALPHA BODY LINE", truncated: false)
    + "\n\nWhat does this say? <sipai-attachment name=\"unbalanced\">still mine"
check("block + names round-trip", AttachmentInline.names(in: composed) == ["notes.md"])
check("stripping keeps the user's words and the unbalanced tag's text",
      AttachmentInline.stripping(composed) == "What does this say? <sipai-attachment name=\"unbalanced\">still mine")
check("an unbalanced tag names nothing, exactly as it strips nothing",
      AttachmentInline.names(in: "<sipai-attachment name=\"x\">no close").isEmpty
      && AttachmentInline.stripping("<sipai-attachment name=\"x\">no close") == "<sipai-attachment name=\"x\">no close")
check("names come back unescaped, in order",
      AttachmentInline.names(in: AttachmentInline.block(name: "a&b \"c\".txt", text: "z", truncated: true)
                                  + AttachmentInline.block(name: "d.md", text: "y", truncated: false)) == ["a&b \"c\".txt", "d.md"])
check("the per-message cap is 200,000 characters", AttachmentInline.perMessageCharCap == 200_000)

func userRows(_ items: [AgentSessionHistoryItem]) -> [(String, [String])] {
    items.compactMap { if case .userText(let t) = $0.kind { return (t, $0.attachedFiles) }; return nil }
}

let claudeFixture = fixtures.appendingPathComponent("claude-attachment.jsonl")
let claudeRows = userRows(AgentSessionScanner.readHistory(of: claudeFixture))
check("claude reader: the block is stripped, the words and the unbalanced text stay",
      claudeRows.contains { $0.0 == "What does this say? still mine" || $0.0.contains("What does this say?") && $0.0.contains("still mine") && !$0.0.contains("ALPHA BODY") },
      claudeRows.map(\.0).joined(separator: " | "))
check("claude reader: the paperclip names ride the row", claudeRows.contains { $0.1 == ["notes.md"] })
check("claude reader: the file's contents reach no row",
      !AgentSessionScanner.readHistory(of: claudeFixture).contains { if case .userText(let t) = $0.kind { return t.contains("ALPHA BODY") }; return false })
check("claude title cleaner strips the block too",
      !AgentSessionScanner.cleanSessionMetaText(composed).contains("ALPHA BODY"))

let codexFixture = fixtures.appendingPathComponent("codex-attachment.jsonl")
let codexRows = userRows(CodexSessionScanner.readHistory(of: codexFixture))
check("codex reader: the block is stripped, the words and the unbalanced tag stay",
      codexRows.contains { $0.0 == "What does this say? <sipai-attachment name=\"unbalanced\">still mine" },
      codexRows.map(\.0).joined(separator: " | "))
check("codex reader: the paperclip names ride the row", codexRows.contains { $0.1 == ["notes.md"] })
// Measured from `codex exec -i`: the image between two text blocks of
// codex's own, then the text SipAI sent.
let imageBlocks: [Any] = [
    ["type": "input_text", "text": "<image name=[Image #1] path=\"/tmp/x/pic.png\">"],
    ["type": "input_image", "image_url": "data:image/png;base64,AAAA"],
    ["type": "input_text", "text": "</image>"],
    ["type": "input_text", "text": "Look at this."],
]
check("codex: an image's wrapper blocks come off as a PAIR around the image; the words stay",
      CodexSessionScanner.userText(fromContent: imageBlocks) == "Look at this.",
      CodexSessionScanner.userText(fromContent: imageBlocks))
check("codex: …while a message that merely QUOTES the tags keeps them",
      CodexSessionScanner.userText(fromContent: [["type": "input_text", "text": "<image name=[Image #1]>"],
                                                 ["type": "input_text", "text": "</image>"]])
          == "<image name=[Image #1]>\n</image>")
check("codex: strippedTaskMarker strips the block ahead of the task marker",
      CodexSessionScanner.strippedTaskMarker("<scheduled-task name=\"t\"></scheduled-task>" + composed)
        == "What does this say? <sipai-attachment name=\"unbalanced\">still mine")

let kimiFixture = fixtures.appendingPathComponent("kimi-attachment.wire.jsonl")
let kimiRows = userRows(KimiSessionScanner.readHistory(of: kimiFixture))
check("kimi reader: the block is stripped, the words and the unbalanced text stay",
      kimiRows.contains { $0.0.contains("What does this say?") && $0.0.contains("still mine") && !$0.0.contains("ALPHA BODY") },
      kimiRows.map(\.0).joined(separator: " | "))
check("kimi reader: the paperclip names ride the row", kimiRows.contains { $0.1 == ["notes.md"] })

// Outside Chat only a file rides as its PATH, the marker after the words
// (`AttachmentInline.appendingReferences`), and a message may be the
// files alone. The same three records, the message swapped for each.
func variant(of fixture: URL, _ label: String, replacing old: String, with new: String) -> URL {
    func swap(_ value: Any) -> Any {
        if let s = value as? String { return s.replacingOccurrences(of: old, with: new) }
        if let a = value as? [Any] { return a.map(swap) }
        if let d = value as? [String: Any] { return d.mapValues(swap) }
        return value
    }
    let out = runFolder.appendingPathComponent("sipai-chatonly-\(label)-\(UUID().uuidString.prefix(6))-"
                                                           + fixture.lastPathComponent)
    let rewritten = lines(of: fixture).map { line -> String in
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: swap(obj)) else { return line }
        return String(decoding: data, as: UTF8.self)
    }
    try? (rewritten.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
    return out
}
let pathRef = AttachmentInline.FileReference(name: "notes.md", path: "/tmp/example-project/notes.md", isFolder: false)
let referenced = AttachmentInline.appendingReferences([pathRef], to: "What does this say?")
let filesAlone = AttachmentInline.appendingReferences([pathRef], to: "")
for (label, text, words) in [("path", referenced, "What does this say?"), ("alone", filesAlone, "")] {
    let readers: [(String, (URL) -> [AgentSessionHistoryItem], URL)] = [
        ("claude", { AgentSessionScanner.readHistory(of: $0) }, claudeFixture),
        ("codex", { CodexSessionScanner.readHistory(of: $0) }, codexFixture),
        ("kimi", { KimiSessionScanner.readHistory(of: $0) }, kimiFixture),
    ]
    for (agent, read, fixture) in readers {
        let file = variant(of: fixture, label, replacing: composed, with: text)
        let rows = userRows(read(file))
        check(words.isEmpty
                ? "\(agent) reader: a message of attached files alone keeps its row, the files on the paperclip line"
                : "\(agent) reader: a path marker after the words is stripped, the file on the paperclip line",
              rows.contains { $0.0 == words && $0.1 == ["notes.md"] },
              rows.map { "\($0.0) \($0.1)" }.joined(separator: " | "))
        if words.isEmpty {
            // The sidebar dates a session by its newest user message; a
            // message of files alone is one.
            let dated: Date?
            switch agent {
            case "claude": dated = AgentSessionScanner.lastTurnStartDate(of: file)
            case "codex": dated = CodexSessionScanner.lastUserMessageDate(of: file)
            default: dated = KimiSessionScanner.lastUserMessageDate(of: file)
            }
            check("\(agent): a message of attached files alone dates the session", dated != nil)
        }
        try? fm.removeItem(at: file)
    }
    // A claude turn another process runs is drawn live by the tailer,
    // through the stream parser: the same row as on reopen.
    let claudeVariant = variant(of: claudeFixture, "\(label)-tail", replacing: composed, with: text)
    let userLine = lines(of: claudeVariant).first { object($0)["type"] as? String == "user" } ?? ""
    let live = AgentEventParser.parse(line: userLine, fallbackCwd: runFolder,
                                      includeUserMessages: true)
        .compactMap { event -> (String, [String])? in
            if case .userMessage(let t) = event.kind { return (t, event.attachedFiles) }
            return nil
        }
    check(words.isEmpty
            ? "claude tailer: a message of attached files alone keeps its live row, the files named"
            : "claude tailer: the live row of a path marker is the words, the file named",
          live.count == 1 && live[0].0 == words && live[0].1 == ["notes.md"],
          live.map { "\($0.0) \($0.1)" }.joined(separator: " | "))
    try? fm.removeItem(at: claudeVariant)
}

// ====================================================================
print("6. SOURCE READS — the views, the runner, the persistence, the heal")

let composer = source("SipAI/Views/Chat/AgentComposer.swift")
let view = source("SipAI/Views/Chat/AgentSessionView.swift")
let attachmentModel = source("SipAI/Models/ChatAttachment.swift")
let runner = source("SipAI/Models/AgentRunner.swift")
let config = source("SipAI/Models/ConfigManager.swift")
let panel = source("SipAI/Views/Chat/ScheduledTaskPanel.swift")
let app = source("SipAI/SipAIApp.swift")
let manager = source("SipAI/Models/AgentManager.swift")
let chatView = source("SipAI/Views/Chat/ChatView.swift")
let settings = source("SipAI/Views/Settings/SettingsView.swift")
let catalog = source("SipAI/Resources/Localizable.xcstrings")

check("menus: the Chat only row sits FIRST after Default, on every agent — the composer and the task card list the same rows",
      composer.contains("return [defaultRow] + chatOnly + asking + CodexCapabilities.modePresets")
      && composer.contains("return [defaultRow] + chatOnly + claudeModes.map")
      && composer.contains("return [defaultRow] + chatOnly\n                + asking.filter")
      && composer.contains("AgentMenus.modeRows(agentKey: agentKey, agentName: agentName,")
      && panel.contains("AgentMenus.modeRows(\n            agentKey: taskAgentKey"))
check("menus: a kimi with no front end of its own reads Never Ask, with Chat only beside it where offered",
      composer.contains("return [AgentMenuRow(value: nil, title: neverAsk.title, subtitle: neverAsk.subtitle)]\n                    + chatOnly"))
check("composer: the pick goes through the one writer (ChatOnlyMode.select)",
      composer.contains("ChatOnlyMode.select(value, into: &options)"))
check("composer: the pool hovers name the agent through the label, one per agent",
      composer.contains("Uses your \\(agentName) limits") && composer.contains("Uses your \\(agentName) membership")
      && composer.contains("Uses your \\(agentName) plan"))
check("composer: the kimi draft note is appended on a draft alone",
      composer.contains("if isKimi && folderEditable"))
// A file attaches in every mode (Verification/AgentFileChips); what Chat
// only adds is that its content travels, so its picker says so.
check("composer: under Chat only the + picks files alone, sent with the message",
      composer.contains("onStageFiles(panel.urls)") && composer.contains("panel.canChooseDirectories = !chatOnlyActive")
      && composer.contains("Attached files are sent with your message"))
check("composer: the text field forwards drops",
      composer.contains("onDropFiles: onStageFiles,"))
check("GrowingTextField: both closures are re-pointed in updateNSView (the Coordinator rule)",
      composer.range(of: "func updateNSView(_ nsView: NSScrollView, context: Context) {\n        // The coordinator is made ONCE").map { r in
          composer[r.upperBound...].prefix(1400).contains("applyDropHandlers(to: tv)")
              && composer[r.upperBound...].prefix(1400).contains("context.coordinator.parent = self")
      } ?? false)
check("composer: the row is gated (ChatOnlyGate) and the chip reads the gated state",
      composer.contains("private var chatOnlyOffered: Bool { ChatOnlyGate.offered(agentKey: agentKey) }")
      && composer.contains("private var chatOnlyActive: Bool { options.chatOnly && chatOnlyOffered }"))
check("schedule: a task carries the composer's Chat only as such, and the card offers the row — a run does what its task says",
      composer.contains("chatOnly: chatOnlyActive,\n            nonStop: scheduleNonStop,")
      && panel.contains("ChatOnlyMode.select(value.isEmpty ? nil : value, into: &options)")
      && panel.contains("draft.chatOnly = options.chatOnly")
      && !composer.contains("Chat only never reaches a task"))
check("view: the placeholder swaps under Chat only", view.contains("Chat with \\(sessionAgentName)…"))
check("view: a send composes the blocks and clears the staged files",
      view.contains("outgoingText(for: typed, chatOnly: sending.chatOnly)")
      && view.contains("stagedAttachments = []"))
check("view: every send goes through the gated options", !view.contains("options: launchOptions)"))
check("view: staged files stash with the draft on every change, never on disappear",
      view.contains(".onChange(of: stagedAttachments) { _, _ in stashComposerAttachments() }")
      && !view.contains("onDisappear { stashComposerAttachments"))
check("the per-message cap is enforced at attach time",
      attachmentModel.contains("inlined + text.count <= AttachmentInline.perMessageCharCap"))
check("view: the paperclip line rides both the history row and the live row",
      view.contains("attachedFiles: item.attachedFiles") && view.contains("attachedFiles: event.attachedFiles"))
check("view: a kimi session is healed on open", view.contains("agents.healKimiToolPolicies(sessionId: id)"))
check("runner: the bridge's flags are omitted on a claude Chat only turn",
      runner.contains("if let bridge = bridge, !options.chatOnly {"))
check("runner: codex's bornPlain is `resuming`, nothing else",
      runner.contains("options: options, bornPlain: resuming,"))
check("runner: the persona file is ensured before a codex Chat only spawn",
      runner.contains("try ChatOnlyPersona.ensureFile(at: SipaiPaths.chatOnlyInstructionsFile)"))
// The route is the driver pick's (`AgentTurnDriver.pick`): Chat only on a
// session with no id yet is the kimi-web driver.
check("runner: a kimi draft's Chat only turn routes to the server path",
      runner.contains("if driver == .kimiWeb {")
        && runner.contains("isNewSession: sessionId?.isEmpty ?? true,")
        && source("SipAI/Models/AgentLaunchOptions.swift")
            .contains("if options.chatOnly { return isNewSession ? .kimiWeb : .kimiPrint }"))
check("runner: a resumed kimi Chat only turn writes the policy file before the spawn and restores at finalize",
      runner.contains("guard await prepareKimiToolPolicy(sessionId: id) else {")
      && runner.contains("restoreKimiToolPolicyIfPending()"))
check("runner: the journal is written BEFORE the file", runner.range(of: "onKimiToolPolicyJournal?(id, record)").map { r in
    runner[r.upperBound...].prefix(400).contains("KimiToolPolicy.write(names:") } ?? false)
check("runner: an unknown-shape file refuses the send with a row naming it",
      runner.contains("case .unknownShape:") && runner.contains("tool-policy file has a shape SipAI doesn't know"))
check("runner: the server-born id rides the existing discovery closure + awaitSessionFile",
      runner.contains("adoptDiscoveredSession(id: sid, fileURL: nil)") && runner.contains("awaitSessionFile(id: sid)"))
check("runner: Stop on the server path aborts then shuts down",
      runner.contains("await KimiWebTurn.abort(session, sessionId: sid, promptId: promptId)"))
// On a kimi that binds at creation the session is bound when made, and
// kimi takes its tools when it opens it: the runner closes the session
// once made and opens it with a fresh server, and the prompt names the
// tools to switch off — kimi writes the file, and it is put back.
let webTurn = runner.range(of: "private func runKimiWebTurn(")
    .map { String(runner[$0.lowerBound...].prefix(14_000)) } ?? ""
let webTurnSteps = ["KimiWebTurn.Binding.of(kimiVersion: AgentCLIUpdateMonitor.shared.installed[\"kimi\"]?.text)",
                    "KimiWebTurn.createSession(session, cwd: cwd, model: model, binding: binding)",
                    "if binding == .atCreation {", "await session.shutdown()",
                    "KimiWebServerCall.Session.start(binary: binary, scratchDirectory: cwd)", "session = started",
                    "onKimiToolPolicyJournal?(sid, .absent)", "pendingKimiRestore = (sid, policyFile, .absent)",
                    "KimiWebTurn.prompt(session, sessionId: sid,", "binding: binding, images: images)"]
var webTurnRest = Substring(webTurn)
let webTurnInOrder = webTurnSteps.allSatisfy { step in
    guard let r = webTurnRest.range(of: step) else { return false }
    webTurnRest = webTurnRest[r.upperBound...]
    return true
}
check("runner: on a kimi that binds at creation, the new session is closed and a fresh server opens it "
      + "for the prompt, with nothing switched off before that",
      webTurnInOrder && !webTurn.contains("prepareKimiToolPolicy("))
// A session's tools come back after a Chat only message, and before a
// message that may use them; a tool that ran all the same stops the turn.
check("runner: a session is given its tools back when a Chat only turn's file is put back, and before a message in another mode",
      runner.contains("Task { await KimiSettledTools.giveBack(sessionId: pending.sessionId) }")
        && runner.contains("if !options.chatOnly { await KimiSettledTools.giveBack(sessionId: id) }"))
check("runner: a tool that ran in a headless Chat only turn stops it: its row, the child, and the turn ended as failed on that row",
      runner.contains("if turnChatOnly, let tool = kimiRanWatch.feed(record: record),")
        && runner.contains("killChild(reason: \"Chat only: a tool ran\")")
        && runner.contains("if let words = kimiChatOnlyBreach, turnStillOurs() {\n            finalizeTurn(token: token, exitCode: -1, errorMessage: words, errorRowShown: true)"))
// The record is read on a timer, and kimi can answer and exit inside one
// tick of a tool's end: judged before the record is read to its end, such
// a turn ends as done, its row drawn after it.
let breachJudged = runner.range(of: "if let words = kimiChatOnlyBreach, turnStillOurs() {")
    .map { String(runner[..<$0.lowerBound].suffix(900)) } ?? ""
check("runner: …and its record is read to the end before the turn is judged, so a tool that ran in its last moment ends it as failed too",
      breachJudged.contains("if watchesKimiTasks, turnChatOnly, kimiChatOnlyBreach == nil {\n            await readKimiTasks(token: token)\n        }"))
check("runner: …and a new session's first one: the wait over the server ends, and the turn with it",
      webTurn.contains("watchKimiRetries(sessionId: sid, token: token) { wait.cancel() }")
        && webTurn.contains("KimiWebTurn.toolThatRan(in: items)") && webTurn.contains("if let words = kimiChatOnlyBreach {"))
// The display text is born through the readers' own cleaner for a
// scheduled run's marker (`strippedTaskMarker` strips the attachment
// blocks FIRST, then the `<scheduled-task>` tag): the live row must
// match its record, and a raw marker in the bubble never did.
// A leading line of skill mentions is stripped with them for codex
// alone, whose reader strips it on reopen; claude's and kimi's readers
// keep a first line shaped like one, so their live row does too.
check("runner: the send strips the blocks AND the scheduled marker for the bubble, and keeps the wire text",
      runner.contains("var display = CodexSessionScanner.strippedTaskMarker(\n            trimmed, mentionLine: agentKey == SkillAgent.codex)")
      && runner.contains("inFlightUserText = display")
      && CodexSessionScanner.strippedTaskMarker("<scheduled-task name=\"t\"></scheduled-task>\nhello "
                                                + AttachmentInline.block(name: "a.txt", text: "x", truncated: false),
                                                mentionLine: false) == "hello")
check("config: chat_only in both prefs maps, read and written",
      config.components(separatedBy: "prefs[\"chat_only\"] == \"1\"").count == 3
      && config.components(separatedBy: "prefs[\"chat_only\"] = \"1\"").count == 3)
check("config: the kimi journal has its three writers", config.contains("func kimiToolPolicyRestores()")
      && config.contains("func setKimiToolPolicyRestore(") && config.contains("func clearKimiToolPolicyRestore("))
check("manager: the journal and the label reach the runner through closures",
      manager.contains("runner.onKimiToolPolicyJournal = {") && manager.contains("runner.agentLabelProvider = {"))
check("app: the heal runs at launch", app.contains("agentManager.healKimiToolPolicies()"))
// The wording is free to move; what must hold is that the chat page's
// empty-state sentence names the mode as the chip's row names it.
check("chat page: sentence B names the Chat only mode", chatView.contains("**Chat only** mode"))
check("settings: the Help card and the About-chats paragraph name the mode",
      settings.contains("case chatOnly") && settings.contains("What is Chat only?") && settings.contains("**Chat only** mode"))

// Every new key carries a zh-Hans value.
for key in ["Chat only", "%@ can look things up on the web but can't read or change files. Attach files with +.",
            "Uses your %@ plan", "Uses your %@ limits", "Uses your %@ membership",
            "The first message of a new session arrives all at once; later ones stream.",
            "Attached files are sent with your message", "Chat with %@…", "Attach file",
            "What is Chat only?", "Never interrupts you; everything runs and is decided automatically"] {
    let escaped = key.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let present = catalog.range(of: "\"\(escaped)\" : {").map { r in
        catalog[r.upperBound...].prefix(600).contains("\"zh-Hans\"")
    } ?? false
    check("catalog: \"\(key.prefix(48))\" has a zh-Hans value", present)
}

// ====================================================================
print("6b. SCRAPE ENVIRONMENT — the gate's CLI reads must run where the app runs")

// The app is launched by launchd, whose PATH is /usr/bin:/bin:/usr/sbin:/sbin.
// An npm-installed CLI is a `#!/usr/bin/env node` script, and with no
// `node` on that PATH it exits 127 before printing — the codex feature
// list came back empty and the Chat only row was simply absent. Every
// scrape must take the agent-child environment, through the one provider.
let launchOptionsSource = source("SipAI/Models/AgentLaunchOptions.swift")
let spawnCount = launchOptionsSource.components(separatedBy: "Process()").count - 1
let envCount = launchOptionsSource.components(separatedBy: "if let environment { p.environment = environment }").count - 1
check("every CLI scrape in AgentLaunchOptions.swift takes the scrape environment",
      spawnCount > 0 && spawnCount == envCount, "\(spawnCount) spawns, \(envCount) take it")
check("both scrapes are handed the provider's environment",
      launchOptionsSource.contains("Self.helpText(binary: binary, environment: environment)")
      && launchOptionsSource.contains("Self.featuresListing(binary: binary, environment: environment)")
      && launchOptionsSource.components(separatedBy: "let environment = await makeEnvironment?()").count - 1 == 2)
let helpTextBody: String = {
    guard let start = launchOptionsSource.range(of: "func helpText(binary: String") else { return "" }
    let rest = launchOptionsSource[start.upperBound...]
    let end = rest.range(of: "nonisolated private static func")?.lowerBound ?? rest.endIndex
    return String(rest[..<end])
}()
check("a failed claude --help is not parsed as help (helpText checks the exit status)",
      helpTextBody.contains("guard p.terminationStatus == 0 else { return \"\" }"))
check("a failed read un-latches its key, so the next appearance retries — the help, or claude's models unanswered",
      launchOptionsSource.contains("if help.isEmpty || stated?.answered == false { self.scrapedKey = nil }")
      && launchOptionsSource.contains("if names == nil { self.featuresKey = nil }"))
let appInit = app.range(of: "init() {").map { String(app[$0.lowerBound...].prefix(1500)) } ?? ""
check("SipAIApp.init installs the provider with the agent-child environment",
      appInit.contains("CLIScrapeEnvironment.provider = {")
      && appInit.contains("await ShellEnvironment.prepare()")
      && appInit.contains("return AgentRunner.buildEnvironment()"))

// Behaviour, under the app's own PATH: this binary re-run with a bare
// environment, driving the REAL CodexCatalog read.
if binary("codex") != nil {
    // The probe drives the REAL `CodexCatalog.ensureLoaded()`, whose tail
    // also runs `refreshFromCodex` — a `codex app-server` + `model/list`
    // that may write `models_cache.json` back. Under a throwaway
    // CODEX_HOME (the environment reaches every child through the
    // provider's `buildEnvironment`) that write lands in the throwaway,
    // never in the user's real store; `features list` needs nothing
    // from the home to answer (measured: 149 features under an empty
    // one). Same isolation every other codex section here uses.
    let probeHome = runFolder
        .appendingPathComponent("sipai-chatonly-probe-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? fm.createDirectory(at: probeHome, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: probeHome) }
    func probe(_ mode: String) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        p.environment = ["HOME": fm.homeDirectoryForCurrentUser.path,
                         "CODEX_HOME": probeHome.path,
                         "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                         "SIPAI_CHATONLY_SCRAPE_PROBE": mode]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n").first { $0.hasPrefix("PROBE ") }.map(String.init) ?? ""
    }
    let codexPath = binary("codex") ?? ""
    // Read the FIRST bytes only: a native codex is a ~100 MB Mach-O, and
    // decoding it whole as UTF-8 just to test a shebang is what a
    // `String(contentsOfFile:)` would do.
    let isNodeScript: Bool = {
        let resolved = (codexPath as NSString).resolvingSymlinksInPath
        guard let handle = FileHandle(forReadingAtPath: resolved) else { return false }
        defer { try? handle.close() }
        let head = handle.readData(ofLength: 64)
        return String(decoding: head, as: UTF8.self).hasPrefix("#!/usr/bin/env node")
    }()
    let with = probe("provider")
    check("under the bare PATH WITH the provider: the feature list lands and names shell_tool + unified_exec",
          with.contains("required=true"), with)
    let without = probe("none")
    if isNodeScript {
        // Negative control: this is the reported bug, reproduced — a
        // harness that cannot fail it would pass for the wrong reason.
        check("negative control: WITHOUT the provider an npm codex cannot start (the reported bug)",
              without.contains("features=-1"), without)
    } else {
        note("codex here is not a node script, so the bare PATH does not break it; the negative control needs an npm install (\(without))")
    }
    // The isolation must have REACHED the child: codex writes into its
    // home even for `features list` (a `tmp/`), so a throwaway that is
    // still empty means CODEX_HOME never propagated and the probe just
    // ran `app-server` against the real store.
    let wroteToThrowaway = ((try? fm.contentsOfDirectory(atPath: probeHome.path))?.isEmpty == false)
    check("probe: codex ran under the throwaway CODEX_HOME, not the real store", wroteToThrowaway,
          (try? fm.contentsOfDirectory(atPath: probeHome.path))?.joined(separator: ",") ?? "unreadable")
} else {
    skip("scrape environment, behaviourally", "codex is not installed")
}

// ====================================================================
print("7. GATES — the row is offered only where the installed CLI names the switches")

let helpWith = "Options:\n  --tools <tools...>                    Specify the list\n  --system-prompt-snapshot <on|off>     Record the system prompt\n  --resume [sessionId]  Resume\n"
let helpWithoutTools = "Options:\n  --system-prompt-snapshot <on|off>     Record\n  --resume [sessionId]  Resume\n"
let helpWithoutSnapshot = "Options:\n  --tools <tools...>   Specify\n  --system-prompt <prompt>   System prompt to use\n"
let helpMention = "Options:\n  --safe-mode   ignores files unless --tools names them, --system-prompt-snapshot included\n"
let full = ChatOnlyAvailability.claudeHelp(fromHelpText: helpWith)
check("claude help: both flags listed", full == .init(listsTools: true, listsSnapshot: true))
check("claude help: --tools absent → the row is absent",
      !ChatOnlyAvailability.offered(agent: "claude_code",
                                    claudeHelp: ChatOnlyAvailability.claudeHelp(fromHelpText: helpWithoutTools),
                                    codexVersion: nil, codexFeatures: nil, kimiVersion: nil))
check("claude help: --system-prompt-snapshot absent → the flag is absent from the argv, the row stays",
      { let h = ChatOnlyAvailability.claudeHelp(fromHelpText: helpWithoutSnapshot)
        return h.listsTools && !h.listsSnapshot
            && ChatOnlyAvailability.offered(agent: "claude_code", claudeHelp: h, codexVersion: nil, codexFeatures: nil, kimiVersion: nil)
            && !ChatOnlyArgv.claude(options: chat, snapshotFlagListed: h.listsSnapshot).contains("--system-prompt-snapshot") }())
check("claude help: a flag merely MENTIONED in another option's text is not listed",
      ChatOnlyAvailability.claudeHelp(fromHelpText: helpMention) == .init(listsTools: false, listsSnapshot: false))
check("claude help: nil (not read yet) → not offered",
      !ChatOnlyAvailability.offered(agent: "claude_code", claudeHelp: nil, codexVersion: nil, codexFeatures: nil, kimiVersion: nil))

let listing = "apps                 stable             true\nshell_tool           stable             true\nunified_exec         stable             true\nweb_search_cached    under development  false\n2026-09-21T00:00:00Z WARN  something\n"
let parsed = ChatOnlyAvailability.codexFeatures(fromListing: listing)
check("codex listing: names parsed, a log line ignored",
      parsed == ["apps", "shell_tool", "unified_exec", "web_search_cached"], parsed.sorted().joined(separator: ","))
check("codex: version at the floor with both features → offered",
      ChatOnlyAvailability.offered(agent: "codex", claudeHelp: nil, codexVersion: "0.155.1", codexFeatures: parsed, kimiVersion: nil))
check("codex: a newer version is accepted",
      ChatOnlyAvailability.offered(agent: "codex", claudeHelp: nil, codexVersion: "0.160.0", codexFeatures: parsed, kimiVersion: nil))
check("codex: below the floor → absent",
      !ChatOnlyAvailability.offered(agent: "codex", claudeHelp: nil, codexVersion: "0.154.0", codexFeatures: parsed, kimiVersion: nil))
check("codex: a listing without shell_tool → absent (the gate is POSITIVE)",
      !ChatOnlyAvailability.offered(agent: "codex", claudeHelp: nil, codexVersion: "0.155.1",
                                    codexFeatures: ChatOnlyAvailability.codexFeatures(fromListing: "apps  stable  true\nunified_exec  stable  true\n"),
                                    kimiVersion: nil))
check("codex: no listing yet → absent",
      !ChatOnlyAvailability.offered(agent: "codex", claudeHelp: nil, codexVersion: "0.155.1", codexFeatures: nil, kimiVersion: nil))
check("kimi: 2.0.1 and above → offered; 1.9.9 → absent; unreadable → absent",
      ChatOnlyAvailability.offered(agent: "kimi", claudeHelp: nil, codexVersion: nil, codexFeatures: nil, kimiVersion: "2.0.1")
      && ChatOnlyAvailability.offered(agent: "kimi", claudeHelp: nil, codexVersion: nil, codexFeatures: nil, kimiVersion: "2.1.0")
      && !ChatOnlyAvailability.offered(agent: "kimi", claudeHelp: nil, codexVersion: nil, codexFeatures: nil, kimiVersion: "1.9.9")
      && !ChatOnlyAvailability.offered(agent: "kimi", claudeHelp: nil, codexVersion: nil, codexFeatures: nil, kimiVersion: "beta"))
check("versionAtLeast pads with zeros (2.0 ≥ 2.0.0) and refuses nil", ChatOnlyAvailability.versionAtLeast("2.0", "2.0.0")
      && ChatOnlyAvailability.versionAtLeast("2.0.0", "2.0") && !ChatOnlyAvailability.versionAtLeast(nil, "1.0"))
check("an unknown agent is never offered",
      !ChatOnlyAvailability.offered(agent: "other", claudeHelp: full, codexVersion: "9.9.9", codexFeatures: parsed, kimiVersion: "9.9.9"))

// "Not offered" and "not read yet" both answer false above; only the
// second may hold a saved Chat only pick — sent in that window it would
// run as an agent turn, with the agent's tools.
check("settled: nothing read yet is NOT a verdict, for any of the three",
      !ChatOnlyAvailability.isSettled(agent: "claude_code", claudeHelp: nil, codexVersion: nil, codexFeatures: nil, kimiVersion: nil)
      && !ChatOnlyAvailability.isSettled(agent: "codex", claudeHelp: nil, codexVersion: nil, codexFeatures: nil, kimiVersion: nil)
      && !ChatOnlyAvailability.isSettled(agent: "kimi", claudeHelp: nil, codexVersion: nil, codexFeatures: nil, kimiVersion: nil))
check("settled: a read help text is a verdict, whichever way it went",
      ChatOnlyAvailability.isSettled(agent: "claude_code", claudeHelp: full, codexVersion: nil, codexFeatures: nil, kimiVersion: nil)
      && ChatOnlyAvailability.isSettled(agent: "claude_code",
                                        claudeHelp: ChatOnlyAvailability.claudeHelp(fromHelpText: helpWithoutTools),
                                        codexVersion: nil, codexFeatures: nil, kimiVersion: nil))
check("settled: codex at the floor waits for its feature list; below it needs none",
      !ChatOnlyAvailability.isSettled(agent: "codex", claudeHelp: nil, codexVersion: "0.155.1", codexFeatures: nil, kimiVersion: nil)
      && ChatOnlyAvailability.isSettled(agent: "codex", claudeHelp: nil, codexVersion: "0.155.1", codexFeatures: parsed, kimiVersion: nil)
      && ChatOnlyAvailability.isSettled(agent: "codex", claudeHelp: nil, codexVersion: "0.154.0", codexFeatures: nil, kimiVersion: nil))
check("settled: kimi's version read is its verdict, even an unparseable one",
      ChatOnlyAvailability.isSettled(agent: "kimi", claudeHelp: nil, codexVersion: nil, codexFeatures: nil, kimiVersion: "beta"))
// The composer holds the send while unsettled, and the host refuses it
// again (the Enter key and the button both reach `handleSend`).
check("the composer holds a Chat only pick the gate has not read, and says so",
      composer.contains("options.chatOnly && !ChatOnlyGate.settled(agentKey: agentKey)")
      && composer.contains("&& !externalBusy && !chatOnlyPending && askingHold == nil")
      && composer.contains("Checking whether \\(agentName) offers Chat only."))
check("…and the host's sends refuse it too, before anything is sent — the composer's, and a branch's first message",
      view.contains("if launchOptions.chatOnly, !ChatOnlyGate.settled(agentKey: sessionAgentKey) { return true }")
        && view.contains("if sendIsHeld { return }")
        && view.contains("guard !text.isEmpty, !branching, !sendIsHeld,"))

// The installed CLIs, read the way the app reads them.
if let claude = binary("claude_code") {
    let help = run(claude, ["--help"]).out
    let live = ChatOnlyAvailability.claudeHelp(fromHelpText: help)
    check("installed claude: --help lists --tools (else the row is rightly absent — re-measure)", live.listsTools)
    note("installed claude lists --system-prompt-snapshot: \(live.listsSnapshot)")
}
if let codex = binary("codex") {
    let listing = run(codex, ["features", "list"]).out
    let features = ChatOnlyAvailability.codexFeatures(fromListing: listing)
    let version = run(codex, ["--version"]).out
    check("installed codex: `features list` names shell_tool and unified_exec",
          ChatOnlyAvailability.codexRequiredFeatures.isSubset(of: features), "\(features.count) names")
    note("installed codex version line: " + version.trimmingCharacters(in: .whitespacesAndNewlines))
}
if let kimi = binary("kimi") {
    let version = run(kimi, ["--version"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
    check("installed kimi: version ≥ \(ChatOnlyAvailability.kimiVersionFloor)",
          ChatOnlyAvailability.versionAtLeast(version, ChatOnlyAvailability.kimiVersionFloor), version)
}

// ====================================================================
print("8. IMAGES — the per-agent image channel, and no base64 in a transcript")

// A staged image resolves to this: name + base64 + a provider-safe
// media type. `ChatAttachment` builds it in the app; here it is a fixed
// value so the wire shapes can be pinned without an image pipeline.
let sampleImage = AgentImage(name: "shot.png", base64: "aGVsbG8=", mediaType: "image/png")
let secondImage = AgentImage(name: "b.jpg", base64: "d29ybGQ=", mediaType: "image/jpeg")

// (a) The DISPLAY marker: named on the paperclip line, stripped from
//     the bubble, and carrying no data — so a transcript record that
//     holds it holds no base64.
let imgMarker = AttachmentInline.imageMarker(name: "shot.png")
let withMarker = imgMarker + "\n\nWhat is in this picture?"
check("image marker: the name is on the paperclip line",
      AttachmentInline.names(in: withMarker) == ["shot.png"], AttachmentInline.names(in: withMarker).description)
check("image marker: stripped from the drawn bubble",
      AttachmentInline.stripping(withMarker) == "What is in this picture?",
      AttachmentInline.stripping(withMarker))
check("image marker: carries no base64", !imgMarker.contains("aGVsbG8"))

// (b) claude reads a stream-json message on stdin: image blocks first
//     (base64), then the text — which is the WIRE text, marker included.
let claudeLine = ChatOnlyImages.claudeStdinLine(text: withMarker, images: [sampleImage])
let claudeMsg = object(claudeLine)
let claudeContent = ((claudeMsg["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
check("claude stdin: one JSON user record, newline-terminated",
      claudeMsg["type"] as? String == "user" && claudeLine.hasSuffix("\n"))
check("claude stdin: image block first, base64 in source.data, then text",
      claudeContent.count == 2
      && claudeContent[0]["type"] as? String == "image"
      && ((claudeContent[0]["source"] as? [String: Any])?["data"] as? String) == "aGVsbG8="
      && ((claudeContent[0]["source"] as? [String: Any])?["media_type"] as? String) == "image/png"
      && claudeContent[1]["type"] as? String == "text",
      claudeContent.description)
check("claude stdin: the text block carries the wire text (marker included, recorded verbatim)",
      (claudeContent.last?["text"] as? String) == withMarker)

// (c) kimi's server prompt: image blocks (source.kind == base64), text last.
let kimiBlocks = ChatOnlyImages.kimiContentBlocks(text: withMarker, images: [sampleImage, secondImage])
check("kimi blocks: two images then the text, each with source.kind == base64",
      kimiBlocks.count == 3
      && kimiBlocks[0]["type"] as? String == "image"
      && ((kimiBlocks[0]["source"] as? [String: Any])?["kind"] as? String) == "base64"
      && kimiBlocks[1]["type"] as? String == "image"
      && kimiBlocks[2]["type"] as? String == "text",
      kimiBlocks.description)
check("kimi blocks: the image names ride the blocks",
      (kimiBlocks[0]["name"] as? String) == "shot.png" && (kimiBlocks[1]["name"] as? String) == "b.jpg")

// (d) codex reads FILES: the extension follows the media type.
check("codex file extension: png/jpeg/gif/webp map, default png",
      ChatOnlyImages.codexFileExtension(mediaType: "image/png") == "png"
      && ChatOnlyImages.codexFileExtension(mediaType: "image/jpeg") == "jpg"
      && ChatOnlyImages.codexFileExtension(mediaType: "image/gif") == "gif"
      && ChatOnlyImages.codexFileExtension(mediaType: "image/webp") == "webp"
      && ChatOnlyImages.codexFileExtension(mediaType: "image/heic") == "png")

// (e) A resumed kimi turn has no image channel — one rule, keyed once.
check("kimi resume accepts no image", ChatOnlyImages.kimiResumeAcceptsImages == false)

// (e2) codex `-i` is VARIADIC on `codex exec` and swallows the prompt
//      if placed first (measured: codex then reads stdin and dies
//      "No prompt provided"). Every `-i` must come AFTER the positional
//      prompt — on a new thread and on a resume.
func codexOrderOK(resuming: Bool, sessionId: String?) -> Bool {
    let tail = ChatOnlyImages.codexTrailingArgs(
        resuming: resuming, sessionId: sessionId, text: "the prompt",
        imageFiles: ["/tmp/a.png", "/tmp/b.jpg"])
    guard let textAt = tail.firstIndex(of: "the prompt") else { return false }
    let flagIndices = tail.enumerated().filter { $0.element == "-i" }.map(\.offset)
    guard flagIndices.count == 2 else { return false }
    // Every -i after the prompt, and the id (resume) before it.
    let flagsAfterPrompt = flagIndices.allSatisfy { $0 > textAt }
    let idOK = !resuming || (tail.first == sessionId)
    return flagsAfterPrompt && idOK
}
check("codex images: -i comes after the prompt on a new thread", codexOrderOK(resuming: false, sessionId: nil))
check("codex images: -i comes after id and prompt on a resume", codexOrderOK(resuming: true, sessionId: "thread-1"))
check("codex images: no image files → just the prompt (new) / id+prompt (resume)",
      ChatOnlyImages.codexTrailingArgs(resuming: false, sessionId: nil, text: "p", imageFiles: []) == ["p"]
      && ChatOnlyImages.codexTrailingArgs(resuming: true, sessionId: "t", text: "p", imageFiles: []) == ["t", "p"])

// (f) THE no-leak property, end to end through the REAL claude reader:
//     a recorded image turn draws its text with the marker stripped and
//     the image NAMED, and never the base64. All three readers flatten
//     only text blocks, so the base64 image block is dropped on reopen;
//     this pins it for the claude reader as the representative.
do {
    let dir = runFolder
        .appendingPathComponent("sipai-img-reader-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("s.jsonl")
    let bigBase64 = String(repeating: "QUJD", count: 4000)  // 16k chars, unmistakable if it leaked
    let record: [String: Any] = [
        "type": "user", "uuid": "u1", "timestamp": "2026-09-21T00:00:00Z",
        "message": ["role": "user", "content": [
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": bigBase64]],
            ["type": "text", "text": withMarker],
        ]],
    ]
    let data = try! JSONSerialization.data(withJSONObject: record)
    try! (String(decoding: data, as: UTF8.self) + "\n").write(to: file, atomically: true, encoding: .utf8)
    let rows = userRows(AgentSessionScanner.readHistory(of: file))
    let drawn = rows.map { $0.0 }.joined(separator: "\n")
    let named = rows.flatMap { $0.1 }
    check("reader: the drawn bubble is the user's words, marker gone",
          drawn == "What is in this picture?", drawn)
    check("reader: the image is NAMED on reopen", named == ["shot.png"], named.description)
    check("reader: NO base64 in the drawn transcript or the names",
          !drawn.contains("QUJD") && !named.joined().contains("QUJD"))
    try? fm.removeItem(at: dir)
}

// ====================================================================
print("8b. THOUGHTS — the model's thinking reaches a Chat only turn, and only one")

func thoughts(_ events: [StreamEvent]) -> [String] {
    events.compactMap { event -> String? in
        if case .thinking(let t) = event.kind { return t }
        return nil
    }
}
func kinds(_ items: [AgentSessionHistoryItem]) -> [String] {
    items.map { item -> String in
        switch item.kind {
        case .userText: return "user"
        case .assistantText: return "text"
        case .thinking: return "thought"
        case .toolUse: return "tool"
        case .toolResult: return "result"
        case .interrupted: return "interrupted"
        case .compaction: return "compaction"
        case .error: return "error"
        case .shellOutput: return "shell"
        }
    }
}
func historyThoughts(_ items: [AgentSessionHistoryItem]) -> [String] {
    items.compactMap { item -> String? in
        if case .thinking(let t) = item.kind { return t }
        return nil
    }
}
let anywhere = runFolder

// (a) The probe that gates claude's readable-thinking flag. The flag is
// not in `--help`; a claude that knows it refuses a bogus value by naming
// the flag and its choices.
check("probe: a claude that knows --thinking-display names it and its choices → accepted",
      ChatOnlyAvailability.acceptsThinkingDisplay(probeOutput:
        "error: option '--thinking-display <display>' argument 'sipai-probe' is invalid. Allowed choices are summarized, omitted, highlights."))
check("probe: an unknown-option refusal → not accepted",
      !ChatOnlyAvailability.acceptsThinkingDisplay(probeOutput: "error: unknown option '--thinking-display'"))
check("probe: a bare version (the flag silently ignored) → not accepted",
      !ChatOnlyAvailability.acceptsThinkingDisplay(probeOutput: "9.9.9 (Claude Code)"))
if let claude = binary("claude_code") {
    let probe = run(claude, ChatOnlyAvailability.thinkingDisplayProbeArguments, timeout: 30)
    check("probe: the INSTALLED claude takes --thinking-display (its Chat only turns ask for readable thinking)",
          ChatOnlyAvailability.acceptsThinkingDisplay(probeOutput: probe.out),
          String(probe.out.prefix(200)))
} else {
    skip("probe: the installed claude", "claude is not installed")
}

// (b) The argv: Chat only turns alone, behind the verdict.
let withThinking = ChatOnlyArgv.claude(options: chat, snapshotFlagListed: true,
                                       thinkingDisplayAccepted: true)
if let at = withThinking.firstIndex(of: "--thinking-display"), at + 1 < withThinking.count {
    check("argv: an accepted flag rides a Chat only turn as `--thinking-display summarized`",
          withThinking[at + 1] == "summarized")
} else {
    check("argv: an accepted flag rides a Chat only turn as `--thinking-display summarized`", false,
          withThinking.joined(separator: " "))
}
check("argv: the list stays closed — no variadic swallows the value",
      ChatOnlyArgv.variadicFlagsAreClosed(withThinking))
check("argv: never on an agent turn, accepted or not",
      !ChatOnlyArgv.claude(options: plain, snapshotFlagListed: true,
                           thinkingDisplayAccepted: true).contains("--thinking-display"))
check("argv: never unless the probe accepted it",
      !ChatOnlyArgv.claude(options: chat, snapshotFlagListed: true,
                           thinkingDisplayAccepted: false).contains("--thinking-display"))
// The one agent turn that asks: a user whose own `showThinkingSummaries`
// is on. Claude's headless run ignores that setting, so SipAI does what
// claude's terminal does with it — behind the same probe.
check("argv: an agent turn asks for summaries where the user's setting does, behind the probe",
      ChatOnlyArgv.claude(options: plain, snapshotFlagListed: true, thinkingDisplayAccepted: true,
                          thinkingSummariesAsked: true).contains("--thinking-display")
      && !ChatOnlyArgv.claude(options: plain, snapshotFlagListed: true, thinkingDisplayAccepted: false,
                              thinkingSummariesAsked: true).contains("--thinking-display"))
check("argv: …and that list stays closed too",
      ChatOnlyArgv.variadicFlagsAreClosed(ChatOnlyArgv.claude(
          options: plain, snapshotFlagListed: true, thinkingDisplayAccepted: true,
          thinkingSummariesAsked: true)))
do {
    let on = Data(#"{"showThinkingSummaries": true}"#.utf8)
    let off = Data(#"{"showThinkingSummaries": false}"#.utf8)
    let other = Data(#"{"model": "opus"}"#.utf8)
    let notJSON = Data("{".utf8)
    check("settings: showThinkingSummaries is read in claude's order, a later file winning",
          ChatOnlyArgv.claudeAsksThinkingSummaries([on])
          && !ChatOnlyArgv.claudeAsksThinkingSummaries([on, off])
          && ChatOnlyArgv.claudeAsksThinkingSummaries([off, on]))
    check("settings: a file without the key, or not JSON, changes nothing; none at all is off",
          ChatOnlyArgv.claudeAsksThinkingSummaries([on, other, notJSON])
          && !ChatOnlyArgv.claudeAsksThinkingSummaries([other])
          && !ChatOnlyArgv.claudeAsksThinkingSummaries([]))
}

// (c) The live parsers: no thought unless asked — which is every agent
// turn — and never an empty one.
let claudeThought = #"{"type":"assistant","message":{"id":"m1","role":"assistant","model":"fake","content":[{"type":"thinking","thinking":"Weighing it.","signature":"sig"}]}}"#
let claudeEmpty = #"{"type":"assistant","message":{"id":"m1","role":"assistant","model":"fake","content":[{"type":"thinking","thinking":"","signature":"sig"}]}}"#
check("claude parser: a thought is dropped unless asked",
      AgentEventParser.parse(line: claudeThought, fallbackCwd: anywhere).isEmpty)
check("claude parser: asked, a thought with text is ONE .thinking",
      thoughts(AgentEventParser.parse(line: claudeThought, fallbackCwd: anywhere,
                                      includeThinking: true)) == ["Weighing it."])
check("claude parser: an empty block (display omitted) is nothing, asked or not",
      AgentEventParser.parse(line: claudeEmpty, fallbackCwd: anywhere, includeThinking: true).isEmpty)
let codexThought = #"{"type":"item.completed","item":{"id":"item_0","type":"reasoning","text":"**Weighing it**\n\nThe page says 3.14."}}"#
let codexEmpty = #"{"type":"item.completed","item":{"id":"item_0","type":"reasoning","text":""}}"#
check("codex parser: a reasoning summary is dropped unless asked",
      CodexEventParser.parse(line: codexThought, fallbackCwd: anywhere).events.isEmpty)
check("codex parser: asked, it is ONE .thinking",
      thoughts(CodexEventParser.parse(line: codexThought, fallbackCwd: anywhere,
                                      includeThinking: true).events)
          == ["**Weighing it**\n\nThe page says 3.14."])
check("codex parser: an empty summary is nothing, asked or not",
      CodexEventParser.parse(line: codexEmpty, fallbackCwd: anywhere, includeThinking: true).events.isEmpty)

// (d) The readers, and the per-turn filter a reopen applies.
do {
    let dir = anywhere.appendingPathComponent("sipai-thoughts-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("t.jsonl")
    let records: [[String: Any]] = [
        ["type": "user", "uuid": "u1", "message": ["role": "user", "content": "first"]],
        ["type": "assistant", "uuid": "a1", "message": ["role": "assistant", "model": "fake", "content": [
            ["type": "thinking", "thinking": "T-one", "signature": "s"],
            ["type": "text", "text": "A1"]]]],
        ["type": "user", "uuid": "u2", "message": ["role": "user", "content": "second"]],
        ["type": "assistant", "uuid": "a2", "message": ["role": "assistant", "model": "fake", "content": [
            ["type": "thinking", "thinking": "T-two", "signature": "s"],
            ["type": "text", "text": "A2"]]]],
    ]
    let text = records.map { String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        .joined(separator: "\n") + "\n"
    try? text.write(to: file, atomically: true, encoding: .utf8)
    let without = AgentSessionScanner.readHistory(of: file)
    let with = AgentSessionScanner.readHistory(of: file, includeThinking: true)
    check("claude reader: no thought unless asked — an agent session reads exactly as before",
          kinds(without) == ["user", "text", "user", "text"], kinds(without).description)
    check("claude reader: asked, each thought in place",
          kinds(with) == ["user", "thought", "text", "user", "thought", "text"], kinds(with).description)
    let kept = AgentSessionHistoryItem.keepingThoughts(with, inTurns: ["u2"])
    check("filter: only the RECORDED Chat only turn keeps its thought",
          kinds(kept) == ["user", "text", "user", "thought", "text"] && historyThoughts(kept) == ["T-two"],
          kinds(kept).description)
    check("filter: with no turn recorded, the read equals the agent read",
          kinds(AgentSessionHistoryItem.keepingThoughts(with, inTurns: [])) == kinds(without))
    try? fm.removeItem(at: dir)
}
let reasoningRecord = #"{"type":"response_item","payload":{"type":"reasoning","summary":[{"type":"summary_text","text":"**Weighing it**"}],"encrypted_content":null}}"#
let emptyReasoning = #"{"type":"response_item","payload":{"type":"reasoning","summary":[],"encrypted_content":"abc"}}"#
var plainRollout = CodexSessionScanner.RolloutDecoder()
check("codex reader: a reasoning record is nothing unless asked",
      plainRollout.items(forLine: reasoningRecord).isEmpty)
var thinkingRollout = CodexSessionScanner.RolloutDecoder(includeThinking: true)
check("codex reader: asked, its summary is a thought",
      historyThoughts(thinkingRollout.items(forLine: reasoningRecord)) == ["**Weighing it**"])
check("codex reader: an empty summary is nothing, asked or not",
      thinkingRollout.items(forLine: emptyReasoning).isEmpty)
// Codex's code mode: a search's own `item_completed` record is the row
// on reopen; beside the older `web_search_call` it is ONE row. The call
// record carries NO id (measured over every rollout on a real store),
// so the pair is matched by count within the turn, and the item and the
// call spell the search differently (`query` vs `action.queries`).
func toolCommands(_ items: [AgentSessionHistoryItem]) -> [String] {
    items.compactMap { item -> String? in
        if case .toolUse(_, let name, let input) = item.kind {
            return "\(name):\((input["command"] as? String) ?? "")"
        }
        return nil
    }
}
do {
    var both = CodexSessionScanner.RolloutDecoder()
    let dual = [
        #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"WebSearch","id":"ws_1","query":"probe terms","action":{"type":"search","query":"probe terms"}}}}"#,
        #"{"type":"response_item","payload":{"type":"web_search_call","status":"completed","action":{"type":"search","queries":["probe terms","probe terms again"]}}}"#,
    ].flatMap { both.items(forLine: $0) }
    check("codex reader: a search recorded twice (item_completed, then an id-less web_search_call) is ONE row",
          toolCommands(dual) == ["web_search_call:probe terms"], toolCommands(dual).description)
    var twice = CodexSessionScanner.RolloutDecoder()
    let repeated = [
        #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"WebSearch","id":"ws_2","query":"same terms","action":{"type":"search","query":"same terms"}}}}"#,
        #"{"type":"response_item","payload":{"type":"web_search_call","status":"completed","action":{"type":"search","queries":["same terms"]}}}"#,
        #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"WebSearch","id":"ws_3","query":"same terms","action":{"type":"search","query":"same terms"}}}}"#,
        #"{"type":"response_item","payload":{"type":"web_search_call","status":"completed","action":{"type":"search","queries":["same terms"]}}}"#,
    ].flatMap { twice.items(forLine: $0) }
    check("codex reader: two searches for one query, each recorded twice, are TWO rows",
          toolCommands(repeated) == ["web_search_call:same terms", "web_search_call:same terms"],
          toolCommands(repeated).description)
    var sameId = CodexSessionScanner.RolloutDecoder()
    let byId = [
        #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"WebSearch","id":"ws_4","query":"id terms","action":{"type":"search","query":"id terms"}}}}"#,
        #"{"type":"response_item","payload":{"type":"web_search_call","id":"ws_4","status":"completed","action":{"type":"search","query":"id terms"}}}"#,
        #"{"type":"response_item","payload":{"type":"web_search_call","status":"completed","action":{"type":"search","queries":["a later, unpaired call"]}}}"#,
    ].flatMap { sameId.items(forLine: $0) }
    check("codex reader: a pair sharing an id is one row, and leaves the count clean for the next id-less call",
          toolCommands(byId) == ["web_search_call:id terms", "web_search_call:a later, unpaired call"],
          toolCommands(byId).description)
    var acrossTurns = CodexSessionScanner.RolloutDecoder()
    let split = [
        #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"WebSearch","id":"ws_5","query":"turn one","action":{"type":"search","query":"turn one"}}}}"#,
        #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"t2"}}"#,
        #"{"type":"response_item","payload":{"type":"web_search_call","status":"completed","action":{"type":"search","queries":["turn two"]}}}"#,
    ].flatMap { acrossTurns.items(forLine: $0) }
    check("codex reader: the pair count resets per turn — a call in the next turn is its own row",
          toolCommands(split) == ["web_search_call:turn one", "web_search_call:turn two"],
          toolCommands(split).description)
    var codeMode = CodexSessionScanner.RolloutDecoder()
    let script = #"{"type":"response_item","payload":{"type":"custom_tool_call","name":"exec","status":"completed","call_id":"c1","input":"const r = await tools.web__run({search_query:[{q:\"x\"}]}); text(r);"}}"#
    let ext = #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"Extension","kind":"web.search","id":"exec-1","query":"https://www.python.org/downloads/","action":{"type":"openPage","url":"https://www.python.org/downloads/"}}}}"#
    let codeRows = [script, ext].flatMap { codeMode.items(forLine: $0) }
    check("codex reader: under code mode the search is read off its own record, as the live feed spells it",
          toolCommands(codeRows).last == "web_search_call:https://www.python.org/downloads/",
          toolCommands(codeRows).description)
    var older = CodexSessionScanner.RolloutDecoder()
    check("codex reader: an older rollout with only `web_search_call` reads as before",
          toolCommands(older.items(forLine: #"{"type":"response_item","payload":{"type":"web_search_call","id":"ws_9","status":"completed","action":{"type":"open_page","url":"https://a.org/x"}}}"#))
              == ["web_search_call:https://a.org/x"])
    let completed = #"{"type":"item.completed","item":{"id":"exec-7","type":"web_search","query":"site:python.org latest ...","action":{"type":"search","queries":["site:python.org latest"]}}}"#
    let results = CodexEventParser.parse(line: completed, fallbackCwd: anywhere).events.compactMap { event -> String? in
        if case .toolResult(_, let output, _) = event.kind { return output }
        return nil
    }
    check("codex parser: a completed search's result is its query — code mode names it nowhere else live",
          results == ["site:python.org latest ..."], results.description)
}

let thinkPart = #"{"type":"context.append_loop_event","event":{"type":"content.part","part":{"type":"think","think":"Weighing it.","reasoningKey":"reasoning_content"}},"time":1}"#
var plainWire = KimiSessionScanner.WireDecoder()
check("kimi reader: a think part is nothing unless asked", plainWire.items(forLine: thinkPart).isEmpty)
var thinkingWire = KimiSessionScanner.WireDecoder(includeThinking: true)
check("kimi reader: asked, it is a thought",
      historyThoughts(thinkingWire.items(forLine: thinkPart)) == ["Weighing it."])

// (d2) Kimi's thoughts reach a live turn off the wire: each goes BEFORE
// the row it led to, in order, and waits while that row is not on
// stdout yet. `KimiSessionScanner.thoughtPlacements` is what the runner
// applies; the rows here are what it maps its events to.
do {
    let wire: [AgentSessionHistoryItem] = [
        AgentSessionHistoryItem(kind: .userText("q"), recordUuid: "p1"),
        AgentSessionHistoryItem(kind: .thinking("A")),
        AgentSessionHistoryItem(kind: .toolUse(id: "X", name: "FetchURL", input: [:])),
        AgentSessionHistoryItem(kind: .toolResult(toolUseId: "X", content: "page", isError: false)),
        AgentSessionHistoryItem(kind: .thinking("B")),
        AgentSessionHistoryItem(kind: .assistantText("The answer.")),
    ]
    typealias Row = KimiSessionScanner.LiveRow
    func placed(_ rows: [Row], already: Int = 0, final: Bool = false) -> [String] {
        KimiSessionScanner.thoughtPlacements(wireItems: wire, turnRows: rows,
                                             alreadyPlaced: already, final: final)
            .map { "\($0.text)@\($0.at)" }
    }
    check("kimi placement: each thought goes before the row it led to, in order",
          placed([.toolUse(id: "X"), .toolResult, .text("The answer.")]) == ["A@0", "B@3"],
          placed([.toolUse(id: "X"), .toolResult, .text("The answer.")]).description)
    check("kimi placement: a thought whose row is not on stdout yet WAITS (and so does every later one)",
          placed([.toolUse(id: "X"), .toolResult]) == ["A@0"])
    // A step cut off by Stop: its thought is the wire's last record, with
    // no row after it to anchor to.
    let stopped = Array(wire.prefix(5))
    let leftover = KimiSessionScanner.thoughtPlacements(
        wireItems: stopped, turnRows: [.toolUse(id: "X"), .toolResult, .other],
        alreadyPlaced: 0, final: true).map { "\($0.text)@\($0.at)" }
    check("kimi placement: the final read places a leftover after the last step, ahead of an error row",
          leftover == ["A@0", "B@3"], leftover.description)
    check("kimi placement: …and only the final read",
          KimiSessionScanner.thoughtPlacements(
              wireItems: stopped, turnRows: [.toolUse(id: "X"), .toolResult],
              alreadyPlaced: 0, final: false).map(\.text) == ["A"])
    check("kimi placement: thoughts already placed are not placed again",
          placed([.thought, .toolUse(id: "X"), .toolResult, .text("The answer.")], already: 1) == ["B@3"])
    check("kimi placement: stdout text that carries the wire's text part (and more) is its anchor",
          placed([.toolUse(id: "X"), .toolResult, .text("The answer. Sources: …")]) == ["A@0", "B@3"])

    func placements(_ items: [AgentSessionHistoryItem], _ rows: [Row],
                    already: Int = 0, final: Bool = false) -> [String] {
        KimiSessionScanner.thoughtPlacements(wireItems: items, turnRows: rows,
                                             alreadyPlaced: already, final: final)
            .map { "\($0.text)@\($0.at)" }
    }
    func item(_ kind: AgentSessionHistoryItem.Kind) -> AgentSessionHistoryItem {
        AgentSessionHistoryItem(kind: kind)
    }
    // A tail holding ONE user message comes back whole from the reader,
    // the end of the turn before it included.
    let withOldTail = [item(.thinking("OLD")), item(.toolUse(id: "OLD-X", name: "FetchURL", input: [:])),
                       item(.assistantText("The old answer."))] + wire
    check("kimi placement: only the turn's own records count — the turn before it is ignored",
          placements(withOldTail, [.toolUse(id: "X"), .toolResult, .text("The answer.")]) == ["A@0", "B@3"],
          placements(withOldTail, [.toolUse(id: "X"), .toolResult, .text("The answer.")]).description)
    check("kimi placement: a tail that opened inside the turn places nothing (its thoughts cannot be counted)",
          placements(Array(wire.dropFirst()), [.toolUse(id: "X"), .toolResult, .text("The answer.")],
                     final: true).isEmpty)
    check("kimi placement: a compaction summary in the user column does not open the turn",
          placements([AgentSessionHistoryItem(kind: .userText("summary"), isSystemNotice: true)] + wire,
                     [.toolUse(id: "X"), .toolResult, .text("The answer.")]) == ["A@0", "B@3"])
    // The same sentence twice in one turn: each thought goes to its own saying.
    let twice = [item(.userText("q")), item(.thinking("A")), item(.assistantText("Checking.")),
                 item(.toolUse(id: "X", name: "FetchURL", input: [:])),
                 item(.toolResult(toolUseId: "X", content: "page", isError: false)),
                 item(.thinking("B")), item(.assistantText("Checking."))]
    let twiceRows: [Row] = [.text("Checking."), .toolUse(id: "X"), .toolResult, .text("Checking.")]
    check("kimi placement: a sentence said twice anchors each thought to its own saying",
          placements(twice, twiceRows) == ["A@0", "B@4"], placements(twice, twiceRows).description)
    check("kimi placement: …and a later saying not on stdout yet WAITS rather than taking the earlier one",
          placements(twice, Array(twiceRows.prefix(3))) == ["A@0"],
          placements(twice, Array(twiceRows.prefix(3))).description)
    // Two thoughts before one step, and two text parts of one message.
    let pair = [item(.userText("q")), item(.thinking("A")), item(.thinking("B")),
                item(.toolUse(id: "X", name: "FetchURL", input: [:]))]
    check("kimi placement: two thoughts before one step both go before it, in order",
          placements(pair, [.toolUse(id: "X")]) == ["A@0", "B@1"])
    let parts = [item(.userText("q")), item(.thinking("A")), item(.assistantText("Part one.")),
                 item(.thinking("B")), item(.assistantText("Part two."))]
    check("kimi placement: a later part of the SAME stdout message anchors there, after the earlier one",
          placements(parts, [.text("Part one. Part two.")]) == ["A@0", "B@1"],
          placements(parts, [.text("Part one. Part two.")]).description)
}

// (e) The REAL CLIs, fed a scripted thought by the fake endpoint.
if let claude = binary("claude_code"), let server = FakeServer(think: true) {
    let home = anywhere.appendingPathComponent("sipai-thoughts-claude-\(UUID().uuidString.prefix(8))", isDirectory: true)
    let cfg = home.appendingPathComponent("cfg", isDirectory: true)
    let cwd = home.appendingPathComponent("cwd", isDirectory: true)
    try? fm.createDirectory(at: cfg, withIntermediateDirectories: true)
    try? fm.createDirectory(at: cwd, withIntermediateDirectories: true)
    let e = ["CLAUDE_CONFIG_DIR": cfg.path,
             "ANTHROPIC_BASE_URL": "http://127.0.0.1:\(server.port)",
             "ANTHROPIC_API_KEY": "sk-ant-harness-junk"]
    func messagesBody() -> [String: Any] {
        server.body(server.requests().last { ($0["body"] as? [String: Any])?["messages"] != nil })
    }
    let r = run(claude, ["-p", "What is new?", "--output-format", "stream-json", "--verbose"]
                + ChatOnlyArgv.claude(options: chat, snapshotFlagListed: true, thinkingDisplayAccepted: true),
                cwd: cwd, environment: e)
    let thinking = messagesBody()["thinking"] as? [String: Any]
    check("claude: the Chat only request asks for READABLE thinking (display: summarized)",
          thinking?["display"] as? String == "summarized", String(describing: thinking))
    let parsed = r.out.split(separator: "\n").flatMap {
        AgentEventParser.parse(line: String($0), fallbackCwd: cwd, includeThinking: true)
    }
    check("claude: the thought reaches stdout and parses as a .thinking",
          thoughts(parsed).contains { $0.contains("HARNESS-THOUGHT") }, String(r.out.prefix(200)))
    let transcripts = (fm.enumerator(at: cfg.appendingPathComponent("projects"), includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }) ?? []
    if let file = transcripts.first {
        check("claude: the transcript keeps the thought for a reopen",
              historyThoughts(AgentSessionScanner.readHistory(of: file, includeThinking: true))
                  .contains { $0.contains("HARNESS-THOUGHT") })
    } else {
        check("claude: the transcript keeps the thought for a reopen", false, "no transcript under \(cfg.path)")
    }
    server.clear()
    _ = run(claude, ["-p", "Again?", "--output-format", "stream-json", "--verbose"]
            + ChatOnlyArgv.claude(options: chat, snapshotFlagListed: true, thinkingDisplayAccepted: false),
            cwd: cwd, environment: e)
    // Claude's own display when nothing is asked is claude's to choose —
    // none on older builds, `updates` on newer ones — and is left alone.
    check("claude: without the flag the request is left on claude's own thinking display — summarized is asked for by the probe's verdict alone",
          (messagesBody()["thinking"] as? [String: Any])?["display"] as? String != "summarized",
          String(describing: messagesBody()["thinking"]))
    // An agent turn, as SipAI sends one: claude's own display (what the
    // Help answer calls short progress notes), and then the setting that
    // headless claude does not apply and SipAI applies for it.
    server.clear()
    _ = run(claude, ["-p", "Hello?", "--output-format", "stream-json", "--verbose"]
            + ChatOnlyArgv.claude(options: plain, snapshotFlagListed: true, thinkingDisplayAccepted: true),
            cwd: cwd, environment: e)
    let agentDisplay = (messagesBody()["thinking"] as? [String: Any])?["display"] as? String
    check("claude: an agent turn is left on claude's own display — never summarized unasked",
          agentDisplay != "summarized", String(describing: messagesBody()["thinking"]))
    if agentDisplay != "updates" {
        note("claude's headless thinking display is \(agentDisplay ?? "absent"), not `updates` — the Help answer on Compact view (short progress notes by default) may need new words")
    }
    let settingsFile = cfg.appendingPathComponent("settings.json")
    try? Data(#"{"showThinkingSummaries": true}"#.utf8).write(to: settingsFile)
    server.clear()
    _ = run(claude, ["-p", "Hello?", "--output-format", "stream-json", "--verbose"]
            + ChatOnlyArgv.claude(options: plain, snapshotFlagListed: true, thinkingDisplayAccepted: true),
            cwd: cwd, environment: e)
    let settingAlone = (messagesBody()["thinking"] as? [String: Any])?["display"] as? String
    if settingAlone == "summarized" {
        note("headless claude now applies showThinkingSummaries itself — SipAI's flag for it is no longer needed")
    } else {
        check("claude: with showThinkingSummaries on and no flag, headless claude asks for no readable display (the setting is not applied)",
              settingAlone == nil, String(describing: messagesBody()["thinking"]))
    }
    server.clear()
    let asks = ChatOnlyArgv.claudeAsksThinkingSummaries([(try? Data(contentsOf: settingsFile)) ?? Data()])
    _ = run(claude, ["-p", "Hello?", "--output-format", "stream-json", "--verbose"]
            + ChatOnlyArgv.claude(options: plain, snapshotFlagListed: true, thinkingDisplayAccepted: true,
                                  thinkingSummariesAsked: asks),
            cwd: cwd, environment: e)
    check("claude: with the setting on, the agent turn SipAI sends asks for summarized",
          asks && (messagesBody()["thinking"] as? [String: Any])?["display"] as? String == "summarized",
          String(describing: messagesBody()["thinking"]))
    server.stop()
    try? fm.removeItem(at: home)
} else {
    skip("claude over the fake endpoint, with a thought", "claude or python3 unavailable")
}

if let codex = binary("codex"), let server = FakeServer(think: true) {
    let home = codexHome(port: server.port)
    let cwd = home.appendingPathComponent("cwd", isDirectory: true)
    try? fm.createDirectory(at: cwd, withIntermediateDirectories: true)
    let personaFile = home.appendingPathComponent("persona.md")
    try? ChatOnlyPersona.ensureFile(at: personaFile)
    let r = run(codex, ["exec", "--json", "--skip-git-repo-check"]
                + ChatOnlyArgv.codex(options: chat, bornPlain: false, personaFile: personaFile.path)
                + ["What is new?"], cwd: cwd, environment: ["CODEX_HOME": home.path])
    let lines = r.out.split(separator: "\n").map(String.init)
    let asked = lines.flatMap { CodexEventParser.parse(line: $0, fallbackCwd: cwd, includeThinking: true).events }
    let notAsked = lines.flatMap { CodexEventParser.parse(line: $0, fallbackCwd: cwd).events }
    check("codex: a reasoning summary reaches stdout and parses as a .thinking",
          thoughts(asked).contains { $0.contains("HARNESS-THOUGHT") }, String(r.out.prefix(240)))
    check("codex: not asked, the same stdout carries no thought", thoughts(notAsked).isEmpty)
    let rollouts = (fm.enumerator(at: home.appendingPathComponent("sessions"), includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }) ?? []
    if let rollout = rollouts.first {
        let items = CodexSessionScanner.readHistory(of: rollout, root: home.appendingPathComponent("sessions"),
                                                    includeThinking: true)
        check("codex: the rollout keeps the summary for a reopen",
              historyThoughts(items).contains { $0.contains("HARNESS-THOUGHT") }, kinds(items).description)
    } else {
        check("codex: the rollout keeps the summary for a reopen", false, "no rollout under \(home.path)")
    }
    server.stop()
    try? fm.removeItem(at: home)
} else {
    skip("codex over the fake endpoint, with a thought", "codex or python3 unavailable")
}

if let kimi = binary("kimi"), let server = FakeServer(think: true) {
    let home = kimiHome(port: server.port)
    // The fake model declares it thinks, as a reasoning model does.
    if let handle = try? FileHandle(forWritingTo: home.appendingPathComponent("config.toml")) {
        handle.seekToEndOfFile()
        handle.write(Data("\n[models.\"fake/thinking\"]\nprovider = \"fake\"\nmodel = \"fake-model\"\nmax_context_size = 262144\ncapabilities = [ \"tool_use\", \"thinking\" ]\n".utf8))
        try? handle.close()
    }
    let cwd = home.appendingPathComponent("cwd", isDirectory: true)
    try? fm.createDirectory(at: cwd, withIntermediateDirectories: true)
    let r = run(kimi, ["--prompt", "What is new?", "--output-format", "stream-json", "--model", "fake/thinking"],
                cwd: cwd, environment: ["KIMI_CODE_HOME": home.path])
    check("kimi: print-mode stdout carries NO thought — the reason SipAI reads it off the wire",
          r.status == 0 && !r.out.contains("HARNESS-THOUGHT"), String(r.out.prefix(200)))
    if let sid = kimiSessionId(r.out), let dir = kimiSessionDir(home: home, id: sid) {
        let wire = dir.appendingPathComponent("agents/main/wire.jsonl")
        check("kimi: the wire keeps the thought, and the reader reads it when asked",
              historyThoughts(KimiSessionScanner.readHistory(of: wire, includeThinking: true))
                  .contains { $0.contains("HARNESS-THOUGHT") })
        check("kimi: not asked, the reader reads none",
              historyThoughts(KimiSessionScanner.readHistory(of: wire)).isEmpty)
        // What the runner does at turn end: the REAL wire's turn against
        // the REAL stdout's rows.
        let stdoutRows: [KimiSessionScanner.LiveRow] = r.out.split(separator: "\n").flatMap {
            KimiEventParser.parse(line: String($0), fallbackCwd: cwd)
        }.map { event in
            switch event.kind {
            case .toolUse(let id, _, _): return .toolUse(id: id)
            case .toolResult: return .toolResult
            case .assistantText(let text): return .text(text)
            default: return .other
            }
        }
        let placements = KimiSessionScanner.thoughtPlacements(
            wireItems: KimiSessionScanner.readHistory(of: wire, maxTurns: 1, includeThinking: true),
            turnRows: stdoutRows, alreadyPlaced: 0, final: true)
        check("kimi: the real wire's thought lands before the real stdout's answer",
              placements.count == 1 && placements[0].at == 0 && placements[0].text.contains("HARNESS-THOUGHT"),
              placements.map { "\($0.at): \($0.text.prefix(40))" }.description)
    } else {
        check("kimi: the wire keeps the thought, and the reader reads it when asked", false,
              "no session: \(String(r.out.prefix(200)))")
    }
    server.stop()
    try? fm.removeItem(at: home)
} else {
    skip("kimi over the fake endpoint, with a thought", "kimi or python3 unavailable")
}

// ====================================================================
print("9. LIVE — one real Chat only turn, one Default turn and one web lookup per agent (SIPAI_CHATONLY_LIVE=1)")

/// A current question, so the lookup is the model's own call to make.
let liveWebQuestion = "What is the latest stable release of Python? Look it up on the web and cite the page."
/// The page the kimi lookup is asked to open, and the spellings a fetch
/// of it may carry.
let kimiLookupPage = "https://www.python.org/downloads/"
let kimiLookupPageSpellings = [kimiLookupPage, String(kimiLookupPage.dropLast())]

// What the live kimi check judges, pinned token-free over stdout in the
// parser's documented shape: the asked page back (a string result), a
// guessed page's 404 (text blocks), another tool's failure ignored.
let kimiLookupStdout = [
    #"{"role":"assistant","content":"","tool_calls":[{"type":"function","id":"tc_1","function":{"name":"FetchURL","arguments":"{\"url\":\"https://www.python.org/downloads/\"}"}},{"type":"function","id":"tc_2","function":{"name":"FetchURL","arguments":"{\"url\":\"https://www.python.org/downloads/release/python-3160/\"}"}}]}"#,
    #"{"role":"tool","tool_call_id":"tc_1","content":"Python 3.15.1 is the newest"}"#,
    #"{"role":"tool","tool_call_id":"tc_2","content":[{"type":"text","text":"Failed to fetch URL. Status: 404"}]}"#,
    #"{"role":"assistant","content":"","tool_calls":[{"type":"function","id":"tc_3","function":{"name":"Shell","arguments":"{}"}}]}"#,
    #"{"role":"tool","tool_call_id":"tc_3","content":"Failed to fetch"}"#,
    #"{"role":"assistant","content":"Python 3.15.1"}"#,
].joined(separator: "\n")
let kimiLookupFetches = kimiFetches(kimiLookupStdout)
check("kimiFetches pairs each FetchURL call with its result — a string, or text blocks — and ignores other tools",
      kimiLookupFetches.map { "\($0.url) \($0.failed)" }
        == ["https://www.python.org/downloads/ false", "https://www.python.org/downloads/release/python-3160/ true"],
      kimiLookupFetches.map { "\($0.url) \($0.failed)" }.joined(separator: "; "))
check("kimi lookup verdict: the asked page back and a guessed page's 404 pass",
      kimiLookupOK(fetches: kimiLookupFetches, asked: kimiLookupPageSpellings, refused: false, fetched: true))
check("kimi lookup verdict: the asked page failing fails",
      !kimiLookupOK(fetches: [(kimiLookupPage, true)], asked: kimiLookupPageSpellings, refused: false, fetched: true))
check("kimi lookup verdict: a refusal fails",
      !kimiLookupOK(fetches: kimiLookupFetches, asked: kimiLookupPageSpellings, refused: true, fetched: true))
check("kimi lookup verdict: every fetch failing fails, however the model spelled the page",
      !kimiLookupOK(fetches: [("https://python.org/downloads/", true)], asked: kimiLookupPageSpellings, refused: false, fetched: true))
check("kimi lookup verdict: a search with no page fetched passes",
      kimiLookupOK(fetches: [], asked: kimiLookupPageSpellings, refused: false, fetched: true))
check("kimi lookup verdict: no lookup at all fails",
      !kimiLookupOK(fetches: [], asked: kimiLookupPageSpellings, refused: false, fetched: false))

if !liveTurns {
    skip("real turns", "set SIPAI_CHATONLY_LIVE=1 (spends tokens on each installed CLI)")
} else {
    let scratch = runFolder
        .appendingPathComponent("sipai-chatonly-live-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
    if let claude = binary("claude_code") {
        let first = run(claude, ["-p", "Reply with the single word OK.", "--output-format", "stream-json", "--verbose",
                                 "--model", "haiku", "--effort", "low"]
                        + ChatOnlyArgv.claude(options: chat, snapshotFlagListed: true), cwd: scratch, timeout: 300)
        func contextTokens(_ out: String) -> Int? {
            var last: Int? = nil
            for line in out.split(separator: "\n") where line.contains("\"type\":\"assistant\"") {
                guard let start = line.firstIndex(of: "{") else { continue }
                let o = object(String(line[start...]))
                let usage = ((o["message"] as? [String: Any])?["usage"] as? [String: Any]) ?? [:]
                let n = ((usage["input_tokens"] as? Int) ?? 0) + ((usage["cache_creation_input_tokens"] as? Int) ?? 0)
                    + ((usage["cache_read_input_tokens"] as? Int) ?? 0)
                if n > 0 { last = n }
            }
            return last
        }
        let chatTokens = contextTokens(first.out)
        check("claude live: the Chat only turn ran (exit 0)", first.status == 0, String(first.out.prefix(200)))
        check("claude live: context ≤ 3,000 tokens (measured 897 with the persona)", (chatTokens ?? 99_999) <= 3_000, "\(chatTokens ?? -1)")
        if let sid = sessionId(first.out) {
            let second = run(claude, ["-p", "And again, one word.", "--output-format", "stream-json", "--verbose",
                                      "--model", "haiku", "--effort", "low", "--resume", sid]
                             + ChatOnlyArgv.claude(options: plain, snapshotFlagListed: true), cwd: scratch, timeout: 300)
            let defaultTokens = contextTokens(second.out)
            check("claude live: the Default turn on the same session ran with the full prompt (> 5,000 tokens)",
                  second.status == 0 && (defaultTokens ?? 0) > 5_000, "\(defaultTokens ?? -1)")
        }
        // The web lookup: a web tool is CALLED and its result is not an
        // error (a refusal for want of an approver would be one).
        let web = run(claude, ["-p", liveWebQuestion, "--output-format", "stream-json", "--verbose",
                               "--model", "haiku", "--effort", "low"]
                      + ChatOnlyArgv.claude(options: chat, snapshotFlagListed: true), cwd: scratch, timeout: 300)
        var webCalls: [String] = []
        var webErrors: [String] = []
        for line in web.out.split(separator: "\n") {
            guard let start = line.firstIndex(of: "{") else { continue }
            let o = object(String(line[start...]))
            let content = ((o["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
            for block in content {
                if block["type"] as? String == "tool_use", let name = block["name"] as? String { webCalls.append(name) }
                if block["type"] as? String == "tool_result", block["is_error"] as? Bool == true {
                    let c = block["content"]
                    webErrors.append((c as? String) ?? String(describing: c))
                }
            }
        }
        check("claude live: a current question runs a web lookup in Chat only, and it is not refused",
              web.status == 0 && webCalls.contains { ["WebSearch", "WebFetch"].contains($0) } && webErrors.isEmpty,
              "calls \(webCalls) errors \(webErrors.map { String($0.prefix(100)) })")
        note("claude live web answer: " + String((web.out.split(separator: "\n").last { $0.contains("\"type\":\"result\"") }
            .map { (object(String($0))["result"] as? String) ?? "" } ?? "?").prefix(300)))
    }
    if let codex = binary("codex") {
        let first = run(codex, ["exec", "--json", "--skip-git-repo-check", "-c", "model_reasoning_effort=\"low\""]
                        + ChatOnlyArgv.codex(options: chat, bornPlain: false, personaFile: SipaiPaths.chatOnlyInstructionsFile.path)
                        + ["Reply with the single word OK."], cwd: scratch, timeout: 300)
        check("codex live: the Chat only turn ran (exit 0)", first.status == 0, String(first.out.prefix(200)))
        note("codex live usage: " + (first.out.split(separator: "\n").last { $0.contains("turn.completed") }.map(String.init) ?? "?"))
        if let tid = threadId(first.out) {
            try? ChatOnlyPersona.ensureFile(at: SipaiPaths.chatOnlyInstructionsFile)
            let second = run(codex, ["exec", "resume", "--json", "--skip-git-repo-check", "-c", "model_reasoning_effort=\"low\"", tid, "And again, one word."],
                             cwd: scratch, timeout: 300)
            check("codex live: the Default turn on the same thread ran (exit 0)", second.status == 0, String(second.out.prefix(200)))
            note("codex live default usage: " + (second.out.split(separator: "\n").last { $0.contains("turn.completed") }.map(String.init) ?? "?"))
        }
        let web = run(codex, ["exec", "--json", "--skip-git-repo-check", "-c", "model_reasoning_effort=\"low\""]
                      + ChatOnlyArgv.codex(options: chat, bornPlain: false, personaFile: SipaiPaths.chatOnlyInstructionsFile.path)
                      + [liveWebQuestion], cwd: scratch, timeout: 300)
        let searched = web.out.split(separator: "\n").contains { $0.contains("\"item.completed\"") && $0.contains("\"type\":\"web_search\"") }
        check("codex live: a current question runs a web search in Chat only", web.status == 0 && searched,
              String(web.out.prefix(200)))
        note("codex live web answer: " + String((web.out.split(separator: "\n").last { $0.contains("\"agent_message\"") }
            .map { ((object(String($0))["item"] as? [String: Any])?["text"] as? String) ?? "" } ?? "?").prefix(300)))
    }
    if let kimi = binary("kimi") {
        note("kimi live: the first turn goes through the server in the app; here the policy file is exercised on a resumed session")
        let first = run(kimi, ["--prompt", "Reply with the single word OK.", "--output-format", "stream-json"], cwd: scratch, timeout: 300)
        check("kimi live: an agent turn ran (exit 0)", first.status == 0, String(first.out.prefix(200)))
        if let sid = kimiSessionId(first.out), let dir = KimiSessionScanner.sessionDirectory(forId: sid) {
            let file = KimiToolPolicy.disabledFile(sessionDir: dir)
            let names = KimiToolPolicy.namesToDisable(
                sessionSnapshot: KimiToolPolicy.names(fromWire: dir.appendingPathComponent("agents/main/wire.jsonl")),
                storeSnapshot: nil)
            try? KimiToolPolicy.write(names: names, to: file)
            let second = run(kimi, ["--prompt", "And again, one word.", "--output-format", "stream-json", "--session", sid], cwd: scratch, timeout: 300)
            // The web lookup, under the same policy file: a page fetch
            // (a kimi with a search provider may search first).
            let web = run(kimi, ["--prompt", "Open \(kimiLookupPage) and tell me the newest Python version listed there.",
                                 "--output-format", "stream-json", "--session", sid], cwd: scratch, timeout: 300)
            try? KimiToolPolicy.restore(.absent, at: file)
            check("kimi live: the Chat only (policy file) turn ran (exit 0)", second.status == 0, String(second.out.prefix(200)))
            let fetched = web.out.contains("\"FetchURL\"") || web.out.contains("\"WebSearch\"")
            let fetches = kimiFetches(web.out)
            let refused = web.out.contains("Refusing to fetch")
            check("kimi live: a web lookup runs in Chat only, and the page asked for comes back",
                  web.status == 0 && kimiLookupOK(fetches: fetches, asked: kimiLookupPageSpellings, refused: refused, fetched: fetched),
                  fetches.map { "\($0.url) \($0.failed ? "failed" : "ok")" }.joined(separator: "; ")
                    + " — " + String(web.out.prefix(200)))
            for f in fetches where f.failed && !kimiLookupPageSpellings.contains(f.url) {
                note("kimi live: a page the model chose itself did not load (\(f.url))")
            }
            note("kimi live: probe session \(sid) is rooted in a temp folder (scratch to SipAI); delete it by hand if wanted")
        }
    }
}

// ====================================================================
print("9b. LIVE THOUGHTS — one real Chat only web lookup per agent (SIPAI_CHATONLY_LIVE_THOUGHTS=1)")

/// The rows the transcript would group, from a turn's parsed events.
func activityRows(_ events: [StreamEvent]) -> [ChatOnlyActivity.Row] {
    // Each call's result, as the transcript's pairing hands it over.
    var results: [String: String] = [:]
    for event in events {
        if case .toolResult(let id, let output, _) = event.kind, results[id] == nil { results[id] = output }
    }
    return [.turnStart(chatOnly: true)] + events.map { event -> ChatOnlyActivity.Row in
        switch event.kind {
        case .thinking(let text): return .thought(text)
        case .toolUse(let id, let name, let input):
            return .toolUse(name: name, title: name, input: input, resultText: results[id])
        case .toolResult: return .toolResult
        case .assistantText(let text): return .words(text)
        case .error(let message), .interrupted(let message): return .outcome(message)
        case .compaction: return .notice("")
        case .userMessage, .shellOutput: return .answerStart
        case .systemInit: return .turnBoundary
        case .result: return .invisible
        }
    }
}
/// What the line would have said, step by step, and how it settled.
func describeLine(_ rows: [ChatOnlyActivity.Row]) -> String {
    let plan = ChatOnlyActivity.plan(rows, turnRunning: false)
    return plan.groups.map { group in
        let live = group.steps.compactMap(ChatOnlyActivity.livePhrase(for:))
            .map { "“\($0.prefix(70))”" }.joined(separator: " → ")
        return "[\(live)] ⇒ \(ChatOnlyActivity.summaryText(ChatOnlyActivity.summary(of: group.steps)))"
    }.joined(separator: " | ")
}

/// What a `claude -p` turn's stream says of the model's thinking. Whether it
/// thinks at all is the model's choice — at a modest effort a plain lookup
/// can carry no thinking block — while the words in a block are what
/// `--thinking-display summarized` brings. So a turn with no block says
/// nothing of the flag, and blocks without a word are the failure.
enum ClaudeThinking: Equatable { case none, blank(Int), readable(Int) }
func claudeThinking(_ out: String) -> ClaudeThinking {
    let blocks = out.split(separator: "\n").filter { $0.contains("\"thinking\"") }.map { object(String($0)) }
        // A subagent's stream is not the turn's.
        .filter { $0["type"] as? String == "assistant" && !($0["parent_tool_use_id"] is String) }
        .flatMap { (($0["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? [] }
        .filter { $0["type"] as? String == "thinking" }
    let readable = blocks.filter { !(($0["thinking"] as? String) ?? "").isEmpty }.count
    if blocks.isEmpty { return .none }
    return readable == 0 ? .blank(blocks.count) : .readable(readable)
}
// Pinned token-free over records in claude's stream-json shape.
let claudeLookupRecords = [
    #"{"type":"system","subtype":"init","session_id":"s","model":"claude-opus-5-6"}"#,
    #"{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"tool_use","id":"t1","name":"WebSearch","input":{"query":"latest thinking on Python"}}]}}"#,
    #"{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"text","text":"Python 3.15.3"}]}}"#,
]
func claudeThought(_ words: String, parent: String = "null") -> String {
    #"{"type":"assistant","parent_tool_use_id":\#(parent),"message":{"content":[{"type":"thinking","thinking":"\#(words)","signature":"c2ln"}]}}"#
}
check("claude thinking verdict: a lookup the model did not think on says nothing of the flag",
      claudeThinking(claudeLookupRecords.joined(separator: "\n")) == .none)
check("claude thinking verdict: a block that came back blank is the failure",
      claudeThinking((claudeLookupRecords + [claudeThought("")]).joined(separator: "\n")) == .blank(1))
check("claude thinking verdict: a block with words is readable, a blank one beside it or not",
      claudeThinking((claudeLookupRecords + [claudeThought(""), claudeThought("Check the page.")])
        .joined(separator: "\n")) == .readable(1))
check("claude thinking verdict: a subagent's thoughts are not the turn's",
      claudeThinking((claudeLookupRecords + [claudeThought("Look.", parent: #""toolu_1""#)])
        .joined(separator: "\n")) == .none)

if !liveThoughts {
    skip("real thought turns", "set SIPAI_CHATONLY_LIVE_THOUGHTS=1 (spends tokens on each installed CLI)")
} else {
    let scratch = runFolder
        .appendingPathComponent("sipai-chatonly-thoughts-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)

    if liveThoughtAgents.contains("claude_code"), let claude = binary("claude_code") {
        let accepted = ChatOnlyAvailability.acceptsThinkingDisplay(
            probeOutput: run(claude, ChatOnlyAvailability.thinkingDisplayProbeArguments, timeout: 30).out)
        // At a stated effort: a model's own default can be too low for it to
        // think on a lookup.
        let web = run(claude, ["-p", liveWebQuestion, "--output-format", "stream-json", "--verbose", "--effort", "high"]
                      + ChatOnlyArgv.claude(options: chat, snapshotFlagListed: true,
                                            thinkingDisplayAccepted: accepted),
                      cwd: scratch, timeout: 600)
        let events = web.out.split(separator: "\n").flatMap {
            AgentEventParser.parse(line: String($0), fallbackCwd: scratch, includeThinking: true)
        }
        let rows = activityRows(events)
        let plan = ChatOnlyActivity.plan(rows, turnRunning: false)
        check("claude live: the Chat only lookup ran (exit 0)", web.status == 0, String(web.out.prefix(200)))
        if claudeThinking(web.out) == .none {
            note("claude live: the model did not think on this turn, so there is nothing to read")
        } else {
            check("claude live: --thinking-display summarized brings the thoughts back READABLE",
                  !thoughts(events).isEmpty, "\(claudeThinking(web.out)), \(thoughts(events).count) drawn")
        }
        check("claude live: the thoughts and lookups group into a line above the answer",
              !plan.groups.isEmpty, describeLine(rows))
        note("claude live line: " + describeLine(rows))
        for t in thoughts(events).prefix(3) { note("claude live thought: " + String(t.prefix(160)).replacingOccurrences(of: "\n", with: " ")) }
        // The run's transcript sits under a temp folder (scratch to SipAI);
        // remove it so nothing of the probe is left in the store.
        if let sid = sessionId(web.out) {
            let projects = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
            for dir in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
                let file = dir.appendingPathComponent("\(sid).jsonl")
                if fm.fileExists(atPath: file.path) {
                    if !thoughts(events).isEmpty {
                        check("claude live: the transcript keeps the thoughts for a reopen",
                              !historyThoughts(AgentSessionScanner.readHistory(of: file, includeThinking: true)).isEmpty)
                    }
                    try? fm.removeItem(at: file)
                    try? fm.removeItem(at: dir.appendingPathComponent(sid))
                }
            }
        }
    } else if !liveThoughtAgents.contains("claude_code") {
        skip("claude live thoughts", "not in SIPAI_CHATONLY_LIVE_AGENTS")
    } else {
        skip("claude live thoughts", "claude is not installed")
    }

    if liveThoughtAgents.contains("codex"), let codex = binary("codex") {
        try? ChatOnlyPersona.ensureFile(at: SipaiPaths.chatOnlyInstructionsFile)
        // The summaries switch rides the shipped Chat only argv
        // (`ChatOnlyArgv.codexThinkingSummaries`), not this call.
        let web = run(codex, ["exec", "--json", "--skip-git-repo-check",
                              "-c", "model_reasoning_effort=\"medium\""]
                      + ChatOnlyArgv.codex(options: chat, bornPlain: false,
                                           personaFile: SipaiPaths.chatOnlyInstructionsFile.path)
                      + [liveWebQuestion], cwd: scratch, timeout: 600)
        let lines = web.out.split(separator: "\n").map(String.init)
        let events = lines.flatMap { CodexEventParser.parse(line: $0, fallbackCwd: scratch, includeThinking: true).events }
        let reasoningItems = lines.filter { $0.contains("\"type\":\"reasoning\"") }.count
        check("codex live: the Chat only lookup ran (exit 0)", web.status == 0, String(web.out.prefix(200)))
        // A model that did not reason left nothing to summarise: what
        // the argv asks for is pinned token-free above, and a turn whose
        // reasoning tokens are 0 says nothing about it.
        let reasoningTokens = codexReasoningTokens(web.out)
        if reasoningTokens == 0 {
            note("codex live: the model spent no reasoning tokens on this turn, so there is no summary to read")
        } else {
            check("codex live: the shipped argv brings reasoning summaries back READABLE",
                  !thoughts(events).isEmpty,
                  "\(reasoningItems) reasoning item(s), \(thoughts(events).count) readable, "
                    + (reasoningTokens.map { "\($0) reasoning tokens" } ?? "no reasoning_output_tokens reported"))
        }
        let codexRows = activityRows(events)
        let codexSteps = ChatOnlyActivity.plan(codexRows, turnRunning: false).groups.flatMap(\.steps)
        check("codex live: every lookup in the line names what it looked up (code mode's result supplies it)",
              !codexSteps.isEmpty && !codexSteps.contains(.search(query: "")) && !codexSteps.contains(.read(url: "")),
              describeLine(codexRows))
        note("codex live line: " + describeLine(activityRows(events)))
        for t in thoughts(events).prefix(3) { note("codex live thought: " + String(t.prefix(160)).replacingOccurrences(of: "\n", with: " ")) }
    } else if !liveThoughtAgents.contains("codex") {
        skip("codex live thoughts", "not in SIPAI_CHATONLY_LIVE_AGENTS")
    } else {
        skip("codex live thoughts", "codex is not installed")
    }

    if liveThoughtAgents.contains("kimi"), let kimi = binary("kimi") {
        // A resumed session under the policy file — the app's path for
        // every kimi Chat only turn but a new session's first.
        let first = run(kimi, ["--prompt", "Reply with the single word OK.", "--output-format", "stream-json"],
                        cwd: scratch, timeout: 300)
        if let sid = kimiSessionId(first.out), let dir = KimiSessionScanner.sessionDirectory(forId: sid) {
            let file = KimiToolPolicy.disabledFile(sessionDir: dir)
            let wire = dir.appendingPathComponent("agents/main/wire.jsonl")
            let names = KimiToolPolicy.namesToDisable(
                sessionSnapshot: KimiToolPolicy.names(fromWire: wire), storeSnapshot: nil)
            try? KimiToolPolicy.write(names: names, to: file)
            let web = run(kimi, ["--prompt", "Open https://www.python.org/downloads/ and tell me the newest Python version listed there.",
                                 "--output-format", "stream-json", "--session", sid], cwd: scratch, timeout: 600)
            try? KimiToolPolicy.restore(.absent, at: file)
            let stdoutEvents = web.out.split(separator: "\n").flatMap {
                KimiEventParser.parse(line: String($0), fallbackCwd: scratch)
            }
            let turn = KimiSessionScanner.readHistory(of: wire, maxTurns: 1, includeThinking: true)
            let wireThoughts = historyThoughts(turn)
            let rows: [KimiSessionScanner.LiveRow] = stdoutEvents.map { event in
                switch event.kind {
                case .toolUse(let id, _, _): return .toolUse(id: id)
                case .toolResult: return .toolResult
                case .assistantText(let text): return .text(text)
                default: return .other
                }
            }
            let placements = KimiSessionScanner.thoughtPlacements(wireItems: turn, turnRows: rows,
                                                                  alreadyPlaced: 0, final: true)
            check("kimi live: the Chat only lookup ran (exit 0)", web.status == 0, String(web.out.prefix(200)))
            check("kimi live: stdout carried no thought, the wire did",
                  thoughts(stdoutEvents).isEmpty && !wireThoughts.isEmpty, "\(wireThoughts.count) on the wire")
            check("kimi live: every wire thought finds its place among the stdout rows",
                  placements.count == wireThoughts.count, "\(placements.count) of \(wireThoughts.count)")
            // The live turn as the runner leaves it: stdout's events with
            // the thoughts inserted where the placements say.
            var placed = stdoutEvents
            for p in placements { placed.insert(StreamEvent(kind: .thinking(text: p.text)), at: p.at) }
            let lineRows = activityRows(placed)
            check("kimi live: the thoughts and lookups group into a line above the answer",
                  !ChatOnlyActivity.plan(lineRows, turnRunning: false).groups.isEmpty, describeLine(lineRows))
            note("kimi live line: " + describeLine(lineRows))
            for t in wireThoughts.prefix(2) { note("kimi live thought: " + String(t.prefix(160)).replacingOccurrences(of: "\n", with: " ")) }
            note("kimi live: probe session \(sid) is rooted in a temp folder (scratch to SipAI)")
        } else {
            check("kimi live: a session to run the Chat only turn in", false, String(first.out.prefix(200)))
        }
    } else if !liveThoughtAgents.contains("kimi") {
        skip("kimi live thoughts", "not in SIPAI_CHATONLY_LIVE_AGENTS")
    } else {
        skip("kimi live thoughts", "kimi is not installed")
    }
}

// ====================================================================
print("")
print("\(checks) checks, \(failures) failures")
if failures > 0 {
    print("Files to look at: SipAI/Models/AgentLaunchOptions.swift (ChatOnlyArgv / ChatOnlyAvailability),")
    print("  Models/KimiToolPolicy.swift, Models/KimiWebTurn.swift, Models/AttachmentInline.swift,")
    print("  Models/AgentRunner.swift, Views/Chat/AgentComposer.swift, Views/Chat/AgentSessionView.swift")
}
exit(failures == 0 ? 0 : 1)
