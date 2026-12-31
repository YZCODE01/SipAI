// How SipAI reads Claude Code's heartbeat files — `~/.claude/sessions/<pid>.json`,
// one per running claude — to tell whether a turn another process runs on a
// session is still running: a terminal, another app, or a `claude -p` an earlier
// SipAI left running when it was relaunched (an Xcode rebuild, a crash).
//
// Claude states its own session state in the record's `status`: `busy` while a
// turn runs, `waiting` while the turn is blocked on its user (a permission
// prompt, a question; `waitingFor` says which), `idle` once it is over — and a
// terminal says `shell` when it is idle with a background command running. A
// headless run (`claude -p`, `entrypoint: "sdk-cli"`) stays busy after its
// answer while a background task it started still runs, until the task has
// reported in a turn of its own; then it exits and its record goes with it.
// An older claude wrote no status on a headless run at all.
//
// What this pins, and why each part exists:
//
//  1. The store's reading of each shape, over records planted in a throwaway
//     home under a live stand-in process. Read as over, a `waiting` turn
//     un-gates Send under a turn still running; read as a terminal's, a
//     headless run SipAI orphaned has a Stop that does nothing.
//  2. The REAL tailer over a transcript this harness appends to, with planted
//     records: a headless run's answer does not end its turn while its record
//     says it still runs — ended there, the turn reads as finished (a notice,
//     the steady dot) and as running again at the next sweep; a terminal's
//     answer still ends its turn at once; a terminal at a permission prompt
//     stays lit; a headless run that exits right after its answer goes out
//     within the sweep, not after the 300 s staleness guard.
//  3. Live, token-free: the REAL claude against ../ChatOnlyMode/fake_server.py,
//     its CLAUDE_CONFIG_DIR inside the throwaway home so it writes its record
//     exactly where the store reads: its own record while it holds for a
//     background task, while it is blocked on a permission request and while
//     it is idle with its input open, each read by the store; and the tailer
//     over its transcript across the background hold. SKIP without claude.
//
//   ./run.sh

import Foundation
import Darwin

var failures = 0
func check(_ label: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
    print(cond ? "  PASS  \(label)" : "  FAIL  \(label) \(detail())")
    if !cond { failures += 1 }
}

let fm = FileManager.default
let env = ProcessInfo.processInfo.environment
let home = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
let sessionsDir = URL(fileURLWithPath: home, isDirectory: true)
    .appendingPathComponent(".claude/sessions", isDirectory: true)
// Never the real store: unless the store reads the throwaway home's folder,
// nothing below may run.
guard !home.isEmpty, ClaudeSessionStatusStore.sessionsDir == sessionsDir.path else {
    print("  FAIL  the store reads \(ClaudeSessionStatusStore.sessionsDir), not a throwaway home "
          + "— run this through run.sh, which sets CFFIXED_USER_HOME")
    exit(1)
}
try! fm.createDirectory(at: sessionsDir, withIntermediateDirectories: true)  // under a fresh mktemp folder
let scratch = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("scratch", isDirectory: true)
try! fm.createDirectory(at: scratch, withIntermediateDirectories: true)  // likewise

var spawned: [Process] = []
/// Every process this harness started goes at the end — called before
/// `exit`, which runs no top-level `defer`.
func cleanUp() {
    for p in spawned where p.isRunning { kill(p.processIdentifier, SIGKILL) }
}

func json(_ object: [String: Any]) -> String {
    // A dictionary of strings, numbers and nested dictionaries: always encodable.
    String(data: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
           encoding: .utf8) ?? "{}"
}
func append(_ lines: [String], to url: URL) {
    guard let handle = try? FileHandle(forWritingTo: url) else { return }
    handle.seekToEndOfFile()
    handle.write(Data(lines.map { $0 + "\n" }.joined().utf8))
    try? handle.close()
}
func nowMs() -> Int { Int(Date().timeIntervalSince1970 * 1000) }
func newSession() -> String { UUID().uuidString.lowercased() }

/// Run the main run loop — where the tailer's MainActor deliveries land —
/// until `condition` holds or `timeout` passes.
@discardableResult
func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    return condition()
}

/// A live process standing in for a claude. The store believes a record only
/// while its pid lives and started no later than the record did.
func standIn() -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sleep")
    p.arguments = ["600"]
    try! p.run()  // /bin/sleep is on every Mac
    spawned.append(p)
    return p
}

/// A heartbeat in the shape claude writes, keys as a real record carries them;
/// `status` nil leaves the key out, as an older claude's headless run did.
func plant(pid: Int32, session: String, entrypoint: String, status: String?,
           waitingFor: String? = nil, startedAt: Int? = nil) {
    let started = startedAt ?? nowMs()
    var record: [String: Any] = ["pid": Int(pid), "sessionId": session, "cwd": scratch.path,
                                 "startedAt": started, "version": "0.0.0", "kind": "interactive",
                                 "entrypoint": entrypoint, "updatedAt": started]
    if let status {
        record["status"] = status
        record["statusUpdatedAt"] = started
    }
    if let waitingFor { record["waitingFor"] = waitingFor }
    try? Data(json(record).utf8).write(to: sessionsDir.appendingPathComponent("\(pid).json"),
                                       options: .atomic)
}
func unplant(_ pid: Int32) {
    try? fm.removeItem(at: sessionsDir.appendingPathComponent("\(pid).json"))
}
func rawRecord(_ pid: Int32) -> [String: Any]? {
    guard let data = fm.contents(atPath: sessionsDir.appendingPathComponent("\(pid).json").path) else {
        return nil
    }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

typealias Reading = (verdict: ClaudeSessionStatusStore.Verdict, stoppable: Int32?)
func reading(_ session: String) -> Reading {
    (ClaudeSessionStatusStore.verdict(sessionId: session),
     ClaudeSessionStatusStore.stoppableExternalPid(sessionId: session))
}

// MARK: - 1. The store

print("1. what each heartbeat says about a session's turn")

let alive = standIn()
let pid = alive.processIdentifier
waitUntil(0.3) { false }

var s = newSession()
plant(pid: pid, session: s, entrypoint: "sdk-cli", status: "busy")
var r = reading(s)
check("a headless run (claude -p) that says busy is a turn running", r.verdict == .busy, "— \(r)")
check("…and SipAI may stop it — the record says sdk-cli, and an orphaned run has no terminal of its own",
      r.stoppable == pid, "— stoppable \(String(describing: r.stoppable)), expected \(pid)")
unplant(pid)

s = newSession()
plant(pid: pid, session: s, entrypoint: "sdk-cli", status: nil)
r = reading(s)
check("an older claude's headless run, whose record has no status, likewise", r.verdict == .busy && r.stoppable == pid,
      "— \(r)")
unplant(pid)

s = newSession()
plant(pid: pid, session: s, entrypoint: "sdk-cli", status: "waiting", waitingFor: "permission prompt")
r = reading(s)
check("a headless run blocked on its host's permission request (waiting) is still a turn running, and stoppable",
      r.verdict == .busy && r.stoppable == pid, "— \(r)")
unplant(pid)

s = newSession()
plant(pid: pid, session: s, entrypoint: "sdk-cli", status: "waiting", waitingFor: "input needed")
check("…and one blocked on a question for its user", reading(s).verdict == .busy, "— \(reading(s))")
unplant(pid)

s = newSession()
plant(pid: pid, session: s, entrypoint: "sdk-cli", status: "idle")
r = reading(s)
check("a headless run that says idle (its answer landed, its input still open) is not", r.verdict == .idle && r.stoppable == nil,
      "— \(r)")
unplant(pid)

s = newSession()
plant(pid: pid, session: s, entrypoint: "cli", status: "busy")
r = reading(s)
check("a terminal's turn (cli, busy) is running, and stops only in its terminal", r.verdict == .busy && r.stoppable == nil,
      "— \(r)")
unplant(pid)

s = newSession()
plant(pid: pid, session: s, entrypoint: "cli", status: "waiting", waitingFor: "permission prompt")
r = reading(s)
check("a terminal at a permission prompt (waiting) is still running — read as over, Send would put a second writer on its turn",
      r.verdict == .busy && r.stoppable == nil, "— \(r)")
unplant(pid)

s = newSession()
plant(pid: pid, session: s, entrypoint: "cli", status: "waiting", waitingFor: "dialog open")
check("a terminal showing one of its own screens (waiting, dialog open: /config, /model) is not a turn",
      reading(s).verdict == .idle, "— \(reading(s))")
unplant(pid)

for status in ["idle", "shell"] {
    s = newSession()
    plant(pid: pid, session: s, entrypoint: "cli", status: status)
    check("a terminal that says \(status) is not", reading(s).verdict == .idle, "— \(reading(s))")
    unplant(pid)
}

s = newSession()
plant(pid: pid, session: s, entrypoint: "cli", status: nil)
check("a terminal record with no status carries no busy signal", reading(s).verdict == .idle, "— \(reading(s))")
unplant(pid)

s = newSession()
plant(pid: pid, session: s, entrypoint: "claude-vscode", status: "busy")
r = reading(s)
check("another app's claude (busy) is running, and is not SipAI's to stop", r.verdict == .busy && r.stoppable == nil,
      "— \(r)")
unplant(pid)

s = newSession()
plant(pid: pid, session: s, entrypoint: "sdk-cli", status: "busy", startedAt: nowMs() - 3_600_000)
check("a record whose pid now belongs to a process started after it is not running",
      reading(s).verdict == .idle, "— \(reading(s))")
unplant(pid)

let gone = standIn()
let gonePid = gone.processIdentifier
kill(gonePid, SIGKILL)
gone.waitUntilExit()
s = newSession()
plant(pid: gonePid, session: s, entrypoint: "sdk-cli", status: "busy")
check("a busy record whose process is gone is not", reading(s).verdict == .idle, "— \(reading(s))")
unplant(gonePid)

check("no record naming the session says nothing either way", reading(newSession()).verdict == .unknown)

s = newSession()
plant(pid: pid, session: s, entrypoint: "sdk-cli", status: "busy")
check("before a kill the pid is checked again against the record naming it — and refused for another session",
      ClaudeSessionStatusStore.pidStillOwnsSession(pid: pid, sessionId: s)
        && !ClaudeSessionStatusStore.pidStillOwnsSession(pid: pid, sessionId: newSession()))
unplant(pid)

// MARK: - 2. The real tailer

print("2. the real tailer over a transcript, with planted heartbeats")

/// Records in the shape claude writes into a transcript; only the text is
/// made up.
enum Claude {
    static func stamp(_ session: String) -> [String: Any] {
        ["uuid": UUID().uuidString.lowercased(), "sessionId": session, "cwd": scratch.path,
         "timestamp": ISO8601DateFormatter().string(from: Date()), "isSidechain": false]
    }
    static func user(_ text: String, _ session: String) -> String {
        json(stamp(session).merging(["type": "user", "message": ["role": "user", "content": text]]) { $1 })
    }
    static func assistant(_ content: [[String: Any]], stop: String, _ session: String) -> String {
        json(stamp(session).merging([
            "type": "assistant",
            "message": ["id": "msg_\(UUID().uuidString.prefix(8))", "role": "assistant", "model": "claude-example",
                        "content": content, "stop_reason": stop,
                        "usage": ["input_tokens": 10, "output_tokens": 5,
                                  "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0]],
        ]) { $1 })
    }
    static func answer(_ text: String, _ session: String) -> String {
        assistant([["type": "text", "text": text]], stop: "end_turn", session)
    }
    static func toolUse(_ id: String, background: Bool, _ session: String) -> String {
        var input: [String: Any] = ["command": "sleep 30", "description": "Wait"]
        if background { input["run_in_background"] = true }
        return assistant([["type": "tool_use", "id": id, "name": "Bash", "input": input]], stop: "tool_use", session)
    }
    static func toolResult(_ id: String, _ text: String, _ session: String) -> String {
        json(stamp(session).merging([
            "type": "user",
            "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": text]]],
            "toolUseResult": ["stdout": text],
        ]) { $1 })
    }
}

final class Watch {
    var flips: [Bool] = []
    var live: Bool { flips.last ?? false }
    var tailer: AgentSessionTailer!
    init(_ url: URL, offset: UInt64? = nil) {
        tailer = AgentSessionTailer(
            fileURL: url, fallbackCwd: scratch, format: .claude,
            onEvents: { _ in },
            onExternalInProgressChange: { [weak self] value in self?.flips.append(value) })
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)??.uint64Value ?? 0
        tailer.start(initialOffset: offset ?? size)
    }
    func stop() { tailer.stop() }
}

/// A transcript holding one finished exchange, named for its session.
func transcript(_ session: String, withHistory: Bool = true) -> URL {
    let url = scratch.appendingPathComponent("\(session).jsonl")
    let lines = withHistory ? [Claude.user("An earlier message.", session), Claude.answer("Done.", session)] : []
    try? (lines.map { $0 + "\n" }.joined()).write(to: url, atomically: true, encoding: .utf8)
    return url
}

// A headless run whose answer lands while its background task still runs.
let heldSession = newSession()
let heldFile = transcript(heldSession)
plant(pid: pid, session: heldSession, entrypoint: "sdk-cli", status: "busy")
var watch = Watch(heldFile)
waitUntil(0.5) { false }
append([Claude.user("Start the job in the background.", heldSession)], to: heldFile)
check("a headless run's turn lights the flag", waitUntil(3) { watch.live }, "— flips \(watch.flips)")
append([Claude.toolUse("toolu_bg", background: true, heldSession),
        Claude.toolResult("toolu_bg", "Command running in background with ID: bexample.", heldSession),
        Claude.answer("Started; I will report when it finishes.", heldSession)], to: heldFile)
waitUntil(5) { false }
check("…and its answer does NOT put it out while its record says it still runs (it holds the conversation "
      + "until its background task has reported)",
      watch.flips == [true], "— flips \(watch.flips): ended at the answer, it reads as finished and then as running again")
unplant(pid)
check("…its record gone with its process puts it out within the sweep, once",
      waitUntil(9) { !watch.live } && watch.flips.last == false && watch.flips.filter { !$0 }.count == 1,
      "— flips \(watch.flips)")
watch.stop()

// A headless run that answers and exits before any sweep has seen its record.
let quickSession = newSession()
let quickFile = transcript(quickSession)
watch = Watch(quickFile)
waitUntil(0.5) { false }
plant(pid: pid, session: quickSession, entrypoint: "sdk-cli", status: "busy")
append([Claude.user("A quick one.", quickSession), Claude.answer("OK.", quickSession)], to: quickFile)
waitUntil(0.6) { false }
unplant(pid)
check("a headless run that answers and exits at once goes out within the sweep — not after the 300 s staleness guard",
      waitUntil(9) { !watch.live && watch.flips.contains(true) }, "— flips \(watch.flips)")
watch.stop()

// A terminal's turn ends at its answer, whatever its record said that moment.
let terminalSession = newSession()
let terminalFile = transcript(terminalSession)
plant(pid: pid, session: terminalSession, entrypoint: "cli", status: "busy")
watch = Watch(terminalFile)
waitUntil(0.5) { false }
append([Claude.user("In a terminal.", terminalSession)], to: terminalFile)
check("a terminal's turn lights the flag", waitUntil(3) { watch.live }, "— flips \(watch.flips)")
append([Claude.answer("Done.", terminalSession)], to: terminalFile)
check("…and its answer puts it out at once, the record still saying busy — a terminal holds no turn for background work",
      waitUntil(1.5) { !watch.live }, "— flips \(watch.flips)")
plant(pid: pid, session: terminalSession, entrypoint: "cli", status: "idle")
waitUntil(4) { watch.live }
check("…and it stays out once the record says idle", !watch.live, "— flips \(watch.flips)")
watch.stop()
unplant(pid)

// A terminal at a permission prompt: the transcript is quiet for as long as the user takes.
let promptSession = newSession()
let promptFile = transcript(promptSession)
plant(pid: pid, session: promptSession, entrypoint: "cli", status: "busy")
watch = Watch(promptFile)
waitUntil(0.5) { false }
append([Claude.user("Edit the file.", promptSession), Claude.toolUse("toolu_fg", background: false, promptSession)],
       to: promptFile)
check("a terminal's turn that calls a tool lights the flag", waitUntil(3) { watch.live }, "— flips \(watch.flips)")
plant(pid: pid, session: promptSession, entrypoint: "cli", status: "waiting", waitingFor: "permission prompt")
waitUntil(8) { !watch.live }
check("…and a permission prompt in it, the transcript quiet, does not put it out", watch.live && watch.flips == [true],
      "— flips \(watch.flips): read as over, Send is offered under a turn still running")
append([Claude.toolResult("toolu_fg", "ok", promptSession), Claude.answer("Edited.", promptSession)], to: promptFile)
plant(pid: pid, session: promptSession, entrypoint: "cli", status: "idle")
check("…its answer does", waitUntil(3) { !watch.live }, "— flips \(watch.flips)")
watch.stop()
unplant(pid)

// A session opened while a headless run holds it after its answer — the run a relaunch left behind.
let orphanSession = newSession()
let orphanFile = transcript(orphanSession)
append([Claude.user("Start the job in the background.", orphanSession),
        Claude.answer("Started; I will report when it finishes.", orphanSession)], to: orphanFile)
plant(pid: pid, session: orphanSession, entrypoint: "sdk-cli", status: "busy")
watch = Watch(orphanFile)
check("a session opened while a headless run holds it after its answer starts lit (the first sweep)",
      waitUntil(6) { watch.live }, "— flips \(watch.flips)")
check("…and its Stop is offered (the run is SipAI's to stop)", reading(orphanSession).stoppable == pid,
      "— \(reading(orphanSession))")
unplant(pid)
check("…and goes out when the run exits", waitUntil(9) { !watch.live }, "— flips \(watch.flips)")
watch.stop()

// MARK: - 3. Live, token-free

print("3. the real claude, against a fake endpoint, under a throwaway config")

final class FakeServer {
    let process = Process()
    var port = 0
    init?(script: Any?) {
        guard let server = env["SIPAI_HB_SERVER"], fm.fileExists(atPath: server) else { return nil }
        let dir = scratch.appendingPathComponent("server-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var args = ["-I", server, dir.appendingPathComponent("rec").path]
        if let script, let data = try? JSONSerialization.data(withJSONObject: script) {
            let file = dir.appendingPathComponent("script.json")
            try? data.write(to: file)
            args += ["--anthropic-script", file.path]
        }
        try? fm.createDirectory(at: dir.appendingPathComponent("rec"), withIntermediateDirectories: true)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        spawned.append(process)
        var buffer = Data()
        while !buffer.contains(0x0A) {
            let chunk = out.fileHandleForReading.availableData
            if chunk.isEmpty { return nil }
            buffer.append(chunk)
        }
        guard let line = String(data: buffer, encoding: .utf8),
              let range = line.range(of: #"PORT=(\d+)"#, options: .regularExpression),
              let value = Int(line[range].dropFirst(5))
        else { return nil }
        port = value
    }
    func stop() { process.terminate() }
}

let claudeConfig = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".claude", isDirectory: true)

/// The installed claude with SipAI's flags for a turn, against the fake
/// endpoint, writing its record into the throwaway home's sessions folder.
func launchClaude(_ claude: String, _ args: [String], port: Int, cwd: URL, input: Pipe?) -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: claude)
    p.arguments = args
    p.currentDirectoryURL = cwd
    var e = env.filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC") }
    e["CLAUDE_CONFIG_DIR"] = claudeConfig.path
    e["ANTHROPIC_BASE_URL"] = "http://127.0.0.1:\(port)"
    e["ANTHROPIC_API_KEY"] = "sk-ant-harness-junk"
    p.environment = e
    if let input { p.standardInput = input } else { p.standardInput = FileHandle.nullDevice }
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try? p.run()
    spawned.append(p)
    return p
}
func streamUserMessage(_ text: String) -> Data {
    Data((json(["type": "user", "message": ["role": "user", "content": [["type": "text", "text": text]]]]) + "\n").utf8)
}
func firstFile(named name: String, under root: URL) -> URL? {
    guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { return nil }
    for case let url as URL in walker where url.lastPathComponent == name { return url }
    return nil
}
func cwdFolder(_ name: String) -> URL {
    let url = scratch.appendingPathComponent(name, isDirectory: true)
    try? fm.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
func finish(_ p: Process, within seconds: TimeInterval) {
    waitUntil(seconds) { !p.isRunning }
    if p.isRunning {
        p.terminate()
        waitUntil(5) { !p.isRunning }
    }
}

let claude = env["SIPAI_HB_CLAUDE"] ?? ""
if claude.isEmpty || !fm.isExecutableFile(atPath: claude) {
    print("  SKIP  live pass (claude is not installed)")
} else if let server = FakeServer(script: ["name": "Bash", "input": [
    "command": "sleep 6; date > task-done.txt", "description": "Sleep then write a file",
    "run_in_background": true]]) {
    // (a) Held for a background task after its answer — what an orphan does.
    let session = newSession()
    let cwd = cwdFolder("claude-background")
    let done = cwd.appendingPathComponent("task-done.txt")
    let run = launchClaude(claude, ["-p", "Start the job in the background.", "--output-format", "stream-json",
                                    "--verbose", "--permission-mode", "bypassPermissions", "--session-id", session],
                           port: server.port, cwd: cwd, input: nil)
    var file: URL?
    waitUntil(15) {
        file = firstFile(named: "\(session).jsonl", under: claudeConfig.appendingPathComponent("projects"))
        return file != nil
    }
    check("claude: a session to watch", file != nil)
    if let file {
        let live = Watch(file, offset: 0)
        let answered = waitUntil(20) {
            ((try? String(contentsOf: file, encoding: .utf8)) ?? "").contains("\"stop_reason\":\"end_turn\"")
        }
        waitUntil(1) { false }
        let record = rawRecord(run.processIdentifier)
        let held = reading(session)
        let stillRunning = !fm.fileExists(atPath: done.path) && run.isRunning
        check("claude's record of a headless run names it — entrypoint sdk-cli, this session",
              record?["entrypoint"] as? String == "sdk-cli" && record?["sessionId"] as? String == session,
              "— record \(String(describing: record))")
        check("…held for its background task after its answer, the store reads a turn running",
              answered && stillRunning && held.verdict == .busy,
              "— answered \(answered), task still running \(stillRunning), \(held), status \(String(describing: record?["status"]))")
        check("…and one SipAI may stop", held.stoppable == run.processIdentifier,
              "— stoppable \(String(describing: held.stoppable)), claude is \(run.processIdentifier)")
        finish(run, within: 40)
        check("the task finished, was reported, and claude exited", fm.fileExists(atPath: done.path) && !run.isRunning)
        check("…removing its record", rawRecord(run.processIdentifier) == nil)
        check("the tailer kept the turn lit from the message to the report, and put it out once, after claude exited",
              waitUntil(9) { !live.live } && live.flips.first == true && live.flips.filter { !$0 }.count == 1,
              "— flips \(live.flips)")
        live.stop()
    }
    server.stop()

    // (b) Blocked on its host's permission request.
    if let permServer = FakeServer(script: ["name": "Bash", "input": [
        "command": "touch made-by-claude.txt", "description": "Make a file"]]) {
        let session = newSession()
        let input = Pipe()
        let run = launchClaude(claude, ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                                        "--verbose", "--permission-mode", "default",
                                        "--permission-prompt-tool", "stdio", "--session-id", session],
                               port: permServer.port, cwd: cwdFolder("claude-permission"), input: input)
        input.fileHandleForWriting.write(streamUserMessage("Make the file."))
        var record: [String: Any]?
        waitUntil(15) {
            record = rawRecord(run.processIdentifier)
            return record?["status"] as? String == "waiting"
        }
        check("claude: a headless run blocked on its host's permission request says waiting, for a permission prompt",
              record?["status"] as? String == "waiting" && record?["waitingFor"] as? String == "permission prompt",
              "— record \(String(describing: record))")
        let blocked = reading(session)
        check("…which the store reads as a turn running, and SipAI's to stop",
              blocked.verdict == .busy && blocked.stoppable == run.processIdentifier,
              "— \(blocked), claude is \(run.processIdentifier)")
        try? input.fileHandleForWriting.close()
        finish(run, within: 15)
        permServer.stop()
    }

    // (c) Its answer landed, its input still open.
    if let idleServer = FakeServer(script: nil) {
        let session = newSession()
        let input = Pipe()
        let run = launchClaude(claude, ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                                        "--verbose", "--permission-mode", "bypassPermissions",
                                        "--session-id", session],
                               port: idleServer.port, cwd: cwdFolder("claude-idle"), input: input)
        input.fileHandleForWriting.write(streamUserMessage("Say hi."))
        var record: [String: Any]?
        waitUntil(15) {
            record = rawRecord(run.processIdentifier)
            return record?["status"] as? String == "idle"
        }
        check("claude: a headless run whose answer landed, its input still open, says idle",
              record?["status"] as? String == "idle", "— record \(String(describing: record))")
        let idle = reading(session)
        check("…which the store reads as no turn running", idle.verdict == .idle && idle.stoppable == nil, "— \(idle)")
        try? input.fileHandleForWriting.close()
        finish(run, within: 15)
        check("…and closing its input ends it, its record with it",
              !run.isRunning && rawRecord(run.processIdentifier) == nil)
        idleServer.stop()
    }
} else {
    print("  SKIP  live pass (no fake server)")
}

print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
cleanUp()
exit(failures == 0 ? 0 : 1)
