import SwiftUI

/// The Help card behind the composer's context-chip "?" on a Claude Code
/// session: when claude compacts a conversation, why the chip divides by
/// less than a model's window, and a button per model that changes it.
///
/// Every figure on it is claude's. The window each model works within,
/// where claude compacts and who set the window come from what claude
/// stated during a message (`ClaudeAutoCompact.Answer`, kept per model in
/// config) — for a model with no message yet, from claude's own words when
/// asked without one (`ClaudeAutoCompactReads`); a model's whole window
/// from the table claude ships; the sentences in quotes are claude's own. A
/// change goes through claude's own `/autocompact`, in the folder the model
/// last worked in, and is shown in claude's words: the card never writes
/// claude's settings itself.
struct ClaudeContextWindowCard: View {
    @EnvironmentObject var config: ConfigManager
    @ObservedObject private var capabilities = ClaudeCapabilities.shared
    @ObservedObject private var reads = ClaudeAutoCompactReads.shared
    /// The model whose change is under way; one at a time.
    @State private var busyModel: String? = nil
    /// Claude's words after the newest change, per model.
    @State private var replies: [String: Reply] = [:]
    /// The Help section's rhythm — the pane sets the line spacing; the
    /// gaps here follow the same tier (`HelpRhythm`).
    @Environment(\.sipFontScale) private var fontScale
    @Environment(\.sipLineSpacingFactor) private var lineSpacingFactor
    private var ratio: CGFloat { SipFont.ratio(fontScale) }
    private var rhythm: CGFloat { HelpRhythm.vertical(fontScale, lineSpacingFactor) }

    private struct Reply: Equatable {
        let text: String
        let landed: Bool
    }

    /// No user-visible sentence names an agent outright.
    private var label: String {
        config.agentLabel(for: "claude_code",
                          defaultName: AgentManager.registry
                              .first { $0.key == "claude_code" }?.name ?? "Claude Code")
    }

    /// Whether the installed claude can be asked to change the window. A
    /// claude without it would take `/autocompact` for a message to its
    /// model.
    private var offered: Bool {
        ClaudeAutoCompact.offered(
            installedClaude: AgentManager.installedClaudeVersion()?.text,
            flagListed: capabilities.chatOnlyHelp?.listsAutocompact == true)
    }

    private var answers: [ClaudeAutoCompact.Answer] { config.agentModelAutoCompactWindows() }

    /// The models claude's own picker offers, as the installed claude
    /// resolves each alias.
    private var offeredModels: [String] {
        var seen = Set<String>()
        return ([""] + capabilities.modelAliases)
            .compactMap { config.resolvedModelId(forAlias: $0) }
            .filter { seen.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * rhythm) {
            paragraph(whyText)
            paragraph(chipText)
            if answers.isEmpty, reads.reading {
                Text(verbatim: String(localized: "Asking \(label)…",
                                      comment: "Claude context-window Help card: the change is with Claude Code; placeholder is the Claude Code label"))
                    .sipFont(12)
                    .foregroundStyle(.secondary)
            } else if answers.isEmpty {
                paragraph(String(localized: "No model is listed yet. A model appears here once \(label) has stated its window during a message sent from SipAI.",
                                 comment: "Claude context-window Help card: no model known yet; placeholder is the Claude Code label"))
            } else {
                ForEach(answers, id: \.model) { answer in
                    row(answer)
                }
            }
            if !offered {
                paragraph(String(localized: "Changing the window from here needs \(label) \(ClaudeAutoCompact.floor) or newer.",
                                 comment: "Claude context-window Help card: the installed Claude Code cannot be asked; placeholders are the Claude Code label and a version"))
            }
            paragraph(changeText)
        }
        .onAppear {
            capabilities.ensureLoaded()
            reads.fill(models: offeredModels, config: config)
        }
        .onChange(of: capabilities.modelAliases) { _, _ in reads.fill(models: offeredModels, config: config) }
        .onChange(of: capabilities.chatOnlyHelp?.listsAutocompact) { _, _ in
            reads.fill(models: offeredModels, config: config)
        }
    }

    private func paragraph(_ text: String) -> some View {
        FAQAnswer(text: text)
    }

    // MARK: Prose

    /// Claude's own release note, quoted: the automatic window is a
    /// per-model setting claude rolls out by itself, so its figure is
    /// claude's to state and the card's rows say what it is for each model.
    private var whyText: String {
        String(localized: "\(label) summarizes a conversation — the “Conversation compacted” row — shortly before it fills the window \(label) works within. That window is a setting of \(label)'s own, for each model, and it can be smaller than the model's: \(label)'s release notes for version 2.1.334 say “Changed auto-compact's per-model auto setting to near 400K on most current 1M models, -p and SDK runs too (rolling out…)”.",
               comment: "Claude context-window Help card, paragraph 1; every placeholder is the Claude Code label; the quote is Claude Code's own release note")
    }

    private var chipText: String {
        String(localized: "The context chip shows how full that window is, as \(label)'s own /context and status line do. SipAI asks \(label) for the window during each message, and for a model with no message yet when this page opens:",
               comment: "Claude context-window Help card, paragraph 2; every placeholder is the Claude Code label")
    }

    private var changeText: String {
        String(localized: "A change applies from the next message in every \(label) session, here and in \(label)'s own terminal, where /autocompact shows and changes the same setting. A folder whose own \(label) settings set the window keeps its own there, and \(label) says so here when you change it. \(label) says of its automatic setting: “The auto setting picks a window tuned for your model and is strongly recommended for the best cost and performance.” A larger window means larger requests between compactions, which use up your plan's limits or API credit faster.",
               comment: "Claude context-window Help card, closing paragraph; every placeholder is the Claude Code label; the quote is Claude Code's own words")
    }

    // MARK: A model

    private func row(_ answer: ClaudeAutoCompact.Answer) -> some View {
        let whole = wholeWindow(of: answer.model)
        let offer = ClaudeAutoCompact.offer(for: answer, wholeWindow: whole)
        return VStack(alignment: .leading, spacing: 4 * rhythm) {
            Text(verbatim: ClaudeModelDisplay.name(for: answer.model))
                .sipFont(12, weight: .semibold)
                .foregroundStyle(.primary)
            Text(verbatim: answer.said.map { said in
                [said, wholeSentence(answer, whole: whole)].compactMap { $0 }.joined(separator: " ")
            } ?? figures(answer, whole: whole))
                .monospacedDigit()
                .sipFont(12)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if offered, offer.wholeWindow != nil || offer.backToAutomatic {
                controls(answer, offer: offer)
            }
            if let reply = replies[answer.model] {
                Text(verbatim: reply.text)
                    .sipFont(12)
                    .foregroundStyle(reply.landed ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2 * rhythm)
    }

    /// The window claude works within, where it compacts, who set it, and
    /// the model's whole window where that is larger.
    private func figures(_ answer: ClaudeAutoCompact.Answer, whole: Int?) -> String {
        let window = ContextUsageFormat.grouped(answer.window)
        if !answer.compactsAutomatically {
            return String(localized: "Auto-compact is off, so \(label) uses the model's whole window of \(window) tokens.",
                          comment: "Claude context-window Help card row: auto-compact is off; placeholders are the Claude Code label and a grouped token count")
        }
        var parts: [String] = []
        if let threshold = answer.threshold {
            let compactsAt = ContextUsageFormat.grouped(threshold)
            parts.append(String(localized: "Works within \(window) tokens and compacts at \(compactsAt).",
                                comment: "Claude context-window Help card row; placeholders are two grouped token counts"))
        } else {
            parts.append(String(localized: "Works within \(window) tokens; \(label) states where it compacts at the next message.",
                                comment: "Claude context-window Help card row after a change; placeholders are a grouped token count and the Claude Code label"))
        }
        switch answer.setter {
        case .automatic:
            parts.append(String(localized: "This is \(label)'s automatic setting.",
                                comment: "Claude context-window Help card row: who set the window; placeholder is the Claude Code label"))
        case .settings:
            parts.append(String(localized: "Set in \(label)'s settings.",
                                comment: "Claude context-window Help card row: who set the window; placeholder is the Claude Code label"))
        case .environment:
            parts.append(String(localized: "Set by the environment variable CLAUDE_CODE_AUTO_COMPACT_WINDOW, which outranks \(label)'s settings.",
                                comment: "Claude context-window Help card row: who set the window; placeholder is the Claude Code label"))
        }
        if let holds = wholeSentence(answer, whole: whole) { parts.append(holds) }
        return parts.joined(separator: " ")
    }

    /// The model's whole window, where it is larger than the one in force.
    private func wholeSentence(_ answer: ClaudeAutoCompact.Answer, whole: Int?) -> String? {
        guard let whole, whole > answer.window else { return nil }
        let holds = ContextUsageFormat.grouped(whole)
        return String(localized: "The model holds \(holds) tokens.",
                      comment: "Claude context-window Help card row: the model's whole context window; placeholder is a grouped token count")
    }

    /// The model's whole window: the table claude ships, else what claude
    /// reported running it with.
    private func wholeWindow(of model: String) -> Int? {
        if let binary = AgentManager.binaryPath(for: "claude_code"),
           let window = ClaudeModelCatalog.contextWindow(forModelId: model, binary: binary) {
            return window
        }
        return config.agentModelContextWindow(forModelId: model)
    }

    // MARK: Controls

    private func controls(_ answer: ClaudeAutoCompact.Answer,
                          offer: ClaudeAutoCompact.Offer) -> some View {
        HStack(spacing: 10 * ratio) {
            if let whole = offer.wholeWindow {
                Button {
                    change(.window(whole), for: answer, whole: whole)
                } label: {
                    Text("Use the whole window", comment: "Claude context-window Help card button: set the model's auto-compact window to its whole context window")
                }
                .sipFont(12)
                .disabled(busyModel != nil)
            }
            if offer.backToAutomatic {
                Button {
                    change(.automatic, for: answer, whole: offer.wholeWindow)
                } label: {
                    Text("Back to automatic", comment: "Claude context-window Help card button: put the model's auto-compact window back to Claude Code's own setting")
                }
                .sipFont(12)
                .disabled(busyModel != nil)
            }
            if busyModel == answer.model {
                ProgressView().controlSize(.small)
                Text(verbatim: String(localized: "Asking \(label)…",
                                      comment: "Claude context-window Help card: the change is with Claude Code; placeholder is the Claude Code label"))
                    .sipFont(12)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Claude's own `/autocompact`, for the one model, run in the folder the
    /// model last worked in: claude reads that folder's settings too, and
    /// says when one of them outranks the setting the change writes. What
    /// the row shows next is what claude answered: its sentence, and — where
    /// it says the change is in force — the window it names, until the next
    /// message states it with where claude compacts.
    private func change(_ setting: ClaudeAutoCompact.Setting,
                        for answer: ClaudeAutoCompact.Answer, whole: Int?) {
        guard busyModel == nil, offered,
              let binary = AgentManager.binaryPath(for: "claude_code") else { return }
        busyModel = answer.model
        let model = answer.model
        var isFolder: ObjCBool = false
        let folder = answer.folder.flatMap {
            FileManager.default.fileExists(atPath: $0, isDirectory: &isFolder) && isFolder.boolValue ? $0 : nil
        } ?? ClaudeAutoCompact.commandDirectory.path
        Task { @MainActor in
            let result = await AgentCLIProbe.run(
                binary: binary,
                arguments: ClaudeAutoCompact.commandArguments(setting, model: model),
                ceiling: 30,
                outputCap: 64 * 1024,
                currentDirectory: folder,
                onSpawn: { _ in })
            busyModel = nil
            let extracted = ClaudeUsageProbe.extractResult(from: result.output)
            guard let text = extracted.text, !extracted.isError else {
                // With no answer, the line claude stopped with — an error it
                // printed, else its last line.
                let said = extracted.text ?? CLIStartFailure.reason(in: result.output)
                replies[model] = Reply(
                    text: said.map {
                        String(localized: "\(label) did not change it: \($0)",
                               comment: "Claude context-window Help card: the change failed; placeholders are the Claude Code label and Claude Code's own words")
                    } ?? String(localized: "\(label) did not answer.",
                                comment: "Claude context-window Help card: Claude Code gave no answer to the change; placeholder is the Claude Code label"),
                    landed: false)
                return
            }
            let landed = ClaudeAutoCompact.changeOutcome(text) == .landed
            replies[model] = Reply(text: text, landed: landed)
            guard landed else { return }
            let previous = config.agentModelAutoCompactWindow(forModelId: model)
            if let now = ClaudeAutoCompact.afterChange(setting, model: model, wholeWindow: whole, previous: previous) {
                config.setAgentModelAutoCompactWindow(now)
            } else {
                config.clearAgentModelAutoCompactWindow(forModelId: model)
            }
        }
    }
}
