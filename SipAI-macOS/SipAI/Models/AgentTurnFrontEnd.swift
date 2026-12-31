// AgentTurnFrontEnd.swift
// Which sends read the installed CLI's front end before their driver is
// picked (`AgentTurnDriver.pick`). The runner asks whether the CLI has one —
// and waits, bounded, for a version not read yet — only for these; every
// other send is picked as though it had none. Foundation only, so a harness
// asks the rule directly.

import Foundation

extension AgentTurnDriver {
    /// Whether a send's driver depends on the installed CLI having its own
    /// front end. The Antigravity CLI: every turn, Chat only included — it
    /// has no other route, and picked without the verdict the turn is
    /// answered "cannot run". Codex: Default and its fixed modes. Kimi:
    /// Default, and a turn that loads a skill, which only kimi's front end
    /// loads. Neither of those two in Chat only, which keeps the headless
    /// command with a front end or without. Claude has one route, and an
    /// agent SipAI has no route for has nothing to read.
    static func readsFrontEnd(agentKey: String, options: AgentLaunchOptions) -> Bool {
        switch agentKey {
        case "agy":
            return true
        case "codex":
            return !options.chatOnly
                && (options.permissionMode == nil || AgentAskingMode.isCodexFixed(options.permissionMode))
        case "kimi":
            return !options.chatOnly && (options.permissionMode == nil || !options.skillTriggers.isEmpty)
        default:
            return false
        }
    }
}
