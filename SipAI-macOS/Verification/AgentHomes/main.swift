import Foundation

// Usage: rules <source-root>
let root = CommandLine.arguments[1]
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
/// The lines of `text` from `signature` on: a function's body, for a check
/// that reads what one function does.
func body(of signature: String, in text: String, lines: Int = 40) -> String {
    guard let start = text.range(of: signature) else { return "" }
    return text[start.lowerBound...].split(separator: "\n", omittingEmptySubsequences: false)
        .prefix(lines).joined(separator: "\n")
}

// MARK: 1. The folders

print("1. The folders — the tool's own, and another account's beside it")
let home = "/Users/someone"
let claude2 = AgentHome(agentKey: "claude_code", index: 2)
let codex3 = AgentHome(agentKey: "codex", index: 3)
check("Claude Code and Codex take folders; Kimi Code and the Antigravity CLI do not",
      AgentHome.takesFolders(agentKey: "claude_code") && AgentHome.takesFolders(agentKey: "codex")
          && !AgentHome.takesFolders(agentKey: "kimi") && !AgentHome.takesFolders(agentKey: "agy"))
check("each tool's own variable names the folder",
      AgentHome.variable(agentKey: "claude_code") == "CLAUDE_CONFIG_DIR"
          && AgentHome.variable(agentKey: "codex") == "CODEX_HOME")
check("the tool's own folder is its default, where no variable names one",
      AgentHome.own("claude_code").folder(homeDirectory: home, environment: [:])?.path == home + "/.claude"
          && AgentHome.own("codex").folder(homeDirectory: home, environment: [:])?.path == home + "/.codex")
check("…and what the variable names in SipAI's own environment, where it does",
      AgentHome.own("codex").folder(homeDirectory: home, environment: ["CODEX_HOME": "/elsewhere/cx"])?.path
          == "/elsewhere/cx")
check("another account's folder sits next to the tool's own: ~/.claude-2, ~/.codex-3",
      claude2.folder(homeDirectory: home, environment: [:])?.path == home + "/.claude-2"
          && codex3.folder(homeDirectory: home, environment: ["CODEX_HOME": "/elsewhere/cx"])?.path
              == home + "/.codex-3")
check("a turn on the tool's own folder adds nothing to its environment",
      AgentHome.own("claude_code").environment(homeDirectory: home).isEmpty)
check("a turn on another account's folder names it through the tool's own variable",
      claude2.environment(homeDirectory: home) == ["CLAUDE_CONFIG_DIR": home + "/.claude-2"]
          && codex3.environment(homeDirectory: home) == ["CODEX_HOME": home + "/.codex-3"])
check("a tool SipAI gives no folder has none, and no variable",
      AgentHome(agentKey: "kimi", index: 2).folder(homeDirectory: home, environment: [:]) == nil
          && AgentHome(agentKey: "kimi", index: 2).environment(homeDirectory: home).isEmpty)
check("Claude Code's state file is BESIDE its own folder with no variable, INSIDE a named one",
      AgentHome.own("claude_code").claudeStateFile(homeDirectory: home, environment: [:])?.path
          == home + "/.claude.json"
          && AgentHome.own("claude_code").claudeStateFile(
              homeDirectory: home, environment: ["CLAUDE_CONFIG_DIR": "/x/cc"])?.path == "/x/cc/.claude.json"
          && claude2.claudeStateFile(homeDirectory: home, environment: [:])?.path == home + "/.claude-2/.claude.json")

// MARK: 2. A session's account is the folder its file lies in

print("2. A session's account — the folder its file lies in")
func index(_ path: String, _ agent: String = "claude_code") -> Int {
    AgentHome.index(ofPath: path, agentKey: agent, homeDirectory: home)
}
check("a transcript in ~/.claude-2 is account 2", index(home + "/.claude-2/projects/-x/abc.jsonl") == 2)
check("one in the tool's own folder is account 1", index(home + "/.claude/projects/-x/abc.jsonl") == 1)
check("the folder itself counts", index(home + "/.claude-2") == 2 && index(home + "/.codex-12/", "codex") == 12)
check("a codex rollout in ~/.codex-3 is codex's account 3",
      index(home + "/.codex-3/sessions/2026/12/09/rollout-x.jsonl", "codex") == 3)
check("a folder that only starts like one is not (~/.claude-2x, ~/.claude-1, ~/.claude-)",
      index(home + "/.claude-2x/projects/a.jsonl") == 1 && index(home + "/.claude-1/projects/a.jsonl") == 1
          && index(home + "/.claude-/projects/a.jsonl") == 1)
check("only ASCII digits count", index(home + "/.claude-\u{0663}/projects/a.jsonl") == 1)
check("another tool's folder is not this tool's account",
      index(home + "/.claude-2/projects/a.jsonl", "codex") == 1)
check("a tool SipAI gives no folder is always on its own", index(home + "/.kimi-code-2/x", "kimi") == 1)
let given = URL(fileURLWithPath: home + "/.codex/sessions")
check("a rollout's sessions folder is the account's, found from the file",
      CodexSessionScanner.sessionsRoot(
          of: URL(fileURLWithPath: home + "/.codex-2/sessions/2026/12/09/rollout-x.jsonl"), given: given).path
          == home + "/.codex-2/sessions")
check("…the folder a reader was given, where the file is inside it",
      CodexSessionScanner.sessionsRoot(
          of: URL(fileURLWithPath: home + "/.codex/sessions/2026/12/09/rollout-x.jsonl"), given: given) == given)
check("…and the folder given, where the file is in no sessions folder at all",
      CodexSessionScanner.sessionsRoot(of: URL(fileURLWithPath: "/tmp/x/rollout.jsonl"), given: given) == given)

// MARK: 3. The next folder

print("3. The next folder for another account — the lowest free number from 2")
check("the first other account gets 2", AgentHome.nextIndex(after: []) == 2)
check("then 3", AgentHome.nextIndex(after: [2]) == 3)
check("a gap is filled", AgentHome.nextIndex(after: [3]) == 2 && AgentHome.nextIndex(after: [2, 4]) == 3)

print("3b. The folder a new session starts in — the pick, never a signed-out folder, and a task's own")
func start(_ picked: Int, recorded: [Int] = [2, 3], scheduled: Bool = false, signedOut: Set<Int> = [],
           first: Int? = 1) -> Int {
    AgentHome.startIndex(picked: picked, recorded: recorded, keepsPick: scheduled, signedOut: signedOut,
                         firstSignedIn: first)
}
check("the picked folder, while SipAI records it", start(2) == 2 && start(3) == 3 && start(1) == 1)
check("a folder SipAI no longer records is the tool's own", start(4) == 1 && start(2, recorded: []) == 1)
check("a folder known to be signed out gives way to the first one signed in",
      start(2, signedOut: [2], first: 1) == 1 && start(1, signedOut: [1], first: 3) == 3)
check("…and stays where nothing is signed in", start(2, signedOut: [2], first: nil) == 2)
check("a scheduled run keeps the account its task names, signed out or not — never another",
      start(2, scheduled: true, signedOut: [2], first: 1) == 2
          && start(1, scheduled: true, signedOut: [1], first: 2) == 1)
check("…but a folder SipAI no longer records is still not its account",
      start(4, scheduled: true) == 1)

AgentHomes.set(["codex": [3, 2, 1, 0], "claude_code": []])
check("the record lists the agent's other folders in order, never the tool's own",
      AgentHomes.extra("codex").map(\.index) == [2, 3] && AgentHomes.extra("claude_code").isEmpty)
check("all: the tool's own first", AgentHomes.all("codex").map(\.index) == [1, 2, 3])
AgentHomes.set([:])

// MARK: 4. Account ids and labels

print("4. An account's id and label")
check("the tool's own folder keeps the id it had (a name the user gave it stays)",
      AgentAccount.id(agentKey: "codex", provider: "") == "codex"
          && AgentAccount.id(agentKey: "codex", provider: "", home: 1) == "codex")
check("another folder's account is <agent>@<n>",
      AgentAccount.id(agentKey: "codex", provider: "", home: 2) == "codex@2")
check("a Kimi Code account's id is unchanged",
      AgentAccount.id(agentKey: "kimi", provider: "managed:kimi-code") == "kimi:managed:kimi-code")
let shared = ["codex": "Acme", "codex@2": "acme", "claude_code": "Acme"]
check("a workspace name two of the agent's accounts share is no name for either (the e-mail is)",
      AgentAccounts.distinctOrganization(of: "codex", agentKey: "codex", in: shared) == nil
          && AgentAccounts.distinctOrganization(of: "codex@2", agentKey: "codex", in: shared) == nil)
check("…another agent's account of the same name does not count",
      AgentAccounts.distinctOrganization(of: "claude_code", agentKey: "claude_code", in: shared) == "Acme")
check("…and a name of its own is the account's",
      AgentAccounts.distinctOrganization(of: "codex", agentKey: "codex", in: ["codex": "Acme", "codex@2": "Beta"])
          == "Acme")
check("a Kimi Code account belongs to kimi, never to a prefix of its name",
      AgentAccounts.belongs("kimi:managed:kimi-code", to: "kimi") && !AgentAccounts.belongs("kimix", to: "kimi")
          && !AgentAccounts.belongs("codex@2", to: "code"))
check("with nothing the tool names, the tool and the folder's number",
      AgentAccounts.label(given: nil, organization: nil, email: nil, toolLabel: "Codex", number: 2) == "Codex 2")

print("4b. The usage window's cards — every account listed, a key under the last plan card")
func account(_ home: Int, key: Bool = false) -> AgentAccount {
    AgentAccount(agentKey: "codex", provider: "", kind: key ? .apiKey : .membership, baseURL: nil, home: home,
                 signedIn: true)
}
func cardList(_ signedIn: [AgentAccount], _ home: Int) -> String {
    guard let layout = AgentAccounts.folderCardAccounts(signedIn: signedIn, home: home) else { return "none" }
    return "\(layout.own.home)|" + layout.others.map { String($0.home) }.joined(separator: ",")
}
check("one account draws no list", cardList([account(1)], 1) == "none")
check("two plan accounts: each card names its own, nothing under it",
      cardList([account(1), account(2)], 1) == "1|" && cardList([account(1), account(2)], 2) == "2|")
let mixed = [account(1), account(2, key: true), account(3)]
check("an account on a key has no card of its own: it is listed under the last plan card, once",
      cardList(mixed, 3) == "3|2" && cardList(mixed, 1) == "1|", cardList(mixed, 3) + " " + cardList(mixed, 1))
check("…the tool's own on a key, under another folder's plan card",
      cardList([account(1, key: true), account(2)], 2) == "2|1")
check("a card whose folder is not signed in lists nothing", cardList([account(1), account(2)], 3) == "none")

// MARK: 5. Signed in

print("5. Signed in — the agent is listed while ANY of its folders is")
check("the tool's own folder signed in is the verdict",
      AgentHomeAccounts.presenceVerdict(own: .plan(name: "Max"), others: [.signedOut]) == .plan(name: "Max"))
check("signed out there and in another folder, the agent is still signed in",
      AgentHomeAccounts.presenceVerdict(own: .signedOut, others: [.unknown, .apiKey]) == .apiKey)
check("signed out everywhere reads as the tool's own folder reads",
      AgentHomeAccounts.presenceVerdict(own: .signedOut, others: [.signedOut]) == .signedOut
          && AgentHomeAccounts.presenceVerdict(own: nil, others: [.unknown]) == nil)

print("5b. A folder's files caught mid-write sign nobody out")
let onPlan = PlanAccountKind.plan(name: "Max")
func settle(_ previous: PlanAccountKind?, _ reading: PlanAccountKind, _ fingerprint: String,
            _ pending: String?) -> String {
    let step = AgentHomeAccounts.settled(previous: previous, reading: reading, fingerprint: fingerprint,
                                         pending: pending)
    return "\(step.kind.storageValue)/\(step.pending ?? "-")"
}
check("a read that could not tell keeps the last answer", settle(onPlan, .unknown, "?", nil) == "plan:Max/-",
      settle(onPlan, .unknown, "?", nil))
check("a sign-out is held on its first reading", settle(onPlan, .signedOut, "out", nil) == "plan:Max/out",
      settle(onPlan, .signedOut, "out", nil))
check("…and taken on the second, the same reading", settle(onPlan, .signedOut, "out", "out") == "signedOut/-")
check("…a different sign-out reading waits for its own second",
      settle(.apiKey, .signedOut, "out2", "out") == "apiKey/out2")
check("an unreadable read between two sign-out readings starts the count again",
      settle(onPlan, .unknown, "?", "out") == "plan:Max/-")
check("a folder not signed in takes what it reads at once: a sign-in costs no tick",
      settle(.signedOut, onPlan, "in", nil) == "plan:Max/-" && settle(nil, .signedOut, "out", nil) == "signedOut/-"
          && settle(.unknown, .unknown, "?", nil) == "unknown/-")
check("one signed-in kind replaces another at once", settle(.apiKey, onPlan, "p", nil) == "plan:Max/-")

// MARK: 6. A scheduled task names its account

print("6. A scheduled task's account — `account: ~/.codex-2`, and only for such a folder")
var def = ScheduledTaskDefinition(name: "nightly", description: "Nightly")
def.agent = "codex"
def.prompt = "Summarize the day."
check("a task on the tool's own folder writes no account line", !def.fileContents().contains("account:"))
def.homeIndex = 2
let text = def.fileContents()
let ownFolder = AgentHome(agentKey: "codex", index: 2).folder()?.lastPathComponent ?? ""
check("a task on another account writes its folder", text.contains("account: ~/" + ownFolder) && ownFolder == ".codex-2",
      text)
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agenthomes-\(UUID().uuidString)")
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let file = dir.appendingPathComponent("SKILL.md")
try? text.write(to: file, atomically: true, encoding: .utf8)
check("…and reads it back as that account",
      ScheduledTaskDefinition.read(name: "nightly", skillFile: file)?.homeIndex == 2)
// Removed here, once read: the program ends through `exit`, which runs no `defer`.
try? FileManager.default.removeItem(at: dir)
check("the value may be the folder's number alone",
      ScheduledTaskDefinition.homeIndex(account: " 3 ", agent: "codex") == 3
          && ScheduledTaskDefinition.homeIndex(account: "1", agent: "codex") == 1)
check("another tool's folder is no account of this one",
      ScheduledTaskDefinition.homeIndex(account: "~/.claude-2", agent: "codex") == 1)

// MARK: 7. The wiring

print("7. The wiring")
let manager = source("SipAI/Models/AgentManager.swift")
check("every recorded folder's sessions are scanned with the tool's own",
      manager.contains("AgentSessionScanner.scan(root:") && manager.contains("CodexSessionScanner.scan(root:")
          && manager.contains("AgentHomes.extra("))
let runner = source("SipAI/Models/AgentRunner.swift")
check("every child of a session's runner runs with its folder's variable (turns, side conversations, RPC turns)",
      runner.components(separatedBy: "home.environment()").count - 1 >= 3, "\(runner.components(separatedBy: "home.environment()").count - 1)")
check("a runner takes its folder from the session's file when none is given",
      runner.contains("AgentHome.index(ofPath:"))
let tailer = source("SipAI/Models/AgentSessionTailer.swift")
check("Claude Code's heartbeats are read in every folder", tailer.contains("claudeHeartbeats"))
let scheduler = source("SipAI/Models/ScheduledTaskScheduler.swift")
check("a run on a folder SipAI no longer records is refused with words",
      scheduler.contains("is not set up in SipAI") && scheduler.contains("draft.homeIndex = def.homeIndex"))
let drafts = source("SipAI/Models/AgentManager+Accounts.swift")
check("a new session never starts on a folder known to be signed out",
      drafts.contains("== .signedOut") && drafts.contains("signedIn(key).first"))
check("…by the one rule, a scheduled run keeping the account its task names",
      drafts.contains("AgentHome.startIndex(") && drafts.contains("keepsPick: draft.scheduledRun != nil"))
let sessionView = source("SipAI/Views/Chat/AgentSessionView.swift")
check("a first message edited into a new session starts on its session's account",
      body(of: "private func startBranchAsNewSession(", in: sessionView).contains("draft.homeIndex = pageHomeIndex"))
check("a new session whose first message has gone is on its runner's account",
      source("SipAI/Views/Chat/AgentSessionView+Accounts.swift")
          .contains("agents.cachedRunner(forDraft: draft)?.home.index ?? agents.draftHomeIndex(draft)"))
check("a folder's sign-in is read through the two-reading rule",
      body(of: "    private func absorb(", in: source("SipAI/Models/AgentHomeAccounts.swift"), lines: 30)
          .contains("let step = Self.settled("))
let pane = source("SipAI/Views/Settings/AgentGuidePane.swift")
let actions = source("SipAI/Models/AgentGuideActions+Accounts.swift")
check("a folder SipAI made for a sign-in that did not finish is taken again",
      pane.contains("agentUnfinishedAccountHomes(for: key)")
          && actions.contains("setAgentAccountHome(index, unfinished: true")
          && actions.contains("setAgentAccountHome(index, unfinished: false"))
check("…and never a folder that holds something SipAI did not put there",
      pane.contains("contentsOfDirectory(atPath: folder.path)") && pane.contains("if contents.isEmpty { return next }"))
check("the folder is made readable by the user alone", actions.contains("[.posixPermissions: 0o700]"))
check("an account removed in SipAI leaves its folder to the next sign-in, so it can be added again",
      body(of: "func removeAccount(_ account: AgentAccount)", in: actions, lines: 12)
          .contains("config?.setAgentAccountHome(account.home, unfinished: true, for: account.agentKey)"))
check("the tool's own folder, signed in again, is no 'one more account'", pane.contains("addingAccount = index >= 2"))
let composer = source("SipAI/Views/Chat/AgentComposer+Accounts.swift")
check("an existing session's Account chip only names its account",
      composer.contains("var accountChipIsReadout: Bool { !isKimi && !accountHomeEditable }"))
let usagePane = source("SipAI/Views/Settings/UsagePane.swift")
check("Settings → Usage keeps the tool's own Codex account's resets and history beside another account",
      usagePane.contains("if card.agentKey == \"codex\", entry.account.home == 1 {")
          && usagePane.contains("codexDetail(card)"))
check("…and words a key's line by its own folder: a cloud provider's console, no page for another host",
      usagePane.contains("claudeCloudProvider: cloud,") && usagePane.contains("claudeBaseURL: route.baseURL")
          && usagePane.contains("Self.apiKeySentence(cloud: cloud != nil, hasPage: page != nil)")
          && usagePane.contains("for home in AgentHomes.extra(\"claude_code\")"))
let usageModel = source("SipAI/Models/PlanUsage.swift")
check("the usage icon shows while there is any card — a plan in another account's folder alone included",
      body(of: "    func rebuildCards() {", in: usageModel, lines: 20).contains("let icon = !next.isEmpty")
          && manager.contains("UsageMonitor.shared.rebuildCards()"))
check("…and a read of another folder alone stamps the window", usageModel.contains("if !probed.isEmpty || readHomes {"))
check("the usage window's cards take their accounts from the one rule",
      source("SipAI/Models/AgentAccountDetails.swift")
          .contains("AgentAccounts.folderCardAccounts(signedIn: signedIn, home: home)"))
let config = source("SipAI/Models/ConfigManager+AgentAccounts.swift")
let removal = body(of: "func removeAgentAccountHome(", in: config, lines: 16)
check("removing a folder resets a new session's pick of it — asked while the folder is still recorded",
      (removal.range(of: "let wasDraftPick = agentDraftAccountHome(for: agentKey) == index")?.lowerBound)
          .flatMap { asked in removal.range(of: "raw[Self.accountHomesKey] = map").map { asked < $0.lowerBound } }
          ?? false)
check("the e-mail stays in memory: the folders' record holds no e-mail",
      !config.lowercased().contains("email") && !config.lowercased().contains("e-mail"))

// MARK: 8. Strings

print("8. Every sentence has a zh-Hans value")
let catalogData = (try? Data(contentsOf: URL(fileURLWithPath: root + "/SipAI/Resources/Localizable.xcstrings"))) ?? Data()
let strings = ((try? JSONSerialization.jsonObject(with: catalogData)) as? [String: Any])?["strings"] as? [String: Any] ?? [:]
func zh(_ key: String) -> String? {
    let entry = strings[key] as? [String: Any]
    let unit = ((entry?["localizations"] as? [String: Any])?["zh-Hans"] as? [String: Any])?["stringUnit"]
        as? [String: Any]
    return unit?["state"] as? String == "translated" ? unit?["value"] as? String : nil
}
for key in [
    "%@ signs this account out in its folder. Its sessions stay on this Mac, and your other accounts stay signed in.",
    "Account: %@",
    "Not signed in",
    "Remove “%@” from SipAI?",
    "SipAI stops listing this account and its sessions. Its folder, ~/%@, stays on this Mac as it is, sessions and all.",
    "The account this task runs on (~/%@) is not set up in SipAI. Add it again in Settings → Agent Initialization, or pick another account for the task.",
    "This account gets a folder of its own, ~/%@. The account you're signed in to now stays as it is.",
    "This session stays on the account it started on.",
] {
    check("zh-Hans: \(key.prefix(60))", zh(key) != nil)
}
let faq = strings.keys.first { $0.hasPrefix("%@ and %@ keep one sign-in per folder") }
check("Help 26 names both folder tools and has a zh-Hans value with all eleven names",
      faq.flatMap(zh).map { value in (1...11).allSatisfy { value.contains("%\($0)$@") } } ?? false)

print("\n\(passed)/\(passed + failed) checks passed")
exit(failed == 0 ? 0 : 1)
