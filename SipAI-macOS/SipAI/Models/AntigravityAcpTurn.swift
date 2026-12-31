// AntigravityAcpTurn.swift
// One Antigravity CLI turn, every mode alike, through agy's own front end
// (`agy acp`), spoken through the ACP client every ACP agent shares
// (Acp.swift); agy's own rules are AntigravityAcp.swift. The runner owns the
// child and the end of the turn (`AgentRPCTurn`); this owns the
// conversation:
//
//   initialize → session/new (a new conversation) or session/resume →
//   session/set_mode where the turn states one → session/set_config_option
//   for the model, then its thinking level, where the chips name them →
//   session/prompt.
//
// agy keeps none of the three for its next process — a new `agy acp`
// resumes a conversation in its own default mode, model and level — so a
// turn states what its chips say every time, and a chip on Default states
// nothing.
//
// While the prompt runs, agy's permission requests become cards and agy's
// own transcript becomes the turn's rows (`AntigravityTurnFollow`), read
// through the decoder a reopened conversation is read with. A question agy
// asks (`ask_question`) ends the prompt with the call still pending, and
// agy takes the next prompt OF THE SAME PROCESS as its answer — a new
// process cancels the question — so the card is shown with agy kept open,
// and the answer goes as that next prompt. A message the user sends while
// the turn runs goes the same way (Steer): a second prompt of the same
// process, which agy takes into the running turn — answering the first
// prompt at once, and the turn's end with the last prompt's answer — and
// records as an ordinary message where it took it. The skills the turn
// loads open the message as `/name`s — only those agy offers the turn by
// name — and agy's record says which it loaded. A Chat only turn states no
// mode and loads no skill; its `agy acp` gets the variable SipAI's plugin
// reads (`AntigravityChatOnly`), its images go as the prompt's image
// blocks, and its thoughts are drawn on its line. A background
// command the turn started keeps the child up until it has reported back
// and agy has answered the report — agy runs that turn on its own and sends
// none of it over ACP — and Stop ends it with the turn
// (`endsBackgroundGroupsOnStop`).

import Foundation

@MainActor
final class AntigravityAcpTurn: AgentRPCTurn {
    let arguments: [String]
    let environment: [String: String]
    /// agy writes each line through a pipe as it writes it.
    let stdoutIsTerminal = false
    /// agy starts a background command in a process group of its own, and
    /// none of its ways out — its input closed, a signal to its group —
    /// stops one.
    let endsBackgroundGroupsOnStop = true

    private let text: String
    /// A Chat only turn: every tool but web search is refused by SipAI's
    /// plugin, and one that gets past it stops the turn (`stopOverTool`).
    private let chatOnly: Bool
    /// The conversation, for telling agy to stop from inside it.
    private weak var conversation: JSONRPCLinePeer?
    /// A Chat only message's images, as its prompt's image blocks.
    private let images: [(mimeType: String, base64: String)]
    /// The chosen skills the message loads (`options.skillTriggers`), and
    /// those it went with once agy's commands were read.
    private let skills: [String]
    private var sentSkills: [String] = []
    /// The commands agy offers the session (`available_commands_update`).
    private var offeredCommands: [String]?
    private let modeId: String?
    private let model: String?
    private let thinkingLevel: String?
    private let agentName: String
    private let clientVersion: String

    private var sessionId: String?
    /// The conversation's transcript, read from where this turn began.
    private var reader: KimiSessionScanner.RecordReader?
    private var follow = AntigravityTurnFollow()
    /// agy has answered the prompt: whatever still keeps the turn open is a
    /// background command, or agy's own turn on one's report.
    private var promptAnswered = false
    /// What agy streamed as the prompt's message — the only place agy puts
    /// the words of a turn that failed, or of an answer it gave itself: its
    /// transcript holds neither.
    private var streamed = ""
    private var failureShown = false
    /// The question agy is waiting on, by its call's id, with its input.
    private var pendingQuestion: (id: String, input: [String: Any]?)?
    /// Whether the turn takes a message the user sends now, and the prompts
    /// such messages went as, each answered with its stop reason.
    private var steerable = false
    private var steerPrompts: [Task<String?, Never>] = []

    private static let pollInterval: UInt64 = 200_000_000
    /// How long the turn's answer is waited for in the transcript once the
    /// prompt has been answered: agy writes it a moment after.
    private static let answerSettle: TimeInterval = 3
    /// The same for a command agy answered itself (`answeredItself`): the
    /// record of one that went to the model, if it is only late.
    private static let selfAnswerSettle: TimeInterval = 0.4
    /// How long agy's turn on a background command's report is given to show
    /// in agy's index before the index is believed.
    private static let reportSettle: TimeInterval = 3
    /// How often agy's index is read while its own turn on a report runs.
    private static let indexInterval: TimeInterval = 1
    /// How long agy's list of commands is waited for before a message that
    /// loads a skill: it arrives a moment after the session opens.
    private static let commandsWait: TimeInterval = 2

    init(text: String, options: AgentLaunchOptions, images: [AgentImage] = [], agentName: String,
         clientVersion: String) {
        self.text = text
        self.chatOnly = options.chatOnly
        self.images = images.map { ($0.mediaType, $0.base64) }
        // A subfolder's skill is not agy's to load from here
        // (`SkillSubfolderReach`): the chip offers none.
        self.skills = options.chatOnly ? [] : options.skillTriggers.filter { $0.subfolder == nil }.map(\.name)
        // Chat only has no mode: agy opens the conversation in its own,
        // and SipAI's plugin refuses every tool but web search.
        self.arguments = AntigravityAcp.arguments(for: options.chatOnly ? nil : options.permissionMode)
        self.modeId = options.chatOnly ? nil : AntigravityAcp.modeId(for: options.permissionMode)
        self.environment = AntigravityChatOnly.environment(chatOnly: options.chatOnly)
        follow.keepsThoughts = options.chatOnly
        self.model = options.model.flatMap { $0.isEmpty ? nil : $0 }
        self.thinkingLevel = options.effort.flatMap { $0.isEmpty ? nil : $0 }
        self.agentName = agentName
        self.clientVersion = clientVersion
    }

    // MARK: - The turn

    func run(peer: JSONRPCLinePeer, host: AgentRPCHost) async {
        conversation = peer
        let acp = AcpClient(peer: peer)
        acp.onUpdate { [weak self, weak host] _, update in
            guard let self, let host else { return }
            self.noteUpdate(update, host: host)
        }
        acp.onPermissionRequest { [weak self, weak host] inbound in
            guard let self, let host else {
                inbound.reply(AcpProtocol.permissionReply(to: .cancelled, options: []))
                return
            }
            self.askPermission(inbound, host: host)
        }

        var prompted = false
        var stopReason: String?
        do {
            guard let sid = try await openSession(acp, host: host) else { return }
            let message = await skillPrompt(host: host)
            // Where the transcript is, and how long it is before this turn —
            // read BEFORE the last look at Stop, so nothing waits between
            // that look and the message going out.
            await locateTranscript(sessionId: sid)
            // Stopped while the conversation was opened: nothing was asked,
            // and a conversation made for this turn and never prompted is
            // one agy lists nowhere.
            guard host.turnIsLive else { return }
            // Named only now, when the message is about to go.
            if host.sessionId?.isEmpty ?? true { host.adoptSession(id: sid) }
            prompted = true
            let poller = Task { @MainActor [weak self, weak host] in
                while !Task.isCancelled {
                    guard let self, let host else { return }
                    await self.readTranscript(host: host)
                    try? await Task.sleep(nanoseconds: Self.pollInterval)
                }
            }
            defer { poller.cancel() }
            setSteerable(true, host: host)
            stopReason = try await acp.prompt(message, images: images, sessionId: sid)?["stopReason"] as? String
            stopReason = await steeredTurnEnd(after: stopReason)
            // agy asked something and waits for this process's next prompt:
            // the card, and the user's answer as that prompt.
            while stopReason == "end_turn", let question = pendingQuestion, host.turnIsLive, !peer.isClosed {
                pendingQuestion = nil
                setSteerable(false, host: host)
                await awaitAnswer(host: host, peer: peer)
                guard let reply = await ask(question, host: host), host.turnIsLive, !peer.isClosed else { break }
                follow.expectAnotherAnswer()
                setSteerable(true, host: host)
                stopReason = try await acp.prompt(reply, sessionId: sid)?["stopReason"] as? String
                stopReason = await steeredTurnEnd(after: stopReason)
            }
            setSteerable(false, host: host)
        } catch let failure as JSONRPCLinePeer.Failure {
            // agy refused a step, in its own words: the turn ends on them. A
            // closed conversation is the child ending, which the runner says.
            if case .remote(_, let message) = failure {
                let words = message.trimmingCharacters(in: .whitespacesAndNewlines)
                let said = words.isEmpty ? AgentAskingMode.wordlessFailureMessage(agentName: agentName) : words
                endOnFailure(said, host: host)
            }
        } catch {}

        // Stopped: agy answers the prompt `cancelled` and keeps nothing of
        // the turn but the user's message; the runner's row says the rest.
        guard prompted, host.turnIsLive, !peer.isClosed, stopReason != "cancelled" else { return }
        await awaitAnswer(host: host, peer: peer)
        sayUnrecorded(host: host)
        promptAnswered = true
        await holdForBackgroundWork(host: host, peer: peer)
    }

    /// A message the user sent while the turn runs, as a second prompt of the
    /// same process: nil once it went, "" when the turn takes none now.
    func steer(text: String, peer: JSONRPCLinePeer) async -> String? {
        guard steerable, let sid = sessionId, !peer.isClosed else { return "" }
        follow.expectSteer(text)
        let acp = AcpClient(peer: peer)
        steerPrompts.append(Task { @MainActor in
            (try? await acp.prompt(text, sessionId: sid))?["stopReason"] as? String
        })
        return nil
    }

    /// The turn's stop reason once every message sent into it is answered:
    /// agy answers a prompt at once when another arrives, and ends the turn
    /// with the last one's answer. A message sent while the last is awaited
    /// is awaited too.
    private func steeredTurnEnd(after stopReason: String?) async -> String? {
        var last = stopReason
        while !steerPrompts.isEmpty {
            let prompt = steerPrompts.removeFirst()
            if let answered = await prompt.value { last = answered }
        }
        return last
    }

    private func setSteerable(_ on: Bool, host: AgentRPCHost) {
        guard steerable != on else { return }
        steerable = on
        host.setSteerable(on)
    }

    func interrupt(peer: JSONRPCLinePeer) -> TimeInterval {
        // agy answers the prompt `cancelled` within milliseconds. With no
        // conversation yet there is nothing to tell: closing agy's input
        // ends it as quickly.
        if let sid = sessionId { AcpClient(peer: peer).cancel(sessionId: sid) }
        return 2
    }

    // MARK: - Opening the conversation

    /// The conversation, opened for this turn and told what the turn's chips
    /// say: its id, or nil when the turn has ended here, with its row.
    private func openSession(_ acp: AcpClient, host: AgentRPCHost) async throws -> String? {
        guard try await acp.initialize(clientVersion: clientVersion, forms: false) != nil else {
            endOnFailure(AgentAskingMode.unreadableAnswerMessage(agentName: agentName), host: host)
            return nil
        }
        // The folder as a process inside it reports it — what agy records for
        // a conversation its own terminal opens there.
        let cwd = CodexConfigRead.physicalPath(host.cwd.path)
        let answer: [String: Any]?
        if let existing = host.sessionId, !existing.isEmpty {
            answer = try await acp.resumeSession(existing, cwd: cwd)
            sessionId = existing
        } else {
            let opened = try await acp.newSession(cwd: cwd)
            answer = opened?.answer
            sessionId = opened?.id
        }
        // An answer this driver cannot read — none, or a session opened
        // without its id — cannot be told its mode or prompted.
        guard let answer, let sid = sessionId else {
            endOnFailure(AgentAskingMode.unreadableAnswerMessage(agentName: agentName), host: host)
            return nil
        }
        // What agy offers this account — its models, their levels, its modes
        // — is in this answer, and in no file: the chips offer what it says.
        AntigravityCatalog.shared.learn(answer: answer, opening: true)
        if let modeId {
            // Auto is not every account's: the session's answer lists the
            // modes agy offers this one.
            if let offered = AcpProtocol.modeIds(in: answer), !offered.contains(modeId) {
                endOnFailure(AntigravityAcp.modeNotOfferedMessage(agentName: agentName), host: host)
                return nil
            }
            try await acp.setMode(modeId, sessionId: sid)
        }
        // A value agy does not offer is refused in agy's own words, which
        // end the turn (the catch in `run`).
        if let model {
            let set = try await acp.setConfigOption(AntigravityAcp.modelOption, value: model, sessionId: sid)
            // Every option as it now stands: the levels this model takes.
            if let set { AntigravityCatalog.shared.learn(answer: set, opening: false) }
        }
        if let thinkingLevel {
            try await acp.setConfigOption(AntigravityAcp.thinkingLevelOption, value: thinkingLevel, sessionId: sid)
        }
        return sid
    }

    // MARK: - Skills

    /// The message to send: the words, opened on the turn's skills that agy
    /// offers it by name (`AntigravityAcp.skillsToSend`). agy's list of
    /// commands arrives a moment after the session opens, and is waited
    /// for — bounded — only when there is a skill to send. A skill agy does
    /// not offer would reach the model as the words `/name`, and one that
    /// shares its name with a command of agy's own would run that command:
    /// neither is sent, the row stops naming it, and a notice says why.
    private func skillPrompt(host: AgentRPCHost) async -> String {
        guard !skills.isEmpty else { return text }
        let deadline = Date().addingTimeInterval(Self.commandsWait)
        while offeredCommands == nil, Date() < deadline, host.turnIsLive {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let plan = AntigravityAcp.skillsToSend(skills, commands: offeredCommands)
        let dropped = plan.notOffered + plan.shadowed
        if !dropped.isEmpty {
            host.retractSkillLoads(dropped)
            let name = agentName
            let missing = plan.notOffered.map { SkillLoadWords.notFound(agentName: name, skill: $0) }
            let shadowed = plan.shadowed.map { AntigravityAcp.skillShadowedMessage(agentName: name, skill: $0) }
            host.emit((missing + shadowed).map { StreamEvent(kind: .error(message: $0)) })
        }
        sentSkills = plan.send
        return AntigravityAcp.promptText(text, skills: plan.send)
    }

    /// What agy's record of the message says it loaded: a skill sent that
    /// no note of agy's names went to the model as the words `/name` — with
    /// no list of commands in hand in time, or one agy dropped meanwhile.
    /// The row stops naming it, and a notice says so. Asked as that record
    /// is read (`readTranscript`), while the message's row is still the
    /// newest: a message steered into the turn is drawn after it as a
    /// message of its own, and the skill would be taken off that row.
    private func checkSkillLoads(host: AgentRPCHost) {
        guard !sentSkills.isEmpty, let loaded = follow.ownMessageLoads else { return }
        let have = Set(loaded.map { $0.lowercased() })
        let missed = sentSkills.filter { !have.contains($0.lowercased()) }
        sentSkills = []
        guard !missed.isEmpty else { return }
        host.retractSkillLoads(missed)
        host.emit(missed.map { skill in
            StreamEvent(kind: .error(message: SkillLoadWords.notFound(agentName: agentName, skill: skill)))
        })
    }

    // MARK: - What agy says while it works

    /// One update of the prompt's: the text of its message, kept for the
    /// words the transcript never holds, or agy's own context figures.
    private func noteUpdate(_ update: [String: Any], host: AgentRPCHost) {
        if chatOnly, let tool = AntigravityChatOnly.toolThatRan(update: update) { stopOverTool(tool, host: host) }
        if let commands = AcpProtocol.availableCommands(update: update) {
            offeredCommands = commands
            AntigravityCatalog.shared.learnCommands(commands, folder: AntigravityAcp.commandFolder(host.cwd))
        }
        if let question = AntigravityAcp.questionUpdate(update) {
            if question.pending {
                pendingQuestion = (question.id, question.input)
            } else if pendingQuestion?.id == question.id {
                pendingQuestion = nil
            }
        }
        if let chunk = AcpProtocol.messageChunk(update: update) {
            streamed += chunk
        } else if let usage = AcpProtocol.usage(update: update) {
            host.noteContextUsage(tokens: usage.used, window: usage.size)
            if let size = usage.size { AntigravityCatalog.shared.learnWindow(size, model: model) }
        }
    }

    private func askPermission(_ inbound: JSONRPCLinePeer.Inbound, host: AgentRPCHost) {
        let params = inbound.params as? [String: Any] ?? [:]
        let options = AcpProtocol.permissionOptions(in: params)
        // Chat only: the plugin's hook refuses every tool but web search
        // before agy asks about it. A request for another got past the
        // hook: it is refused unseen, and the turn stops.
        if chatOnly, let tool = AntigravityChatOnly.toolAskedFor(permission: params) {
            inbound.reply(AcpProtocol.permissionReply(to: .cancelled, options: options))
            stopOverTool(tool, host: host)
            return
        }
        let cwd = CodexConfigRead.physicalPath(host.cwd.path)
        guard let card = AntigravityAcp.permissionCard(params: params, cwd: cwd) else {
            inbound.reply(AcpProtocol.permissionReply(to: .cancelled, options: options))
            return
        }
        host.present(AgentCardRequest(
            toolName: card.toolName, toolInput: card.toolInput,
            presentation: .permission(card.content),
            respond: { resolution in
                inbound.reply(AcpProtocol.permissionReply(to: resolution, options: options))
            }))
    }

    /// A question agy waits on, put to the user on a card: the answer to send
    /// agy as this process's next prompt (Non-stop's too, which answers at
    /// once, whether or not a card could be drawn), or nil when there is
    /// none to send — a card that could not be drawn, or the turn stopped
    /// under it. The turn waits on the card, its clock paused, as on every
    /// agent's question.
    private func ask(_ question: (id: String, input: [String: Any]?), host: AgentRPCHost) async -> String? {
        let form = question.input.flatMap(AntigravityAcp.questionForm(input:))
        return await withCheckedContinuation { continuation in
            host.present(AgentCardRequest(
                toolName: AntigravityAcp.questionTool, toolInput: question.input ?? [:],
                presentation: .question, question: form,
                respond: { resolution in
                    continuation.resume(returning: AntigravityAcp.questionReply(to: resolution, form: form))
                }))
        }
    }

    /// A Chat only turn in which agy went on with a tool the plugin's hook
    /// should have refused — it ran, or agy asked permission for it: the
    /// turn says so and agy is told to stop. Whatever took the hook's place
    /// (a plugin of the workspace's under its name, an agy that reads hooks
    /// another way), the next tool would get through too.
    private func stopOverTool(_ tool: String, host: AgentRPCHost) {
        // Said once (`endOnFailure`); agy is told to stop each time.
        endOnFailure(AntigravityChatOnly.breachMessage(agentName: agentName, tool: tool), host: host)
        if let sid = sessionId, let peer = conversation, !peer.isClosed { AcpClient(peer: peer).cancel(sessionId: sid) }
    }

    /// The turn ends on a failure: its row, once, and the runner told, so
    /// the turn ends as failed — agy answers a failed prompt as an ordinary
    /// end, and a scheduled run would be recorded "done" under the row.
    private func endOnFailure(_ message: String, host: AgentRPCHost) {
        guard !failureShown else { return }
        failureShown = true
        host.emit([StreamEvent(kind: .error(message: message))])
        host.noteTurnFailed(message)
    }

    // MARK: - The transcript

    private func locateTranscript(sessionId: String) async {
        guard let url = AntigravityStore.transcriptFile(forId: sessionId) else { return }
        let size = await Task.detached(priority: .utility) { () -> UInt64 in
            ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?
                .uint64Value ?? 0
        }.value
        // From here on everything in the transcript is this turn's.
        reader = KimiSessionScanner.RecordReader(offset: size) { from in
            await Task.detached(priority: .userInitiated) {
                KimiSessionScanner.RecordTail.read(url, from: from)
            }.value
        }
    }

    /// Read what agy has added to the transcript since the last read, and
    /// put it on screen.
    private func readTranscript(host: AgentRPCHost) async {
        guard let reader else { return }
        let lines = await reader.newLines()
        guard !lines.isEmpty else { return }
        var events: [StreamEvent] = []
        for line in lines {
            events += follow.feed(line: line)
            if !sentSkills.isEmpty, follow.ownMessageLoads != nil {
                if !events.isEmpty { host.emit(events) }
                events = []
                checkSkillLoads(host: host)
            }
            // A message the user sent into the turn, where agy took it: the
            // runner draws it there, as a message of its own — what agy
            // records it as, and what the reader draws on reopen.
            let taken = follow.takeSteers()
            if !taken.isEmpty {
                if !events.isEmpty { host.emit(events) }
                events = []
                for text in taken { host.steerTaken(text: text, opensTurn: true) }
            }
        }
        // While agy retries a refused request it streams nothing: the line
        // is what says the turn is waiting, and why.
        host.setNotice(follow.retryNotice)
        host.setAwaitedBackgroundTasks(follow.awaitedTasks(promptAnswered: promptAnswered))
        if !events.isEmpty { host.emit(events) }
    }

    /// The turn's answer, once agy has written it: a moment after the prompt
    /// was answered. A turn whose model request failed records none — its
    /// words were streamed instead, and there is nothing to wait for — nor
    /// does a command agy answered itself; a `/compact` turn's record is the
    /// compaction itself.
    private func awaitAnswer(host: AgentRPCHost, peer: JSONRPCLinePeer) async {
        let promptEnded = Date()
        while true {
            await readTranscript(host: host)
            if follow.answered || follow.compacted || AntigravityAcp.failureWords(streamed: streamed) != nil
                || !host.turnIsLive || peer.isClosed { return }
            let itself = AntigravityAcp.answeredItself(text, streamed: streamed, recorded: follow.messageRecorded)
            if Date().timeIntervalSince(promptEnded) >= (itself ? Self.selfAnswerSettle : Self.answerSettle) { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// What the transcript does not hold of the turn. agy recorded no answer
    /// for a turn whose model request failed: its words were streamed, or
    /// the sentence that says it gave none. A turn agy answered itself,
    /// with nothing recorded at all, is a notice in its words.
    private func sayUnrecorded(host: AgentRPCHost) {
        guard !follow.answered, !follow.compacted, !failureShown else { return }
        if let words = AntigravityAcp.failureWords(streamed: streamed) {
            endOnFailure(words, host: host)
            return
        }
        guard follow.stepsRecorded == 0 else { return }
        let said = streamed.trimmingCharacters(in: .whitespacesAndNewlines)
        if said.isEmpty {
            endOnFailure(AgentAskingMode.wordlessFailureMessage(agentName: agentName), host: host)
        } else {
            host.emit([StreamEvent(kind: .userMessage(text: said), isSystemNotice: true)])
        }
    }

    // MARK: - Background commands

    /// The child kept up for what the turn's background commands still owe
    /// it (`AntigravityTurnFollow.keepsChildUp`) — the turn still running,
    /// Stop still there, the transcript's line naming the commands. Closing
    /// agy's input would end agy and leave a command running with nobody to
    /// hear its report. No clock: a command is agy's to finish, or the
    /// user's to stop.
    private func holdForBackgroundWork(host: AgentRPCHost, peer: JSONRPCLinePeer) async {
        var indexReadAt = Date.distantPast
        var indexRunning = false
        while host.turnIsLive, !peer.isClosed {
            host.setAwaitedBackgroundTasks(follow.awaitedTasks(promptAnswered: true))
            let now = Date()
            var keep = follow.keepsChildUp(at: now, reportSettle: Self.reportSettle)
            if keep == nil, let sid = sessionId {
                if now.timeIntervalSince(indexReadAt) >= Self.indexInterval {
                    indexRunning = await Self.conversationRunning(sid) ?? false
                    indexReadAt = Date()
                }
                keep = indexRunning
            }
            guard keep == true else { break }
            try? await Task.sleep(nanoseconds: Self.pollInterval)
            await readTranscript(host: host)
        }
        host.setAwaitedBackgroundTasks([])
    }

    /// agy's index, read off the main actor: it is a copy of a database.
    private static func conversationRunning(_ id: String) async -> Bool? {
        await Task.detached(priority: .utility) {
            AntigravitySummaries.conversationRunning(id: id)
        }.value
    }
}
