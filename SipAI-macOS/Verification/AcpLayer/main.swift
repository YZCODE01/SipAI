// AcpLayer — see run.sh for what this pins and why.
import Foundation

nonisolated(unsafe) var passed = 0
nonisolated(unsafe) var failed = 0

func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if ok {
        passed += 1
        print("  ok    \(name)")
    } else {
        failed += 1
        let d = detail()
        print("  FAIL  \(name)" + (d.isEmpty ? "" : "\n        \(d)"))
    }
}

let srcRoot = CommandLine.arguments[1]

/// A JSON value written with its keys sorted, so two values compare by what they hold.
func canonical(_ value: Any?) -> String {
    guard let value else { return "nil" }
    if !(value is String || value is NSNumber), !JSONSerialization.isValidJSONObject(value) {
        return "not JSON: \(value)"
    }
    guard let data = try? JSONSerialization.data(
        withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
    else { return "not JSON: \(value)" }
    return String(decoding: data, as: UTF8.self)
}

func outcome(_ reply: [String: Any]) -> String {
    let o = reply["outcome"] as? [String: Any] ?? [:]
    return "\(o["outcome"] as? String ?? "?")/\(o["optionId"] as? String ?? "-")"
}

// MARK: - 1. The rules

print("\n1. The protocol's shapes (AcpProtocol)")

let hello = AcpProtocol.initializeParams(clientVersion: "9.9.9", forms: true)
let caps = hello["clientCapabilities"] as? [String: Any]
let fs = caps?["fs"] as? [String: Any]
let info = hello["clientInfo"] as? [String: Any]
check("the handshake: protocol version 1, SipAI by its own name, neither files nor a terminal",
      (hello["protocolVersion"] as? Int) == 1 && AcpProtocol.protocolVersion == 1
        && info?["name"] as? String == "SipAI" && info?["version"] as? String == "9.9.9"
        && (caps?["terminal"] as? Bool) == false
        && (fs?["readTextFile"] as? Bool) == false && (fs?["writeTextFile"] as? Bool) == false,
      canonical(hello))
check("…question forms declared for an agent that asks in them, and not otherwise",
      (caps?["elicitation"] as? [String: Any])?["form"] != nil
        && (AcpProtocol.initializeParams(clientVersion: "1", forms: false)["clientCapabilities"]
            as? [String: Any])?["elicitation"] == nil)
check("a session: opened in a folder with no MCP servers of SipAI's own, resumed by its id",
      canonical(AcpProtocol.newSessionParams(cwd: "/w")) == #"{"cwd":"/w","mcpServers":[]}"#
        && canonical(AcpProtocol.resumeParams(sessionId: "s", cwd: "/w"))
            == #"{"cwd":"/w","mcpServers":[],"sessionId":"s"}"#,
      canonical(AcpProtocol.newSessionParams(cwd: "/w")))
check("the message: one text block",
      canonical(AcpProtocol.promptParams(sessionId: "s", text: "hi"))
        == #"{"prompt":[{"text":"hi","type":"text"}],"sessionId":"s"}"#)

let offered: [[String: Any]] = [
    ["optionId": "approve", "name": "Approve once", "kind": "allow_once"],
    ["optionId": "approve_always", "name": "Approve for this session", "kind": "allow_always"],
    ["optionId": "reject", "name": "Reject", "kind": "reject_once"],
    ["optionId": "reject_always", "name": "Always reject", "kind": "reject_always"],
    ["optionId": "custom", "name": "Something else", "kind": "agent_specific"],
    ["optionId": "", "name": "An empty id"],
    ["name": "No id at all", "kind": "allow_once"],
    ["optionId": "nameless", "kind": "allow_once"],
]
let opts = AcpProtocol.permissionOptions(in: ["options": offered])
check("a permission request's answers: each the agent offered, in its order; one without an id or a name is none",
      opts.map(\.id) == ["approve", "approve_always", "reject", "reject_always", "custom"]
        && opts.first == AcpProtocol.PermissionOption(id: "approve", name: "Approve once", kind: "allow_once"),
      "\(opts)")
check("…and none when the request lists none", AcpProtocol.permissionOptions(in: [:]).isEmpty)
let drawn = AcpProtocol.choices(for: opts)
check("ACP's four kinds become the card's roles, in the agent's words; any other kind is a plain answer",
      drawn.map(\.role) == [.accept, .acceptForSession, .decline, .declineForSession, .other]
        && drawn.map(\.label) == opts.map(\.name) && drawn.map(\.id) == opts.map(\.id),
      "\(drawn)")
check("the reply: the answer chosen, by the agent's own id",
      outcome(AcpProtocol.permissionReply(to: .chose("approve_always"), options: opts)) == "selected/approve_always")
check("…an id the agent did not offer is never sent — cancelled instead",
      outcome(AcpProtocol.permissionReply(to: .chose("nonsense"), options: opts)) == "cancelled/-")
check("…Stop, a quit, a card that could not be drawn, a skip: cancelled, never an error reply",
      [CardResolution.cancelled, .declined(.unreadable), .declined(.unanswerable), .declined(.nonStop), .skipped]
        .allSatisfy { outcome(AcpProtocol.permissionReply(to: $0, options: opts)) == "cancelled/-" })
check("…a plan approval that names the mode it continues in goes back as the agent's own answer",
      outcome(AcpProtocol.permissionReply(to: .chose(PlanContinue.id(answer: "approve", mode: "some-mode")),
                                          options: opts)) == "selected/approve")

let textBlock: [String: Any] = ["type": "content", "content": ["type": "text", "text": "Running: ls"]]
let call = AcpProtocol.toolCall(update: ["sessionUpdate": "tool_call", "toolCallId": "c1",
                                         "rawInput": ["command": "ls"], "content": [textBlock]])
check("a tool call: its id, its parsed input and its content",
      call?.id == "c1" && call?.rawInput?["command"] as? String == "ls" && call?.content.count == 1)
let callUpdate = AcpProtocol.toolCall(update: ["sessionUpdate": "tool_call_update", "toolCallId": "c1",
                                               "status": "completed"])
check("…an update of it too: no input until the agent has parsed one, no content until it sends some",
      callUpdate?.id == "c1" && callUpdate?.rawInput == nil && callUpdate?.content.isEmpty == true)
check("…and nothing from any other update, or from a call with no id",
      AcpProtocol.toolCall(update: ["sessionUpdate": "agent_message_chunk"]) == nil
        && AcpProtocol.toolCall(update: ["sessionUpdate": "tool_call", "toolCallId": ""]) == nil
        && AcpProtocol.toolCall(update: ["sessionUpdate": "tool_call"]) == nil)

let content: [Any] = [
    ["type": "content", "content": ["type": "text", "text": "first"]],
    ["type": "content", "content": ["type": "image", "data": "AAAA"]],
    ["type": "diff", "path": "/w/a.txt", "oldText": "one\ntwo\n", "newText": "one\nTWO\n"],
    ["type": "content", "content": ["type": "text", "text": "second"]],
    ["type": "diff", "oldText": "a diff with no path"],
    "not an entry",
]
check("a call's content: its text blocks, in order; a block of another kind is no text",
      AcpProtocol.contentTexts(content) == ["first", "second"], "\(AcpProtocol.contentTexts(content))")
check("an edit sent as a diff: by its path, the old lines removed and the new ones added; one with no path is none",
      AcpProtocol.fileChanges(in: content)
        == [CardFileChange(path: "/w/a.txt", kind: "", diff: "-one\n-two\n+one\n+TWO")],
      "\(AcpProtocol.fileChanges(in: content))")
check("a diff: a trailing newline is not an empty last line; a file written whole is every line added",
      AcpProtocol.lineDiff(old: "a\n", new: "b\nc\n") == "-a\n+b\n+c"
        && AcpProtocol.lineDiff(old: "", new: "x") == "+x" && AcpProtocol.lineDiff(old: "", new: "").isEmpty)
check("a message chunk's text; a thought chunk, or a chunk that is no text, is none",
      AcpProtocol.messageChunk(update: ["sessionUpdate": "agent_message_chunk",
                                        "content": ["type": "text", "text": "Hello"]]) == "Hello"
        && AcpProtocol.messageChunk(update: ["sessionUpdate": "agent_thought_chunk",
                                             "content": ["type": "text", "text": "x"]]) == nil
        && AcpProtocol.messageChunk(update: ["sessionUpdate": "agent_message_chunk",
                                             "content": ["type": "image"]]) == nil)

check("a usage update is the agent's context count and the model's window; any other update none",
      AcpProtocol.usage(update: ["sessionUpdate": "usage_update", "used": 9061, "size": 1_048_576])
        .map { $0.used == 9061 && $0.size == 1_048_576 } ?? false
        && AcpProtocol.usage(update: ["sessionUpdate": "usage_update", "used": 12]).map { $0.size == nil } ?? false
        && AcpProtocol.usage(update: ["sessionUpdate": "agent_message_chunk"]) == nil)
check("the modes a session offers, read off its answer; none when it lists none",
      AcpProtocol.modeIds(in: ["modes": ["availableModes": [["id": "default"], ["id": "plan"]]]]) == ["default", "plan"]
        && AcpProtocol.modeIds(in: ["sessionId": "s"]) == nil)

// MARK: - 2. The client

/// An ACP agent scripted in this program. It reads what the client writes to
/// its stdin (a pipe) and answers through the peer — from ONE thread, the
/// order the peer asks of its reader. During a prompt it streams two updates,
/// asks a permission, then a question, and answers the prompt once both have
/// their replies.
final class ScriptedAgent: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [[String: Any]] = []
    private var version = 1
    private var sessionToGive = "s-1"
    private var refusesModel = false
    private var pendingPrompt: Any?
    private let readFD: Int32
    weak var peer: JSONRPCLinePeer?

    init(readFD: Int32) { self.readFD = readFD }

    /// Every line the client wrote, in order.
    var written: [[String: Any]] { lock.withLock { lines } }

    func set(version: Int? = nil, session: String? = nil, refusesModel refuse: Bool? = nil) {
        lock.withLock {
            if let version { self.version = version }
            if let session { sessionToGive = session }
            if let refuse { refusesModel = refuse }
        }
    }

    func start() {
        Thread { [self] in readLoop() }.start()
    }

    private func readLoop() {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(readFD, &chunk, chunk.count)
            if n <= 0 { return }
            buffer.append(contentsOf: chunk[0..<n])
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                if let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
                    take(object)
                }
            }
        }
    }

    private func take(_ object: [String: Any]) {
        lock.withLock { lines.append(object) }
        let id = object["id"]
        guard let method = object["method"] as? String else {
            // A reply to one of the agent's own requests.
            switch id as? String {
            case "perm-1": ask(id: "q-1", method: "elicitation/create", params: [
                "message": "Which one?",
                "requestedSchema": ["type": "object", "required": ["q0"], "properties": [
                    "q0": ["type": "string", "title": "Pick", "oneOf": [["const": "A"], ["const": "B"]]]]]])
            case "q-1": if let prompt = pendingPrompt { answer(prompt, ["stopReason": "end_turn"]) }
            default: break
            }
            return
        }
        // A notification: recorded, nothing to answer.
        guard let id else { return }
        let params = object["params"] as? [String: Any] ?? [:]
        let (version, session, refuse) = lock.withLock { (self.version, sessionToGive, refusesModel) }
        switch method {
        case "initialize":
            answer(id, ["protocolVersion": version, "agentCapabilities": ["loadSession": true]])
        case "session/new":
            answer(id, session.isEmpty ? [:] : ["sessionId": session, "modes": ["currentModeId": "default"]])
        case "session/resume":
            // One session this agent never answers for.
            if params["sessionId"] as? String == "s-silent" { return }
            answer(id, [:])
        case "session/set_mode":
            answer(id, [:])
        case "session/set_model":
            if refuse { fail(id, code: -32603, message: "no such model") } else { answer(id, [:]) }
        case "session/set_config_option":
            // The session's options as they now stand: the levels on offer
            // follow the model.
            answer(id, ["configOptions": [
                ["id": "model", "currentValue": params["value"] ?? ""],
                ["id": "thought_level", "currentValue": "low", "options": [["value": "low"], ["value": "high"]]]]])
        case "session/prompt":
            pendingPrompt = id
            let sid = params["sessionId"] as? String ?? ""
            notify("session/update", ["sessionId": sid, "update": [
                "sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Hello"]]])
            notify("session/update", ["sessionId": sid, "update": [
                "sessionUpdate": "tool_call", "toolCallId": "c1", "title": "List", "rawInput": ["path": "/w"]]])
            ask(id: "perm-1", method: "session/request_permission", params: [
                "sessionId": sid, "toolCall": ["toolCallId": "c1", "title": "List"],
                "options": [["optionId": "allow", "name": "Allow", "kind": "allow_once"],
                            ["optionId": "deny", "name": "Deny", "kind": "reject_once"]]])
        default:
            fail(id, code: JSONRPCLinePeer.methodNotFound, message: "Method not found")
        }
    }

    private func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        peer?.receive(line: String(decoding: data, as: UTF8.self))
    }

    private func answer(_ id: Any, _ result: [String: Any]) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func fail(_ id: Any, code: Int, message: String) {
        send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private func notify(_ method: String, _ params: [String: Any]) {
        send(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func ask(id: String, method: String, params: [String: Any]) {
        send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }
}

@MainActor
func waitFor(_ condition: () -> Bool, seconds: Double = 2) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}

@MainActor
func clientChecks() async {
    print("\n2. The client, over the real peer, against a scripted agent (AcpClient)")
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else {
        check("a pipe for the scripted agent", false)
        return
    }
    let agent = ScriptedAgent(readFD: fds[0])
    let peer = JSONRPCLinePeer(label: "acp-layer", writing: fds[1],
                               deliver: JSONRPCLinePeer.deliverOnMainQueue)
    agent.peer = peer
    agent.start()
    let acp = AcpClient(peer: peer)

    var updates: [(session: String?, update: [String: Any])] = []
    var permissionAsks: [[String: Any]] = []
    var questionAsks: [[String: Any]] = []
    acp.onUpdate { session, update in updates.append((session, update)) }
    acp.onPermissionRequest { inbound in
        let params = inbound.params as? [String: Any] ?? [:]
        permissionAsks.append(params)
        inbound.reply(AcpProtocol.permissionReply(to: .chose("allow"),
                                                  options: AcpProtocol.permissionOptions(in: params)))
    }
    acp.onQuestion { inbound in
        questionAsks.append(inbound.params as? [String: Any] ?? [:])
        inbound.reply(["action": "decline"])
    }
    func lastRequest(_ method: String) -> [String: Any]? {
        agent.written.last { ($0["method"] as? String) == method }
    }

    do {
        let answer = try await acp.initialize(clientVersion: "9.9.9", forms: true)
        check("the handshake: the agent's own answer comes back",
              (answer?["agentCapabilities"] as? [String: Any])?["loadSession"] as? Bool == true)
        check("…asked with the protocol's own request, its params the rules'",
              canonical(lastRequest("initialize")?["params"])
                == canonical(AcpProtocol.initializeParams(clientVersion: "9.9.9", forms: true))
                && lastRequest("initialize")?["jsonrpc"] as? String == "2.0",
              canonical(lastRequest("initialize")))
        let opened = try await acp.newSession(cwd: "/w")
        check("a new session: its id and the agent's whole answer, opened with the rules' params",
              opened?.id == "s-1" && opened?.answer["modes"] != nil
                && canonical(lastRequest("session/new")?["params"])
                    == canonical(AcpProtocol.newSessionParams(cwd: "/w")))
        try await acp.resumeSession("s-0", cwd: "/w")
        try await acp.setMode("plan", sessionId: "s-1")
        try await acp.setModel("m-1", sessionId: "s-1")
        check("a session resumed, its mode and its model set, each by the protocol's own request",
              canonical(lastRequest("session/resume")?["params"])
                == canonical(AcpProtocol.resumeParams(sessionId: "s-0", cwd: "/w"))
                && canonical(lastRequest("session/set_mode")?["params"]) == #"{"modeId":"plan","sessionId":"s-1"}"#
                && canonical(lastRequest("session/set_model")?["params"]) == #"{"modelId":"m-1","sessionId":"s-1"}"#,
              canonical(lastRequest("session/set_model")))
        let options = try await acp.setConfigOption("model", value: "m-3", sessionId: "s-1")
        check("one of the session's own options set by the protocol's own request, answered with every option",
              canonical(lastRequest("session/set_config_option")?["params"])
                == #"{"configId":"model","sessionId":"s-1","value":"m-3"}"#
                && (options?["configOptions"] as? [Any])?.count == 2,
              canonical(lastRequest("session/set_config_option")))
        let ended = try await acp.prompt("hello", sessionId: "s-1")
        check("the message: the rules' params, and the agent's answer once its turn is over",
              canonical(lastRequest("session/prompt")?["params"])
                == canonical(AcpProtocol.promptParams(sessionId: "s-1", text: "hello"))
                && ended?["stopReason"] as? String == "end_turn",
              canonical(ended))
        check("the updates reach the driver while the turn runs, in order, each with the session it names",
              updates.count == 2 && updates.allSatisfy { $0.session == "s-1" }
                && AcpProtocol.messageChunk(update: updates[0].update) == "Hello"
                && AcpProtocol.toolCall(update: updates[1].update)?.id == "c1",
              "\(updates.map(\.update))")
        let permissionReply = agent.written.first { ($0["id"] as? String) == "perm-1" }
        check("a permission request reaches the driver, and its answer goes back in the protocol's shape",
              permissionAsks.count == 1
                && outcome(permissionReply?["result"] as? [String: Any] ?? [:]) == "selected/allow",
              canonical(permissionReply))
        let questionReply = agent.written.first { ($0["id"] as? String) == "q-1" }
        check("a question form reaches the driver — never refused as a method nobody handles",
              questionAsks.count == 1
                && (questionReply?["result"] as? [String: Any])?["action"] as? String == "decline",
              canonical(questionReply))
        acp.cancel(sessionId: "s-1")
        let arrived = await waitFor { agent.written.contains { ($0["method"] as? String) == "session/cancel" } }
        let cancel = agent.written.last { ($0["method"] as? String) == "session/cancel" }
        check("Stop: the protocol's own notification, naming the session, with nothing to answer",
              arrived && cancel?["id"] == nil && canonical(cancel?["params"]) == #"{"sessionId":"s-1"}"#,
              canonical(cancel))
    } catch {
        check("the scripted conversation runs to its end", false, "\(error)")
    }

    agent.set(refusesModel: true)
    do {
        try await acp.setModel("m-2", sessionId: "s-1")
        check("a refusal comes back in the agent's own words", false, "it was answered")
    } catch let failure as JSONRPCLinePeer.Failure {
        check("a refusal comes back in the agent's own words",
              failure == .remote(code: -32603, message: "no such model"), "\(failure)")
    } catch {
        check("a refusal comes back in the agent's own words", false, "\(error)")
    }
    do {
        try await acp.resumeSession("s-silent", cwd: "/w", timeout: 0.3)
        check("a request the agent never answers ends at its bound", false, "it was answered")
    } catch let failure as JSONRPCLinePeer.Failure {
        check("a request the agent never answers ends at its bound", failure == .timedOut, "\(failure)")
    } catch {
        check("a request the agent never answers ends at its bound", false, "\(error)")
    }
    agent.set(session: "")
    do {
        let none = try await acp.newSession(cwd: "/w")
        check("a new session the agent names no id for is none: it cannot be prompted", none == nil)
    } catch {
        check("a new session the agent names no id for is none: it cannot be prompted", false, "\(error)")
    }
    agent.set(version: 2)
    do {
        let other = try await acp.initialize(clientVersion: "9.9.9", forms: false)
        check("an agent that speaks another version of the protocol is no answer", other == nil)
    } catch {
        check("an agent that speaks another version of the protocol is no answer", false, "\(error)")
    }
    peer.close(reason: "done")
}

// MARK: - 3. One spelling

func sourceChecks() {
    print("\n3. One spelling (the sources)")
    let app = srcRoot + "/SipAI"
    let models = app + "/Models"
    // Every Swift file of the app, by its path under SipAI/: a driver, or a
    // view that reaches past one, may sit in any folder.
    let paths = (FileManager.default.subpaths(atPath: app) ?? [])
        .filter { $0.hasSuffix(".swift") }.sorted()
    func read(_ name: String) -> String {
        (try? String(contentsOfFile: models + "/" + name, encoding: .utf8)) ?? ""
    }
    let methods = ["session/new", "session/load", "session/resume", "session/list", "session/prompt",
                   "session/cancel", "session/set_mode", "session/set_model", "session/set_config_option",
                   "session/request_permission", "session/update", "elicitation/create"]
    var strays: [String] = []
    for path in paths where path != "Models/Acp.swift" {
        let text = (try? String(contentsOfFile: app + "/" + path, encoding: .utf8)) ?? ""
        for method in methods where text.contains("\"\(method)\"") {
            strays.append("\(path): \(method)")
        }
    }
    check("every ACP method is spelled in Acp.swift alone",
          paths.contains("Models/Acp.swift") && strays.isEmpty, strays.joined(separator: ", "))
    let shared = read("Acp.swift")
    let spoken = ["session/new", "session/resume", "session/prompt", "session/cancel", "session/set_mode",
                  "session/set_model", "session/request_permission", "session/update", "elicitation/create"]
    check("…and every one the client speaks is there", spoken.allSatisfy { shared.contains("\"\($0)\"") })
    let driver = read("KimiAcpTurn.swift")
    let ownRequests = driver.components(separatedBy: "peer.request(").dropFirst()
    check("Kimi Code's driver speaks through the shared client; the one request it makes itself is its own session/delete",
          driver.contains("AcpClient(peer: peer)") && !driver.contains("peer.notify(")
            && !driver.contains("peer.onNotification") && !driver.contains("peer.handle(")
            && ownRequests.count == 2 && ownRequests.allSatisfy { $0.hasPrefix("\"session/delete\"") },
          "\(ownRequests.count) request(s) of its own")
    let rules = read("KimiAcp.swift")
    check("the protocol's rules are spelled once — not again in Kimi Code's",
          !rules.isEmpty && !rules.contains("static let protocolVersion") && !rules.contains("static func initializeParams(")
            && !rules.contains("static func newSessionParams(") && !rules.contains("static func promptParams(")
            && !rules.contains("struct Option") && !rules.contains("static func permissionReply(")
            && !rules.contains("static func lineDiff(") && !rules.contains("static func messageChunk(")
            && !rules.contains("static func choices(for options"))
}

Task { @MainActor in
    await clientChecks()
    sourceChecks()
    print("\n\(passed) passed, \(failed) failed")
    exit(failed == 0 ? 0 : 1)
}
dispatchMain()
