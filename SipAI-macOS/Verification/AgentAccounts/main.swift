import Foundation

// Usage: accounts <source-root> <harness-dir>
let root = CommandLine.arguments[1]
let harnessDir = CommandLine.arguments[2]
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

// MARK: 1. The label

print("1. The label — the user's name, the tool's own, the e-mail, else the tool and a number")
func label(_ given: String?, _ organization: String?, _ email: String?, number: Int = 2) -> String {
    AgentAccounts.label(given: given, organization: organization, email: email,
                        toolLabel: "Kimi Code", number: number)
}
check("the user's name comes first", label("Work", "Acme", "a@example.com") == "Work")
check("a blank name is no name", label("  ", nil, "a@example.com") == "a@example.com")
check("the tool's own name for the organization comes before the e-mail",
      label(nil, "Acme Inc", "a@example.com") == "Acme Inc")
check("…but not Claude Code's \"<e-mail>'s Organization\", which is the e-mail again",
      label(nil, "a@example.com's Organization", "a@example.com") == "a@example.com"
      && label(nil, "a@example.com\u{2019}s Organization", "a@example.com") == "a@example.com")
check("with nothing else, the tool and the account's number",
      label(nil, nil, nil) == "Kimi Code 2" && label(nil, " ", " ", number: 1) == "Kimi Code 1")

// MARK: 2. What kimi can still hold

print("2. What Kimi Code can still hold — one membership, one key per Moonshot platform")
// The platforms are the app's own list (`AgentSignIn.kimiKeyProviders`, the
// Kimi Code Console keys left out — they are the membership's), read off the
// source rather than restated.
let guide = source("SipAI/Models/AgentGuide.swift")
let providerPattern = try! NSRegularExpression( // harness: a literal pattern always compiles
    pattern: #"KimiKeyProvider\(id: "([^"]+)", name: "[^"]*", platform: "[^"]*",\s*site: \.\w+, apiBase: "([^"]+)"(, isKimiCodeKey: true)?\)"#,
    options: [.dotMatchesLineSeparators])
let platforms: [(id: String, apiBase: String)] = providerPattern
    .matches(in: guide, range: NSRange(guide.startIndex..., in: guide))
    .filter { $0.range(at: 3).location == NSNotFound }
    .compactMap { m in
        guard let id = Range(m.range(at: 1), in: guide), let base = Range(m.range(at: 2), in: guide) else { return nil }
        return (id: String(guide[id]), apiBase: String(guide[base]))
    }
check("the app's Moonshot platforms are read off its key list",
      platforms.map(\.id) == ["moonshotai", "moonshotai-cn"], "\(platforms)")
check("…and the Guide offers keys from that same list",
      source("SipAI/Views/Settings/AgentGuidePane.swift")
          .contains("AgentSignIn.kimiKeyProviders.filter { !$0.isKimiCodeKey }"))

func account(_ provider: String, _ kind: AgentAccount.Kind, _ base: String? = nil) -> AgentAccount {
    AgentAccount(agentKey: "kimi", provider: provider, kind: kind, baseURL: base)
}
let membership = account(AgentAccounts.kimiMembershipProvider, .membership)
let globalKey = account("moonshotai", .apiKey, "https://api.moonshot.ai/v1")
let cnKey = account("moonshotai-cn", .apiKey, "https://api.moonshot.cn/v1")
func offers(_ accounts: [AgentAccount]) -> [AgentAccounts.KimiOffer] {
    AgentAccounts.kimiOffers(accounts: accounts, platforms: platforms)
}
check("beside a membership: a key for each platform, never a second membership",
      offers([membership]) == [.key(providerId: "moonshotai"), .key(providerId: "moonshotai-cn")])
check("beside a key: the membership and the other platform's key",
      offers([globalKey]) == [.membership, .key(providerId: "moonshotai-cn")])
check("a platform is taken by its API base too, under an older kimi's id (moonshot-ai)",
      offers([account("moonshot-ai", .apiKey, "https://API.moonshot.ai/v1/")])
          == [.membership, .key(providerId: "moonshotai-cn")])
check("a Kimi Code Console key takes no Moonshot platform",
      offers([account("kimi-code-plan-cn", .apiKey, "https://api.kimi.com/coding/v1")])
          == [.membership, .key(providerId: "moonshotai"), .key(providerId: "moonshotai-cn")])
check("everything held: nothing more to offer", offers([membership, globalKey, cnKey]).isEmpty)

// MARK: 3. The account of a model

print("3. The account of a model — kimi picks the account through the model")
// Kimi Code 2.9.1's own config after two keys were added (measured; keys
// and the comment kimi writes left out).
let twoKeys = """
default_model = "moonshotai/kimi-k3"
[providers.moonshotai]
base_url = "https://api.moonshot.ai/v1"
type = "openai"
api_key = "harness-key"
[providers.moonshotai-cn]
base_url = "https://api.moonshot.cn/v1"
type = "openai"
api_key = "harness-key"
[models."moonshotai/kimi-k3"]
provider = "moonshotai"
model = "kimi-k3"
display_name = "Kimi K3"
[models."moonshotai/kimi-k3.1-pro"]
provider = "moonshotai"
model = "kimi-k3.1-pro"
display_name = "Kimi K3.1 Pro"
[models."moonshotai-cn/kimi-k3"]
provider = "moonshotai-cn"
model = "kimi-k3"
display_name = "Kimi K3"
[models."moonshotai-cn/kimi-k3.1-pro"]
provider = "moonshotai-cn"
model = "kimi-k3.1-pro"
display_name = "Kimi K3.1 Pro"
"""
let parsed = KimiCatalog.parseConfig(twoKeys)
let models = parsed.models.map { (slug: $0.slug, provider: $0.provider) }
check("the catalog reads each model's account off its `provider`",
      models.map(\.provider) == ["moonshotai", "moonshotai", "moonshotai-cn", "moonshotai-cn"],
      "\(models)")
let keyAccounts = KimiConfigProviders.accounts(configText: twoKeys, membershipSignedIn: false)
check("two keys are two accounts, in kimi's order, each with its API base",
      keyAccounts == [globalKey, cnKey], "\(keyAccounts)")
let withMembership = """
default_model = "kimi-code/k3"
[providers."managed:kimi-code"]
type = "kimi"
base_url = "https://api.kimi.com/coding/v1"
[providers."managed:kimi-code".oauth]
storage = "file"
key = "oauth/kimi-code"
[providers.moonshotai]
base_url = "https://api.moonshot.ai/v1"
api_key = "harness-key"
[providers.custom]
base_url = "https://example.invalid/v1"
"""
check("the membership comes first while its login stands",
      KimiConfigProviders.accounts(configText: withMembership, membershipSignedIn: true) == [membership, globalKey])
check("…and is no account once its token is gone, whatever its table says",
      KimiConfigProviders.accounts(configText: withMembership, membershipSignedIn: false) == [globalKey])
check("a provider with no key runs nothing and is no account",
      !KimiConfigProviders.accounts(configText: withMembership, membershipSignedIn: true)
          .contains { $0.provider == "custom" })
let otherKeys = """
[provider_registries.corp]
url = "https://example.invalid/api.json"
api_key_env = "CORP_KEY"
[provider_registries.bare]
url = "https://example.invalid/other.json"
[providers.fromVariable]
base_url = "https://example.invalid/v1"
api_key_env = "MY_KEY" # exported in the shell
[providers.fromRegistry]
registry = "corp"
[providers.fromBareRegistry]
registry = "bare"
[providers.cloud]
type = "bedrock"
"""
check("…one whose key is in an environment variable, or its registry's, or that takes none, is an account",
      KimiConfigProviders.accounts(configText: otherKeys, membershipSignedIn: false).map(\.provider)
          == ["fromVariable", "fromRegistry", "cloud"],
      "\(KimiConfigProviders.accounts(configText: otherKeys, membershipSignedIn: false).map(\.provider))")
check("…the variables kimi's config names are read, and none where it names none",
      KimiConfigProviders.read(otherKeys).keyVariables == ["CORP_KEY", "MY_KEY"]
          && KimiConfigProviders.read(twoKeys).keyVariables.isEmpty)
let kimiEnvironment = source("SipAI/Models/AgentRunner+KimiEnvironment.swift")
check("…and handed, from the login shell, to kimi's children alone: the same variable can be another tool's key",
      kimiEnvironment.contains("KimiConfigProviders.read(config ?? \"\").keyVariables where environment[name]?.isEmpty ?? true")
          && kimiEnvironment.contains("environment[name] = ShellEnvironment.resolve(name)")
          && source("SipAI/Models/AgentRunner.swift")
              .components(separatedBy: "var env = isKimi ? Self.kimiEnvironment() : Self.buildEnvironment()").count == 4
          && !source("SipAI/Models/AgentRunner.swift").contains("var env = Self.buildEnvironment()")
          && source("SipAI/Models/PlanUsage.swift").contains("let environment = AgentRunner.kimiEnvironment()"))
check("kimi's own default model is read", KimiConfigProviders.defaultModel(configText: twoKeys) == "moonshotai/kimi-k3")

let def = "moonshotai/kimi-k3"
check("a picked model runs on its own account",
      AgentAccounts.kimiProvider(ofPick: "moonshotai-cn/kimi-k3", models: models, defaultModel: def) == "moonshotai-cn")
check("Default runs on the default model's account",
      AgentAccounts.kimiProvider(ofPick: nil, models: models, defaultModel: def) == "moonshotai"
      && AgentAccounts.kimiProvider(ofPick: "", models: models, defaultModel: def) == "moonshotai")
check("a model kimi does not list names no account",
      AgentAccounts.kimiProvider(ofPick: "gone/model", models: models, defaultModel: def) == nil
      && AgentAccounts.kimiProvider(ofPick: nil, models: models, defaultModel: nil) == nil)

func pick(_ provider: String, remembered: String?) -> AgentAccounts.KimiPick {
    AgentAccounts.kimiPick(forAccount: provider, models: models, defaultModel: def, remembered: remembered)
}
check("moving to an account lands on the model last used there",
      pick("moonshotai-cn", remembered: "moonshotai-cn/kimi-k3.1-pro") == .model("moonshotai-cn/kimi-k3.1-pro"))
check("…on Default when that model is kimi's default, so the session keeps following it",
      pick("moonshotai", remembered: def) == .kimiDefault)
check("…on Default with nothing remembered, where the default is the account's",
      pick("moonshotai", remembered: nil) == .kimiDefault)
check("…on the account's first model otherwise", pick("moonshotai-cn", remembered: nil) == .model("moonshotai-cn/kimi-k3"))
check("a remembered model kimi no longer lists, or another account's, is passed over",
      pick("moonshotai-cn", remembered: "moonshotai-cn/gone") == .model("moonshotai-cn/kimi-k3")
      && pick("moonshotai-cn", remembered: "moonshotai/kimi-k3.1-pro") == .model("moonshotai-cn/kimi-k3"))
check("an account with no model kimi lists has nothing to land on",
      pick(AgentAccounts.kimiMembershipProvider, remembered: nil) == .none)

func belongs(_ value: String?, _ provider: String) -> Bool {
    AgentAccounts.kimiRowBelongs(value: value, toAccount: provider, models: models, defaultModel: def)
}
check("the model menu lists the account's own models",
      belongs("moonshotai-cn/kimi-k3", "moonshotai-cn") && !belongs("moonshotai/kimi-k3.1-pro", "moonshotai-cn"))
check("…and Default only on the account that holds kimi's default",
      belongs(nil, "moonshotai") && !belongs(nil, "moonshotai-cn"))

// MARK: 4. Kimi Code itself

print("4. Kimi Code itself — its own add and remove, read back with the app's readers")
func kimiBinary() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    dirs += ["\(home)/.kimi-code/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin"]
    return dirs.map { ($0 as NSString).appendingPathComponent("kimi") }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}
/// One kimi command under `home`, offline: a dead proxy keeps kimi off the
/// network, and it then uses its built-in catalog snapshot (measured).
@discardableResult
func kimi(_ binary: String, _ args: [String], home: URL) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: binary)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["KIMI_CODE_HOME"] = home.path
    env["KIMI_DISABLE_TELEMETRY"] = "1"
    env["KIMI_CODE_NO_AUTO_UPDATE"] = "1"
    env["KIMI_CLI_NO_AUTO_UPDATE"] = "1"
    env["KIMI_REGISTRY_API_KEY"] = "harness-key"
    for name in ["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY"] {
        env[name] = "http://127.0.0.1:9"
        env[name.lowercased()] = "http://127.0.0.1:9"
    }
    env["NO_PROXY"] = nil
    env["no_proxy"] = nil
    for key in env.keys where key.hasPrefix("DYLD_") { env[key] = nil }
    p.environment = env
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return -1 }
    let deadline = Date().addingTimeInterval(60)
    while p.isRunning && Date() < deadline { usleep(50_000) }
    if p.isRunning { p.terminate(); return -1 }
    return p.terminationStatus
}
func config(_ home: URL) -> String {
    (try? String(contentsOf: home.appendingPathComponent("config.toml"), encoding: .utf8)) ?? ""
}

if let binary = kimiBinary() {
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sipai-agent-accounts-\(getpid())")
    defer { try? FileManager.default.removeItem(at: tmp) }
    // SipAI's own add beside an account: no `--default-model` once kimi has one.
    let home = tmp.appendingPathComponent("home")
    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let first = kimi(binary, ["provider", "catalog", "add", "moonshotai", "--default-model", "kimi-k3"], home: home)
    let second = kimi(binary, ["provider", "catalog", "add", "moonshotai-cn"], home: home)
    let text = config(home)
    check("kimi adds a second platform's key beside the first", first == 0 && second == 0,
          "exit \(first), \(second)")
    check("a key added without --default-model keeps kimi's default model",
          KimiConfigProviders.defaultModel(configText: text) == "moonshotai/kimi-k3",
          String(describing: KimiConfigProviders.defaultModel(configText: text)))
    let live = KimiConfigProviders.accounts(configText: text, membershipSignedIn: false)
    check("the app reads two key accounts off kimi's own config", live == [globalKey, cnKey], "\(live)")
    let liveModels = KimiCatalog.parseConfig(text).models
    let owners = Set(liveModels.compactMap(\.provider))
    check("every model kimi wrote names its account",
          !liveModels.isEmpty && liveModels.allSatisfy { $0.provider != nil } && owners == ["moonshotai", "moonshotai-cn"],
          "\(liveModels.map { ($0.slug, $0.provider ?? "nil") })")
    let names = { (provider: String) in Set(liveModels.filter { $0.provider == provider }.map(\.displayName)) }
    check("…under the same names on both platforms — why a task card's model row names its account",
          !names("moonshotai").intersection(names("moonshotai-cn")).isEmpty)
    check("with both platforms' keys held, only the membership is left to offer",
          AgentAccounts.kimiOffers(accounts: live, platforms: platforms) == [.membership])

    // The control: named on the second add, --default-model moves kimi's
    // default to the new account — why SipAI leaves it off.
    let moved = tmp.appendingPathComponent("moved")
    try? FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
    kimi(binary, ["provider", "catalog", "add", "moonshotai", "--default-model", "kimi-k3"], home: moved)
    kimi(binary, ["provider", "catalog", "add", "moonshotai-cn", "--default-model", "kimi-k3"], home: moved)
    check("control: --default-model on the second key moves kimi's default",
          KimiConfigProviders.defaultModel(configText: config(moved)) == "moonshotai-cn/kimi-k3")

    // One account's sign-out is kimi's own `provider remove`.
    kimi(binary, ["provider", "remove", "moonshotai-cn"], home: home)
    let afterOther = config(home)
    check("removing another account's key leaves kimi's default and that account's models go",
          KimiConfigProviders.defaultModel(configText: afterOther) == "moonshotai/kimi-k3"
          && KimiConfigProviders.accounts(configText: afterOther, membershipSignedIn: false) == [globalKey]
          && !KimiCatalog.parseConfig(afterOther).models.contains { $0.provider == "moonshotai-cn" })
    kimi(binary, ["provider", "remove", "moonshotai-cn"], home: moved)
    check("removing the key that holds kimi's default leaves kimi with none — the confirmation says so",
          KimiConfigProviders.defaultModel(configText: config(moved)) == nil
          && KimiConfigProviders.accounts(configText: config(moved), membershipSignedIn: false) == [globalKey])

    // A membership signs out through kimi's own server (`/api/v1/oauth/logout`),
    // beside a key, offline, the login planted (kimi_logout.py).
    func logout(defaultHeldBy holder: String) -> [String: Any]? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-I", harnessDir + "/kimi_logout.py", binary, holder]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let line = String(decoding: data, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
        return (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }
    for holder in ["membership", "key"] {
        guard let result = logout(defaultHeldBy: holder), result["token"] as? Bool == true,
              let text = result["config"] as? String else {
            check("kimi's server hands out its bearer and answers the logout (\(holder)'s default)", false)
            continue
        }
        let answer = (result["logout"] as? [String: Any])?["data"] as? [String: Any]
        let tokensLeft = (result["credentials"] as? [String]) ?? ["?"]
        let left = KimiConfigProviders.accounts(configText: text, membershipSignedIn: !tokensLeft.isEmpty)
        if holder == "membership" {
            check("kimi's own logout signs the membership out and leaves the key beside it",
                  answer?["logged_out"] as? Bool == true && tokensLeft.isEmpty && left == [globalKey],
                  "\(left), tokens \(tokensLeft)")
            check("…taking kimi's default with it when it was the membership's model",
                  KimiConfigProviders.defaultModel(configText: text) == nil)
        } else {
            check("…and leaving kimi's default when it is the key's",
                  left == [globalKey] && KimiConfigProviders.defaultModel(configText: text) == "moonshotai/kimi-k3")
        }
    }
} else {
    print("  skip: kimi is not installed")
}

// MARK: 5. The e-mail

print("5. The e-mail — read from kimi's answer, kept in memory only")
let userInfo = #"{"code":0,"data":{"kind":"ok","userInfo":{"userId":"u1","nickname":"Nick","email":"a@example.com","phone":"10000","userLevelName":"Allegretto"}}}"#
check("the membership's e-mail is read from kimi's userinfo answer",
      KimiMembership.email(userInfoBody: Data(userInfo.utf8)) == "a@example.com"
      && KimiMembership.levelName(userInfoBody: Data(userInfo.utf8)) == "Allegretto")
check("…and a field that holds no e-mail is none",
      KimiMembership.email(userInfoBody: Data(userInfo.replacingOccurrences(of: "a@example.com", with: "none").utf8)) == nil)
let membershipSource = source("SipAI/Models/KimiMembership.swift")
check("…the nickname and the phone are never read",
      !membershipSource.contains("field(\"nickname\"") && !membershipSource.contains("field(\"phone\""))
let membershipId = membership.id
let (noted, forgotten) = MainActor.assumeIsolated { () -> (String?, String?) in
    let emails = AgentAccountEmails.shared
    emails.note(email: "a@example.com", for: membershipId)
    let noted = emails.byAccount[membershipId]
    emails.note(email: nil, for: membershipId)
    return (noted, emails.byAccount[membershipId])
}
check("the store keeps an e-mail and forgets it", noted == "a@example.com" && forgotten == nil)
let accountsSource = source("SipAI/Models/AgentAccounts.swift")
let storeBody = accountsSource.range(of: "final class AgentAccountEmails")
    .map { String(accountsSource[$0.lowerBound...]).components(separatedBy: "\n}\n")[0] } ?? ""
check("the store writes nowhere: no defaults, no config, no file, no log",
      !storeBody.isEmpty && ["UserDefaults", "saveRaw", ".write(", "NSLog", "print("].allSatisfy { !storeBody.contains($0) })
check("SipAI's own record of an account keeps its name and model, never its e-mail",
      !source("SipAI/Models/ConfigManager+AgentAccounts.swift").lowercased().contains("email"))
// Every writer of the store, by file: the Guide's probe, one account's
// sign-out, the usage read.
let writers = ["SipAI/Models/AgentGuide.swift", "SipAI/Models/AgentGuideActions+Accounts.swift",
               "SipAI/Models/PlanUsage.swift"]
check("the e-mail reaches the store from kimi's own answers alone",
      writers.allSatisfy { source($0).contains("AgentAccountEmails.shared.note(") })

// MARK: 6. SipAI's add and sign-out

print("6. SipAI's add and sign-out — kimi's own commands, kimi's default left alone")
check("a key goes to kimi with --default-model only while kimi has no default",
      guide.contains("let defaultFlag = hasDefault ? [] : [\"--default-model\", model]")
      && guide.contains("[\"provider\", \"catalog\", \"add\", providerId] + defaultFlag")
      && guide.contains("\"--api-key\", apiKey] + defaultFlag"))
check("…and its model is kept in SipAI for its account, as kimi spells the alias",
      guide.contains("config?.setAgentAccountModel(\"\\(providerId)/\\(model)\""))
let signOut = source("SipAI/Models/AgentGuideActions+Accounts.swift")
check("one account signs out through kimi's own command or server",
      signOut.contains("[\"provider\", \"remove\", account.provider]")
      && signOut.contains("\"/api/v1/oauth/logout\""))

// MARK: 7. The wiring

print("7. The wiring")
let composer = source("SipAI/Views/Chat/AgentComposer.swift")
if let chip = composer.range(of: "if showsAccountChip {"),
   let model = composer.range(of: "HoverHighlight(hint: String(localized: \"Model\"") {
    check("the Account chip sits left of the model chip", chip.lowerBound < model.lowerBound)
} else {
    check("the Account chip sits left of the model chip", false, "markers not found")
}
check("the model menu lists the account's models, and a pick is remembered for it",
      composer.contains("return modelRowsForAccount(rows)") && composer.contains("rememberAccountModel(value)"))
let pane = source("SipAI/Views/Settings/AgentGuidePane.swift")
check("the Guide lists the accounts, offers one more, and drops the agent's own Sign out for two",
      pane.contains("AgentGuideAccountList(") && pane.contains("moreAccountLink")
      && pane.contains("if isSignedIn, hasSignInRoute, accounts.count < 2 {"))
check("the usage window and Settings → Usage draw each account",
      source("SipAI/Views/UsagePopover.swift").contains("AgentAccountDetails.shared.usageAccounts(")
      && source("SipAI/Views/UsagePopover.swift").contains("agentKey: card.agentKey, config: config, home: card.home")
      && source("SipAI/Views/Settings/UsagePane.swift").contains("case .accounts(let agent, let card, let layout)"))
check("the task card's Kimi model rows name their account",
      source("SipAI/Views/Chat/ScheduledTaskPanel.swift").contains("titledWithAccounts(rows"))
check("the catalog reads kimi's accounts through the reader the app installs at launch",
      source("SipAI/SipAIApp.swift").contains("AgentAccountSources.kimi = { KimiConfigProviders.readAccounts() }")
      && source("SipAI/Models/AgentLaunchOptions.swift").contains("let readAccounts = AgentAccountSources.kimi"))

// MARK: 8. zh-Hans

print("8. Every sentence has a zh-Hans value")
let catalogData = FileManager.default.contents(atPath: root + "/SipAI/Resources/Localizable.xcstrings") ?? Data()
let catalog = ((try? JSONSerialization.jsonObject(with: catalogData)) as? [String: Any])?["strings"] as? [String: Any] ?? [:]
func zh(_ key: String) -> String? {
    ((catalog[key] as? [String: Any])?["localizations"] as? [String: Any]).flatMap { $0["zh-Hans"] as? [String: Any] }
        .flatMap { $0["stringUnit"] as? [String: Any] }.flatMap { $0["value"] as? String }
}
for key in ["%@ %lld", "Account", "Signed in — %lld accounts", "Sign in one more account", "Sign in one more %@ account",
            "%@ keeps its default model. In SipAI this account starts on the model you pick here.",
            "Rename this account", "Rename…", "Sign out of “%@”?",
            "The name is SipAI's: %@ doesn't see it. Leave it empty to go back to “%@”.",
            "%@ removes this key from its config.toml with its own command, with the models that use it. Your other accounts stay signed in.",
            "%@ signs this membership out. Your other accounts stay signed in.",
            "%@'s default model is one of this account's. Afterwards %@ has no default model: pick a model in a session before you send.",
            "%lld accounts", "Billed per token: no plan limits to show.",
            "Draws on the limits of the membership that issued this key.",
            "Each account's usage is its own and is shown under its name. Nothing here is added together.",
            "Can I use more than one account with an agent?"] {
    check("\"\(key)\" is translated", zh(key).map { !$0.isEmpty } ?? false)
}

print("")
print("\(passed)/\(passed + failed) checks passed")
if failed > 0 { print("\(failed) check(s) FAILED."); exit(1) }
