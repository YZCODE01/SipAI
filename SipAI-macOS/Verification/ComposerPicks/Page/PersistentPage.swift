// Codex's `/persistent` on the real session page: it turns Persistent on for
// the session it is typed in, alone, as in Codex's terminal — never for the
// next new session, whichever + starts it — and off back to the effort it
// was turned on over, wherever the user has been meanwhile.
//
// The session, the sign-in and the model list are planted in the throwaway
// home by run.sh. The codex is the installed one where there is one: the
// page asks it for its version and its lists, and nothing is sent to it.
// The release checks, which go to the tools' own sites, are switched off.

import AppKit
import SwiftUI

@MainActor func replayPersistent(in window: NSWindow, appState: AppState, config: CountingConfig,
                                 agents: AgentManager, session: URL, project: URL,
                                 open: () -> Void, leave: () -> Void) {
    print("Codex's /persistent, typed in one session")
    AgentCLIUpdateMonitor.shared.setRemoteChecksEnabled(false)
    AgentCLIUpdateMonitor.shared.guideAppeared()
    let read = pump(upTo: 40) { AskingModeGate.frontEnd(agentKey: "codex") != .pending }
    if read, AskingModeGate.frontEnd(agentKey: "codex") != .offered {
        print("  SKIP the installed codex has no front end SipAI drives — /persistent is sent as a message there")
        return
    }
    let id = String(session.deletingPathExtension().lastPathComponent.suffix(36))
    let listed = pump(upTo: 20) {
        agents.isAgentReady("codex")
            && agents.regularSessions(for: "codex").contains { $0.id == id }
    }
    check("codex is found and signed in, and its session is listed", read && listed)
    guard read, listed else { return }

    var high = AgentLaunchOptions()
    high.effort = "high"
    config.setAgentSessionLaunchOptions(high, for: id)
    var medium = AgentLaunchOptions()
    medium.effort = "medium"
    config.setAgentLaunchOptions(medium, for: "codex")

    var host: NSView { window.contentView! }
    func openSession() {
        appState.openAgentSessionId = id
        appState.openAgentSessionPath = session
        open()
    }
    func openNewSession(at place: NewSessionPlace) {
        appState.pendingClaudeSessionDraft = ClaudeSessionDraft(cwd: project, agentKey: "codex",
                                                                place: place)
        open()
    }
    /// Type `text` in the message box and press Return.
    func enter(_ text: String) {
        guard let box = editableTextViews(in: host).first else { return }
        window.makeFirstResponder(box)
        box.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        pump(0.3)
        box.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        pump(0.6)
    }
    func box() -> String { editableTextViews(in: host).first?.string ?? "<no box>" }
    func shows(_ chip: String) -> Bool { find(in: host, label(chip)) != nil }
    func saved() -> String { config.agentSessionLaunchOptions(for: id).map(describe) ?? "none" }
    func starting() -> String { describe(config.agentLaunchOptions(for: "codex")) }
    func forgetSaves() { config.startingPickSaves = []; config.sessionPickSaves = [] }

    leave()
    openSession()
    let offered = pump(upTo: 20) { CodexCatalog.shared.effortLevels(forModel: nil).contains("persistent") }
    check("the session opens on its own effort, and its model offers Persistent", offered && shows("High"))

    forgetSaves()
    enter("/persistent")
    check("the chip reads ∞ Persistent, and the box is empty", shows("∞ Persistent") && box().isEmpty, box())
    check("…it is the session's pick, saved once",
          config.sessionPickSaves == ["\(id.prefix(8)) Default/persistent"], "\(config.sessionPickSaves)")
    check("…and no pick for new sessions: those still start at Medium",
          config.startingPickSaves.isEmpty && starting() == "Default/medium",
          "\(config.startingPickSaves) \(starting())")

    print("new sessions started meanwhile")
    leave()
    openNewSession(at: .folder(project.standardizedFileURL.path))
    check("the folder's +, whose newest session is in Persistent, starts at that session's effort before it, High",
          shows("High") && !shows("∞ Persistent"))
    leave()
    openNewSession(at: .none)
    check("+ New session starts at the latest pick, Medium", shows("Medium") && !shows("∞ Persistent"))
    forgetSaves()
    enter("/persistent")
    leave()
    openNewSession(at: .none)
    check("/persistent typed on a new session not sent yet waits there with it",
          shows("∞ Persistent") && config.startingPickSaves.isEmpty, "\(config.startingPickSaves)")

    print("back on the session, another chip picked while it is on")
    leave()
    openSession()
    check("it is still in Persistent", shows("∞ Persistent"))
    var readOnly = false
    press(find(in: host, label("Default")))
    pump(1.2)
    if let pop = popover(besides: window), let content = pop.contentView {
        readOnly = press(find(in: content, { ax($0, "accessibilityLabel")?.hasPrefix("Read Only") == true }))
        pump(0.8)
        if let still = popover(besides: window) { escape(still) }
    }
    check("the mode chip's Read Only row is pressed", readOnly)
    check("the session keeps Persistent beside it", saved() == "read-only/persistent", saved())
    check("…and new sessions take the mode with the effort before Persistent, High",
          starting() == "read-only/high", starting())


    print("/persistent again, after the page was left")
    leave()
    openSession()
    forgetSaves()
    enter("/persistent")
    check("/persistent again goes back to High, the effort it was turned on over",
          shows("High") && saved() == "read-only/high", saved())
    check("…which saves nothing for new sessions", config.startingPickSaves.isEmpty, "\(config.startingPickSaves)")

    // Turned on over Default, which a session's picks keep as an effort of
    // its own.
    let overDefault = CodexPersistent.typed("/persistent", options: AgentLaunchOptions(),
                                            levels: ["persistent"]) ?? AgentLaunchOptions()
    config.setAgentSessionLaunchOptions(overDefault, for: "a-session-on-default")
    let kept = config.agentSessionLaunchOptions(for: "a-session-on-default")
    check("turned on over Default, it is saved so: a new session from that one starts at Default",
          kept?.effort == "persistent" && kept?.effortBeforePersistent == "" && kept?.forNewSession.effort == nil,
          String(describing: kept))

    print("Persistent picked in the effort menu")
    var persistentRow = false
    press(find(in: host, label("High")))
    pump(1.2)
    if let pop = popover(besides: window), let content = pop.contentView {
        persistentRow = press(find(in: content, { ax($0, "accessibilityLabel")?.hasPrefix("Persistent") == true }))
        pump(0.8)
        if let still = popover(besides: window) { escape(still) }
    }
    check("its row is pressed", persistentRow)
    check("is a pick like any other: the session's, and what new sessions start with",
          saved() == "read-only/persistent" && starting() == "read-only/persistent", "\(saved()) \(starting())")
    leave()
}
