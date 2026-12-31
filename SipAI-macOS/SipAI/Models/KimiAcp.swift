// KimiAcp.swift
// The rules a kimi turn in an asking mode runs by. Such a turn goes
// through `kimi acp` — kimi's own Agent Client Protocol server on the
// child's stdin and stdout — because that is the front end through which
// kimi ASKS: a permission (`session/request_permission`), a plan to
// review (the same request, with plan answers), a question
// (`elicitation/create`). `kimi --prompt` approves everything itself and
// can ask nothing.
//
// Foundation only, and free of the runner and the views, so the
// harnesses compile it with the readers it leans on.
//
// The protocol itself — the requests' params, the answers to a permission
// request, what an update carries, the requests — is the layer every ACP
// agent shares (Acp.swift). What this file decides is kimi's, each rule
// read out of kimi's own ACP server (bundled in its binary) and measured
// against it:
//
//  * which ACP mode each asking mode is (`modeId(for:)`);
//  * the card a request becomes, in kimi's words (`permissionCard`,
//    `questionForm`) — and the reply each answer is
//    (`AcpProtocol.permissionReply`, `questionReply`). An answer is never
//    an error reply: kimi reads a failed request as a reason to ask AGAIN
//    another way;
//  * what the session's own record says while the turn runs
//    (`KimiAcpWireFollow`) — the transcript is drawn from it, through the
//    reader a reopened session uses, so a live turn and the same turn
//    reopened read alike;
//  * that an ACP turn's session is handed back to kimi's local runtime
//    when the turn is over — the rule itself is `KimiRuntimeBinding`
//    (KimiSessions.swift), beside the reader, because a branch of the
//    session needs it too. An ACP turn binds the session to ITS runtime,
//    and kimi replays the last binding whenever the session is opened
//    again — under that binding kimi's own terminal, and SipAI's next
//    headless turn, run it without Bash, Write, Edit, Glob, Grep or Agent.
//    Kimi still lists them to the model, and answers `Tool "Bash" not
//    found` only when one is called.

import Foundation

enum KimiAcp {

    // MARK: - The conversation

    /// The child: kimi's ACP server on stdio. Its stdout carries one JSON
    /// value per line and is flushed per line through a pipe (measured
    /// against a terminal: the same arrival times), so it needs no
    /// terminal of its own.
    static let arguments = ["acp"]

    /// Whether kimi is told it may ask in forms (`AcpProtocol
    /// .initializeParams`): yes — a form is what lets kimi ask a whole
    /// question set at once, and without one it asks the first question
    /// alone.
    static let asksInForms = true

    /// The oldest kimi that sends its retries as `notice` updates to a
    /// client that declares notices (`AcpProtocol.initializeParams`) —
    /// measured, as are the next two. Without the declaration it sends them
    /// as reply text, which SipAI does not draw; an older kimi sends none
    /// over ACP, and a newer one keeps none in its record. An older kimi
    /// takes the declaration and ignores it; it is still made only where it
    /// is read.
    static let noticesFloor = "2.9.0"

    /// Whether the installed kimi is told it may send notices. A version
    /// not read yet answers no.
    static func declaresNotices(kimiVersion: String?) -> Bool {
        ChatOnlyAvailability.versionAtLeast(kimiVersion, noticesFloor)
    }

    /// The oldest kimi that stops its background commands when it is
    /// SIGTERMed. An older one exits at once and leaves them running, owned
    /// by nobody, so it is given time to stop them itself (`KimiAcpTurn`).
    static let stopsTasksOnSignalFloor = "2.10.0"

    /// Whether a kimi with a background task pending must be left to wind
    /// down rather than be stopped. A version not read yet answers yes: the
    /// wait costs a Stop a few seconds, and its absence leaves a task
    /// running for good.
    static func windsDownTasks(kimiVersion: String?) -> Bool {
        !ChatOnlyAvailability.versionAtLeast(kimiVersion, stopsTasksOnSignalFloor)
    }

    /// A retry kimi tells of over ACP (`noticesFloor`), in the shape of its
    /// terminal's line — "Retrying (attempt 2) · status · 500 · upstream
    /// exploded": the attempt as the notice numbers it (it does not say how
    /// many kimi will make), and no countdown, which the line would have to
    /// tick. Nil for any other update.
    static func retryNotice(update: [String: Any]) -> String? {
        guard let notice = AcpProtocol.notice(update: update) else { return nil }
        let pattern = #"retrying \(attempt [0-9]+\)"#
        guard let match = notice.title.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
              let attempt = notice.title[match].split(separator: " ").last?.dropLast()
        else { return nil }
        var parts = notice.description.components(separatedBy: " · ")
        if let first = parts.first,
           first == "immediately" || first.range(of: #"^in [0-9]+s$"#, options: .regularExpression) != nil {
            parts.removeFirst()
        }
        return (["Retrying (attempt \(attempt))"] + parts.filter { !$0.isEmpty }).joined(separator: " · ")
    }

    /// The ACP mode a turn runs in — kimi's own table (`acpModeToToggles`):
    /// `default` is Always Ask (`manual`), `yolo` is Ask When Needed, `auto`
    /// is Never Ask, `plan` is plan mode with Always Ask's permissions.
    /// Default (nil) is kimi's own configured default permission mode
    /// (`KimiCatalog.readDefaultPermissionMode`), else Always Ask. nil for
    /// a mode that never runs through ACP.
    ///
    /// Kimi applies its config to a session it CREATES — the permission
    /// mode and `default_plan_mode` both (measured; the mode its ACP server
    /// reports is `default` whatever was applied) — and a session keeps the
    /// mode its last turn set. So a new session on Default is left as kimi
    /// opened it, and only a resumed one is told the config's mode
    /// (`statedMode`). `default_plan_mode` is never stated: it is a mode
    /// kimi starts a session in, and stated on every turn it would never
    /// let a session leave planning.
    ///
    /// `loadingSkill`: the turn loads a skill, which only this front end
    /// can (`AgentTurnDriver.pick`) — so a mode that otherwise runs
    /// headless (Never Ask, and any value a kimi chip reads as it) runs
    /// here in kimi's own Never Ask, `auto`.
    static func modeId(for mode: String?, defaultPermissionMode: String? = nil,
                       loadingSkill: Bool = false) -> String? {
        switch mode {
        case nil: return acpModeId(forPermission: defaultPermissionMode)
        case AgentAskingMode.kimiAskWhenNeeded: return "yolo"
        case AgentAskingMode.kimiPlan: return "plan"
        default: return loadingSkill ? "auto" : nil
        }
    }

    /// The prompt that loads `skill` with the user's message: kimi's own
    /// `/skill:name text`, which its front end reads as ONE leading
    /// command — the skill, with the message as its input, in one model
    /// request (measured). The text alone when nothing loads.
    static func promptText(_ text: String, skill: String?) -> String {
        guard let skill, !skill.isEmpty else { return text }
        return "/skill:" + skill + " " + text
    }

    /// A prompt as kimi's front end reads it for a command — its own
    /// parser, read in its bundle (`parseSlashInput`): it opens with "/",
    /// the name runs to the FIRST SPACE — a space, not any white space —
    /// and the rest, trimmed, is the command's input; a name with a slash
    /// in it is a path and no command. Nil for anything else.
    ///
    /// Spelled as kimi spells it because the two must agree on what a
    /// message IS. Split at any white space, `/skill:alpha` followed by a
    /// line break and the words read here as skill alpha with those words
    /// — and to kimi as one long command name it does not know: the row
    /// named a skill and showed the words as sent, and kimi had answered
    /// "Unknown ACP command" with nothing sent at all.
    static func slashCommand(_ text: String) -> (name: String, args: String)? {
        guard text.hasPrefix("/") else { return nil }
        let trimmed = text.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let name: Substring
        let args: String
        if let space = trimmed.firstIndex(of: " ") {
            name = trimmed[..<space]
            args = trimmed[trimmed.index(after: space)...].trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            name = trimmed[...]
            args = ""
        }
        guard !name.contains("/") else { return nil }
        return (String(name), args)
    }

    /// A message kimi's front end starts a skill from, with words after
    /// the command — how such an activation is DRAWN, live and reopened
    /// alike: the words, with the skill named under them (the reader's
    /// `KimiSessionScanner.skillActivation`). Nil for anything else, and
    /// for a command with nothing after it, which is drawn as typed.
    ///
    /// Kimi takes a skill by `/skill:name` and by its bare name alike
    /// (the name is looked up in its skill list as given, then with the
    /// prefix): `isSkill` answers whether a bare name is one of this
    /// session's skills, so `/alpha words` reads as what it does.
    static func typedSkill(_ text: String,
                           isSkill: (String) -> Bool = { _ in false }) -> (name: String, message: String)? {
        // A name kimi read across a line break or a tab is no skill's: it
        // answers such a command itself, as one it does not know.
        guard let command = slashCommand(text), !command.args.isEmpty,
              !command.name.contains(where: \.isWhitespace) else { return nil }
        if command.name.hasPrefix("skill:") {
            let name = String(command.name.dropFirst("skill:".count))
            return name.isEmpty ? nil : (name, command.args)
        }
        return isSkill(command.name) ? (command.name, command.args) : nil
    }

    /// Whether kimi answered the prompt ITSELF as a command it does not
    /// know — what a `/skill:` for a skill kimi does not list gets, with
    /// no turn run: the message never reached the model.
    static func answeredUnknownCommand(_ streamed: String) -> Bool {
        streamed.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Unknown ACP command:")
    }

    /// The mode a turn states with `session/set_mode`, or nil when it
    /// states none.
    ///
    /// * A NEW session on Default: none. Kimi has just applied its own
    ///   config to it; a mode stated over that cancels the plan mode a
    ///   `default_plan_mode` config opened it in, and puts SipAI's reading
    ///   of the config in place of kimi's.
    /// * Plan, on a session already in plan mode: none. Kimi refuses a
    ///   second `plan` ("Already in plan mode", an Internal error), and a
    ///   session is still in plan mode after Revise, after a review that
    ///   was stopped, and after a Plan turn the model answered in words —
    ///   the turn that follows each of those is the one that carries on.
    /// * Otherwise the turn's own: the mode is the session's, a headless
    ///   turn leaves it on `auto`, and any mode but `plan` takes the
    ///   session out of plan mode.
    static func statedMode(_ modeId: String, isDefault: Bool, isNewSession: Bool,
                           planModeOn: Bool) -> String? {
        if isDefault && isNewSession { return nil }
        if modeId == "plan" && planModeOn { return nil }
        return modeId
    }

    /// Kimi's permission names (`manual`, `yolo`, `auto`) as ACP mode ids.
    static func acpModeId(forPermission permission: String?) -> String {
        switch permission {
        case "yolo": return "yolo"
        case "auto": return "auto"
        default: return "default"
        }
    }

    /// The ACP mode a plan approval continues in, by the mode it names
    /// (`PlanContinue`): Default is kimi's own default, Ask When Needed
    /// `yolo`, Never Ask kimi's `auto` — its own Never Ask, for the rest of
    /// this turn; the turns after it run headless, which never asks either.
    static func acpModeId(continuingIn mode: String, defaultPermissionMode: String?) -> String? {
        switch mode {
        case AgentAskingMode.adoptDefault: return acpModeId(forPermission: defaultPermissionMode)
        case AgentAskingMode.kimiAskWhenNeeded: return "yolo"
        case AgentAskingMode.kimiNeverAsk: return "auto"
        default: return nil
        }
    }

    /// The modes a plan approval can continue in, in the chip's order. The
    /// one Return starts on (`.accept`) is the mode the turn was sent in:
    /// kimi reviews a plan in any mode — its model may enter plan mode on
    /// its own — and approving one drawn up under Ask When Needed must not
    /// move the session to Default at a keystroke. Nor one drawn up in a
    /// turn that runs here only to load a skill, under Never Ask (or any
    /// value a kimi chip reads as it — `modeId(for:…loadingSkill:)`). A
    /// Plan turn has no mode to go back to, and starts on Default.
    static func planContinueModes(turnMode: String? = nil) -> [CardChoice] {
        let current: String
        switch turnMode {
        case AgentAskingMode.kimiAskWhenNeeded: current = AgentAskingMode.kimiAskWhenNeeded
        case nil, AgentAskingMode.kimiPlan: current = AgentAskingMode.adoptDefault
        default: current = AgentAskingMode.kimiNeverAsk
        }
        func role(_ mode: String) -> CardChoiceRole { mode == current ? .accept : .other }
        return [
            CardChoice(id: AgentAskingMode.adoptDefault,
                       label: String(localized: "Default",
                                     comment: "Plan card: the mode an approved plan continues in — the agent's own default setting"),
                       role: role(AgentAskingMode.adoptDefault),
                       adoptsMode: AgentAskingMode.adoptDefault),
            CardChoice(id: AgentAskingMode.kimiAskWhenNeeded,
                       label: AgentAskingMode.title(for: AgentAskingMode.kimiAskWhenNeeded),
                       role: role(AgentAskingMode.kimiAskWhenNeeded),
                       adoptsMode: AgentAskingMode.kimiAskWhenNeeded),
            CardChoice(id: AgentAskingMode.kimiNeverAsk,
                       label: KimiCapabilities.neverAskTitle,
                       role: role(AgentAskingMode.kimiNeverAsk),
                       adoptsMode: AgentAskingMode.kimiNeverAsk),
        ]
    }

    // MARK: - Permission requests
    //
    // A request is answered through the shared `AcpProtocol.permissionReply`.
    // Kimi tells its model a `cancelled` answer as "the approval request was
    // cancelled" (a plan review: "Plan approval dismissed. Plan mode remains
    // active.").

    /// The answers of a PLAN review (`approvalRequestToPermissionOptions`
    /// for a `plan_review` display): one approval per approach the plan
    /// offered, or one Approve, then Revise and Reject and Exit.
    static func isPlanReview(_ options: [AcpProtocol.PermissionOption]) -> Bool {
        options.contains { isPlanOption($0.id) }
    }

    private static func isPlanOption(_ id: String) -> Bool {
        id == "plan_approve" || id == "plan_revise" || id == "plan_reject_and_exit"
            || id.hasPrefix("plan_opt_")
    }

    /// What a card shows, read from a request: the tool's name for the
    /// badge, the call's input for the bridge's bookkeeping, and the card.
    struct Card {
        var toolName: String
        var toolInput: [String: Any]
        var presentation: CardPresentation
    }

    /// The card for a `session/request_permission`, or nil when kimi
    /// offered nothing to answer with.
    ///
    /// - Parameters:
    ///   - arguments: the call's input as kimi streamed it before asking
    ///     (`toolCallArguments`). Kimi asks BEFORE it sends the call's
    ///     parsed input, so the input on screen is read from the streamed
    ///     text; nil when nothing was streamed.
    ///   - cwd: where a relative path and a command without a folder of
    ///     their own resolve.
    ///   - turnMode: the mode the turn was sent in, as the chip spells it
    ///     (nil: Default) — where a plan review's approval starts.
    static func permissionCard(params: [String: Any], arguments: [String: Any]?,
                               cwd: String, turnMode: String? = nil) -> Card? {
        let options = AcpProtocol.permissionOptions(in: params)
        guard !options.isEmpty else { return nil }
        let call = params["toolCall"] as? [String: Any] ?? [:]
        // The request's title IS the tool's name (kimi builds it from the
        // request, never from a description).
        let toolName = (call["title"] as? String) ?? ""
        let content = call["content"] as? [Any] ?? []
        let texts = AcpProtocol.contentTexts(content)

        if isPlanReview(options) {
            // The plan is the text that is not kimi's "Requesting
            // approval to …" line.
            let planText = texts.first { !$0.hasPrefix(actionPrefix) } ?? ""
            let parsed = planContent(from: planText)
            return Card(toolName: toolName, toolInput: arguments ?? [:],
                        presentation: .plan(PlanCardContent(plan: parsed.plan,
                                                            filePath: parsed.filePath,
                                                            choices: planChoices(for: options),
                                                            continueModes: planContinueModes(
                                                                turnMode: turnMode))))
        }

        let preview = permissionPreview(content: content, texts: texts,
                                        arguments: arguments, toolName: toolName, cwd: cwd)
        let shown = PermissionCardContent(prompt: nil, preview: preview, choices: AcpProtocol.choices(for: options))
        return Card(toolName: toolName, toolInput: arguments ?? [:], presentation: .permission(shown))
    }

    /// Kimi's own sentence under every request (`buildPermissionToolCall
    /// Update`): "Requesting approval to Running: ls -la".
    static let actionPrefix = "Requesting approval to "

    /// A plan review's text: "Plan saved to: <path>" and a blank line in
    /// front of the plan when kimi saved it to a file (`composePlanContent`),
    /// the plan alone otherwise.
    static func planContent(from text: String) -> (plan: String, filePath: String?) {
        let marker = "Plan saved to: "
        guard text.hasPrefix(marker) else { return (text, nil) }
        let rest = text.dropFirst(marker.count)
        if let range = rest.range(of: "\n\n") {
            let path = String(rest[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            return (String(rest[range.upperBound...]), path.isEmpty ? nil : path)
        }
        // A path and no plan after it.
        let path = String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
        return ("", path.isEmpty ? nil : path)
    }

    /// What a permission card shows of the call: the edit kimi sent as a
    /// diff, a file write's new contents, a command with its folder and
    /// the reason the model gave, or kimi's own sentence.
    private static func permissionPreview(content: [Any], texts: [String],
                                          arguments: [String: Any]?, toolName: String,
                                          cwd: String) -> CardPreview {
        let reason = (arguments?["description"] as? String)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        // An edit: kimi sends the diff itself.
        let diffs = AcpProtocol.fileChanges(in: content)
        if !diffs.isEmpty { return .fileChanges(diffs, reason: reason) }
        // A write: the new contents, every line added.
        if let path = arguments?["path"] as? String,
           let contents = arguments?["content"] as? String {
            let diff = AcpProtocol.lineDiff(old: "", new: contents)
            let written = CardFileChange(path: resolved(path, in: cwd), kind: "", diff: diff)
            return .fileChanges([written], reason: reason)
        }
        // A command.
        if let command = arguments?["command"] as? String,
           !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let folder = (arguments?["cwd"] as? String).map { resolved($0, in: cwd) } ?? cwd
            return .command(command, cwd: folder, reason: reason)
        }
        // Anything else: kimi's own sentence about it.
        if let sentence = texts.last(where: { !$0.isEmpty }) {
            return .text(sentence)
        }
        return .nothing
    }

    private static func resolved(_ path: String, in cwd: String) -> String {
        if path.hasPrefix("/") || cwd.isEmpty { return path }
        return (cwd as NSString).appendingPathComponent(path)
    }

    /// A plan review's answers, in kimi's words. Every approval leaves plan
    /// mode (kimi writes `plan_mode.exit` and the turn carries on with every
    /// tool), and the card names the mode each one continues in
    /// (`planContinueModes`, `PlanContinue`) — the mode is set the moment
    /// the approval has gone back, so the rest of the turn runs in it.
    /// Reject and Exit ends the planning too: it moves a chip that is on
    /// Plan to Default, or the next send would put the session back into
    /// planning, and leaves a chip on another mode where it is
    /// (`AgentAskingMode.adoption`) — kimi reviews a plan the model drew up
    /// on its own there too. Revise keeps planning: it is the refusal Esc
    /// takes, the session stays in plan mode, and the chip moves to Plan
    /// with it — the user's next message says what to change, and sent
    /// under any other mode it would take the session out of plan mode
    /// (`statedMode`) and the changes would be carried out unreviewed.
    static func planChoices(for options: [AcpProtocol.PermissionOption]) -> [CardChoice] {
        options.map { option in
            switch option.id {
            case "plan_revise":
                return CardChoice(id: option.id, label: option.name, role: .decline,
                                  adoptsMode: AgentAskingMode.kimiPlan)
            case "plan_reject_and_exit":
                return CardChoice(id: option.id, label: option.name, role: .other,
                                  adoptsMode: AgentAskingMode.adoptLeavingPlan)
            default:
                return CardChoice(id: option.id, label: option.name,
                                  role: option.kind == "allow_once" ? .accept : .other)
            }
        }
    }

    // MARK: - Questions

    /// The form for an `elicitation/create` — kimi's AskUserQuestion,
    /// every question at once (`questionRequestToElicitationParams`): the
    /// questions' texts joined by newlines in `message`, one property per
    /// question (`q0`, `q1`, …) titled by its header or, without one, by
    /// the question itself; a single choice is a `string` with `oneOf`, a
    /// multiple one an `array` with `items.anyOf`. A newer kimi sends a
    /// text field beside each for an answer in the user's own words
    /// (`ownWordsKey`), as its own terminal always offers one; an older
    /// one takes none. Nil when the form cannot be drawn faithfully — and
    /// the driver then declines it, which kimi tells the model as "User
    /// dismissed the question without answering."
    ///
    /// Skip is offered (it is kimi's dismissal); "Chat about this" is not:
    /// nothing in kimi's reply reaches the model but answers.
    static func questionForm(params: [String: Any]) -> AgentQuestionForm? {
        guard (params["mode"] as? String ?? "form") == "form",
              let schema = params["requestedSchema"] as? [String: Any],
              let properties = schema["properties"] as? [String: Any],
              let keys = questionKeys(of: properties, required: schema["required"] as? [String] ?? [])
        else { return nil }
        let message = params["message"] as? String ?? ""
        let lines = message.components(separatedBy: "\n")
        var questions: [AgentQuestionForm.Question] = []
        for (index, key) in keys.enumerated() {
            guard let property = properties[key] as? [String: Any] else { return nil }
            let title = (property["title"] as? String) ?? ""
            // The question's own words: its line of the message when the
            // message splits into one line per question, else the whole
            // message for a single question, else its title.
            let asked: String = {
                if lines.count == keys.count { return lines[index] }
                if keys.count == 1, !message.isEmpty { return message }
                return title
            }()
            let body = (property["description"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let text = body.isEmpty ? asked : asked + "\n\n" + body
            let multi = (property["type"] as? String) == "array"
            let rawOptions: [Any] = multi
                ? ((property["items"] as? [String: Any])?["anyOf"] as? [Any] ?? [])
                : (property["oneOf"] as? [Any] ?? [])
            var options: [AgentQuestionForm.Option] = []
            for raw in rawOptions {
                guard let option = raw as? [String: Any],
                      let label = option["const"] as? String
                else { return nil }
                options.append(AgentQuestionForm.Option(
                    label: label,
                    description: (option["description"] as? String) ?? "",
                    preview: nil))
            }
            // A header that only repeats the question is no header.
            let header = title == asked ? "" : title
            let ownWords = properties[ownWordsKey(for: key)] as? [String: Any]
            questions.append(AgentQuestionForm.Question(
                text: text, header: header, options: options, multiSelect: multi,
                id: key, allowsOther: ownWords?["type"] as? String == "string", isSecret: false))
        }
        return AgentQuestionForm(questions: questions, offersSkip: true, offersChat: false)
    }

    /// The field kimi puts beside question `id` for the user's own words.
    private static func ownWordsKey(for id: String) -> String { id + "_other" }

    /// The properties that are questions, in the order kimi asks them: the
    /// order it requires them in, else `qN` in N's order. Nil where there
    /// is none.
    ///
    /// A property named for another one (`q0_other` beside `q0`) is a field
    /// OF that question, never one more question: read as a question it has
    /// no options, the form reads as one no card can draw, and the user
    /// never sees any of it. A field of a question SipAI does not know is
    /// left out, of the card and of the reply — unless kimi requires it:
    /// such a form cannot be answered, and is no form.
    private static func questionKeys(of properties: [String: Any], required: [String]) -> [String]? {
        let questions = properties.keys.filter { key in
            !properties.keys.contains { key.hasPrefix($0 + "_") }
        }
        guard !questions.isEmpty,
              !required.contains(where: { properties[$0] != nil && !questions.contains($0) })
        else { return nil }
        if Set(required) == Set(questions) { return required }
        return questions.sorted { a, b in
            (Int(a.dropFirst()) ?? Int.max, a) < (Int(b.dropFirst()) ?? Int.max, b)
        }
    }

    /// The reply to an elicitation. Answers go back by each question's
    /// property: one label, or the labels picked in the order kimi listed
    /// them (kimi joins those with ", " for the model); the user's own
    /// words under the field kimi sent for them — instead of a single
    /// choice, beside the picks of a multiple one, which is how kimi reads
    /// the two. Words typed and then left for an option are no answer, as
    /// the card counts them. A form answered nowhere is a dismissal, and so
    /// is Skip, Non-stop and every reason a card could not be drawn; Stop
    /// and a quit are `cancel`.
    static func questionReply(to resolution: CardResolution,
                              form: AgentQuestionForm?) -> [String: Any] {
        switch resolution {
        case .answered(let answers):
            guard let form else { return ["action": "decline"] }
            var content: [String: Any] = [:]
            for question in form.questions {
                guard let id = question.id, let answer = answers[question.text] else { continue }
                let picked = question.options.map(\.label).filter { answer.labels.contains($0) }
                let own = answer.otherText.trimmingCharacters(in: .whitespacesAndNewlines)
                let inOwnWords = question.allowsOther && answer.otherPicked && !own.isEmpty
                if inOwnWords { content[ownWordsKey(for: id)] = own }
                if question.multiSelect {
                    if !picked.isEmpty { content[id] = picked }
                } else if !inOwnWords, let label = picked.first {
                    content[id] = label
                }
            }
            if content.isEmpty { return ["action": "decline"] }
            return ["action": "accept", "content": content]
        case .cancelled:
            return ["action": "cancel"]
        default:
            return ["action": "decline"]
        }
    }

    // MARK: - What kimi streams before it asks

    /// A call's input as kimi has streamed it, from a `tool_call` or
    /// `tool_call_update` notification: its `rawInput` once kimi has
    /// parsed it, else the arguments text it streamed (kimi replaces the
    /// text with the whole of it on every update). Kimi asks for
    /// permission BEFORE it sends `rawInput`, so the text is what a card
    /// is drawn from. Nil for anything that is not a call update or whose
    /// text is not yet a whole JSON object.
    static func toolCallArguments(update: [String: Any]) -> (id: String, arguments: [String: Any])? {
        guard let call = AcpProtocol.toolCall(update: update) else { return nil }
        if let raw = call.rawInput { return (call.id, raw) }
        for item in call.content {
            guard let entry = item as? [String: Any],
                  (entry["type"] as? String) == "content",
                  let inner = entry["content"] as? [String: Any],
                  let text = inner["text"] as? String,
                  let data = text.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { continue }
            return (call.id, object)
        }
        return nil
    }

    // MARK: - Plan mode, left on

    /// Whether the newest plan-mode record in `text` that no undo took back
    /// (below) leaves the session IN plan mode: `plan_mode.enter` after the
    /// last `plan_mode.exit` (an approved plan, Reject and Exit) or
    /// `plan_mode.cancel` (any other mode set). nil when the text holds
    /// none of them.
    ///
    /// Plan mode is the session's, and kimi replays it whenever the session
    /// is opened again: a headless turn after an ACP Plan turn runs IN plan
    /// mode and refuses every edit ("Plan mode is active. You may only
    /// write to …", measured) under a chip that says Never Ask.
    ///
    /// An undo takes back, with the turns it takes, the plan-mode records
    /// they hold: kimi replays the session from what the undo kept
    /// (`KimiSessionScanner.UndoFold`), so a session taken out of plan mode
    /// inside an undone turn is in plan mode again — read as the newest
    /// record, its next Plan turn would state `plan` and be refused, and a
    /// Never Ask turn would run in plan mode. `windowIsWhole` is the fold's:
    /// whether `text` is the whole record.
    static func planModeOn(in text: String, windowIsWhole: Bool = true) -> Bool? {
        // A verdict per plan-mode record and an empty slot per message the
        // user sent, in order — an undo cuts the list at a message.
        var entries: [Bool?] = []
        var undo = KimiSessionScanner.UndoFold()
        text.enumerateLines { line, _ in
            guard line.contains("\"plan_mode.") || line.contains("\"context.append_message\"")
                    || line.contains("\"context.undo\"") || line.contains("\"context.apply_compaction\"")
                    || line.contains("\"context.clear\""),
                  let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { return }
            let signal = KimiSessionScanner.UndoFold.signal(of: obj)
            if let cut = undo.apply(signal, at: entries.count, windowIsWhole: windowIsWhole) {
                entries.removeSubrange(cut...)
            }
            switch obj["type"] as? String {
            case "plan_mode.enter": entries.append(true)
            case "plan_mode.exit", "plan_mode.cancel": entries.append(false)
            default: if signal == .anchor { entries.append(nil) }
            }
        }
        return entries.compactMap { $0 }.last
    }

    /// `planModeOn` over the session's record, widening until a plan-mode
    /// record is in view: a session that was never in plan mode has none,
    /// and one entered long ago can sit far from the end.
    static func planModeLeftOn(wire: URL) -> Bool {
        let size = ((try? FileManager.default.attributesOfItem(atPath: wire.path))?[.size]
                    as? NSNumber)?.intValue ?? 0
        for budget in [256 * 1024, 4 * 1024 * 1024, 32 * 1024 * 1024] {
            guard let tail = AgentSessionScanner.boundedTail(of: wire, budget: budget) else { return false }
            if let on = planModeOn(in: tail, windowIsWhole: size <= budget) { return on }
            if size <= budget { break }
        }
        return false
    }
}

// MARK: - Reading the turn off the session's own record

/// What an ACP turn's session record says while the turn runs, one line
/// at a time.
///
/// The transcript is drawn from here rather than from ACP's stream: the
/// record is what a reopened session is read from (`KimiSessionScanner
/// .WireDecoder`), so the rows are the same rows either way — tool names
/// and inputs included, which ACP sends only as a title that may be a
/// description. It also holds what ACP never streams: a turn kimi starts
/// on its own when a background task finishes, a provider's failure (ACP
/// ends such a turn as if it had succeeded), and — where kimi keeps them
/// there — each retry of a failed request (a newer kimi tells of a retry
/// over ACP instead, `noteRetry`). Kimi writes a step's text when the step
/// ends, the same moment a headless turn prints it.
struct KimiAcpWireFollow {
    private var decoder = KimiSessionScanner.WireDecoder()
    /// The turns and the background tasks the record shows
    /// (`KimiSessionScanner.BackgroundTasks`). Kimi starts a turn on a
    /// finished task's notification a moment AFTER it records the task's
    /// end (measured: the two land about ten milliseconds apart), or once
    /// the turn it is in the middle of is over.
    private var tasks = KimiSessionScanner.BackgroundTasks()
    /// `turn.prompt` records read: the turn this driver sent, then any
    /// kimi starts on its own.
    var promptsSeen: Int { tasks.promptsSeen }
    var turnsEnded: Int { tasks.turnsEnded }
    /// The tasks the turn waits on once its answer has landed — the
    /// transcript's line naming them.
    var awaitedTasks: [BackgroundTaskEntry] { tasks.awaited }
    /// The newest failed turn's message, in kimi's words; nil when kimi
    /// gave it none.
    private(set) var failure: String?
    /// How many turns have been read to fail — one driver may see two:
    /// the turn it sent, then one kimi starts on its own.
    private(set) var failureCount = 0
    private var retry = KimiSessionScanner.RetryWatch()
    /// The newest retry, in the words kimi's terminal shows it with.
    var retryNotice: String? { retry.notice }
    /// A retry kimi told of over ACP rather than in the record (a newer kimi
    /// keeps none there): held, and let go, by the record's own rule.
    mutating func noteRetry(_ line: String) { retry.notice = line }
    /// The context footprint of the newest call (`usage.record`, the
    /// input side, as the context chip counts it everywhere).
    private(set) var contextTokens: Int?
    /// Since when a compaction kimi began has been running. An older kimi
    /// answers `/compact` at once and begins the compaction itself — a
    /// request to the model — after, and cancels it the moment its stdin
    /// closes; a newer one answers once the compaction is done.
    private(set) var compactionOpenSince: Date?
    /// How many compactions this follow has seen begin.
    private(set) var compactionsBegun = 0
    /// The user row of the prompt this driver sent is already on screen.
    private var ownPromptRowSkipped = false

    init() {}

    var turnOpen: Bool { tasks.turnOpen }
    var tasksPending: Bool { !tasks.open.isEmpty }

    /// The latest moment a pending task can still be running — kimi's
    /// own deadline for it.
    var taskDeadline: Date? { tasks.open.map(\.deadline).max() }

    /// Since when a finished task's turn has been due and nothing else is
    /// going on: the later of the newest such task's end and the newest
    /// turn's end (kimi holds a notification until the turn it is in has
    /// ended). nil when no finished task is still owed its turn.
    var noticeOwedSince: Date? {
        guard let ended = tasks.noticesOwed.values.max() else { return nil }
        return max(ended, tasks.lastTurnEndedAt ?? ended)
    }

    /// Whether the record shows work at `now` that the child must be kept
    /// up for once the prompt has been answered — kimi stops its
    /// background tasks a few seconds after its stdin closes, and the turn
    /// it runs when one finishes reaches nobody then. Three things do:
    ///
    ///  * a turn that is open. It is kimi's to end, as the prompt's own
    ///    turn was: no clock runs on it, however long after the prompt its
    ///    task finished and however long it then works;
    ///  * a task still running, until kimi's own deadline for it and
    ///    `taskMargin` (kimi ends an overdue task itself, so past that its
    ///    record of the task is not coming);
    ///  * a task that has just ended, for the `noticeSettle` kimi may take
    ///    to open the turn it runs on it — the two records land apart, and
    ///    a read between them finds no task and no turn.
    ///
    /// And a compaction that is under way, for as long as one request to
    /// the model may reasonably take (`compactionCeiling`): closed under
    /// it, kimi records the compaction cancelled — the user asked for
    /// `/compact`, and nothing was compacted.
    func keepsChildUp(at now: Date, taskMargin: TimeInterval, noticeSettle: TimeInterval,
                      compactionCeiling: TimeInterval = 600) -> Bool {
        if turnOpen { return true }
        if let since = compactionOpenSince {
            return now.timeIntervalSince(since) < compactionCeiling
        }
        if let deadline = taskDeadline {
            return now < deadline.addingTimeInterval(taskMargin)
        }
        if let since = noticeOwedSince {
            return now.timeIntervalSince(since) < noticeSettle
        }
        return false
    }

    /// - Parameter now: when the line was read — the clock the waits
    ///   above run on.
    mutating func feed(line: String, now: Date = Date()) -> [StreamEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [] }
        retry.feed(record: obj)
        // The notification itself is drawn by the decoder below, in the
        // same words.
        _ = tasks.feed(record: obj, now: now)
        let type = obj["type"] as? String ?? ""
        switch type {
        case "turn.ended":
            if let reason = KimiSessionScanner.failedTurnReason(obj) {
                failure = reason.isEmpty ? nil : reason
                failureCount += 1
            }
        case "usage.record":
            if (obj["usageScope"] as? String) == "turn",
               let usage = obj["usage"] as? [String: Any] {
                let total = ["inputOther", "inputCacheRead", "inputCacheCreation"]
                    .reduce(0) { $0 + ((usage[$1] as? NSNumber)?.intValue ?? 0) }
                if total > 0 { contextTokens = total }
            }
        case "full_compaction.begin":
            compactionOpenSince = now
            compactionsBegun += 1
        default:
            if type.hasPrefix("full_compaction.") {
                // Complete, cancelled, or however else kimi ends one.
                compactionOpenSince = nil
            }
        }
        var events: [StreamEvent] = []
        // A thought is kept while compact view can draw it — never in a
        // Chat only turn here: that turn never runs through `kimi acp`.
        decoder.includeThinking = CompactTranscript.isOn
        for item in decoder.items(forLine: trimmed) {
            if case .userText = item.kind, !item.isSystemNotice,
               promptsSeen > 0, !ownPromptRowSkipped {
                ownPromptRowSkipped = true
                continue
            }
            // A failed turn's row is the driver's to say (`failure`,
            // `failureCount`): once, and not again after kimi refused the
            // same prompt in words over ACP — drawn here too, it would be
            // said twice.
            if case .error = item.kind { continue }
            if let event = AgentSessionTailer.liveEvent(for: item) { events.append(event) }
        }
        return events
    }
}

// MARK: - Handing a session back

extension KimiRuntimeBinding {
    /// Hand every agent of the session in `dir` back (`restore(wire:)`). Each
    /// agent keeps its binding in a wire of its own, and a subagent is born on
    /// the binding of the agent that started it: one started in an ACP turn
    /// holds nothing else, and a later headless turn that resumes it would run
    /// it without its file and command tools. True when no agent is left bound.
    static func restore(sessionDir dir: URL) -> Bool {
        let agents = dir.appendingPathComponent("agents", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: agents.path)) ?? []
        return names.map { restore(wire: agents.appendingPathComponent("\($0)/wire.jsonl")) }.allSatisfy { $0 }
    }
}
