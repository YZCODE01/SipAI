// ClaudeAccountSwitch+Runner.swift
// The runner's side of `ClaudeAccountSwitch`: the refused message kept as an
// offer, "Continue on this account", and "Continue in a copy".

import Foundation

extension ClaudeAccountSwitch {
    /// The refused message, as it was sent: what either way out sends.
    struct Offer: Equatable {
        let text: String
        let options: AgentLaunchOptions
        let images: [AgentImage]
    }
}

extension AgentRunner {
    /// A claude turn failed with `words`: where they are claude's refusal to
    /// continue on this sign-in, its two ways out are offered.
    func noteAccountSwitchRefusal(_ words: String?) {
        guard agentKey == "claude_code", ClaudeAccountSwitch.refused(words),
              let request = turnRequest else { return }
        accountSwitchOffer = ClaudeAccountSwitch.Offer(
            text: request.text, options: request.options, images: request.images)
    }

    /// Continue on this account: the refused message, sent again with the
    /// flag. False when a turn runs, or nothing was refused.
    @discardableResult
    func continueOnThisAccount() -> Bool {
        guard let offer = accountSwitchOffer, !status.isRunning else { return false }
        var options = offer.options
        options.claudeAllowAccountSwitch = true
        return send(text: offer.text, options: options, images: offer.images)
    }

    func dismissAccountSwitchOffer() {
        if accountSwitchOffer != nil { accountSwitchOffer = nil }
    }

    /// Whether a page that holds no read of this session's transcript owes
    /// it one the draft's switch to its session never makes: the session
    /// began as claude's own copy, so its file opens with the conversation
    /// it copied (`TranscriptSeam.copyOwesRead`).
    func owesCopiedTurnsRead(historyOnScreen: Bool) -> Bool {
        var failed = false
        if case .done(let code, _) = status, code != 0 { failed = true }
        return TranscriptSeam.copyOwesRead(
            beganAsCopy: beganAsCopy, historyOnScreen: historyOnScreen,
            turnRunning: status.isRunning, turnFailed: failed)
    }
}

/// Continue in a copy: a new Claude session from the ordinary draft path,
/// whose first send is claude's own copy of the session (`claudeCopyOf`)
/// with the refused message.
@MainActor
enum ClaudeSessionCopy {
    struct Source {
        let sessionId: String
        let cwd: URL
        /// The custom group the session is filed in: the copy is filed there
        /// too, as a branch is.
        let customGroup: String?
        let skillPicks: [String]
        /// The session's account (`AgentHome`): the copy starts there.
        let homeIndex: Int?
        /// The chips the page shows: the copy's own from its first send.
        let chips: AgentLaunchOptions
    }

    static func start(_ offer: ClaudeAccountSwitch.Offer, of source: Source, from runner: AgentRunner,
                      appState: AppState, agents: AgentManager) {
        var draft = ClaudeSessionDraft(cwd: source.cwd, agentKey: "claude_code",
                                       customGroup: source.customGroup)
        draft.place = .branch(draft.id)
        draft.skillPicks = source.skillPicks
        draft.homeIndex = source.homeIndex
        draft.sentOptions = source.chips
        var sending = offer.options
        sending.claudeCopyOf = source.sessionId
        sending.claudeAllowAccountSwitch = false
        // Claude's copy marks a model switch the session made as its fork's
        // (`neutralizedByFork`): the copy runs the model its chips name.
        sending.claudeFollowsModelSwitch = false
        sending.claudeSwitchedModel = nil
        sending.claudeDefaultModel = nil
        // `claudeResumeAt` stays: a refused message that was an earlier one
        // edited in place is copied from the entry above it, so the copy
        // drops the turns the edit replaces, as the session itself would
        // have.
        runner.dismissAccountSwitchOffer()
        appState.openScheduledTaskName = nil
        appState.pendingClaudeSessionDraft = draft
        agents.runner(forDraft: draft).send(text: offer.text, options: sending, images: offer.images)
        agents.noteSentDraft(draft)
    }
}
