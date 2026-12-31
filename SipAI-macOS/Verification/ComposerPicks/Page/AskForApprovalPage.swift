// Codex's Ask for approval on the real session page: its row in the mode
// menu, the pick saved, and Plan picked from it — which keeps asking the
// user, after the page has been left too — until another row is picked.
//
// Run after PersistentPage.swift, on the session, the sign-in and the codex
// it has made ready. Nothing is sent.

import AppKit
import SwiftUI

@MainActor func replayAskForApproval(in window: NSWindow, appState: AppState, config: CountingConfig,
                                     session: URL, open: () -> Void, leave: () -> Void) {
    print("Codex's Ask for approval, picked in the mode menu")
    let ask = AgentAskingMode.codexAskForApproval
    let read = pump(upTo: 40) { AskingModeGate.hold(agentKey: "codex", mode: ask, chatOnly: false) != .pending }
    guard read, AskingModeGate.hold(agentKey: "codex", mode: ask, chatOnly: false) == nil else {
        print("  SKIP the installed codex is older than the one the row is offered on")
        return
    }
    let id = String(session.deletingPathExtension().lastPathComponent.suffix(36))
    var host: NSView { window.contentView! }
    func openSession() {
        appState.openAgentSessionId = id
        appState.openAgentSessionPath = session
        open()
    }
    func shows(_ chip: String) -> Bool { find(in: host, label(chip)) != nil }
    /// The mode menu under the chip reading `chip`: its rows, top to bottom,
    /// and the row that opens with `row` pressed.
    func menu(_ chip: String, pressing row: String) -> (rows: [String], pressed: Bool) {
        press(find(in: host, label(chip)))
        pump(1.2)
        guard let pop = popover(besides: window), let content = pop.contentView else { return ([], false) }
        warm(content)
        let rows = nodes(content).compactMap { ax($0, "accessibilityLabel") }
        let pressed = press(find(in: content, { ax($0, "accessibilityLabel")?.hasPrefix(row) == true }))
        pump(0.8)
        if let still = popover(besides: window) { escape(still) }
        return (rows, pressed)
    }
    func saved() -> AgentLaunchOptions { config.agentSessionLaunchOptions(for: id) ?? AgentLaunchOptions() }

    // An effort picked, so the one chip that reads Default is the mode's.
    var start = AgentLaunchOptions()
    start.effort = "high"
    config.setAgentSessionLaunchOptions(start, for: id)
    leave()
    openSession()
    config.startingPickSaves = []
    config.sessionPickSaves = []
    let picked = menu("Default", pressing: "Ask for approval")
    let order = ["Default", "Ask for approval", "Plan", "Workspace Write"].map { name in
        picked.rows.firstIndex { $0.hasPrefix(name) } ?? -1
    }
    check("the menu offers it under Default and over Plan, in the words of OpenAI's own app",
          !order.contains(-1) && order == order.sorted()
            && picked.rows.contains { $0.hasPrefix("Ask for approval") && $0.contains("Always ask to edit external files") },
          "\(picked.rows)")
    check("picked, the chip reads it, and it is saved once for the session and once for new ones",
          picked.pressed && shows("Ask for approval") && saved().permissionMode == ask
            && config.agentLaunchOptions(for: "codex").permissionMode == ask
            && config.sessionPickSaves.count == 1 && config.startingPickSaves.count == 1,
          "\(config.sessionPickSaves) \(config.startingPickSaves)")
    let planned = menu("Ask for approval", pressing: "Plan")
    check("Plan picked from it keeps asking the user — the session's pick and new sessions' alike",
          planned.pressed && shows("Plan") && saved().permissionMode == AgentAskingMode.codexPlan
            && saved().planAsksUser && config.agentLaunchOptions(for: "codex").planAsksUser,
          "\(saved())")
    leave()
    openSession()
    let again = menu("Plan", pressing: "Plan")
    check("…still after the page was left, and picking Plan again changes nothing",
          again.pressed && shows("Plan") && saved().planAsksUser, "\(saved())")
    let back = menu("Plan", pressing: "Default")
    let plain = menu("Default", pressing: "Plan")
    check("…while Plan picked from Default is codex's own default",
          back.pressed && plain.pressed && saved().permissionMode == AgentAskingMode.codexPlan && !saved().planAsksUser,
          "\(saved())")
    leave()
}
