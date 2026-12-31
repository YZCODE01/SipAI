// ClaudeAccountSwitchRow.swift
// The two ways out of claude's refusal to continue a session on the current
// sign-in (`ClaudeAccountSwitch`), drawn under the refusal once the turn is
// over and no card waits. Not a card a turn waits on: nothing pauses, nothing
// is notified, and the next message takes it away. With nothing to offer it
// draws nothing, and takes no place in the transcript's stack.

import SwiftUI

struct ClaudeAccountSwitchRow: View {
    @ObservedObject var runner: AgentRunner
    /// A card the turn waits on is up: it comes first.
    let cardsWaiting: Bool
    let onCopy: () -> Void

    @Environment(\.sipFontScale) private var fontScale

    // Inside the transcript's re-scope: sizes are stated as shown at Default
    // and multiplied by the content ratio. The buttons are the cards' own
    // (`CardChoiceButton`), which grow with their labels — a control size
    // stepped off the re-scoped value would come out a step small.
    private var ratio: CGFloat { SipFont.contentRatio(fontScale) }

    private var offered: Bool {
        runner.accountSwitchOffer != nil && !runner.status.isRunning
            && !runner.externalInProgress && !cardsWaiting
    }

    var body: some View {
        if offered {
            ways
        }
    }

    private var ways: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Side by side while they fit; one under the other, equally
            // wide, where the tier or the window makes them wider than the
            // row — a bordered button does not wrap its label.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    buttons(filling: false)
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 6) {
                    buttons(filling: true)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            Text(String(
                localized: "Continue on this account sends your message again in this session. Continue in a copy starts a new session holding this conversation, and leaves this one as it is.",
                comment: "Under the two ways out of Claude's refusal to continue a session another account began"))
                .font(.system(size: 12 * ratio))
                .foregroundColor(ChatDesign.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .approvalCardFrame()
    }

    @ViewBuilder
    private func buttons(filling: Bool) -> some View {
        CardChoiceButton(highlighted: false) { runner.continueOnThisAccount() } label: {
            Text("Continue on this account",
                 comment: "A Claude session another account began: send the message again on this one")
                .font(.system(size: 13 * ratio, weight: .medium))
                .frame(minWidth: 72, maxWidth: filling ? .infinity : nil)
        }
        CardChoiceButton(highlighted: false, action: onCopy) {
            Text("Continue in a copy",
                 comment: "A Claude session another account began: start a new session holding it")
                .font(.system(size: 13 * ratio, weight: .medium))
                .frame(minWidth: 72, maxWidth: filling ? .infinity : nil)
        }
    }
}
