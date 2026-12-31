import Foundation

// Usage: workspaces <source-root> <schema-dir or ""> <codex or ""> <throwaway CODEX_HOME>
let root = CommandLine.arguments[1]
let schema = CommandLine.arguments[2]
let codex = CommandLine.arguments[3]
let codexHome = CommandLine.arguments[4]
var passed = 0, failed = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if ok { passed += 1; print("  ok   \(name)") } else {
        failed += 1
        let d = detail()
        print("  FAIL \(name)" + (d.isEmpty ? "" : " — \(d)"))
    }
}
func source(_ path: String) -> String {
    (try? String(contentsOfFile: root + "/" + path, encoding: .utf8)) ?? ""
}
func json(_ text: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
}

// MARK: 1. Codex's answer

print("1. A login's workspaces, read off Codex's own answer")
let two = json(#"""
{"id":3,"result":{"activeSessionId":"s1","sessions":[
  {"sessionId":"s0","email":null,"userId":null,"displayName":null,"imageUrl":null,"lastUsedAt":1,"isActive":false,
   "selectedWorkspaceAccountId":"w9","workspaces":[{"accountId":"w9","name":"Other","imageUrl":null,"kind":"workspace"}]},
  {"sessionId":"s1","email":null,"userId":null,"displayName":null,"imageUrl":null,"lastUsedAt":2,"isActive":true,
   "selectedWorkspaceAccountId":"w2","workspaces":[
     {"accountId":"w1","name":null,"imageUrl":null,"kind":"personal"},
     {"accountId":"w2","name":"Acme","imageUrl":null,"kind":"workspace"}]}]}}
"""#)
let list = CodexWorkspaces.parse(two)
check("the active login's workspaces, in Codex's order",
      list == [CodexWorkspace(name: nil, personal: true, inUse: false),
               CodexWorkspace(name: "Acme", personal: false, inUse: true)], "\(list)")
let byFlag = json(#"""
{"id":3,"result":{"activeSessionId":null,"sessions":[
  {"sessionId":"s1","isActive":true,"selectedWorkspaceAccountId":"w1",
   "workspaces":[{"accountId":"w1","name":" ","kind":"personal"}]}]}}
"""#)
check("the active login found by its flag where no id names it; a blank name is no name",
      CodexWorkspaces.parse(byFlag) == [CodexWorkspace(name: nil, personal: true, inUse: true)])
check("an error lists nothing (a codex without the request answers with one)",
      CodexWorkspaces.parse(json(#"{"id":3,"error":{"code":-32600,"message":"unknown variant"}}"#)).isEmpty)
check("no login lists nothing", CodexWorkspaces.parse(json(#"{"id":3,"result":{"activeSessionId":null,"sessions":[]}}"#)).isEmpty)
check("no answer lists nothing", CodexWorkspaces.parse(nil).isEmpty)

print("2. The line under the account")
check("one workspace is the account itself: no line", CodexWorkspaces.line([list[1]], agentLabel: "Codex") == nil)
let line = CodexWorkspaces.line(list, agentLabel: "Codex") ?? ""
check("two or more: each named, the one in use marked",
      line.contains("Personal · Acme (in use)") && line.hasPrefix("Workspaces: ") && line.contains(". Codex works"), line)

// MARK: 3. The wiring

print("3. The wiring")
let probe = source("SipAI/Models/AgentHomeProbe.swift")
check("the workspaces are asked beside the account, in one codex, with the experimental handshake",
      probe.contains("CodexWorkspaces.listRequest") && probe.contains("experimental: true"))
let rows = source("SipAI/Views/Settings/AgentGuideAccounts.swift")
check("each Codex account's row draws its login's workspaces", rows.contains("CodexWorkspaces.line("))
check("the list is held in memory, by folder, and cleared with the folder's sign-in",
      probe.contains("CodexWorkspaceStore.shared.note(") && probe.contains("answer.kind.isSignedIn ? answer.workspaces : []"))
let switches = ["accountSession/switch"].filter { needle in
    ["SipAI/Models/CodexWorkspaces.swift", "SipAI/Models/AgentHomeProbe.swift",
     "SipAI/Views/Settings/AgentGuideAccounts.swift"].contains { source($0).contains("\"" + needle) }
}
check("SipAI switches no workspace", switches.isEmpty)

// MARK: 4. Strings

print("4. Every sentence has a zh-Hans value")
let catalogData = (try? Data(contentsOf: URL(fileURLWithPath: root + "/SipAI/Resources/Localizable.xcstrings"))) ?? Data()
let strings = ((try? JSONSerialization.jsonObject(with: catalogData)) as? [String: Any])?["strings"] as? [String: Any] ?? [:]
func zh(_ key: String) -> Bool {
    let entry = strings[key] as? [String: Any]
    let unit = ((entry?["localizations"] as? [String: Any])?["zh-Hans"] as? [String: Any])?["stringUnit"]
        as? [String: Any]
    return unit?["state"] as? String == "translated"
}
for key in ["Personal", "Unnamed workspace", "%@ (in use)",
            "Workspaces: %@. %@ works in one at a time; its limits are the ones shown."] {
    check("zh-Hans: \(key)", zh(key))
}

// MARK: 5. The installed codex

print("5. The installed codex (token-free, offline)")
if schema.isEmpty || codex.isEmpty {
    print("  SKIP no codex on PATH")
} else {
    func ts(_ name: String) -> String {
        (try? String(contentsOfFile: schema + "/v2/" + name + ".ts", encoding: .utf8)) ?? ""
    }
    let client = (try? String(contentsOfFile: schema + "/ClientRequest.ts", encoding: .utf8)) ?? ""
    check("codex still has the request, with the refresh parameter",
          client.contains("\"method\": \"accountSession/list\"")
              && ts("AccountSessionsListParams").contains("refreshWorkspaceMetadata"))
    check("its answer still names the active login and its sessions",
          ts("AccountSessionsResponse").contains("activeSessionId") && ts("AccountSessionsResponse").contains("sessions"))
    let session = ts("AccountSession")
    check("a login still names its selected workspace and lists its workspaces",
          ["sessionId", "isActive", "selectedWorkspaceAccountId", "workspaces"].allSatisfy(session.contains))
    let workspace = ts("AccountSessionWorkspace")
    check("a workspace still has an id, a name and a kind",
          ["accountId", "name", "kind"].allSatisfy(workspace.contains))
    check("a workspace's kind is still personal or workspace",
          ts("AccountSessionWorkspaceKind").contains("\"personal\"") && ts("AccountSessionWorkspaceKind").contains("\"workspace\""))

    // The probe's two requests in one codex, in a throwaway home with no login.
    let p = Process()
    p.executableURL = URL(fileURLWithPath: codex)
    p.arguments = ["app-server"]
    var env = ProcessInfo.processInfo.environment.filter { key, _ in
        !key.hasPrefix("CODEX_") && !key.hasPrefix("OPENAI_")
            && !["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"].contains(key.uppercased())
    }
    env["CODEX_HOME"] = codexHome
    env["HTTPS_PROXY"] = "http://127.0.0.1:9"
    env["HTTP_PROXY"] = "http://127.0.0.1:9"
    p.environment = env
    let input = Pipe(), output = Pipe()
    p.standardInput = input
    p.standardOutput = output
    p.standardError = FileHandle.nullDevice
    var lines: [[String: Any]] = []
    if (try? p.run()) != nil {
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let send = { (line: String) in try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
        send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"sipai-harness","version":"0"},"capabilities":{"experimentalApi":true}}}"#)
        send(#"{"jsonrpc":"2.0","method":"initialized"}"#)
        send(#"{"jsonrpc":"2.0","id":2,"method":"account/read","params":{}}"#)
        send(CodexWorkspaces.listRequest)
        var buffer = Data()
        let deadline = Date().addingTimeInterval(30)
        let fd = output.fileHandleForReading.fileDescriptor
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        while Date() < deadline {
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = read(fd, &chunk, chunk.count)
            if n > 0 { buffer.append(contentsOf: chunk[0..<n]) } else { usleep(50_000) }
            lines = String(decoding: buffer, as: UTF8.self).split(separator: "\n")
                .compactMap { json(String($0)) }
            if lines.contains(where: { ($0["id"] as? NSNumber)?.intValue == 2 })
                && lines.contains(where: { ($0["id"] as? NSNumber)?.intValue == 3 }) { break }
        }
        try? input.fileHandleForWriting.close()
        p.terminate()
    }
    let account = lines.first { ($0["id"] as? NSNumber)?.intValue == 2 }
    let workspaces = lines.first { ($0["id"] as? NSNumber)?.intValue == 3 }
    check("codex answers the account beside the workspaces, in one process", account?["result"] != nil,
          "\(account ?? [:])")
    check("with no login, the workspaces list nothing",
          workspaces != nil && CodexWorkspaces.parse(workspaces).isEmpty, "\(workspaces ?? [:])")
}

print("\n\(passed)/\(passed + failed) checks passed")
exit(failed == 0 ? 0 : 1)
