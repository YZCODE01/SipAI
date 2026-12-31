import Foundation

var checks = 0
var failures = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    checks += 1
    if !ok { failures += 1 }
    print("  \(ok ? "ok  " : "FAIL") \(label)\(ok || detail.isEmpty ? "" : " — \(detail)")")
}
func note(_ text: String) { print("  NOTE \(text)") }

let sourceRoot = CommandLine.arguments[1]
let standIn = CommandLine.arguments[2]
let claudeBinary = ProcessInfo.processInfo.environment["SIPAI_CLAUDE_BINARY"] ?? ""
func read(_ path: String) -> String {
    (try? String(contentsOfFile: sourceRoot + "/" + path, encoding: .utf8)) ?? ""
}

// MARK: - 1. The rule, over claude's own words

print("1. The rule, over claude's own words")

/// Every run of printable text in the installed claude that holds `needle`.
func textRuns(holding needle: String, in path: String) -> [String] {
    guard let data = FileManager.default.contents(atPath: path) else { return [] }
    var runs: [String] = []
    var current: [UInt8] = []
    let wanted = Array(needle.utf8)
    func flush() {
        if current.count >= wanted.count,
           String(decoding: current, as: UTF8.self).contains(needle) {
            runs.append(String(decoding: current, as: UTF8.self))
        }
        current.removeAll(keepingCapacity: true)
    }
    for byte in data {
        if (0x20...0x7E).contains(byte) || byte >= 0x80 { current.append(byte) } else { flush() }
    }
    flush()
    return runs
}

// Two sentences as claude's program holds them: the one refusing the session
// on this sign-in, and the one it adds for `--print`, which alone names the
// flag. How claude joins them was never seen — the refusal needs two sign-ins
// and a rollout of Anthropic's — so only the flag's name decides.
let refusal = "Nothing was sent: this session can't continue on your current sign-in. To continue it here, sign in "
    + "again with the account or API key it belongs to. To keep your current sign-in, start a new session"
    + ". To continue on the current sign-in, add --allow-account-switch (same session)"
check("claude's words naming the flag are read as its refusal", ClaudeAccountSwitch.refused(refusal))
check("…and still are in the last 500 characters of a longer stderr, which is what the runner keeps of one",
      ClaudeAccountSwitch.refused(String((String(repeating: "warning: something else\n", count: 40) + refusal)
          .suffix(500))))
check("…and other words a turn fails with are not",
      !ClaudeAccountSwitch.refused("Nothing was sent: the main conversation did not accept the message.")
      && !ClaudeAccountSwitch.refused("Nothing was sent: this session can't continue on your current sign-in. "
          + "ANTHROPIC_PROFILE or a workload identity sets that sign-in, so a claude.ai login won't take its place.")
      && !ClaudeAccountSwitch.refused("API Error: Connection refused") && !ClaudeAccountSwitch.refused(nil))
if FileManager.default.isExecutableFile(atPath: claudeBinary) {
    let program = URL(fileURLWithPath: claudeBinary).resolvingSymlinksInPath().path
    let named = textRuns(holding: "add " + ClaudeAccountSwitch.allowFlag, in: program)
    check("the installed claude still names the flag in its refusal to continue on this sign-in",
          !named.isEmpty && !textRuns(holding: "this session can't continue on your current sign-in", in: program).isEmpty,
          program)
    let copy = textRuns(holding: ClaudeAccountSwitch.copyFlag + " to continue in a copy", in: program)
    check("…and its own copy by the flag SipAI's copy passes", !copy.isEmpty)
} else {
    print("  SKIP no claude executable")
}

// MARK: - 2. The real claude, through the stand-in endpoint

print("2. The real claude, through the stand-in endpoint (token-free)")

func runChild(_ arguments: [String], environment: [String: String], directory: URL) -> (status: Int32, lines: [String]) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: claudeBinary)
    p.arguments = arguments
    p.environment = environment
    p.currentDirectoryURL = directory
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return (-1, []) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 120) { if p.isRunning { p.terminate() } }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
}

func sessionId(_ lines: [String]) -> String? {
    for line in lines {
        if let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
           o["type"] as? String == "system", o["subtype"] as? String == "init" { return o["session_id"] as? String }
    }
    return nil
}

func userWords(ofSession id: String, under config: URL) -> [String] {
    let projects = config.appendingPathComponent("projects")
    let file = ((try? FileManager.default.subpathsOfDirectory(atPath: projects.path)) ?? [])
        .first { $0.hasSuffix(id + ".jsonl") }
    guard let file, let text = try? String(contentsOf: projects.appendingPathComponent(file), encoding: .utf8)
    else { return [] }
    return text.split(separator: "\n").compactMap { line in
        guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              o["type"] as? String == "user", let m = o["message"] as? [String: Any] else { return nil }
        return m["content"] as? String
    }
}

/// The uuids of a session's answers, oldest first: the entry an earlier
/// message edited in place is resumed at is the answer above it.
func answerEntries(ofSession id: String, under config: URL) -> [String] {
    let projects = config.appendingPathComponent("projects")
    let file = ((try? FileManager.default.subpathsOfDirectory(atPath: projects.path)) ?? [])
        .first { $0.hasSuffix(id + ".jsonl") }
    guard let file, let text = try? String(contentsOf: projects.appendingPathComponent(file), encoding: .utf8)
    else { return [] }
    return text.split(separator: "\n").compactMap { line in
        guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              o["type"] as? String == "assistant" else { return nil }
        return o["uuid"] as? String
    }
}

if !FileManager.default.isExecutableFile(atPath: claudeBinary) {
    print("  SKIP no claude executable")
} else {
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("sipai-accountswitch-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    let records = tmp.appendingPathComponent("records"), config = tmp.appendingPathComponent("config"),
        folder = tmp.appendingPathComponent("work")
    for dir in [records, config, folder] { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    defer { try? FileManager.default.removeItem(at: tmp) }
    let server = Process()
    server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    server.arguments = ["python3", "-I", standIn, records.path]
    server.currentDirectoryURL = tmp
    let serverOut = Pipe()
    server.standardOutput = serverOut
    server.standardError = FileHandle.nullDevice
    try? server.run()
    defer { server.terminate() }
    var port = 0
    var buffer = Data()
    while port == 0 {
        let chunk = serverOut.fileHandleForReading.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        for line in String(decoding: buffer, as: UTF8.self).split(separator: "\n") where line.hasPrefix("PORT=") {
            port = Int(line.dropFirst(5)) ?? 0
        }
    }
    check("the stand-in is listening", port > 0)
    var environment = ProcessInfo.processInfo.environment.filter { key, _ in
        !key.hasPrefix("CLAUDE") && !key.hasPrefix("ANTHROPIC_")
            && !["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"].contains(key.uppercased())
    }
    environment["CLAUDE_CONFIG_DIR"] = config.path
    environment["ANTHROPIC_BASE_URL"] = "http://127.0.0.1:\(port)"
    environment["ANTHROPIC_API_KEY"] = "sk-ant-harness-junk"
    environment["NO_PROXY"] = "127.0.0.1,localhost"
    // What claude lists for itself, whatever its program's text looks like.
    let help = runChild(["--help"], environment: environment, directory: folder).lines.joined(separator: "\n")
    check("the installed claude lists both flags in its --help",
          help.contains(ClaudeAccountSwitch.allowFlag) && help.contains(ClaudeAccountSwitch.copyFlag),
          "\(help.count) characters of help")
    let base = ["--output-format", "stream-json", "--verbose", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#]
    let first = runChild(["-p", "ALPHA first message."] + base, environment: environment, directory: folder)
    let id = sessionId(first.lines) ?? ""
    _ = runChild(["-p", "BRAVO second message."] + base + ["--resume", id], environment: environment, directory: folder)
    // Continue on this account: the same resume, with the flag.
    let allowed = runChild(["-p", "CHARLIE on this account."] + base
                           + ["--resume", id, ClaudeAccountSwitch.allowFlag],
                           environment: environment, directory: folder)
    check("a resume carrying the flag runs, in the same session",
          allowed.status == 0 && sessionId(allowed.lines) == id, "exit \(allowed.status)")
    let before = userWords(ofSession: id, under: config)
    // Continue in a copy: a new session's first send, as SipAI makes it.
    let copied = runChild(["-p", "DELTA in the copy."] + base + ["--resume", id, ClaudeAccountSwitch.copyFlag],
                          environment: environment, directory: folder)
    let copyId = sessionId(copied.lines) ?? ""
    check("claude's own copy is a new session", copied.status == 0 && !copyId.isEmpty && copyId != id,
          "exit \(copied.status)")
    let copyWords = userWords(ofSession: copyId, under: config)
    check("…holding the conversation, and the message sent with it",
          copyWords == ["ALPHA first message.", "BRAVO second message.", "CHARLIE on this account.",
                        "DELTA in the copy."], "\(copyWords)")
    check("…and the session itself is left as it was", userWords(ofSession: id, under: config) == before,
          "\(userWords(ofSession: id, under: config))")
    // An earlier message edited in place, continued in a copy: the copy is
    // made from the entry above it, as the session itself would resume.
    let entry = answerEntries(ofSession: id, under: config).first ?? ""
    let edited = runChild(["-p", "BRAVO edited."] + base
                          + ["--resume", id, "--resume-session-at", entry, ClaudeAccountSwitch.copyFlag],
                          environment: environment, directory: folder)
    let editedId = sessionId(edited.lines) ?? ""
    let editedWords = userWords(ofSession: editedId, under: config)
    check("a copy made from an earlier entry leaves out the turns below it",
          edited.status == 0 && !entry.isEmpty && editedId != id
          && editedWords == ["ALPHA first message.", "BRAVO edited."], "exit \(edited.status) \(editedWords)")
    check("…and the session is still as it was", userWords(ofSession: id, under: config) == before,
          "\(userWords(ofSession: id, under: config))")
}

// MARK: - 3. The wiring

print("3. The wiring, read off the sources")
let runner = read("SipAI/Models/AgentRunner.swift")
let runnerSide = read("SipAI/Models/ClaudeAccountSwitch+Runner.swift")
let options = read("SipAI/Models/AgentLaunchOptions.swift")
let config = read("SipAI/Models/ConfigManager.swift")
let view = read("SipAI/Views/Chat/AgentSessionView.swift")
/// The text of `text` from the first `from` up to the next `to` after it.
func span(_ text: String, from: String, to: String) -> String {
    guard let start = text.range(of: from),
          let end = text.range(of: to, range: start.upperBound..<text.endIndex) else { return "" }
    return String(text[start.lowerBound..<end.lowerBound])
}
check("the runner keeps a claude turn's message, and a send takes the offer away",
      runner.contains("dismissAccountSwitchOffer()\n        turnRequest = isClaude && command == nil "
                      + "&& shellCommand == nil ? (text, options, images) : nil"))
check("a claude turn's failure is read for the refusal at its result and at its end",
      runner.contains("noteAccountSwitchRefusal(failure)") && runner.contains("noteAccountSwitchRefusal(errorMessage)"))
// The message rides with its images whole: no runner keeps it past the turn
// it may be refused in.
let finalize = span(runner, from: "private func finalizeTurn(token: Int,", to: "// Late session-file discovery")
check("…and the message is let go once claude has given its verdict, or the turn has ended without one",
      span(runner, from: "noteAccountSwitchRefusal(failure)", to: "// A background task the turn started")
          .contains("turnRequest = nil")
      && span(finalize, from: "setStatus(.done(exitCode: exitCode, errorMessage: errorMessage))",
              to: "process = nil").contains("turnRequest = nil"))
check("continuing on this account sends the refused message with the flag",
      runnerSide.contains("options.claudeAllowAccountSwitch = true\n        return send(text: offer.text, options: options, images: offer.images)")
      && runner.contains("if options.claudeAllowAccountSwitch {\n                args.append(ClaudeAccountSwitch.allowFlag)"))
let copyArguments = span(runner, from: "} else if let source = options.claudeCopyOf, !source.isEmpty {",
                         to: "// The only tools left are the web lookups")
check("the copy is a new session whose first send is claude's own copy of the session",
      copyArguments.contains("args.append(contentsOf: [\"--resume\", source])")
      && copyArguments.contains("args.append(ClaudeAccountSwitch.copyFlag)")
      && runnerSide.contains("sending.claudeCopyOf = source.sessionId")
      && runnerSide.contains("agents.runner(forDraft: draft).send(text: offer.text, options: sending, images: offer.images)"))
check("…made from the entry above an earlier message edited in place, where the refused message was one",
      copyArguments.contains("if let entry = options.claudeResumeAt, !entry.isEmpty {\n"
                             + "                args.append(contentsOf: [ClaudeCapabilities.resumeSessionAtFlag, entry])")
      && !runnerSide.isEmpty && !runnerSide.contains("sending.claudeResumeAt = nil"))
// Each is one send's own: only the runner reads them (for its arguments) and
// only the two ways out set them. Nothing that saves picks, writes a task
// file or holds a message for later names either.
var naming: Set<String> = []
let appSources = URL(fileURLWithPath: sourceRoot + "/SipAI")
if let files = FileManager.default.enumerator(at: appSources, includingPropertiesForKeys: nil) {
    for case let file as URL in files where file.pathExtension == "swift" {
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if text.contains("claudeAllowAccountSwitch") || text.contains("claudeCopyOf") {
            naming.insert(file.lastPathComponent)
        }
    }
}
check("neither is saved with the session's chips, nor read anywhere but where a send is made",
      options.contains("var claudeAllowAccountSwitch: Bool = false") && options.contains("var claudeCopyOf: String? = nil")
      && !config.contains("claudeAllowAccountSwitch") && !config.contains("claudeCopyOf")
      && naming == ["AgentLaunchOptions.swift", "AgentRunner.swift", "ClaudeAccountSwitch+Runner.swift"],
      naming.sorted().joined(separator: ", "))
let row = read("SipAI/Views/Chat/ClaudeAccountSwitchRow.swift")
check("the row is drawn only once the turn is over, with no card waiting",
      view.contains("ClaudeAccountSwitchRow(\n                                    runner: runner,\n"
                    + "                                    cardsWaiting: !approvalsForRunner.isEmpty,")
      && row.contains("runner.accountSwitchOffer != nil && !runner.status.isRunning\n"
                      + "            && !runner.externalInProgress && !cardsWaiting"))
// The cards' own button carries the app's hover effect and grows with its
// label; a control size stepped off the transcript's own scale comes out a
// step small, and two bordered buttons in a row do not wrap.
check("its two ways are the cards' own buttons, side by side only while they fit",
      row.components(separatedBy: "CardChoiceButton(highlighted: false").count == 3
      && row.contains("ViewThatFits(in: .horizontal) {")
      && !row.contains(".controlSize(") && !row.contains(".buttonStyle("))
check("the copy starts from the session's own folder, group, skills and account",
      view.contains("ClaudeSessionCopy.Source(\n                    sessionId: sourceId, cwd: cwd, customGroup: branchCustomGroup,\n"
                    + "                    skillPicks: skillPicks, homeIndex: pageHomeIndex, chips: launchOptions)"))

print(failures == 0 ? "\nPASS \(checks) checks" : "\nFAIL \(failures) of \(checks) checks")
exit(failures == 0 ? 0 : 1)
