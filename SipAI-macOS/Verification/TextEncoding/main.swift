// TextEncoding's checks; run.sh's header says what is under test and why.
//
// `--environment` is this program as one case of section 1: a process of its
// own, because ShellEnvironment asks the login shell once per process. It
// prints the environment SipAI would hand a tool, as JSON.
//
// Nothing here is part of the app target.
import Foundation

if CommandLine.arguments.dropFirst().first == "--environment" {
    let environment = AgentRunner.buildEnvironment()
    FileHandle.standardOutput.write((try? JSONSerialization.data(withJSONObject: environment)) ?? Data())
    exit(0)
}

var passed = 0
var failed: [String] = []
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if ok { passed += 1 } else { failed.append(name) }
    print("  \(ok ? "ok  " : "FAIL") \(name)\(ok || detail.isEmpty ? "" : " — \(detail)")")
}
func section(_ title: String) { print("\n\(title)") }

let here = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".")
let sourceRoot = URL(fileURLWithPath: CommandLine.arguments.dropFirst(2).first ?? "../..")
let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("sipai-text-encoding-\(UUID().uuidString)", isDirectory: true)
try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
// At exit, since `exit` runs no `defer`.
atexit { try? FileManager.default.removeItem(at: scratch) }

/// `tool`'s stdout, with exactly this environment.
func output(_ tool: String, _ arguments: [String], environment: [String: String], input: Data = Data()) -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.environment = environment
    let (stdin, stdout) = (Pipe(), Pipe())
    process.standardInput = stdin
    process.standardOutput = stdout
    guard (try? process.run()) != nil else { return Data() }
    stdin.fileHandleForWriting.write(input)
    try? stdin.fileHandleForWriting.close()
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return data
}

/// What an app started from Finder has: a home, a user, a PATH — no locale.
let appEnvironment = ProcessInfo.processInfo.environment
    .filter { ["HOME", "USER", "LOGNAME", "PATH", "TMPDIR"].contains($0.key) }
let localeNames = ["LANG", "LC_ALL", "LC_CTYPE"]

/// The environment SipAI hands a tool when the app's own holds `app` beside the
/// basics and the login shell exports `shell`.
func handed(app: [String: String] = [:], shell: [String: String] = [:]) -> [String: String] {
    let standIn = scratch.appendingPathComponent("shell-\(UUID().uuidString)")
    let exports = shell.map { "export \($0.key)='\($0.value)'\n" }.joined()
    // Called as `<shell> -ilc <command>`.
    try? "#!/bin/sh\n\(exports)exec /bin/sh -c \"$2\"\n".write(to: standIn, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: standIn.path)
    let environment = appEnvironment.merging(app) { $1 }.merging(["SHELL": standIn.path]) { $1 }
    let program = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let data = output(program, ["--environment"], environment: environment)
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: String] ?? [:]
}
func locale(_ environment: [String: String]) -> [String: String] {
    environment.filter { localeNames.contains($0.key) }
}
func states(_ name: String, _ environment: [String: String], _ expected: [String: String]) {
    check(name, !environment.isEmpty && locale(environment) == expected, "\(locale(environment))")
}

// MARK: - 1. The rule

section("1. What SipAI hands a tool, by what its own environment and the login shell state")
let plain = handed()
states("nothing stated anywhere: UTF-8, and no language with it", plain, ["LC_CTYPE": "en_US.UTF-8"])
states("an empty LANG states nothing", handed(app: ["LANG": ""]), ["LANG": "", "LC_CTYPE": "en_US.UTF-8"])
states("SipAI's own environment states one: left as it is",
       handed(app: ["LANG": "ja_JP.UTF-8"], shell: ["LANG": "C"]), ["LANG": "ja_JP.UTF-8"])
states("…LC_ALL too, plain bytes included", handed(app: ["LC_ALL": "C"]), ["LC_ALL": "C"])
let chinese = handed(shell: ["LANG": "zh_CN.UTF-8"])
states("the login shell states UTF-8 in Chinese: the same UTF-8, and nothing of the language",
       chinese, ["LC_CTYPE": "en_US.UTF-8"])
states("…plain bytes, on purpose: handed on", handed(shell: ["LC_CTYPE": "C", "LANG": "C"]), ["LC_CTYPE": "C"])
states("…an older encoding: handed on", handed(shell: ["LANG": "ja_JP.eucJP"]), ["LC_CTYPE": "ja_JP.eucJP"])
states("…LC_ALL before LC_CTYPE before LANG, as a program reads them",
       handed(shell: ["LANG": "C", "LC_CTYPE": "POSIX", "LC_ALL": "de_DE.UTF-8"]), ["LC_CTYPE": "en_US.UTF-8"])
states("…and the other way round", handed(shell: ["LANG": "zh_CN.UTF-8", "LC_CTYPE": "C"]), ["LC_CTYPE": "C"])
states("…never one macOS does not have (a Linux spelling): perl would warn on every run",
       handed(shell: ["LANG": "en_US.utf8"]), ["LC_CTYPE": "en_US.UTF-8"])

// MARK: - 2. What it means to a command

section("2. What that means to the commands an agent runs")
func said(_ command: String, _ environment: [String: String], input: String) -> Data {
    output("/bin/sh", ["-c", command], environment: environment, input: Data(input.utf8))
}
let none = appEnvironment
check("cut -c takes characters", said("cut -c1-2", plain, input: "你好,世界\n") == Data("你好\n".utf8))
check("wc -m counts characters", String(decoding: said("wc -m", plain, input: "café\n"), as: UTF8.self)
    .trimmingCharacters(in: .whitespacesAndNewlines) == "5")
check("sed drops one character and leaves the text whole",
      said("sed 's/^.//'", plain, input: "你好\n") == Data("好\n".utf8))
check("control: with no locale the same edit leaves broken text",
      String(data: said("sed 's/^.//'", none, input: "你好\n"), encoding: .utf8) == nil)
check("a date stays in English under a login shell set to Chinese",
      said("date -u -r 0 '+%A %B'", chinese, input: "") == Data("Thursday January\n".utf8))

// Claude Code starts SipAI's own approver in that environment, and Python reads
// strictly under a UTF-8 locale: one malformed byte would end it, unanswered,
// and every approval with it.
let approver = sourceRoot.appendingPathComponent("SipAI/Resources/approver.py").path
let asked = [#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#, "\n",
             #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{"note":"caf"#].joined()
let requests = Data(asked.utf8) + Data([0xE9]) + Data("\"}}\n".utf8)
    + Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{}}"#.utf8) + Data("\n".utf8)
for (label, environment) in [("in UTF-8", plain), ("with no locale", none)] {
    let answers = output("/usr/bin/python3", [approver], environment: environment, input: requests)
        .split(separator: UInt8(ascii: "\n"))
        .compactMap { ((try? JSONSerialization.jsonObject(with: $0)) as? [String: Any])?["id"] as? Int }
    check("SipAI's approver outlives a malformed byte, \(label)", answers == [1, 2, 3], "answered \(answers)")
}

// MARK: - 3. The installed agents

section("3. A command each installed agent runs, started with that environment (token-free)")
let handedFile = scratch.appendingPathComponent("environment.json")
try? JSONSerialization.data(withJSONObject: plain).write(to: handedFile)
let agents = output("/usr/bin/python3", ["-I", here.appendingPathComponent("agents.py").path, handedFile.path],
                    environment: appEnvironment)
let lines = agents.split(separator: UInt8(ascii: "\n"))
    .compactMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: String] }
check("every agent was asked", lines.count == 4, String(decoding: agents, as: UTF8.self))
for line in lines {
    let agent = line["agent"] ?? "?"
    if let why = line["skip"] {
        print("  SKIP \(agent) — \(why)")
        continue
    }
    check("\(agent): its commands run in UTF-8, and cut by characters",
          line["charmap"] == "UTF-8" && line["cut"] == "你好", "\(line)")
    if line["lang"]?.isEmpty == false {
        print("  NOTE \(agent) states a locale of its own for the commands it runs: \(line["lang"] ?? "")")
    }
}

print("")
if failed.isEmpty {
    print("\(passed)/\(passed) checks passed")
} else {
    print("\(passed)/\(passed + failed.count) checks passed; FAILED:")
    failed.forEach { print("  - \($0)") }
}
exit(failed.isEmpty ? 0 : 1)
