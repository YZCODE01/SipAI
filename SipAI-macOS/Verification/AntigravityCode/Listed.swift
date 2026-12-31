// Listed.swift — section 9 of the Antigravity CLI's harness, and the
// parts of section 8 that ask the real agy whether it is signed in: what
// the chips offer (agy's own answers, kept between launches), whether agy
// is signed in (its own answer to `session/list`), and the wiring that
// lists the agent. Run via ./run.sh, with main.swift.

import Foundation

// The shapes agy answers in — a session opened on the API-key route, and
// the answer to setting its model — trimmed to what the chips read.
let openedAnswer: [String: Any] = json(#"""
{"sessionId":"s","models":{"availableModels":[{"modelId":"gemini-3.1-pro-low","name":"Gemini 3.1 Pro (Low)"}],
"currentModelId":"gemini-3.1-pro-low"},"modes":{"currentModeId":"default","availableModes":[
{"id":"default","name":"Default","description":"Ask before edits and commands, per your permission settings."},
{"id":"accept-edits","name":"Accept edits","description":"Approve file edits in the workspace without asking."},
{"id":"plan","name":"Plan","description":"Plan carefully before executing a task."}]},
"configOptions":[{"id":"model","name":"Model","category":"model","type":"select","currentValue":"gemini-3.1-pro",
"options":[{"value":"gemini-4-carbon","name":"Gemini 4 Carbon"},{"value":"gemini-3.1-pro","name":"Gemini 3.1 Pro"}]},
{"id":"thought_level","name":"Thinking Level","category":"thought_level","type":"select","currentValue":"low",
"options":[{"value":"low","name":"Low"},{"value":"high","name":"High"}]},
{"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":"default","options":[]}]}
"""#)
let carbonAnswer: [String: Any] = json(#"""
{"configOptions":[{"id":"model","name":"Model","category":"model","type":"select","currentValue":"gemini-4-carbon",
"options":[{"value":"gemini-4-carbon","name":"Gemini 4 Carbon"},{"value":"gemini-3.1-pro","name":"Gemini 3.1 Pro"}]},
{"id":"thought_level","name":"Thinking Level","category":"thought_level","type":"select","currentValue":"low",
"options":[{"value":"low","name":"Low"},{"value":"medium","name":"Medium"},{"value":"high","name":"High"}]}]}
"""#)

func listedRules() {
    section("9. Listed: the chips in agy's own answers, signed in as agy says, and the wiring")

    let parsed = AntigravitySessionOptions(answer: openedAnswer)
    check("a session's answer names agy's models, the one it is on, that model's levels and the modes",
          parsed.models?.map(\.value) == ["gemini-4-carbon", "gemini-3.1-pro"]
            && parsed.models?.map(\.name) == ["Gemini 4 Carbon", "Gemini 3.1 Pro"]
            && parsed.model == "gemini-3.1-pro" && parsed.levels?.map(\.value) == ["low", "high"]
            && parsed.modes?.map(\.id) == ["default", "accept-edits", "plan"], "\(parsed)")
    var state = AntigravityCatalogState()
    check("before agy has answered: no models, no levels, and Auto neither offered nor refused",
          state.models.isEmpty && state.levels(forPick: nil) == nil && state.offersMode("auto") == nil)
    state.learn(parsed, opening: true)
    check("a session's answer: the model it opens in is what Default runs",
          state.defaultModel == "gemini-3.1-pro" && state.levels(forPick: nil)?.map(\.value) == ["low", "high"])
    check("…a model never set has no levels yet — no thinking chip rather than a guess",
          state.levels(forPick: "gemini-4-carbon") == nil)
    check("…and an account whose modes lack Auto is offered none", state.offersMode("auto") == false)
    check("a session's answer names the level a turn naming none runs at, for the model it opens in",
          parsed.level == "low" && state.defaultLevel(forPick: nil) == "low"
            && state.defaultLevel(forPick: "gemini-3.1-pro") == "low", "\(state.defaultLevels)")
    check("…and none for a model agy has not answered for yet", state.defaultLevel(forPick: "gemini-4-carbon") == nil)
    state.learn(AntigravitySessionOptions(answer: carbonAnswer), opening: false)
    check("setting a model teaches its levels and leaves Default's model agy's",
          state.levels(forPick: "gemini-4-carbon")?.map(\.value) == ["low", "medium", "high"]
            && state.defaultModel == "gemini-3.1-pro", "\(state)")
    check("…and the level agy puts it at, which is what a turn picking it and no level runs at",
          state.defaultLevel(forPick: "gemini-4-carbon") == "low" && state.defaultLevel(forPick: nil) == "low",
          "\(state.defaultLevels)")
    var strayLevel = state
    strayLevel.learn(AntigravitySessionOptions(models: nil, model: "gemini-3.1-pro", levels: nil, modes: nil,
                                               level: "max"), opening: true)
    check("a level agy does not offer the model is never named as its default",
          strayLevel.defaultLevel(forPick: nil) == nil, "\(strayLevel.defaultLevels)")
    state.learnWindow(1_048_576, model: nil)
    state.learnWindow(2_000_000, model: "gemini-4-carbon")
    check("windows are kept per model, Default's under agy's default",
          state.windows == ["gemini-3.1-pro": 1_048_576, "gemini-4-carbon": 2_000_000], "\(state.windows)")
    check("a record's model, named with its level, finds its window on agy's own words alone",
          state.window(forModelId: "gemini-3.1-pro-low") == 1_048_576
            && state.window(forModelId: "gemini-4-carbon-medium") == 2_000_000
            && state.window(forModelId: "gemini-3.1-pro") == 1_048_576)
    check("…and a level agy does not offer that model, or a model it does not offer, finds none",
          state.window(forModelId: "gemini-3.1-pro-medium") == nil
            && state.window(forModelId: "gemini-3.1-pro-max") == nil
            && state.window(forModelId: "claude-opus-4-6-thinking") == nil)
    var shrunk = parsed
    shrunk.models = [AntigravityOption(value: "gemini-3.1-pro", name: "Gemini 3.1 Pro")]
    state.learn(shrunk, opening: true)
    check("a model agy no longer offers takes its levels, its default level and its window with it",
          state.levels["gemini-4-carbon"] == nil && state.windows["gemini-4-carbon"] == nil
            && state.defaultLevels["gemini-4-carbon"] == nil && state.models.map(\.value) == ["gemini-3.1-pro"])
    var withAuto = parsed
    withAuto.modes = (parsed.modes ?? []) + [AntigravityModeOption(id: "auto", name: "Auto", description: "")]
    state.learn(withAuto, opening: true)
    check("an account agy says has Auto is offered it", state.offersMode("auto") == true)

    let accept = AgentAskingMode.agyAcceptEdits, auto = AgentAskingMode.agyAuto
    let plan = AgentAskingMode.agyPlan, skip = AgentAskingMode.agySkipPermissions
    check("the mode rows: agy's own modes in its order, Auto only once agy has said the account has it",
          AgentAskingMode.agyRows(offersAuto: nil) == [accept, plan, skip]
            && AgentAskingMode.agyRows(offersAuto: false) == [accept, plan, skip]
            && AgentAskingMode.agyRows(offersAuto: true) == [accept, auto, plan, skip])
    check("each under its own name, never its value",
          [accept, auto, plan, skip].map(AgentAskingMode.title(for:))
            == ["Accept edits", "Auto", "Plan", "Skip permissions"])
    check("a task file keeps agy's mode as written; claude's manual/default pairing is claude's alone",
          AgentAskingMode.taskPickerValue(agentKey: "agy", fileMode: plan, chatOnly: false,
                                          frontEnd: .offered, listedModes: ["manual"]) == plan
            && AgentAskingMode.taskPickerValue(agentKey: "agy", fileMode: "default", chatOnly: false,
                                               frontEnd: .offered, listedModes: ["manual"]) == "default"
            && AgentAskingMode.taskPickerValue(agentKey: "claude_code", fileMode: "default", chatOnly: false,
                                               frontEnd: .offered, listedModes: ["manual"]) == "manual")
    let run = AgentLaunchOptions.scheduledRun(agent: "agy", mode: plan, model: "gemini-4-carbon", effort: "high",
                                              fastMode: true, serviceTier: "priority")
    check("a scheduled agy run carries its mode, model and level, and no speed",
          run.permissionMode == plan && run.model == "gemini-4-carbon" && run.effort == "high"
            && !run.fastMode && run.serviceTier == nil && run.codexServiceTierOverride == nil)
    check("…and takes no flags: a turn states its choices over agy's front end", run.flags(for: "agy").isEmpty)
    check("a ! line on agy is sent as words, the composer saying so first",
          ShellCommandSupport.verdict(agentKey: "agy", claudeVersion: nil, claudeReplayListed: nil,
                                      codexVersion: nil) == .noRoute)

    check("signed in: agy lists its conversations",
          AntigravityAccount.verdict(answer: ["sessions": [Any]()], refusal: nil) == .signedIn)
    check("signed out: ACP's authentication-required refusal",
          AntigravityAccount.verdict(answer: nil, refusal: .remote(code: -32000, message: "Authentication required"))
            == .signedOut)
    check("anything else says nothing: another refusal, a bound, a closed conversation, an answer without a list",
          AntigravityAccount.verdict(answer: nil, refusal: .remote(code: -32603, message: "x")) == .unknown
            && AntigravityAccount.verdict(answer: nil, refusal: .timedOut) == .unknown
            && AntigravityAccount.verdict(answer: nil, refusal: .closed("gone")) == .unknown
            && AntigravityAccount.verdict(answer: ["other": 1], refusal: nil) == .unknown)
    check("agy's one browser sign-in, by its own id: Continue with Google",
          AntigravityAccount.googleMethodId == "oauth-personal")
    check("a refused sign-in or sign-out is said in agy's own words; a bound or a closed conversation says none",
          AntigravityAccount.refusalWords(.remote(code: -32603, message: "Couldn't sign in: x")) == "Couldn't sign in: x"
            && AntigravityAccount.refusalWords(.remote(code: -32603, message: "  ")) == nil
            && AntigravityAccount.refusalWords(.timedOut) == nil
            && AntigravityAccount.refusalWords(.closed("gone")) == nil)
    let listedForOptions: [String: Any] = ["sessions": [
        ["sessionId": "open-in-terminal", "cwd": "/w/a", "title": "t", "updatedAt": "2026-11-22T10:00:00Z"],
        ["sessionId": "../escape", "cwd": "/w/b"],
        ["sessionId": "no-folder"],
        ["sessionId": "newest-free", "cwd": "/w/d"],
        ["sessionId": "older-free", "cwd": "/w/e"],
    ]]
    let toRead = AntigravityAccount.conversationsToRead(in: listedForOptions,
                                                       isOpenElsewhere: { $0 == "open-in-terminal" })
    check("agy's options are read from a conversation it lists, in its order: never one another agy has open or"
            + " an id that is no plain path component — whichever folder agy filed it under, which the read"
            + " never names",
          toRead == ["no-folder", "newest-free", "older-free"], "\(toRead)")
    check("…and from none when agy keeps none",
          AntigravityAccount.conversationsToRead(in: ["sessions": [Any]()], isOpenElsewhere: { _ in false }).isEmpty
            && AntigravityAccount.conversationsToRead(in: [:], isOpenElsewhere: { _ in false }).isEmpty)
    check("offline, agy's sign-out says nothing — a sign-in it cannot refresh is refused in the same words",
          AntigravityAccount.believed(.signedOut, networkAvailable: false) == .unknown)
    check("…online it is believed, and a listing is believed either way",
          AntigravityAccount.believed(.signedOut, networkAvailable: true) == .signedOut
            && AntigravityAccount.believed(.signedIn, networkAvailable: false) == .signedIn
            && AntigravityAccount.believed(.unknown, networkAvailable: true) == .unknown)

    MainActor.assumeIsolated {
        let catalog = AntigravityCatalog.shared
        catalog.learn(answer: openedAnswer, opening: true)
        let kept = AntigravityCatalog.defaults.data(forKey: AntigravityCatalog.defaultsKey)
            .flatMap { try? JSONDecoder().decode(AntigravityCatalogState.self, from: $0) }
        check("what agy answered is kept for the next launch",
              kept?.defaultModel == "gemini-3.1-pro" && kept?.models.count == 2, "\(String(describing: kept))")
        catalog.forget()
        check("…and a factory reset forgets the copy in memory", catalog.state == AntigravityCatalogState())
    }
}

func listedWiring() {
    let manager = source("Models/AgentManager.swift")
    check("the registry lists the agent under its key, its name and its command",
          manager.contains("AgentInfo(key: \"agy\", name: \"Antigravity CLI\", cmd: \"agy\""))
    check("…and asks it who it is signed in as once a launch",
          body(of: "func reload(config: ConfigManager)", in: manager, lines: 80)
            .contains("UsageMonitor.shared.owesAccountAsk(agentKey: agent.key)"))
    let usage = source("Models/PlanUsage.swift")
    check("its files say nothing, and only its own answer does",
          body(of: "nonisolated static func read(agentKey: String)", in: usage, lines: 40).contains("case \"agy\":")
            && body(of: "static func answersOnlyThroughProbe", in: usage, lines: 4).contains("agentKey == \"agy\""))
    let guide = source("Models/AgentGuide.swift")
    check("the Guide's probe asks agy through its own front end",
          body(of: "private static func kind(agentKey: String", in: guide, lines: 40)
            .contains("AntigravityAccount.probe(binary: binary, scratchDirectory: scratchDirectory)")
            && body(of: "func probe(agentKey key: String) async", in: guide, lines: 12)
            .contains("UsageMonitor.shared.noteAskedForAccount(agentKey: key)"))
    let probe = source("Models/AntigravityAccount.swift")
    check("…`agy acp` in the environment every agy turn gets, asking `session/list` — never opening a new"
            + " conversation, never sending a message",
          probe.contains("process.arguments = [\"acp\"]") && probe.contains("AgentRunner.buildEnvironment()")
            && probe.contains("acp.listSessions(timeout: ceiling)") && !probe.contains("newSession")
            && !probe.contains("prompt("))
    let optionsRead = body(of: "private static func readOptionsIfNeverAnswered(", in: probe, lines: 24)
    check("…reading agy's options only while the chips have none, from a listed conversation resumed and then"
            + " closed — left open, agy rewrites its row in the index as it exits",
          holds(probe, #"if verdict == \.signedIn, let listed \{\s*"#
                + #"await readOptionsIfNeverAnswered\(acp, listed: listed, from: scratchDirectory\)\s*\}"#)
            && optionsRead.contains("guard AntigravityCatalog.shared.state.models.isEmpty")
            && holds(optionsRead, #"acp\.resumeSession\(id, cwd: folder\.path, timeout: ceiling\)\s*"#
                + #"_ = try\? await acp\.closeSession\(id, timeout: ceiling\)"#)
            && optionsRead.contains("AntigravityCatalog.shared.learn(answer: answer, opening: true)"))
    check("…resumed from the folder the question itself runs in, never the conversation's own: agy reads the"
            + " folder a session names as it opens it, and that one may be a folder macOS asks the user about",
          optionsRead.contains("from folder: URL") && !optionsRead.contains("cwd: candidate")
            && !source("Models/AntigravityAcp.swift").contains("session[\"cwd\"]"))
    check("…the close asked by its ACP name in the shared client alone",
          source("Models/Acp.swift").contains("peer.request(\"session/close\""))
    let acpSource = source("Models/Acp.swift")
    check("the shared client asks agy's sign-in and sign-out by their ACP names, spelled in Acp.swift alone",
          acpSource.contains("peer.request(\"authenticate\"") && acpSource.contains("peer.request(\"logout\""))
    check("…and SipAI signs agy in and out through it: authenticate with agy's method id, then logout",
          probe.contains("try await acp.authenticate(methodId: methodId") && probe.contains("try await acp.logout("))
    check("…its sign-out believed only while the Mac has a network path, and a verdict of nothing recorded",
          probe.contains("believed(verdict, networkAvailable: await networkAvailable())")
            && body(of: "private func record(verdict probeVerdict: PlanAccountKind", in: guide, lines: 3)
            .contains("guard probeVerdict != .unknown else { return }"))
    check("coming back to SipAI asks an agy that reads as signed out",
          source("SipAIApp.swift").contains("PlanAccountDetector.answersOnlyThroughProbe(agentKey: agent.key)"))
    let turn = source("Models/AntigravityAcpTurn.swift")
    check("a turn keeps what agy answers it offers: the session's answer, and setting the model",
          turn.contains("AntigravityCatalog.shared.learn(answer: answer, opening: true)")
            && turn.contains("AntigravityCatalog.shared.learn(answer: set, opening: false)")
            && turn.contains("AntigravityCatalog.shared.learnWindow(size, model: model)"))
    check("…never the answer to setting the level, which states the turn's pick and not Default's level",
          turn.components(separatedBy: "AntigravityCatalog.shared.learn(answer:").count - 1 == 2
            && holds(body(of: "private func openSession(", in: turn, lines: 60),
                     #"if let thinkingLevel \{\s*try await acp\.setConfigOption\(AntigravityAcp\.thinkingLevelOption, value: thinkingLevel, sessionId: sid\)\s*\}"#))
    let helpAndCatalog = source("Views/Settings/SettingsView.swift") + source("Resources/Localizable.xcstrings")
    check("Help says the chips are asked for once before the first message, and Default alone only where agy"
            + " keeps no conversation — in both languages, never that they wait for the first message",
          helpAndCatalog.components(separatedBy: "Before your first message SipAI asks once, by opening one of the"
                                                    + " existing conversations with nothing sent").count - 1 == 2
            && helpAndCatalog.contains("在你发出第一条消息之前，SipAI 会询问一次")
            && !helpAndCatalog.contains("so until your first message they offer Default alone")
            && !helpAndCatalog.contains("所以在你发出第一条消息之前，这两个按钮只提供"))
    check("Help's answer to where the data is names the folder agy keeps its conversations in, beside the others'",
          source("Views/Settings/SettingsView.swift")
            .contains("under ~/.claude, ~/.codex, ~/.kimi-code and ~/.gemini/antigravity-cli."))
    check("…and the README's Factory reset paragraph, among the stores a reset leaves alone",
          ((try? String(contentsOfFile: src + "/../README.md", encoding: .utf8)) ?? "")
            .contains("`~/.kimi-code`, `~/.gemini/antigravity-cli`) are untouched"))
    check("Help says which of agy's commands is no request to the model — /usage, which agy answers itself — in both"
            + " languages, as the README's table does",
          helpAndCatalog.components(separatedBy: "/usage is not: from version 1.5.31 it answers that itself").count - 1 == 2
            && helpAndCatalog.contains("/usage 除外：从 1.5.31 版起，它会自己回答")
            && ((try? String(contentsOfFile: src + "/../README.md", encoding: .utf8)) ?? "")
            .contains("answers `/usage` itself (1.5.31 or later)"))
    let composer = source("Views/Chat/AgentComposer.swift")
    check("the chips offer agy's own modes, models and levels",
          body(of: "@MainActor static func modeRows(", in: composer, lines: 70).contains("case \"agy\":")
            && body(of: "@MainActor static func modelRows(", in: composer, lines: 80).contains("agentKey == \"agy\"")
            && body(of: "private func effortLevels(forModel model: String?)", in: composer, lines: 8)
            .contains("agyCaps.state.levels(forPick: model)"))
    check("…the effort menu's Default row naming the level agy runs the model at, as Kimi Code's names its own",
          body(of: "private var effortRows: [ComposerOptionRow]", in: composer, lines: 12)
            .contains("agyCaps.state.defaultLevel(forPick: options.model)"))
    check("…and the model chip saying Default, never the bare word Model, before agy has named any model",
          holds(body(of: "private var modelChipTitle: String", in: composer, lines: 40),
                #"if isAgy \{[\s\S]*?return agy\.name\(forModel: model\) \?\? model\s*\}\s*return String\(localized: "Default","#))
    check("the composer offers Non-stop for agy, and so does the task card",
          body(of: "private var nonStopOffered: Bool", in: composer, lines: 8).contains("isAgy")
            && body(of: "private var nonStopControl: some View", in: source("Views/Chat/ScheduledTaskPanel.swift"),
                    lines: 14).contains("taskAgentKey == \"agy\""))
    check("a /word agy did not offer the folder gets the composer's hint, from the commands agy offered it",
          body(of: "private var slashCommandHint: String?", in: composer, lines: 40)
            .contains("AntigravityAcp.typedWordIsNotACommand(draft, offered: agyCaps.state.commands(forFolder:"))
    check("…which a turn keeps, for its folder, from agy's own list",
          turn.contains("AntigravityCatalog.shared.learnCommands(commands, folder: AntigravityAcp.commandFolder(host.cwd))"))
    check("a turn shows agy's retry line from what it reads of agy's transcript, as Kimi Code's turn does from its record",
          holds(body(of: "private func readTranscript(host: AgentRPCHost) async", in: turn, lines: 30),
                #"events \+= follow\.feed\(line: line\)[\s\S]*host\.setNotice\(follow\.retryNotice\)"#))
    check("Chat only is offered for agy on its read version, the composer and the send reading one gate",
          body(of: "enum ChatOnlyGate", in: composer, lines: 30)
            .components(separatedBy: "agyVersion: AgentCLIUpdateMonitor.shared.installed[\"agy\"]?.text").count - 1 == 2)
    check("…and a Chat only message on agy waits on SipAI's plugin, the line above the box saying why",
          body(of: "private var canSend: Bool", in: composer, lines: 10)
            .contains("!(isAgy && chatOnlyActive && agyChatOnly.holdsSend != nil)")
            && composer.contains("AntigravityChatOnlyLine(agentName: agentName)"))
    let runner = source("Models/AgentRunner.swift")
    check("the runner refuses a Chat only turn on agy without the plugin in place and on — or with a plugin of the"
            + " session's folder in its place — before anything spawns",
          holds(body(of: "private func runOnce(", in: runner, lines: 200),
                #"if isAgy, options\.chatOnly \{[\s\S]*let folder = CodexConfigRead\.physicalPath\(cwd\.path\)[\s\S]*"#
                    + #"AntigravityChatOnly\.turnRefusal\(folder: folder, agentName: agentName\)"#)
            && source("Models/AntigravityChatOnly.swift")
                .contains("if let words = refusal(for: prepareForTurn(), agentName: agentName) { return words }"))
    let turnSource = source("Models/AntigravityAcpTurn.swift")
    check("…and the driver stops a Chat only turn over a tool that got past the hook: one agy ran, or asked about",
          turnSource.contains("if chatOnly, let tool = AntigravityChatOnly.toolThatRan(update: update) { stopOverTool(tool, host: host) }")
            && holds(turnSource, #"if chatOnly, let tool = AntigravityChatOnly\.toolAskedFor\(permission: params\) \{\s*"#
                + #"inbound\.reply\(AcpProtocol\.permissionReply\(to: \.cancelled, options: options\)\)\s*stopOverTool\(tool, host: host\)"#))
    check("…and reads agy's front end before it picks the turn's driver, by the one rule",
          holds(body(of: "private func runOnce(", in: runner, lines: 200),
                #"if AgentTurnDriver\.readsFrontEnd\(agentKey: agentKey, options: options\) \{[\s\S]*"#
                    + #"let driver = AgentTurnDriver\.pick\(agentKey: agentKey, options: options,"#))
    check("…draws a message opened on a typed skill as agy's reader draws its record, in Chat only too",
          holds(body(of: "private func startTurn(", in: runner, lines: 95),
                #"if agentKey == SkillAgent\.antigravity, loaded\.isEmpty, shellCommand == nil,"#
                    + #"\s*let typed = AntigravityAcp\.typedSkills\("#))
    check("…hands the turn its images, and keeps a finished Chat only turn under its message's record",
          runner.contains("AntigravityAcpTurn(text: text, options: options, images: images,")
            && runner.contains("AntigravitySessionScanner.resolveUserRecord(\n                    matchingUserText: text, attachedFiles: files, in: url)"))
    check("a factory reset removes SipAI's plugin, and says so when it cannot",
          source("Models/FactoryReset.swift")
            .contains("if !AntigravityChatOnly.remove() { failed.append(AntigravityChatOnly.pluginFolder.path) }"))
    let view = source("Views/Chat/AgentSessionView.swift")
    check("the context chip divides by the window agy stated, reopened and for the next turn",
          view.contains("AntigravityCatalog.shared.state.window(forModelId: model)")
            && view.contains("AntigravityCatalog.shared.state.model(forPick: selection)"))
    let sidebar = source("Views/Sidebar/LeftSidebar.swift")
    check("the sidebar has its section, on presence like every agent's",
          sidebar.contains("case agentAntigravity = \"agent_agy\"")
            && sidebar.contains("agents.presence(for: \"agy\").isListed")
            && sidebar.contains("AgentSessionsSection(agentKey: \"agy\""))
    check("a factory reset forgets what agy answered",
          source("Models/FactoryReset.swift").contains("AntigravityCatalog.defaultsKey")
            && source("Models/FactoryReset.swift").contains("AntigravityCatalog.shared.forget()"))
    let section = source("Views/Sidebar/AgentSessionsSection.swift")
    check("a group's and a task's Delete all wait while one of its conversations is open in agy's terminal",
          section.components(separatedBy: "AntigravityStore.firstDeleteMustWait(").count - 1 == 5)
}

/// Ask the real agy, inside the sandbox, whether it is signed in: one
/// `agy acp`, `initialize` then `session/list` through the shared client,
/// as `AntigravityAccount.probe` asks it.
@MainActor
func askSignedIn(binary: String, home: String, port: Int, environment: [String: String]) async
-> AntigravityAccount.Verdict {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    p.arguments = ["-p", sandboxProfile(port: port), binary, "acp", "--disable-telemetry"]
    p.currentDirectoryURL = URL(fileURLWithPath: home)
    p.environment = environment
    let stdin = Pipe(), stdout = Pipe()
    p.standardInput = stdin
    p.standardOutput = stdout
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return .unknown }
    let writeFD = dup(stdin.fileHandleForWriting.fileDescriptor)
    try? stdin.fileHandleForWriting.close()
    let peer = JSONRPCLinePeer(label: "harness.agy-account", writing: writeFD,
                               deliver: JSONRPCLinePeer.deliverOnMainQueue)
    let readFD = stdout.fileHandleForReading.fileDescriptor
    Thread.detachNewThread {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(readFD, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            while let newline = buffer.firstIndex(of: 0x0A) {
                peer.receive(line: String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
        }
        peer.receiveEOF()
    }
    let acp = AcpClient(peer: peer)
    var verdict = AntigravityAccount.Verdict.unknown
    do {
        if try await acp.initialize(clientVersion: "test", forms: false, timeout: 20) != nil {
            verdict = AntigravityAccount.verdict(answer: try await acp.listSessions(timeout: 20), refusal: nil)
        }
    } catch let failure as JSONRPCLinePeer.Failure {
        verdict = AntigravityAccount.verdict(answer: nil, refusal: failure)
    } catch {}
    peer.finishWriting()
    let deadline = Date().addingTimeInterval(10)
    while p.isRunning, Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
    if p.isRunning { p.terminate() }
    peer.close(reason: "the harness's sign-in check ended")
    return verdict
}

/// The newest `initialize` answer `withRealAgy` had.
@MainActor var lastAgyInitializeAnswer: [String: Any]? = nil

/// One `agy acp` inside the sandbox with `initialize` answered, the body handed
/// the shared client; the conversation closed after it. nil when agy did not
/// start or answer `initialize`.
@MainActor
func withRealAgy<T>(binary: String, home: String, port: Int, environment: [String: String],
                    _ body: (AcpClient) async -> T) async -> T? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    p.arguments = ["-p", sandboxProfile(port: port), binary, "acp", "--disable-telemetry"]
    p.currentDirectoryURL = URL(fileURLWithPath: home)
    p.environment = environment
    let stdin = Pipe(), stdout = Pipe()
    p.standardInput = stdin
    p.standardOutput = stdout
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let writeFD = dup(stdin.fileHandleForWriting.fileDescriptor)
    try? stdin.fileHandleForWriting.close()
    let peer = JSONRPCLinePeer(label: "harness.agy-account", writing: writeFD,
                               deliver: JSONRPCLinePeer.deliverOnMainQueue)
    let readFD = stdout.fileHandleForReading.fileDescriptor
    Thread.detachNewThread {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(readFD, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            while let newline = buffer.firstIndex(of: 0x0A) {
                peer.receive(line: String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
        }
        peer.receiveEOF()
    }
    let acp = AcpClient(peer: peer)
    var result: T? = nil
    if let answer = try? await acp.initialize(clientVersion: "test", forms: false, timeout: 20) {
        lastAgyInitializeAnswer = answer
        result = await body(acp)
    }
    peer.finishWriting()
    let deadline = Date().addingTimeInterval(10)
    while p.isRunning, Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
    if p.isRunning { p.terminate() }
    peer.close(reason: "the harness's conversation ended")
    return result
}

/// agy's own sign-in and sign-out, asked as SipAI asks them, in a home with no
/// sign-in: `authenticate` with agy's browser method reaches the point where
/// agy opens the browser — which the sandbox refuses, so agy answers in its own
/// words; a stand-in for `open` is handed the page agy opens, its own on this
/// Mac, and — once that page starts the sign-in — the one agy opens next, on
/// the host SipAI's notice names; and `logout` is answered.
@MainActor
func signInAndOutAsAgySays(binary: String) async {
    guard let standIn = startStandIn([["text": "unused"]]) else {
        return check("the stand-in starts", false)
    }
    defer { standIn.stop() }
    let home = liveRoot.appendingPathComponent("sign-in-home").path
    try? fm.createDirectory(atPath: home + "/.gemini/antigravity-cli", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: home + "/tmp", withIntermediateDirectories: true)
    fm.createFile(atPath: home + "/.gemini/antigravity-cli/last_check.timestamp", contents: Data())
    var environment = agyEnvironment(home: home, port: standIn.port)
    environment["GEMINI_API_KEY"] = nil
    for (methodId, name) in [(AntigravityAccount.googleMethodId, "Continue with Google")] {
        let words = await withRealAgy(binary: binary, home: home, port: standIn.port,
                                      environment: environment) { acp -> String? in
            do {
                _ = try await acp.authenticate(methodId: methodId, timeout: 20)
                return "(agy answered the sign-in as done)"
            } catch let failure as JSONRPCLinePeer.Failure {
                return AntigravityAccount.refusalWords(failure)
            } catch { return nil }
        } ?? nil
        check("the real agy takes '\(name)' (\(methodId)) by opening the browser itself — refused here, in agy's own words",
              words?.contains("couldn't open a web browser") == true, words ?? "nil")
    }
    let methods = (lastAgyInitializeAnswer?["authMethods"] as? [[String: Any]]) ?? []
    let google = methods.first { $0["id"] as? String == AntigravityAccount.googleMethodId }
    check("…the one browser sign-in agy offers: its own name for it, and no Gemini Enterprise one beside it",
          google?["name"] as? String == "Continue with Google"
            && !methods.contains { $0["id"] as? String == "oauth-business" },
          "\(methods.map { "\($0["id"] ?? "?"): \($0["name"] ?? "?")" })")
    // The pages agy opens. agy finds `open` on its PATH, so a stand-in ahead
    // of the system's is handed each address and opens nothing; nobody
    // finishes a sign-in, so nothing signs in. The first is agy's own page,
    // on this Mac. That page asks agy — the server it came from — to start
    // the sign-in, and agy then opens the browser again, on the page SipAI's
    // notice names (`AgentSignIn.antigravityHost`): the request is made here
    // as the page makes it, while agy is still waiting, and cancelled at once.
    let shim = home + "/shim-bin"
    let asked = home + "/open-asked.txt"
    try? fm.createDirectory(atPath: shim, withIntermediateDirectories: true)
    fm.createFile(atPath: shim + "/open", contents: Data("#!/bin/sh\nprintf '%s\\n' \"$@\" >> '\(asked)'\n".utf8),
                  attributes: [.posixPermissions: 0o755])
    var shimmed = environment
    shimmed["PATH"] = shim + ":" + (environment["PATH"] ?? "")
    try? fm.removeItem(atPath: asked)
    let next = await withRealAgy(binary: binary, home: home, port: standIn.port,
                                 environment: shimmed) { acp -> (address: String?, said: String) in
        // Answered only once someone has signed in: the bound is what ends it.
        _ = try? await acp.authenticate(methodId: AntigravityAccount.googleMethodId, timeout: 4)
        guard let first = openedAddresses(asked).first, let page = URL(string: first),
              page.host == "127.0.0.1" else { return (nil, "agy opened no page of its own") }
        return await addressOpenedAfter(ownPage: page, asked: asked)
    } ?? (address: nil, said: "agy did not answer")
    let opened = openedAddresses(asked).first
    let page = opened.flatMap { URLComponents(string: $0) }
    check("for 'Continue with Google' the real agy opens its own sign-in page, on this Mac",
          page?.scheme == "http" && page?.host == "127.0.0.1" && page?.path == "/onboarding"
            && page?.queryItems?.contains { $0.name == "login" && $0.value == "true" } == true,
          opened ?? "nil")
    // `AgentSignIn.antigravityHost`, which the AgentGuide harness pins.
    let googles = next.address.flatMap { URLComponents(string: $0) }
    let redirect = googles?.queryItems?.first { $0.name == "redirect_uri" }?.value ?? ""
    check("…and once that page starts the sign-in, agy opens Google's sign-in page — the host SipAI's notice names",
          googles?.scheme == "https" && googles?.host == "accounts.google.com",
          "\(googles?.scheme ?? "nil")://\(googles?.host ?? "nil") — \(next.said)")
    check("…and takes Google's answer back on this Mac, so nothing is pasted",
          redirect.hasPrefix("http://localhost:") && redirect.hasSuffix("/auth/callback"), redirect)
    let signedOut = await withRealAgy(binary: binary, home: home, port: standIn.port,
                                      environment: environment) { acp -> Bool in
        do { _ = try await acp.logout(timeout: 20); return true } catch { return false }
    }
    check("…and its sign-out is answered", signedOut == true, "\(String(describing: signedOut))")
}

/// The addresses the stand-in for `open` was handed, in order.
func openedAddresses(_ asked: String) -> [String] {
    ((try? String(contentsOfFile: asked, encoding: .utf8)) ?? "")
        .split(separator: "\n").map(String.init).filter { $0.contains("://") }
}

/// What agy opens next, once its own sign-in page starts the sign-in. The
/// page asks the server it came from — agy — to log in, with the token the
/// page carries, and agy opens the browser again and waits for the answer.
/// Asked here as the page asks it, and cancelled as soon as the address is
/// known. No address when the page carries no token, or nothing more is
/// opened — agy refused the request, or starts the sign-in another way —
/// and `said` is then why.
func addressOpenedAfter(ownPage page: URL, asked: String) async -> (address: String?, said: String) {
    let configuration = URLSessionConfiguration.ephemeral
    // agy's page is on this Mac: never through a proxy the system names.
    configuration.connectionProxyDictionary = [:]
    let session = URLSession(configuration: configuration)
    guard let (data, _) = try? await session.data(from: page), let host = page.host, let port = page.port
    else { return (nil, "agy's page did not load") }
    guard let token = String(decoding: data, as: UTF8.self).components(separatedBy: "\"csrfToken\":\"")
        .dropFirst().first?.split(separator: "\"").first
    else { return (nil, "agy's page carries no token for its server") }
    func request(_ name: String) -> URLRequest? {
        guard let url = URL(string: "http://\(host):\(port)/exa.language_server_pb.LanguageServerService/\(name)")
        else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(String(token), forHTTPHeaderField: "x-codeium-csrf-token")
        return request
    }
    guard let login = request("Login"), let cancel = request("CancelLogin")
    else { return (nil, "agy's page has no address to ask") }
    let before = openedAddresses(asked).count
    // Answered only once someone has signed in, or the login is cancelled.
    let waiting = Task { () -> String in
        guard let (body, response) = try? await session.data(for: login) else { return "agy's server did not answer" }
        return "agy's server answered \((response as? HTTPURLResponse)?.statusCode ?? 0): "
            + String(decoding: body.prefix(200), as: UTF8.self)
    }
    var next: String? = nil
    let deadline = Date().addingTimeInterval(10)
    while next == nil, Date() < deadline {
        try? await Task.sleep(nanoseconds: 200_000_000)
        next = openedAddresses(asked).dropFirst(before).first
    }
    _ = try? await session.data(for: cancel)
    return (next, await waiting.value)
}

/// agy's own answer to "are you signed in", on the route a harness can sign
/// in through (an API key pointed at the stand-in) and on a home with no
/// sign-in at all.
@MainActor
func signedInAsAgySays(binary: String, home: String) async {
    guard let standIn = startStandIn([["text": "unused"]]) else {
        return check("the stand-in starts", false)
    }
    defer { standIn.stop() }
    let signedIn = await askSignedIn(binary: binary, home: home, port: standIn.port,
                                     environment: agyEnvironment(home: home, port: standIn.port))
    check("the real agy, signed in, lists its conversations: SipAI lists it", signedIn == .signedIn, "\(signedIn)")
    let bare = liveRoot.appendingPathComponent("bare-home").path
    try? fm.createDirectory(atPath: bare + "/.gemini/antigravity-cli", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: bare + "/tmp", withIntermediateDirectories: true)
    fm.createFile(atPath: bare + "/.gemini/antigravity-cli/last_check.timestamp", contents: Data())
    var environment = agyEnvironment(home: bare, port: standIn.port)
    environment["GEMINI_API_KEY"] = nil
    let signedOut = await askSignedIn(binary: binary, home: bare, port: standIn.port, environment: environment)
    check("…and with no sign-in it refuses for want of one: SipAI does not list it",
          signedOut == .signedOut, "\(signedOut)")
}

/// What the catalog kept from the real agy's answers in the section's first
/// two turns: the API-key route's models, its default, and the levels of the
/// model the second turn set.
@MainActor
func keptFromTheRealAgy() {
    let kept = AntigravityCatalog.shared.state
    check("the real agy's session answer gave the chips its models and the one a session opens in",
          !kept.models.isEmpty && kept.defaultModel.map { d in kept.models.contains { $0.value == d } } == true,
          "\(kept.models.map(\.value)) default \(String(describing: kept.defaultModel))")
    check("…the levels of that model, and of the model the resumed turn set",
          kept.levels(forPick: nil)?.isEmpty == false && kept.levels(forPick: "gemini-4-carbon")?.isEmpty == false,
          "\(kept.levels)")
    check("…and the level agy puts each at when a turn names none, one of the levels it offers that model",
          kept.defaultLevel(forPick: nil) != nil && kept.defaultLevel(forPick: "gemini-4-carbon") != nil,
          "\(kept.defaultLevels)")
    check("…the modes this route offers — no Auto on an API key",
          kept.offersMode("default") == true && kept.offersMode("auto") == false)
    check("…and the window agy stated for the model a turn ran", kept.windows.values.contains { $0 > 0 },
          "\(kept.windows)")
    check("…and the commands the real agy offered the first turn's folder, its own among them",
          firstWork.flatMap { kept.commands(forFolder: AntigravityAcp.commandFolder($0)) }?.contains("plan") == true,
          "\(kept.commandFolders)")
}
