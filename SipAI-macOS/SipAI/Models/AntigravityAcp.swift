// AntigravityAcp.swift
// The Antigravity CLI's (`agy`) own rules for a turn SipAI runs through its
// ACP server, `agy acp`: the process each of SipAI's modes runs, the ACP
// mode it states, what a permission request's card shows, the card for a
// question agy asks and the answer agy is sent, the words a failed turn is
// told in, the line a request agy retries shows, and how the turn is
// followed in agy's own transcript while it runs (`AntigravityTurnFollow`).
// The protocol is the shared layer's (Acp.swift); the driver is
// `AntigravityAcpTurn`.
//
// Every agy turn runs through `agy acp`, whatever the mode: a headless
// `agy -p` refuses what Default would ask and ends the turn there, so only
// agy's front end can ask the user anything. Foundation only, and free of
// the runner and the views, so the harness compiles it on its own.

import Foundation

enum AntigravityAcp {

    // MARK: - The process and the mode

    /// `agy acp`, and for the row that approves everything the flag agy
    /// itself has for it — a property of the process, not a mode a session
    /// can be told.
    static func arguments(for permissionMode: String?) -> [String] {
        permissionMode == AgentAskingMode.agySkipPermissions
            ? ["acp", "--dangerously-skip-permissions"] : ["acp"]
    }

    /// The ACP mode a turn states, or nil for a turn that states none and
    /// runs in the mode agy opens every session in — its own default. agy
    /// keeps a mode only for the process that was told it (a new `agy acp`
    /// resumes a conversation in its default again), so a turn in any other
    /// mode states it every time.
    static func modeId(for permissionMode: String?) -> String? {
        switch permissionMode {
        case AgentAskingMode.agyAcceptEdits: return "accept-edits"
        case AgentAskingMode.agyAuto: return "auto"
        case AgentAskingMode.agyPlan: return "plan"
        default: return nil
        }
    }

    /// The session's own options a turn sets: its model, then the model's
    /// thinking level — the values agy offers in `configOptions`, set
    /// through `session/set_config_option`. The model goes first: the levels
    /// on offer follow the model.
    static let modelOption = "model"
    static let thinkingLevelOption = "thought_level"

    // MARK: - A permission request

    /// A permission request's card: agy's own answers (Allow, Deny), the
    /// tool under agy's own name, and what the call would do — a command
    /// with the conversation's folder and the reason the model gave, the
    /// lines an edit or a write changes, else agy's own title for the call.
    /// Nil for a request that offers no answer, which is answered cancelled.
    static func permissionCard(params: [String: Any], cwd: String)
    -> (toolName: String, toolInput: [String: Any], content: PermissionCardContent)? {
        let options = AcpProtocol.permissionOptions(in: params)
        guard !options.isEmpty else { return nil }
        let call = params["toolCall"] as? [String: Any] ?? [:]
        let title = (call["title"] as? String) ?? ""
        let name = (call["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? title
        let input = (call["rawInput"] as? [String: Any]) ?? (call["args"] as? [String: Any]) ?? [:]
        let preview = permissionPreview(name: name, input: input, content: call["content"] as? [Any] ?? [],
                                        title: title, cwd: cwd)
        let choices = AcpProtocol.choices(for: options)
        return (name, input, PermissionCardContent(prompt: nil, preview: preview, choices: choices))
    }

    /// agy names its tools and their arguments in its own words
    /// (`run_command` with `CommandLine`, `write_file` and `edit_file` with
    /// `Path`); a command always runs in the conversation's folder.
    private static func permissionPreview(name: String, input: [String: Any], content: [Any], title: String,
                                          cwd: String) -> CardPreview {
        func text(_ key: String) -> String? {
            (input[key] as? String).flatMap {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
            }
        }
        // An edit agy sends as a diff.
        let diffs = AcpProtocol.fileChanges(in: content)
        if !diffs.isEmpty { return .fileChanges(diffs, reason: nil) }
        switch name {
        case "run_command":
            if let command = text("CommandLine") {
                return .command(command, cwd: cwd, reason: text("toolSummary"))
            }
        case "write_file":
            if let path = text("Path") {
                let diff = AcpProtocol.lineDiff(old: "", new: (input["Content"] as? String) ?? "")
                return .fileChanges([CardFileChange(path: path, kind: "", diff: diff)], reason: nil)
            }
        case "edit_file":
            if let path = text("Path") {
                let target = (input["Target"] as? String) ?? ""
                let diff = AcpProtocol.lineDiff(old: target, new: (input["Replacement"] as? String) ?? "")
                return .fileChanges([CardFileChange(path: path, kind: "", diff: diff)], reason: nil)
            }
        default:
            break
        }
        let said = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return said.isEmpty ? .nothing : .text(said)
    }

    // MARK: - What the transcript never holds

    /// agy's own words for a model request that failed, streamed in place
    /// of an answer: "⚠ agent executor error: <what the provider said>".
    static let executorErrorMarker = "agent executor error:"

    /// The words of a failure agy streamed in place of the turn's answer,
    /// from agy's own phrase on — nil when `streamed` holds none. agy keeps
    /// nothing of such a turn in its transcript but the user's message, so
    /// these words are said here or nowhere.
    static func failureWords(streamed: String) -> String? {
        guard let marker = streamed.range(of: executorErrorMarker) else { return nil }
        let words = String(streamed[marker.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }

    /// A model request agy is retrying — Google refused it for want of
    /// capacity or quota — as agy's own terminal says it while it waits,
    /// "Model unavailable (attempt 2/9), retrying in 12s", without the
    /// countdown (the line is no clock) and the ceiling, which agy's record
    /// does not hold. agy writes an `ERROR_MESSAGE` record as each attempt
    /// fails — `API error (attempt N): <the refusal>`, the refusal spelled
    /// as the route it went by spells it — and sends nothing of it over ACP.
    /// A failure agy does not retry is no such record: it ends the turn with
    /// agy's executor error. Nil for any other words.
    static func retryNotice(error: String) -> String? {
        let opening = "API error (attempt "
        guard error.hasPrefix(opening) else { return nil }
        let attempt = error.dropFirst(opening.count).prefix { $0.isASCII && $0.isNumber }
        guard !attempt.isEmpty, error.dropFirst(opening.count + attempt.count).hasPrefix("):") else { return nil }
        return "Model unavailable (attempt \(attempt)), retrying"
    }

    // MARK: - Words

    /// What a send says while another agy has the conversation open: its
    /// terminal, from the first message until it exits, or a headless run.
    /// agy's own lock says so; nothing in agy refuses a second writer, and
    /// two writing at once damage the conversation.
    static func openElsewhereMessage(agentName: String) -> String {
        String(localized: "This session is open in another \(agentName), such as its terminal. Exit it there, then send again.",
               comment: "Runner error: an Antigravity CLI conversation is open in another agy process (its terminal, or a headless run), so SipAI does not send into it; placeholder is the agent label")
    }

    /// What a turn says when the installed agy is older than the one every
    /// fact the driver rests on was measured on (`AgentAskingMode
    /// .agyVersionFloor`): nothing runs.
    static func needsNewerMessage(agentName: String) -> String {
        let floor = AgentAskingMode.agyVersionFloor
        return String(localized: "This needs \(agentName) \(floor) or newer. Update it, then send again.",
                      comment: "Runner error: the installed Antigravity CLI is older than the version SipAI's driver was measured on; placeholders are the agent label and the oldest version that works")
    }

    /// What a turn says when the mode its chip names is not one the session
    /// offers — Auto, on an account that has no Auto.
    static func modeNotOfferedMessage(agentName: String) -> String {
        String(localized: "\(agentName) doesn’t offer this mode for your account. Pick another mode and send again.",
               comment: "Runner error: the Antigravity CLI does not offer the mode the chip names (such as Auto) for this account; placeholder is the agent label")
    }
}

// MARK: - The mode chip

extension AgentAskingMode {
    /// The Antigravity CLI's modes beside Default, in agy's order (Accept
    /// edits, Auto, Plan), then the row that asks nothing. Auto only where
    /// agy has said it offers this account Auto: agy lists the modes in every
    /// session's answer, and a turn on a mode the account lacks is refused.
    static func agyRows(offersAuto: Bool?) -> [String] {
        [agyAcceptEdits] + (offersAuto == true ? [agyAuto] : []) + [agyPlan, agySkipPermissions]
    }
}

// MARK: - Signed in

/// Whether agy is signed in, read off its ACP server's answer to
/// `session/list` (`AntigravityAccount.probe` asks it).
enum AntigravityAccount {
    /// How long each answer is waited for. The first request of a process
    /// refreshes the sign-in over the network: a few seconds when online.
    static let ceiling: TimeInterval = 20

    /// ACP's own code for "authentication required".
    static let authRequiredCode = -32000

    enum Verdict: Equatable {
        case signedIn
        case signedOut
        /// Another refusal, no answer, a conversation that ended first: it
        /// changes nothing.
        case unknown
    }

    /// The verdict in agy's answer to `session/list`: signed in when it
    /// listed, signed out when it refused for want of a sign-in.
    static func verdict(answer: [String: Any]?, refusal: JSONRPCLinePeer.Failure?) -> Verdict {
        if let refusal {
            if case .remote(let code, _) = refusal, code == authRequiredCode { return .signedOut }
            return .unknown
        }
        return answer?["sessions"] is [Any] ? .signedIn : .unknown
    }

    /// agy's own id for its browser sign-in (`initialize`'s `authMethods`:
    /// "Continue with Google"). Over ACP agy opens its own sign-in page in
    /// the browser itself, served on this Mac, which goes on to Google's and
    /// takes the answer back there, so nothing is pasted. Its key method
    /// keeps a key handed to it this way for that one process only, so SipAI
    /// offers no key route; its Agent Platform method signs in with Google
    /// Cloud's own credentials on the Mac, which SipAI has no way to make.
    static let googleMethodId = "oauth-personal"

    /// What agy said when it refused a sign-in or a sign-out, in its own
    /// words. nil for anything but a refusal that has words.
    static func refusalWords(_ failure: JSONRPCLinePeer.Failure) -> String? {
        guard case .remote(_, let message) = failure else { return nil }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// What a verdict says once whether the Mac has a network path is known.
    /// agy refreshes its sign-in over the network when a process asks its
    /// first question, and one it cannot refresh — offline, its token an
    /// hour old — is refused with the same "authentication required" as no
    /// sign-in at all, though agy's own log says the token "may still be
    /// valid". So a sign-out is believed only while the Mac has a network
    /// path; otherwise it says nothing, and the last answer stands.
    static func believed(_ verdict: Verdict, networkAvailable: Bool) -> Verdict {
        verdict == .signedOut && !networkAvailable ? .unknown : verdict
    }

    /// How many listed conversations are tried for agy's options before the
    /// ask gives up until the next one.
    static let optionReadTries = 3

    /// The conversations agy's options may be read from, in the order its
    /// `session/list` answer gives them: each by an id SipAI joins into a
    /// path, and none another agy has open (`isOpenElsewhere`). The folder
    /// agy filed one under plays no part: the read never names it.
    static func conversationsToRead(in listed: [String: Any], isOpenElsewhere: (String) -> Bool) -> [String] {
        (listed["sessions"] as? [Any] ?? []).compactMap { entry in
            guard let session = entry as? [String: Any],
                  let id = session["sessionId"] as? String, AntigravityStore.isConversationId(id),
                  !isOpenElsewhere(id) else { return nil }
            return id
        }
    }
}

// MARK: - A question agy asks

extension AntigravityAcp {
    /// agy's question tool.
    static let questionTool = "ask_question"

    /// What agy answers a question nobody answered with — the words its print
    /// mode answers one with itself.
    static let skippedAnswer = "User Skipped"

    /// A question the turn may wait on, off one of agy's updates: its
    /// `ask_question` call, by the call's id, with its input, and whether agy
    /// is waiting on it (`pending`). agy sends no request for a question: the
    /// call goes `pending`, the prompt ends, and the next prompt of the same
    /// process is the answer. nil for any other update.
    static func questionUpdate(_ update: [String: Any]) -> (id: String, input: [String: Any]?, pending: Bool)? {
        guard let kind = update["sessionUpdate"] as? String, kind == "tool_call" || kind == "tool_call_update",
              let id = update["toolCallId"] as? String, (update["name"] as? String) == questionTool
        else { return nil }
        return (id, update["rawInput"] as? [String: Any], (update["status"] as? String) == "pending")
    }

    /// The card for one `ask_question` call: agy's questions as the model
    /// wrote them, each option in its words (a recommended one marked so by
    /// the model itself), several picks where agy says `is_multi_select`, and
    /// the user's own words always — agy's own declaration of the tool says
    /// its UI adds an Other. Skip answers in agy's own words; there is no
    /// "Chat about this" (it rides a deny only claude's protocol has). nil
    /// when the card cannot be drawn.
    static func questionForm(input: [String: Any]) -> AgentQuestionForm? {
        guard let raw = input["questions"] as? [Any] else { return nil }
        var questions: [AgentQuestionForm.Question] = []
        for item in raw {
            guard let question = item as? [String: Any], let text = question["question"] as? String,
                  let rawOptions = question["options"] as? [Any], rawOptions.count >= 2
            else { return nil }
            let labels = rawOptions.compactMap { $0 as? String }
            guard labels.count == rawOptions.count else { return nil }
            questions.append(AgentQuestionForm.Question(
                text: text, header: "",
                options: labels.map { AgentQuestionForm.Option(label: $0, description: "", preview: nil) },
                multiSelect: (question["is_multi_select"] as? Bool) ?? false))
        }
        return AgentQuestionForm(questions: questions, offersSkip: true, offersChat: false)
    }

    /// What the card's answer says to agy, as the next prompt of the process
    /// that asked. agy hands that prompt, whole, to EVERY question of the
    /// call as its answer ("A1: …", "A2: …"), so one question gets its answer
    /// alone — what agy records as the answer — and several get each answered
    /// question with its answer, a line each, the one text answering them
    /// all. Skip, Non-stop, or a card answered with nothing, is agy's own
    /// words for a question nobody answered — what its print mode answers
    /// one with, and the turn goes on. Non-stop's needs no card: a question
    /// no card can draw (`form` nil) is declined as Non-stop's too, and a
    /// reply that waited on the form would end a run nobody is watching on a
    /// question nobody saw. nil sends nothing: the card could not be drawn,
    /// or the turn stopped under it, and the closed process cancels the
    /// question.
    static func questionReply(to resolution: CardResolution, form: AgentQuestionForm?) -> String? {
        switch resolution {
        case .answered(let answers):
            guard let form else { return nil }
            let answered = form.questions.compactMap { question -> (text: String, value: String)? in
                guard let value = answers[question.text]?.value(for: question) else { return nil }
                return (question.text, value)
            }
            guard let first = answered.first else { return skippedAnswer }
            if form.questions.count == 1 { return first.value }
            return answered.map { "\($0.text) \($0.value)" }.joined(separator: "\n")
        case .skipped, .declined(.nonStop):
            return skippedAnswer
        case .chose, .declined, .cancelled:
            return nil
        }
    }
}

// MARK: - A typed /word

extension AntigravityAcp {
    /// The folder the commands agy offered a session are kept under, as
    /// SipAI names the session's folder: agy's skills, which are among its
    /// commands, differ from folder to folder.
    static func commandFolder(_ cwd: URL) -> String { cwd.standardizedFileURL.path }

    /// Whether `draft` opens on a `/word` that is none of the commands agy
    /// `offered` the folder — which agy hands the model as words, as it does
    /// a command of its own terminal (`/model`, `/help`) — so the composer
    /// says so before it goes. agy's own commands and skills get no hint:
    /// they are model requests too, with agy's instructions for them, or
    /// answered by agy itself (`answeredItself`). nil: agy has said nothing
    /// for the folder, so nothing is claimed. A pasted path is no command
    /// (`AgentSlashCommands.leadingCommand`); a name is matched with its
    /// case aside, as agy matches a skill's.
    static func typedWordIsNotACommand(_ draft: String, offered: [String]?) -> Bool {
        guard let offered, let command = AgentSlashCommands.leadingCommand(in: draft) else { return false }
        let name = command.dropFirst().lowercased()
        return !offered.contains { $0.lowercased() == name }
    }

    /// Whether agy answered `message` itself, as it does `/usage`: a command
    /// it streamed words for and recorded nothing of. A message that goes to
    /// the model is in agy's transcript before its answer comes, so one still
    /// missing there never went.
    static func answeredItself(_ message: String, streamed: String, recorded: Bool) -> Bool {
        !recorded && !streamed.isEmpty && AgentSlashCommands.leadingCommand(in: message) != nil
    }
}

// MARK: - Skills a message loads

extension AntigravityAcp {
    /// The message that loads `skills`: each as a leading `/name`, a space
    /// apart, then the words. agy reads the run of `/name`s a message opens
    /// on — one or several, a space or a line apart, the name's case
    /// aside — and points the model at each skill's file in the one request
    /// (measured); its record keeps the names, and a note per skill.
    static func promptText(_ text: String, skills: [String]) -> String {
        guard !skills.isEmpty else { return text }
        return skills.map { "/" + $0 }.joined(separator: " ") + " " + text
    }

    /// Which of `skills` the turn can load by name, given the commands agy
    /// offers it (`available_commands_update`): a skill offered once is
    /// sent; one agy does not offer would reach the model as the words
    /// `/name`, and one offered twice shares its name with a command of
    /// agy's own (`/compact`, `/plan`…), which `/name` runs instead. With
    /// no list in hand everything is sent, and agy's own record says what
    /// loaded. A name agy does not offer also ends the run agy reads: what
    /// follows it would be words too.
    static func skillsToSend(_ skills: [String], commands: [String]?)
        -> (send: [String], notOffered: [String], shadowed: [String]) {
        guard let commands else { return (skills, [], []) }
        var count: [String: Int] = [:]
        for name in commands { count[name.lowercased(), default: 0] += 1 }
        var out: (send: [String], notOffered: [String], shadowed: [String]) = ([], [], [])
        for skill in skills {
            switch count[skill.lowercased()] ?? 0 {
            case 0: out.notOffered.append(skill)
            case 1: out.send.append(skill)
            default: out.shadowed.append(skill)
            }
        }
        return out
    }

    /// A message the user opened on skills of their own — a run of
    /// `/name`s, each one of the session's skills (`isSkill`) — read the way
    /// agy reads it: the names, as `isSkill` spells them, and the words
    /// after. Drawn so, live as on reopen (`AntigravityRecord.skillLoads`).
    /// Nil when the message opens on anything else, or on a `/word` that
    /// is not a skill: agy loads nothing past it.
    static func typedSkills(_ text: String, isSkill: (String) -> String?) -> (names: [String], message: String)? {
        var rest = Substring(text).drop { $0.isWhitespace }
        var names: [String] = []
        while rest.hasPrefix("/") {
            let token = rest.dropFirst().prefix { !$0.isWhitespace }
            guard !token.isEmpty, let name = isSkill(String(token)) else { break }
            names.append(name)
            rest = rest.dropFirst(token.count + 1).drop { $0.isWhitespace }
        }
        guard !names.isEmpty else { return nil }
        return (names, String(rest))
    }

    /// The turn's notice for a skill whose name one of agy's own commands
    /// has: the message went without it.
    static func skillShadowedMessage(agentName: String, skill: String) -> String {
        String(localized: "\(agentName) has a command of its own called /\(skill), so the skill “\(skill)” wasn’t loaded and your message was sent without it.",
               comment: "Runner notice: the agent's own command has the skill's name; placeholders: agent, skill, skill")
    }
}

// MARK: - Following a turn

/// One agy turn followed in its own transcript while it runs: the rows the
/// reopened conversation shows, through the same decoder
/// (`AntigravityTranscriptDecoder`), and what agy's background commands
/// still owe the turn. Pure over the lines it is fed and the clock it is
/// told, so the harness drives it with records in agy's shapes.
struct AntigravityTurnFollow {
    private var decoder = AntigravityTranscriptDecoder()
    /// A Chat only turn draws its thoughts on its line, compact view or not.
    var keepsThoughts = false
    /// The turn's own message is on screen already — the runner drew it at
    /// send — and agy records it as the turn's first record.
    private var ownMessageSkipped = false
    /// The skills agy's record of the turn's own message says it loaded
    /// (`AntigravityRecord.skillLoads`), once that record has been read.
    private(set) var ownMessageLoads: [String]?
    /// agy has recorded the turn's own message.
    var messageRecorded: Bool { ownMessageSkipped }
    /// Messages handed to agy while the turn runs, not yet recorded — each
    /// as it was sent, with the key its record is matched on — and those agy
    /// has recorded since the driver last asked. agy records each as an
    /// ordinary USER_INPUT where it took it; the runner draws it there, so the
    /// follow draws no row of its own.
    private var steersExpected: [(key: String, text: String)] = []
    private var steersTaken: [String] = []
    /// The turn's answer is recorded: a step of the model's that calls no
    /// tool, or calls only `ask_question` (agy then waits for the next
    /// message). agy writes it a moment after it has answered the prompt.
    private(set) var answered = false
    /// The model's steps recorded for the turn, the answer's included.
    private(set) var stepsRecorded = 0
    /// The newest record of the turn is agy's compaction: the whole of a
    /// `/compact` turn, which has no answer of the model's.
    private(set) var compacted = false
    /// The line the turn shows while agy retries a refused model request
    /// (`AntigravityAcp.retryNotice`): put up by each failed attempt's
    /// record, taken down by the next record of any other kind — the step
    /// that lands, a tool's result, the next message.
    private(set) var retryNotice: String?
    /// The background commands the turn started that have not reported
    /// back, by agy's task id.
    private var running: [BackgroundTaskEntry] = []
    /// The newest thing agy wrote is an answer: nothing of the model's is
    /// under way — no step, no report, no message still to be answered.
    private var resting = false
    /// The model's own calls to stop a background command (`manage_task`,
    /// `kill`), by the call's id, until agy's result says whether it did.
    private var stops: [String: String] = [:]
    /// When the newest background task reported back, and whether agy's own
    /// turn on that report — never sent over ACP — has answered since.
    private(set) var lastReportAt: Date?
    private(set) var reportAnswered = false

    init() {}

    /// The turn goes on after a question the user answered: its next answer
    /// is still to come.
    mutating func expectAnotherAnswer() {
        answered = false
    }

    /// A message handed to agy while the turn runs (`text`, as it was sent).
    mutating func expectSteer(_ text: String) {
        // Matched on the words the reader draws: the record holds them with
        // anything SipAI wraps around a message taken off.
        steersExpected.append((ClaudeSteerTracker.key(AgentSessionScanner.cleanUserText(text)), text))
    }

    /// The messages agy has recorded since the last call, in the order it
    /// took them, each as it was sent.
    mutating func takeSteers() -> [String] {
        defer { steersTaken.removeAll() }
        return steersTaken
    }

    var tasksPending: Bool { !running.isEmpty }
    /// The commands the turn does nothing but wait for — the transcript's
    /// line naming them. agy can keep the prompt open for as long as they
    /// run, so before it is answered (`promptAnswered`) the record says
    /// whether the model still works; after, only they are left.
    func awaitedTasks(promptAnswered: Bool) -> [BackgroundTaskEntry] {
        promptAnswered || resting ? running : []
    }
    /// agy's own turn on a report is still to answer.
    var reportOpen: Bool { lastReportAt != nil && !reportAnswered }

    /// - Parameter now: when the line was read — the clock the waits below
    ///   run on.
    mutating func feed(line: String, now: Date = Date()) -> [StreamEvent] {
        guard let record = AntigravityRecord(line: line) else { return [] }
        retryNotice = record.type == "ERROR_MESSAGE" ? AntigravityAcp.retryNotice(error: record.error) : nil
        switch record.type {
        case "CHECKPOINT":
            compacted = true
        case "USER_INPUT":
            resting = false
        case "PLANNER_RESPONSE":
            compacted = false
            stepsRecorded += 1
            resting = record.toolCalls.isEmpty
            if record.toolCalls.allSatisfy({ $0.name == "ask_question" }) {
                if lastReportAt != nil { reportAnswered = true } else { answered = true }
            }
        case "GENERIC" where record.status == "RUNNING":
            let result = AntigravityRecord.resultText(record.content)
            if let task = AntigravityRecord.backgroundTask(inResult: result),
               !running.contains(where: { $0.id == task.id }) {
                running.append(BackgroundTaskEntry(id: task.id, kind: "command", description: task.description ?? ""))
            }
        case "SYSTEM_MESSAGE":
            if let message = AntigravityRecord.systemMessage(record.content), message.sender != "system" {
                running.removeAll { $0.id == message.sender }
                resting = false
                lastReportAt = now
                reportAnswered = false
            }
        default:
            break
        }
        // A thought is kept while compact view, or a Chat only turn's line,
        // can draw it.
        decoder.includeThinking = keepsThoughts || CompactTranscript.isOn
        var events: [StreamEvent] = []
        for item in decoder.items(forLine: line) {
            noteStop(item)
            if case .userText(let words) = item.kind, !item.isSystemNotice {
                if !ownMessageSkipped {
                    ownMessageSkipped = true
                    ownMessageLoads = item.loadedSkills
                    continue
                }
                let key = ClaudeSteerTracker.key(words)
                if let index = steersExpected.firstIndex(where: { $0.key == key }) {
                    steersTaken.append(steersExpected.remove(at: index).text)
                    continue
                }
            }
            if let event = AgentSessionTailer.liveEvent(for: item) { events.append(event) }
        }
        return events
    }

    /// A background command the model stops itself never reports back: agy
    /// records the model's call (`manage_task`, `Action` `kill`, the task's
    /// id) and its result — an error when nothing was stopped — and no
    /// message from the task follows. Waited on for that message, the turn
    /// would never end.
    private mutating func noteStop(_ item: AgentSessionHistoryItem) {
        switch item.kind {
        case .toolUse(let id, let name, let input) where name == "manage_task":
            if (input["Action"] as? String) == "kill", let task = input["TaskId"] as? String {
                stops[id] = task
            }
        case .toolResult(let id, _, let isError):
            guard let task = stops.removeValue(forKey: id), !isError else { return }
            running.removeAll { $0.id == task }
        default:
            break
        }
    }

    /// Whether the child must be kept up once the prompt has been answered:
    /// a background command still running — none of agy's ways out stops
    /// it, and the turn agy runs on its report reaches nobody once agy is
    /// gone — and that turn of agy's own, until it answers. Right after the
    /// report it is given `reportSettle` to start; past that only agy's index
    /// can say whether it still runs, and the answer is nil: ask it
    /// (`AntigravitySummaries.conversationRunning`) — a turn that failed
    /// records no answer.
    func keepsChildUp(at now: Date, reportSettle: TimeInterval) -> Bool? {
        if tasksPending { return true }
        guard let report = lastReportAt, !reportAnswered else { return false }
        if now.timeIntervalSince(report) < reportSettle { return true }
        return nil
    }
}
