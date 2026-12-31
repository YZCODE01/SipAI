// Acp.swift
// The Agent Client Protocol (ACP) as SipAI speaks it — the one layer for
// every agent it drives through its ACP front end. ACP is how an editor
// drives an agent CLI as a child process: JSON-RPC over the child's stdin
// and stdout, one JSON value per line (`JSONRPCLinePeer`). Through it an
// agent can ASK mid-turn — a permission (`session/request_permission`), a
// plan to review (the same request, with the agent's plan answers), a
// question (`elicitation/create`) — where its one-shot headless command
// cannot.
//
// Two halves:
//
//  * `AcpProtocol`, the protocol's own shapes: the requests' params, the
//    answers to a permission request, what a tool call and a message chunk
//    carry. Foundation only, and free of the runner and the views, so the
//    harnesses compile it on its own.
//  * `AcpClient`, the requests themselves over one peer: the handshake,
//    opening a session, its mode and model, the message, Stop, and the
//    agent's own updates and requests handed to the driver.
//
// What an agent DOES with the protocol is its own driver's: which ACP mode
// each of SipAI's modes is, what a request's card shows, where the
// transcript is read from, what keeps the child up once the prompt is
// answered, and any method of its own beyond the protocol (Kimi Code's are
// `KimiAcpTurn` and the rules in KimiAcp.swift). A second copy of the
// protocol inside another driver is how the two drift.

import Foundation

enum AcpProtocol {

    // MARK: - The conversation

    /// The ACP version SipAI speaks. `initialize` answers with the agent's;
    /// another number is a protocol this file was not written against.
    static let protocolVersion = 1

    /// What SipAI declares. No file system and no terminal — the agent then
    /// reads, writes and runs commands itself, as its headless run does —
    /// `forms` for an agent that asks its questions as forms
    /// (`elicitation/create`), and `notices` for one that then sends what
    /// it has to warn about as a `notice` update (`notice(update:)`) rather
    /// than inside its reply's text. SipAI names itself, as it does to every
    /// agent it drives.
    static func initializeParams(clientVersion: String, forms: Bool, notices: Bool = false) -> [String: Any] {
        var capabilities: [String: Any] = [
            "fs": ["readTextFile": false, "writeTextFile": false],
            "terminal": false,
        ]
        if forms { capabilities["elicitation"] = ["form": [String: Any]()] }
        if notices { capabilities["session"] = ["notices": [String: Any]()] }
        return [
            "protocolVersion": protocolVersion,
            "clientCapabilities": capabilities,
            "clientInfo": ["name": "SipAI", "version": clientVersion],
        ]
    }

    /// A new session in `cwd` — the folder as the agent should file it (the
    /// driver resolves it) — with no MCP servers of SipAI's own.
    static func newSessionParams(cwd: String) -> [String: Any] {
        ["cwd": cwd, "mcpServers": [Any]()]
    }

    /// `session/fork`: the conversation to branch, the new one's folder, no
    /// MCP servers of SipAI's, and the agent's own `_meta` where it reads
    /// one (which step to branch at, for an agent that can say).
    static func forkParams(sessionId: String, cwd: String, meta: [String: Any]?) -> [String: Any] {
        var params: [String: Any] = ["sessionId": sessionId, "cwd": cwd, "mcpServers": [Any]()]
        if let meta { params["_meta"] = meta }
        return params
    }

    static func resumeParams(sessionId: String, cwd: String) -> [String: Any] {
        ["sessionId": sessionId, "cwd": cwd, "mcpServers": [Any]()]
    }

    /// The user's message: its images first, each as an image block (the
    /// agent must declare `promptCapabilities.image`), then its words as one
    /// text block.
    static func promptParams(sessionId: String, text: String,
                             images: [(mimeType: String, base64: String)] = [])
        -> [String: Any] {
        var blocks: [[String: Any]] = images.map {
            ["type": "image", "mimeType": $0.mimeType, "data": $0.base64]
        }
        blocks.append(["type": "text", "text": text])
        return ["sessionId": sessionId, "prompt": blocks]
    }

    // MARK: - Permission requests

    /// One of the agent's answers to a `session/request_permission`, exactly
    /// as it offered it.
    struct PermissionOption: Equatable {
        let id: String
        let name: String
        /// ACP's `allow_once` / `allow_always` / `reject_once` /
        /// `reject_always`.
        let kind: String
    }

    static func permissionOptions(in params: [String: Any]) -> [PermissionOption] {
        guard let raw = params["options"] as? [Any] else { return [] }
        return raw.compactMap { item in
            guard let o = item as? [String: Any],
                  let id = o["optionId"] as? String, !id.isEmpty,
                  let name = o["name"] as? String
            else { return nil }
            return PermissionOption(id: id, name: name, kind: (o["kind"] as? String) ?? "")
        }
    }

    /// A tool request's answers, in the agent's order and words. The kind is
    /// the agent's own statement of what an answer does.
    static func choices(for options: [PermissionOption]) -> [CardChoice] {
        options.map { option in
            let role: CardChoiceRole
            switch option.kind {
            case "allow_once": role = .accept
            case "allow_always": role = .acceptForSession
            case "reject_once": role = .decline
            case "reject_always": role = .declineForSession
            default: role = .other
            }
            return CardChoice(id: option.id, label: option.name, role: role)
        }
    }

    /// The reply to a permission request — an outcome, never an error reply.
    /// Only an answer the agent offered is sent as chosen (an agent reads any
    /// other id as a refusal); everything else — Stop, a quit, a card that
    /// could not be drawn — is `cancelled`.
    static func permissionReply(to resolution: CardResolution,
                                options: [PermissionOption]) -> [String: Any] {
        // A plan approval that names a mode is the agent's own answer for it.
        if case .chose(let picked) = resolution {
            let id = PlanContinue.split(picked).answer
            if options.contains(where: { $0.id == id }) {
                return ["outcome": ["outcome": "selected", "optionId": id]]
            }
        }
        return ["outcome": ["outcome": "cancelled"]]
    }

    // MARK: - What a tool call carries

    /// A tool call's id, its parsed input once the agent has sent it, and its
    /// content, from a `tool_call` or `tool_call_update`. Nil for any other
    /// update, and for a call with no id.
    static func toolCall(update: [String: Any]) -> (id: String, rawInput: [String: Any]?, content: [Any])? {
        let kind = update["sessionUpdate"] as? String
        guard kind == "tool_call" || kind == "tool_call_update",
              let id = update["toolCallId"] as? String, !id.isEmpty
        else { return nil }
        return (id, update["rawInput"] as? [String: Any], update["content"] as? [Any] ?? [])
    }

    /// The texts of a tool call's content blocks, in order — the entries
    /// `{type: content, content: {type: text, text}}`.
    static func contentTexts(_ content: [Any]) -> [String] {
        content.compactMap { item in
            guard let entry = item as? [String: Any],
                  (entry["type"] as? String) == "content",
                  let inner = entry["content"] as? [String: Any],
                  (inner["type"] as? String) == "text"
            else { return nil }
            return inner["text"] as? String
        }
    }

    /// The edits a tool call's content carries as diffs (`{type: diff, path,
    /// oldText, newText}`), each as the lines it removes and adds.
    static func fileChanges(in content: [Any]) -> [CardFileChange] {
        content.compactMap { item in
            guard let entry = item as? [String: Any],
                  (entry["type"] as? String) == "diff",
                  let path = entry["path"] as? String
            else { return nil }
            let old = entry["oldText"] as? String ?? ""
            let new = entry["newText"] as? String ?? ""
            return CardFileChange(path: path, kind: "", diff: lineDiff(old: old, new: new))
        }
    }

    /// The old text's lines removed and the new text's added — what an edit
    /// sent as two snippets IS. A trailing newline is not an empty last line.
    static func lineDiff(old: String, new: String) -> String {
        func lines(_ s: String) -> [String] {
            guard !s.isEmpty else { return [] }
            var parts = s.components(separatedBy: "\n")
            if parts.last == "" { parts.removeLast() }
            return parts
        }
        return (lines(old).map { "-" + $0 } + lines(new).map { "+" + $0 })
            .joined(separator: "\n")
    }

    /// The text of an `agent_message_chunk`, or nil for any other update.
    static func messageChunk(update: [String: Any]) -> String? {
        guard (update["sessionUpdate"] as? String) == "agent_message_chunk",
              let content = update["content"] as? [String: Any],
              (content["type"] as? String) == "text"
        else { return nil }
        return content["text"] as? String
    }

    /// A `notice` update — what an agent warns a client about that declared
    /// notices (`initializeParams(… notices: true)`): its severity, title
    /// and description. Nil for any other update.
    static func notice(update: [String: Any]) -> (severity: String, title: String, description: String)? {
        guard (update["sessionUpdate"] as? String) == "notice",
              let title = update["title"] as? String, !title.isEmpty
        else { return nil }
        return (update["severity"] as? String ?? "", title, update["description"] as? String ?? "")
    }

    /// A `usage_update`'s context figures: what the conversation takes up
    /// (`used`) and the model's window (`size`), in the agent's own count.
    /// Nil for any other update.
    static func usage(update: [String: Any]) -> (used: Int, size: Int?)? {
        guard (update["sessionUpdate"] as? String) == "usage_update",
              let used = (update["used"] as? NSNumber)?.intValue
        else { return nil }
        return (used, (update["size"] as? NSNumber)?.intValue)
    }

    /// The ids of the modes a session's answer offers (`modes
    /// .availableModes`), or nil when the answer lists none.
    static func modeIds(in answer: [String: Any]) -> [String]? {
        guard let modes = answer["modes"] as? [String: Any],
              let available = modes["availableModes"] as? [Any]
        else { return nil }
        return available.compactMap { ($0 as? [String: Any])?["id"] as? String }
    }

    /// The names of the commands an `available_commands_update` offers, in
    /// its order and as often as it names each, or nil for any other
    /// update.
    static func availableCommands(update: [String: Any]) -> [String]? {
        guard (update["sessionUpdate"] as? String) == "available_commands_update",
              let commands = update["availableCommands"] as? [Any]
        else { return nil }
        return commands.compactMap { ($0 as? [String: Any])?["name"] as? String }
    }
}

// MARK: - The requests

/// The requests of one ACP conversation, over `peer`. Each waits for the
/// agent's answer and throws what the peer throws: a refusal in the agent's
/// own words (`JSONRPCLinePeer.Failure.remote`), a conversation that ended,
/// a bound that passed, a cancelled task.
@MainActor
struct AcpClient {
    let peer: JSONRPCLinePeer

    /// The updates the agent streams while a prompt runs, each with the
    /// session it names. Register before the first request.
    func onUpdate(_ handle: @escaping (_ sessionId: String?, _ update: [String: Any]) -> Void) {
        peer.onNotification = { method, params in
            guard method == "session/update",
                  let params = params as? [String: Any],
                  let update = params["update"] as? [String: Any]
            else { return }
            handle(params["sessionId"] as? String, update)
        }
    }

    /// The agent's permission requests — a tool call to approve, or a plan
    /// to review. Each is answered exactly once (`AcpProtocol.permissionReply`).
    func onPermissionRequest(_ handle: @escaping (JSONRPCLinePeer.Inbound) -> Void) {
        peer.handle("session/request_permission", handle)
    }

    /// The agent's questions as a form, for an agent told it may ask in
    /// forms (`initialize(… forms: true)`).
    func onQuestion(_ handle: @escaping (JSONRPCLinePeer.Inbound) -> Void) {
        peer.handle("elicitation/create", handle)
    }

    /// The handshake: the agent's answer, or nil when it speaks another
    /// version of the protocol.
    func initialize(clientVersion: String, forms: Bool, notices: Bool = false,
                    timeout: TimeInterval? = nil) async throws -> [String: Any]? {
        let params = AcpProtocol.initializeParams(clientVersion: clientVersion, forms: forms, notices: notices)
        let answer = try await peer.request("initialize", params: params, timeout: timeout) as? [String: Any]
        guard (answer?["protocolVersion"] as? NSNumber)?.intValue == AcpProtocol.protocolVersion
        else { return nil }
        return answer
    }

    /// A new session: its id and the agent's whole answer, or nil when the
    /// answer names no session — one that cannot be prompted.
    func newSession(cwd: String) async throws -> (id: String, answer: [String: Any])? {
        let params = AcpProtocol.newSessionParams(cwd: cwd)
        let answer = try await peer.request("session/new", params: params) as? [String: Any]
        guard let answer, let id = answer["sessionId"] as? String, !id.isEmpty else { return nil }
        return (id, answer)
    }

    /// The agent's sessions. An agent that needs a sign-in to answer
    /// refuses it until there is one, so the answer also says whether the
    /// agent is signed in.
    func listSessions(timeout: TimeInterval? = nil) async throws -> [String: Any]? {
        try await peer.request("session/list", params: [String: Any](), timeout: timeout) as? [String: Any]
    }

    /// Sign the agent in by one of the `authMethods` its `initialize`
    /// answer lists. A browser method is answered only once the user has
    /// finished in the browser, so the bound is the caller's.
    func authenticate(methodId: String, timeout: TimeInterval? = nil) async throws -> [String: Any]? {
        try await peer.request("authenticate", params: ["methodId": methodId],
                               timeout: timeout) as? [String: Any]
    }

    /// Sign the agent out — offered when `initialize` answers
    /// `agentCapabilities.auth.logout`.
    func logout(timeout: TimeInterval? = nil) async throws -> [String: Any]? {
        try await peer.request("logout", params: [String: Any](), timeout: timeout) as? [String: Any]
    }

    /// An existing session, opened again.
    @discardableResult
    func resumeSession(_ sessionId: String, cwd: String,
                       timeout: TimeInterval? = nil) async throws -> [String: Any]? {
        let params = AcpProtocol.resumeParams(sessionId: sessionId, cwd: cwd)
        return try await peer.request("session/resume", params: params, timeout: timeout) as? [String: Any]
    }

    /// A new session branched from `sessionId`: its id, or nil when the
    /// answer names none.
    func forkSession(_ sessionId: String, cwd: String, meta: [String: Any]?,
                     timeout: TimeInterval? = nil) async throws -> String? {
        let params = AcpProtocol.forkParams(sessionId: sessionId, cwd: cwd, meta: meta)
        let answer = try await peer.request("session/fork", params: params, timeout: timeout)
            as? [String: Any]
        guard let id = answer?["sessionId"] as? String, !id.isEmpty else { return nil }
        return id
    }

    /// A session opened in this process, let go — offered when `initialize`
    /// answers `sessionCapabilities.close`.
    @discardableResult
    func closeSession(_ sessionId: String, timeout: TimeInterval? = nil) async throws -> [String: Any]? {
        try await peer.request("session/close", params: ["sessionId": sessionId], timeout: timeout) as? [String: Any]
    }

    @discardableResult
    func setMode(_ modeId: String, sessionId: String,
                 timeout: TimeInterval? = nil) async throws -> [String: Any]? {
        let params = ["sessionId": sessionId, "modeId": modeId]
        return try await peer.request("session/set_mode", params: params, timeout: timeout) as? [String: Any]
    }

    @discardableResult
    func setModel(_ modelId: String, sessionId: String) async throws -> [String: Any]? {
        let params = ["sessionId": sessionId, "modelId": modelId]
        return try await peer.request("session/set_model", params: params) as? [String: Any]
    }

    /// One of the session's own options (`configOptions`: its model, the
    /// model's thinking level) set to one of the values the agent offers
    /// for it. The agent answers with every option as it now stands — an
    /// option's values can follow another's — or refuses, in its words, a
    /// value it does not offer.
    @discardableResult
    func setConfigOption(_ configId: String, value: String,
                         sessionId: String) async throws -> [String: Any]? {
        let params = ["sessionId": sessionId, "configId": configId, "value": value]
        return try await peer.request("session/set_config_option", params: params) as? [String: Any]
    }

    /// The user's message. Answered once the agent's turn is over.
    @discardableResult
    func prompt(_ text: String, images: [(mimeType: String, base64: String)] = [],
                sessionId: String) async throws -> [String: Any]? {
        let params = AcpProtocol.promptParams(sessionId: sessionId, text: text, images: images)
        return try await peer.request("session/prompt", params: params) as? [String: Any]
    }

    /// Stop: the agent answers the running prompt as cancelled.
    func cancel(sessionId: String) {
        peer.notify("session/cancel", params: ["sessionId": sessionId])
    }
}
