// AgentGuidePane.swift
// Settings → Agent Initialization: why a command-line tool is needed, and one
// card per supported agent with its buttons (`AgentCardButtons`): Install,
// Sign In, Delete — Delete beside Sign In on a tool not signed in — plus
// the checkbox that hides it and the sheets each action asks through. Updating a
// tool is NOT here: that row lives beside the app's own update
// controls, under Settings → Updates, so this pane reads the installed
// version and makes no claim about a newer one. State comes from
// `AgentManager.presence(for:)`, `UsageMonitor.shared.accounts`,
// `AgentCLIUpdateMonitor.shared` and `AgentGuideActions.shared`; every
// sentence is made here, from catalog keys.

import SwiftUI
import AppKit

struct AgentGuidePane: View {
    @EnvironmentObject var config: ConfigManager
    @EnvironmentObject var agents: AgentManager
    @ObservedObject private var cliUpdates = AgentCLIUpdateMonitor.shared
    @ObservedObject private var actions = AgentGuideActions.shared
    @Environment(\.sipFontScale) private var fontScale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Agent Initialization", comment: "Settings pane header")
                .sipFont(14, weight: .semibold)

            intro

            Divider().opacity(0.3).padding(.vertical, 2)

            // This pane installs, signs in and out, deletes and hides.
            // Updating a tool lives with the app's own update controls,
            // so a card names the installed version and points there
            // rather than carrying a second update surface. Only once
            // there is a tool to update: with nothing installed the
            // pointer names a section the Updates pane does not draw.
            if !agents.installedAgents.isEmpty {
                Text("Updating these tools is in Settings → Updates.",
                     comment: "Agent Guide: pointer to where the agent CLI update rows live")
                    .sipFont(12)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 14) {
                ForEach(AgentManager.registry) { agent in
                    AgentGuideCard(agent: agent)
                        .environmentObject(config)
                        .environmentObject(agents)
                }
            }
            .padding(.top, 4)
        }
        // Re-reads the installed versions — which a card names — and
        // asks each installed tool who it is signed in as. The release
        // endpoints are NOT asked here: no claim on this pane rests on
        // one, and a periodic request that leaves the machine belongs
        // to the pane carrying its switch.
        .onAppear {
            actions.configure(agents: agents, config: config)
            cliUpdates.guideAppeared()
            actions.probeInstalled()
        }
    }

    /// What SipAI runs and what has to come first, how installing and
    /// signing in work, then the one rule for the sidebar. The cards
    /// below name each agent, so the intro does not.
    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            introParagraph(Text("SipAI runs each supported provider's own command-line tool on this Mac and shows its sessions in the sidebar. You must have access to a provider before you can use its tool in SipAI — some AI providers aren't available in every country or region.",
                                comment: "Agent Guide intro, first paragraph: what SipAI runs, and that access to the provider comes first"))
            introParagraph(Text("You can install a tool below or in Terminal. Either way, SipAI notices within a few seconds. Sign In opens the provider's own sign-in page. The tool keeps its own login, just as it does in Terminal.",
                                comment: "Agent Guide intro, second paragraph: installing and signing in"))
            introParagraph(Text("Only providers that are installed and signed in appear in the sidebar.",
                                comment: "Agent Guide intro, closing sentence"))
        }
    }

    private func introParagraph(_ text: Text) -> some View {
        text
            .sipFont(12)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - One agent's card

struct AgentGuideCard: View {
    let agent: AgentInfo
    @EnvironmentObject var config: ConfigManager
    @EnvironmentObject var agents: AgentManager
    @ObservedObject private var cliUpdates = AgentCLIUpdateMonitor.shared
    @ObservedObject private var actions = AgentGuideActions.shared
    @ObservedObject private var usage = UsageMonitor.shared
    @ObservedObject private var kimiCatalog = KimiCatalog.shared
    @Environment(\.sipFontScale) private var fontScale

    @State private var showingSignIn = false
    /// The sign-in sheet adds an account beside the ones the tool has
    /// (`accountOffers`), rather than signing the tool in.
    @State private var addingAccount = false
    /// Claude Code and Codex: the folder the sheet signs an account in to
    /// (`AgentHome`), another account's own; nil signs the tool's own in.
    @State private var addingHome: Int? = nil
    @ObservedObject private var homeAccounts = AgentHomeAccounts.shared
    @ObservedObject private var workspaces = CodexWorkspaceStore.shared
    @State private var showingInstall = false
    @State private var confirmingDelete = false
    @State private var confirmingSignOut = false
    @State private var showingFailure = false
    @State private var claudeCode = ""

    // Sign-in sheet state
    @State private var method: AgentSignIn.Method = .subscription
    @State private var apiKey = ""
    /// Kimi's site — the sheet's first question. nil until the user picks
    /// one or kimi answered which it would use (`AgentGuideActions
    /// .kimiRegion`); Continue waits for it.
    @State private var kimiSite: KimiSite? = nil
    @State private var kimiProviderId = AgentSignIn.kimiKeyProviders[0].id
    /// The key provider's models, as kimi's own catalog lists them — nil
    /// while they are read — and the one the key starts on. No model is
    /// chosen for the user: Continue waits for a pick.
    @State private var kimiModels: KimiKeyModels? = nil
    @State private var kimiModel: String? = nil
    /// Bumped by Try again, so the listing runs once more.
    @State private var kimiModelsAttempt = 0

    private var key: String { agent.key }

    /// No user-visible sentence names an agent outright.
    private var label: String {
        config.agentLabel(for: agent.key, defaultName: agent.name)
    }

    private var presence: AgentPresence { agents.presence(for: key) }
    private var progress: AgentGuideActions.Progress? { actions.progress[key] }
    /// One of this card's three sheets is up. They hang off the main
    /// window, so the notices beside the logo are told: one waits to
    /// start while a sheet covers it (`SidebarNotices.sheetCoversLockup`).
    /// One sheet is up at a time app-wide (a sheet is modal to its
    /// window), so a plain report per card cannot clobber another's.
    private var sheetUp: Bool {
        showingSignIn || showingInstall || actions.browserStep?.agentKey == key
    }
    private var isBusy: Bool { progress != nil || cliUpdates.updateInFlight(key) }
    private var isHidden: Bool { presence == .hiddenByUser }
    private var isSignedIn: Bool { presence == .listed || presence == .hiddenByUser }

    /// A turn in flight for this agent, ours or another terminal's —
    /// the test the Update button already makes. Delete and Sign out
    /// wait for it; Install and Sign In never do.
    private var hasRunningTurn: Bool {
        if agents.runners.values.contains(where: {
            $0.agentKey == agent.key && $0.status.isRunning
        }) { return true }
        return agents.externalInFlightSessions.contains { id in
            agents.sessions.first(where: { $0.id == id })?.agentKey == agent.key
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if isSignedIn {
                    Toggle(isOn: Binding(
                        get: { !isHidden },
                        set: { agents.setHidden(!$0, for: key) }
                    )) { EmptyView() }
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .help(String(localized: "Show \(label) in SipAI. Unticked, it stays installed and signed in on this Mac, but its sessions leave the sidebar and search, its scheduled tasks stop running, and nothing about it is shown or checked until you tick it again.",
                                 comment: "Agent Guide: hover on the show/hide checkbox; placeholder is the agent's name"))
                } else {
                    // Keeps the label column aligned with ticked rows.
                    Color.clear.frame(width: 14, height: 14)
                }

                Text(verbatim: label)
                    .sipFont(13, weight: .medium)
                    .frame(width: 130 * SipFont.ratio(fontScale), alignment: .leading)

                Text(verbatim: cliUpdates.installed[key]?.text ?? "")
                    .monospacedDigit()
                    .sipFont(13)
                    .foregroundStyle(.secondary)
                    .frame(width: 78 * SipFont.ratio(fontScale), alignment: .leading)

                Spacer(minLength: 8)

                cardButtons
            }

            secondLine

            // One Codex account's workspaces, where its login has two or more;
            // with two or more accounts each row draws its own.
            if key == "codex", isSignedIn, accounts.count < 2,
               let line = CodexWorkspaces.line(workspaces.byHome[AgentHome.own(key).id] ?? [], agentLabel: label) {
                Text(verbatim: line)
                    .sipFont(12)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if accounts.count > 1, isSignedIn {
                AgentGuideAccountList(
                    agentKey: key,
                    accounts: accounts,
                    label: label,
                    signOutDisabled: isBusy || hasRunningTurn,
                    signOutHelp: hasRunningTurn
                        ? String(localized: "Finish the running turn before signing out.",
                                 comment: "Agent Guide: why Sign out is disabled")
                        : "",
                    onSignIn: { beginSigningIn(home: $0.home) })
            }

            if addsAccount, progress == nil {
                moreAccountLink
            }

            if let failure = actions.failures[key], !failure.isEmpty {
                failureView(failure)
            }
        }
        .opacity(isHidden ? 0.55 : 1)
        .onAppear { reloadAccounts() }
        // An action ending — a sign-in, a sign-out, an account added —
        // and a verdict moving both change what the tool holds.
        .onChange(of: progress == nil) { _, idle in if idle { reloadAccounts() } }
        .onChange(of: usage.accounts[key]) { _, _ in reloadAccounts() }
        .sheet(isPresented: $showingSignIn) {
            signInSheet
        }
        .sheet(isPresented: $showingInstall) {
            installSheet
        }
        .sheet(item: browserStepBinding) { step in
            browserSheet(step)
        }
        .onChange(of: sheetUp) { _, up in SidebarNotices.shared.setSheetPresented(up) }
        // Torn down with a sheet up — a notification click closes
        // Settings underneath it — the sheet goes with the card, and so
        // must the report, or every later line waits on a sheet that is
        // gone.
        .onDisappear { if sheetUp { SidebarNotices.shared.setSheetPresented(false) } }
        .alert(String(localized: "Delete \(label) from this Mac?",
                      comment: "Agent Guide: title of the delete confirmation; placeholder is the agent's name"),
               isPresented: $confirmingDelete) {
            Button(role: .destructive) {
                if let plan = deletePlan { actions.delete(agentKey: key, plan: plan) }
            } label: {
                Text("Delete", comment: "Confirm deleting a custom session group")
            }
            Button(role: .cancel) { } label: {
                Text("Cancel", comment: "Dismiss the delete-group confirmation")
            }
        } message: {
            Text(verbatim: deleteSentence)
        }
        .alert(String(localized: "Sign out of \(label) on this Mac?",
                      comment: "Agent Guide: title of the sign-out confirmation; placeholder is the agent's name"),
               isPresented: $confirmingSignOut) {
            Button(role: .destructive) {
                actions.signOut(agentKey: key)
            } label: {
                Text("Sign out", comment: "Agent Guide: sign-out link and confirm button")
            }
            Button(role: .cancel) { } label: {
                Text("Cancel", comment: "Dismiss the delete-group confirmation")
            }
        } message: {
            Text(signOutSentence)
        }
    }

    // MARK: Line 1 — the buttons

    @ViewBuilder
    private var cardButtons: some View {
        if let progress {
            Button {
                cancel(progress)
            } label: {
                Text("Cancel", comment: "Updates pane: stop the running CLI updater")
            }
            .sipFont(12)
            .disabled(progress.phase == .probing || progress.phase == .signingOut)
        } else {
            let canInstall = AgentInstallRoute.route(agentKey: key) != nil
            let canSignIn = !AgentSignIn.routes(agentKey: key).isEmpty
            let buttons = AgentCardButtons.buttons(
                presence: presence, canInstall: canInstall, canDelete: deletePlan != nil, canSignIn: canSignIn)
            HStack(spacing: 8) {
                ForEach(buttons, id: \.self) { kind in
                    switch kind {
                    case .install: installButton
                    case .signIn: signInButton
                    case .delete: deleteButton
                    }
                }
            }
        }
    }

    private var installButton: some View {
        Button {
            showingInstall = true
        } label: {
            Text("Install", comment: "Agent Guide: install the agent's command-line tool")
        }
        .sipFont(12)
        .disabled(isBusy)
    }

    private var signInButton: some View {
        Button {
            addingAccount = false
            addingHome = nil
            method = AgentSignIn.routes(agentKey: key).first?.method ?? .subscription
            apiKey = ""
            if key == "kimi" {
                // What kimi itself would use (`KimiSite`). Nothing when
                // kimi did not answer — the user picks.
                selectKimiSite(KimiSite(region: actions.kimiRegion))
            }
            showingSignIn = true
        } label: {
            Text("Sign In", comment: "Agent Guide: sign the agent's command-line tool in")
        }
        .sipFont(12)
        .disabled(isBusy)
    }

    /// Waits for a running turn: a tool removed under a running child
    /// breaks its next call. A tool that reads as signed out may still be
    /// running a turn in Terminal under a login SipAI cannot see.
    private var deleteButton: some View {
        Button {
            confirmingDelete = true
        } label: {
            Text("Delete", comment: "Confirm deleting a custom session group")
        }
        .sipFont(12)
        .disabled(isBusy || hasRunningTurn)
        .help(hasRunningTurn
              ? String(localized: "Finish the running turn before removing this tool.",
                       comment: "Agent Guide: why Delete is disabled")
              : "")
    }

    private func cancel(_ progress: AgentGuideActions.Progress) {
        switch progress.phase {
        case .awaitingBrowserConfirmation, .waitingForBrowser, .signingIn:
            actions.cancelSignIn(agentKey: key)
        case .lookingUpVersion, .downloading, .installing, .deleting:
            actions.cancelInstall(agentKey: key)
        case .probing, .signingOut:
            break
        }
    }

    // MARK: Line 2 — status or progress

    @ViewBuilder
    private var secondLine: some View {
        HStack(spacing: 6) {
            if let progress {
                ProgressView().controlSize(.small)
                Text(verbatim: progressSentence(progress))
                    .sipFont(12)
                    .foregroundStyle(.secondary)
                if key == "claude_code", progress.phase == .waitingForBrowser {
                    // Claude prints "Paste code here if prompted": the
                    // field is the answer to that prompt, and nothing
                    // else.
                    TextField(String(localized: "Code from the page, if it shows one",
                                     comment: "Agent Guide: placeholder of the field for claude's pasted sign-in code"),
                              text: $claudeCode)
                        .textFieldStyle(.roundedBorder)
                        .sipFont(12)
                        .frame(width: 220)
                        .onSubmit {
                            actions.submitClaudeCode(claudeCode)
                            claudeCode = ""
                        }
                }
            } else {
                Text(verbatim: statusSentence)
                    .sipFont(12)
                    .foregroundStyle(.secondary)
                // Signing out is a route of the tool's own, as signing in is.
                // With two or more accounts each signs out on its own row.
                if isSignedIn, hasSignInRoute, accounts.count < 2 {
                    LinkButton(title: String(localized: "Sign out", comment: "Agent Guide: sign-out link and confirm button"),
                               size: 12) {
                        confirmingSignOut = true
                    }
                    .disabled(isBusy || hasRunningTurn)
                    .help(hasRunningTurn
                          ? String(localized: "Finish the running turn before signing out.",
                                   comment: "Agent Guide: why Sign out is disabled")
                          : "")
                }
                if let line = noRouteLine {
                    Text(verbatim: line)
                        .sipFont(11)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }
                if case .unknown(let path) = installSource, presence != .notInstalled {
                    Text(String(localized: "Installed somewhere SipAI does not manage (\(path)). Remove it the way it was installed.",
                                comment: "Agent Guide: the install source could not be detected, so no Delete is offered; placeholder is the binary's path"))
                        .sipFont(11)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 24)
    }

    private var statusSentence: String {
        switch presence {
        case .notInstalled:
            return String(localized: "Not installed", comment: "Agent Guide status line")
        case .pending:
            return String(localized: "Checking…", comment: "Agent Guide status line while the first account read is in flight")
        case .notSignedIn:
            return String(localized: "Installed · not signed in", comment: "Agent Guide status line")
        case .listed, .hiddenByUser:
            let signedIn = accounts.filter(\.signedIn).count
            if signedIn > 1 {
                return String(localized: "Signed in — \(signedIn) accounts",
                              comment: "Agent Guide status line for a tool signed in on two or more accounts, listed under it; placeholder is how many")
            }
            guard let accountDescription else {
                return String(localized: "Signed in",
                              comment: "Agent Guide status line for a tool that says it is signed in but not on which account")
            }
            return String(localized: "Signed in — \(accountDescription)",
                          comment: "Agent Guide status line; placeholder describes the account (a plan name, or API key)")
        }
    }

    /// Whether SipAI has a way to sign this tool in (`AgentSignIn.routes`) —
    /// and so to sign it out.
    private var hasSignInRoute: Bool { !AgentSignIn.routes(agentKey: key).isEmpty }

    /// Where the card has no button for what the tool needs, what to do
    /// instead: install it with its maker's own installer, or sign in where
    /// the tool itself asks — its first run in Terminal.
    private var noRouteLine: String? {
        switch presence {
        case .notInstalled where AgentInstallRoute.route(agentKey: key) == nil:
            return String(localized: "Install it with \(vendorName)’s own installer, and SipAI finds it here.",
                          comment: "Agent Guide: under a tool SipAI cannot install itself; placeholder is the vendor, e.g. Google")
        case .notSignedIn where !hasSignInRoute:
            return String(localized: "To sign in, run \(agent.cmd) in Terminal, then come back.",
                          comment: "Agent Guide: under a tool SipAI cannot sign in itself; placeholder is the tool's command, e.g. agy")
        default:
            return nil
        }
    }

    /// The account, in the words the usage window already uses:
    /// "%@ plan" / "Subscription" for claude, "ChatGPT %@" for codex,
    /// "Membership" for kimi, "API key" for a key — and for kimi, which
    /// site or platform it is signed in on (`kimiAccountSite`): kimi.com
    /// and kimi.ai are separate services.
    /// nil for a tool that says it is signed in and not on which account:
    /// agy answers whether it is, and nothing more (`AntigravityAccount`).
    private var accountDescription: String? {
        if key == "agy" { return nil }
        let kind = actions.probed[key] ?? usage.accounts[key] ?? .unknown
        switch kind {
        case .apiKey:
            if key == "claude_code" {
                // A Console login and a key from the environment or a
                // settings `apiKeyHelper` both bill per token, and the
                // verdict does not tell them apart (`auth status`
                // reports both as an API key in force).
                return String(localized: "API billing — Anthropic Console or an API key",
                              comment: "Agent Guide: claude runs on an API-billed account — a Console login, or an API key from its environment or settings")
            }
            if key == "kimi", let platform = actions.kimiAccountSite {
                if actions.kimiAccountKeyProvider?.isKimiCodeKey == true {
                    return String(localized: "Kimi Code key (\(platform))",
                                  comment: "Agent Guide: kimi runs on a Kimi Code Console key; placeholder is the site")
                }
                return String(localized: "API key (\(platform))",
                              comment: "Agent Guide: kimi runs on an API key; placeholder is the platform the key is from, e.g. platform.moonshot.cn")
            }
            return String(localized: "API key", comment: "Agent Guide: the tool runs on an API key")
        case .plan(let name):
            switch key {
            case "codex":
                if let name { return String(localized: "ChatGPT \(name)", comment: "Plan-usage card subtitle for a codex plan; placeholder is the plan type") }
                return String(localized: "Subscription", comment: "Plan-usage card subtitle when the plan has no tier name")
            case "kimi":
                // The membership's name is kimi's own (`KimiMembership`),
                // shown as kimi gives it.
                switch (name, actions.kimiAccountSite) {
                case let (name?, site?):
                    return String(
                        localized: "Membership · \(name) (\(site))",
                        comment: "Agent Guide: a Kimi membership; placeholders are Kimi's name for it and the site")
                case let (name?, nil):
                    return String(
                        localized: "Membership · \(name)",
                        comment: "Plan-usage card subtitle for a Kimi membership; placeholder is Kimi's name for it")
                case let (nil, site?):
                    return String(localized: "Membership (\(site))",
                                  comment: "Agent Guide: a Kimi Code membership; placeholder is the site it is signed in on, kimi.com or kimi.ai")
                case (nil, nil):
                    return String(localized: "Membership",
                                  comment: "Plan-usage card subtitle for a Kimi Code membership")
                }
            default:
                if let name { return String(localized: "\(name) plan", comment: "Plan-usage card subtitle; placeholder is the plan tier") }
                return String(localized: "Subscription", comment: "Plan-usage card subtitle when the plan has no tier name")
            }
        case .signedOut, .unknown:
            return String(localized: "Subscription", comment: "Plan-usage card subtitle when the plan has no tier name")
        }
    }

    private func progressSentence(_ progress: AgentGuideActions.Progress) -> String {
        switch progress.phase {
        case .probing:
            return String(localized: "Checking…", comment: "Agent Guide status line while the first account read is in flight")
        case .lookingUpVersion:
            return String(localized: "Looking up the latest version…", comment: "Agent Guide progress: fetching the version to install")
        case .downloading:
            switch key {
            case "codex":
                return String(localized: "Downloading OpenAI's release package…", comment: "Agent Guide progress: codex's package is downloading")
            default:
                return String(localized: "Downloading \(vendorName)'s installer…",
                              comment: "Agent Guide progress: the vendor's installer script is downloading; placeholder is the vendor")
            }
        case .installing:
            return String(localized: "Installing…", comment: "Agent Guide progress: the installer is running")
        case .awaitingBrowserConfirmation:
            guard let host = progress.detail else {
                return String(localized: "Ready to open \(label)'s own sign-in page…",
                              comment: "Agent Guide progress: the tool's own page opens first; placeholder is its name")
            }
            return String(localized: "Ready to open \(host)…",
                          comment: "Agent Guide progress: the browser notice is up; placeholder is the host")
        case .waitingForBrowser:
            return String(localized: "Waiting for you to finish signing in in the browser…", comment: "Agent Guide progress: a browser sign-in is open")
        case .signingIn:
            return String(localized: "Signing in…", comment: "Agent Guide progress: a key sign-in is running")
        case .signingOut:
            return String(localized: "Signing out…", comment: "Agent Guide progress: the tool's sign-out is running")
        case .deleting:
            return String(localized: "Removing…", comment: "Agent Guide progress: the tool is being removed")
        }
    }

    /// The vendor a sentence names — a company, not the agent label.
    private var vendorName: String {
        switch key {
        case "claude_code": return "Anthropic"
        case "codex": return "OpenAI"
        case "kimi": return "Moonshot"
        case "agy": return "Google"
        default: return label
        }
    }

    private func failureView(_ failure: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Did not complete", comment: "Agent Guide: an install, sign-in, sign-out or delete did not achieve its result")
                    .sipFont(12)
                    .foregroundStyle(.orange)
                Button {
                    showingFailure.toggle()
                } label: {
                    Text("Details", comment: "Updates pane: show the updater's own output")
                }
                .sipFont(12)
            }
            if showingFailure {
                Text(verbatim: failure)
                    .sipFont(11, design: .monospaced)
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.secondary.opacity(0.10))
                    )
            }
        }
        .padding(.leading, 24)
    }

    // MARK: Install source and the delete plan

    private var installSource: AgentInstallSource? {
        AgentInstallSource.current(agentKey: key)
    }

    private var deletePlan: [AgentDeletePlan.Step]? {
        guard let source = installSource else { return nil }
        return AgentDeletePlan.make(agentKey: key, source: source,
                                    home: FileManager.default.homeDirectoryForCurrentUser.path)
    }

    /// The delete alert: the consequence, with the DETECTED route in
    /// the middle clause.
    private var deleteSentence: String {
        let route: String
        switch installSource {
        case .native(let directory)?:
            if key == "kimi" {
                route = String(localized: "the install under \(directory)/bin",
                               comment: "Agent Guide delete clause: kimi's native layout; placeholder is the install directory")
            } else if key == "agy" {
                route = String(localized: "the program \(directory)/agy, the copies its own updates left beside it, and SipAI's Chat only plugin if you added it",
                               comment: "Agent Guide delete clause: the Antigravity CLI's program, the old copies its updater keeps, and the plugin SipAI adds to it for Chat only; placeholder is its folder")
            } else {
                route = String(localized: "the native install under ~/.local/bin and \(directory)",
                               comment: "Agent Guide delete clause: claude's native layout; placeholder is the versions directory")
            }
        case .sipai(let directory)?:
            route = String(localized: "the copy SipAI installed under \(directory)",
                           comment: "Agent Guide delete clause: a codex SipAI installed; placeholder is its directory")
        case .npm(let prefix, let package)?:
            route = String(localized: "the npm package \(package) under \(prefix)",
                           comment: "Agent Guide delete clause: an npm global install; placeholders are the package and the prefix")
        case .brew(_, let cask)?:
            route = String(localized: "the Homebrew package \(cask)",
                           comment: "Agent Guide delete clause: a Homebrew cask or formula; placeholder is the package name")
        case .brewFormula(_, let formula)?:
            route = String(localized: "the Homebrew package \(formula)",
                           comment: "Agent Guide delete clause: a Homebrew cask or formula; placeholder is the package name")
        default:
            route = ""
        }
        let store: String
        switch key {
        case "claude_code": store = "~/.claude"
        case "codex": store = "~/.codex"
        case "kimi": store = "~/.kimi-code"
        case "agy":
            store = "~/.gemini/antigravity-cli"
            // Its sign-in lives in the Mac's keychain, not in that folder.
            if isSignedIn {
                return String(localized: "This removes the \(label) command-line tool, the same as uninstalling it in Terminal — here, \(route). Its sessions and settings stay in \(store), its sign-in in your Mac's keychain, and both are back the moment you reinstall. Nothing else on your Mac is changed.",
                              comment: "Agent Guide: body of the delete confirmation for the Antigravity CLI, signed in; placeholders are the agent's name, the detected install route, and the tool's own data folder")
            }
        default:
            // A tool whose data folder SipAI does not know: nothing is
            // promised about where its sessions stay.
            return String(localized: "This removes the \(label) command-line tool, the same as uninstalling it in Terminal — here, \(route). Nothing else on your Mac is changed.",
                          comment: "Agent Guide: body of the delete confirmation for a tool whose data folder SipAI does not know; placeholders are the agent's name and the detected install route")
        }
        if isSignedIn {
            return String(localized: "This removes the \(label) command-line tool, the same as uninstalling it in Terminal — here, \(route). Its sessions, settings and sign-in stay in \(store) and are back the moment you reinstall. Nothing else on your Mac is changed.",
                          comment: "Agent Guide: body of the delete confirmation; placeholders are the agent's name, the detected install route, and the tool's own data folder")
        }
        return String(localized: "This removes the \(label) command-line tool, the same as uninstalling it in Terminal — here, \(route). Its sessions and settings stay in \(store) and are back the moment you reinstall. Nothing else on your Mac is changed.",
                      comment: "Agent Guide: body of the delete confirmation for a tool that is not signed in; placeholders are the agent's name, the detected install route, and the tool's own data folder")
    }

    private var signOutSentence: String {
        if key == "kimi", let kind = usage.accounts[key], kind == .apiKey {
            return String(localized: "Its sessions stay on disk; its section leaves the sidebar until you sign in again. Every API-key provider is removed from kimi's config.toml through kimi's own command, with the model aliases that referenced them.",
                          comment: "Agent Guide: body of the sign-out confirmation for a key-based kimi")
        }
        return String(localized: "Its sessions stay on disk; its section leaves the sidebar until you sign in again.",
                      comment: "Agent Guide: body of the sign-out confirmation")
    }

    // MARK: Sheets

    private var browserStepBinding: Binding<AgentGuideActions.BrowserStep?> {
        Binding(
            get: { actions.browserStep?.agentKey == key ? actions.browserStep : nil },
            set: { if $0 == nil, actions.browserStep?.agentKey == key { actions.cancelBrowser() } }
        )
    }

    /// Sheet 1: how to sign in. For kimi the SITE comes first: kimi.com
    /// and kimi.ai are separate services, and both the membership route
    /// (which site's device page opens) and the key route (which
    /// platform issued the key) depend on it.
    private var signInSheet: some View {
        let routes = sheetRoutes
        return VStack(alignment: .leading, spacing: 14) {
            Text(addingAccount
                 ? String(localized: "Sign in one more \(label) account",
                          comment: "Agent Guide: title of the sign-in sheet that adds an account beside the ones the tool is signed in on; placeholder is the agent's name")
                 : String(localized: "Sign in to \(label)",
                          comment: "Agent Guide: title of the sign-in method sheet; placeholder is the agent's name"))
                .sipFont(15, weight: .semibold)

            if asksKimiSite {
                kimiSiteQuestion
            }

            if let folder = addingFolderName {
                Text(String(localized: "This account gets a folder of its own, ~/\(folder). The account you're signed in to now stays as it is.",
                            comment: "Agent Guide: on the sheet that signs another Claude Code or Codex account in; placeholder is its folder's name, e.g. .codex-2"))
                    .sipFont(12)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if AgentSignIn.routes(agentKey: key).count == 1, let only = routes.first {
                // One way: said, not asked.
                Text(verbatim: methodDescription(only))
                    .sipFont(13)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("How do you want to sign in?", comment: "Agent Guide: question on the sign-in method sheet")
                    .sipFont(13)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(routes, id: \.method) { route in
                        methodRow(route)
                    }
                }
            }

            if method == .apiKey {
                if key == "kimi", kimiKeyFieldsShown {
                    // Only the chosen site's providers: a key works only
                    // on the platform that issued it — and, adding an
                    // account, only a platform kimi holds no key for yet.
                    Picker(selection: $kimiProviderId) {
                        ForEach(sheetKeyProviders) { provider in
                            Text(verbatim: "\(provider.name) — \(provider.platform)").tag(provider.id)
                        }
                    } label: {
                        Text("Provider", comment: "Agent Guide: picker of the kimi key-based provider")
                            .sipFont(12)
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 420, alignment: .leading)
                }
                SecureField(String(localized: "Paste the key",
                                   comment: "Agent Guide: placeholder of the API key field"),
                            text: $apiKey)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 420)
                if key == "kimi", kimiKeyFieldsShown {
                    kimiModelPicker
                    if addingAccount, kimiCatalog.defaultModel != nil {
                        Text(String(localized: "\(label) keeps its default model. In SipAI this account starts on the model you pick here.",
                                    comment: "Agent Guide: under the model picker when a Kimi key is added beside another account; placeholder is the agent's name"))
                            .sipFont(12)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Only where the membership is a choice on this sheet.
                    if asksKimiSite {
                        Text("A Kimi Code Console key belongs to your membership. Choose Kimi Code membership above.",
                             comment: "Agent Guide: under the Kimi key fields; a Console key draws on the membership")
                            .sipFont(12)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack {
                Spacer()
                Button {
                    showingSignIn = false
                } label: {
                    Text("Cancel", comment: "Dismiss the delete-group confirmation")
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    showingSignIn = false
                    actions.signIn(
                        agentKey: key, method: method, apiKey: apiKey, region: (kimiSite ?? .mainlandCN).rawValue,
                        kimiProviderId: kimiProviderId, kimiModel: kimiModel ?? "", homeIndex: addingHome ?? 1)
                    apiKey = ""
                } label: {
                    Text("Continue", comment: "Onboarding/setup: advance to the next step")
                }
                .keyboardShortcut(.defaultAction)
                .disabled((method == .apiKey && apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                          || (asksKimiSite && kimiSite == nil)
                          || (key == "kimi" && method == .apiKey && kimiModel == nil)
                          || !routes.contains { $0.method == method }
                          || (key == "kimi" && method == .apiKey
                              && !sheetKeyProviders.contains { $0.id == kimiProviderId }))
            }
        }
        .padding(20)
        .frame(width: 520)
        .controlSize(SipFont.controlSize(fontScale))
    }

    private func methodRow(_ route: AgentSignIn.Route) -> some View {
        radioRow(text: methodDescription(route), selected: method == route.method) {
            method = route.method
        }
    }

    /// The model a kimi key starts on: kimi's own catalog list for the
    /// provider, read when the provider is picked, and a pick the user
    /// makes — kimi's own key login asks the same. The catalog is
    /// models.dev's, the same for every account in an order that is no
    /// ranking, so its first entry is never taken for the user.
    private var kimiModelPicker: some View {
        Group {
            switch kimiModels {
            case nil:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Reading the models…",
                         comment: "Agent Guide: kimi's catalog list of a key provider's models is being read")
                        .sipFont(12)
                        .foregroundStyle(.secondary)
                }
            case .listed(let ids)?:
                Picker(selection: $kimiModel) {
                    Text("Choose a model",
                         comment: "Agent Guide: the kimi key's model picker before a model is picked")
                        .tag(String?.none)
                    ForEach(ids, id: \.self) { id in
                        Text(verbatim: id).tag(String?.some(id))
                    }
                } label: {
                    Text("Model", comment: "Agent Guide: caption of the kimi key's model picker")
                        .sipFont(12)
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 420, alignment: .leading)
            case .failed(let why)?:
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: why)
                        .sipFont(12)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    LinkButton(title: String(localized: "Try again",
                                             comment: "Agent Guide: read the kimi key provider's models again"),
                               size: 12) {
                        kimiModelsAttempt += 1
                    }
                }
            }
        }
        // A listing begun for a provider since replaced must not land on
        // the picker of the one picked after it.
        .task(id: "\(kimiProviderId)|\(kimiModelsAttempt)") {
            let provider = kimiProviderId
            kimiModels = nil
            kimiModel = nil
            let listed = await actions.kimiKeyModels(providerId: provider)
            guard !Task.isCancelled, provider == kimiProviderId else { return }
            kimiModels = listed
        }
    }

    /// One choice of a sheet's question — a sign-in method, a kimi site.
    private func radioRow(text: String, selected: Bool,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .sipFont(13)
                    .foregroundStyle(selected ? SipDesign.blue : Color.secondary)
                Text(verbatim: text)
                    .sipFont(12)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Kimi's site, asked first on the sign-in sheet: the question, the
    /// two sites, and why it matters. Install does not ask — see
    /// `AgentInstallRoute.route`.
    private var kimiSiteQuestion: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Which site is your account or key from?",
                 comment: "Agent Guide: the first question on the Kimi Code sign-in sheet")
                .sipFont(13)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(KimiSite.allCases) { site in
                    radioRow(text: kimiSiteLabel(site), selected: kimiSite == site) {
                        selectKimiSite(site)
                    }
                }
            }
            Text("kimi.com and kimi.ai are separate services — pick the one you signed up on.",
                 comment: "Agent Guide: under the Kimi Code site choice; the two sites keep separate accounts, memberships and keys")
                .sipFont(12)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func kimiSiteLabel(_ site: KimiSite) -> String {
        switch site {
        case .mainlandCN:
            return String(localized: "Mainland China (kimi.com)", comment: "Agent Guide: kimi region choice")
        case .global:
            return String(localized: "Global (kimi.ai)", comment: "Agent Guide: kimi region choice")
        }
    }

    /// Pick a sign-in site; a key provider of the other site gives way to
    /// this site's first. Adding an account, a site whose platform kimi
    /// already holds a key for leaves the membership the one choice.
    private func selectKimiSite(_ site: KimiSite?) {
        kimiSite = site
        guard let site else { return }
        let providers = keyProviders(forSite: site)
        if !providers.contains(where: { $0.id == kimiProviderId }) {
            kimiProviderId = providers.first?.id ?? kimiProviderId
        }
        if addingAccount, method == .apiKey, providers.isEmpty { method = .subscription }
    }

    // MARK: One more account

    /// Kimi Code's accounts, side by side in its config.toml
    /// (`KimiCatalog.accounts`); Claude Code's and Codex's, one per folder
    /// (`AgentHomeAccounts`); none for the Antigravity CLI.
    private var accounts: [AgentAccount] {
        if key == "kimi" { return kimiCatalog.accounts }
        return homeAccounts.accounts(key)
    }

    /// Whether the card offers another account: what kimi can still hold
    /// beside its accounts; for Claude Code and Codex, always once the tool
    /// is signed in — each account takes a folder of its own.
    private var addsAccount: Bool {
        if key == "kimi" { return !accountOffers.isEmpty }
        return AgentHome.takesFolders(agentKey: key) && isSignedIn && hasSignInRoute
    }

    /// The folder the sheet signs in to, while it signs another Claude Code
    /// or Codex account in.
    private var addingFolderName: String? {
        guard addingAccount, let index = addingHome, index >= 2 else { return nil }
        return AgentHome(agentKey: key, index: index).folder()?.lastPathComponent
    }

    /// Sign a folder account in: the next folder for another account
    /// (`AgentHome.nextIndex`, never one that already holds something SipAI
    /// did not put there — a folder SipAI made for a sign-in that did not
    /// finish is taken again), or a folder whose sign-in is gone. The tool's
    /// own folder, signed in again beside another account, is no "one more
    /// account": its sheet is the tool's ordinary sign-in.
    private func beginSigningIn(home index: Int) {
        addingAccount = index >= 2
        addingHome = index
        apiKey = ""
        method = AgentSignIn.routes(agentKey: key).first?.method ?? .subscription
        showingSignIn = true
    }

    private func nextFolderIndex() -> Int {
        var taken = config.agentAccountHomes(for: key)
        // A folder SipAI made for a sign-in that did not finish is taken again.
        if let again = config.agentUnfinishedAccountHomes(for: key).first(where: { !taken.contains($0) }) {
            return again
        }
        while true {
            let next = AgentHome.nextIndex(after: taken)
            guard let folder = AgentHome(agentKey: key, index: next).folder() else { return next }
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            if contents.isEmpty { return next }
            taken.append(next)
        }
    }

    /// What the tool can still sign in beside its accounts
    /// (`AgentAccounts.kimiOffers`): nothing for every other agent, nothing
    /// before the tool is signed in at all — Sign In is the way in — and
    /// nothing until its accounts have been read, or a membership signed
    /// in would be offered again.
    private var accountOffers: [AgentAccounts.KimiOffer] {
        guard key == "kimi", isSignedIn, hasSignInRoute, !kimiCatalog.accounts.isEmpty else { return [] }
        let platforms = AgentSignIn.kimiKeyProviders.filter { !$0.isKimiCodeKey }
            .map { (id: $0.id, apiBase: $0.apiBase) }
        return AgentAccounts.kimiOffers(accounts: kimiCatalog.accounts, platforms: platforms)
    }

    /// Whether the sheet asks for kimi's site first: always, except when it
    /// adds a key beside a membership — the membership's site is settled,
    /// and the key picker names each platform.
    private var asksKimiSite: Bool {
        key == "kimi" && (!addingAccount || accountOffers.contains(.membership))
    }

    /// The key fields show once there is a site to list keys for, or
    /// none is asked.
    private var kimiKeyFieldsShown: Bool { !asksKimiSite || kimiSite != nil }

    /// The routes the sheet offers: every route of the tool's; adding an
    /// account, only what kimi can still hold beside its accounts.
    private var sheetRoutes: [AgentSignIn.Route] {
        let routes = AgentSignIn.routes(agentKey: key, kimiRegion: (kimiSite ?? .mainlandCN).rawValue)
        guard addingAccount, addingHome == nil else { return routes }
        return routes.filter { route in
            switch route.method {
            case .subscription:
                return accountOffers.contains(.membership)
            case .apiKey:
                if asksKimiSite, kimiSite == nil { return !offeredKeyIds.isEmpty }
                return !sheetKeyProviders.isEmpty
            default:
                return false
            }
        }
    }

    private var offeredKeyIds: Set<String> {
        Set(accountOffers.compactMap { offer -> String? in
            if case .key(let id) = offer { return id }
            return nil
        })
    }

    private var sheetKeyProviders: [AgentSignIn.KimiKeyProvider] { keyProviders(forSite: kimiSite) }

    /// The key providers the sheet lists for `site`: that site's own
    /// (`KimiSite.keyProviders`), or every platform's where the site is not
    /// asked; adding an account, only those kimi holds no key for yet.
    private func keyProviders(forSite site: KimiSite?) -> [AgentSignIn.KimiKeyProvider] {
        let candidates = asksKimiSite
            ? (site?.keyProviders ?? [])
            : AgentSignIn.kimiKeyProviders.filter { !$0.isKimiCodeKey }
        guard addingAccount else { return candidates }
        return candidates.filter { offeredKeyIds.contains($0.id) }
    }

    private var moreAccountLink: some View {
        HStack(spacing: 6) {
            LinkButton(title: String(localized: "Sign in one more account",
                                     comment: "Agent Guide: add another account beside the ones the tool is signed in on"),
                       size: 12) {
                beginAddingAccount()
            }
            .disabled(isBusy)
            Spacer(minLength: 0)
        }
        .padding(.leading, 24)
    }

    private func beginAddingAccount() {
        if AgentHome.takesFolders(agentKey: key) {
            beginSigningIn(home: nextFolderIndex())
            return
        }
        addingAccount = true
        addingHome = nil
        apiKey = ""
        if accountOffers.contains(.membership) {
            method = .subscription
            // What kimi itself would use, as for a first sign-in.
            selectKimiSite(KimiSite(region: actions.kimiRegion))
        } else {
            method = .apiKey
            kimiSite = nil
            kimiProviderId = keyProviders(forSite: nil).first?.id ?? kimiProviderId
        }
        showingSignIn = true
    }

    private func reloadAccounts() {
        if AgentHome.takesFolders(agentKey: key) { homeAccounts.refresh() }
        guard key == "kimi" else { return }
        kimiCatalog.ensureLoaded()
        kimiCatalog.reloadAccounts()
    }

    private func methodDescription(_ route: AgentSignIn.Route) -> String {
        switch (key, route.method) {
        case ("claude_code", .subscription):
            return String(localized: "Claude subscription — Pro or Max. Opens claude.com in your browser.",
                          comment: "Agent Guide sign-in choice")
        case ("claude_code", .console):
            return String(localized: "Anthropic Console — API usage billing. Opens platform.claude.com in your browser.",
                          comment: "Agent Guide sign-in choice")
        case ("codex", .subscription):
            return String(localized: "ChatGPT plan — Plus, Pro, Business or Enterprise. Opens auth.openai.com in your browser.",
                          comment: "Agent Guide sign-in choice")
        case ("codex", .apiKey):
            return String(localized: "API key — paste a key from platform.openai.com.",
                          comment: "Agent Guide sign-in choice")
        case ("kimi", .subscription):
            if kimiSite == nil {
                return String(localized: "Kimi Code membership — opens the site you pick and shows a code to confirm there.",
                              comment: "Agent Guide sign-in choice, before a Kimi Code site is picked")
            }
            return String(localized: "Kimi Code membership — opens \(route.host) and shows a code to confirm there.",
                          comment: "Agent Guide sign-in choice; placeholder is the site's sign-in page, www.kimi.com or www.kimi.ai")
        case ("kimi", .apiKey):
            return String(localized: "API key — paste a key from the provider picked below.",
                          comment: "Agent Guide sign-in choice")
        case ("agy", .subscription):
            return String(
                localized: "Continue with Google — your Google account. \(label) opens its own sign-in page in your browser, which takes you on to accounts.google.com.",
                comment: "Agent Guide: the Antigravity CLI's one way to sign in; 'Continue with Google' is the tool's own name for it; placeholder is the agent's name")
        default:
            return route.method.rawValue
        }
    }

    /// Sheet 2: the notice before the browser opens.
    private func browserSheet(_ step: AgentGuideActions.BrowserStep) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Continue in your browser", comment: "Agent Guide: title of the browser notice sheet")
                .sipFont(15, weight: .semibold)
            Text(step.viaOwnPage
                 ? String(localized: "\(label) is about to open its own sign-in page in your browser — it runs on this Mac — and take you on to \(step.host) to sign in. Finish there and come back to SipAI — the row updates by itself. The tool stores its own login on this Mac; SipAI never sees your password or a token.",
                          comment: "Agent Guide: body of the browser notice for a tool that opens a sign-in page of its own first; placeholders are the agent's name and the website's host")
                 : String(localized: "You're about to be taken to \(step.host) to sign in. Finish there and come back to SipAI — the row updates by itself. The tool stores its own login on this Mac; SipAI never sees your password or a token.",
                          comment: "Agent Guide: body of the browser notice; placeholder is the website's host"))
                .sipFont(13)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let code = step.userCode {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: code)
                        .font(.system(size: 26, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                    Text("Compare this code with the one the page shows",
                         comment: "Agent Guide: under kimi's device code on the browser notice")
                        .sipFont(12)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button {
                    actions.cancelBrowser()
                } label: {
                    Text("Cancel", comment: "Dismiss the delete-group confirmation")
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    actions.continueBrowser()
                } label: {
                    Text("Continue", comment: "Onboarding/setup: advance to the next step")
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .controlSize(SipFont.controlSize(fontScale))
    }

    /// The install confirmation: what runs, from where, what changes.
    private var installSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Install \(label)?",
                        comment: "Agent Guide: title of the install confirmation; placeholder is the agent's name"))
                .sipFont(15, weight: .semibold)
            Text(verbatim: installSentence)
                .sipFont(13)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Nothing else on your Mac is changed.",
                 comment: "Agent Guide: closing line of every install confirmation")
                .sipFont(13)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button {
                    showingInstall = false
                } label: {
                    Text("Cancel", comment: "Dismiss the delete-group confirmation")
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    showingInstall = false
                    actions.install(agentKey: key)
                } label: {
                    Text("Install", comment: "Agent Guide: install the agent's command-line tool")
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .controlSize(SipFont.controlSize(fontScale))
    }

    private var installSentence: String {
        switch key {
        case "claude_code":
            return String(localized: "SipAI downloads Anthropic's installer from claude.ai and runs it. It installs to ~/.local/bin and may add that folder to your shell's PATH so Terminal finds it too. About 200 MB.",
                          comment: "Agent Guide: install confirmation body for Claude Code")
        case "codex":
            return String(localized: "SipAI downloads OpenAI's release package (about 120 MB) from github.com/openai/codex, checks it against OpenAI's checksum file, and installs it under ~/.local/share/sipai/codex with a codex command in ~/.local/bin — adding that folder to your shell's PATH if Terminal does not see it yet. SipAI keeps this copy up to date from the same place; if you would rather have Homebrew or npm manage it, install it there yourself and SipAI will use that copy instead.",
                          comment: "Agent Guide: install confirmation body for Codex")
        case "kimi":
            return String(localized: "SipAI downloads Moonshot's installer from code.kimi.com and runs it. It installs to ~/.kimi-code/bin and adds that folder to your shell's PATH.",
                          comment: "Agent Guide: install confirmation body for Kimi Code")
        case "agy":
            return String(localized: "SipAI downloads Google's installer from antigravity.google and runs it. It installs to ~/.local/bin and adds that folder to your shell's PATH. About 320 MB.",
                          comment: "Agent Guide: install confirmation body for the Antigravity CLI")
        default:
            return ""
        }
    }
}
