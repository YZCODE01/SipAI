// What a claude that states its models is read as (`ClaudeStatedModels`):
// its answer to `initialize`, the questions about one model, and the rules
// over the catalog they make — what makes the answer another one, and fast
// mode asked for on the model a send runs. The question is put by the REAL
// code to stand-in programs; `modelsOfInstalledClaude` puts it to the
// installed one.

import Foundation

/// One row of claude's answer, with the keys SipAI reads.
private func row(_ value: String, _ resolved: String, _ name: String, _ description: String,
                 levels: [String]? = ["low", "medium", "high", "xhigh", "max"], fast: Bool = false) -> [String: Any] {
    var row: [String: Any] = ["value": value, "resolvedModel": resolved, "displayName": name,
                              "description": description, "supportsAdaptiveThinking": true]
    if let levels {
        row["supportsEffort"] = true
        row["supportedEffortLevels"] = levels
    }
    if fast { row["supportsFastMode"] = true }
    return row
}

private func answer(_ rows: [[String: Any]]?, id: String = ClaudeStatedModels.request) -> String {
    var body: [String: Any] = ["commands": [], "account": ["tokenSource": "none"]]
    if let rows { body["models"] = rows }
    let object: [String: Any] = ["type": "control_response",
                                 "response": ["subtype": "success", "request_id": id, "response": body]]
    let data = try? JSONSerialization.data(withJSONObject: object)
    return String(decoding: data ?? Data(), as: UTF8.self)
}

/// Claude's menu on a Claude plan.
private let menu = [
    row("default", "claude-opus-5-5", "Default (recommended)",
        "Use the default model (currently Opus 5.5) · $4/$20 per Mtok", fast: true),
    row("opus", "claude-opus-5-5", "Opus", "Opus 5.5 · For complex work and everyday tasks", fast: true),
    row("fable", "claude-fable-5-2", "Fable", "Fable 5.2 · For your toughest challenges", fast: true),
    row("sonnet", "claude-sonnet-5-5", "Sonnet", "Sonnet 5.5 · Most efficient for simpler tasks"),
    row("haiku", "claude-haiku-5-5", "Haiku", "Haiku 5.5 · Fastest for quick answers"),
    row("nova", "claude-nova-1", "Nova", "Nova 1 preview · A family SipAI has no word for"),
    row("opusplan", "claude-sonnet-5-5", "Opus Plan Mode", "Use Opus in plan mode, Sonnet otherwise"),
]

/// The rows a claude started on one of these adds.
private let pinned = [
    "claude-opus-5": row("claude-opus-5", "claude-opus-5", "Opus 5",
                         "Newer version available · select Opus for Opus 5.5", fast: true),
    "claude-opus-4-8": row("claude-opus-4-8", "claude-opus-4-8", "Opus 4.8",
                           "Newer version available · select Opus for Opus 5.5", fast: true),
    "claude-opus-4-6": row("claude-opus-4-6", "claude-opus-4-6", "Opus 4.6",
                           "Newer version available · select Opus for Opus 5.5",
                           levels: ["low", "medium", "high", "max"]),
    "claude-haiku-4-5-20251001": row("claude-haiku-4-5-20251001", "claude-haiku-4-5-20251001", "Haiku 4.5",
                                     "Newer version available · select Haiku for Haiku 5.5", levels: nil),
]

/// Claude's answer to the question that names the model it runs.
private func summary(_ response: String) -> String {
    #"{"type":"control_response","response":{"request_id":"\#(ClaudeStatedModels.summaryRequest)",\#(response)}}"#
}

/// A stand-in claude: `answers` by the model it is started on ("" for none),
/// `after` run once it has answered, or instead of an answer.
private func standIn(_ name: String, in dir: URL, answers: [String: String],
                     after: String = "cat > /dev/null") -> String {
    let home = dir.appendingPathComponent(name, isDirectory: true)
    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    for (model, line) in answers {
        try? Data((line + "\n").utf8).write(to: home.appendingPathComponent("answer-\(model)"))
    }
    let script = """
    #!/bin/sh
    here="\(home.path)"
    echo "$*" >> "$here/asked"
    echo "$CLAUDE_CODE_SKIP_BEDROCK_AUTH$CLAUDE_CODE_SKIP_VERTEX_AUTH$CLAUDE_CODE_SKIP_FOUNDRY_AUTH" >> "$here/skips"
    if [ "$1" = "--help" ]; then echo "  --model <model>  (e.g. 'opus')"; exit 0; fi
    model=""
    while [ $# -gt 0 ]; do
      if [ "$1" = "--model" ]; then model="$2"; fi
      shift
    done
    read -r line || exit 1
    echo '{"type":"system","subtype":"hook_started"}'
    if [ -f "$here/answer-$model" ]; then cat "$here/answer-$model"; fi
    \(after)
    """
    let program = home.appendingPathComponent("claude")
    try? Data(script.utf8).write(to: program)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    return program.path
}

private let childEnvironment = ["PATH": "/usr/bin:/bin"]

func checkStatedModels(scratch: URL, offered: [String]) {
    let dir = scratch.appendingPathComponent("stated", isDirectory: true)
    checkAnswerIsRead(offered: offered)
    checkTheQuestion(dir: dir, offered: offered)
    checkFastModeRetired()
    checkIdEndings(dir: dir)
}

private func checkAnswerIsRead(offered: [String]) {
    let line = Data(answer(menu).utf8)
    check("an answer to SipAI's own question is read",
          ClaudeStatedModels.rows(fromLine: line)?.count == menu.count)
    check("…and no other line is",
          ClaudeStatedModels.rows(fromLine: Data(answer(menu, id: "someone-else").utf8)) == nil
          && ClaudeStatedModels.rows(fromLine: Data(#"{"type":"system","subtype":"init"}"#.utf8)) == nil)
    check("an answer naming no models is still an answer",
          ClaudeStatedModels.rows(fromLine: Data(answer(nil).utf8))?.isEmpty == true)
    guard let stated = ClaudeStatedModels.catalog(fromRows: menu) else {
        check("the rows make a catalog", false)
        return
    }
    check("a family's word names the model it runs",
          stated.aliasDefault["opus"] == "claude-opus-5-5" && stated.aliasDefault["haiku"] == "claude-haiku-5-5")
    check("a row that runs two models names neither", stated.aliasDefault["opusplan"] == nil)
    check("the Default row is the model it runs", stated.defaultModel == "claude-opus-5-5")
    check("a model is named in claude's words",
          stated.entry(forId: "claude-fable-5-2")?.displayName == "Fable 5.2"
          && stated.entry(forId: "claude-opus-5-5")?.displayName == "Opus 5.5")
    check("…a family SipAI has no word for included",
          stated.entry(forId: "claude-nova-1")?.displayName == "Nova 1 preview"
          && stated.entry(forId: "claude-nova-1")?.family == "nova")
    check("fast mode is each model's own",
          ClaudeModelCatalog.fastModeSupported(forId: "claude-fable-5-2", catalog: stated) == true
          && ClaudeModelCatalog.fastModeSupported(forId: "claude-sonnet-5-5", catalog: stated) == false)
    check("rows with no family's word in them make no catalog",
          ClaudeStatedModels.catalog(fromRows: [menu[0]]) == nil && ClaudeStatedModels.catalog(fromRows: []) == nil)
}

private func checkTheQuestion(dir: URL, offered: [String]) {
    var answers = ["": answer(menu)]
    for (model, own) in pinned { answers[model] = answer(menu + [own]) }
    let program = standIn("answers", in: dir, answers: answers)
    let learned = ClaudeStatedModels.learn(binary: program, environment: childEnvironment,
                                           also: ["opus", "claude-fable-5-2"] + pinned.keys.sorted())
    let asked = ((try? String(contentsOfFile: dir.path + "/answers/asked", encoding: .utf8)) ?? "")
        .split(separator: "\n").map(String.init)
    check("claude answers, and the answer is that binary's catalog",
          learned.answered && learned.catalog != nil
          && ClaudeModelCatalog.cachedBinaryCatalog(at: program) == learned.catalog)
    check("only what the menu has no row for is asked about by itself",
          asked.count == 1 + pinned.count && !asked.contains { $0.hasSuffix("--model opus") }, "\(asked.count) asked")
    check("nothing of the user's runs for a question: no session saved, no server, no hook",
          asked.allSatisfy { $0.contains("--no-session-persistence") && $0.contains("--strict-mcp-config")
              && $0.contains(#""disableAllHooks":true"#) })
    let skips = ((try? String(contentsOfFile: dir.path + "/answers/skips", encoding: .utf8)) ?? "")
        .split(separator: "\n")
    check("…nor a cloud provider's sign-in: a question sends no request, and is told to skip it",
          skips.count == asked.count && skips.allSatisfy { $0 == "111" }, "\(skips)")
    func levels(_ id: String) -> [String] {
        ClaudeModelCatalog.effortLevels(forId: id, catalog: learned.catalog, offered: offered)
    }
    check("an older model's own levels: none, and no xhigh",
          levels("claude-haiku-4-5-20251001").isEmpty && levels("claude-opus-4-6") == ["low", "medium", "high", "max"],
          "\(levels("claude-haiku-4-5-20251001")) \(levels("claude-opus-4-6"))")
    check("…and its name", learned.catalog?.entry(forId: "claude-haiku-4-5-20251001")?.displayName == "Haiku 4.5")
    check("a model claude said nothing about keeps the whole list", levels("claude-sonnet-4-9") == offered)

    let aws = "us.anthropic."
    let older = aws + "claude-sonnet-4-5-20250929-v1:0"
    let newest = row(aws + "claude-sonnet-5-5", aws + "claude-sonnet-5-5", "Sonnet", "Sonnet 5.5 · Most efficient")
    let haiku = row("haiku", aws + "claude-haiku-4-5-20251001-v1:0", "Haiku", "Haiku 4.5 · Fastest", levels: nil)
    let own = row("sonnet", older, "sonnet", "Custom model", levels: nil)
    let provider = standIn("provider", in: dir, answers: ["": answer([newest, haiku]),
                                                          "sonnet": answer([newest, haiku, own])])
    let cloud = ClaudeStatedModels.learn(binary: provider, environment: childEnvironment,
                                         also: ["sonnet", "haiku"]).catalog
    check("through a cloud provider a family's word is what claude runs for it, not its newest row",
          cloud?.aliasDefault["sonnet"] == older && cloud?.entry(forId: older)?.displayName == "Sonnet 4.5",
          "\(String(describing: cloud?.aliasDefault))")

    // A word claude's menu leaves out, and a claude started on it too: its
    // summary of the conversation names the model it runs.
    func unlisted(_ name: String, _ says: String) -> ClaudeModelCatalog.BinaryCatalog? {
        let program = standIn(name, in: dir, answers: ["": answer([newest, haiku]), "sonnet": answer([newest, haiku])],
                              after: "read -r line && printf '%s\\n' '\(says)'; cat > /dev/null")
        return ClaudeStatedModels.learn(binary: program, environment: childEnvironment, also: ["sonnet"]).catalog
    }
    let named = unlisted("unlisted", summary(#""subtype":"success","response":{"model":"\#(aws)claude-sonnet-5-5"}"#))
    check("a word claude's menu does not say is the model claude says it runs, named and levelled as that model",
          named?.aliasDefault["sonnet"] == aws + "claude-sonnet-5-5"
          && named?.entry(forId: aws + "claude-sonnet-5-5")?.displayName == "Sonnet 5.5"
          && ClaudeModelCatalog.effortLevels(forId: aws + "claude-sonnet-5-5", catalog: named, offered: offered) == offered,
          "\(String(describing: named?.aliasDefault))")
    let unknown = unlisted("unlisted-other", summary(#""subtype":"success","response":{"model":"\#(aws)claude-sonnet-9"}"#))
    let refused = unlisted("unlisted-refused", summary(#""subtype":"error","error":"Unsupported control request""#))
    check("…and stays unnamed where claude names a model it says nothing else of, or none, the rest of its menu kept",
          unknown?.aliasDefault == ["haiku": aws + "claude-haiku-4-5-20251001-v1:0"]
          && refused?.aliasDefault == unknown?.aliasDefault,
          "\(String(describing: unknown?.aliasDefault)) \(String(describing: refused?.aliasDefault))")

    let began = Date()
    let silent = ClaudeStatedModels.learn(binary: standIn("silent", in: dir, answers: [:], after: "exit 0"),
                                          environment: childEnvironment, also: ["claude-opus-5"])
    let held = ClaudeStatedModels.learn(binary: standIn("held", in: dir, answers: [:], after: "sleep 20 &"),
                                        environment: childEnvironment, also: [])
    check("a claude that ends without answering is asked again later, and waited for no longer than it lives",
          !silent.answered && !held.answered && Date().timeIntervalSince(began) < 8)
    let none = ClaudeStatedModels.learn(binary: standIn("none", in: dir, answers: ["": answer(nil)]),
                                        environment: childEnvironment, also: ["claude-opus-5"])
    check("a claude that names no models has answered, and is asked about none",
          none.answered && none.catalog == nil)
}

/// Through the app's own pass: what the pickers then say, and a second
/// sign-in asked anew.
@MainActor
func checkStatedModelsReachThePickers(scratch: URL, config: ConfigManager) {
    let dir = scratch.appendingPathComponent("stated", isDirectory: true)
    let program = standIn("pickers", in: dir, answers: ["": answer(menu)])
    var account = "first"
    AgentManager.claudeBinaryPath = program
    ClaudeCapabilities.askModels = { ClaudeStatedModels.learn(binary: $0, environment: childEnvironment, also: $2) }
    // As the app connects it: the sign-in, and what claude's settings switch.
    ClaudeCapabilities.signIn = { ClaudeStatedModels.answerKey(signIn: account) }
    let settingsFiles = ClaudeModelCatalog.userSettingsFiles
    defer {
        ClaudeCapabilities.askModels = nil
        ClaudeCapabilities.signIn = nil
        ClaudeModelCatalog.userSettingsFiles = settingsFiles
    }
    func settle(_ done: () -> Bool) {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }
    ClaudeCapabilities.shared.ensureLoaded()
    settle { ClaudeCapabilities.shared.catalogKey?.contains("|first") == true }
    check("the Default row names the model claude says it runs, over the last one seen",
          config.rememberedModelName(forAlias: "") == "Opus 5.5", config.rememberedModelName(forAlias: ""))
    check("a family's row names what claude says it runs",
          config.rememberedModelName(forAlias: "fable") == "Fable 5.2")
    check("a family only claude names is offered", ClaudeCapabilities.shared.modelAliases.contains("nova"))

    var other = menu
    other[0] = row("default", "claude-sonnet-5-5", "Default", "Use the default model (currently Sonnet 5.5)")
    try? Data((answer(other) + "\n").utf8).write(to: dir.appendingPathComponent("pickers/answer-"))
    ClaudeCapabilities.shared.ensureLoaded()
    check("the same sign-in is not asked twice", config.rememberedModelName(forAlias: "") == "Opus 5.5")
    account = "second"
    ClaudeCapabilities.shared.ensureLoaded()
    settle { ClaudeCapabilities.shared.catalogKey?.contains("|second") == true }
    check("another sign-in is asked anew", config.rememberedModelName(forAlias: "") == "Sonnet 5.5",
          config.rememberedModelName(forAlias: ""))
    checkFastModeFollowsTheModelThatRuns(config: config, defaultRuns: "Sonnet 5.5")

    // Claude's own settings can switch it to a cloud provider, or point a
    // family's word at another model: its answer is then another one.
    let settings = dir.appendingPathComponent("pickers-settings.json")
    ClaudeModelCatalog.userSettingsFiles = [settings]
    var cloud = menu
    cloud[3] = row("sonnet", "claude-sonnet-4-5-20250929", "Sonnet", "Sonnet 4.5 · Most efficient", levels: nil)
    try? Data((answer(cloud) + "\n").utf8).write(to: dir.appendingPathComponent("pickers/answer-"))
    try? Data(#"{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}"#.utf8).write(to: settings)
    ClaudeCapabilities.shared.ensureLoaded()
    settle { config.rememberedModelName(forAlias: "sonnet") == "Sonnet 4.5" }
    let sonnetRuns = config.rememberedModelName(forAlias: "sonnet")
    check("a claude its settings switch to a cloud provider is asked anew", sonnetRuns == "Sonnet 4.5", sonnetRuns)
    var pointed = menu
    pointed[0] = row("default", "claude-opus-4-8", "Default", "Use the default model (currently Opus 4.8)", fast: true)
    pointed[1] = row("opus", "claude-opus-4-8", "Opus 4.8", "Custom Opus model (claude-opus-4-8)", fast: true)
    try? Data((answer(pointed) + "\n").utf8).write(to: dir.appendingPathComponent("pickers/answer-"))
    try? Data(#"{"env":{"ANTHROPIC_DEFAULT_OPUS_MODEL":"claude-opus-4-8"}}"#.utf8).write(to: settings)
    ClaudeCapabilities.shared.ensureLoaded()
    settle { config.rememberedModelName(forAlias: "") == "Opus 4.8" }
    check("…and so is one whose settings point a family's word at another model",
          config.rememberedModelName(forAlias: "") == "Opus 4.8", config.rememberedModelName(forAlias: ""))
    var chips = AgentLaunchOptions()
    chips.fastMode = true
    check("…where a Default that now runs Opus 4.8 asks for no fast mode, nor the family's word pointed at it",
          !config.claudeSendOptions(chips, configuredDefault: nil).fastMode
          && !config.claudeSendOptions(picking("opus", chips), configuredDefault: nil).fastMode
          && config.claudeSendOptions(picking("fable", chips), configuredDefault: nil).fastMode)
}

private func picking(_ model: String?, _ options: AgentLaunchOptions) -> AgentLaunchOptions {
    var out = options
    out.model = model
    return out
}

/// The request for fast mode is judged on the model a send runs, as the
/// switch is: a Default the settings configure can be the model Anthropic
/// ended fast mode for, where the chip's own word says nothing of it.
/// `defaultRuns` names the model claude's own Default runs here.
@MainActor
private func checkFastModeFollowsTheModelThatRuns(config: ConfigManager, defaultRuns: String) {
    var chips = AgentLaunchOptions()
    chips.fastMode = true
    func asks(_ options: AgentLaunchOptions, configured: String?) -> Bool {
        config.claudeSendOptions(options, configuredDefault: configured)
            .flags(for: "claude_code").contains(AgentLaunchOptions.claudeFastModeSettings)
    }
    check("a Default the settings point at Opus 4.8 asks for no fast mode, though its chip names no model",
          !asks(chips, configured: "claude-opus-4-8"))
    check("…while claude's own Default (\(defaultRuns)), a family's word and another configured model still ask",
          asks(chips, configured: nil) && asks(picking("opus", chips), configured: "claude-opus-4-8")
          && asks(chips, configured: "claude-opus-5-5"))
    var own = chips
    own.claudeDefaultModel = "default"
    check("…and so does a send that names claude's own default over a configured Opus 4.8",
          asks(own, configured: "claude-opus-4-8"))
    var following = chips
    following.claudeFollowsModelSwitch = true
    var off = AgentLaunchOptions()
    off.model = "fable"
    check("a send that follows claude's own switch, and one with fast mode off, are left as they are",
          config.claudeSendOptions(following, configuredDefault: "claude-opus-4-8") == following
          && config.claudeSendOptions(off, configuredDefault: "claude-opus-4-8") == off)
}

/// Anthropic ended fast mode for Opus 4.8; claude still offers it and asks
/// for it, and the API answers with an error.
private func checkFastModeRetired() {
    let stated = ClaudeStatedModels.catalog(fromRows: menu + [pinned["claude-opus-4-8"] ?? [:]])
    check("Opus 4.8 takes no fast mode, whatever claude's list says",
          ClaudeModelCatalog.fastModeSupported(forId: "claude-opus-4-8", catalog: stated) == false
          && ClaudeModelCatalog.fastModeSupported(forId: "claude-opus-4-8", catalog: nil) == false)
    func asks(_ model: String?, switched: String? = nil) -> Bool {
        var options = AgentLaunchOptions()
        options.model = model
        options.fastMode = true
        options.claudeSwitchedModel = switched
        return options.flags(for: "claude_code").contains(AgentLaunchOptions.claudeFastModeSettings)
    }
    check("…so a message on it never asks, the switch left on or not",
          asks("claude-opus-5-5") && !asks("claude-opus-4-8") && !asks("fable", switched: "claude-opus-4-8"))
}

/// A claude compiled ahead of time keeps its strings run together, so an id
/// is not followed by a quote there.
private func checkIdEndings(dir: URL) {
    let packed = "claude-opus-5-5claude-opus-5claude-fable-5-1claude-haiku-4-5-20251001Newer claude-opus-4-1-20250805"
    let program = dir.appendingPathComponent("packed")
    try? Data(packed.utf8).write(to: program)
    let named = ClaudeModelCatalog.idsNamedByBinary(
        at: program.path, candidates: ["claude-opus-5-5", "claude-opus-5", "claude-fable-5",
                                       "claude-haiku-4-5-20251001", "claude-opus-4-1"])
    check("an id counts where it ends, with or without a quote after it",
          named == ["claude-opus-5-5", "claude-opus-5", "claude-haiku-4-5-20251001"], "\(named.sorted())")
    // Across the 8 MB a read takes at a time, on either side of the id's end.
    for cut in [0, 1, 13, 14] {
        var body = Data(repeating: UInt8(ascii: "."), count: 8 * 1024 * 1024 - 13 + cut - 1)
        body.append(Data("claude-opus-5 claude-opus-4-6-".utf8))
        let straddling = dir.appendingPathComponent("straddling-\(cut)")
        try? body.write(to: straddling)
        let found = ClaudeModelCatalog.idsNamedByBinary(at: straddling.path,
                                                        candidates: ["claude-opus-5", "claude-opus-4-6"])
        check("…an id cut by the end of a read too (\(cut))", found == ["claude-opus-5"], "\(found.sorted())")
        try? FileManager.default.removeItem(at: straddling)
    }
}

/// The installed claude through a cloud provider, its settings naming the
/// commands claude runs for that provider's credentials — a sign-in that
/// opens the browser is one. Asked for its models, it runs neither: under a
/// home of its own, with no credentials in reach and no request made.
func checkCredentialCommandsStayUnrun(_ claude: String, scratch: URL) {
    let home = scratch.appendingPathComponent("stated-cloud", isDirectory: true)
    let config = home.appendingPathComponent("config", isDirectory: true)
    try? FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    let ran = home.appendingPathComponent("ran")
    let command = home.appendingPathComponent("credentials.sh")
    try? Data("#!/bin/sh\necho ran >> '\(ran.path)'\n".utf8).write(to: command)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
    let settings: [String: Any] = ["awsAuthRefresh": command.path, "awsCredentialExport": command.path,
                                   "env": ["CLAUDE_CODE_USE_BEDROCK": "1", "AWS_REGION": "us-east-1"]]
    try? JSONSerialization.data(withJSONObject: settings).write(to: config.appendingPathComponent("settings.json"))
    let linkDir = URL(fileURLWithPath: claude).deletingLastPathComponent().path
    let environment = ["PATH": "\(linkDir):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "HOME": home.path,
                       "CLAUDE_CONFIG_DIR": config.path, "AWS_EC2_METADATA_DISABLED": "true",
                       "ANTHROPIC_BEDROCK_BASE_URL": "http://127.0.0.1:9"]
    let learned = ClaudeStatedModels.learn(binary: claude, environment: environment, also: ["sonnet"])
    let sonnet = learned.catalog?.aliasDefault["sonnet"].flatMap { learned.catalog?.entry(forId: $0) }
    check("the installed claude through a cloud provider states its models, a family's word its menu leaves out included",
          learned.answered && sonnet?.displayName.contains { $0.isNumber } == true,
          "\(String(describing: learned.catalog?.aliasDefault))")
    check("…with none of the user's credential commands run for the question",
          !FileManager.default.fileExists(atPath: ran.path))
}

/// The installed claude's models: the table in its program, or what it
/// states when asked — under a junk key and a home of its own, so no
/// provider is reached and nothing of the user's is read.
func modelsOfInstalledClaude(_ claude: String, scratch: URL) -> ClaudeModelCatalog.BinaryCatalog? {
    if let table = ClaudeModelCatalog.binaryCatalog(at: claude) { return table }
    let home = scratch.appendingPathComponent("stated-home", isDirectory: true)
    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let linkDir = URL(fileURLWithPath: claude).deletingLastPathComponent().path
    let environment = ["PATH": "\(linkDir):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "HOME": home.path,
                       "CLAUDE_CONFIG_DIR": home.appendingPathComponent("config").path,
                       "ANTHROPIC_BASE_URL": "http://127.0.0.1:9", "ANTHROPIC_API_KEY": "sk-ant-harness-junk"]
    let older = ["claude-haiku-4-5-20251001", "claude-sonnet-4-5-20250929", "claude-opus-4-6", "claude-sonnet-4-6"]
    let learned = ClaudeStatedModels.learn(binary: claude, environment: environment,
                                           also: ["fable", "opus", "sonnet", "haiku"] + older)
    check("the installed claude holds no table of its models, and states them when asked",
          learned.answered && learned.catalog != nil)
    check("…the one its Default runs among them",
          learned.catalog?.defaultModel.flatMap { learned.catalog?.entry(forId: $0) } != nil)
    check("…and an older model by its id", older.allSatisfy { learned.catalog?.entry(forId: $0) != nil })
    let transcripts = (try? FileManager.default.subpathsOfDirectory(atPath: home.path))?
        .filter { $0.hasSuffix(".jsonl") } ?? []
    check("…with no session saved", transcripts.isEmpty, "\(transcripts)")
    return learned.catalog
}
