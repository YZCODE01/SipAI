// SettingsView.swift
// Settings, one section at a time in the centre pane: chat settings (the
// chat models, the system prompt and the roles), agent initialization,
// agent skills, files and notes, display, labels, language, usage,
// updates, privacy, help. The way in (the menu over the sidebar's Settings row)
// and the list of sections the sidebar shows meanwhile are in
// SettingsNavigation.swift.

import SwiftUI
import AppKit

/// The Settings page: the section `AppState.settingsSection` names, in a
/// column centred in the centre pane with its content left-aligned
/// (`SettingsPageLayout`). ContentView's router puts it in place of the
/// chat, session or note — it replaces the pane rather than covering
/// it, see `ContentView.centerPane`.
struct SettingsView: View {
    @EnvironmentObject var appState: AppState

    /// The sections in the order the menu and the sidebar list them —
    /// `allCases` IS that order. Chat Settings comes first: its system
    /// prompt and roles reach chat turns alone, never an agent session
    /// (Chat only included, which carries its own persona).
    ///
    /// A raw value is also a link's last component —
    /// `sipai://settings/<raw value>`, in sentences of the String Catalog
    /// — so renaming a case strands every link that names it.
    enum Tab: String, CaseIterable, Identifiable {
        case chat, agents, skills, files, display, labels, language, usage, updates, privacy, help
        var id: String { rawValue }

        /// `userInfo` key of `.openSettingsTab`, carrying a raw value.
        static let userInfoKey = "tab"

        var title: LocalizedStringKey {
            switch self {
            case .chat:      return "Chat Settings"
            case .agents:    return "Agent Initialization"
            case .skills:    return "Agent Skills"
            case .files:     return "Files & Notes"
            case .display:   return "Display"
            case .labels:    return "Labels"
            case .language:  return "Language"
            case .usage:     return "Usage"
            case .updates:   return "Updates"
            case .privacy:   return "Privacy"
            case .help:      return "Help"
            }
        }
    }

    /// The section on screen.
    let section: Tab
    /// A Help question to open on and scroll to — the composer's
    /// context-chip "?" is what passes one. Read once, when Help's pane
    /// is made.
    private let initialHelpTopic: HelpTopic?
    @Environment(\.sipFontScale) private var fontScale

    init(section: Tab, initialHelpTopic: HelpTopic? = nil) {
        self.section = section
        self.initialHelpTopic = initialHelpTopic
    }

    var body: some View {
        VStack(spacing: 0) {
            // The agent session's band under the top bar, so a section's
            // first line sits where a transcript's first row does, and
            // scrolled content leaves at the same line.
            Spacer().frame(height: SipDesign.pageTopBand)
            GeometryReader { geo in
                let layout = SettingsPageLayout(viewport: geo.size.width,
                                                ratio: SipFont.ratio(fontScale))
                // The reader exists for the Help deep link alone: a question
                // opened from elsewhere in the app is scrolled into view by
                // its card id. Safe here because the column is a plain
                // `VStack` — the offset an id resolves to is exact, not a
                // lazy stack's estimate.
                ScrollViewReader { proxy in
                    // Sideways only when the column cannot fit the pane at its
                    // narrowest; everywhere else a vertical page, like every
                    // other page in the window.
                    ScrollView(layout.scrollsHorizontally ? [.vertical, .horizontal] : .vertical) {
                        VStack(alignment: .leading, spacing: 16) {
                            pane(proxy)
                        }
                        // The column: a fixed width, its content on the left,
                        // centred by padding the rule splits into whole points.
                        .frame(width: layout.columnWidth, alignment: .leading)
                        .padding(.leading, layout.leading)
                        .padding(.trailing, layout.trailing)
                        // The transcript's inset above the first line, inside
                        // the band; below the last line, band and inset both,
                        // so a page scrolled to its end stops as far above the
                        // window's bottom edge as it starts below the bar.
                        .padding(.top, SipDesign.pageContentInset)
                        .padding(.bottom, SipDesign.pageTopBand + SipDesign.pageContentInset)
                        // Pinned to the top-left of the pane. A scroll view
                        // that scrolls both ways CENTRES content smaller than
                        // itself, so without the minimum height a short
                        // section on a narrow window would float halfway
                        // down the page.
                        .frame(minWidth: geo.size.width, minHeight: geo.size.height,
                               alignment: .topLeading)
                        // System controls take no arbitrary point size, so
                        // beside the scaled labels they STEP — once, here, for
                        // every pane (`SipFont.controlSize`).
                        .controlSize(SipFont.controlSize(fontScale))
                    }
                }
            }
        }
        // Each section opens at its top, not at the offset the previous
        // one was scrolled to.
        .id(section)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private func pane(_ proxy: ScrollViewProxy) -> some View {
        switch section {
        case .chat:      ChatSettingsPane(switchTab: { appState.settingsSection = $0 })
        case .agents:    AgentGuidePane()
        case .skills:    SkillsPane()
        case .files:     FilesPane()
        case .display:   DisplayPane()
        case .labels:    LabelsPane()
        case .language:  LanguagePane()
        case .usage:     UsagePane()
        case .updates:   UpdatesPane()
        case .privacy:   PrivacyPane()
        case .help:
            HelpPane(initialTopic: initialHelpTopic) { id in
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(id, anchor: .top)
                }
            }
        }
    }
}

// MARK: - Panes

/// Settings → Chat Settings: everything that shapes a chat, in the order
/// a chat needs it — what a chat is and the models it can talk to
/// (`ModelsPane`), then the system prompt every message carries and the
/// roles that stand in for it (`PromptAndRolesPane`). None of it reaches
/// an agent session, Chat only included.
struct ChatSettingsPane: View {
    /// The Agent Initialization link in About chats switches Settings to
    /// that section; the page hands the setter in.
    var switchTab: (SettingsView.Tab) -> Void = { _ in }

    var body: some View {
        // The gap the system prompt and the roles keep between them, so
        // the page's three parts are set apart alike.
        VStack(alignment: .leading, spacing: 8) {
            ModelsPane(switchTab: switchTab)
            Divider().padding(.vertical, 6)
            PromptAndRolesPane()
        }
    }
}

/// Chat Settings' opening and first part: About chats, then the chat
/// models and Add Model.
struct ModelsPane: View {
    @EnvironmentObject var config: ConfigManager
    @State private var addHovered = false
    /// The Agent Initialization link in About chats switches Settings to
    /// that section.
    var switchTab: (SettingsView.Tab) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            aboutChats

            Text("Chat models", comment: "Settings → Chat Settings: header of the chat model list").sipFont(14, weight: .semibold)
            ForEach(config.models) { m in
                ModelSettingsRow(model: m)
            }

            Divider()
            // One button, same workflow as the composer's "Add Model":
            // the provider → API key → pick-models setup sheet — and the
            // SAME sheet, ContentView's, reached the way the composer
            // reaches it. A sheet of this pane's own would hang off the
            // main window too, unreported to the notices beside the logo
            // and untinted by the app's theme; ContentView's is both.
            HStack {
                Spacer()
                Button {
                    NotificationCenter.default.post(name: .openModelSetup, object: nil)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle")
                            .sipFont(13)
                            .foregroundColor(SipDesign.blue)
                        Text("Add Model", comment: "Settings: open the model setup window")
                            .sipFont(14, weight: .medium)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(addHovered ? Color.gray.opacity(0.2) : Color.gray.opacity(0.08))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { addHovered = $0 }
            }
        }
    }

    /// What a chat is, above the list — the opening of the page the chat
    /// page's "Learn more" opens. Two literals with no interpolation (no
    /// agent label in either), the second carrying the link to Agent
    /// Initialization.
    private var aboutChats: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("About chats", comment: "Settings → Chat Settings: header of the explanation that opens the section")
                .sipFont(14, weight: .semibold)
            Text("A chat sends your message straight to the model provider's API and shows the reply. Each provider bills its own API key per token.",
                 comment: "Settings → Chat Settings: explanation, first paragraph")
                .sipFont(12)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(Self.subscriptionParagraph)
                .sipFont(12)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .linkPointers(Self.subscriptionParagraph)
                .environment(\.openURL, OpenURLAction { url in
                    guard url.scheme == "sipai" else { return .systemAction }
                    if url.host == "settings",
                       let tab = SettingsView.Tab(rawValue: url.lastPathComponent) {
                        switchTab(tab)
                    }
                    return .handled
                })
            Divider().opacity(0.3).padding(.vertical, 2)
        }
    }

    /// The way out for someone who has a subscription and no API key,
    /// with its link styled as a link: blue, underlined. The link is
    /// handled above, in-app — it switches Settings to Agent
    /// Initialization rather than leaving for a browser.
    private static var subscriptionParagraph: AttributedString {
        var text = AttributedString(localized: "If you would rather use a subscription plan for your conversations, use the **Chat only** mode of a SipAI agent session instead. See [Agent Initialization](sipai://settings/agents) for the details.",
                                    comment: "Settings → Chat Settings: explanation, second paragraph. Keep the [Agent Initialization](sipai://settings/agents) link and the **Chat only** mode name (the mode chip's row).")
        for run in text.runs where run.link != nil {
            text[run.range].underlineStyle = .single
            text[run.range].foregroundColor = SipDesign.blue
        }
        return text
    }
}

/// One configured-model row in the Models pane. Extracted so each row
/// carries its own hover state for the Set Default / delete buttons.
private struct ModelSettingsRow: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var config: ConfigManager
    let model: ModelConfig

    @State private var setDefaultHovered = false
    @State private var deleteHovered = false
    @State private var confirmingDelete = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name).sipFont(14, weight: .medium)
                // String expression (verbatim): model ids like
                // meta-llama/Llama-3.1_8B carry markdown-active chars.
                Text(model.providerKey + " · " + model.id)
                    .sipFont(13).foregroundStyle(.secondary)
            }
            Spacer()
            if config.defaultModel == model.id {
                Text("Default", comment: "Tag shown next to the default model")
                    .sipFont(12, weight: .semibold)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.2))
                    .cornerRadius(4)
            } else {
                Button {
                    let previousDefault = config.defaultModel
                    config.setDefaultModel(model.id)
                    // Same bookkeeping as ModelRowActionsMenu: the composer
                    // label follows the default unless the user explicitly
                    // switched to another model.
                    if appState.activeModel == nil || appState.activeModel == previousDefault {
                        appState.activeModel = model.id
                    }
                } label: {
                    Text("Set Default", comment: "Set this model as the default")
                        .sipFont(13, weight: .medium)
                        .foregroundColor(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(setDefaultHovered ? Color.gray.opacity(0.2) : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { setDefaultHovered = $0 }
            }
            Button {
                confirmingDelete = true
            } label: {
                Image(systemName: "trash")
                    .sipFont(13)
                    .foregroundColor(deleteHovered ? .red : .secondary)
                    .padding(5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(deleteHovered ? Color.red.opacity(0.12) : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { deleteHovered = $0 }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.08)))
        .alert(
            String(localized: "Delete \(model.name)?",
                   comment: "Title of the model delete confirmation, names the model"),
            isPresented: $confirmingDelete
        ) {
            Button(role: .destructive) {
                config.removeModel(id: model.id)
                if appState.activeModel == model.id {
                    appState.activeModel = config.defaultModel
                }
            } label: {
                Text("Delete", comment: "Confirm deleting the model")
            }
            Button(role: .cancel) { } label: {
                Text("Cancel", comment: "Dismiss the model delete confirmation")
            }
        }
    }
}

/// Chat Settings' second and third parts: the system prompt, then the
/// roles.
struct PromptAndRolesPane: View {
    @EnvironmentObject var config: ConfigManager
    @Environment(\.sipFontScale) private var fontScale
    @State private var text: String = ""
    @State private var editing: [EditableRole] = []

    /// Draft row with its own stable identity. Index-keyed iteration
    /// (`ForEach(editing.indices, id: \.self)`) would crash on deleting
    /// an unsaved row: the text-field bindings of every later row still
    /// point at the old indices. RoleConfig's own id is its name, which
    /// is no better (two fresh "New Role" rows would collide), hence
    /// the UUID.
    struct EditableRole: Identifiable {
        let id = UUID()
        var name: String
        var prompt: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("System Prompt", comment: "Settings: system prompt section header").sipFont(14, weight: .semibold)
            Text("Used as the default instructions when no project- or role-specific prompt is set.",
                 comment: "System prompt help text")
                .sipFont(13).foregroundStyle(.secondary)
            // About ten lines; a longer prompt scrolls inside the box.
            promptEditor($text, height: 176, monospaced: true)
            HStack {
                Spacer()
                SettingsProminentButton(title: String(localized: "Save", comment: "Save system prompt")) {
                    config.saveGeneralSystemPrompt(text)
                }
            }

            Divider().padding(.vertical, 6)

            Text("Roles", comment: "Settings: roles section header").sipFont(14, weight: .semibold)
            Text("Each role is a reusable system prompt you can switch to in chat.",
                 comment: "Roles help text")
                .sipFont(13).foregroundStyle(.secondary)
            ForEach($editing) { $role in
                VStack(alignment: .leading, spacing: 4) {
                    TextField("", text: $role.name).sipFont(14, weight: .medium)
                    promptEditor($role.prompt, height: 80, monospaced: false)
                    HStack {
                        Spacer()
                        SettingsTrashButton {
                            editing.removeAll { $0.id == role.id }
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.05)))
            }
            HStack {
                SettingsTextButton(title: String(localized: "Add Role", comment: "Add a new role button")) {
                    editing.append(EditableRole(name: String(localized: "New Role", comment: "Default name for a freshly added role"), prompt: ""))
                }
                Spacer()
                SettingsProminentButton(title: String(localized: "Save", comment: "Save roles")) {
                    config.setRoles(committedRoles())
                }
            }
        }
        .onAppear {
            text = config.loadGeneralSystemPrompt()
            editing = config.roles.map { EditableRole(name: $0.name, prompt: $0.prompt) }
        }
    }

    /// Drafts → the roles actually saved. `RoleConfig.id` IS the name, so
    /// the committed list must contain no blanks and no duplicates (they
    /// become duplicate ForEach ids downstream): names are trimmed, rows
    /// whose trimmed name is empty are dropped, and duplicates get a
    /// " 2", " 3", … suffix. Applied only at commit time — the UUID-keyed
    /// drafts stay exactly as typed.
    private func committedRoles() -> [RoleConfig] {
        var seen = Set<String>()
        var result: [RoleConfig] = []
        for role in editing {
            let trimmed = role.name.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            var name = trimmed
            var counter = 2
            while seen.contains(name) {
                name = "\(trimmed) \(counter)"
                counter += 1
            }
            seen.insert(name)
            result.append(RoleConfig(name: name, prompt: role.prompt))
        }
        return result
    }

    /// TextEditor with a normal text-field look. `scrollContentBackground`
    /// hides the NSTextView's own opaque background (near-black in dark
    /// mode) so the standard surface + hairline border show instead.
    ///
    /// `height` is the editor's height at the Default tier, and it is a
    /// fixed height, never a minimum: a flexible editor takes a share of
    /// whatever height the page has left over, which on a tall window is
    /// a box hundreds of points tall around an empty prompt. Scaled with
    /// the tier, like every frame that bounds design-size text, so the box
    /// holds the same number of lines at every font size.
    private func promptEditor(_ binding: Binding<String>,
                              height: CGFloat,
                              monospaced: Bool) -> some View {
        TextEditor(text: binding)
            .sipFont(14, design: monospaced ? .monospaced : .default)
            .scrollContentBackground(.hidden)
            .frame(height: (height * SipFont.ratio(fontScale)).rounded())
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(SipDesign.surface))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(SipDesign.borderLight, lineWidth: 1)
            )
    }
}

struct FilesPane: View {
    @EnvironmentObject var config: ConfigManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Files & Notes", comment: "Settings pane header").sipFont(14, weight: .semibold)

            HStack {
                Text("Dedicated folder", comment: "Settings: the folder the sidebar's Local Files section browses")
                    .sipFont(14)
                Spacer()
                Text(config.dedicatedFolder ?? String(localized: "Not set", comment: "When dedicated folder is unset"))
                    .sipFont(13)
                    .foregroundStyle(.secondary)
                SettingsTextButton(title: String(localized: "Choose…", comment: "Pick a dedicated folder")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        config.setDedicatedFolder(url.path)
                    }
                }
            }

            HStack {
                Text("Note generating model", comment: "Settings: model used to summarize chats/sessions into notes")
                    .sipFont(14)
                Spacer()
                Picker("", selection: Binding(
                    get: { config.noteGeneratingModel ?? "" },
                    set: { config.setNoteModel($0.isEmpty ? nil : $0) }
                )) {
                    if config.models.isEmpty {
                        Text("No models configured",
                             comment: "Note model picker when nothing is configured")
                            .tag("")
                    }
                    ForEach(config.models) { m in
                        Text(m.name).tag(m.id)
                    }
                }
                .labelsHidden()
                .frame(width: 220)
                .sipFont(14)
            }
            Text("Notes are written by this model. Thinking-heavy models can produce richer notes but may take noticeably longer to finish.",
                 comment: "Settings: hint under the note model picker")
                .sipFont(12)
                .foregroundStyle(.secondary)
        }
    }
}

struct DisplayPane: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var config: ConfigManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Appearance", comment: "Settings: appearance section header")
                .sipFont(14, weight: .semibold)
            Picker(selection: Binding(
                get: { appState.theme },
                set: { t in
                    // The window's root applies AppState's theme to the
                    // whole app (`AppTheme.appearance`); the config write
                    // makes the choice survive relaunch (seeded back in
                    // SipAIApp.onAppear).
                    appState.theme = t
                    config.setTheme(t)
                }
            )) {
                ForEach(AppTheme.allCases) { t in
                    Text(t.localizedName).tag(t)
                }
            } label: {
                // Hidden: the header above draws the name. This is what
                // VoiceOver calls the picker — without one it has none.
                Text("Appearance", comment: "Settings: appearance section header")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420, alignment: .leading)
            Text("System follows the macOS appearance; Light and Dark lock the app to one look.",
                 comment: "Settings: appearance help text")
                .sipFont(12)
                .foregroundStyle(.secondary)

            Divider().padding(.vertical, 4)

            // The one size setting: the View menu's Zoom In / Zoom Out /
            // Actual Size move this same value, so the two places share the
            // name.
            Text("Zoom", comment: "Settings: header of the size setting — text size and line spacing; the View menu's Zoom In, Zoom Out and Actual Size change the same setting")
                .sipFont(14, weight: .semibold)
            Picker(selection: Binding(
                get: { config.fontTier },
                set: { config.setFontTier($0) }
            )) {
                ForEach(FontTier.allCases) { t in
                    Text(t.localizedName).tag(t)
                }
            } label: {
                // Hidden, as Appearance's: VoiceOver's name for the picker.
                Text("Zoom", comment: "Settings: header of the size setting — text size and line spacing; the View menu's Zoom In, Zoom Out and Actual Size change the same setting")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420, alignment: .leading)
            Text("Applies to the sidebar, the conversation, the text box and its controls, notes, and Settings. Bigger sizes also widen line spacing; Large text mode doubles it. Change it from anywhere with View → Zoom In (⌘+), Zoom Out (⌘−) and Actual Size (⌘0).",
                 comment: "Settings: help text under the Zoom sizes; names the View menu's three items and their shortcuts")
                .sipFont(12)
                .foregroundStyle(.secondary)

            Divider().padding(.vertical, 4)

            Text("Sidebar", comment: "Settings: header of the sidebar display toggles")
                .sipFont(14, weight: .semibold)

            // Where a section hidden from its own header's … menu comes back —
            // that menu's confirmation sends the user here. The names are
            // the headers' own keys.
            Text("Show sections", comment: "Settings: label over the switches for the sidebar's Notes, Chats and Chat groups sections (no switch of its own)")
                .sipFont(14)
            subToggle("Notes", value: \.showNotesSection)
            subToggle("Chats", value: \.showChatsSection)
            subToggle("Chat groups", value: \.showChatGroupsSection)
            Text("Agent sections are shown and hidden in Settings → Agent Initialization.",
                 comment: "Settings: help text under the sidebar section switches")
                .sipFont(12)
                .foregroundStyle(.secondary)
                .padding(.leading, 16)

            // A row of its own: a switch with a sentence under it, not one
            // of a group's per-surface switches, so it takes neither their
            // indent nor their smaller, dimmer label. The logo and app name
            // it takes the place of are always there — hiding them is not
            // offered, or the notifications would have nowhere to show.
            toggle("Show notifications beside the logo", value: \.showSidebarNotices)
            Text("An update you can install stays beside the logo, with an Update button, until you use it or close it. A session waiting for you shows there for 10 seconds; a finished chat or agent response, and an update that has landed, for 5.",
                 comment: "Settings: help text under the switch for the notifications beside the sidebar's logo")
                .sipFont(12)
                .foregroundStyle(.secondary)

            Divider().padding(.vertical, 4)

            Text("Chatbox display", comment: "Settings: header of the chat display toggles")
                .sipFont(14, weight: .semibold)

            // One toggle, not a Chat/Agent pair: chat sessions carry no
            // context chip at all, so a "Chat" sub-toggle would be a
            // switch with nothing behind it. The config key stays
            // `token_agent` — the CLI reads the same file, and renaming
            // a shared key to match a label would switch the feature
            // off on that side.
            toggle("Show context usage", value: \.showTokenAgent)

            Text("Show note button", comment: "Settings: note button group label (no toggle of its own)")
                .sipFont(14)
            subToggle("Chat", value: \.showNoteChat)
            subToggle("Agent", value: \.showNoteAgent)
            subToggle("Show note prompt", value: \.showNotePrompt)
            Text("With note prompt on, the note button asks: generate directly, or add instructions first.",
                 comment: "Settings: note prompt help text")
                .sipFont(12)
                .foregroundStyle(.secondary)
                .padding(.leading, 16)

            toggle("Show chat group name", value: \.showProjectName)
            toggle("Show role line", value: \.showRole)

            Divider().padding(.vertical, 4)

            // The toolbar window's switch and View → Agent Session Compact
            // View move this same value (`TranscriptViewWindow.swift`), so
            // the three places share its words.
            Text("Agent sessions", comment: "Settings: header of the agent session display switch (Compact view)")
                .sipFont(14, weight: .semibold)
            HStack {
                Text(verbatim: CompactViewWords.switchLabel)
                    .sipFont(14)
                Spacer()
                Toggle(isOn: Binding(
                    get: { config.display.agentCompactView },
                    set: { v in config.setDisplay { $0.agentCompactView = v } }
                )) {
                    Text(verbatim: CompactViewWords.switchLabel)
                }
                .labelsHidden()
            }
            Text("Shows each answer’s thinking, tool calls and messages as one line, with its final message under it. Click a line to see its steps. The same switch is in the toolbar, and in View → Agent Session Compact View (⌃⌘O).",
                 comment: "Settings: help text under the Compact view switch; names the toolbar button and the View menu item with its shortcut")
                .sipFont(12)
                .foregroundStyle(.secondary)

            Divider().padding(.vertical, 4)

            Text("Typo check", comment: "Settings: spell-checking section header")
                .sipFont(14, weight: .semibold)

            toggle("Check spelling while typing", value: \.spellCheck)
            Text("Underlines words the macOS dictionary doesn't know, in the chat and agent input boxes, the message editor and the note editor. Nothing is ever corrected for you.",
                 comment: "Settings: spell check help text")
                .sipFont(12)
                .foregroundStyle(.secondary)
        }
    }

    /// A row's words are drawn beside its switch, and the switch carries
    /// them again as its own hidden label: that is the name VoiceOver reads
    /// for it. A switch made with an empty title has no accessible name at
    /// all, so VoiceOver can announce nothing but its state.
    private func toggle(_ key: LocalizedStringKey, value: WritableKeyPath<DisplaySettings, Bool>) -> some View {
        HStack {
            Text(key)
                .sipFont(14)
            Spacer()
            Toggle(isOn: Binding(
                get: { config.display[keyPath: value] },
                set: { v in config.setDisplay { $0[keyPath: value] = v } }
            )) {
                Text(key)
            }
            .labelsHidden()
        }
    }

    /// Indented child row under a group label — the per-surface switches.
    private func subToggle(_ key: LocalizedStringKey, value: WritableKeyPath<DisplaySettings, Bool>) -> some View {
        HStack {
            Text(key)
                .sipFont(13)
                .foregroundStyle(.secondary)
            Spacer()
            Toggle(isOn: Binding(
                get: { config.display[keyPath: value] },
                set: { v in config.setDisplay { $0[keyPath: value] = v } }
            )) {
                Text(key)
            }
            .labelsHidden()
        }
        .padding(.leading, 16)
    }
}

/// "Labels" settings pane — renames the user/AI labels and the label of
/// every available agent. One row edits at a time, and only Save (Return,
/// or the button) keeps an edit: Escape, a click anywhere else, focus
/// leaving the field and the pane going away all cancel. The 25-character
/// cap is enforced here, at the edit, never on load: a longer label already
/// in the config — written by hand, or by an earlier SipAI — stays whole
/// until it is edited here, where a clamp on load would cut it short the
/// next time anything in Display is switched (that writes every label back).
struct LabelsPane: View {
    @EnvironmentObject var config: ConfigManager
    @EnvironmentObject var agents: AgentManager
    @Environment(\.sipFontScale) private var fontScale

    private enum LabelField: Hashable {
        case user
        case ai
        case agent(String)
    }

    private struct LabelRow: Identifiable {
        let field: LabelField
        let title: String
        let value: String
        let fallback: String
        var id: LabelField { field }
    }

    @State private var editingField: LabelField? = nil
    @State private var draft: String = ""
    @State private var storedValue: String = ""
    @State private var saveHovered = false
    @FocusState private var focusedField: LabelField?

    /// One label row per agent this Mac has (an installed CLI, hidden
    /// or not) — not the whole registry, so users don't see rows for
    /// agents this machine has never had.
    private var labelableAgents: [AgentInfo] { agents.installedAgents }

    private var hasChanges: Bool { draft != storedValue }

    private var rows: [LabelRow] {
        var result: [LabelRow] = [
            LabelRow(field: .user,
                     title: String(localized: "User label",
                                   comment: "Settings: user message label"),
                     value: config.display.userLabel,
                     fallback: DisplaySettings.defaultUserLabel),
            LabelRow(field: .ai,
                     title: String(localized: "AI label",
                                   comment: "Settings: AI message label"),
                     value: config.display.aiLabel,
                     fallback: DisplaySettings.defaultAILabel)
        ]
        for agent in labelableAgents {
            result.append(
                LabelRow(field: .agent(agent.key),
                         title: String(localized: "\(agent.name) label",
                                       comment: "Settings: label shown above an agent's messages, e.g. 'Claude Code label'"),
                         value: config.agentLabel(for: agent.key, defaultName: agent.name),
                         fallback: agent.name))
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Labels", comment: "Settings pane header for label customisation")
                .sipFont(14, weight: .semibold)

            ForEach(rows) { row in
                labelRow(row)
            }

            HStack {
                Spacer()
                SettingsTextButton(title: String(localized: "Reset to defaults",
                                                 comment: "Labels pane reset button")) {
                    resetAll()
                }
            }
        }
        .onChange(of: focusedField) { previous, current in
            guard current == nil, previous != nil,
                  previous == editingField, !saveHovered else { return }
            cancelEdit()
        }
        .onDisappear(perform: cancelEdit)
    }

    @ViewBuilder
    private func labelRow(_ row: LabelRow) -> some View {
        HStack(spacing: 8) {
            Text(row.title)
                .sipFont(14)
                .lineLimit(1)
            Spacer(minLength: 8)
            if editingField == row.field {
                editingControls(row)
            } else {
                Text(verbatim: row.value)
                    .sipFont(14)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                SettingsTextButton(title: String(localized: "Edit",
                                                 comment: "Labels pane: start editing one label")) {
                    beginEdit(row)
                }
            }
        }
        // Fixed WITHIN a tier — entering or leaving edit mode reflows
        // nothing — and scaled BETWEEN tiers, or a larger tier clips
        // the field.
        .frame(height: 30 * SipFont.ratio(fontScale))
    }

    @ViewBuilder
    private func editingControls(_ row: LabelRow) -> some View {
        TextField(row.fallback, text: $draft)
            .sipFont(14)
            .textFieldStyle(.roundedBorder)
            .frame(width: 180)
            .focused($focusedField, equals: row.field)
            .onSubmit { save(row) }
            .onExitCommand(perform: cancelEdit)
            .onAppear { focusedField = row.field }
            .onChange(of: focusedField) { _, current in
                if current == row.field { FocusedFieldSelection.selectAll() }
            }
            .onChange(of: draft) { _, new in
                if new.count > DisplaySettings.labelCharLimit {
                    draft = String(new.prefix(DisplaySettings.labelCharLimit))
                }
            }
            .editFieldClickAway {
                guard !saveHovered else { return }
                cancelEdit()
            }

        Text(verbatim: "\(draft.count)/\(DisplaySettings.labelCharLimit)")
            .monospacedDigit()
            .sipFont(11)
            .foregroundColor(SipDesign.textHint)

        SettingsProminentButton(title: String(localized: "Save",
                                              comment: "Generic save button")) {
            save(row)
        }
        .opacity(hasChanges ? 1 : 0)
        .allowsHitTesting(hasChanges)
        .accessibilityHidden(!hasChanges)
        .onHover { saveHovered = hasChanges && $0 }
        .animation(.easeInOut(duration: 0.12), value: hasChanges)
    }

    private func beginEdit(_ row: LabelRow) {
        saveHovered = false
        storedValue = row.value
        draft = String(row.value.prefix(DisplaySettings.labelCharLimit))
        editingField = row.field
    }

    private func cancelEdit() {
        guard editingField != nil else { return }
        editingField = nil
        focusedField = nil
        saveHovered = false
        draft = ""
        storedValue = ""
    }

    private func save(_ row: LabelRow) {
        guard editingField == row.field else { return }
        guard hasChanges else { cancelEdit(); return }
        let text = String(draft.prefix(DisplaySettings.labelCharLimit))
            .trimmingCharacters(in: .whitespaces)
        switch row.field {
        case .user:
            config.setDisplay { $0.userLabel = text.isEmpty ? row.fallback : text }
        case .ai:
            config.setDisplay { $0.aiLabel = text.isEmpty ? row.fallback : text }
        case .agent(let key):
            config.setAgentLabel(text, for: key)
        }
        cancelEdit()
    }

    private func resetAll() {
        cancelEdit()
        config.setDisplay { s in
            s.userLabel = DisplaySettings.defaultUserLabel
            s.aiLabel = DisplaySettings.defaultAILabel
        }
        for agent in labelableAgents {
            config.setAgentLabel("", for: agent.key)
        }
    }
}

/// "Help" settings pane — an expandable FAQ. Click a question to unfold
/// its answer. Content covers what SipAI users actually run into: API
/// keys, failing requests, usage tracking, agent CLIs, storage, and
/// customization. `UsageLog` keeps recording quietly.
struct HelpPane: View {
    @EnvironmentObject var config: ConfigManager
    @Environment(\.sipFontScale) private var fontScale
    @Environment(\.sipLineSpacingFactor) private var lineSpacingFactor
    @State private var expanded: Set<Int>
    /// The question a deep link asked for, scrolled to once the cards
    /// have laid out. nil for an ordinary visit.
    private let initialTopic: HelpTopic?
    /// Hands a card id to the enclosing `ScrollViewReader`.
    private let scrollTo: (Int) -> Void

    /// A deep-linked question opens EXPANDED from the first pass — the
    /// scroll that follows needs the card at its opened height, and
    /// animating the fold on arrival would move the target under the
    /// reader.
    init(initialTopic: HelpTopic? = nil, scrollTo: @escaping (Int) -> Void = { _ in }) {
        self.initialTopic = initialTopic
        self.scrollTo = scrollTo
        _expanded = State(initialValue: initialTopic.map { [$0.faqId] } ?? [])
    }

    private struct FAQ: Identifiable {
        let id: Int
        let question: String
        let body: FAQBody
    }

    /// What a question unfolds into: a paragraph, or one of the few
    /// cards that carry controls of their own.
    private enum FAQBody {
        case text(String)
        case codexContextWindow
        case claudeContextWindow
    }

    var body: some View {
        VStack(alignment: .leading,
               spacing: 12 * HelpRhythm.vertical(fontScale, lineSpacingFactor)) {
            Text("Questions?", comment: "Help pane header")
                .sipFont(14, weight: .semibold)
            Text("Click a question to see the answer.",
                 comment: "Help pane help text")
                .sipFont(13)
                .foregroundStyle(.secondary)

            ForEach(items) { item in
                FAQCard(question: item.question,
                        isOpen: expanded.contains(item.id),
                        toggle: {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if expanded.contains(item.id) {
                            expanded.remove(item.id)
                        } else {
                            expanded.insert(item.id)
                        }
                    }
                }) {
                    switch item.body {
                    case .text(let answer):
                        FAQAnswer(text: answer)
                    case .codexContextWindow:
                        CodexContextWindowCard()
                    case .claudeContextWindow:
                        ClaudeContextWindowCard()
                    }
                }
                .id(item.id)
            }
        }
        // The tier's line spacing, once, for every wrapped line in the
        // section — an answer, a question that wraps, the Codex card.
        .lineSpacing(HelpRhythm.lineSpacing(fontScale, lineSpacingFactor))
        .onAppear {
            guard let topic = initialTopic else { return }
            // One run-loop turn later: the cards have to exist in the
            // scroll view before an id can be scrolled to. And once
            // more after the page has settled — a scroll issued while
            // the window is still laying the page out (the sidebar
            // sliding back in, say) can land on the geometry before
            // it. Repeating a scroll to the same anchor moves nothing
            // when the first one held.
            DispatchQueue.main.async { scrollTo(topic.faqId) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { scrollTo(topic.faqId) }
        }
    }

    /// The agent name the way Settings → Labels spells it — no
    /// user-visible sentence names an agent outright.
    private var codexLabel: String { agentLabel("codex") }
    private var claudeLabel: String { agentLabel("claude_code") }
    private var kimiLabel: String { agentLabel("kimi") }
    private var agyLabel: String { agentLabel("agy") }

    private func agentLabel(_ key: String) -> String {
        config.agentLabel(for: key,
                          defaultName: AgentManager.registry
                              .first { $0.key == key }?.name ?? key)
    }

    private var items: [FAQ] {
        [
            FAQ(id: 1,
                question: String(localized: "How do I get an API key?",
                                 comment: "FAQ question"),
                body: .text(String(localized: """
Each provider issues keys from its own dashboard. For examples, OpenAI at platform.openai.com/api-keys, Anthropic at console.anthropic.com, Google (Gemini) at aistudio.google.com, DeepSeek at platform.deepseek.com, Alibaba Qwen in the DashScope console, xAI at console.x.ai. You may need to register for their accounts and create a key there, then in SipAI click Add Model (in the chat composer or Settings → Chat Settings), pick the provider, and paste the key when asked. Some providers issue region-bound keys (e.g. Qwen, Kimi): pick the region that matches where the key was created.
""", comment: "FAQ answer: getting an API key"))),
            FAQ(id: 2,
                question: String(localized: "I added a key but requests fail — what should I check?",
                                 comment: "FAQ question"),
                body: .text(String(localized: """
Open Add Model and pick the provider again — Continue re-validates the stored key by fetching its model list, and the error it shows names the actual cause. The usual suspects: the key belongs to a different region (Qwen, Kimi — switch region on the key step), the account has no credit, or the model ID no longer exists. If you entered an environment variable name instead of a key, note that apps launched from the Dock don't see shell exports — paste the key itself, or launch SipAI from a terminal.
""", comment: "FAQ answer: debugging failing requests"))),
            FAQ(id: 3,
                question: String(localized: "How can I track my token usage and cost?",
                                 comment: "FAQ question"),
                body: .text(String(localized: """
Each provider has their dashboard to help users track their API credit usage. Please check your account dashboard for more information. SipAI also shows how full each agent session's context window is, in the chip under the composer. Plan limits (the 5-hour and weekly windows of a subscription) are a different thing — see the next question.
""", comment: "FAQ answer: tracking usage"))),
            // Placed with the usage questions; its id is
            // `HelpTopic.codexContextWindow.faqId`, the one number the
            // composer's "?" deep-links to.
            FAQ(id: HelpTopic.codexContextWindow.faqId,
                question: String(localized: "Why does \(codexLabel) show a 258k context window, and how do I get the larger one?",
                                 comment: "FAQ question; placeholder is the Codex label"),
                body: .codexContextWindow),
            // Beside codex's; its id is `HelpTopic.claudeContextWindow.faqId`,
            // what the composer's "?" deep-links to on a Claude Code session.
            FAQ(id: HelpTopic.claudeContextWindow.faqId,
                question: String(localized: "When does \(claudeLabel) compact a conversation, and how do I use a model's whole context window?",
                                 comment: "FAQ question about Claude Code's auto-compact window; placeholder is the Claude Code label"),
                body: .claudeContextWindow),
            FAQ(id: 17,
                question: String(localized: "Why did \(claudeLabel) say “Prompt is too long”, and why is my message there twice?",
                                 comment: "FAQ question about a message Claude Code refused as too long and SipAI sent again; placeholder is the Claude Code label"),
                body: .text(String(localized: """
“Prompt is too long” means the conversation has grown larger than the model can take. \(claudeLabel) normally compacts it before that (the “Conversation compacted” row) and answers. With its auto-compact turned off, it refuses your message instead. Version 2.1.310 or older can also refuse one near the end of a long conversation, after a file it reads as a session starts, such as the project's CLAUDE.md, has changed. If nothing has run yet, SipAI sends your message once more, which is why it appears twice, with the notice between. An older version compacts the conversation this time and answers. With auto-compact off, \(claudeLabel) refuses it again and the turn ends there: send /compact to compact the conversation yourself, or turn auto-compact back on in \(claudeLabel)'s own terminal, under /config. If more words follow “Prompt is too long”, such as “automatic compaction failed”, they name another cause: fix that first.
""", comment: "FAQ answer: why Claude Code refuses a message as too long and how SipAI sends it again; every placeholder is the Claude Code label"))),
            FAQ(id: 4,
                question: String(localized: "Can SipAI show how much of my provider plan is used?",
                                 comment: "FAQ question"),
                body: .text(String(localized: """
Yes — click the T icon beside the search icon in the toolbar. It appears when at least one of your agent tools is signed in to a plan (a Claude subscription, a ChatGPT plan for \(codexLabel), a Kimi Code membership, or a Google account for \(agyLabel)), and it shows what each plan reports: the current 5-hour session and weekly windows for \(claudeLabel), the weekly and per-model limits for \(codexLabel), the 5-hour and monthly limits for \(kimiLabel), plus a weekly one on older plans, and the weekly and 5-hour limits of each group of models for \(agyLabel), with how much of each is left. The numbers are fetched when you open the window and are as fresh as the time shown at the bottom; click the refresh arrow for a new reading. Each figure comes from the tool's own account query, run on your Mac by the tool itself: \(claudeLabel) and \(agyLabel) answer their own /usage command, \(codexLabel) answers over its app server, and \(kimiLabel) answers over its local server. No tokens are spent. Learn more, beside the window's title, opens Settings → Usage, which shows more of what each tool reports — \(claudeLabel)'s own account of what is using your limits, \(codexLabel)'s credits, limit resets and token history, \(agyLabel)'s credits — and, where a tool has one, a link to its own usage page. A free \(codexLabel) limit reset is used from there, once you confirm it; it cannot be undone. If every agent runs on an API key there is nothing to show and the icon stays hidden; Settings → Usage says where each one is billed instead.
""", comment: "FAQ answer: plan consumption; placeholders are the Codex, Antigravity CLI, Claude Code and Kimi Code labels"))),
            // Its id is `HelpTopic.chatOnly.faqId`, the one number a
            // deep link to this card would use.
            FAQ(id: HelpTopic.chatOnly.faqId,
                question: String(localized: "What is Chat only?",
                                 comment: "FAQ question about the composer's Chat only mode row"),
                body: .text(String(localized: """
Chat only is a row in an agent session's mode chip. A turn sent under it can use none of the agent's file or command tools and no MCP servers — except that \(codexLabel) keeps any you added to its own config — so the agent can't read, search or change files or run commands, but, like a chat app, it can still look things up on the web when a question needs current information. It answers in the same session, and the next turn in any other row continues the conversation with the tools back. It draws on whatever the tool is signed in to: \(claudeLabel) uses your Claude plan, \(codexLabel) uses your Codex limits (a ChatGPT plan's Codex allowance, not its chat allowance), \(kimiLabel) uses your Kimi Code membership, \(agyLabel) uses the limits that come with your Google account — and a tool signed in with an API key bills that key. On \(claudeLabel) and \(codexLabel) a short exchange costs far less than a full agent turn. On \(kimiLabel) and \(agyLabel) it saves less: their models are still told about the tools, and one they try is refused. Switching rows re-caches the conversation once. To share a file, attach it with the + or drop it on the box: text files and PDF text travel inside the message, and an image goes to the model as an image (on \(kimiLabel), only in a new session's first message). On a new \(kimiLabel) session the first Chat only message arrives all at once; later ones stream. \(kimiLabel) searches the web only when it has a search provider, which a Kimi Code membership login provides; with an API key alone it can open a page but not search. \(agyLabel) has no setting of its own for Chat only, so SipAI adds a small plugin to it, after asking: see “What can SipAI do with \(agyLabel)?”
""", comment: "FAQ answer: the Chat only mode; placeholders are the four agent labels"))),
            FAQ(id: 23,
                question: String(localized: "What does Compact view change in agent sessions?",
                                 comment: "FAQ question about the Compact view switch for agent sessions"),
                body: .text(String(localized: """
Compact view — the switch in the toolbar's agent session window, also in Settings → Display and View → Agent Session Compact View (⌃⌘O) — draws each of the agent's answers as one line, with its final message under it. The line holds everything between your message and that final message: the agent's thinking, its tool calls, the messages it wrote along the way, its questions with your answers, a plan you reviewed, notices such as a compacted conversation, and a background task reporting back with the agent's reply to it. While the agent works, the line shows the newest of these; afterwards, what it did, such as “Edited 2 files · Ran 3 commands · 2 messages”, with an orange mark if a step failed. Click the line to see everything in it, and a step to see its details. A question, a plan or an approval still shows its card while it waits for you, and joins the line once you answer. Your own messages stay as they are, including one you send while the agent works; the error or stop that ends an answer shows with its final message; and the agent's name shows once, at the top of each answer. A Chat only turn looks like this with Compact view on or off. Only the drawing changes: what the agent does, and what is sent to it, stay the same.

How much of the agent's thinking a line shows depends on what each tool saves under its own settings. \(claudeLabel) saves short progress notes by default, and fuller summaries when its showThinkingSummaries setting is on — SipAI then asks for them, as \(claudeLabel)'s own terminal does. \(codexLabel) saves summaries of its thinking only when its config sets model_reasoning_summary. \(kimiLabel) saves its model's thinking whenever the model thinks. A Chat only turn asks \(claudeLabel) and \(codexLabel) for their thinking whatever their settings say.
""", comment: "FAQ answer: what Compact view does and how much thinking each agent saves; placeholders, in order: the Claude Code label twice, the Codex label, the Kimi Code label, the Claude Code and Codex labels"))),
            FAQ(id: 15,
                question: String(localized: "Why does \(codexLabel) sometimes ask a question as plain text instead of on a card?",
                                 comment: "FAQ question about the questions Codex asks without stopping; placeholder is the Codex label"),
                body: .text(String(localized: """
Some of \(codexLabel)'s models ask questions without stopping: \(codexLabel) keeps working while the question waits, and if no answer comes it decides by itself — it carries on with an assumption it tells you about, or ends its turn with the question still open. The question appears on a card. Answer while \(codexLabel) is still working and it reads your answer in the same turn; the timer keeps running, because \(codexLabel) hasn't stopped. When the turn ends, the card goes away, as it does in \(codexLabel)'s own app; whatever you had started to answer moves into the message box under its question, ready to send as your next message. In Chat only, SipAI runs \(codexLabel) as a one-shot command that can't receive anything until it finishes, so the question appears as \(codexLabel)'s own message, its options as a list, and you answer in your next message. \(claudeLabel)'s questions, and the questions \(codexLabel) asks in Plan that pause the turn, are different: they wait until you answer. With Non-stop on, no card is shown.
""", comment: "FAQ answer: how Codex's questions asked without stopping reach the user in each mode; placeholders are the Codex and Claude Code labels"))),
            FAQ(id: 27,
                question: String(localized: "Why doesn't \(codexLabel) always ask me before it acts?",
                                 comment: "FAQ question about Codex's own reviewer, which answers its approval requests in the user's place; placeholder is the Codex label"),
                body: .text(String(localized: """
From version 0.180, \(codexLabel) can approve its own requests. In Default and Plan, in a folder it trusts and with a ChatGPT plan or an OpenAI key, a model of its own looks at each request — to go online, to change something outside the folder, to use an MCP tool that might change something — and decides in your place, so no card appears. \(codexLabel)'s own terminal calls this “Approve for me”. While it looks, the session says “Reviewing approval request”. A request it refuses doesn't run, and a line in the session says why. On a ChatGPT plan these reviews are free: OpenAI says they don't count toward your plan's limits.

To be asked yourself, choose Ask for approval in the mode menu. \(codexLabel) then asks you on a card instead, and works in the folder as before. Plan keeps asking you when you choose it from there. To be asked in Default as well, and in \(codexLabel)'s own apps, add the line approvals_reviewer = "user" to the file ~/.codex/config.toml, above any line in [square brackets]. In a folder it doesn't trust, \(codexLabel) asks you in Default as before.
""", comment: "FAQ answer: when Codex's own reviewer decides instead of the user, and how to be asked again; placeholders are the Codex label"))),
            FAQ(id: 16,
                question: String(localized: "What happens when an MCP server asks for my input?",
                                 comment: "FAQ question about the cards an MCP server's forms and links put up"),
                body: .text(String(localized: """
An MCP server you've added to an agent can pause one of its tools to ask you something: to fill in a short form, to answer yes or no, or to open a link in your browser — to sign in, say. \(claudeLabel), and \(codexLabel) in Default, Ask for approval and Plan, show it on a card that names the server, and the timer stops while it waits. Submit sends your answers straight to the server: a required field must be filled in, and a field that takes a number or a date says so. Decline sends nothing, and the tool carries on without it. For a link, open it, finish there, then choose “I’m done, continue”. With Non-stop on, no card is shown and the server is declined.

A card can show up to 8 fields, and up to 12 choices in each. A field can be text, a number, yes or no, or one or several choices. SipAI can't show a form that goes beyond this, so it declines it for you, as if you'd chosen Decline, and no card appears.

In Default, Ask for approval and Plan, \(codexLabel) also asks on a card before it runs an MCP tool that might change something — though in Default and Plan its own reviewer may decide for you. “Allow for this session” lasts until the turn ends, because SipAI starts it afresh for each message. “Always allow” is saved in its own settings, so that tool won't ask again — in SipAI or in \(codexLabel)'s own apps. In Read Only, Workspace Write and Full Access, it can't ask you anything: it declines a server's forms and links itself. In Read Only and Workspace Write it also declines a yes-or-no and won't run an MCP tool that needs approval; in Full Access it accepts a yes-or-no and runs the tool without asking.

\(kimiLabel) doesn't accept forms from MCP servers, so its servers can't ask; when it asks before running an MCP tool, it uses the same card as for its other tools.

\(agyLabel) cancels an MCP server's forms and links itself, so its servers can't ask you either; when it asks before running an MCP tool, it uses the same card as for its other tools.
""", comment: "FAQ answer: what each agent does when an MCP server asks for input; placeholders, in order: the Claude Code label, the Codex label three times, the Kimi Code label, the Antigravity CLI label"))),
            FAQ(id: 19,
                question: String(localized: "What happens when an agent runs something in the background?",
                                 comment: "FAQ question about background tasks an agent starts during a turn"),
                body: .text(String(localized: """
\(claudeLabel), \(codexLabel) and \(kimiLabel) can start a long command, such as a build or a test run, in the background and keep working, so the answer may come before the command finishes.

\(claudeLabel) and \(kimiLabel) then keep the turn open until the command ends and they have reported on it. The timer keeps counting and Stop stays; a message you send meanwhile waits above the message box until the turn ends. A line under the answer names what the agent is waiting for, and a short notice says when the background task finished or was stopped. With \(claudeLabel) version 2.1.310 or newer, each task on that line has a Stop of its own, which stops that task alone. Stop under the message box ends the turn and stops the background task with it; so does quitting SipAI. \(claudeLabel) stops a background task that runs past its time limit, and reports that it did. With a \(claudeLabel) older than version 2.1.309, SipAI has \(claudeLabel) run every command in the foreground instead, because an older version stops a background task a few seconds after its answer.

\(codexLabel) calls such a command a background terminal. The turn stays open until the command ends, with the same line naming it, and a Stop beside each command stops that command alone; \(codexLabel) doesn't report on it afterwards, so its result shows in the command's own row. Stop under the message box ends the turn and stops the command with it.
""", comment: "FAQ answer: what happens to a background task an agent starts; placeholders, in order: the Claude Code, Codex and Kimi Code labels; the Claude Code and Kimi Code labels; the Claude Code label four times; the Codex label twice"))),
            FAQ(id: 20,
                question: String(localized: "Can I send a message while the agent is working?",
                                 comment: "FAQ question about sending a message while an agent's turn runs"),
                body: .text(String(localized: """
Yes. While a turn runs, Send puts your message above the message box, where it waits. Steer, beside it, hands it to the running turn: the agent reads it at its next step — after the command it is running, say — and carries on with it in mind, and it appears in the conversation at that point. Left alone, it is sent as your next message the moment the turn ends. × puts it back in the message box, with any files it carries, so you can change it. After Stop nothing is sent by itself: Send, beside the message, sends it.

Steer is offered with \(claudeLabel) version 2.1.310 or newer, with \(codexLabel) except in Chat only, and with \(agyLabel), which takes the message as one of its own and answers it where it took it. A message that opens with a command, or loads a skill, waits for the turn's end, because an agent reads those only as a message of their own; so does one sent while the agent only waits for background work. \(kimiLabel) can't take a message during a turn, so its messages always wait.
""", comment: "FAQ answer: sending a message while a turn runs; placeholders, in order: the Claude Code, Codex, Antigravity CLI and Kimi Code labels"))),
            FAQ(id: 21,
                question: String(localized: "Which of \(codexLabel)'s own commands work in SipAI?",
                                 comment: "FAQ question about Codex's /compact, /review and /persistent; placeholder is the Codex label"),
                body: .text(String(localized: """
Three, as in \(codexLabel)'s own terminal. /compact summarises the conversation now, to make room in its context window. /review asks what to review — your changes against a base branch, your uncommitted changes, a commit, or instructions of your own — then \(codexLabel) reviews it, and the review appears between two notices. Type either alone in the message box. Each runs as a turn of \(codexLabel)'s own, with no message of yours; while a turn runs, it waits above the message box like any message. /compact needs a session with something to summarise, and /review isn't offered in Chat only, because a review reads your files.

/persistent turns on Persistent mode, where the model offers it — the effort menu then lists Persistent: the effort chip reads ∞ Persistent, and \(codexLabel) keeps working on a long task, sleeping between steps until a time it picks. Each sleep is a row of its own, and a message you send meanwhile wakes it. /persistent again goes back to the effort before it. Nothing is sent, and it isn't offered in Chat only. The command changes only the session you type it in; pick Persistent in the effort menu instead, and new sessions start in it as well. A scheduled task can run Persistent too, and passes over its own later times while a run goes on.

Any other command is sent to \(codexLabel) as an ordinary message.
""", comment: "FAQ answer: Codex's /compact, /review and /persistent in SipAI; placeholder is the Codex label, five times"))),
            FAQ(id: 22,
                question: String(localized: "How do cloud sessions work in SipAI?",
                                 comment: "FAQ question about the agent tools' cloud sessions and the ! commands that reach them"),
                body: .text(String(localized: """
SipAI doesn't run cloud sessions of its own. Each tool's cloud commands work here as they do in that tool's own terminal: type the command after ! in an agent session's message box. A line that starts with ! is your own shell command. SipAI hands it to the tool to run its own way — no model, no approval, no sandbox — and the output joins the conversation. For example, !claude -p "…" --cloud <session id> sends a message to a \(claudeLabel) cloud session, and from \(codexLabel) 0.175.0 on, !codex exec --cloud --env <environment> "…" runs a task in its cloud. After a ! command, \(claudeLabel) answers its output unless respondToBashCommands is off in its settings; \(codexLabel) reads it with your next message. While a turn runs, a ! command waits above the message box until the turn ends. ! commands need \(claudeLabel) 2.1.310 or newer and \(codexLabel) 0.165.0 or newer.

Some things differ from the tools' own terminals. A new \(claudeLabel) cloud session (claude --cloud "…") needs a terminal window, which ! doesn't give it — nor does \(claudeLabel)'s own !. Start one in Terminal, in the Claude app or at claude.ai/code. \(claudeLabel)'s screen commands, such as /teleport and /ultraplan, answer "isn't available in this environment" here, and /ultrareview and /code-review ultra skip the confirmation \(claudeLabel)'s terminal shows before a review starts. A ! command in a \(claudeLabel) session runs as in \(claudeLabel)'s terminal — in your own shell, with your aliases and functions, with no input, and in the folder the last one ended in while that stays inside the session's folder — except that the folder doesn't carry over to \(claudeLabel)'s own commands, and a long command runs until it ends or you press Stop, where \(claudeLabel)'s terminal stops it, or moves it to the background, once its Bash timeout (2 minutes by default) runs out. \(codexLabel) runs a ! command here exactly as in its terminal.

A cloud session you bring back with claude --teleport becomes an ordinary session on this Mac, and appears in the sidebar. \(codexLabel) Cloud needs a ChatGPT plan and a \(codexLabel) Cloud environment. \(kimiLabel) has no cloud sessions, and offers apps no way to run a ! command, so in a \(kimiLabel) session a line that starts with ! is sent as an ordinary message. The message box says what Send will do before you send.
""", comment: "FAQ answer: cloud sessions and ! commands, and what differs from the tools' own terminals; placeholders, in order: the Claude Code label, the Codex label, the Claude Code label, the Codex label, the Claude Code label, the Codex label, the Claude Code label eight times, the Codex label three times, the Kimi Code label twice"))),
            FAQ(id: 5,
                question: String(localized: "What's the difference between a chat and an agent session?",
                                 comment: "FAQ question"),
                body: .text(String(localized: """
Chats talk directly to a model over your API key — pure conversation, billed per token. Agent sessions run the provider's CLI (e.g. Claude Code, Codex) on your Mac: the agent can read and edit files and run commands, and billing follows the CLI's own login or plan. Chats are stored by this app; agent sessions are the CLIs (or Apps)' own files, which SipAI reads and follows live.
""", comment: "FAQ answer: chats vs agent sessions"))),
            FAQ(id: 24,
                question: String(localized: "What can SipAI do with \(agyLabel)?",
                                 comment: "FAQ question about Google's Antigravity CLI; placeholder is its label"),
                body: .text(String(localized: """
SipAI lists \(agyLabel)'s conversations, opens them, and sends them messages through \(agyLabel)'s own connection for apps (agy acp), the way code editors drive it. Every mode runs that way. The mode chip offers \(agyLabel)'s own modes: Default, Accept edits, Auto where your account has it, Plan, and Skip permissions, which approves every tool call without asking. A tool call that needs your approval shows a card with \(agyLabel)'s own Allow and Deny. In Plan, \(agyLabel) writes a plan and waits: reply to approve it, or say what to change. A question \(agyLabel) asks comes as a card with its options, and your answer goes back as the answer to that question; Skip answers it as skipped. With Non-stop on, no card is shown and the question is answered as skipped, so the turn goes on.

The model and thinking chips list what \(agyLabel) offers your account. It says so only when a conversation opens, so SipAI keeps what it last said. Before your first message SipAI asks once, by opening one of the existing conversations with nothing sent and closing it again, which leaves it as it was. With no conversation yet, the chips offer Default alone until your first message. In the thinking menu, Default names the level the model runs at when you pick none.

\(agyLabel) keeps its sign-in in the macOS Keychain, and SipAI doesn't read it. SipAI asks \(agyLabel) itself whether it is signed in: when SipAI starts, when you come back to SipAI while it is signed out, and when you open Settings → Agent Initialization. Sign In there runs \(agyLabel)'s own way, Continue with Google: \(agyLabel) opens its own sign-in page in your browser — it runs on this Mac — which takes you on to Google's, and finishes on its own. There is no API key sign-in: \(agyLabel) keeps a key handed to it that way only until it exits. Install runs Google's installer, Delete removes the program and the old copies its own updates leave beside it, and Settings → Updates updates it with \(agyLabel)'s own update command.

A conversation open in \(agyLabel)'s own terminal can't be sent to or deleted from SipAI until you exit it there: two programs writing one conversation would damage it. A command \(agyLabel) runs in the background keeps the turn open until it has reported back and \(agyLabel) has answered; Stop ends the command too. A line that starts with ! is sent as an ordinary message, because \(agyLabel) runs ! commands only in its own terminal. A message that starts with one of its own commands, such as /plan, or with one of its skills runs it, as a request to the model. /usage is not: from version 1.5.31 it answers that itself, and SipAI shows the answer but can't keep it. Anything else after a /, such as /model, goes as an ordinary message, and once a message has been sent in the session's folder, the box says so before you send it.

Settings → Agent Skills lists \(agyLabel)'s skills: those in its own folder (~/.gemini/config/skills), its app's (~/.gemini/antigravity-cli/skills), Gemini CLI's (~/.gemini/skills) and the shared ~/.agents/skills, and in a project those in .agent/skills and in .agents/skills. Other agents read the two .agents folders too. Share With links a skill into ~/.gemini/config/skills, or into a project's .agent/skills; SipAI changes nothing in the other folders. \(agyLabel) has no switch for a skill. The skill chip sends the chosen skills with your message, several at once. One that \(agyLabel) doesn't offer, or one named like one of its own commands such as /plan, isn't sent, and the session says so. A subfolder's skill loads only in a session started in that subfolder.

Chat only works through a small plugin SipAI adds to \(agyLabel), since \(agyLabel) has no setting that switches its tools off for one message. SipAI asks before adding it — sipai-chat-only, in its plugins folder: with Chat only picked, a line above the message box offers Add plugin…, and Send waits until it is added. On a message you send in Chat only, it refuses every tool but web search; at all other times it does nothing, in SipAI and in \(agyLabel)'s own terminal alike. If you turn it off in \(agyLabel), a Chat only message waits until it is back on. In a project folder that carries a plugin under that name, which would be loaded in place of SipAI's, a Chat only message isn't sent; and if a tool other than web search gets through all the same, SipAI stops the turn and says so. Factory reset, and deleting \(agyLabel) in SipAI, remove it. Unlike the other agents, \(agyLabel)'s model still sees its tools and its usual instructions in Chat only: a tool it tries is refused.

A rename is SipAI's own: \(agyLabel)'s own list keeps its title. To start again from an earlier message, edit it and choose Create Branch: \(agyLabel) makes the new conversation itself, and the original stays as it was. Send in that editor isn't offered, since \(agyLabel) goes back to an earlier message in the same conversation only in its own terminal.
""", comment: "FAQ answer: what SipAI does with Google's Antigravity CLI and what it does not do yet; every placeholder is the Antigravity CLI label"))),
            FAQ(id: 6,
                question: String(localized: "How do I set up the Claude Code or other AI agent providers?",
                                 comment: "FAQ question"),
                body: .text(String(localized: """
Open Settings → Agent Initialization. Install runs the provider's own installer, Sign In opens the provider's sign-in page (a subscription) or takes an API key, and the provider appears in the sidebar once both are done. Installing or signing in from Terminal works the same way; SipAI notices within a few seconds. Only providers that are installed and signed in are listed — the sidebar's ADD AGENTS row opens the same page.
""", comment: "FAQ answer: agent CLI setup"))),
            FAQ(id: 26,
                question: String(localized: "Can I use more than one account with an agent?",
                                 comment: "FAQ question about signing an agent in on two or more accounts"),
                body: .text(String(localized: """
\(claudeLabel) and \(codexLabel) keep one sign-in per folder, so another account gets a folder of its own beside the tool's: ~/.claude-2, ~/.codex-2. Once the tool is signed in, Settings → Agent Initialization offers Sign in one more account, which runs the tool's own sign-in in that folder; the account you use now stays as it is. Terminal reaches the same account through the tool's own setting: CLAUDE_CONFIG_DIR=~/.claude-2 claude, or CODEX_HOME=~/.codex-2 codex. A new folder starts without your settings, instructions, MCP servers, plugins and skills, so copy across what you need. \(kimiLabel) keeps its accounts side by side in one folder instead: its membership, and an API key for each Moonshot platform (platform.moonshot.cn and platform.moonshot.ai).

With two or more accounts, the tool's card lists them, each with its own Sign out, and Rename… gives an account a name of your own in SipAI; the tool never sees it. An account you haven't named shows its organization or workspace, else its e-mail, where the tool reports one, or a number. Remove forgets a folder account in SipAI and leaves its folder on your Mac.

The Account chip, left of the model chip, picks the account a new \(claudeLabel) or \(codexLabel) session starts on; a session keeps that account, and the chip then just names it. In a \(kimiLabel) session the chip moves the model to the chosen account's — the one you last used there — because \(kimiLabel) runs each message on the account of its model. A scheduled task names its account on its card. The plan-usage window and Settings → Usage show each account under its name. Nothing is added together.

A \(kimiLabel) key added beside another account leaves \(kimiLabel)'s default model as it is. Signing out of the account that holds the default model leaves \(kimiLabel) with none, so pick a model in a session before you send. \(agyLabel) is signed in to one account at a time.

If \(claudeLabel) won't go on with a session another account or an API key began, the session offers the two ways out its own terminal offers: Continue on this account sends your message again in that session, and Continue in a copy starts a new session holding the conversation and leaves the first as it was.
""", comment: "FAQ answer: an agent on two or more accounts; the placeholders are, in order, the Claude Code, Codex and Kimi Code labels, the Claude Code, Codex and Kimi Code labels again, the Kimi Code label four times, the Antigravity CLI label, and the Claude Code label"))),
            FAQ(id: 13,
                question: String(localized: "What happens when I share a skill with another agent?",
                                 comment: "FAQ question about Share With in Settings → Agent Skills"),
                body: .text(String(localized: """
Share With, in a skill's … menu in Settings → Agent Skills, gives it to another agent in one click. SipAI keeps one copy of the skill in its own library (~/.sipai/skills, or .sipai/skills in a project) and links it into each agent's skills folder. A skill that sat in one agent's own folder moves into the library first, with a link left where it was, so the agents that had it see no change. Because there is one copy, an edit — in SipAI or in any editor — changes the skill for every agent that has it.

Each agent reads SKILL.md its own way. When the agent you share with couldn't load the file as written, SipAI fixes it in place first: it adds a missing name or description, puts quotes around a value that agent can't read, or writes a list as one sentence. What it can't fix stops the share, with a message saying why. "Only when I call it" carries over in the new agent's own words: \(codexLabel) keeps it in its agents/openai.yaml file, while \(claudeLabel), \(kimiLabel) and \(agyLabel) all read the disable-model-invocation line in SKILL.md — so setting it for one of those sets it for the others. Where SipAI can't write it for the new agent, the skill is still shared and the page says that agent may use it on its own. Settings that only one agent understands, such as \(codexLabel)'s agents/openai.yaml or \(claudeLabel)'s allowed-tools, are ignored by the others, so a skill that depends on one may work differently there.
""", comment: "FAQ answer: what sharing a skill does; placeholders are the Codex, Claude Code, Kimi Code and Antigravity CLI labels"))),
            FAQ(id: 14,
                question: String(localized: "How does the skill chip load skills into a session?",
                                 comment: "FAQ question about the robot chip under an agent session's message box"),
                body: .text(String(localized: """
The robot chip under an agent session's message box chooses skills for that session. A ticked skill loads once, with your next message, and stays in the conversation; the chip turns orange while any skill is chosen, and clicking it shows where each one stands. When a long conversation is summarised, \(claudeLabel), \(codexLabel) and \(agyLabel) are sent the skill again with your next message; \(kimiLabel) usually keeps it by itself, and is sent it again only when the summary left out the message that loaded it. Unticking a skill stops it from being sent again but can't take back what it already put into the conversation — to leave it behind, edit an earlier message or start a new session. \(kimiLabel) loads one skill per message, so its chip holds one skill at a time. The chip also lists the skills of the session folder's subfolders: \(claudeLabel) and \(codexLabel) load them in any mode, and \(kimiLabel) and \(agyLabel) only in a session started in that subfolder. Chat only loads no skills.
""", comment: "FAQ answer: how the skill chip loads skills; placeholders are the Claude Code, Codex, Antigravity CLI and Kimi Code labels"))),
            FAQ(id: 7,
                question: String(localized: "Where is my data stored?",
                                 comment: "FAQ question"),
                body: .text(String(localized: """
Chats, notes, roles, API keys and settings are in ~/Library/Application Support/SipAI. Agent sessions are stored by the agent tools themselves, under ~/.claude, ~/.codex, ~/.kimi-code and ~/.gemini/antigravity-cli. For what leaves your Mac, see Settings → Privacy.
""", comment: "FAQ answer: where SipAI's data and the agent tools' sessions are stored"))),
            FAQ(id: 8,
                question: String(localized: "What do the system prompt and roles do?",
                                 comment: "FAQ question"),
                body: .text(String(localized: """
The system prompt (Settings → Chat Settings) is the standing instruction sent with every chat message. Roles are named prompts you can switch between, so the same chat window can answer as a code reviewer, translator, or tutor. One starter role ships with the app as a worked example — edit it, delete it, or add your own.
""", comment: "FAQ answer: system prompt and roles"))),
            FAQ(id: 9,
                question: String(localized: "How do I organize, rename, or export things?",
                                 comment: "FAQ question"),
                body: .text(String(localized: """
Hover any sidebar row and open its … menu — chats can be renamed, moved into projects, or deleted; notes can be renamed, downloaded as markdown, or deleted; agent sessions can be renamed too. Settings → Files & Notes also lets you pick a dedicated folder: the sidebar browses it, so chats and notes the SipAI command-line tool saves there appear alongside the app's own.
""", comment: "FAQ answer: organizing and renaming"))),
            FAQ(id: 18,
                question: String(localized: "How do I hide a sidebar section, or mark or delete a whole group?",
                                 comment: "FAQ question about the … menus on the sidebar's section and group headers"),
                body: .text(String(localized: """
The Notes, Chats and Chat groups headers each have a … menu. Hide takes that section off the sidebar; nothing in it is deleted. To show it again, turn it back on in Settings → Display, under Show sections. Agent sections are shown and hidden in Settings → Agent Initialization.

When an agent's sessions are grouped by Folder or Custom, each group's header has a … menu between its count and its +, and everything you can do to the group is in that menu. Mark all as read clears the steady blue dot of every session in the group. Grouped by Folder, Delete all sessions deletes every session in that folder, for every app that reads them, not only SipAI; the folder and your files are not touched. Grouped by Custom, the section's first row is New group, and a session starts from its group's +. A group's … menu renames it; Delete the group deletes the group and every session in it, and Ungroup deletes only the group: its sessions move to Ungrouped. Ungrouped is always shown there, with a + that starts a session in no group and a … menu with Delete all sessions.

Scheduled tasks and their runs are never deleted from these menus; a task's own … menu has its own deletes, and Mark all as read for its runs. Every delete asks first and says what goes.
""", comment: "FAQ answer: the … menus on the sidebar's section headers (Hide) and on an agent's Folder and Custom group headers (Mark all as read, the deletes, Ungroup)"))),
            FAQ(id: 10,
                question: String(localized: "macOS keeps asking to let SipAI use a folder — is that normal?",
                                 comment: "FAQ question"),
                body: .text(String(localized: """
Being asked once per folder is normal. Agent sessions read and edit files in your working folder, so the first time SipAI opens a project inside Desktop, Documents, Downloads, iCloud Drive, or an external drive, macOS asks permission. Click Allow and the answer is remembered — including after you restart. You can review or change it any time in System Settings → Privacy & Security → Files and Folders. Scheduled tasks run inside SipAI, so they reuse the same permission instead of asking again.
""", comment: "FAQ answer: folder access permission prompts"))),
        ]
    }
}

/// Settings → Privacy, in three short paragraphs: SipAI collects nothing
/// and keeps its data on this Mac; what reaches an AI provider stays
/// between the user and that provider; and the update checks are the
/// only other connections. Each claim is made here once — Help, Chat
/// Settings and Updates speak to their own subjects and point here — and
/// holds only while the code keeps it true: a connection SipAI starts by
/// itself, or a copy of the user's data kept anywhere but this Mac, makes
/// this page wrong. It names no provider's own page: each user looks up
/// the policy of the provider they use.
struct PrivacyPane: View {
    @Environment(\.sipFontScale) private var fontScale
    @Environment(\.sipLineSpacingFactor) private var lineSpacingFactor

    var body: some View {
        VStack(alignment: .leading,
               spacing: 12 * HelpRhythm.vertical(fontScale, lineSpacingFactor)) {
            Text("Privacy", comment: "Settings pane header")
                .sipFont(14, weight: .semibold)
            paragraph(Text("SipAI collects no data. There is no SipAI account, no SipAI server, and no analytics or tracking. Your chats, notes and settings are stored only on your Mac.",
                           comment: "Settings → Privacy, first paragraph: SipAI collects nothing and keeps its data on this Mac"))
            paragraph(Text("What you send to an AI model goes straight from your Mac to its provider, with your API key for a chat or through the provider's own tool for an agent session. It stays between you and that provider. Making a note sends that chat or session to your note model's provider. To learn how a provider handles your data, find its privacy policy online.",
                           comment: "Settings → Privacy, second paragraph: what reaches an AI provider, and where its privacy policy is"))
            paragraph(Text("Apart from your AI providers, SipAI goes online only for updates. It checks once a day for a new version of SipAI, and a few times a day for new versions of your agent tools. It downloads SipAI or a tool only when you choose to install or update it. You can turn off both checks in Settings → Updates.",
                           comment: "Settings → Privacy, third paragraph: the update checks are the only other connections"))
        }
        // The tier's line spacing, once, for every wrapped line — the
        // Help section's prose rule.
        .lineSpacing(HelpRhythm.lineSpacing(fontScale, lineSpacingFactor))
    }

    private func paragraph(_ text: Text) -> some View {
        text
            .sipFont(HelpRhythm.bodySize)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

/// A question in the Help pane that other parts of the app can open
/// directly. The composer's context-chip "?" is the one caller today.
/// `faqId` is the card's id in `HelpPane.items` — kept here so the
/// deep link and the card cannot disagree about which question it is.
enum HelpTopic: String {
    case codexContextWindow
    /// Claude Code's auto-compact window: when claude compacts, why the
    /// chip divides by less than the model's window, and the change.
    case claudeContextWindow
    /// The composer's Chat only row — what it is, which pool each
    /// agent draws on, attachments, the switch, kimi's first turn.
    case chatOnly

    var faqId: Int {
        switch self {
        case .codexContextWindow: return 11
        case .chatOnly: return 12
        case .claudeContextWindow: return 25
        }
    }

    /// The `userInfo` key `.openHelpTopic` carries the raw value under.
    static let userInfoKey = "topic"

    /// Ask ContentView to open Settings → Help on this question.
    func open() {
        NotificationCenter.default.post(name: .openHelpTopic, object: nil,
                                        userInfo: [Self.userInfoKey: rawValue])
    }
}

extension Notification.Name {
    /// Opens Settings on Help with one question expanded and scrolled
    /// to. `userInfo[HelpTopic.userInfoKey]` names it. Posted by
    /// `HelpTopic.open()`, received by ContentView, which holds the
    /// question until the Help page is made.
    static let openHelpTopic = Notification.Name("openHelpTopic")
    /// Opens Settings on a section. `userInfo[SettingsView.Tab
    /// .userInfoKey]` carries the section's raw value. Posted by the chat
    /// page's "Learn more" and the sidebar's ADD AGENTS row.
    static let openSettingsTab = Notification.Name("openSettingsTab")
}

/// The Help section's rhythm at the font tier. Its prose is 13 pt at
/// Default, so every wrapped line takes that size's tier line spacing
/// and every VERTICAL gap follows its line pitch — the scheduled-task
/// page's rule, and for its reason: a gap that grows only with the type
/// falls behind the line spacing, which grows faster, until a wrapped
/// line sits farther from its own paragraph than the next card does.
/// Horizontal gaps and frames follow the type (`SipFont.ratio`).
enum HelpRhythm {
    static let bodySize: CGFloat = 13

    static func lineSpacing(_ fontScale: CGFloat, _ lineSpacingFactor: CGFloat) -> CGFloat {
        SipFont.lineSpacing(bodySize, fontScale: fontScale, lineSpacingFactor: lineSpacingFactor)
    }

    static func vertical(_ fontScale: CGFloat, _ lineSpacingFactor: CGFloat) -> CGFloat {
        SipFont.gapScale(bodySize, fontScale: fontScale, lineSpacingFactor: lineSpacingFactor)
    }
}

/// One paragraph of an answer. It sets no line spacing of its own: the
/// pane sets the tier's once, at its root, and a number set here would
/// override it.
struct FAQAnswer: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .sipFont(HelpRhythm.bodySize)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

/// One expandable question card in the Help pane. The answer is
/// whatever the caller builds — a paragraph for most questions, a card
/// with controls for the few that have something to DO.
private struct FAQCard<Answer: View>: View {
    let question: String
    let isOpen: Bool
    let toggle: () -> Void
    @ViewBuilder let answer: () -> Answer

    @State private var hovered = false
    @Environment(\.sipFontScale) private var fontScale
    @Environment(\.sipLineSpacingFactor) private var lineSpacingFactor
    private var ratio: CGFloat { SipFont.ratio(fontScale) }
    private var rhythm: CGFloat { HelpRhythm.vertical(fontScale, lineSpacingFactor) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 8 * ratio) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .sipFont(10, weight: .semibold)
                        .foregroundStyle(.secondary)
                        .frame(width: 12 * ratio)
                    Text(question)
                        .sipFont(13, weight: .medium)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12 * ratio)
                .padding(.vertical, 10 * rhythm)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                // Under the question's text: the row's pad, the chevron's
                // column and the gap after it.
                answer()
                    .padding(.leading, (12 + 12 + 8) * ratio)
                    .padding(.trailing, 12 * ratio)
                    .padding(.bottom, 12 * rhythm)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8 * ratio)
                .fill(hovered ? Color.gray.opacity(0.14) : Color.gray.opacity(0.08))
        )
        .onHover { hovered = $0 }
    }
}

/// The Help card behind the composer's context-chip "?" on a codex
/// session: why the chip divides by 258k on a model OpenAI advertises
/// at 1.05M, which models allow more, and a switch that changes it.
///
/// Every number is read from codex's own catalog and config through
/// `CodexCatalog` — the same source the model picker and the chip
/// read — so the table here, the picker, and the percentage in the
/// composer cannot disagree. The advertised 1,050,000 is the one figure
/// that is not codex's: it is OpenAI's model page, quoted as such.
///
/// The switch writes THROUGH codex (`CodexCatalog.setContextWindow` →
/// `config/value/write`); this card never touches the file. A refusal
/// is shown in codex's own words, with the snippet and a Copy button
/// still offered — the user's own editor is the fallback, not a guess
/// of ours.
private struct CodexContextWindowCard: View {
    @EnvironmentObject var config: ConfigManager
    @ObservedObject private var catalog = CodexCatalog.shared
    @State private var busy = false
    @State private var failure: String? = nil
    @State private var copied = false
    /// The Help section's rhythm — the pane sets the line spacing; the
    /// gaps here follow the same tier (`HelpRhythm`).
    @Environment(\.sipFontScale) private var fontScale
    @Environment(\.sipLineSpacingFactor) private var lineSpacingFactor
    private var ratio: CGFloat { SipFont.ratio(fontScale) }
    private var rhythm: CGFloat { HelpRhythm.vertical(fontScale, lineSpacingFactor) }

    /// No user-visible sentence names an agent outright.
    private var label: String {
        config.agentLabel(for: "codex",
                          defaultName: AgentManager.registry
                              .first { $0.key == "codex" }?.name ?? "Codex")
    }

    /// The model the numbers in the prose describe: the configured
    /// default when the catalog lists it, else the first listed model.
    private var exemplar: CodexModel? {
        if let slug = catalog.defaultModel,
           let model = catalog.models.first(where: { $0.slug == slug }),
           model.defaultContextWindow != nil {
            return model
        }
        return catalog.models.first { $0.defaultContextWindow != nil }
    }

    /// Models the catalog lists with a window — observed-only models
    /// (no cache entry) carry none and are left out of the table.
    private var listed: [CodexModel] {
        catalog.models.filter { $0.defaultContextWindow != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * rhythm) {
            paragraph(whyText)
            paragraph(howText)
            if !listed.isEmpty {
                table
                stamp
            }
            if catalog.maxContextWindowSetting != nil {
                paragraph(String(localized: "Click a button below to switch between the default and the maximum context window for these models.",
                                 comment: "Help card: sentence above the two buttons"))
            }
            controls
            // A refusal is shown in codex's own words, and the line the
            // user can paste by hand appears WITH it — the snippet is
            // the fallback for a write that did not land, not a fixture
            // of the card.
            if let failure {
                Text(verbatim: failure)
                    .sipFont(12)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let value = snippetValue {
                    snippet(value)
                }
            }
            paragraph(nowText)
            if let limit = catalog.configuredAutoCompactLimit {
                paragraph(String(localized: "config.toml also sets model_auto_compact_token_limit = \(ContextUsageFormat.grouped(limit)), which is where \(label) compacts the conversation whatever the window says.",
                                 comment: "Help card: a user-set compaction limit is in force; placeholders are a number and the Codex label"))
            }
            paragraph(costText)
        }
        .onAppear { catalog.ensureLoaded() }
    }

    private func paragraph(_ text: String) -> some View {
        FAQAnswer(text: text)
    }

    // MARK: Prose

    /// Each figure is attributed to its source and none is compared
    /// with another: the 1,050,000 is OpenAI's model page; the default,
    /// the maximum and the percentage are codex's own model catalog,
    /// read live (the literals are only the fallback before a cache has
    /// been read).
    private var whyText: String {
        let raw = exemplar?.defaultContextWindowSetting ?? 272_000
        let percent = exemplar?.usablePercent ?? 95
        let usable = exemplar?.defaultContextWindow ?? 258_400
        var text = String(localized: "OpenAI's model pages list a 1,050,000-token context window for GPT-6-Astra, GPT-5.6-Sol, and other recent models. \(label)'s own model catalog runs these models with a default context window of \(ContextUsageFormat.grouped(raw)) tokens and keeps \(percent)% of it effective — \(ContextUsageFormat.grouped(usable)) tokens, the \(ContextUsageFormat.compact(usable)) in the chip.",
                                comment: "Help card, paragraph 1; placeholders are the Codex label, a grouped token count, a percentage, a grouped token count and a compact token count")
        if let ceiling = catalog.maxContextWindowSetting,
           let usableMax = catalog.models.compactMap(\.maxContextWindow).max() {
            text += " "
            text += String(localized: "The same catalog allows the window to be raised to \(ContextUsageFormat.grouped(ceiling)) tokens, of which \(ContextUsageFormat.grouped(usableMax)) are effective; that is the figure the chip shows once the setting is changed.",
                           comment: "Help card, paragraph 1 continued; placeholders are two grouped token counts")
        }
        return text
    }

    private var howText: String {
        String(localized: "\(label) has no switch for this in its own interface. The setting is one line in ~/.codex/config.toml, model_context_window — a single value that \(label) clamps to each model's own maximum:",
               comment: "Help card, paragraph 2; placeholders are the Codex label")
    }

    private var nowText: String {
        guard let set = catalog.configuredContextWindow else {
            return String(localized: "Right now: the default. Nothing is set in config.toml, so every model runs at its default window.",
                          comment: "Help card: no model_context_window in config")
        }
        if let ceiling = catalog.maxContextWindowSetting, set >= ceiling {
            return String(localized: "Right now: config.toml sets model_context_window = \(ContextUsageFormat.grouped(set)), so every model runs at its maximum.",
                          comment: "Help card: config raises the window to the ceiling; placeholder is a grouped number")
        }
        let percent = exemplar?.usablePercent ?? 95
        let usable = Int((Double(set) * Double(percent) / 100).rounded())
        return String(localized: "Right now: config.toml sets model_context_window = \(ContextUsageFormat.grouped(set)). A model whose maximum is lower runs at its maximum; the others use \(ContextUsageFormat.grouped(usable)) (\(percent)% of the setting).",
                      comment: "Help card: config sets a custom window; placeholders are two grouped numbers and a percentage")
    }

    private var costText: String {
        String(localized: "The change applies to the next turn of every \(label) session, here and in your terminal, and shows in the chip at once. A larger request draws on your plan's limits or API usage faster.",
               comment: "Help card, closing paragraph; placeholder is the Codex label")
    }

    // MARK: Table

    private var table: some View {
        Grid(alignment: .leading, horizontalSpacing: 18 * ratio, verticalSpacing: 4 * rhythm) {
            GridRow {
                header(String(localized: "Model", comment: "Help card table header"))
                header(String(localized: "Default", comment: "Help card table header: the default context window"))
                header(String(localized: "Maximum", comment: "Help card table header: the largest context window config may set"))
            }
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(listed) { model in
                GridRow {
                    cell(model.displayName)
                    cell(ContextUsageFormat.grouped(model.defaultContextWindow ?? 0))
                    if let max = model.maxContextWindow {
                        cell(ContextUsageFormat.grouped(max))
                    } else {
                        Text("no larger window", comment: "Help card table: the model's maximum equals its default")
                            .sipFont(12)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(.vertical, 2 * rhythm)
    }

    private func header(_ text: String) -> some View {
        Text(verbatim: text)
            .sipFont(12, weight: .semibold)
            .foregroundStyle(.secondary)
    }

    private func cell(_ text: String) -> some View {
        Text(verbatim: text)
            .monospacedDigit()
            .sipFont(12)
            .foregroundStyle(.primary)
    }

    @ViewBuilder
    private var stamp: some View {
        if let stampInfo = catalog.catalogStamp,
           let version = stampInfo.clientVersion, let at = stampInfo.fetchedAt {
            Text(String(localized: "As listed by \(label) \(version) on \(at.formatted(date: .abbreviated, time: .omitted)). \(label) refreshes this list itself; SipAI re-reads it after every \(label) update.",
                        comment: "Help card: where the table came from; placeholders are the Codex label, a version and a date"))
                .sipFont(11)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Controls

    private var atMaximum: Bool {
        guard let ceiling = catalog.maxContextWindowSetting else { return true }
        return (catalog.configuredContextWindow ?? 0) >= ceiling
    }

    private var controls: some View {
        HStack(spacing: 10 * ratio) {
            Button {
                write(catalog.maxContextWindowSetting)
            } label: {
                Text("Use the maximum", comment: "Help card button: write the largest window to config.toml")
            }
            .sipFont(12)
            .disabled(busy || atMaximum)
            Button {
                write(nil)
            } label: {
                Text("Back to default", comment: "Help card button: remove model_context_window from config.toml")
            }
            .sipFont(12)
            .disabled(busy || catalog.configuredContextWindow == nil)
            if busy {
                ProgressView().controlSize(.small)
                Text("Writing…", comment: "Help card: the config write is in flight")
                    .sipFont(12)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func write(_ value: Int?) {
        guard !busy else { return }
        busy = true
        failure = nil
        Task { @MainActor in
            let outcome = await catalog.setContextWindow(value)
            busy = false
            switch outcome {
            case .written(_, _, let overriddenBy):
                // Landed, but a higher config layer keeps its own
                // value — codex says so, and so must this card.
                if let overriddenBy {
                    failure = String(localized: "Written, but \(label) reports it will not take effect: \(overriddenBy)",
                                     comment: "Help card: the write landed but a higher config layer overrides it; placeholders are the Codex label and Codex's own message")
                }
            case .refused(_, let message):
                failure = String(localized: "\(label) declined the change: \(message)",
                                 comment: "Help card: codex refused the config write; placeholders are the Codex label and Codex's own message")
            case .unavailable:
                failure = String(localized: "\(label) could not be asked to change its config. Add the line below to ~/.codex/config.toml yourself, above any [section] header.",
                                 comment: "Help card: no codex app-server answered; placeholder is the Codex label")
            }
        }
    }

    // MARK: Snippet

    /// The line the maximum button writes, spelled the way codex spells
    /// it — what a user with no working app-server pastes by hand.
    ///
    /// The number is the catalog's ceiling, else whatever the user
    /// already set; with neither known there is NO snippet — a window
    /// is never guessed, and a line inventing one would be the only
    /// number on the card that is nobody's.
    private var snippetValue: Int? {
        catalog.maxContextWindowSetting ?? catalog.configuredContextWindow
    }

    private func snippet(_ value: Int) -> some View {
        let line = "model_context_window = \(value)"
        return HStack(alignment: .center, spacing: 8 * ratio) {
            Text(verbatim: line)
                .sipFont(12, design: .monospaced)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                let board = NSPasteboard.general
                board.clearContents()
                board.setString(line, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            } label: {
                if copied {
                    Text("Copied", comment: "Help card: the snippet was copied to the clipboard")
                } else {
                    Text("Copy", comment: "Help card: copy the config snippet")
                }
            }
            .sipFont(12)
        }
        .padding(.horizontal, 10 * ratio)
        .padding(.vertical, 6 * rhythm)
        .background(
            RoundedRectangle(cornerRadius: 6 * ratio)
                .fill(Color.gray.opacity(0.12))
        )
    }
}

// MARK: - Shared hover buttons (settings only)

/// Plain text button with the standard gray hover pill — the settings
/// counterpart of `sidebarRowBackground`, kept local so every settings
/// button hovers the same way.
struct SettingsTextButton: View {
    let title: String
    var weight: Font.Weight = .regular
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .sipFont(14, weight: weight)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(hovered ? Color.gray.opacity(0.2) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// Blue primary-action button (Save) with a hover shade.
struct SettingsProminentButton: View {
    let title: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .sipFont(13, weight: .semibold)
                .foregroundColor(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(hovered ? SipDesign.blue.opacity(0.82) : SipDesign.blue)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// Trash icon button that tints red on hover (matches `ModelSettingsRow`).
struct SettingsTrashButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "trash")
                .sipFont(13)
                .foregroundColor(hovered ? .red : .secondary)
                .padding(5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(hovered ? Color.red.opacity(0.12) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// Settings → Updates.
///
/// Also the only place in the app that states its own version, which is
/// the number a user quotes in a bug report.
struct UpdatesPane: View {
    @EnvironmentObject var updates: UpdateController
    @EnvironmentObject var config: ConfigManager
    @EnvironmentObject var agents: AgentManager
    @ObservedObject private var cliUpdates = AgentCLIUpdateMonitor.shared
    @ObservedObject private var badge = UpdateBadge.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Updates", comment: "Settings pane header")
                .sipFont(14, weight: .semibold)

            // Not a Text("literal \(value)") — that overload runs a
            // markdown pass over the result. Same rule as everywhere
            // else a value reaches a label.
            Text(verbatim: "SipAI \(updates.currentVersion) (\(updates.currentBuild))")
                .sipFont(13)
                .foregroundStyle(.secondary)

            // Verbatim, and carrying no prose: a personal name and a
            // licence identifier are the same in every language, so this
            // needs no String Catalog entry and cannot come up half
            // translated. The same line is in the About panel, via
            // INFOPLIST_KEY_NSHumanReadableCopyright.
            Text(verbatim: "© 2026 Yizhan Huang · MIT")
                .sipFont(12)
                .foregroundStyle(.tertiary)

            Divider().opacity(0.3).padding(.vertical, 2)

            // The same rows in every build. A copy that may not update
            // itself (`UpdaterAvailability`: built locally, or by someone
            // else) runs no updater and draws them greyed out, with the
            // reason on hover — so whoever builds SipAI sees the page its
            // users see, and a control that is missing reads as a
            // regression where a disabled one reads as a reason.
            Toggle(isOn: Binding(
                get: { updates.automaticallyChecksForUpdates },
                set: { updates.setAutomaticallyChecksForUpdates($0) }
            )) {
                Text("Check for updates automatically",
                     comment: "Updates pane: toggle the daily update check")
                    .sipFont(13)
            }
            .toggleStyle(.checkbox)
            .disabled(!selfUpdating)
            .help(updates.notSelfUpdatingReason)

            Text("SipAI asks updates.sipai.dev once a day whether a newer version exists. Nothing is downloaded until you choose to install it.",
                 comment: "Updates pane: what the automatic check does")
                .sipFont(12)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    updates.checkForUpdates()
                } label: {
                    Text("Check Now",
                         comment: "Updates pane: look for a new version immediately")
                }
                .sipFont(13)
                .disabled(!selfUpdating || !updates.canCheckForUpdates)
                .help(updates.notSelfUpdatingReason)

                if let last = updates.lastUpdateCheckDate {
                    Text(String(localized: "Last checked \(last.formatted(date: .abbreviated, time: .shortened))",
                                comment: "Updates pane: when the last update check ran; placeholder is a date and time"))
                        .sipFont(12)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 2)

            // What the badge counted for SipAI itself. The button opens
            // Sparkle's own window — the release notes, then Install —
            // the same one the daily check shows.
            if let available = updates.availableUpdate, !updates.isWaitingForQuietMoment {
                HStack(spacing: 10) {
                    Text(String(localized: "New version \(available.display)",
                                comment: "Updates pane: a newer release exists, of SipAI or of a command-line tool; placeholder is a version number"))
                        .sipFont(12)
                        .foregroundStyle(.orange)
                    Button {
                        updates.checkForUpdates()
                    } label: {
                        Text("Update…",
                             comment: "Updates pane: open the SipAI update window, with the release notes and Install")
                    }
                    .sipFont(13)
                    .disabled(!updates.canCheckForUpdates)
                }
            }

            if updates.isWaitingForQuietMoment {
                // The user clicked "Install and Relaunch", was told a
                // turn was running and chose to wait. The bubble beside
                // the sidebar's logo says so with its own Install Now, and
                // the badge points here; this line is for the person who
                // came to find out why nothing has relaunched yet — and
                // the button is the same way out the sheet offered.
                HStack(spacing: 10) {
                    Text("An update is ready and will be installed once the running agent turn finishes.",
                         comment: "Updates pane: the install is waiting for agent turns to end")
                        .sipFont(12)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        updates.installNow()
                    } label: {
                        Text("Install Now",
                             comment: "Updates pane: stop the running agent turn and install the waiting SipAI update immediately")
                    }
                    .sipFont(13)
                }
            }

            commandLineTools
        }
        // Re-reads the installed versions, and asks the release
        // endpoints only if the last successful answer is stale.
        //
        // And this pane on screen is what clears the download badge:
        // everything it lists has now been seen at its version. A
        // release found WHILE it is on screen is one the user is looking
        // at too, so the badge never draws beside "Updates" over the
        // Updates pane itself.
        .onAppear {
            cliUpdates.paneAppeared()
            badge.markSeen()
        }
        .onChange(of: badge.items) { _, _ in badge.markSeen() }
    }

    /// False on a copy that may not update itself: its updater never
    /// starts, so the controls above are drawn but cannot act, and
    /// `UpdateController.notSelfUpdatingReason` is their hover.
    private var selfUpdating: Bool { updates.availability.allowsUpdates }

    /// One row per INSTALLED agent CLI. Nothing is listed for an agent
    /// this machine does not have — a row about a tool that is not here
    /// is an advertisement, not a status. Installing, signing in and
    /// deleting are Settings → Agent Initialization's; this is the
    /// difference between the version on disk and the newest one
    /// released. Installed, and not hidden in Settings → Agent
    /// Initialization. A hidden
    /// tool is asked nothing — no release check, no badge — so a row
    /// for it could only print its version under a claim nobody made.
    private var toolRows: [AgentInfo] {
        cliUpdates.installedAgents.filter { !cliUpdates.hiddenAgents.contains($0.key) }
    }

    @ViewBuilder
    private var commandLineTools: some View {
        if !toolRows.isEmpty {
            Divider().opacity(0.3).padding(.vertical, 2)

            Text("Command-line tools", comment: "Updates pane: header for the agent CLI version rows")
                .sipFont(13, weight: .semibold)

            // The same bargain as the app's own check above, asked the
            // same way: the request is periodic and leaves the machine,
            // so it has a switch of its own, and the sentence under it
            // says where the request goes.
            Toggle(isOn: Binding(
                get: { cliUpdates.remoteChecksEnabled },
                set: { cliUpdates.setRemoteChecksEnabled($0) }
            )) {
                Text("Check these tools for new versions automatically",
                     comment: "Updates pane: toggle the periodic agent CLI release check")
                    .sipFont(13)
            }
            .toggleStyle(.checkbox)

            Text("SipAI asks each tool's own release endpoint — the npm registry, or the vendor's version file — every few hours whether a newer version exists. A tool is updated only by running its own update command, or, where that command declines and names the vendor's installer instead, by running that installer pinned to the version shown.",
                 comment: "Updates pane: what the CLI version check does")
                .sipFont(12)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // Rests on the check above: with no check there is nothing
            // to act on, so the switch waits for it — disabled with the
            // reason on hover, not hidden. Its own value is kept either
            // way.
            Toggle(isOn: Binding(
                get: { cliUpdates.autoUpdateEnabled },
                set: { cliUpdates.setAutoUpdateEnabled($0) }
            )) {
                Text("Update these tools automatically",
                     comment: "Updates pane: toggle automatic agent CLI updates")
                    .sipFont(13)
            }
            .toggleStyle(.checkbox)
            .disabled(!cliUpdates.remoteChecksEnabled)
            .help(cliUpdates.remoteChecksEnabled
                  ? ""
                  : String(localized: "Turn on the check above first.",
                           comment: "Updates pane: why the automatic-update switch is disabled"))

            Text("When a newer version is found, SipAI updates the tool by itself, waiting for any running turn of that tool to finish first, and says so next to the logo in the sidebar.",
                 comment: "Updates pane: what the automatic CLI update does")
                .sipFont(12)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                ForEach(toolRows) { agent in
                    CLIUpdateRow(agent: agent)
                        .environmentObject(config)
                        .environmentObject(agents)
                }
            }
            .padding(.top, 2)
        }
    }
}

/// One command-line tool: what is installed, what the last successful
/// check found, and whatever can be done about the difference.
private struct CLIUpdateRow: View {
    @Environment(\.sipFontScale) private var fontScale
    let agent: AgentInfo
    @EnvironmentObject var config: ConfigManager
    @EnvironmentObject var agents: AgentManager
    @ObservedObject private var cliUpdates = AgentCLIUpdateMonitor.shared
    @State private var showingDetail = false

    /// No user-visible sentence in this app names an agent outright.
    private var label: String {
        config.agentLabel(for: agent.key, defaultName: agent.name)
    }

    private var status: CLIUpdateStatus {
        cliUpdates.statuses[agent.key] ?? .unknown
    }

    /// A turn in flight for this agent, ours or another terminal's —
    /// the same rule an automatic update waits on. Replacing the binary
    /// under a running child is not something to do quietly, so the
    /// button is DISABLED with a hover hint rather than hidden — a
    /// control that vanishes reads as a bug where a disabled one reads
    /// as a reason.
    private var hasRunningTurn: Bool {
        agents.hasTurnInFlight(agentKey: agent.key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                // The two columns bound tier-scaled text, so they
                // widen with it or truncate a name that fit at Default.
                Text(verbatim: label)
                    .sipFont(13)
                    .frame(width: 130 * SipFont.ratio(fontScale), alignment: .leading)

                // Tool-derived text: never an interpolated Text
                // literal, which markdown-parses its result.
                Text(verbatim: cliUpdates.installed[agent.key]?.text ?? "")
                    .monospacedDigit()
                    .sipFont(13)
                    .foregroundStyle(.secondary)
                    .frame(width: 78 * SipFont.ratio(fontScale), alignment: .leading)

                claim

                Spacer(minLength: 8)

                action
            }

            // The tool's own words: the updater's output, or what a tool
            // that cannot start printed when asked its version.
            if showingDetail {
                switch status {
                case .updateFailed(let text), .cannotStart(let text):
                    if !text.isEmpty {
                        Text(verbatim: text)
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
                default:
                    EmptyView()
                }
            }
        }
    }

    /// What the row is entitled to say. `versionOnly` and `unknown`
    /// say NOTHING — no check has succeeded, so there is no claim to
    /// make, and "up to date" without evidence is the one thing this
    /// feature exists to avoid.
    @ViewBuilder
    private var claim: some View {
        switch status {
        case .unknown, .versionOnly:
            EmptyView()
        case .upToDate(_, let checkedAt):
            Text("Up to date", comment: "Updates pane: the installed CLI matches the latest release")
                .sipFont(12)
                .foregroundStyle(.secondary)
                .help(String(localized: "Last checked \(checkedAt.formatted(date: .abbreviated, time: .shortened))",
                             comment: "Updates pane: when the last update check ran; placeholder is a date and time"))
        case .updateAvailable(_, let latest):
            Text(String(localized: "New version \(latest.text)",
                        comment: "Updates pane: a newer release exists, of SipAI or of a command-line tool; placeholder is a version number"))
                .sipFont(12)
                .foregroundStyle(.orange)
        case .updating:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                // The status stays `.updating` until the child is
                // confirmed gone, Cancel included; the label is what
                // says which of the two is happening.
                if cliUpdates.cancelling.contains(agent.key) {
                    Text("Cancelling…", comment: "Updates pane: the CLI's updater has been asked to stop and is winding down")
                        .sipFont(12)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Updating…", comment: "Updates pane: the CLI's own updater is running")
                        .sipFont(12)
                        .foregroundStyle(.secondary)
                }
            }
        case .updateFailed:
            Text("Update did not complete", comment: "Updates pane: the updater ran and the installed version did not change")
                .sipFont(12)
                .foregroundStyle(.orange)
        case .cannotStart:
            Text("Can’t start", comment: "Updates pane: the installed tool stops with an error when asked its version")
                .sipFont(12)
                .foregroundStyle(.orange)
        case .managedElsewhere(_, let manager):
            // Homebrew's claude and kimi: their own updaters leave the
            // install to Homebrew, which SipAI never runs. The row says
            // who does — no claim, no button, no badge.
            Text(String(localized: "Managed by \(manager)",
                        comment: "Updates pane: a package manager the tool's own updater leaves updates to installed this copy; placeholder is its name, e.g. Homebrew"))
                .sipFont(12)
                .foregroundStyle(.secondary)
                .help(String(localized: "The tool's own updater leaves this copy to \(manager), which SipAI does not run. Update it there, in Terminal.",
                             comment: "Updates pane: hover on a tool a package manager updates; placeholder is the package manager's name, e.g. Homebrew"))
        }
    }

    @ViewBuilder
    private var action: some View {
        switch status {
        case .updating:
            Button {
                cliUpdates.cancelUpdate(agentKey: agent.key)
            } label: {
                Text("Cancel", comment: "Updates pane: stop the running CLI updater")
            }
            .sipFont(12)
            .disabled(cliUpdates.cancelling.contains(agent.key))
        case .updateAvailable, .updateFailed:
            HStack(spacing: 8) {
                if case .updateFailed(let tail) = status, !tail.isEmpty {
                    Button {
                        showingDetail.toggle()
                    } label: {
                        Text("Details", comment: "Updates pane: show the updater's own output")
                    }
                    .sipFont(12)
                }
                Button {
                    // The automatic update's road too — including the
                    // codex SipAI installed, which SipAI updates itself.
                    cliUpdates.startUpdate(agentKey: agent.key)
                } label: {
                    Text("Update", comment: "Updates pane: run the CLI's own update command")
                }
                .sipFont(12)
                // Also disabled while a previous press is still winding
                // down (a Cancel, or an updater exiting): the monitor
                // refuses a second updater on one tool, and a refusal
                // with nothing on screen reads as a dead button.
                .disabled(hasRunningTurn || cliUpdates.updateInFlight(agent.key))
                .help(hasRunningTurn
                      ? (cliUpdates.updatesAutomaticallyWhenIdle(agent.key)
                         ? String(localized: "This tool updates by itself once the running turn finishes.",
                                  comment: "Updates pane: why the Update button is disabled, when automatic updates are on")
                         : String(localized: "Finish the running turn before updating this tool.",
                                  comment: "Updates pane: why the Update button is disabled"))
                      : "")
            }
        case .cannotStart(let said):
            // No Update: the tool's own updater is the tool that cannot
            // start. What it printed names the remedy when it has one.
            if !said.isEmpty {
                Button {
                    showingDetail.toggle()
                } label: {
                    Text("Details", comment: "Updates pane: show the updater's own output")
                }
                .sipFont(12)
            }
        case .unknown, .versionOnly, .upToDate, .managedElsewhere:
            EmptyView()
        }
    }
}

struct LanguagePane: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var config: ConfigManager
    @EnvironmentObject var agents: AgentManager

    /// True once the picker has been moved away from what the bundle is
    /// actually rendering. Derived, never latched: switching back to the
    /// running language makes the restart notice go away by itself,
    /// because there is then nothing left to apply.
    private var needsRestart: Bool {
        appState.language != AppLanguage.effective
    }

    private var hasRunningTurn: Bool {
        agents.runners.values.contains { $0.status.isRunning }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Language", comment: "Settings pane header")
                .sipFont(14, weight: .semibold)

            Picker("", selection: Binding(
                get: { appState.language },
                set: { l in
                    appState.language = l
                    // Persists the choice AND writes `AppleLanguages`
                    // for the next launch. Nothing on screen changes
                    // now — see the restart notice below.
                    config.setLanguage(l)
                }
            )) {
                ForEach(AppLanguage.allCases) { l in
                    // `endonym`, not a catalog string: a language's own
                    // name has to be legible to someone who cannot yet
                    // read the language the app is currently in.
                    Text(verbatim: l.endonym).tag(l)
                }
            }
            .pickerStyle(.inline)
            .sipFont(14)
            .labelsHidden()
            .frame(maxWidth: 260, alignment: .leading)

            if needsRestart {
                restartNotice
            }

            Text("Currently, SipAI only supports two languages. We will add more language support later.",
                 comment: "Language pane: only two languages ship today, more are coming")
                .sipFont(13)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// macOS resolves an app's localizations once, at launch, so a
    /// language change cannot take effect in place. Saying so — and
    /// offering the restart — is the whole reason this row exists.
    @ViewBuilder
    private var restartNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Interpolated through String(localized:) rather than a
            // Text literal — the interpolating Text overload runs a
            // markdown pass over the result.
            Text(String(localized: "Restart SipAI to switch to \(appState.language.endonym).",
                        comment: "Language pane: the choice applies on next launch; placeholder is the language's own name"))
                .sipFont(13)

            if hasRunningTurn {
                // No count, deliberately: a number here would need a
                // plural rule English has and Chinese does not, for a
                // fact the sidebar already shows precisely.
                Text("Agent turns in progress will be stopped.",
                     comment: "Language pane: warning before restarting while agent turns are in flight")
                    .sipFont(12)
                    .foregroundStyle(.orange)
            }

            Button {
                relaunch()
            } label: {
                Text("Restart Now", comment: "Language pane: quit and reopen the app to apply the language")
            }
            .sipFont(13)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(0.10))
        )
    }

    /// Open a SECOND instance of our own bundle, then quit this one.
    ///
    /// The new instance is launched BEFORE terminating, and termination
    /// is left to `applicationShouldTerminate` — which is what
    /// interrupts running turns and waits for the children to be reaped.
    /// Quitting first and relying on something to reopen us would drop
    /// that guarantee, and a `SIGKILL`ed turn is exactly what the app
    /// goes out of its way to avoid everywhere else.
    private func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                           configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
