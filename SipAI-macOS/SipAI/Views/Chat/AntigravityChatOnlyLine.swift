import AppKit
import SwiftUI

/// Above the agent composer while Chat only is picked on an Antigravity CLI
/// session: what a Chat only message waits on — the plugin SipAI adds to
/// agy for it (`AntigravityChatOnly`) — and the way on: add it, the user
/// asked first, or turn it back on with agy's own command. Nothing while the
/// plugin is ready. The files are read when the line appears and when SipAI
/// comes back to the front, since the plugin can be turned off or removed
/// in agy's own terminal.
struct AntigravityChatOnlyLine: View {
    let agentName: String

    @ObservedObject private var plugin = AntigravityChatOnlyPlugin.shared
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if plugin.state != nil, let hold = plugin.holdsSend {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .sipFont(11)
                        .foregroundStyle(.orange)
                    // String expressions: the agent label is user-set.
                    Text(sentence(for: hold))
                        .sipFont(12)
                        .foregroundColor(SipDesign.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    switch hold {
                    case .missing:
                        LinkButton(title: String(localized: "Add plugin…",
                                                 comment: "Link above the agent composer: asks to add SipAI's Chat only plugin to the Antigravity CLI")) {
                            asking = true
                        }
                    case .turnedOff:
                        LinkButton(title: String(localized: "Turn it on",
                                                 comment: "Link above the agent composer: turns SipAI's Chat only plugin back on with the Antigravity CLI's own command")) {
                            Task { await plugin.turnOn() }
                        }
                    default:
                        EmptyView()
                    }
                }
                .disabled(plugin.working)
                .padding(.leading, 16)
                if let failure = plugin.failure {
                    Text(failure)
                        .sipFont(11)
                        .foregroundColor(SipDesign.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 16)
                }
            }
        }
        .onAppear { plugin.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            plugin.refresh()
        }
        .alert(String(localized: "Add SipAI's plugin to \(agentName)?",
                      comment: "Title of the dialog that asks before SipAI adds its Chat only plugin to the Antigravity CLI; placeholder is the agent label"),
               isPresented: $asking) {
            Button(String(localized: "Add Plugin",
                          comment: "Button of the dialog that asks before SipAI adds its Chat only plugin to the Antigravity CLI")) {
                Task { await plugin.add() }
            }
            Button(String(localized: "Cancel", comment: "Cancel button"), role: .cancel) {}
        } message: {
            Text(String(localized: "\(agentName) has no setting that switches its tools off for one message. SipAI adds a small plugin to its plugins folder (~/.gemini/config/plugins/sipai-chat-only): on a message you send in Chat only, it refuses every tool but web search, and at all other times it does nothing. \(agentName) lists it among its plugins. Factory reset, and deleting \(agentName) in SipAI, remove it.",
                        comment: "Message of the dialog that asks before SipAI adds its Chat only plugin to the Antigravity CLI; every placeholder is the agent label"))
        }
    }

    private func sentence(for hold: AntigravityChatOnly.PluginState) -> String {
        switch hold {
        case .turnedOff:
            return String(localized: "SipAI's Chat only plugin is turned off in \(agentName), so a message can't go in Chat only.",
                          comment: "Above the agent composer: SipAI's Chat only plugin is turned off in the Antigravity CLI; placeholder is the agent label")
        case .notOurs:
            return String(localized: "A plugin named sipai-chat-only that SipAI didn't add is in \(agentName)'s plugins folder, so Chat only can't run. Pick another mode to send.",
                          comment: "Above the agent composer: a plugin SipAI did not write holds the name of its Chat only plugin; placeholder is the agent label")
        default:
            return String(localized: "Chat only needs a small plugin SipAI adds to \(agentName): it switches off every tool but web search for the messages you send in Chat only.",
                          comment: "Above the agent composer: SipAI's Chat only plugin is not in the Antigravity CLI yet; placeholder is the agent label")
        }
    }
}
