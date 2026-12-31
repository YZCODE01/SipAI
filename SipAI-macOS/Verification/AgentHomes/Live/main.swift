import Foundation

// Usage: live <stand-in>   (run with CFFIXED_USER_HOME set to a throwaway home)
//
// The REAL claude and codex, each in a second account's folder of a throwaway
// home, answered by the stand-in endpoint — token-free — then read back with
// the app's own scanners and folder rules.
let standIn = CommandLine.arguments[1]
var passed = 0, failed = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if ok { passed += 1; print("  ok   \(name)") } else {
        failed += 1
        let d = detail()
        print("  FAIL \(name)" + (d.isEmpty ? "" : " — \(d)"))
    }
}
let fm = FileManager.default
let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
if let pw = getpwuid(getuid()), String(cString: pw.pointee.pw_dir) == home.path {
    print("  FAIL refusing to run: NSHomeDirectory() is the real home (CFFIXED_USER_HOME not set)")
    exit(1)
}

/// A path as the file system standardizes it: a folder listing hands back
/// `/private/var/…` for the throwaway home's `/var/…`.
func std(_ path: String) -> String { (path as NSString).standardizingPath }

func which(_ name: String) -> String? {
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    for dir in path.split(separator: ":") {
        let candidate = String(dir) + "/" + name
        if fm.isExecutableFile(atPath: candidate) { return candidate }
    }
    return nil
}

/// A child with its output read to the end, bounded.
func run(_ binary: String, _ arguments: [String], environment: [String: String], directory: URL,
         seconds: TimeInterval = 90) -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: binary)
    p.arguments = arguments
    p.environment = environment
    p.currentDirectoryURL = directory
    p.standardInput = FileHandle.nullDevice
    let out = fm.temporaryDirectory.appendingPathComponent("agenthomes-out-\(UUID().uuidString)")
    fm.createFile(atPath: out.path, contents: nil)
    guard let handle = try? FileHandle(forWritingTo: out) else { return (-1, "") }
    p.standardOutput = handle
    p.standardError = handle
    guard (try? p.run()) != nil else { return (-1, "could not start") }
    let deadline = Date().addingTimeInterval(seconds)
    while p.isRunning, Date() < deadline { usleep(100_000) }
    if p.isRunning { p.terminate(); usleep(500_000) }
    try? handle.close()
    let text = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
    try? fm.removeItem(at: out)
    return (p.isRunning ? -1 : p.terminationStatus, text)
}

/// The environment a SipAI child of a second account's folder gets: the
/// user's own sign-in variables and proxies left out, HOME the throwaway one,
/// and the folder named by the tool's own variable (`AgentHome.environment`).
func childEnvironment(_ home2: AgentHome, extra: [String: String]) -> [String: String] {
    var env = ProcessInfo.processInfo.environment.filter { key, _ in
        !key.hasPrefix("CLAUDE") && !key.hasPrefix("ANTHROPIC_") && !key.hasPrefix("CODEX_")
            && !key.hasPrefix("OPENAI_") && !key.hasPrefix("CFFIXED")
            && !["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"].contains(key.uppercased())
    }
    env["HOME"] = home.path
    env["NO_PROXY"] = "127.0.0.1,localhost"
    for (k, v) in home2.environment() { env[k] = v }
    for (k, v) in extra { env[k] = v }
    return env
}

// A scheduled run's marker: the scanners never drop a scheduled run, wherever
// it ran — and this one runs in a temp folder, which they otherwise treat as
// scratch.
let prompt = "<scheduled-task name=\"agenthomes\"></scheduled-task>\nSay hello."
let work = home.appendingPathComponent("work", isDirectory: true)
try? fm.createDirectory(at: work, withIntermediateDirectories: true)

let records = home.appendingPathComponent("records", isDirectory: true)
try? fm.createDirectory(at: records, withIntermediateDirectories: true)
let server = Process()
server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
server.arguments = ["python3", "-I", standIn, records.path]
let serverOut = Pipe()
server.standardOutput = serverOut
server.standardError = FileHandle.nullDevice
try? server.run()
var port = 0
var buffer = Data()
let portDeadline = Date().addingTimeInterval(10)
while port == 0, Date() < portDeadline {
    let chunk = serverOut.fileHandleForReading.availableData
    if chunk.isEmpty { break }
    buffer.append(chunk)
    for line in String(decoding: buffer, as: UTF8.self).split(separator: "\n") where line.hasPrefix("PORT=") {
        port = Int(line.dropFirst(5)) ?? 0
    }
}
check("the stand-in is listening", port > 0)

AgentHomes.set(["claude_code": [2], "codex": [2]])

// MARK: 1. Claude Code

print("1. The real claude in ~/.claude-2 (CLAUDE_CONFIG_DIR)")
let claude2 = AgentHome(agentKey: "claude_code", index: 2)
if let claude = which("claude"), port > 0 {
    let env = childEnvironment(claude2, extra: [
        "ANTHROPIC_BASE_URL": "http://127.0.0.1:\(port)", "ANTHROPIC_API_KEY": "sk-ant-harness-junk",
    ])
    let result = run(claude, ["-p", prompt, "--output-format", "json", "--strict-mcp-config",
                              "--mcp-config", #"{"mcpServers":{}}"#],
                     environment: env, directory: work)
    check("claude answered through the stand-in", result.status == 0, String(result.output.suffix(400)))
    let projects = claude2.claudeProjects
    let sessions = projects.map { AgentSessionScanner.scan(root: $0) } ?? []
    check("its transcript is in the account's own folder, and the app's scanner lists it there",
          sessions.count == 1 && sessions.first.map { std($0.fileURL.path) }?.hasPrefix(std(home.path) + "/.claude-2/projects/") == true,
          "\(sessions.map(\.fileURL.path))")
    if let file = sessions.first?.fileURL {
        check("the session reads as account 2 by the folder its file lies in",
              AgentHome.index(ofPath: file.path, agentKey: "claude_code") == 2)
    }
    check("claude's state file is inside the folder, where the app reads it",
          claude2.claudeStateFile().map { fm.fileExists(atPath: $0.path) } == true)
    check("the tool's own folder is left alone",
          !fm.fileExists(atPath: home.appendingPathComponent(".claude").path)
              && !fm.fileExists(atPath: home.appendingPathComponent(".claude.json").path))
    let ownScan = AgentSessionScanner.scan(root: home.appendingPathComponent(".claude/projects"))
    check("…so the tool's own folder lists none of the account's sessions", ownScan.isEmpty)
} else {
    print("  SKIP no claude on PATH, or no stand-in")
}

// MARK: 2. Codex

print("2. The real codex in ~/.codex-2 (CODEX_HOME)")
let codex2 = AgentHome(agentKey: "codex", index: 2)
if let codex = which("codex"), port > 0, let folder = codex2.folder() {
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try? """
    model_provider = "fake"
    model = "gpt-5.5"

    [model_providers.fake]
    name = "fake"
    base_url = "http://127.0.0.1:\(port)"
    wire_api = "responses"

    """.write(to: folder.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    let result = run(codex, ["exec", "--skip-git-repo-check", prompt],
                     environment: childEnvironment(codex2, extra: [:]), directory: work)
    check("codex answered through the stand-in", result.status == 0, String(result.output.suffix(400)))
    let root = codex2.codexSessions
    let sessions = root.map { CodexSessionScanner.scan(root: $0) } ?? []
    check("its rollout is in the account's own folder, and the app's scanner lists it there",
          sessions.count == 1 && sessions.first.map { std($0.fileURL.path) }?.hasPrefix(std(home.path) + "/.codex-2/sessions/") == true,
          "\(sessions.map(\.fileURL.path))")
    if let session = sessions.first, let root {
        check("the session reads as account 2 by the folder its file lies in",
              AgentHome.index(ofPath: session.fileURL.path, agentKey: "codex") == 2)
        check("its sessions folder is found from the file, whatever folder a reader was given",
              std(CodexSessionScanner.sessionsRoot(of: session.fileURL, given: CodexSessionScanner.sessionRoot).path)
                  == std(root.path))
        check("Delete finds the session's rollouts in its own folder",
              CodexSessionScanner.rolloutFiles(forSessionId: session.id, root: root).count == 1
                  && CodexSessionScanner.rolloutFiles(forSessionId: session.id).isEmpty)
    }
    check("the tool's own folder is left alone", !fm.fileExists(atPath: home.appendingPathComponent(".codex").path))
} else {
    print("  SKIP no codex on PATH, or no stand-in")
}

print("\n\(passed)/\(passed + failed) live checks passed")
// `exit` runs no `defer`: the stand-in is stopped here, or it outlives the run.
server.terminate()
server.waitUntilExit()
exit(failed == 0 ? 0 : 1)
